import Foundation
import Security

/// A validated Lockdown pairing record kept in the device-only Keychain.
/// The record is not a connection by itself; the native Lockdown transport must
/// still authenticate the device before any operation is attempted.
struct SideloadingPairingRecord: Sendable {
    let hostIdentifier: String
    let systemBUID: String
    let serializedData: Data

    static func parse(_ data: Data) throws -> SideloadingPairingRecord {
        // Pairing records are small. Reject empty or oversized imports before
        // asking PropertyListSerialization to allocate/parse their contents.
        guard !data.isEmpty, data.count <= 2_000_000 else {
            throw SideloadingPairingVaultError.invalidPropertyList
        }

        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            )
        } catch {
            throw SideloadingPairingVaultError.invalidPropertyList
        }

        guard let dictionary = object as? [String: Any],
              let hostID = dictionary["HostID"] as? String,
              !hostID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let systemBUID = dictionary["SystemBUID"] as? String,
              !systemBUID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw SideloadingPairingVaultError.missingIdentity
        }

        let requiredKeyMaterial = [
            "HostCertificate",
            "HostPrivateKey",
            "DeviceCertificate",
            "RootCertificate",
            "RootPrivateKey"
        ]
        for key in requiredKeyMaterial {
            guard let value = dictionary[key] as? Data, !value.isEmpty else {
                throw SideloadingPairingVaultError.missingKeyMaterial(key)
            }
        }

        return SideloadingPairingRecord(
            hostIdentifier: hostID,
            systemBUID: systemBUID,
            serializedData: data
        )
    }
}

struct SideloadingRemotePairingRecord: Sendable {
    let hostIdentifier: String
    let pairingFileData: Data
    let hostAltIRK: Data
    /// The paired device's altIRK from the RemotePairing file. Absent in a
    /// merely *prepared* (unpaired) host identity, which must never be
    /// reported as paired: iOS only lists/trusts the host after pair-setup
    /// writes this value.
    let peerAltIRK: Data?
    /// Peer identity returned by iOS when pair-setup/pair-verify
    /// completed. Not both altIRK and peer UDID are always present
    /// (pair-verify against an already-trusted host may return only
    /// one), and iOS Settings listing Luna as paired is the ground
    /// truth — so either one is accepted as peer evidence. This UDID
    /// is the RemotePairing peer identifier, not necessarily the
    /// hardware UDID used for Apple device registration.
    let peerDeviceUDID: String?
    let peerDeviceName: String?
    let peerDeviceModel: String?
    var isPaired: Bool {
        peerAltIRK?.count == 16
            || !(peerDeviceUDID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    static func parse(
        pairingFileData: Data, hostAltIRK: Data,
        peerDeviceUDID: String? = nil, peerDeviceName: String? = nil,
        peerDeviceModel: String? = nil
    ) throws -> SideloadingRemotePairingRecord {
        guard !pairingFileData.isEmpty, pairingFileData.count <= 2_000_000,
              hostAltIRK.count == 16 else {
            throw SideloadingPairingVaultError.invalidRemotePairingRecord
        }
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: pairingFileData, options: [], format: nil)
        } catch {
            throw SideloadingPairingVaultError.invalidRemotePairingRecord
        }
        guard let dictionary = object as? [String: Any],
              let publicKey = dictionary["public_key"] as? Data, publicKey.count == 32,
              let privateKey = dictionary["private_key"] as? Data, privateKey.count == 32,
              let identifier = dictionary["identifier"] as? String,
              !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (dictionary["alt_irk"] as? Data).map({ $0.count == 16 }) ?? true
        else {
            throw SideloadingPairingVaultError.invalidRemotePairingRecord
        }
        return SideloadingRemotePairingRecord(
            hostIdentifier: identifier,
            pairingFileData: pairingFileData,
            hostAltIRK: hostAltIRK,
            peerAltIRK: dictionary["alt_irk"] as? Data,
            peerDeviceUDID: peerDeviceUDID,
            peerDeviceName: peerDeviceName,
            peerDeviceModel: peerDeviceModel
        )
    }
}

enum SideloadingPairingVaultError: LocalizedError {
    case invalidPropertyList
    case missingIdentity
    case missingKeyMaterial(String)
    case invalidRemotePairingRecord
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidPropertyList:
            return "The selected file is not a readable Apple pairing record."
        case .missingIdentity:
            return "The pairing record is missing its HostID or SystemBUID."
        case .missingKeyMaterial(let key):
            return "The pairing record is incomplete (missing \(key))."
        case .invalidRemotePairingRecord:
            return "The on-device RemotePairing record is invalid or incomplete."
        case .keychain(let status):
            return "The pairing record could not be stored securely (Keychain error \(status))."
        }
    }
}

/// Stores only the user's explicitly imported pairing record. Raw pairing
/// material is never written to UserDefaults, files, analytics or application logs.
actor SideloadingPairingVault {
    static let shared = SideloadingPairingVault()

    private let service = "app.luna.sideloading.lockdown-pairing"
    private let account = "primary-device"

    private init() {}

    @discardableResult
    func importRecord(_ data: Data) throws -> SideloadingPairingRecord {
        let record = try SideloadingPairingRecord.parse(data)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: record.serializedData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var insert = query
            attributes.forEach { insert[$0.key] = $0.value }
            let status = SecItemAdd(insert as CFDictionary, nil)
            guard status == errSecSuccess else {
                throw SideloadingPairingVaultError.keychain(status)
            }
        } else if updateStatus != errSecSuccess {
            throw SideloadingPairingVaultError.keychain(updateStatus)
        }

        return record
    }

    func loadRecord() throws -> SideloadingPairingRecord? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw SideloadingPairingVaultError.keychain(status)
        }
        return try SideloadingPairingRecord.parse(data)
    }

    private let remoteService = "app.luna.sideloading.remote-pairing"

    func storeRemotePairingRecord(
        pairingFileData: Data, hostAltIRK: Data,
        peerDeviceUDID: String? = nil, peerDeviceName: String? = nil,
        peerDeviceModel: String? = nil
    ) throws -> SideloadingRemotePairingRecord {
        let record = try SideloadingRemotePairingRecord.parse(
            pairingFileData: pairingFileData,
            hostAltIRK: hostAltIRK,
            peerDeviceUDID: peerDeviceUDID,
            peerDeviceName: peerDeviceName,
            peerDeviceModel: peerDeviceModel
        )
        var payload: [String: Any] = [
            "PairingFile": record.pairingFileData,
            "HostAltIRK": record.hostAltIRK
        ]
        if let peerDeviceUDID, !peerDeviceUDID.isEmpty { payload["PeerDeviceUDID"] = peerDeviceUDID }
        if let peerDeviceName, !peerDeviceName.isEmpty { payload["PeerDeviceName"] = peerDeviceName }
        if let peerDeviceModel, !peerDeviceModel.isEmpty { payload["PeerDeviceModel"] = peerDeviceModel }
        let serialized = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: remoteService,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: serialized,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var insert = query
            attributes.forEach { insert[$0.key] = $0.value }
            let status = SecItemAdd(insert as CFDictionary, nil)
            guard status == errSecSuccess else {
                throw SideloadingPairingVaultError.keychain(status)
            }
        } else if updateStatus != errSecSuccess {
            throw SideloadingPairingVaultError.keychain(updateStatus)
        }
        return record
    }

    func loadRemotePairingRecord() throws -> SideloadingRemotePairingRecord? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: remoteService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let serialized = result as? Data else {
            throw SideloadingPairingVaultError.keychain(status)
        }
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: serialized, options: [], format: nil)
        } catch {
            throw SideloadingPairingVaultError.invalidRemotePairingRecord
        }
        guard let dictionary = object as? [String: Any],
              let pairingFileData = dictionary["PairingFile"] as? Data,
              let hostAltIRK = dictionary["HostAltIRK"] as? Data else {
            throw SideloadingPairingVaultError.invalidRemotePairingRecord
        }
        return try SideloadingRemotePairingRecord.parse(
            pairingFileData: pairingFileData,
            hostAltIRK: hostAltIRK,
            peerDeviceUDID: dictionary["PeerDeviceUDID"] as? String,
            peerDeviceName: dictionary["PeerDeviceName"] as? String,
            peerDeviceModel: dictionary["PeerDeviceModel"] as? String
        )
    }

    func removeRemotePairingRecord() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: remoteService,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SideloadingPairingVaultError.keychain(status)
        }
    }

    func removeRecord() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SideloadingPairingVaultError.keychain(status)
        }
    }
}
