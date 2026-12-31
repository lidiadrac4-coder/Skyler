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
    io::ErrorKind,
    net::{IpAddr, Ipv4Addr, SocketAddr},
    panic::{AssertUnwindSafe, catch_unwind},
    ptr,
    slice,
    time::{Duration, Instant},
};
use tokio::{
    net::{TcpSocket, TcpStream},
    time::timeout,
};
use uuid::Uuid;

const DEFAULT_REMOTE_PAIRING_PORT: u16 = 49_152;
const REMOTE_PAIRING_CONNECT_TIMEOUT: Duration = Duration::from_secs(3);
const PAIR_VERIFY_TIMEOUT: Duration = Duration::from_secs(15);
const PAIR_VALIDATE_TIMEOUT: Duration = Duration::from_secs(20);
const SCAN_CONNECT_TIMEOUT: Duration = Duration::from_millis(350);
const SCAN_BUDGET: Duration = Duration::from_secs(5);
const SCAN_RADIUS: i32 = 16;
const SCAN_MAX_OPEN: usize = 4;
const DIAL_BUDGET: Duration = Duration::from_secs(18);
const DIAL_ATTEMPT_TIMEOUT: Duration = Duration::from_millis(800);
const DIAL_ROUND_DELAY: Duration = Duration::from_millis(700);
const DIAL_MAX_ROUNDS: u32 = 6;
const DIAL_MAX_HANDSHAKES: u32 = 3;

/// Device endpoint plus the tunnel interface address to bind as the
/// source address. Binding the source selects the WireGuard
/// (10.7.0.x) versus LocalDevVPN (10.7.1.x) route when both tunnels
/// are up; the destination stays the reflection address 10.7.0.1.
#[derive(Clone, Copy)]
struct EndpointSpec {
    address: IpAddr,
    bind: Option<IpAddr>,
}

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
    remote_pairing_port: u16,
    bind_address: Option<String>,
}

/// Why one RemotePairing attempt did not produce an authenticated
/// session. The classification is load-bearing in Swift:
/// `Unavailable` (nothing authenticated was ever reached: refused /
/// timeout / unbindable source) is the only outcome that may fall
/// through to Bonjour ports, the other tunnel, or a classic Lockdown
/// record. `Auth` means a real RemotePairing service rejected the
/// saved identity and must stop the search. `Handshake` means a
/// service answered but the protocol/tunnel did not complete.
/// Success is only ever reported after pair-verify, identity
/// validation, the TLS-PSK CDTunnel and the RSD handshake.
#[derive(Clone)]
enum AttemptFailure {
    Unavailable { kind: &'static str, message: String },
    Auth(String),
    Handshake(String),
}

impl AttemptFailure {
    fn message(&self) -> String {
        match self {
            AttemptFailure::Unavailable { kind, message } => {
                format!("luna-unavailable-{kind}: {message}")
            }
            AttemptFailure::Auth(message) => format!("luna-auth: {message}"),
            AttemptFailure::Handshake(message) => format!("luna-handshake: {message}"),
        }
    }

    fn raw(&self) -> &str {
        match self {
            AttemptFailure::Unavailable { message, .. } => message,
            AttemptFailure::Auth(message) => message,
            AttemptFailure::Handshake(message) => message,
        }
    }

    fn is_bind_failure(&self) -> bool {
        matches!(self, AttemptFailure::Unavailable { kind: "bind", .. })
    }
}

fn error(message: impl ToString) -> *mut c_char {
    CString::new(message.to_string())
        .unwrap_or_else(|_| CString::new("Native RSD operation failed.").unwrap())
        .into_raw()
}

/// TCP connect with an explicit source bind and a bounded wait.
async fn connect_bound(
    address: IpAddr,
    port: u16,
    bind: Option<IpAddr>,
    wait: Duration,
    what: &str,
) -> Result<TcpStream, AttemptFailure> {
    let target = SocketAddr::new(address, port);
    let socket = match address {
        IpAddr::V4(_) => TcpSocket::new_v4(),
        IpAddr::V6(_) => TcpSocket::new_v6(),
    }
    .map_err(|problem| AttemptFailure::Unavailable {
        kind: "other",
        message: format!("Could not create a socket for {target}: {problem}"),
    })?;
    if let Some(source) = bind {
        socket
            .bind(SocketAddr::new(source, 0))
            .map_err(|problem| AttemptFailure::Unavailable {
                kind: "bind",
                message: format!(
                    "Could not bind the tunnel source address {source} to reach {target} \
                     (that tunnel may have dropped): {problem}"
                ),
            })?;
    }
    match timeout(wait, socket.connect(target)).await {
        Ok(Ok(stream)) => Ok(stream),
        Ok(Err(problem)) => {
            let kind = match problem.kind() {
                ErrorKind::ConnectionRefused => "refused",
                ErrorKind::TimedOut => "timeout",
                ErrorKind::AddrNotAvailable => "bind",
                _ => "other",
            };
            Err(AttemptFailure::Unavailable {
                kind,
                message: format!("Could not connect to {what} at {target}: {problem}"),
            })
        }
        Err(_) => Err(AttemptFailure::Unavailable {
            kind: "timeout",
            message: format!("Timed out connecting to {what} at {target}."),
        }),
    }
}

/// Neighbouring ports around the preferred port and around the
/// default 49152, nearest first. RemotePairing normally listens on
/// 49152 but the advertised port can drift (which is why Swift also
/// Bonjour-discovers `_remotepairing._tcp`); a bounded sweep covers
/// drift when Bonjour is unavailable or stale. Every open candidate
/// still has to pass full pair-verify + identity validation.
fn candidate_ports(preferred: u16) -> Vec<u16> {
    let mut ports: Vec<u16> = Vec::new();
    for base in [preferred, DEFAULT_REMOTE_PAIRING_PORT] {
        for offset in 1..=SCAN_RADIUS {
            for candidate in [i32::from(base) + offset, i32::from(base) - offset] {
                if (1..=i32::from(u16::MAX)).contains(&candidate) {
                    let port = candidate as u16;
                    if port != preferred && !ports.contains(&port) {
                        ports.push(port);
                    }
                }
            }
        }
    }
    ports
}

/// TCP-connect-only pre-scan so neighbour ports that refuse (the
/// common case through the reflection route) cost milliseconds and
/// only ports that actually answer are asked to authenticate.
async fn prescan_open_ports(
    spec: &EndpointSpec,
    preferred: u16,
) -> Result<Vec<u16>, AttemptFailure> {
    let deadline = Instant::now() + SCAN_BUDGET;
    let mut open: Vec<u16> = Vec::new();
    for port in candidate_ports(preferred) {
        if open.len() >= SCAN_MAX_OPEN {
            break;
        }
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            break;
        }
        match connect_bound(spec.address, port, spec.bind, SCAN_CONNECT_TIMEOUT.min(left), "RemotePairing").await {
            Ok(stream) => {
                drop(stream);
                open.push(port);
            }
            Err(failure) if failure.is_bind_failure() => return Err(failure),
            Err(_) => {}
        }
    }
    Ok(open)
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
    spec: &EndpointSpec,
    preferred_port: u16,
) -> Result<RsdSession, String> {
    let base_pairing_file = RpPairingFile::from_bytes(pairing_data).map_err(|problem| {
        AttemptFailure::Auth(format!("The saved RemotePairing file is invalid: {problem}"))
            .message()
    })?;
    // iOS 27.2+ requires every RSD handshake sharing this tunnel to use
    // the same host UUID. The RemotePairing identifier is persistent across
    // launches and is therefore safer than the process/hostname default.
    let handshake_uuid = Uuid::parse_str(&base_pairing_file.identifier).map_err(|problem| {
        AttemptFailure::Auth(format!(
            "The saved RemotePairing host identifier is not a UUID: {problem}"
        ))
        .message()
    })?;

    let mut ports_to_try: Vec<u16> = vec![preferred_port];
    let mut scanned = false;
    let mut preferred_failure: Option<AttemptFailure> = None;
    let mut answered_but_not_remote_pairing: Vec<u16> = Vec::new();
    let mut index = 0usize;

    while index < ports_to_try.len() {
        let port = ports_to_try[index];
        index += 1;
        let is_preferred = index == 1;

        // Connect, with one readiness retry on the preferred port: a
        // refusal immediately after a tunnel toggle can mean
        // remotepairingd is still (re)starting, not that the port is
        // permanently wrong. A stale preferred port then falls into
        // the neighbour scan instead of failing the whole operation.
        let stream = match connect_bound(
            spec.address,
            port,
            spec.bind,
            REMOTE_PAIRING_CONNECT_TIMEOUT,
            "RemotePairing",
        )
        .await
        {
            Ok(stream) => stream,
            Err(failure) => {
                let retry = is_preferred
                    && matches!(
                        failure,
                        AttemptFailure::Unavailable { kind: "refused", .. }
                    );
                if failure.is_bind_failure() {
                    return Err(failure.message());
                }
                if retry {
                    tokio::time::sleep(Duration::from_millis(900)).await;
                    match connect_bound(
                        spec.address,
                        port,
                        spec.bind,
                        REMOTE_PAIRING_CONNECT_TIMEOUT,
                        "RemotePairing",
                    )
                    .await
                    {
                        Ok(stream) => stream,
                        Err(second) => {
                            if second.is_bind_failure() {
                                return Err(second.message());
                            }
                            if is_preferred {
                                preferred_failure = Some(second);
                            }
                            if !scanned {
                                scanned = true;
                                match prescan_open_ports(spec, preferred_port).await {
                                    Ok(open) => {
                                        for candidate in open {
                                            if !ports_to_try.contains(&candidate) {
                                                ports_to_try.push(candidate);
                                            }
                                        }
                                    }
                                    Err(bind_failure) => {
                                        return Err(bind_failure.message());
                                    }
                                }
                            }
                            continue;
                        }
                    }
                } else {
                    if is_preferred {
                        preferred_failure = Some(failure);
                    }
                    if !scanned {
                        scanned = true;
                        match prescan_open_ports(spec, preferred_port).await {
                            Ok(open) => {
                                for candidate in open {
                                    if !ports_to_try.contains(&candidate) {
                                        ports_to_try.push(candidate);
                                    }
                                }
                            }
                            Err(bind_failure) => return Err(bind_failure.message()),
                        }
                    }
                    continue;
                }
            }
        };

        let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), "Luna");
        let verify_wait = if is_preferred {
            PAIR_VERIFY_TIMEOUT
        } else {
            Duration::from_secs(7)
        };
        if let Err(failure) = timeout(verify_wait, client.attempt_pair_verify())
            .await
            .map_err(|_| {
                AttemptFailure::Handshake(format!(
                    "RemotePairing handshake timed out on port {port}."
                ))
            })
            .and_then(|result| {
                result.map_err(|problem| {
                    AttemptFailure::Handshake(format!(
                        "RemotePairing handshake failed on port {port}: {problem}"
                    ))
                })
            })
        {
            // Something answered but did not speak RemotePairing (or
            // the preferred port is stale and another service owns
            // it). Keep looking at open neighbours; never treat this
            // as success and never fall back on identity grounds.
            if is_preferred {
                preferred_failure = Some(failure);
            } else {
                answered_but_not_remote_pairing.push(port);
            }
            if !scanned {
                scanned = true;
                match prescan_open_ports(spec, preferred_port).await {
                    Ok(open) => {
                        for candidate in open {
                            if !ports_to_try.contains(&candidate) {
                                ports_to_try.push(candidate);
                            }
                        }
                    }
                    Err(bind_failure) => return Err(bind_failure.message()),
                }
            }
            continue;
        }

        // A service that completed the RemotePairing handshake and
        // then rejects the saved identity is the real service saying
        // no: stop, do not scan further and do not downgrade.
        let mut pairing_file = base_pairing_file.clone();
        let validate_wait = if is_preferred {
            PAIR_VALIDATE_TIMEOUT
        } else {
            Duration::from_secs(10)
        };
        timeout(validate_wait, client.validate_pairing(&mut pairing_file))
            .await
            .map_err(|_| {
                AttemptFailure::Auth(
                    "RemotePairing authentication timed out; the saved identity was not confirmed."
                        .to_string(),
                )
                .message()
            })?
            .map_err(|problem| {
                AttemptFailure::Auth(format!(
                    "The saved pairing identity was rejected on port {port}: {problem}"
                ))
                .message()
            })?;

        let encryption_key = client.encryption_key().to_vec();
        let mut candidates: Vec<(IpAddr, Option<IpAddr>)> = vec![(spec.address, spec.bind)];
        let localhost = IpAddr::V4(Ipv4Addr::LOCALHOST);
        if spec.address != localhost {
            candidates.push((localhost, None));
        }
        let deadline = Instant::now() + DIAL_BUDGET;
        let mut listener_port = timeout(Duration::from_secs(15), client.create_tcp_listener())
            .await
            .map_err(|_| {
                AttemptFailure::Handshake(
                    "The device did not create its authenticated tunnel listener.".to_string(),
                )
                .message()
            })?
            .map_err(|problem| {
                AttemptFailure::Handshake(format!(
                    "Could not create the authenticated tunnel listener: {problem}"
                ))
                .message()
            })?;
        let mut handshakes = 0u32;
        let mut last_error =
            "No Loopback address accepted the authenticated tunnel connection.".to_string();

        'dial: for round in 0..DIAL_MAX_ROUNDS {
            for (host, bind) in &candidates {
                let left = deadline.saturating_duration_since(Instant::now());
                if left.is_zero() { break 'dial; }
                let candidate = SocketAddr::new(*host, listener_port);
                let stream = match connect_bound(
                    *host,
                    listener_port,
                    *bind,
                    DIAL_ATTEMPT_TIMEOUT.min(left),
                    "the authenticated tunnel listener",
                )
                .await
                {
                    Ok(stream) => stream,
                    Err(failure) => {
                        last_error = format!(
                            "Tunnel listener {candidate} did not accept: {}",
                            failure.raw()
                        );
                        continue;
                    }
                };

                handshakes += 1;
                match timeout(
                    Duration::from_secs(20),
                    connect_tls_psk_tunnel_native(stream, &encryption_key),
                ).await {
                    Ok(Ok(tunnel)) => {
                        let (adapter, handshake, summary) =
                            adapter_over_tunnel_async(tunnel, handshake_uuid)
                                .await
                                .map_err(|problem| {
                                    AttemptFailure::Handshake(problem).message()
                                })?;
                        return Ok(RsdSession {
                            adapter,
                            handshake,
                            tunnel: summary,
                            remote_pairing_port: port,
                            bind_address: spec.bind.map(|value| value.to_string()),
                        });
                    }
                    Ok(Err(problem)) => {
                        last_error = format!("TLS-PSK/CDTunnel handshake failed: {problem}")
                    }
                    Err(_) => last_error = "TLS-PSK/CDTunnel handshake timed out.".into(),
                }

                if handshakes >= DIAL_MAX_HANDSHAKES {
                    break 'dial;
                }
                listener_port = timeout(Duration::from_secs(15), client.create_tcp_listener())
                    .await
                    .map_err(|_| {
                        AttemptFailure::Handshake(
                            "The device did not create a replacement tunnel listener."
                                .to_string(),
                        )
                        .message()
                    })?
                    .map_err(|problem| {
                        AttemptFailure::Handshake(format!(
                            "Could not create a replacement tunnel listener: {problem}"
                        ))
                        .message()
                    })?;
                // A listener is consumed by a connection attempt that reaches it.
                // Restart the candidate sweep immediately on the replacement port.
                continue 'dial;
            }
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() || round + 1 == DIAL_MAX_ROUNDS { break; }
            tokio::time::sleep(DIAL_ROUND_DELAY.min(left)).await;
        }

        return Err(AttemptFailure::Handshake(format!(
            "Could not establish the authenticated CDTunnel/RSD connection after {} handshake attempt(s): {}",
            handshakes, last_error
        ))
        .message());
    }

    let failure = preferred_failure.unwrap_or_else(|| AttemptFailure::Unavailable {
        kind: "other",
        message: format!(
            "Could not connect to RemotePairing at {}:{preferred_port}.",
            spec.address
        ),
    });
    let mut note = format!(
        " Neighbouring ports around {preferred_port} and {DEFAULT_REMOTE_PAIRING_PORT} were also checked."
    );
    if !answered_but_not_remote_pairing.is_empty() {
        let ports = answered_but_not_remote_pairing
            .iter()
            .map(u16::to_string)
            .collect::<Vec<_>>()
            .join(", ");
        note.push_str(&format!(
            " Port(s) {ports} answered but did not complete RemotePairing authentication."
        ));
    }
    Err(format!("{}{note}", failure.message()))
}

fn decode_inputs(
    pairing_file_data: *const u8,
    pairing_file_len: usize,
    device_ip: *const c_char,
    out_json: *mut *mut c_char,
) -> Result<(Vec<u8>, EndpointSpec), String> {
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
    // "10.7.0.1" or "10.7.0.1@10.7.0.10" / "10.7.0.1@10.7.1.1" to
    // bind the source to a specific tunnel interface. The exported
    // symbol and signature are unchanged.
    let (address_text, bind) = match ip_text.trim().split_once('@') {
        Some((address, source)) => {
            let bind = source
                .trim()
                .parse::<IpAddr>()
                .map_err(|problem| format!("Invalid Loopback source address: {problem}"))?;
            (address, Some(bind))
        }
        None => (ip_text.trim(), None),
    };
    let address = address_text
        .trim()
        .parse::<IpAddr>()
        .map_err(|problem| format!("Invalid Loopback device address: {problem}"))?;
    Ok((bytes, EndpointSpec { address, bind }))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_rsd_probe(
    pairing_file_data: *const u8,
    pairing_file_len: usize,
    device_ip: *const c_char,
    remote_pairing_port: u16,
    out_json: *mut *mut c_char,
) -> *mut c_char {
    let (bytes, endpoint) = match decode_inputs(pairing_file_data, pairing_file_len, device_ip, out_json) {
        Ok(values) => values,
        Err(problem) => return error(problem),
    };
    let runtime = match tokio::runtime::Builder::new_multi_thread().enable_all().build() {
        Ok(value) => value,
        Err(problem) => return error(format!("Could not start the RSD runtime: {problem}")),
    };
    let result = catch_unwind(AssertUnwindSafe(|| runtime.block_on(async move {
        let session = connect_authenticated_rsd(&bytes, &endpoint, remote_pairing_port).await?;
        let services = session.handshake.services.iter().map(|(name, service)| {
            json!({
                "name": name,
                "port": service.port,
                "entitlement": service.entitlement,
                "uses_remote_xpc": service.uses_remote_xpc
            })
        }).collect::<Vec<_>>();
        Ok::<_, String>(json!({
            "remote_pairing_port": session.remote_pairing_port,
            "bind_address": session.bind_address,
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
    let (pairing, endpoint) = match decode_inputs(pairing_file_data, pairing_file_len, device_ip, out_json) {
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
        let mut session = connect_authenticated_rsd(&pairing, &endpoint, remote_pairing_port).await?;
        timeout(
            Duration::from_secs(300),
            upgrade_bytes_rsd(&mut session.adapter, &mut session.handshake, &ipa, None)
        )
        .await
        .map_err(|_| "The device did not finish installing the IPA within five minutes.".to_string())?
        .map_err(|problem| format!("The device rejected the IPA installation: {problem}"))?;
        Ok::<_, String>(json!({
            "device_ip": endpoint.address.to_string(),
            "result": "installed",
            "remote_pairing_port": session.remote_pairing_port,
            "bind_address": session.bind_address,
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
    let (bytes, endpoint) = match decode_inputs(pairing_file_data, pairing_file_len, device_ip, out_json) {
        Ok(values) => values,
        Err(problem) => return error(problem),
    };
    let runtime = match tokio::runtime::Builder::new_multi_thread().enable_all().build() {
        Ok(value) => value,
        Err(problem) => return error(format!("Could not start the app-inventory runtime: {problem}")),
    };
    let result = catch_unwind(AssertUnwindSafe(|| runtime.block_on(async move {
        let mut session = connect_authenticated_rsd(&bytes, &endpoint, remote_pairing_port).await?;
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
            "device_ip": endpoint.address.to_string(),
            "remote_pairing_port": session.remote_pairing_port,
            "bind_address": session.bind_address,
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn candidate_ports_are_nearest_first_and_exclude_the_preferred_port() {
        let ports = candidate_ports(DEFAULT_REMOTE_PAIRING_PORT);
        assert_eq!(&ports[..4], &[49_153, 49_151, 49_154, 49_150]);
        assert!(!ports.contains(&DEFAULT_REMOTE_PAIRING_PORT));
        assert_eq!(ports.len(), (SCAN_RADIUS as usize) * 2);
    }

    #[test]
    fn candidate_ports_cover_both_a_drifted_and_the_default_port() {
        let ports = candidate_ports(49_200);
        assert_eq!(&ports[..2], &[49_201, 49_199]);
        assert!(ports.contains(&49_153));
        assert!(!ports.contains(&49_200));
        let mut unique = ports.clone();
        unique.sort_unstable();
        unique.dedup();
        assert_eq!(unique.len(), ports.len());
    }

    #[test]
    fn failure_classification_prefixes_are_stable_for_swift() {
        assert!(AttemptFailure::Unavailable {
            kind: "refused",
            message: "x".into(),
        }
        .message()
        .starts_with("luna-unavailable-refused:"));
        assert!(AttemptFailure::Auth("x".into())
            .message()
            .starts_with("luna-auth:"));
        assert!(AttemptFailure::Handshake("x".into())
            .message()
            .starts_with("luna-handshake:"));
    }
}
