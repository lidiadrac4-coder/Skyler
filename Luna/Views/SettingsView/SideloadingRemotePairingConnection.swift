import Combine
import Foundation

@_silgen_name("luna_rsd_probe")
private func lunaRSDProbe(
    _ pairingFileData: UnsafePointer<UInt8>?,
    _ pairingFileLength: Int,
    _ deviceIP: UnsafePointer<CChar>,
    _ remotePairingPort: UInt16,
    _ outJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("luna_lockdown_list_apps")
private func lunaLockdownListApps(
    _ pairingFileData: UnsafePointer<UInt8>?,
    _ pairingFileLength: Int,
    _ deviceIP: UnsafePointer<CChar>,
    _ outJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("luna_lockdown_install_ipa")
private func lunaLockdownInstallIPA(
    _ pairingFileData: UnsafePointer<UInt8>?,
    _ pairingFileLength: Int,
    _ deviceIP: UnsafePointer<CChar>,
    _ ipaData: UnsafePointer<UInt8>?,
    _ ipaLength: Int,
    _ outJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("luna_rsd_list_apps")
private func lunaRSDListApps(
    _ pairingFileData: UnsafePointer<UInt8>?,
    _ pairingFileLength: Int,
    _ deviceIP: UnsafePointer<CChar>,
    _ remotePairingPort: UInt16,
    _ outJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("luna_loopback_check")
private func lunaLoopbackCheck(_ deviceIP: UnsafePointer<CChar>, _ waitMilliseconds: Int32) -> Int32

@_silgen_name("luna_pairing_string_free")
private func lunaRSDStringFree(_ value: UnsafeMutablePointer<CChar>)

@_silgen_name("luna_rsd_install_ipa")
private func lunaRSDInstallIPA(
    _ pairingFileData: UnsafePointer<UInt8>?,
    _ pairingFileLength: Int,
    _ deviceIP: UnsafePointer<CChar>,
    _ remotePairingPort: UInt16,
    _ ipaData: UnsafePointer<UInt8>?,
    _ ipaLength: Int,
    _ outJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> UnsafeMutablePointer<CChar>?

struct SideloadingRSDService: Identifiable {
    let name: String
    let port: Int
    let entitlement: String
    let usesRemoteXPC: Bool
    var id: String { name }
}

struct SideloadingInstalledApp: Identifiable {
    let bundleID: String
    let name: String
    let version: String?
    let build: String?
    var id: String { bundleID }
}

/// One concrete way to reach the device: a verified Loopback
/// transport (source address to bind) plus a RemotePairing port.
/// The destination is always the reflection address 10.7.0.1; a
/// Bonjour advert is only ever used for its port, never as a
/// destination to send pairing material to.
private struct SideloadingEndpoint {
    let transportLabel: String
    let bindAddress: String?
    let port: UInt16

    var spec: String {
        if let bindAddress { return "10.7.0.1@\(bindAddress)" }
        return "10.7.0.1"
    }

    var description: String {
        "\(transportLabel) → 10.7.0.1:\(port)"
    }
}

private struct SideloadingTransportAttempt {
    let kind: SideloadingLoopbackVPNKind
    let label: String
    let bindAddress: String
    let legacyIdentity: Bool
}

private struct SideloadingFallbackResult<T> {
    let value: T
    let endpoint: SideloadingEndpoint
    let usedClassicLockdown: Bool
}

@MainActor
final class SideloadingRemotePairingConnection: ObservableObject {
    static let shared = SideloadingRemotePairingConnection()

    @Published private(set) var isConnecting = false
    @Published private(set) var statusText = "Native device connection has not been tested."
    @Published private(set) var services: [SideloadingRSDService] = []
    @Published private(set) var installedApps: [SideloadingInstalledApp] = []
    @Published private(set) var tunnelSummary: String?
    @Published private(set) var installStatus = "No IPA selected."
    @Published private(set) var deviceUDID: String?

    private let defaultRemotePairingPort: UInt16 = 49_152
    private let lastGoodPortKey = "luna.sideloading.remotePairingPort"

    func reportInstallStatus(_ message: String) { installStatus = message }

    private init() {}

    /// Last port that completed authenticated RemotePairing. It is
    /// only a preferred-port hint for the next attempt: it is never
    /// trusted, a stale value falls through to Bonjour discovery and
    /// the Rust neighbour-port scan, and any new success overwrites
    /// it. A port number is not secret material.
    private var lastGoodRemotePairingPort: UInt16? {
        get {
            let value = UserDefaults.standard.integer(forKey: lastGoodPortKey)
            guard (1...65_535).contains(value) else { return nil }
            return UInt16(value)
        }
        set {
            if let newValue {
                UserDefaults.standard.set(Int(newValue), forKey: lastGoodPortKey)
            } else {
                UserDefaults.standard.removeObject(forKey: lastGoodPortKey)
            }
        }
    }

    private func rememberRemotePairingPort(fromJSON json: String, fallback: UInt16) -> UInt16 {
        let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        if let port = root?["remote_pairing_port"] as? Int, (1...65_535).contains(port) {
            lastGoodRemotePairingPort = UInt16(port)
            return UInt16(port)
        }
        lastGoodRemotePairingPort = fallback
        return fallback
    }

    func testConnection() async {
        guard !isConnecting else { return }
        isConnecting = true
        services = []
        tunnelSummary = nil
        defer { isConnecting = false }
        let loopback = SideloadingWireGuardServer.shared
        await loopback.beginOperation()
        defer { Task { await loopback.endOperation() } }

        do {
            let remote = try await pairedRemoteRecord()
            let classic = try await SideloadingPairingVault.shared.loadRecord()
            guard remote != nil || classic != nil else {
                throw try await pairingMissingError()
            }
            statusText = "Checking the Loopback route to this iPhone…"
            let result = try await performWithFallbacks(
                operationName: "connection test",
                remote: remote.map { record in
                    { (endpoint: SideloadingEndpoint) async throws -> String in try await self.performProbe(pairingFileData: record.pairingFileData, endpoint: endpoint) }
                },
                classic: classic.map { record in
                    { (endpoint: SideloadingEndpoint) async throws -> String in try await self.performLockdownInventory(pairingFileData: record.serializedData, endpoint: endpoint) }
                },
                peerAltIRK: remote?.peerAltIRK,
                progress: { self.statusText = $0 }
            )
            let json = result.value
            let root = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            if result.usedClassicLockdown {
                guard let rawApps = root?["apps"] as? [[String: Any]] else {
                    throw RSDConnectionError.invalidResponse
                }
                installedApps = decodeApps(rawApps)
                deviceUDID = root?["device_udid"] as? String
                let udid = root?["device_udid"] as? String ?? "device"
                statusText = "Authenticated classic Lockdown for \(udid) via \(result.endpoint.transportLabel). Read \(installedApps.count) user-installed apps."
                return
            }
            let actualPort = rememberRemotePairingPort(fromJSON: json, fallback: result.endpoint.port)
            guard let rsd = root?["rsd"] as? [String: Any],
                  let rawServices = rsd["services"] as? [[String: Any]] else {
                throw RSDConnectionError.invalidResponse
            }
            services = rawServices.compactMap { item in
                guard let name = item["name"] as? String,
                      let port = item["port"] as? Int else { return nil }
                return SideloadingRSDService(
                    name: name,
                    port: port,
                    entitlement: item["entitlement"] as? String ?? "",
                    usesRemoteXPC: item["uses_remote_xpc"] as? Bool ?? false
                )
            }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if let tunnel = root?["tunnel"] as? [String: Any] {
                let address = tunnel["server_address"] as? String ?? "10.7.0.1"
                let port = tunnel["server_rsd_port"] as? Int ?? Int(actualPort)
                tunnelSummary = "\(address):\(port)"
            }
            statusText = "Authenticated RemotePairing on port \(actualPort) via \(result.endpoint.transportLabel) and completed the RSD handshake. \(services.count) services discovered."
        } catch {
            statusText = error.localizedDescription
        }
    }

    /// Installs a pre-signed IPA through the authenticated device
    /// connection. Signing is deliberately not attempted here: an
    /// unsigned IPA must first be signed with a valid Apple-issued
    /// certificate and provisioning profile. Retries only ever happen
    /// after a pre-authentication "service unavailable" outcome, so
    /// an install that may have started is never repeated.
    @discardableResult
    func installIPA(data: Data) async -> Bool {
        guard !isConnecting else {
            installStatus = "Another device operation is already running. Wait for it to finish, then retry."
            return false
        }
        guard !data.isEmpty, data.count <= 1_500_000_000 else {
            installStatus = "The IPA is empty or exceeds the 1.5 GB safety limit."
            return false
        }
        isConnecting = true
        installStatus = "Preparing authenticated installation…"
        defer { isConnecting = false }
        let loopback = SideloadingWireGuardServer.shared
        await loopback.beginOperation()
        defer { Task { await loopback.endOperation() } }

        do {
            let remote = try await pairedRemoteRecord()
            let classic = try await SideloadingPairingVault.shared.loadRecord()
            guard remote != nil || classic != nil else {
                throw try await pairingMissingError()
            }
            let result = try await performWithFallbacks(
                operationName: "installation",
                remote: remote.map { record in
                    { (endpoint: SideloadingEndpoint) async throws -> String in try await self.performRSDInstall(data: data, pairingFileData: record.pairingFileData, endpoint: endpoint) }
                },
                classic: classic.map { record in
                    { (endpoint: SideloadingEndpoint) async throws -> String in try await self.performClassicInstall(data: data, pairingFileData: record.serializedData, endpoint: endpoint) }
                },
                peerAltIRK: remote?.peerAltIRK,
                progress: { self.installStatus = $0 }
            )
            let root = try JSONSerialization.jsonObject(with: Data(result.value.utf8)) as? [String: Any]
            guard root?["result"] as? String == "installed" else {
                throw RSDConnectionError.invalidResponse
            }
            if result.usedClassicLockdown {
                installStatus = "Installation completed over authenticated classic Lockdown via \(result.endpoint.transportLabel) (RemotePairing service was unavailable)."
            } else {
                let actualPort = rememberRemotePairingPort(fromJSON: result.value, fallback: result.endpoint.port)
                installStatus = "Installation completed over authenticated RemotePairing port \(actualPort) via \(result.endpoint.transportLabel)."
            }
            return true
        } catch {
            installStatus = error.localizedDescription
            return false
        }
    }

    func listInstalledApps() async {
        guard !isConnecting else { return }
        isConnecting = true
        installedApps = []
        defer { isConnecting = false }
        let loopback = SideloadingWireGuardServer.shared
        await loopback.beginOperation()
        defer { Task { await loopback.endOperation() } }

        do {
            let remote = try await pairedRemoteRecord()
            let classic = try await SideloadingPairingVault.shared.loadRecord()
            guard remote != nil || classic != nil else {
                throw try await pairingMissingError()
            }
            statusText = "Checking the Loopback route to this iPhone…"
            let result = try await performWithFallbacks(
                operationName: "installed-app inventory",
                remote: remote.map { record in
                    { (endpoint: SideloadingEndpoint) async throws -> String in try await self.performInventory(pairingFileData: record.pairingFileData, endpoint: endpoint) }
                },
                classic: classic.map { record in
                    { (endpoint: SideloadingEndpoint) async throws -> String in try await self.performLockdownInventory(pairingFileData: record.serializedData, endpoint: endpoint) }
                },
                peerAltIRK: remote?.peerAltIRK,
                progress: { self.statusText = $0 }
            )
            let root = try JSONSerialization.jsonObject(with: Data(result.value.utf8)) as? [String: Any]
            guard let rawApps = root?["apps"] as? [[String: Any]] else {
                throw RSDConnectionError.invalidResponse
            }
            installedApps = decodeApps(rawApps)
            deviceUDID = root?["device_udid"] as? String ?? deviceUDID
            if result.usedClassicLockdown {
                statusText = "Read-only inventory complete over classic Lockdown via \(result.endpoint.transportLabel): \(installedApps.count) user-installed apps."
            } else {
                let actualPort = rememberRemotePairingPort(fromJSON: result.value, fallback: result.endpoint.port)
                statusText = "Read-only inventory complete over RemotePairing port \(actualPort) via \(result.endpoint.transportLabel): \(installedApps.count) user-installed apps."
            }
        } catch {
            statusText = error.localizedDescription
        }
    }

    /// Only a record iOS actually paired with may authenticate. A
    /// merely prepared host identity (interrupted pairing) must not
    /// be presented as paired or block the classic record.
    private func pairedRemoteRecord() async throws -> SideloadingRemotePairingRecord? {
        guard let record = try await SideloadingPairingVault.shared.loadRemotePairingRecord(),
              record.isPaired else { return nil }
        return record
    }

    private func pairingMissingError() async throws -> RSDConnectionError {
        if let record = try await SideloadingPairingVault.shared.loadRemotePairingRecord(),
           !record.isPaired {
            return .pairingNotCompleted
        }
        return .pairingFileMissing
    }

    // MARK: - Transport / endpoint fallback engine

    /// Tries, in order: each Loopback transport that is actually up
    /// (route-verified by reflection, source-bound so both-tunnels
    /// is deterministic), the last-good/default RemotePairing port
    /// (Rust additionally scans neighbouring ports), Bonjour-
    /// advertised `_remotepairing._tcp` ports matched to the paired
    /// device, then the other transport. Classic Lockdown is used
    /// only when RemotePairing was *unavailable* (never reached an
    /// authenticated service) and a classic record exists; an
    /// identity rejection or a started operation never downgrades.
    private func performWithFallbacks<T>(
        operationName: String,
        remote: ((SideloadingEndpoint) async throws -> T)?,
        classic: ((SideloadingEndpoint) async throws -> T)?,
        peerAltIRK: Data?,
        progress: @escaping (String) -> Void
    ) async throws -> SideloadingFallbackResult<T> {
        let server = SideloadingWireGuardServer.shared
        var transports = server.refreshDetectedTransports()
        guard !transports.isEmpty else {
            throw RSDConnectionError.loopbackRequired
        }

        var orderedKinds: [SideloadingLoopbackVPNKind] = []
        if let last = server.lastVerifiedTransport,
           (last == .wireGuard && transports.hasWireGuard)
            || (last == .localDevVPN && transports.hasLocalDevVPN) {
            orderedKinds.append(last)
        }
        // LocalDevVPN first when both are up and neither verified
        // last: its presence means the user turned it on for this.
        // WireGuard is still tried next, with Luna's responder
        // running, instead of being masked by LocalDevVPN.
        for kind in [SideloadingLoopbackVPNKind.localDevVPN, .wireGuard] {
            let present = kind == .localDevVPN ? transports.hasLocalDevVPN : transports.hasWireGuard
            if present, !orderedKinds.contains(kind) {
                orderedKinds.append(kind)
            }
        }

        var verified: [SideloadingLoopbackVPNKind: SideloadingTransportAttempt] = [:]
        var routeFailures: [String] = []
        var attemptFailures: [String] = []
        var tried: Set<String> = []
        var bonjourPorts: [UInt16] = []
        var bonjourNote: String?
        var bonjourDone = false
        var anyTransportVerified = false
        var remoteWasUnavailable = false

        func verifiedTransport(_ kind: SideloadingLoopbackVPNKind) async -> SideloadingTransportAttempt? {
            if let cached = verified[kind] { return cached }
            progress(kind == .localDevVPN
                ? "Checking the LocalDevVPN route to this iPhone…"
                : "Checking the WireGuard Loopback route to this iPhone…")
            transports = server.refreshDetectedTransports()
            let (attempt, failure) = await verifyTransport(kind: kind, transports: transports)
            if let attempt {
                verified[kind] = attempt
                anyTransportVerified = true
                return attempt
            }
            if let failure, !routeFailures.contains(failure) {
                routeFailures.append(failure)
            }
            return nil
        }

        func attemptRemote(
            transport: SideloadingTransportAttempt,
            port: UInt16,
            source: String
        ) async throws -> SideloadingFallbackResult<T>? {
            guard let remote else { return nil }
            let key = "remote|\(transport.label)|\(transport.bindAddress)|\(port)"
            guard !tried.contains(key) else { return nil }
            tried.insert(key)
            let endpoint = SideloadingEndpoint(
                transportLabel: transport.label,
                bindAddress: transport.bindAddress,
                port: port
            )
            progress("Authenticating RemotePairing via \(endpoint.description) (\(source))…")
            do {
                let value = try await remote(endpoint)
                return SideloadingFallbackResult(value: value, endpoint: endpoint, usedClassicLockdown: false)
            } catch let error as RSDConnectionError where error.isUnavailable {
                remoteWasUnavailable = true
                attemptFailures.append("\(endpoint.description): \(error.displayMessage)")
                return nil
            } catch let error as RSDConnectionError {
                throw error.withRecoveryGuidance()
            }
        }

        if remote != nil {
            let preferredPort = lastGoodRemotePairingPort ?? defaultRemotePairingPort
            for kind in orderedKinds {
                guard let transport = await verifiedTransport(kind) else { continue }
                if let result = try await attemptRemote(
                    transport: transport,
                    port: preferredPort,
                    source: lastGoodRemotePairingPort == nil ? "default port" : "last authenticated port"
                ) {
                    return result
                }
                if !bonjourDone {
                    bonjourDone = true
                    progress("RemotePairing did not answer on port \(preferredPort). Checking Bonjour for the advertised RemotePairing port…")
                    let discovery = await SideloadingRemotePairingDiscovery.discover(peerAltIRK: peerAltIRK)
                    bonjourPorts = discovery.ports
                    bonjourNote = discovery.note
                    if bonjourPorts.isEmpty, let bonjourNote {
                        attemptFailures.append(bonjourNote)
                    }
                }
                for port in bonjourPorts where port != preferredPort {
                    if let result = try await attemptRemote(
                        transport: transport,
                        port: port,
                        source: "Bonjour-advertised port"
                    ) {
                        return result
                    }
                }
            }
        }

        // Classic Lockdown: primary when there is no paired
        // RemotePairing record, otherwise only as an unavailable-
        // service fallback. It authenticates with its own record;
        // it is never used after an identity rejection.
        if let classic, remote == nil || remoteWasUnavailable {
            if remote != nil {
                progress("RemotePairing service is unavailable. Trying the imported classic Lockdown pairing record…")
            }
            for kind in orderedKinds {
                guard let transport = await verifiedTransport(kind) else { continue }
                let key = "classic|\(transport.label)|\(transport.bindAddress)"
                guard !tried.contains(key) else { continue }
                tried.insert(key)
                let endpoint = SideloadingEndpoint(
                    transportLabel: transport.label,
                    bindAddress: transport.bindAddress,
                    port: 62_078
                )
                progress("Authenticating classic Lockdown via \(transport.label) → 10.7.0.1…")
                do {
                    let value = try await classic(endpoint)
                    return SideloadingFallbackResult(value: value, endpoint: endpoint, usedClassicLockdown: true)
                } catch let error as RSDConnectionError where error.isUnavailable {
                    attemptFailures.append("\(transport.label) classic Lockdown: \(error.displayMessage)")
                    continue
                } catch let error as RSDConnectionError {
                    throw error.withRecoveryGuidance()
                }
            }
        }

        if !anyTransportVerified {
            throw RSDConnectionError.routeVerificationFailed(
                transportsSummary: transports.summary,
                failures: routeFailures
            )
        }
        throw RSDConnectionError.serviceUnavailable(
            operationName: operationName,
            transportsSummary: transports.summary,
            failures: attemptFailures + routeFailures
        )
    }

    /// Verifies one transport by reflection, binding the probe to
    /// that tunnel's interface address. Success only proves the
    /// route returns to this iPhone; pairing identity is still
    /// authenticated by the operation itself.
    private func verifyTransport(
        kind: SideloadingLoopbackVPNKind,
        transports: SideloadingLoopbackTransports
    ) async -> (SideloadingTransportAttempt?, String?) {
        let server = SideloadingWireGuardServer.shared
        switch kind {
        case .localDevVPN:
            guard let bindAddress = transports.localDevVPNAddresses.first else {
                return (nil, "LocalDevVPN tunnel disappeared before it could be tested.")
            }
            // LocalDevVPN reflects inside its own tunnel; Luna's
            // WireGuard responder is neither started nor stopped for
            // this transport, so a simultaneous WireGuard tunnel
            // keeps its responder.
            let code = await loopbackProbe(bindAddress: bindAddress)
            if code == 0 {
                server.markRouteVerified(transport: .localDevVPN, legacy: false)
                return (SideloadingTransportAttempt(
                    kind: .localDevVPN,
                    label: "LocalDevVPN",
                    bindAddress: bindAddress,
                    legacyIdentity: false
                ), nil)
            }
            return (nil, "LocalDevVPN (\(bindAddress)): \(Self.loopbackProbeDescription(code))")
        case .wireGuard:
            guard let bindAddress = transports.wireGuardAddresses.first else {
                return (nil, "WireGuard Loopback tunnel disappeared before it could be tested.")
            }
            // One long probe window per identity instead of short
            // retries: after a responder (re)start the WireGuard app
            // still encrypts with the previous session, Luna's
            // responder initiates a fresh handshake when that stale
            // traffic arrives, and the probe's TCP retransmissions
            // (1s, 3s, 7s…) then get reflected. The identity that
            // verified last is tried first so its session is not
            // churned.
            let identities: [Bool]
            if let lastVerified = server.lastVerifiedLegacy {
                identities = [lastVerified, !lastVerified]
            } else {
                identities = [false, true]
            }
            var lastCode: Int32 = 1
            for legacy in identities {
                guard await server.activateResponder(legacy: legacy) else { continue }
                _ = await server.waitUntilReady()
                for attempt in 0..<2 {
                    if attempt > 0 {
                        try? await Task.sleep(for: .milliseconds(700))
                    }
                    let code = await loopbackProbe(bindAddress: bindAddress)
                    lastCode = code
                    if code == 0 {
                        server.markRouteVerified(transport: .wireGuard, legacy: legacy)
                        return (SideloadingTransportAttempt(
                            kind: .wireGuard,
                            label: legacy ? "WireGuard Loopback (old Pandora profile)" : "WireGuard Loopback",
                            bindAddress: bindAddress,
                            legacyIdentity: legacy
                        ), nil)
                    }
                    // Code 2 is a local, transient probe failure;
                    // retry it once. Nothing-back (1) already waited
                    // the full window, and bind failure (3) means
                    // the interface address is gone.
                    if code != 2 { break }
                }
                if lastCode == 3 { break }
            }
            return (nil, "WireGuard Loopback (\(bindAddress)): \(Self.loopbackProbeDescription(lastCode))")
        case .none, .both:
            return (nil, nil)
        }
    }

    private func loopbackProbe(bindAddress: String) async -> Int32 {
        let spec = "10.7.0.1@\(bindAddress)"
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let code = spec.withCString { lunaLoopbackCheck($0, 8_000) }
                continuation.resume(returning: code)
            }
        }
    }

    private static func loopbackProbeDescription(_ code: Int32) -> String {
        switch code {
        case 1:
            return "traffic to 10.7.0.1 did not return to this iPhone"
        case 2:
            return "Pandora could not run the Loopback route test"
        case 3:
            return "the tunnel interface address could not be bound (the tunnel may have dropped)"
        default:
            return "the Loopback route test returned an invalid result (\(code))"
        }
    }

    private func decodeApps(_ rawApps: [[String: Any]]) -> [SideloadingInstalledApp] {
        rawApps.compactMap { item in
            guard let bundleID = item["bundle_id"] as? String,
                  let name = item["name"] as? String else { return nil }
            return SideloadingInstalledApp(
                bundleID: bundleID,
                name: name,
                version: item["version"] as? String,
                build: item["build"] as? String
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Native calls (one endpoint each; fallback is above)

    private func performClassicInstall(data: Data, pairingFileData: Data, endpoint: SideloadingEndpoint) async throws -> String {
        let address = endpoint.spec
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var output: UnsafeMutablePointer<CChar>?
                let error = pairingFileData.withUnsafeBytes { pairingBuffer in
                    data.withUnsafeBytes { ipaBuffer in
                        address.withCString { ip in
                            lunaLockdownInstallIPA(
                                pairingBuffer.bindMemory(to: UInt8.self).baseAddress,
                                pairingFileData.count,
                                ip,
                                ipaBuffer.bindMemory(to: UInt8.self).baseAddress,
                                data.count,
                                &output
                            )
                        }
                    }
                }
                Self.resume(continuation, error: error, output: output)
            }
        }
    }

    private func performRSDInstall(data: Data, pairingFileData: Data, endpoint: SideloadingEndpoint) async throws -> String {
        let address = endpoint.spec
        let port = endpoint.port
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var output: UnsafeMutablePointer<CChar>?
                let error = pairingFileData.withUnsafeBytes { pairingBuffer in
                    data.withUnsafeBytes { ipaBuffer in
                        address.withCString { ip in
                            lunaRSDInstallIPA(
                                pairingBuffer.bindMemory(to: UInt8.self).baseAddress,
                                pairingFileData.count,
                                ip,
                                port,
                                ipaBuffer.bindMemory(to: UInt8.self).baseAddress,
                                data.count,
                                &output
                            )
                        }
                    }
                }
                Self.resume(continuation, error: error, output: output)
            }
        }
    }

    private func performLockdownInventory(pairingFileData: Data, endpoint: SideloadingEndpoint) async throws -> String {
        let address = endpoint.spec
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var output: UnsafeMutablePointer<CChar>?
                let error = pairingFileData.withUnsafeBytes { buffer in
                    address.withCString { ip in
                        lunaLockdownListApps(
                            buffer.bindMemory(to: UInt8.self).baseAddress,
                            pairingFileData.count,
                            ip,
                            &output
                        )
                    }
                }
                Self.resume(continuation, error: error, output: output)
            }
        }
    }

    private func performInventory(pairingFileData: Data, endpoint: SideloadingEndpoint) async throws -> String {
        let address = endpoint.spec
        let port = endpoint.port
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var output: UnsafeMutablePointer<CChar>?
                let error = pairingFileData.withUnsafeBytes { buffer in
                    address.withCString { ip in
                        lunaRSDListApps(
                            buffer.bindMemory(to: UInt8.self).baseAddress,
                            pairingFileData.count,
                            ip,
                            port,
                            &output
                        )
                    }
                }
                Self.resume(continuation, error: error, output: output)
            }
        }
    }

    private func performProbe(pairingFileData: Data, endpoint: SideloadingEndpoint) async throws -> String {
        let address = endpoint.spec
        let port = endpoint.port
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var output: UnsafeMutablePointer<CChar>?
                let error = pairingFileData.withUnsafeBytes { buffer in
                    address.withCString { ip in
                        lunaRSDProbe(
                            buffer.bindMemory(to: UInt8.self).baseAddress,
                            pairingFileData.count,
                            ip,
                            port,
                            &output
                        )
                    }
                }
                Self.resume(continuation, error: error, output: output)
            }
        }
    }

    private nonisolated static func resume(
        _ continuation: CheckedContinuation<String, Error>,
        error: UnsafeMutablePointer<CChar>?,
        output: UnsafeMutablePointer<CChar>?
    ) {
        if let error {
            let message = String(cString: error)
            lunaRSDStringFree(error)
            continuation.resume(throwing: RSDConnectionError.core(message))
            return
        }
        guard let output else {
            continuation.resume(throwing: RSDConnectionError.invalidResponse)
            return
        }
        let json = String(cString: output)
        lunaRSDStringFree(output)
        continuation.resume(returning: json)
    }
}

// MARK: - Bonjour RemotePairing discovery

/// Browses `_remotepairing._tcp` for the port iOS currently
/// advertises. Only the port is used, and only via the 10.7.0.1
/// reflection route. When the paired device's altIRK is known, an
/// advert must carry a matching `authTag` (SipHash-2-4 keyed by the
/// altIRK over the advert identifier) before its port is tried, so
/// another device on the LAN is never contacted with pairing
/// material. Without an altIRK the port is still only dialled
/// through reflection to this iPhone and still has to pass full
/// pair-verify + identity validation in Rust.
@MainActor
private final class SideloadingRemotePairingDiscovery: NSObject,
    @preconcurrency NetServiceBrowserDelegate,
    @preconcurrency NetServiceDelegate
{
    struct Result {
        let ports: [UInt16]
        let note: String?
    }

    private struct Advert {
        let port: UInt16
        let identifier: String?
        let authTag: String?
    }

    private var browser: NetServiceBrowser?
    private var services: [NetService] = []
    private var adverts: [Advert] = []
    private var continuation: CheckedContinuation<Result, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var graceTask: Task<Void, Never>?
    private var peerAltIRK: Data?

    static func discover(peerAltIRK: Data?) async -> Result {
        let discovery = SideloadingRemotePairingDiscovery()
        return await discovery.run(peerAltIRK: peerAltIRK)
    }

    private func run(peerAltIRK: Data?) async -> Result {
        self.peerAltIRK = peerAltIRK
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let browser = NetServiceBrowser()
            browser.delegate = self
            browser.schedule(in: .main, forMode: .default)
            self.browser = browser
            browser.searchForServices(ofType: "_remotepairing._tcp.", inDomain: "local.")
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3.5))
                self?.finish()
            }
        }
    }

    func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool
    ) {
        services.append(service)
        service.delegate = self
        service.schedule(in: .main, forMode: .default)
        service.resolve(withTimeout: 2.5)
    }

    func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didNotSearch errorDict: [String: NSNumber]
    ) {
        finish()
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender.port > 0, sender.port <= 65_535 else { return }
        var txt: [String: String] = [:]
        if let data = sender.txtRecordData() {
            for (key, value) in NetService.dictionary(fromTXTRecord: data) {
                if let text = String(data: value, encoding: .utf8) {
                    txt[key] = text
                }
            }
        }
        adverts.append(Advert(
            port: UInt16(sender.port),
            identifier: txt["identifier"],
            authTag: txt["authTag"]
        ))
        // Give other adverts a short grace window to arrive so a
        // matched advert is not crowded out by an earlier one.
        if graceTask == nil {
            graceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.2))
                self?.finish()
            }
        }
    }

    func netService(
        _ sender: NetService,
        didNotResolve errorDict: [String: NSNumber]
    ) {}

    private func finish() {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        graceTask?.cancel()
        graceTask = nil
        browser?.stop()
        browser = nil
        for service in services { service.stop() }
        services = []

        var ports: [UInt16] = []
        var sawUnmatched = false
        for advert in adverts {
            if let peerAltIRK, peerAltIRK.count == 16 {
                guard let identifier = advert.identifier,
                      let authTag = advert.authTag,
                      Self.authTagMatches(
                        peerAltIRK: peerAltIRK,
                        identifier: identifier,
                        authTag: authTag
                      ) else {
                    sawUnmatched = true
                    continue
                }
            }
            if !ports.contains(advert.port) {
                ports.append(advert.port)
            }
        }
        let note: String?
        if ports.isEmpty {
            note = sawUnmatched
                ? "Bonjour saw RemotePairing advert(s), but none matched this paired iPhone, so none were contacted."
                : "Bonjour did not advertise a RemotePairing port (the service may not be running, or Local Network permission/Wi-Fi is off)."
        } else {
            note = nil
        }
        continuation.resume(returning: Result(ports: ports, note: note))
    }

    /// authTag = base64(first 6 bytes, reversed, of the little-endian
    /// SipHash-2-4 output keyed by the peer altIRK over the advert
    /// identifier).
    static func authTagMatches(peerAltIRK: Data, identifier: String, authTag: String) -> Bool {
        guard peerAltIRK.count == 16 else { return false }
        let hash = sipHash24(key: [UInt8](peerAltIRK), message: [UInt8](identifier.utf8))
        var bytes: [UInt8] = []
        for shift in stride(from: 0, through: 56, by: 8) {
            bytes.append(UInt8(truncatingIfNeeded: hash >> UInt64(shift)))
        }
        let expected = Data(Array(bytes.prefix(6).reversed())).base64EncodedString()
        func normalized(_ value: String) -> String {
            value
                .replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
                .replacingOccurrences(of: "=", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normalized(expected) == normalized(authTag)
    }

    static func sipHash24(key: [UInt8], message: [UInt8]) -> UInt64 {
        func loadLE(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
            var value: UInt64 = 0
            for index in 0..<8 {
                value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
            }
            return value
        }
        func rotate(_ value: UInt64, _ bits: UInt64) -> UInt64 {
            (value << bits) | (value >> (64 - bits))
        }
        let k0 = loadLE(key, 0)
        let k1 = loadLE(key, 8)
        var v0: UInt64 = 0x736f_6d65_7073_6575 ^ k0
        var v1: UInt64 = 0x646f_7261_6e64_6f6d ^ k1
        var v2: UInt64 = 0x6c79_6765_6e65_7261 ^ k0
        var v3: UInt64 = 0x7465_6462_7974_6573 ^ k1

        func compress() {
            v0 = v0 &+ v1
            v1 = rotate(v1, 13)
            v1 ^= v0
            v0 = rotate(v0, 32)
            v2 = v2 &+ v3
            v3 = rotate(v3, 16)
            v3 ^= v2
            v0 = v0 &+ v3
            v3 = rotate(v3, 21)
            v3 ^= v0
            v2 = v2 &+ v1
            v1 = rotate(v1, 17)
            v1 ^= v2
            v2 = rotate(v2, 32)
        }

        var offset = 0
        while offset + 8 <= message.count {
            let block = loadLE(message, offset)
            v3 ^= block
            compress()
            compress()
            v0 ^= block
            offset += 8
        }
        var last: UInt64 = UInt64(message.count & 0xff) << 56
        var index = offset
        while index < message.count {
            last |= UInt64(message[index]) << UInt64((index - offset) * 8)
            index += 1
        }
        v3 ^= last
        compress()
        compress()
        v0 ^= last
        v2 ^= 0xff
        compress()
        compress()
        compress()
        compress()
        return v0 ^ v1 ^ v2 ^ v3
    }
}

// MARK: - Errors

private enum RSDConnectionError: LocalizedError {
    case loopbackRequired
    case pairingFileMissing
    case pairingNotCompleted
    case routeVerificationFailed(transportsSummary: String, failures: [String])
    case serviceUnavailable(operationName: String, transportsSummary: String, failures: [String])
    case invalidResponse
    /// Raw Rust error, possibly carrying a `luna-unavailable-*`,
    /// `luna-auth:` or `luna-handshake:` classification prefix.
    case core(String)

    /// Only a pre-authentication unavailable outcome may fall
    /// through to another port/transport or classic Lockdown.
    var isUnavailable: Bool {
        if case .core(let message) = self {
            return message.hasPrefix("luna-unavailable")
        }
        return false
    }

    var isAuthFailure: Bool {
        if case .core(let message) = self {
            return message.hasPrefix("luna-auth:")
        }
        return false
    }

    var displayMessage: String {
        switch self {
        case .core(let message):
            for prefix in ["luna-auth: ", "luna-handshake: "] where message.hasPrefix(prefix) {
                return String(message.dropFirst(prefix.count))
            }
            if message.hasPrefix("luna-unavailable") {
                if let separator = message.range(of: ": ") {
                    return String(message[separator.upperBound...])
                }
            }
            return message
        default:
            return errorDescription ?? "The device connection failed."
        }
    }

    func withRecoveryGuidance() -> RSDConnectionError {
        if isAuthFailure {
            return .core(
                "luna-auth: \(displayMessage) Recovery: this iPhone did not accept Pandora's saved pairing identity, so no fallback was attempted. In Sideloading, forget the on-device pairing file, create it again and finish pairing in iOS Settings (Developer Mode → Pair with Pandora), then retry. Do not delete the classic Lockdown record unless you also re-import it."
            )
        }
        if case .core = self {
            return .core(
                "luna-handshake: \(displayMessage) Recovery: keep this iPhone unlocked on Wi-Fi with Developer Mode on, toggle the Loopback tunnel off/on (WireGuard or LocalDevVPN — if both are on, turn one off), close other sideloading apps, return to Pandora and retry."
            )
        }
        return self
    }

    var errorDescription: String? {
        switch self {
        case .loopbackRequired:
            return "Enable the Pandora WireGuard Loopback tunnel or LocalDevVPN before testing the native device connection. Join Wi-Fi first (Loopback does not work on cellular or in Airplane Mode), then return to Pandora and retry."
        case .pairingFileMissing:
            return "Import a classic Lockdown pairing file or create an on-device RemotePairing file first."
        case .pairingNotCompleted:
            return "Pairing was not completed, so Pandora is not paired in iOS Settings. Create the on-device pairing file again and finish pairing in iOS Settings (Developer Mode → Pair with Pandora), or import a classic Lockdown pairing file."
        case .routeVerificationFailed(let summary, let failures):
            let detail = failures.isEmpty ? "" : " Tried: \(failures.joined(separator: "; "))."
            return "The Loopback tunnel is enabled (\(summary)), but traffic to 10.7.0.1 did not return to this iPhone on any tunnel Pandora tried.\(detail) Recovery: 1) Join Wi-Fi (WireGuard Loopback does not work on cellular or in Airplane Mode) and allow Pandora under Settings \u{2192} Privacy & Security \u{2192} Local Network. 2) If both WireGuard Loopback and LocalDevVPN are on, turn one off — Pandora tries both, but iOS routing with both up is unreliable. 3) In WireGuard, turn the Loopback tunnel off and on again; if it is an old Pandora-Loopback tunnel, delete it and re-import the current profile from Pandora\u{2019}s Loopback VPN section (an existing standard Loopback tunnel also works). For LocalDevVPN, open it and confirm its tunnel is connected. 4) Close other sideloading apps that may answer Loopback, return to Pandora, then retry."
        case .serviceUnavailable(let operationName, let summary, let failures):
            let detail = failures.isEmpty ? "" : " Tried: \(failures.joined(separator: "; "))."
            return "The Loopback route to this iPhone works (\(summary)), but the RemotePairing service did not answer for the \(operationName), so nothing was authenticated or installed.\(detail) Recovery: 1) Keep this iPhone unlocked, on Wi-Fi, with Developer Mode on (Settings \u{2192} Privacy & Security \u{2192} Developer Mode); RemotePairing does not run without it. 2) Toggle the Loopback tunnel off/on, and if both WireGuard Loopback and LocalDevVPN are on, turn one off and retry. 3) Allow Pandora under Settings \u{2192} Privacy & Security \u{2192} Local Network so it can Bonjour-discover the current RemotePairing port. 4) If it still refuses, restart this iPhone, re-enable one Loopback tunnel, then tap Test authenticated RSD connection before Refresh/Update."
        case .invalidResponse:
            return "The device returned an invalid RSD service list."
        case .core:
            return displayMessage
        }
    }
}
