use boringtun::{
    noise::{rate_limiter::RateLimiter, Tunn, TunnResult},
    x25519::{PublicKey, StaticSecret},
};
use std::{
    ffi::{c_char, c_void, CString},
    net::{Ipv4Addr, SocketAddr, SocketAddrV4, TcpListener, TcpStream, UdpSocket},
    panic::{catch_unwind, AssertUnwindSafe},
    ptr,
    sync::{
        atomic::{AtomicBool, AtomicU8, Ordering},
        Arc, Mutex, OnceLock,
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

const STATUS_STOPPED: u8 = 0;
const STATUS_READY: u8 = 1;
const STATUS_PORT_TAKEN: u8 = 2;
const STATUS_FAILED: u8 = 3;
const LOOPBACK_CLIENT: [u8; 4] = [10, 7, 0, 10];
const LOOPBACK_DEVICE: [u8; 4] = [10, 7, 0, 1];
const LOOPBACK_PORT: &str = "127.0.0.1:51820";

const CHECK_LOOPS_BACK: i32 = 0;
const CHECK_NOTHING_BACK: i32 = 1;
const CHECK_FAILED: i32 = 2;
const CHECK_INVALID: i32 = -1;

/// Confirm that traffic to the device's Loopback address returns to this
/// iPhone, rather than merely checking that a VPN interface exists.
///
/// The SYN to `device:listener_port` is reflected by the Loopback
/// responder back into the tunnel interface as a new inbound connection
/// from `device`, which this listener accepts. The connecting socket and
/// the listener must be polled concurrently: the old implementation
/// blocked in `connect_timeout` first and only accepted afterwards, so a
/// reflected SYN sitting in the accept queue was never seen whenever the
/// connect side timed out or was reset (which happens while the
/// WireGuard session is being re-handshaked) — a false "traffic does not
/// return to this iPhone" even though it demonstrably had. Success is
/// still strict: only an accepted connection whose peer is exactly the
/// device Loopback address counts, never a bare connect success.
fn check_loopback(device: Ipv4Addr, wait: Duration) -> i32 {
    let listener = match TcpListener::bind((Ipv4Addr::UNSPECIFIED, 0)) {
        Ok(value) => value,
        Err(_) => return CHECK_FAILED,
    };
    let port = match listener.local_addr() {
        Ok(value) => value.port(),
        Err(_) => return CHECK_FAILED,
    };
    if listener.set_nonblocking(true).is_err() {
        return CHECK_FAILED;
    }

    let deadline = Instant::now() + wait;
    let target = SocketAddr::V4(SocketAddrV4::new(device, port));
    // Detached on purpose: dropping the listener at the deadline resets
    // any half-open probe connection, which ends this thread. Its result
    // is deliberately ignored — the accept side is the verdict.
    let _probe = thread::Builder::new()
        .name("luna-loopback-probe".into())
        .spawn(move || {
            let _ = TcpStream::connect_timeout(&target, wait);
        });

    loop {
        match listener.accept() {
            Ok((_connection, peer)) if peer.ip() == target.ip() => return CHECK_LOOPS_BACK,
            Ok(_) => {}
            Err(problem) if problem.kind() == std::io::ErrorKind::WouldBlock => {}
            Err(_) => return CHECK_FAILED,
        }
        if Instant::now() >= deadline {
            return CHECK_NOTHING_BACK;
        }
        thread::sleep(Duration::from_millis(10));
    }
}

/// Safety: device_ip must be null or a NUL-terminated UTF-8 IPv4 address.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_loopback_check(device_ip: *const c_char, wait_ms: i32) -> i32 {
    if device_ip.is_null() {
        return CHECK_INVALID;
    }
    let text = match unsafe { std::ffi::CStr::from_ptr(device_ip) }.to_str() {
        Ok(value) => value,
        Err(_) => return CHECK_INVALID,
    };
    let device = match text.trim().parse::<Ipv4Addr>() {
        Ok(value) => value,
        Err(_) => return CHECK_INVALID,
    };
    let wait = Duration::from_millis(wait_ms.clamp(1, 20_000) as u64);
    catch_unwind(AssertUnwindSafe(|| check_loopback(device, wait)))
        .unwrap_or(CHECK_FAILED)
}

struct WireGuardServer {
    stop: Arc<AtomicBool>,
    status: Arc<AtomicU8>,
    last_error: Arc<Mutex<Option<String>>>,
    worker: Option<JoinHandle<()>>,
}

static SERVER: OnceLock<Mutex<Option<WireGuardServer>>> = OnceLock::new();

fn server_slot() -> &'static Mutex<Option<WireGuardServer>> {
    SERVER.get_or_init(|| Mutex::new(None))
}

fn set_error(target: &Arc<Mutex<Option<String>>>, value: Option<String>) {
    if let Ok(mut guard) = target.lock() {
        *guard = value;
    }
}

fn reflect_ipv4_packet(packet: &mut [u8]) -> bool {
    if packet.len() < 20 || packet[0] >> 4 != 4 {
        return false;
    }
    let header_len = usize::from(packet[0] & 0x0f) * 4;
    if header_len < 20 || packet.len() < header_len {
        return false;
    }
    // The standard profile assigns the tunnel interface 10.7.0.10, but
    // accept any client address inside 10.7.0.0/24 (other than the
    // device address itself) so a profile variant does not silently
    // black-hole every packet. The destination must still be exactly
    // the device Loopback address; swapping source/destination leaves
    // both the IPv4 header checksum and the TCP/UDP pseudo-header sum
    // unchanged, so no checksum fix-up is needed.
    let source = &packet[12..16];
    if source[0..3] != LOOPBACK_CLIENT[0..3]
        || source[3] == LOOPBACK_DEVICE[3]
        || packet[16..20] != LOOPBACK_DEVICE
    {
        return false;
    }
    let (source, destination) = packet[12..20].split_at_mut(4);
    source.swap_with_slice(destination);
    true
}

/// Reflect one decapsulated tunnel packet back to the client, if it is
/// addressed to the device Loopback address.
fn reflect_tunnel_packet(
    packet: &mut [u8],
    tunnel: &mut Tunn,
    socket: &UdpSocket,
    peer: SocketAddr,
    response: &mut [u8],
) {
    if reflect_ipv4_packet(packet) {
        if let TunnResult::WriteToNetwork(packet) = tunnel.encapsulate(packet, response) {
            let _ = socket.send_to(packet, peer);
        }
    }
}

fn run_wireguard(
    mut tunnel: Tunn,
    stop: Arc<AtomicBool>,
    status: Arc<AtomicU8>,
    last_error: Arc<Mutex<Option<String>>>,
) {
    while !stop.load(Ordering::Acquire) {
        let socket = match UdpSocket::bind(LOOPBACK_PORT) {
            Ok(socket) => socket,
            Err(problem) if problem.kind() == std::io::ErrorKind::AddrInUse => {
                status.store(STATUS_PORT_TAKEN, Ordering::Release);
                set_error(&last_error, Some(
                    "UDP port 51820 is already in use. Luna will retry automatically.".into()
                ));
                for _ in 0..30 {
                    if stop.load(Ordering::Acquire) { break; }
                    thread::sleep(Duration::from_millis(100));
                }
                continue;
            }
            Err(problem) => {
                set_error(&last_error, Some(format!("Could not bind WireGuard Loopback: {problem}")));
                status.store(STATUS_FAILED, Ordering::Release);
                return;
            }
        };

        if let Err(problem) = socket.set_read_timeout(Some(Duration::from_millis(200))) {
            set_error(&last_error, Some(format!("Could not configure WireGuard socket: {problem}")));
            status.store(STATUS_FAILED, Ordering::Release);
            return;
        }
        set_error(&last_error, None);
        status.store(STATUS_READY, Ordering::Release);

        let mut encrypted = vec![0u8; 65_535];
        let mut plaintext = vec![0u8; 65_535];
        let mut response = vec![0u8; 65_535];
        let mut last_peer: Option<SocketAddr> = None;
        // Session-recovery bookkeeping. Whenever this responder
        // (re)starts — app foregrounding, identity switch, background
        // pause — it has no WireGuard session, while the WireGuard app
        // still encrypts with the previous session and will not start a
        // new handshake until its rekey timers fire (up to ~2 minutes).
        // Every probe packet was therefore undecryptable and dropped,
        // which read as "traffic does not return to this iPhone". The
        // responder knows the client's public key, so it can initiate
        // the handshake itself the moment undecryptable transport data
        // arrives; the client answers and a fresh session exists within
        // a round trip.
        let mut last_decapsulated: Option<Instant> = None;
        let mut last_handshake_prod: Option<Instant> = None;

        while !stop.load(Ordering::Acquire) {
            match socket.recv_from(&mut encrypted) {
                Ok((length, peer)) => {
                    last_peer = Some(peer);
                    // Transport data (type 4) that fails to decapsulate
                    // means the client is using a session this responder
                    // no longer has. A handshake initiation (type 1)
                    // failing instead means key mismatch (wrong tunnel
                    // identity), where prodding cannot help.
                    let is_transport_data = length >= 4
                        && encrypted[0] == 4
                        && encrypted[1..4] == [0, 0, 0];
                    let result = tunnel.decapsulate(
                        Some(peer.ip()),
                        &encrypted[..length],
                        &mut plaintext,
                    );
                    match result {
                        TunnResult::WriteToNetwork(packet) => {
                            last_decapsulated = Some(Instant::now());
                            let _ = socket.send_to(packet, peer);
                        }
                        TunnResult::WriteToTunnelV4(packet, _) => {
                            last_decapsulated = Some(Instant::now());
                            reflect_tunnel_packet(
                                packet,
                                &mut tunnel,
                                &socket,
                                peer,
                                &mut response,
                            );
                        }
                        TunnResult::Err(_) if is_transport_data => {
                            let session_stale = last_decapsulated
                                .map(|at| at.elapsed() > Duration::from_secs(3))
                                .unwrap_or(true);
                            let prod_due = last_handshake_prod
                                .map(|at| at.elapsed() > Duration::from_secs(2))
                                .unwrap_or(true);
                            if session_stale && prod_due {
                                last_handshake_prod = Some(Instant::now());
                                if let TunnResult::WriteToNetwork(packet) = tunnel
                                    .format_handshake_initiation(&mut response, true)
                                {
                                    let _ = socket.send_to(packet, peer);
                                }
                            }
                        }
                        TunnResult::WriteToTunnelV6(_, _)
                        | TunnResult::Done
                        | TunnResult::Err(_) => {}
                    }

                    // BoringTun can queue more than one packet for a
                    // received datagram (e.g. tunnel packets queued while
                    // a handshake completed); drain all of them instead
                    // of dropping queued tunnel traffic.
                    loop {
                        match tunnel.decapsulate(None, &[], &mut plaintext) {
                            TunnResult::WriteToNetwork(packet) => {
                                last_decapsulated = Some(Instant::now());
                                let _ = socket.send_to(packet, peer);
                            }
                            TunnResult::WriteToTunnelV4(packet, _) => {
                                last_decapsulated = Some(Instant::now());
                                reflect_tunnel_packet(
                                    packet,
                                    &mut tunnel,
                                    &socket,
                                    peer,
                                    &mut response,
                                );
                            }
                            TunnResult::WriteToTunnelV6(_, _) => {}
                            TunnResult::Done | TunnResult::Err(_) => break,
                        }
                    }
                }
                Err(problem)
                    if problem.kind() == std::io::ErrorKind::WouldBlock
                        || problem.kind() == std::io::ErrorKind::TimedOut => {}
                Err(problem) => {
                    set_error(&last_error, Some(format!("WireGuard UDP receive failed: {problem}")));
                    status.store(STATUS_FAILED, Ordering::Release);
                    return;
                }
            }

            if let TunnResult::WriteToNetwork(packet) = tunnel.update_timers(&mut response) {
                if let Some(peer) = last_peer {
                    let _ = socket.send_to(packet, peer);
                }
            }
        }
        break;
    }
    status.store(STATUS_STOPPED, Ordering::Release);
}

fn stop_existing() {
    let old = server_slot().lock().ok().and_then(|mut slot| slot.take());
    if let Some(mut old) = old {
        old.stop.store(true, Ordering::Release);
        if let Some(worker) = old.worker.take() {
            let _ = worker.join();
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_wireguard_start(
    server_private_key: *const u8,
    client_public_key: *const u8,
) -> *mut c_char {
    // A panic must never unwind across the C ABI into Swift.
    match catch_unwind(AssertUnwindSafe(|| unsafe {
        luna_wireguard_start_inner(server_private_key, client_public_key)
    })) {
        Ok(result) => result,
        Err(_) => CString::new("WireGuard Loopback stopped on an internal error.")
            .unwrap()
            .into_raw(),
    }
}

unsafe fn luna_wireguard_start_inner(
    server_private_key: *const u8,
    client_public_key: *const u8,
) -> *mut c_char {
    if server_private_key.is_null() || client_public_key.is_null() {
        return CString::new("WireGuard keys were not provided.").unwrap().into_raw();
    }

    let mut server_private = [0u8; 32];
    let mut client_public = [0u8; 32];
    unsafe {
        ptr::copy_nonoverlapping(server_private_key, server_private.as_mut_ptr(), 32);
        ptr::copy_nonoverlapping(client_public_key, client_public.as_mut_ptr(), 32);
    }

    stop_existing();

    let server_secret = StaticSecret::from(server_private);
    let server_public = PublicKey::from(&server_secret);
    let peer_public = PublicKey::from(client_public);
    let rate_limiter = Arc::new(RateLimiter::new(&server_public, 100));
    let tunnel = Tunn::new(
        server_secret,
        peer_public,
        None,
        None,
        0,
        Some(rate_limiter),
    );

    let stop = Arc::new(AtomicBool::new(false));
    let status = Arc::new(AtomicU8::new(STATUS_STOPPED));
    let last_error = Arc::new(Mutex::new(None));
    let thread_stop = Arc::clone(&stop);
    let thread_status = Arc::clone(&status);
    let thread_error = Arc::clone(&last_error);

    let worker = match thread::Builder::new()
        .name("luna-wireguard-loopback".into())
        .spawn(move || run_wireguard(tunnel, thread_stop, thread_status, thread_error))
    {
        Ok(worker) => worker,
        Err(problem) => {
            return CString::new(format!("Could not start WireGuard worker: {problem}"))
                .unwrap()
                .into_raw();
        }
    };

    let server = WireGuardServer { stop, status, last_error, worker: Some(worker) };
    if let Ok(mut slot) = server_slot().lock() {
        *slot = Some(server);
    } else {
        return CString::new("WireGuard server state is unavailable.").unwrap().into_raw();
    }
    ptr::null_mut()
}

#[unsafe(no_mangle)]
pub extern "C" fn luna_wireguard_stop() {
    let _ = catch_unwind(AssertUnwindSafe(stop_existing));
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn luna_wireguard_status(out_error: *mut *mut c_char) -> u8 {
    catch_unwind(AssertUnwindSafe(|| unsafe {
        luna_wireguard_status_inner(out_error)
    }))
    .unwrap_or(STATUS_FAILED)
}

unsafe fn luna_wireguard_status_inner(out_error: *mut *mut c_char) -> u8 {
    if !out_error.is_null() {
        unsafe { *out_error = ptr::null_mut(); }
    }
    let guard = match server_slot().lock() {
        Ok(guard) => guard,
        Err(_) => return STATUS_FAILED,
    };
    let Some(server) = guard.as_ref() else { return STATUS_STOPPED; };
    if !out_error.is_null() {
        if let Ok(error) = server.last_error.lock() {
            if let Some(message) = error.as_ref() {
                if let Ok(value) = CString::new(message.as_str()) {
                    unsafe { *out_error = value.into_raw(); }
                }
            }
        }
    }
    server.status.load(Ordering::Acquire)
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reflection_swaps_only_the_expected_ipv4_addresses() {
        let mut packet = vec![0u8; 40];
        packet[0] = 0x45;
        packet[12..16].copy_from_slice(&LOOPBACK_CLIENT);
        packet[16..20].copy_from_slice(&LOOPBACK_DEVICE);
        packet[20..24].copy_from_slice(&[0x30, 0x39, 0x01, 0xbb]);
        let ports = packet[20..24].to_vec();

        assert!(reflect_ipv4_packet(&mut packet));
        assert_eq!(&packet[12..16], &LOOPBACK_DEVICE);
        assert_eq!(&packet[16..20], &LOOPBACK_CLIENT);
        assert_eq!(&packet[20..24], ports.as_slice());
    }

    #[test]
    fn loopback_check_accepts_a_connection_that_returns_from_the_target_address() {
        assert_eq!(
            check_loopback(Ipv4Addr::LOCALHOST, Duration::from_secs(1)),
            CHECK_LOOPS_BACK
        );
    }

    #[test]
    fn reflection_rejects_non_ipv4_and_unexpected_addresses() {
        let mut non_ipv4 = vec![0u8; 40];
        non_ipv4[0] = 0x60;
        assert!(!reflect_ipv4_packet(&mut non_ipv4));

        let mut other_route = vec![0u8; 40];
        other_route[0] = 0x45;
        other_route[12..16].copy_from_slice(&[10, 7, 1, 11]);
        other_route[16..20].copy_from_slice(&LOOPBACK_DEVICE);
        assert!(!reflect_ipv4_packet(&mut other_route));

        // A packet already claiming to come from the device address is
        // not reflected back onto itself.
        let mut from_device = vec![0u8; 40];
        from_device[0] = 0x45;
        from_device[12..16].copy_from_slice(&LOOPBACK_DEVICE);
        from_device[16..20].copy_from_slice(&LOOPBACK_DEVICE);
        assert!(!reflect_ipv4_packet(&mut from_device));
    }

    #[test]
    fn reflection_accepts_other_client_addresses_in_the_loopback_subnet() {
        let mut packet = vec![0u8; 40];
        packet[0] = 0x45;
        packet[12..16].copy_from_slice(&[10, 7, 0, 11]);
        packet[16..20].copy_from_slice(&LOOPBACK_DEVICE);
        assert!(reflect_ipv4_packet(&mut packet));
        assert_eq!(&packet[12..16], &LOOPBACK_DEVICE);
        assert_eq!(&packet[16..20], &[10, 7, 0, 11]);
    }
}
