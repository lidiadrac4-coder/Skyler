import Combine
import CryptoKit
import Darwin
import Foundation
import Security
import UIKit

@_silgen_name("luna_wireguard_start")
private func lunaWireGuardStart(
    _ serverPrivateKey: UnsafePointer<UInt8>?,
    _ clientPublicKey: UnsafePointer<UInt8>?
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("luna_wireguard_stop")
private func lunaWireGuardStop()

@_silgen_name("luna_wireguard_status")
private func lunaWireGuardStatus(
    _ outError: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> UInt8

@_silgen_name("luna_pairing_string_free")
private func lunaWireGuardStringFree(_ value: UnsafeMutablePointer<CChar>)

struct SideloadingWireGuardIdentity: Sendable {
    let serverPrivateKey: Data
    let clientPrivateKey: Data

    init(serverPrivateKey: Data, clientPrivateKey: Data) throws {
        guard serverPrivateKey.count == 32, clientPrivateKey.count == 32 else {
            throw WireGuardLoopbackError.invalidIdentity
        }
        _ = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: serverPrivateKey)
        _ = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: clientPrivateKey)
        self.serverPrivateKey = serverPrivateKey
        self.clientPrivateKey = clientPrivateKey
    }

    var serverPublicKey: Data {
        (try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: serverPrivateKey).publicKey.rawRepresentation) ?? Data()
    }

    var clientPublicKey: Data {
        (try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: clientPrivateKey).publicKey.rawRepresentation) ?? Data()
    }

    static func generate() -> SideloadingWireGuardIdentity {
        let server = Curve25519.KeyAgreement.PrivateKey()
        let client = Curve25519.KeyAgreement.PrivateKey()
        return try! SideloadingWireGuardIdentity(
            serverPrivateKey: server.rawRepresentation,
            clientPrivateKey: client.rawRepresentation
        )
    }
}

actor SideloadingWireGuardVault {
    static let shared = SideloadingWireGuardVault()
    private let service = "app.luna.sideloading.loopback-wireguard"
    private let account = "primary-device"

    private init() {}

    func loadOrCreate() throws -> SideloadingWireGuardIdentity {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess {
            guard let data = result as? Data else {
                throw WireGuardLoopbackError.invalidIdentity
            }
            let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            guard let dictionary = object as? [String: Data],
                  let serverPrivate = dictionary["ServerPrivateKey"],
                  let clientPrivate = dictionary["ClientPrivateKey"] else {
                throw WireGuardLoopbackError.invalidIdentity
            }
            return try SideloadingWireGuardIdentity(
                serverPrivateKey: serverPrivate,
                clientPrivateKey: clientPrivate
            )
        }
        guard status == errSecItemNotFound else {
            throw WireGuardLoopbackError.keychain(status)
        }
        let identity = SideloadingWireGuardIdentity.generate()
        try store(identity)
        return identity
    }

    func remove() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw WireGuardLoopbackError.keychain(status)
        }
    }

    private func store(_ identity: SideloadingWireGuardIdentity) throws {
        let payload: [String: Data] = [
            "ServerPrivateKey": identity.serverPrivateKey,
            "ClientPrivateKey": identity.clientPrivateKey
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if update == errSecItemNotFound {
            var insert = query
            attributes.forEach { insert[$0.key] = $0.value }
            let status = SecItemAdd(insert as CFDictionary, nil)
            guard status == errSecSuccess else { throw WireGuardLoopbackError.keychain(status) }
        } else if update != errSecSuccess {
            throw WireGuardLoopbackError.keychain(update)
        }
    }
}

enum SideloadingLoopbackVPNKind: Equatable {
    case none
    case wireGuard
    case localDevVPN
}

enum SideloadingLoopbackVPNStatus {
    static func detect() -> SideloadingLoopbackVPNKind {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return .none }
        defer { freeifaddrs(head) }

        var foundWireGuard = false
        var foundLocalDevVPN = false
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let item = current {
            defer { current = item.pointee.ifa_next }
            guard let namePointer = item.pointee.ifa_name,
                  String(cString: namePointer).hasPrefix("utun"),
                  let addressPointer = item.pointee.ifa_addr,
                  addressPointer.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let address = UnsafeRawPointer(addressPointer).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            var addressCopy = address
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &addressCopy, &buffer, socklen_t(buffer.count)) != nil else { continue }
            switch String(cString: buffer) {
            case "10.7.1.1": foundLocalDevVPN = true
            case "10.7.0.10": foundWireGuard = true
            default: break
            }
        }
        if foundLocalDevVPN { return .localDevVPN }
        if foundWireGuard { return .wireGuard }
        return .none
    }
}

@MainActor
final class SideloadingWireGuardServer: ObservableObject {
    static let shared = SideloadingWireGuardServer()

    @Published private(set) var statusText = "Loopback is not configured."
    @Published private(set) var statusCode: UInt8 = 0
    @Published private(set) var configURL: URL?
    @Published private(set) var detectedVPN: SideloadingLoopbackVPNKind = .none

    private var statusTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var hasBegun = false
    private var manualStop = false
    private var isStarting = false
    private var isStopping = false
    private var operationCount = 0

    private init() {}

    func begin() async {
        guard !hasBegun else { return }
        hasBegun = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.updateServerLifecycle() }
        })
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.updateServerLifecycle() }
        })
        await updateServerLifecycle()
    }

    func prepareConfig() async throws -> URL {
        let identity = try await SideloadingWireGuardVault.shared.loadOrCreate()
        let config = """
        [Interface]
        PrivateKey = \(identity.clientPrivateKey.base64EncodedString())
        Address = 10.7.0.10/24

        [Peer]
        PublicKey = \(identity.serverPublicKey.base64EncodedString())
        AllowedIPs = 10.7.0.1/32
        Endpoint = 127.0.0.1:51820
        PersistentKeepalive = 0
        """
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Luna-Sideloading", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("Luna-Loopback.conf")
        try Data(config.utf8).write(to: url, options: .atomic)
        configURL = url
        statusText = "WireGuard Loopback profile is ready. Import Luna-Loopback.conf into WireGuard, enable it, then return to Luna."
        return url
    }

    /// Manual start overrides a previous manual stop. The server is active only
    /// while Luna is foregrounded or a native sideloading operation is running.
    func startServer() async throws {
        manualStop = false
        detectedVPN = SideloadingLoopbackVPNStatus.detect()
        if detectedVPN == .localDevVPN {
            stopNativeServer()
            statusText = "LocalDevVPN Loopback detected (10.7.1.1). Luna's WireGuard server is not needed."
            return
        }
        try await startNativeServerIfNeeded()
    }

    func stopServer() {
        manualStop = true
        stopNativeServer()
        statusText = "Loopback server stopped. It will stay stopped until you enable it again."
    }

    func beginOperation() async {
        operationCount += 1
        await updateServerLifecycle()
    }

    func endOperation() async {
        operationCount = max(0, operationCount - 1)
        await updateServerLifecycle()
    }

    private var shouldRun: Bool {
        operationCount > 0
            || (!manualStop && UIApplication.shared.applicationState != .background)
    }

    private func updateServerLifecycle() async {
        detectedVPN = SideloadingLoopbackVPNStatus.detect()
        if detectedVPN == .localDevVPN {
            stopNativeServer()
            statusText = "LocalDevVPN Loopback detected (10.7.1.1). Use its active tunnel to reach 10.7.0.1; Luna's WireGuard server is not needed."
            return
        }

        guard shouldRun else {
            stopNativeServer()
            if detectedVPN != .localDevVPN {
                statusText = "Loopback server paused while Luna is in the background."
            }
            return
        }

        do {
            try await startNativeServerIfNeeded()
        } catch {
            statusText = error.localizedDescription
        }
    }

    private func startNativeServerIfNeeded() async throws {
        guard !isStarting, !isStopping, statusCode != 1 else { return }
        isStarting = true
        defer { isStarting = false }

        let identity = try await SideloadingWireGuardVault.shared.loadOrCreate()
        guard shouldRun, detectedVPN != .localDevVPN, !isStopping else { return }
        let error = identity.serverPrivateKey.withUnsafeBytes { serverBuffer in
            identity.clientPublicKey.withUnsafeBytes { clientBuffer in
                lunaWireGuardStart(
                    serverBuffer.bindMemory(to: UInt8.self).baseAddress,
                    clientBuffer.bindMemory(to: UInt8.self).baseAddress
                )
            }
        }
        if let error {
            let message = String(cString: error)
            lunaWireGuardStringFree(error)
            refreshStatus()
            startStatusPolling()
            throw WireGuardLoopbackError.startFailed(message)
        }

        statusCode = 1
        statusText = "WireGuard Loopback server is ready at 127.0.0.1:51820. Turn on the imported tunnel in WireGuard."
        startStatusPolling()
    }

    private func startStatusPolling() {
        guard statusTask == nil else { return }
        statusTask = Task { @MainActor in
            while !Task.isCancelled {
                refreshStatus()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func stopNativeServer() {
        statusTask?.cancel()
        statusTask = nil
        guard !isStopping, statusCode != 0 || isStarting else { return }
        isStopping = true

        let backgroundTask = UIApplication.shared.beginBackgroundTask(
            withName: "Luna Loopback shutdown",
            expirationHandler: nil
        )
        Task.detached(priority: .utility) { [weak self] in
            lunaWireGuardStop()
            await MainActor.run {
                guard let self else {
                    if backgroundTask != .invalid {
                        UIApplication.shared.endBackgroundTask(backgroundTask)
                    }
                    return
                }
                self.statusCode = 0
                self.isStopping = false
                if backgroundTask != .invalid {
                    UIApplication.shared.endBackgroundTask(backgroundTask)
                }
                if self.shouldRun {
                    Task { await self.updateServerLifecycle() }
                }
            }
        }
    }

    func refreshStatus() {
        detectedVPN = SideloadingLoopbackVPNStatus.detect()
        if detectedVPN == .localDevVPN {
            statusText = "LocalDevVPN Loopback is active. The device route is 10.7.0.1."
            stopNativeServer()
            return
        }

        var errorPointer: UnsafeMutablePointer<CChar>?
        statusCode = lunaWireGuardStatus(&errorPointer)
        let detail = errorPointer.map { value -> String in
            let message = String(cString: value)
            lunaWireGuardStringFree(value)
            return message
        }

        switch statusCode {
        case 1:
            statusText = "WireGuard Loopback server is ready. Turn on the imported Luna-Loopback tunnel in WireGuard."
        case 2:
            statusText = detail ?? "UDP port 51820 is occupied. Close the other Loopback server and retry."
        case 3:
            statusText = detail ?? "WireGuard Loopback failed to start."
        default:
            if shouldRun && !isStarting && !isStopping {
                Task { await updateServerLifecycle() }
            } else if !shouldRun {
                statusText = "Loopback server stopped."
            }
        }
    }
}

private enum WireGuardLoopbackError: LocalizedError {
    case invalidIdentity
    case keychain(OSStatus)
    case startFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidIdentity: return "The saved Loopback identity is invalid. Remove it and generate a new profile."
        case .keychain(let status): return "Loopback keys could not be stored securely (Keychain error \(status))."
        case .startFailed(let message): return message
        }
    }
}
