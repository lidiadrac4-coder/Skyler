use idevice::{
    ReadWrite, RsdService,
    remote_pairing::{
        CdTunnel, RemotePairingClient, RpPairingFile, RpPairingSocket,
        connect_tls_psk_tunnel_native,
    },
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::AdapterHandle},
    services::installation_proxy::InstallationProxyClient,
};
use serde_json::json;
use idevice::utils::installation::upgrade_bytes_rsd;
use std::{
    ffi::{CStr, CString, c_char},
    net::{IpAddr, Ipv4Addr, SocketAddr},
    panic::{AssertUnwindSafe, catch_unwind},
    ptr,
    slice,
    time::{Duration, Instant},
};
use tokio::{net::TcpStream, time::timeout};
use uuid::Uuid;

const REMOTE_PAIRING_CONNECT_TIMEOUT: Duration = Duration::from_secs(12);
const PAIR_VERIFY_TIMEOUT: Duration = Duration::from_secs(30);
const DIAL_BUDGET: Duration = Duration::from_secs(18);
const DIAL_ATTEMPT_TIMEOUT: Duration = Duration::from_millis(800);
const DIAL_ROUND_DELAY: Duration = Duration::from_millis(700);
const DIAL_MAX_ROUNDS: u32 = 6;
const DIAL_MAX_HANDSHAKES: u32 = 3;

struct TunnelSummary {
    client_address: String,
    server_address: String,
    server_rsd_port: u16,
    mtu: usize,
}

struct RsdSession {
    adapter: AdapterHandle,
    handshake: RsdHandshake,
    tunnel: TunnelSummary,
}

fn error(message: impl ToString) -> *mut c_char {
    CString::new(message.to_string())
        .unwrap_or_else(|_| CString::new("Native RSD operation failed.").unwrap())
        .into_raw()
}

async fn adapter_over_tunnel_async<S: ReadWrite + 'static>(
    tunnel: CdTunnel<S>,
    handshake_uuid: Uuid,
) -> Result<(AdapterHandle, RsdHandshake, TunnelSummary), String> {
    let client_address = tunnel.info.client_address.clone();
    let server_address = tunnel.info.server_address.clone();
    let client_ip: IpAddr = client_address
        .parse()
        .map_err(|problem| format!("Invalid CDTunnel client address: {problem}"))?;
    let server_ip: IpAddr = server_address
        .parse()
        .map_err(|problem| format!("Invalid CDTunnel server address: {problem}"))?;
    let mtu = tunnel.info.mtu as usize;
    let rsd_port = tunnel.info.server_rsd_port;
    let summary = TunnelSummary {
        client_address,
        server_address,
        server_rsd_port: rsd_port,
        mtu,
    };

    let raw = tunnel.into_inner();
    let mut adapter = Adapter::new(Box::new(raw), client_ip, server_ip);
    adapter.set_mss(mtu.min(8192).saturating_sub(60));
    let mut adapter = adapter.to_async_handle();
    let rsd_stream = timeout(Duration::from_secs(12), adapter.connect(rsd_port))
        .await
        .map_err(|_| "Timed out opening the RSD TCP service inside CDTunnel.".to_string())?
        .map_err(|problem| format!("Could not open the RSD TCP service: {problem}"))?;
    let handshake = timeout(Duration::from_secs(30), RsdHandshake::new_with_uuid(rsd_stream, handshake_uuid))
        .await
        .map_err(|_| "The RSD handshake timed out.".to_string())?
        .map_err(|problem| format!("RSD handshake failed: {problem}"))?;
    Ok((adapter, handshake, summary))
}

async fn connect_authenticated_rsd(
    pairing_data: &[u8],
    address: IpAddr,
    remote_pairing_port: u16,
) -> Result<RsdSession, String> {
    let mut pairing_file = RpPairingFile::from_bytes(pairing_data)
        .map_err(|problem| format!("The saved RemotePairing file is invalid: {problem}"))?;
    // iOS 27.2+ requires every RSD handshake sharing this tunnel to use
    // the same host UUID. The RemotePairing identifier is persistent across
    // launches and is therefore safer than the process/hostname default.
    let handshake_uuid = Uuid::parse_str(&pairing_file.identifier)
        .map_err(|problem| format!("The saved RemotePairing host identifier is not a UUID: {problem}"))?;
    let pairing_address = SocketAddr::new(address, remote_pairing_port);
    let stream = timeout(
        REMOTE_PAIRING_CONNECT_TIMEOUT,
        TcpStream::connect(pairing_address),
    )
    .await
    .map_err(|_| format!("Timed out connecting to RemotePairing at {pairing_address}."))?
    .map_err(|problem| format!("Could not connect to RemotePairing at {pairing_address}: {problem}"))?;

    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), "Luna");
    timeout(PAIR_VERIFY_TIMEOUT, client.attempt_pair_verify())
        .await
        .map_err(|_| "RemotePairing handshake timed out.".to_string())?
        .map_err(|problem| format!("RemotePairing handshake failed: {problem}"))?;
    timeout(PAIR_VERIFY_TIMEOUT, client.validate_pairing(&mut pairing_file))
        .await
        .map_err(|_| "RemotePairing authentication timed out.".to_string())?
        .map_err(|problem| format!("The saved pairing identity was rejected: {problem}"))?;

    let encryption_key = client.encryption_key().to_vec();
    let candidates = [address, IpAddr::V4(Ipv4Addr::LOCALHOST)];
    let deadline = Instant::now() + DIAL_BUDGET;
    let mut listener_port = timeout(Duration::from_secs(15), client.create_tcp_listener())
        .await
        .map_err(|_| "The device did not create its authenticated tunnel listener.".to_string())?
        .map_err(|problem| format!("Could not create the authenticated tunnel listener: {problem}"))?;
    let mut handshakes = 0u32;
    let mut last_error = "No Loopback address accepted the authenticated tunnel connection.".to_string();

    'dial: for round in 0..DIAL_MAX_ROUNDS {
        for host in candidates {
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() { break 'dial; }
            let candidate = SocketAddr::new(host, listener_port);
            let stream = match timeout(DIAL_ATTEMPT_TIMEOUT.min(left), TcpStream::connect(candidate)).await {
                Ok(Ok(stream)) => stream,
                Ok(Err(problem)) => {
                    last_error = format!("Tunnel listener {candidate} refused the connection: {problem}");
                    continue;
                }
                Err(_) => {
                    last_error = format!("Tunnel listener {candidate} did not answer.");
                    continue;
                }
            };

            handshakes += 1;
            match timeout(
                Duration::from_secs(20),
                connect_tls_psk_tunnel_native(stream, &encryption_key),
            ).await {
                Ok(Ok(tunnel)) => {
                    let (adapter, handshake, summary) = adapter_over_tunnel_async(tunnel, handshake_uuid).await?;
                    return Ok(RsdSession { adapter, handshake, tunnel: summary });
                }
                Ok(Err(problem)) => last_error = format!("TLS-PSK/CDTunnel handshake failed: {problem}"),
                Err(_) => last_error = "TLS-PSK/CDTunnel handshake timed out.".into(),
            }

            if handshakes >= DIAL_MAX_HANDSHAKES {
                break 'dial;
            }
            listener_port = timeout(Duration::from_secs(15), client.create_tcp_listener())
                .await
                .map_err(|_| "The device did not create a replacement tunnel listener.".to_string())?
                .map_err(|problem| format!("Could not create a replacement tunnel listener: {problem}"))?;
            // A listener is consumed by a connection attempt that reaches it.
            // Restart the candidate sweep immediately on the replacement port.
            continue 'dial;
        }
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() || round + 1 == DIAL_MAX_ROUNDS { break; }
        tokio::time::sleep(DIAL_ROUND_DELAY.min(left)).await;
    }

    Err(format!(
        "Could not establish the authenticated CDTunnel/RSD connection after {} handshake attempt(s): {}",
        handshakes, last_error
    ))
}

fn decode_inputs(
    pairing_file_data: *const u8,
    pairing_file_len: usize,
    device_ip: *const c_char,
    out_json: *mut *mut c_char,
) -> Result<(Vec<u8>, IpAddr), String> {
    // Bound the pairing file exactly like the classic Lockdown path
    // (lockdown.rs): without this, a bogus length would be copied into a
    // Vec before any validation runs.
    if pairing_file_data.is_null() || device_ip.is_null() || out_json.is_null()
        || pairing_file_len == 0 || pairing_file_len > 2_000_000
    {
        return Err("Invalid native RSD arguments.".into());
    }
    unsafe { *out_json = ptr::null_mut(); }
    let bytes = unsafe { slice::from_raw_parts(pairing_file_data, pairing_file_len) }.to_vec();
    let ip_text = unsafe { CStr::from_ptr(device_ip) }
        .to_str()
        .map_err(|_| "The Loopback device address is not valid UTF-8.")?;
    let address = ip_text.parse::<IpAddr>()
        .map_err(|problem| format!("Invalid Loopback device address: {problem}"))?;
    Ok((bytes, address))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_rsd_probe(
    pairing_file_data: *const u8,
    pairing_file_len: usize,
    device_ip: *const c_char,
    remote_pairing_port: u16,
    out_json: *mut *mut c_char,
) -> *mut c_char {
    let (bytes, address) = match decode_inputs(pairing_file_data, pairing_file_len, device_ip, out_json) {
        Ok(values) => values,
        Err(problem) => return error(problem),
    };
    let runtime = match tokio::runtime::Builder::new_multi_thread().enable_all().build() {
        Ok(value) => value,
        Err(problem) => return error(format!("Could not start the RSD runtime: {problem}")),
    };
    let result = catch_unwind(AssertUnwindSafe(|| runtime.block_on(async move {
        let session = connect_authenticated_rsd(&bytes, address, remote_pairing_port).await?;
        let services = session.handshake.services.iter().map(|(name, service)| {
            json!({
                "name": name,
                "port": service.port,
                "entitlement": service.entitlement,
                "uses_remote_xpc": service.uses_remote_xpc
            })
        }).collect::<Vec<_>>();
        Ok::<_, String>(json!({
            "tunnel": {
                "client_address": session.tunnel.client_address,
                "server_address": session.tunnel.server_address,
                "server_rsd_port": session.tunnel.server_rsd_port,
                "mtu": session.tunnel.mtu
            },
            "rsd": {
                "uuid": session.handshake.uuid.to_string(),
                "protocol_version": session.handshake.protocol_version,
                "services": services
            }
        }))
    })));
    match result {
        Ok(Ok(value)) => match CString::new(value.to_string()) {
            Ok(value) => {
                unsafe { *out_json = value.into_raw(); }
                ptr::null_mut()
            }
            Err(_) => error("Could not encode the RSD service list."),
        },
        Ok(Err(problem)) => error(problem),
        Err(_) => error("RSD service discovery stopped on an internal protocol error."),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_rsd_install_ipa(
    pairing_file_data: *const u8,
    pairing_file_len: usize,
    device_ip: *const c_char,
    remote_pairing_port: u16,
    ipa_data: *const u8,
    ipa_len: usize,
    out_json: *mut *mut c_char,
) -> *mut c_char {
    let (pairing, address) = match decode_inputs(pairing_file_data, pairing_file_len, device_ip, out_json) {
        Ok(values) => values,
        Err(problem) => return error(problem),
    };
    if ipa_data.is_null() || ipa_len < 4 || ipa_len > 1_500_000_000 {
        return error("The selected IPA is empty or exceeds the 1.5 GB safety limit.");
    }
    let ipa = unsafe { slice::from_raw_parts(ipa_data, ipa_len) }.to_vec();
    let runtime = match tokio::runtime::Builder::new_multi_thread().enable_all().build() {
        Ok(value) => value,
        Err(problem) => return error(format!("Could not start the app-install runtime: {problem}")),
    };
    let result = catch_unwind(AssertUnwindSafe(|| runtime.block_on(async move {
        let mut session = connect_authenticated_rsd(&pairing, address, remote_pairing_port).await?;
        timeout(
            Duration::from_secs(300),
            upgrade_bytes_rsd(&mut session.adapter, &mut session.handshake, &ipa, None)
        )
        .await
        .map_err(|_| "The device did not finish installing the IPA within five minutes.".to_string())?
        .map_err(|problem| format!("The device rejected the IPA installation: {problem}"))?;
        Ok::<_, String>(json!({
            "device_ip": address.to_string(),
            "result": "installed",
            "transport": "authenticated RemotePairing / CDTunnel / RSD installation_proxy"
        }))
    })));
    match result {
        Ok(Ok(value)) => match CString::new(value.to_string()) {
            Ok(value) => {
                unsafe { *out_json = value.into_raw(); }
                ptr::null_mut()
            }
            Err(_) => error("The installation completed but its result could not be encoded."),
        },
        Ok(Err(problem)) => error(problem),
        Err(_) => error("IPA installation stopped on an internal protocol error."),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_rsd_list_apps(
    pairing_file_data: *const u8,
    pairing_file_len: usize,
    device_ip: *const c_char,
    remote_pairing_port: u16,
    out_json: *mut *mut c_char,
) -> *mut c_char {
    let (bytes, address) = match decode_inputs(pairing_file_data, pairing_file_len, device_ip, out_json) {
        Ok(values) => values,
        Err(problem) => return error(problem),
    };
    let runtime = match tokio::runtime::Builder::new_multi_thread().enable_all().build() {
        Ok(value) => value,
        Err(problem) => return error(format!("Could not start the app-inventory runtime: {problem}")),
    };
    let result = catch_unwind(AssertUnwindSafe(|| runtime.block_on(async move {
        let mut session = connect_authenticated_rsd(&bytes, address, remote_pairing_port).await?;
        // installation_proxy is exposed as a RemoteXPC RSD service on modern iOS.
        // Use the idevice RsdService connector so it performs the proper RemoteXPC handshake.
        let mut installation = timeout(
            Duration::from_secs(30),
            InstallationProxyClient::connect_rsd(&mut session.adapter, &mut session.handshake)
        )
        .await
        .map_err(|_| "Timed out connecting to installation_proxy over RSD.".to_string())?
        .map_err(|problem| format!("Could not connect to installation_proxy over RSD: {problem}"))?;
        let apps = timeout(Duration::from_secs(45), installation.get_apps(Some("User"), None))
            .await
            .map_err(|_| "Installed-app inventory timed out.".to_string())?
            .map_err(|problem| format!("installation_proxy could not list installed apps: {problem}"))?;

        let mut inventory = apps.into_iter().map(|(bundle_id, info)| {
            let dictionary = info.as_dictionary();
            let field = |key: &str| dictionary
                .and_then(|values| values.get(key))
                .and_then(|value| value.as_string())
                .map(str::to_owned);
            let name = field("CFBundleDisplayName")
                .or_else(|| field("CFBundleName"))
                .unwrap_or_else(|| bundle_id.clone());
            json!({
                "bundle_id": bundle_id,
                "name": name,
                "version": field("CFBundleShortVersionString"),
                "build": field("CFBundleVersion"),
                "application_type": field("ApplicationType"),
                "path": field("Path")
            })
        }).collect::<Vec<_>>();
        inventory.sort_by(|left, right| {
            left["bundle_id"].as_str().unwrap_or("").cmp(right["bundle_id"].as_str().unwrap_or(""))
        });
        Ok::<_, String>(json!({
            "device_ip": address.to_string(),
            "inventory_source": "com.apple.mobile.installation_proxy",
            "apps": inventory
        }))
    })));
    match result {
        Ok(Ok(value)) => match CString::new(value.to_string()) {
            Ok(value) => {
                unsafe { *out_json = value.into_raw(); }
                ptr::null_mut()
            }
            Err(_) => error("Could not encode the installed-app inventory."),
        },
        Ok(Err(problem)) => error(problem),
        Err(_) => error("Installed-app inventory stopped on an internal protocol error."),
    }
}
