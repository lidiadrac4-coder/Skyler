//! Classic Lockdown transport for imported computer-created pairing records.
//!
//! This path is intentionally separate from iOS 27 RemotePairing/RSD. A
//! RemotePairing file cannot authenticate lockdownd; only a classic pairing
//! record can start the Lockdown TLS session.

use idevice::{
    Idevice, IdeviceService,
    pairing_file::PairingFile,
    services::{
        afc::{AfcClient, opcode::AfcFopenMode},
        installation_proxy::InstallationProxyClient,
        lockdown::LockdownClient,
    },
};
use serde_json::{Value as JsonValue, json};
use std::{
    ffi::{CStr, CString, c_char},
    io::ErrorKind,
    net::{Ipv4Addr, SocketAddr},
    panic::{catch_unwind, AssertUnwindSafe},
    ptr,
};
use tokio::{
    net::{TcpSocket, TcpStream},
    runtime::Builder,
    time::{Duration, timeout},
};

fn error(message: impl ToString) -> *mut c_char {
    CString::new(message.to_string().replace('\0', ""))
        .unwrap_or_else(|_| CString::new("Unknown Lockdown error").unwrap())
        .into_raw()
}


/// Parse "10.7.0.1" or "10.7.0.1@10.7.0.10" / "10.7.0.1@10.7.1.1".
/// The bind address selects the WireGuard versus LocalDevVPN route
/// when both tunnels are up. Exported symbols/signatures unchanged.
fn parse_endpoint(text: &str) -> Result<(Ipv4Addr, Option<Ipv4Addr>), String> {
    let (address_text, bind) = match text.trim().split_once('@') {
        Some((address, source)) => {
            let bind = source
                .trim()
                .parse::<Ipv4Addr>()
                .map_err(|_| "The Loopback source address is not a valid IPv4 address.".to_string())?;
            (address, Some(bind))
        }
        None => (text.trim(), None),
    };
    let address = address_text
        .trim()
        .parse::<Ipv4Addr>()
        .map_err(|_| "The device address is not a valid IPv4 address.".to_string())?;
    Ok((address, bind))
}

/// Connect with an explicit tunnel source bind. Failures carry the
/// same `luna-unavailable-*` classification as the RemotePairing
/// path so Swift only retries/falls back when no authenticated
/// service was reached.
async fn connect_lockdown(
    address: Ipv4Addr,
    port: u16,
    bind: Option<Ipv4Addr>,
    what: &str,
) -> Result<TcpStream, String> {
    let target = SocketAddr::from((address, port));
    let socket = TcpSocket::new_v4().map_err(|problem| {
        format!("luna-unavailable-other: Could not create a socket for {what} at {target}: {problem}")
    })?;
    if let Some(source) = bind {
        socket.bind(SocketAddr::from((source, 0))).map_err(|problem| {
            format!(
                "luna-unavailable-bind: Could not bind the tunnel source address {source} to reach {what} at {target} (that tunnel may have dropped): {problem}"
            )
        })?;
    }
    match timeout(Duration::from_secs(8), socket.connect(target)).await {
        Ok(Ok(stream)) => Ok(stream),
        Ok(Err(problem)) => {
            let kind = match problem.kind() {
                ErrorKind::ConnectionRefused => "refused",
                ErrorKind::TimedOut => "timeout",
                ErrorKind::AddrNotAvailable => "bind",
                _ => "other",
            };
            Err(format!(
                "luna-unavailable-{kind}: Could not connect to {what} at {target}: {problem}"
            ))
        }
        Err(_) => Err(format!(
            "luna-unavailable-timeout: Timed out connecting to {what} at {target}."
        )),
    }
}

fn app_json(bundle_id: String, info: plist::Value) -> JsonValue {
    let dictionary = info.as_dictionary();
    let field = |key: &str| dictionary
        .and_then(|values| values.get(key))
        .and_then(plist::Value::as_string)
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
}

async fn list_apps(pairing_data: &[u8], address: Ipv4Addr, bind: Option<Ipv4Addr>) -> Result<JsonValue, String> {
    let pairing = PairingFile::from_bytes(pairing_data)
        .map_err(|problem| format!("luna-auth: The imported Lockdown pairing record is invalid: {problem}"))?;

    let lockdown_stream = connect_lockdown(address, LockdownClient::LOCKDOWND_PORT, bind, "the device's Lockdown service").await?;

    let mut lockdown = LockdownClient::new(Idevice::new(
        Box::new(lockdown_stream),
        "Luna classic Lockdown",
    ));
    let legacy_tls = timeout(Duration::from_secs(20), lockdown.start_session(&pairing))
        .await
        .map_err(|_| "luna-auth: Timed out authenticating the imported Lockdown pairing record.".to_string())?
        .map_err(|problem| format!("luna-auth: Lockdown authentication failed: {problem}"))?;

    let udid = timeout(
        Duration::from_secs(10),
        lockdown.get_value(Some("UniqueDeviceID"), None),
    )
    .await
    .map_err(|_| "Timed out reading the device identifier.".to_string())?
    .map_err(|problem| format!("Could not read the device identifier: {problem}"))?
    .as_string()
    .map(str::to_owned)
    .or_else(|| pairing.udid.clone())
    .unwrap_or_else(|| "unknown".to_string());

    let (port, use_ssl) = timeout(
        Duration::from_secs(15),
        lockdown.start_service("com.apple.mobile.installation_proxy"),
    )
    .await
    .map_err(|_| "Timed out starting installation_proxy.".to_string())?
    .map_err(|problem| format!("Could not start installation_proxy: {problem}"))?;

    let service_stream = connect_lockdown(address, port, bind, "installation_proxy").await?;

    let mut service_device = Idevice::new(
        Box::new(service_stream),
        "Luna classic installation_proxy",
    );
    if use_ssl {
        timeout(
            Duration::from_secs(20),
            service_device.start_session(&pairing, legacy_tls),
        )
        .await
        .map_err(|_| "Timed out securing the installation_proxy connection.".to_string())?
        .map_err(|problem| format!("Could not secure the installation_proxy connection: {problem}"))?;
    }

    let mut installation = InstallationProxyClient::new(service_device);
    let apps = timeout(
        Duration::from_secs(45),
        installation.get_apps(Some("User"), None),
    )
    .await
    .map_err(|_| "Installed-app inventory timed out.".to_string())?
    .map_err(|problem| format!("installation_proxy could not list installed apps: {problem}"))?;

    let mut inventory = apps
        .into_iter()
        .map(|(bundle_id, info)| app_json(bundle_id, info))
        .collect::<Vec<_>>();
    inventory.sort_by(|left, right| {
        left["bundle_id"].as_str().unwrap_or("").cmp(right["bundle_id"].as_str().unwrap_or(""))
    });

    let _ = timeout(Duration::from_secs(3), lockdown.stop_session()).await;
    Ok(json!({
        "device_ip": address.to_string(),
        "device_udid": udid,
        "inventory_source": "classic Lockdown / com.apple.mobile.installation_proxy",
        "apps": inventory
    }))
}

/// Lists user-installed apps using an imported classic Lockdown pairing file.
///
/// Safety: the byte and address pointers must refer to valid NUL-terminated
/// inputs for the duration of this call; out_json must be writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_lockdown_list_apps(
    pairing_file_data: *const u8,
    pairing_file_len: usize,
    device_ip: *const c_char,
    out_json: *mut *mut c_char,
) -> *mut c_char {
    if pairing_file_data.is_null()
        || pairing_file_len == 0
        || pairing_file_len > 2_000_000
        || device_ip.is_null()
        || out_json.is_null()
    {
        return error("Invalid classic Lockdown inventory arguments.");
    }
    let bytes = unsafe { std::slice::from_raw_parts(pairing_file_data, pairing_file_len) }.to_vec();
    let address_text = match unsafe { CStr::from_ptr(device_ip) }.to_str() {
        Ok(value) => value.to_owned(),
        Err(_) => return error("The device address is not valid UTF-8."),
    };
    let (address, bind) = match parse_endpoint(&address_text) {
        Ok(value) => value,
        Err(problem) => return error(problem),
    };

    let runtime = match Builder::new_multi_thread().enable_all().build() {
        Ok(value) => value,
        Err(problem) => return error(format!("Could not start the Lockdown runtime: {problem}")),
    };
    let result = catch_unwind(AssertUnwindSafe(|| {
        runtime.block_on(list_apps(&bytes, address, bind))
    }));

    match result {
        Ok(Ok(value)) => match CString::new(value.to_string()) {
            Ok(value) => {
                unsafe { *out_json = value.into_raw(); }
                ptr::null_mut()
            }
            Err(_) => error("Could not encode the Lockdown app inventory."),
        },
        Ok(Err(problem)) => error(problem),
        Err(_) => error("Classic Lockdown inventory stopped on an internal protocol error."),
    }
}


/// Installs a pre-signed IPA using the classic Lockdown route (iOS 17–26).
/// The IPA is staged through AFC and installed through installation_proxy.
/// This does not sign an unsigned IPA; iOS still validates its embedded signature.
async fn install_ipa(pairing_data: &[u8], address: Ipv4Addr, bind: Option<Ipv4Addr>, ipa: &[u8]) -> Result<JsonValue, String> {
    let pairing = PairingFile::from_bytes(pairing_data)
        .map_err(|problem| format!("luna-auth: The imported Lockdown pairing record is invalid: {problem}"))?;
    let staging_path = format!("PublicStaging/Luna-{}.ipa", uuid::Uuid::new_v4());

    // Establish a separately authenticated AFC service session and upload the IPA.
    let afc_stream = connect_lockdown(address, LockdownClient::LOCKDOWND_PORT, bind, "Lockdown before IPA upload").await?;
    let mut afc_lockdown = LockdownClient::new(Idevice::new(
        Box::new(afc_stream),
        "Luna classic Lockdown AFC",
    ));
    let afc_tls = timeout(Duration::from_secs(20), afc_lockdown.start_session(&pairing))
        .await
        .map_err(|_| "luna-auth: Timed out authenticating the Lockdown AFC session.".to_string())?
        .map_err(|problem| format!("luna-auth: Lockdown AFC authentication failed: {problem}"))?;
    let (afc_port, afc_ssl) = timeout(
        Duration::from_secs(15),
        afc_lockdown.start_service("com.apple.afc"),
    )
    .await
    .map_err(|_| "Timed out starting the AFC upload service.".to_string())?
    .map_err(|problem| format!("Could not start AFC upload service: {problem}"))?;
    let afc_stream = connect_lockdown(address, afc_port, bind, "the AFC upload service").await?;
    let mut afc_device = Idevice::new(Box::new(afc_stream), "Luna classic AFC upload");
    if afc_ssl {
        timeout(
            Duration::from_secs(20),
            afc_device.start_session(&pairing, afc_tls),
        )
        .await
        .map_err(|_| "Timed out securing the AFC upload connection.".to_string())?
        .map_err(|problem| format!("Could not secure the AFC upload connection: {problem}"))?;
    }
    let mut afc = AfcClient::new(afc_device);
    let mut remote_file = timeout(
        Duration::from_secs(20),
        afc.open(&staging_path, AfcFopenMode::WrOnly),
    )
    .await
    .map_err(|_| "Timed out creating the staged IPA on the device.".to_string())?
    .map_err(|problem| format!("Could not create the staged IPA on the device: {problem}"))?;
    timeout(Duration::from_secs(180), remote_file.write_entire(ipa))
        .await
        .map_err(|_| "Timed out uploading the IPA through AFC.".to_string())?
        .map_err(|problem| format!("Could not upload the IPA through AFC: {problem}"))?;
    timeout(Duration::from_secs(20), remote_file.close())
        .await
        .map_err(|_| "Timed out closing the staged IPA file.".to_string())?
        .map_err(|problem| format!("Could not close the staged IPA file: {problem}"))?;
    let _ = timeout(Duration::from_secs(3), afc_lockdown.stop_session()).await;

    // Use a fresh Lockdown session for installation_proxy so the TLS session
    // material is never reused across service connections.
    let install_stream = connect_lockdown(address, LockdownClient::LOCKDOWND_PORT, bind, "Lockdown for installation").await?;
    let mut install_lockdown = LockdownClient::new(Idevice::new(
        Box::new(install_stream),
        "Luna classic Lockdown installation",
    ));
    let install_tls = timeout(Duration::from_secs(20), install_lockdown.start_session(&pairing))
        .await
        .map_err(|_| "luna-auth: Timed out authenticating the installation session.".to_string())?
        .map_err(|problem| format!("luna-auth: Lockdown installation authentication failed: {problem}"))?;
    let (install_port, install_ssl) = timeout(
        Duration::from_secs(15),
        install_lockdown.start_service("com.apple.mobile.installation_proxy"),
    )
    .await
    .map_err(|_| "Timed out starting installation_proxy.".to_string())?
    .map_err(|problem| format!("Could not start installation_proxy: {problem}"))?;
    let install_stream = connect_lockdown(address, install_port, bind, "installation_proxy").await?;
    let mut install_device = Idevice::new(
        Box::new(install_stream),
        "Luna classic installation_proxy",
    );
    if install_ssl {
        timeout(
            Duration::from_secs(20),
            install_device.start_session(&pairing, install_tls),
        )
        .await
        .map_err(|_| "Timed out securing installation_proxy.".to_string())?
        .map_err(|problem| format!("Could not secure installation_proxy: {problem}"))?;
    }
    let mut installation = InstallationProxyClient::new(install_device);
    let install_result = match timeout(
        Duration::from_secs(300),
        installation.upgrade(&staging_path, None),
    )
    .await
    {
        Ok(Ok(())) => Ok(()),
        Ok(Err(problem)) => Err(format!("The device rejected the IPA installation: {problem}")),
        Err(_) => Err("The device did not finish installing the IPA within five minutes.".to_string()),
    };

    let _ = timeout(Duration::from_secs(3), install_lockdown.stop_session()).await;
    // Always attempt cleanup, including after a device-side install error or timeout.
    let _ = timeout(Duration::from_secs(10), afc.remove(&staging_path)).await;
    install_result?;

    Ok(json!({
        "device_ip": address.to_string(),
        "result": "installed",
        "transport": "classic Lockdown / AFC / installation_proxy"
    }))
}

/// Installs a pre-signed IPA over classic Lockdown. Unsigned IPAs are rejected
/// by iOS; signing/provisioning must be completed before this operation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_lockdown_install_ipa(
    pairing_file_data: *const u8,
    pairing_file_len: usize,
    device_ip: *const c_char,
    ipa_data: *const u8,
    ipa_len: usize,
    out_json: *mut *mut c_char,
) -> *mut c_char {
    if pairing_file_data.is_null()
        || pairing_file_len == 0
        || pairing_file_len > 2_000_000
        || device_ip.is_null()
        || ipa_data.is_null()
        || ipa_len < 4
        || ipa_len > 1_500_000_000
        || out_json.is_null()
    {
        return error("Invalid classic Lockdown installation arguments.");
    }
    unsafe { *out_json = ptr::null_mut(); }
    let pairing = unsafe { std::slice::from_raw_parts(pairing_file_data, pairing_file_len) }.to_vec();
    let ipa = unsafe { std::slice::from_raw_parts(ipa_data, ipa_len) }.to_vec();
    let address_text = match unsafe { CStr::from_ptr(device_ip) }.to_str() {
        Ok(value) => value.to_owned(),
        Err(_) => return error("The device address is not valid UTF-8."),
    };
    let (address, bind) = match parse_endpoint(&address_text) {
        Ok(value) => value,
        Err(problem) => return error(problem),
    };
    let runtime = match Builder::new_multi_thread().enable_all().build() {
        Ok(value) => value,
        Err(problem) => return error(format!("Could not start the Lockdown install runtime: {problem}")),
    };
    let result = catch_unwind(AssertUnwindSafe(|| {
        runtime.block_on(install_ipa(&pairing, address, bind, &ipa))
    }));
    match result {
        Ok(Ok(value)) => match CString::new(value.to_string()) {
            Ok(value) => {
                unsafe { *out_json = value.into_raw(); }
                ptr::null_mut()
            }
            Err(_) => error("Could not encode the Lockdown installation result."),
        },
        Ok(Err(problem)) => error(problem),
        Err(_) => error("Classic Lockdown installation stopped on an internal protocol error."),
    }
}
