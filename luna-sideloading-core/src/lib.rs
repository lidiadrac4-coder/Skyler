//! Luna's independent iOS 27 self-pairing bridge.
//!
//! The RemotePairing protocol implementation comes from the MIT-licensed
//! upstream idevice crate. This crate owns Luna's C ABI, persistence boundary,
//! and socket lifecycle; it does not include SideInstaller source code.

mod lockdown;
mod rsd;
mod wireguard;

use idevice::remote_pairing::errors::RemotePairingError;
use idevice::remote_pairing::{PairableHost, PairableHostInfo, RpPairingFile, RpPairingSocket};
use tokio::net::TcpListener;
use tokio::sync::{oneshot, watch};
use std::{
    collections::BTreeMap,
    ffi::{CStr, CString, c_char, c_void},
    net::{IpAddr, Ipv6Addr, SocketAddr, TcpStream as StdTcpStream},
    os::fd::FromRawFd,
    ptr,
    time::Duration,
};

pub struct LunaPairingState {
    pairing_file: RpPairingFile,
    host_info: PairableHostInfo,
}

type PinCallback = Option<extern "C" fn(pin: *const c_char, context: *mut c_void)>;

struct PinContext(*mut c_void);
unsafe impl Send for PinContext {}

fn error(message: impl ToString) -> *mut c_char {
    CString::new(message.to_string().replace('\0', ""))
        .unwrap_or_else(|_| CString::new("Unknown pairing error").unwrap())
        .into_raw()
}

fn boxed_bytes(bytes: Vec<u8>, out: *mut *mut u8, len: *mut usize) {
    let boxed = bytes.into_boxed_slice();
    unsafe {
        *len = boxed.len();
        *out = Box::into_raw(boxed) as *mut u8;
    }
}

unsafe fn input_bytes<'a>(data: *const u8, len: usize) -> Result<&'a [u8], String> {
    if len == 0 {
        return Ok(&[]);
    }
    if data.is_null() || len > 2_000_000 {
        return Err("Invalid or oversized pairing data.".into());
    }
    Ok(unsafe { std::slice::from_raw_parts(data, len) })
}

/// Prepare the host identity and Bonjour TXT records. Existing RPPairing
/// credentials and the host altIRK are reused so a re-pair does not silently
/// invalidate a previously trusted host identity.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_pairing_prepare(
    name: *const c_char,
    model: *const c_char,
    existing_pairing_data: *const u8,
    existing_pairing_len: usize,
    existing_host_alt_irk: *const u8,
    existing_host_alt_irk_len: usize,
    out_state: *mut *mut LunaPairingState,
    out_service_id: *mut *mut c_char,
    out_txt_json: *mut *mut c_char,
    out_pairing_data: *mut *mut u8,
    out_pairing_len: *mut usize,
    out_host_alt_irk: *mut u8,
) -> *mut c_char {
    // A panic must never unwind across the C ABI into Swift.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| unsafe {
        luna_pairing_prepare_inner(
            name, model, existing_pairing_data, existing_pairing_len,
            existing_host_alt_irk, existing_host_alt_irk_len, out_state,
            out_service_id, out_txt_json, out_pairing_data, out_pairing_len,
            out_host_alt_irk,
        )
    })) {
        Ok(result) => result,
        Err(_) => error("Pairing preparation stopped on an internal error."),
    }
}

unsafe fn luna_pairing_prepare_inner(
    name: *const c_char,
    model: *const c_char,
    existing_pairing_data: *const u8,
    existing_pairing_len: usize,
    existing_host_alt_irk: *const u8,
    existing_host_alt_irk_len: usize,
    out_state: *mut *mut LunaPairingState,
    out_service_id: *mut *mut c_char,
    out_txt_json: *mut *mut c_char,
    out_pairing_data: *mut *mut u8,
    out_pairing_len: *mut usize,
    out_host_alt_irk: *mut u8,
) -> *mut c_char {
    if name.is_null() || out_state.is_null() || out_service_id.is_null()
        || out_txt_json.is_null() || out_pairing_data.is_null()
        || out_pairing_len.is_null() || out_host_alt_irk.is_null()
    {
        return error("Invalid pairing preparation arguments.");
    }

    let name = match unsafe { CStr::from_ptr(name) }.to_str() {
        Ok(value) if !value.trim().is_empty() => value,
        _ => return error("The pairing host name is invalid."),
    };
    let model = if model.is_null() {
        "Mac17,7"
    } else {
        match unsafe { CStr::from_ptr(model) }.to_str() {
            Ok(value) if !value.trim().is_empty() => value,
            _ => return error("The pairing host model is invalid."),
        }
    };

    let existing = match unsafe { input_bytes(existing_pairing_data, existing_pairing_len) } {
        Ok(value) => value,
        Err(message) => return error(message),
    };
    let mut pairing_file = if existing.is_empty() {
        let mut generated = RpPairingFile::generate(name);
        // generate() derives the identifier deterministically from the
        // host name (UUIDv3 of "Luna"), so every Luna install — and
        // every earlier failed attempt on this phone — presents the
        // SAME host identity with different keys. iOS then treats it
        // as the stale known host (pair-verify / not listed) instead
        // of a new pairable host. Use a unique identifier; Swift
        // persists the prepared record, so it stays stable after.
        generated.identifier = uuid::Uuid::new_v4().to_string();
        generated
    } else {
        match RpPairingFile::from_bytes(existing) {
            Ok(value) => value,
            Err(problem) => return error(format!("Stored RemotePairing file is invalid: {problem}")),
        }
    };

    if pairing_file.alt_irk.is_none() {
        // Stored but never paired: if it still carries the old
        // deterministic "Luna" identifier, rotate it once. The
        // prepared record is persisted before running, so the new
        // identifier is the stable one from here on.
        let deterministic = uuid::Uuid::new_v3(&uuid::Uuid::NAMESPACE_DNS, name.as_bytes()).to_string();
        if pairing_file.identifier == deterministic {
            pairing_file.identifier = uuid::Uuid::new_v4().to_string();
        }
    }

    // Clear the previously paired peer's altIRK before a new pair-setup.
    // The host's own altIRK is persisted separately and reused below.
    pairing_file.alt_irk = None;

    let mut host_info = PairableHostInfo::generate(name, model);
    // Present the host's stable identifier as its peerInfo identity too,
    // rather than generate()'s empty strings: pair-setup succeeds either
    // way, but iOS keeps an identity-less host out of its paired-computers
    // list, so the user sees "paired" in Luna but nothing in Settings.
    host_info.identifier = pairing_file.identifier.clone();
    // UDID is a device UDID field, not a UUID: sending the host UUID
    // there makes iOS treat the peer as a malformed/known device.
    // Upstream pairs successfully with it empty.
    host_info.udid = String::new();
    if existing_host_alt_irk_len != 0 {
        if existing_host_alt_irk.is_null() || existing_host_alt_irk_len != 16 {
            return error("Stored host identity has an invalid altIRK length.");
        }
        let bytes = unsafe { std::slice::from_raw_parts(existing_host_alt_irk, 16) };
        host_info.alt_irk.copy_from_slice(bytes);
    }

    let service_id = match CString::new(pairing_file.identifier.clone()) {
        Ok(value) => value,
        Err(_) => return error("The pairing service identifier is invalid."),
    };
    let records: BTreeMap<String, String> = host_info
        .mdns_txt_records(&pairing_file.identifier)
        .into_iter()
        .collect();
    let txt_json = match serde_json::to_string(&records) {
        Ok(json) => match CString::new(json) {
            Ok(value) => value,
            Err(_) => return error("Could not encode Bonjour TXT records."),
        },
        Err(problem) => return error(format!("Could not encode Bonjour TXT records: {problem}")),
    };

    let initial_bytes = pairing_file.to_bytes();
    let host_alt_irk = host_info.alt_irk;
    let state = Box::new(LunaPairingState { pairing_file, host_info });

    unsafe {
        ptr::copy_nonoverlapping(host_alt_irk.as_ptr(), out_host_alt_irk, 16);
        *out_state = Box::into_raw(state);
        *out_service_id = service_id.into_raw();
        *out_txt_json = txt_json.into_raw();
    }
    boxed_bytes(initial_bytes, out_pairing_data, out_pairing_len);
    ptr::null_mut()
}

/// Accept the device-initiated iOS 27 RemotePairing handshake on an already
/// accepted TCP socket. The caller owns fd; this function duplicates it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_pairing_accept_fd(
    state: *mut LunaPairingState,
    fd: i32,
    pin_callback: PinCallback,
    pin_context: *mut c_void,
    out_pairing_data: *mut *mut u8,
    out_pairing_len: *mut usize,
    out_peer_json: *mut *mut c_char,
) -> *mut c_char {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| unsafe {
        luna_pairing_accept_fd_inner(
            state, fd, pin_callback, pin_context,
            out_pairing_data, out_pairing_len, out_peer_json,
        )
    })) {
        Ok(result) => result,
        Err(_) => error("Pairing stopped on an internal error."),
    }
}

unsafe fn luna_pairing_accept_fd_inner(
    state: *mut LunaPairingState,
    fd: i32,
    pin_callback: PinCallback,
    pin_context: *mut c_void,
    out_pairing_data: *mut *mut u8,
    out_pairing_len: *mut usize,
    out_peer_json: *mut *mut c_char,
) -> *mut c_char {
    if state.is_null() || fd < 0 || out_pairing_data.is_null()
        || out_pairing_len.is_null() || out_peer_json.is_null()
    {
        return error("Invalid pairing connection arguments.");
    }

    let state = unsafe { &mut *state };
    let duplicate = unsafe { libc::dup(fd) };
    if duplicate < 0 {
        return error(std::io::Error::last_os_error());
    }
    let stream = unsafe { StdTcpStream::from_raw_fd(duplicate) };
    if let Err(problem) = stream.set_nonblocking(true) {
        return error(problem);
    }

    let runtime = match tokio::runtime::Builder::new_current_thread().enable_all().build() {
        Ok(value) => value,
        Err(problem) => return error(format!("Could not start pairing runtime: {problem}")),
    };

    let host_info = state.host_info.clone();
    let mut attempt_file = state.pairing_file.clone();
    let pin_context = PinContext(pin_context);

    let result = runtime.block_on(async move {
        let stream = tokio::net::TcpStream::from_std(stream)
            .map_err(|problem| format!("Could not adopt pairing socket: {problem}"))?;
        let socket = RpPairingSocket::new_device(stream);
        let mut host = PairableHost::new(socket, host_info);
        let (code_shown_tx, code_shown) = tokio::sync::oneshot::channel();
        let conversation = host.accept(&mut attempt_file, move |pin| async move {
            if let Some(callback) = pin_callback {
                if let Ok(pin) = CString::new(pin) {
                    callback(pin.as_ptr(), pin_context.0);
                }
            }
            let _ = code_shown_tx.send(());
        });
        let mut conversation = Box::pin(conversation);
        let result = tokio::select! {
            biased;
            result = &mut conversation => result,
            Ok(()) = code_shown => {
                tokio::time::timeout(std::time::Duration::from_secs(300), &mut conversation)
                    .await
                    .map_err(|_| "timeout: pairing code was not accepted within five minutes".to_string())?
            }
            () = tokio::time::sleep(std::time::Duration::from_secs(30)) => {
                return Err("timeout: device did not request a pairing code within 30 seconds".into());
            }
        };
        drop(conversation);
        let peer = match result {
            Ok(peer) => peer,
            Err(idevice::IdeviceError::RemotePairing(RemotePairingError::SrpAuthFailed)) => {
                return Err("wrong-pin: the pairing code was not accepted; tap Pair with Luna again for a new code".into());
            }
            Err(problem) => return Err(problem.to_string()),
        };
        // host.accept() returning a peer means iOS completed
        // pair-setup/pair-verify and lists Luna as paired in Settings.
        // alt_irk and remotepairing_udid are not both always present
        // (pair-verify against an already-trusted host may return only
        // one), so requiring both falsely reported "not paired" while
        // iOS Settings showed Luna paired. Only a peer with neither
        // piece of evidence is incomplete.
        if attempt_file.alt_irk.is_none() && peer.remotepairing_udid.trim().is_empty() {
            return Err("pairing-incomplete: iOS returned no trusted peer record; Luna is not paired".into());
        }
        Ok::<_, String>((attempt_file, peer))
    });

    match result {
        Ok((updated_file, peer)) => {
            let bytes = updated_file.to_bytes();
            let peer_json = serde_json::json!({
                "name": peer.name,
                "model": peer.model,
                "udid": peer.remotepairing_udid
            });
            let peer_string = match CString::new(peer_json.to_string()) {
                Ok(value) => value,
                Err(_) => return error("Could not encode paired-device details."),
            };
            state.pairing_file = updated_file;
            boxed_bytes(bytes, out_pairing_data, out_pairing_len);
            unsafe { *out_peer_json = peer_string.into_raw(); }
            ptr::null_mut()
        }
        Err(problem) => error(problem),
    }
}


type ReadyCallback = Option<extern "C" fn(
    service_id: *const c_char,
    port: u16,
    txt_json: *const c_char,
    context: *mut c_void,
)>;

struct PairingCallbacks {
    ready: ReadyCallback,
    pin: PinCallback,
    context: *mut c_void,
}
unsafe impl Send for PairingCallbacks {}

struct PairingPinContext(*mut c_void);
unsafe impl Send for PairingPinContext {}

pub struct LunaPairingCancel(watch::Sender<bool>);

#[unsafe(no_mangle)]
pub extern "C" fn luna_pairing_cancel_new() -> *mut LunaPairingCancel {
    let (sender, _) = watch::channel(false);
    Box::into_raw(Box::new(LunaPairingCancel(sender)))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_pairing_cancel_signal(cancel: *const LunaPairingCancel) {
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if !cancel.is_null() {
            unsafe { &*cancel }.0.send_replace(true);
        }
    }));
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_pairing_cancel_free(cancel: *mut LunaPairingCancel) {
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if !cancel.is_null() {
            let _ = unsafe { Box::from_raw(cancel) };
        }
    }));
}

/// Runs the complete SideInstaller-style host lifecycle: Rust binds an IPv6
/// dual-stack listener, Swift advertises its service through Bonjour, and Rust
/// accepts/retries device-initiated RemotePairing sessions until success or
/// cancellation. The setup code callback is called with an empty string after
/// a rejected code, before waiting for the user to tap Pair with Luna again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_pairing_run_host(
    state: *mut LunaPairingState,
    port: u16,
    ready_callback: ReadyCallback,
    pin_callback: PinCallback,
    context: *mut c_void,
    cancel: *const LunaPairingCancel,
    out_pairing_data: *mut *mut u8,
    out_pairing_len: *mut usize,
    out_peer_json: *mut *mut c_char,
) -> *mut c_char {
    if state.is_null() || out_pairing_data.is_null()
        || out_pairing_len.is_null() || out_peer_json.is_null()
    {
        return error("Invalid pairing host arguments.");
    }

    let cancellation = if cancel.is_null() {
        None
    } else {
        Some(unsafe { &*cancel }.0.subscribe())
    };
    let callbacks = PairingCallbacks {
        ready: ready_callback,
        pin: pin_callback,
        context,
    };
    let state = unsafe { &mut *state };
    let pairing_file = state.pairing_file.clone();
    let host_info = state.host_info.clone();

    let runtime = match tokio::runtime::Builder::new_multi_thread().enable_all().build() {
        Ok(value) => value,
        Err(problem) => return error(format!("Could not start the pairing runtime: {problem}")),
    };

    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| runtime.block_on(async move {
        let pairing_file = pairing_file;
        let listener_address = SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), port);
        let listener = TcpListener::bind(listener_address)
            .await
            .map_err(|problem| format!("Could not bind the pairing listener: {problem}"))?;
        let actual_port = listener.local_addr()
            .map_err(|problem| format!("Could not read the pairing listener port: {problem}"))?
            .port();

        let service_id = CString::new(pairing_file.identifier.clone())
            .map_err(|_| "The pairing service identifier is invalid.".to_string())?;
        let records: BTreeMap<String, String> = host_info
            .mdns_txt_records(&pairing_file.identifier)
            .into_iter()
            .collect();
        let txt_json = CString::new(
            serde_json::to_string(&records)
                .map_err(|problem| format!("Could not encode Bonjour TXT records: {problem}"))?
        ).map_err(|_| "Could not encode Bonjour TXT records.".to_string())?;

        if let Some(callback) = callbacks.ready {
            callback(service_id.as_ptr(), actual_port, txt_json.as_ptr(), callbacks.context);
        }

        let mut cancellation = cancellation;
        let cancel_wait = async {
            if let Some(receiver) = cancellation.as_mut() {
                if !*receiver.borrow() {
                    let _ = receiver.wait_for(|cancelled| *cancelled).await;
                }
            } else {
                std::future::pending::<()>().await;
            }
        };
        tokio::pin!(cancel_wait);

        let mut rejected_codes = 0u8;
        loop {
            let (stream, _) = tokio::select! {
                biased;
                () = &mut cancel_wait => return Err("cancelled".to_string()),
                accepted = listener.accept() => accepted
                    .map_err(|problem| format!("Pairing listener failed: {problem}"))?,
            };

            // Each attempt gets a clean copy: a failed/probed
            // connection must not leave partial pair-setup state
            // (alt_irk, keys) in the file the next attempt uses.
            let mut attempt_file = pairing_file.clone();
            attempt_file.alt_irk = None;
            let socket = RpPairingSocket::new_device(stream);
            let mut host = PairableHost::new(socket, host_info.clone());
            let (code_shown_tx, code_shown) = oneshot::channel();
            let pin_callback = callbacks.pin;
            let pin_context = PairingPinContext(callbacks.context);
            // Accept into attempt_file itself: checking/serialising a
            // different clone than the one accept() mutated meant
            // alt_irk was always missing here, so every successful
            // pairing (Luna listed as paired in iOS Settings) was
            // reported pairing-incomplete and never persisted.
            let conversation = host.accept(&mut attempt_file, move |pin| async move {
                if let Some(callback) = pin_callback {
                    if let Ok(pin) = CString::new(pin) {
                        callback(pin.as_ptr(), pin_context.0);
                    }
                }
                let _ = code_shown_tx.send(());
            });
            let mut conversation = Box::pin(conversation);

            let response = tokio::select! {
                biased;
                () = &mut cancel_wait => return Err("cancelled".to_string()),
                response = &mut conversation => response,
                Ok(()) = code_shown => {
                    tokio::select! {
                        biased;
                        () = &mut cancel_wait => return Err("cancelled".to_string()),
                        response = tokio::time::timeout(Duration::from_secs(300), &mut conversation) => {
                            match response {
                                Ok(response) => response,
                                Err(_) => return Err("timeout: pairing code was not accepted within five minutes".to_string()),
                            }
                        }
                    }
                }
                () = tokio::time::sleep(Duration::from_secs(30)) => {
                    return Err("timeout: device did not request a pairing code within 30 seconds".to_string());
                }
            };

            drop(conversation);
            match response {
                Ok(peer) => {
                    // A returned peer means iOS paired/trusts Luna
                    // (Settings lists it). alt_irk / remotepairing_udid
                    // are not both always present, especially on
                    // pair-verify with an already-trusted host; accept
                    // either as peer evidence and persist the record.
                    if attempt_file.alt_irk.is_none() && peer.remotepairing_udid.trim().is_empty() {
                        return Err("pairing-incomplete: iOS returned no trusted peer record; Luna is not paired".to_string());
                    }
                    let peer_json = serde_json::json!({
                        "name": peer.name,
                        "model": peer.model,
                        "udid": peer.remotepairing_udid
                    });
                    let peer_json = CString::new(peer_json.to_string())
                        .map_err(|_| "Could not encode paired-device details.".to_string())?;
                    let bytes = attempt_file.to_bytes();
                    state.pairing_file = attempt_file;
                    return Ok((bytes, peer_json));
                }
                Err(idevice::IdeviceError::RemotePairing(RemotePairingError::SrpAuthFailed)) => {
                    rejected_codes += 1;
                    if let Some(callback) = callbacks.pin {
                        let empty = c"";
                        callback(empty.as_ptr(), callbacks.context);
                    }
                    if rejected_codes >= 5 {
                        return Err("wrong-pin: five incorrect pairing codes were entered".to_string());
                    }
                }
                Err(problem) => {
                    // iOS probes/reconnects during discovery; one
                    // dropped or pair-verify connection must not kill
                    // the whole pairing session. Keep listening.
                    rejected_codes += 1;
                    if rejected_codes >= 8 {
                        return Err(format!("RemotePairing failed: {problem}"));
                    }
                    continue;
                }
            }
        }
    })));

    match result {
        Ok(Ok((bytes, peer_json))) => {
            boxed_bytes(bytes, out_pairing_data, out_pairing_len);
            unsafe { *out_peer_json = peer_json.into_raw(); }
            ptr::null_mut()
        }
        Ok(Err(problem)) => error(problem),
        Err(_) => error("Pairing stopped on an internal error."),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_pairing_state_free(state: *mut LunaPairingState) {
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if !state.is_null() {
            let _ = unsafe { Box::from_raw(state) };
        }
    }));
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_pairing_string_free(value: *mut c_char) {
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if !value.is_null() {
            let _ = unsafe { CString::from_raw(value) };
        }
    }));
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_pairing_bytes_free(data: *mut u8, len: usize) {
    let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if !data.is_null() {
            let slice = ptr::slice_from_raw_parts_mut(data, len);
            let _ = unsafe { Box::from_raw(slice) };
        }
    }));
}
