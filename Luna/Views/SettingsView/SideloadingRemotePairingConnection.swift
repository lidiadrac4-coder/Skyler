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

    private let deviceAddress = "10.7.0.1"
    private let remotePairingPort: UInt16 = 49_152

    func reportInstallStatus(_ message: String) { installStatus = message }

    private init() {}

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
            let route = SideloadingLoopbackVPNStatus.detect()
            guard route != .none else {
                throw RSDConnectionError.loopbackRequired
            }
            try await verifyLoopbackRoute()
            if let pairing = try await SideloadingPairingVault.shared.loadRemotePairingRecord() {
                statusText = "Authenticating the saved RemotePairing identity and opening the RSD tunnel…"
                let json = try await performProbe(pairingFileData: pairing.pairingFileData)
                let root = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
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
                    let address = tunnel["server_address"] as? String ?? deviceAddress
                    let port = tunnel["server_rsd_port"] as? Int ?? Int(remotePairingPort)
                    tunnelSummary = "\(address):\(port)"
                }
                statusText = "Authenticated RemotePairing and completed the RSD handshake. \(services.count) services discovered."
                return
            }

            guard let classicPairing = try await SideloadingPairingVault.shared.loadRecord() else {
                throw RSDConnectionError.pairingFileMissing
            }
            statusText = "Authenticating the imported classic Lockdown pairing record…"
            let json = try await performLockdownInventory(pairingFileData: classicPairing.serializedData)
            let root = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            guard let rawApps = root?["apps"] as? [[String: Any]] else {
                throw RSDConnectionError.invalidResponse
            }
            installedApps = decodeApps(rawApps)
            deviceUDID = root?["device_udid"] as? String
            let udid = root?["device_udid"] as? String ?? "device"
            statusText = "Authenticated classic Lockdown for \(udid). Read \(installedApps.count) user-installed apps."
            return
        } catch {
            statusText = error.localizedDescription
        }
    }

    /// Installs a pre-signed IPA through the authenticated iOS 27 RSD tunnel.
    /// Signing is deliberately not attempted here: an unsigned IPA must first be signed
    /// with a valid Apple-issued certificate and provisioning profile.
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
            guard SideloadingLoopbackVPNStatus.detect() != .none else {
                throw RSDConnectionError.loopbackRequired
            }
            try await verifyLoopbackRoute()
            let result: String
            if let pairing = try await SideloadingPairingVault.shared.loadRemotePairingRecord() {
                result = try await performRSDInstall(data: data, pairingFileData: pairing.pairingFileData)
            } else if let classic = try await SideloadingPairingVault.shared.loadRecord() {
                result = try await performClassicInstall(data: data, pairingFileData: classic.serializedData)
            } else {
                throw RSDConnectionError.pairingFileMissing
            }
            let root = try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any]
            guard root?["result"] as? String == "installed" else {
                throw RSDConnectionError.invalidResponse
            }
            installStatus = "Installation completed over the authenticated device connection."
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
            let route = SideloadingLoopbackVPNStatus.detect()
            guard route != .none else { throw RSDConnectionError.loopbackRequired }
            try await verifyLoopbackRoute()
            let json: String
            if let pairing = try await SideloadingPairingVault.shared.loadRemotePairingRecord() {
                statusText = "Querying installation_proxy over authenticated RSD…"
                json = try await performInventory(pairingFileData: pairing.pairingFileData)
            } else if let classicPairing = try await SideloadingPairingVault.shared.loadRecord() {
                statusText = "Querying installation_proxy over classic Lockdown…"
                json = try await performLockdownInventory(pairingFileData: classicPairing.serializedData)
            } else {
                throw RSDConnectionError.pairingFileMissing
            }
            let root = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            guard let rawApps = root?["apps"] as? [[String: Any]] else {
                throw RSDConnectionError.invalidResponse
            }
            installedApps = decodeApps(rawApps)
            deviceUDID = root?["device_udid"] as? String ?? deviceUDID
            statusText = "Read-only inventory complete: \(installedApps.count) user-installed apps."
        } catch {
            statusText = error.localizedDescription
        }
    }

    private func verifyLoopbackRoute() async throws {
        // The WireGuard handshake can need a moment after Luna returns to
        // the foreground or the responder (re)starts, and an old imported
        // Luna-Loopback tunnel uses different keys from the standard
        // Loopback tunnel. Try the standard identity first, then the
        // legacy Luna identity, with retries, before giving up.
        let server = SideloadingWireGuardServer.shared
        var lastResult: Int32 = 1
        for legacy in [false, true] {
            guard await server.activateResponder(legacy: legacy) else { continue }
            _ = await server.waitUntilReady()
            for attempt in 0..<3 {
                if attempt > 0 {
                    try? await Task.sleep(for: .milliseconds(700))
                }
                let address = deviceAddress
                let result = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let code = address.withCString { lunaLoopbackCheck($0, 2_500) }
                        continuation.resume(returning: code)
                    }
                }
                lastResult = result
                if result == 0 { return }
            }
        }
        // Leave the standard responder running for the next attempt.
        _ = await server.activateResponder(legacy: false)
        throw RSDConnectionError.loopbackCheckFailed(lastResult)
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

    private func performClassicInstall(data: Data, pairingFileData: Data) async throws -> String {
        let address = deviceAddress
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
                if let error {
                    let message = String(cString: error)
                    lunaRSDStringFree(error)
                    Task { @MainActor in continuation.resume(throwing: RSDConnectionError.core(message)) }
                    return
                }
                guard let output else {
                    Task { @MainActor in continuation.resume(throwing: RSDConnectionError.invalidResponse) }
                    return
                }
                let json = String(cString: output)
                lunaRSDStringFree(output)
                Task { @MainActor in continuation.resume(returning: json) }
            }
        }
    }

    private func performRSDInstall(data: Data, pairingFileData: Data) async throws -> String {
        let address = deviceAddress
        let port = remotePairingPort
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
                if let error {
                    let message = String(cString: error)
                    lunaRSDStringFree(error)
                    Task { @MainActor in continuation.resume(throwing: RSDConnectionError.core(message)) }
                    return
                }
                guard let output else {
                    Task { @MainActor in continuation.resume(throwing: RSDConnectionError.invalidResponse) }
                    return
                }
                let json = String(cString: output)
                lunaRSDStringFree(output)
                Task { @MainActor in continuation.resume(returning: json) }
            }
        }
    }

    private func performLockdownInventory(pairingFileData: Data) async throws -> String {
        let address = deviceAddress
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
                if let error {
                    let message = String(cString: error)
                    lunaRSDStringFree(error)
                    Task { @MainActor in continuation.resume(throwing: RSDConnectionError.core(message)) }
                    return
                }
                guard let output else {
                    Task { @MainActor in continuation.resume(throwing: RSDConnectionError.invalidResponse) }
                    return
                }
                let json = String(cString: output)
                lunaRSDStringFree(output)
                Task { @MainActor in continuation.resume(returning: json) }
            }
        }
    }

    private func performInventory(pairingFileData: Data) async throws -> String {
        let deviceAddress = self.deviceAddress
        let remotePairingPort = self.remotePairingPort
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var output: UnsafeMutablePointer<CChar>?
                let error = pairingFileData.withUnsafeBytes { buffer in
                    deviceAddress.withCString { address in
                        lunaRSDListApps(
                            buffer.bindMemory(to: UInt8.self).baseAddress,
                            pairingFileData.count,
                            address,
                            remotePairingPort,
                            &output
                        )
                    }
                }
                if let error {
                    let message = String(cString: error)
                    lunaRSDStringFree(error)
                    Task { @MainActor in continuation.resume(throwing: RSDConnectionError.core(message)) }
                    return
                }
                guard let output else {
                    Task { @MainActor in continuation.resume(throwing: RSDConnectionError.invalidResponse) }
                    return
                }
                let json = String(cString: output)
                lunaRSDStringFree(output)
                Task { @MainActor in continuation.resume(returning: json) }
            }
        }
    }

    private func performProbe(pairingFileData: Data) async throws -> String {
        let deviceAddress = self.deviceAddress
        let remotePairingPort = self.remotePairingPort
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var output: UnsafeMutablePointer<CChar>?
                let error = pairingFileData.withUnsafeBytes { buffer in
                    deviceAddress.withCString { address in
                        lunaRSDProbe(
                            buffer.bindMemory(to: UInt8.self).baseAddress,
                            pairingFileData.count,
                            address,
                            remotePairingPort,
                            &output
                        )
                    }
                }

                if let error {
                    let message = String(cString: error)
                    lunaRSDStringFree(error)
                    Task { @MainActor in continuation.resume(throwing: RSDConnectionError.core(message)) }
                    return
                }
                guard let output else {
                    Task { @MainActor in continuation.resume(throwing: RSDConnectionError.invalidResponse) }
                    return
                }
                let json = String(cString: output)
                lunaRSDStringFree(output)
                Task { @MainActor in continuation.resume(returning: json) }
            }
        }
    }
}

private enum RSDConnectionError: LocalizedError {
    case loopbackRequired
    case wireGuardServerNotReady
    case pairingFileMissing
    case loopbackCheckFailed(Int32)
    case invalidResponse
    case core(String)

    var errorDescription: String? {
        switch self {
        case .loopbackRequired:
            return "Enable the Luna WireGuard Loopback tunnel or LocalDevVPN before testing the native device connection."
        case .wireGuardServerNotReady:
            return "Luna could not start its WireGuard Loopback server. Check the Loopback status in Sideloading settings."
        case .pairingFileMissing:
            return "Import a classic Lockdown pairing file or create an on-device RemotePairing file first."
        case .loopbackCheckFailed(let code):
            switch code {
            case 1:
                return "The Loopback tunnel is enabled, but traffic to 10.7.0.1 did not return to this iPhone. Recovery: 1) Join Wi-Fi (WireGuard Loopback does not work on cellular or in Airplane Mode). 2) In WireGuard, turn the Loopback tunnel off and on again; if it is an old Luna-Loopback tunnel, delete it and re-import the current profile from Luna\u{2019}s Loopback VPN section. 3) Close other sideloading apps that may answer Loopback, return to Luna, then tap Test authenticated RSD connection."
            case 2:
                return "Luna could not test the Loopback route. Check the VPN connection and try again."
            default:
                return "The Loopback route test returned an invalid result."
            }
        case .invalidResponse:
            return "The device returned an invalid RSD service list."
        case .core(let message):
            return message
        }
    }
}
