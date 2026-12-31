//
//  LunaExpiryShared.swift
//  Luna + LunaExpiryWidget
//
//  Shared sideload-expiry state between the app and the home-screen
//  widget. Compiled into BOTH targets: keep this file free of app-only
//  dependencies (no Settings, no SideSign, no theme singletons).
//
//  The app writes the earliest known signing expiry (certificate /
//  provisioning profile / embedded profile) into the App Group suite;
//  the widget reads it. If the App Group is not granted by the
//  re-signing tool, the widget falls back to parsing the expiration
//  date out of its own embedded provisioning profile, which is the
//  same 7-day free-team profile family that signs Luna itself.
//

import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

enum LunaExpiryShared {
    /// Must match `com.apple.security.application-groups` in both
    /// Luna.entitlements and LunaExpiryWidget.entitlements.
    static let appGroupIdentifier = "group.app.Eclipse.Soupy"

    static let expiryDateKey = "luna.sideloading.expiryDate"
    static let expiryUpdatedAtKey = "luna.sideloading.expiryUpdatedAt"

    private static var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: appGroupIdentifier)
    }

    // MARK: - Writing (app side)

    /// Records the earliest known signing expiry for the widget and
    /// asks WidgetKit to reload. Pass `nil` to clear (unknown expiry:
    /// the widget then shows its "open Pandora to refresh" state unless
    /// it can read its own embedded profile).
    static func recordExpiry(_ expiry: Date?) {
        let defaults = sharedDefaults
        if let expiry {
            defaults?.set(expiry, forKey: expiryDateKey)
            defaults?.set(Date(), forKey: expiryUpdatedAtKey)
        } else {
            defaults?.removeObject(forKey: expiryDateKey)
            defaults?.removeObject(forKey: expiryUpdatedAtKey)
        }
        // Mirror into standard defaults so the value survives even if
        // the App Group container is unavailable after re-signing.
        if let expiry {
            UserDefaults.standard.set(expiry, forKey: expiryDateKey)
        } else {
            UserDefaults.standard.removeObject(forKey: expiryDateKey)
        }
        reloadWidgetTimelines()
    }

    /// Refreshes the shared expiry from this bundle's embedded
    /// provisioning profile, keeping whichever expiry is earlier
    /// (a stored certificate/profile expiry sooner than the embedded
    /// profile still wins; an already-expired stored value does not
    /// mask a freshly re-signed install).
    static func refreshFromEmbeddedProfile() {
        guard let embedded = embeddedProvisioningProfileExpiry() else { return }
        if let stored = storedExpiry(), stored > Date(), stored <= embedded {
            reloadWidgetTimelines()
            return
        }
        recordExpiry(embedded)
    }

    static func reloadWidgetTimelines() {
#if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
#endif
    }

    // MARK: - Reading (widget side)

    static func storedExpiry() -> Date? {
        sharedDefaults?.object(forKey: expiryDateKey) as? Date
    }

    /// Best expiry the widget can show: shared suite first, then the
    /// widget extension's own embedded provisioning profile.
    static func currentExpiry() -> Date? {
        storedExpiry() ?? embeddedProvisioningProfileExpiry()
    }

    // MARK: - Embedded provisioning profile

    /// Parses `ExpirationDate` from `embedded.mobileprovision` in the
    /// current bundle (the app when called from Luna, the .appex when
    /// called from the widget). The profile is CMS-signed, but the
    /// plist payload is plaintext inside it.
    static func embeddedProvisioningProfileExpiry(bundle: Bundle = .main) -> Date? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return provisioningProfileExpiry(fromProfileData: data)
    }

    struct EmbeddedProvisioningProfileInfo {
        let expiry: Date?
        let teamIdentifier: String?
        let provisionedDevices: [String]
    }

    /// Team + provisioned device UDIDs from the embedded profile.
    /// Refresh App uses these when pairing does not expose a UDID
    /// and no manual UDID is saved: the profile Luna is running
    /// under already names this device (user, 2026-12-31: signing
    /// valid, connection works, Refresh still stopped).
    static func embeddedProvisioningProfileInfo(bundle: Bundle = .main) -> EmbeddedProvisioningProfileInfo? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let dictionary = provisioningProfileDictionary(fromProfileData: data) else {
            return nil
        }
        let team = (dictionary["TeamIdentifier"] as? [String])?.first
            ?? dictionary["TeamIdentifier"] as? String
        return EmbeddedProvisioningProfileInfo(
            expiry: dictionary["ExpirationDate"] as? Date,
            teamIdentifier: team,
            provisionedDevices: dictionary["ProvisionedDevices"] as? [String] ?? []
        )
    }

    static func provisioningProfileDictionary(fromProfileData data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8),
                                     options: [],
                                     in: start.lowerBound..<data.endIndex) else {
            return nil
        }
        let plistData = data[start.lowerBound..<end.upperBound]
        guard let plist = try? PropertyListSerialization.propertyList(
                from: plistData, options: [], format: nil),
              let dictionary = plist as? [String: Any] else {
            return nil
        }
        return dictionary
    }

    static func provisioningProfileExpiry(fromProfileData data: Data) -> Date? {
        // Locate the embedded XML plist between the CMS header/footer.
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8),
                                     options: [],
                                     in: start.lowerBound..<data.endIndex) else {
            return nil
        }
        let plistData = data[start.lowerBound..<end.upperBound]
        guard let plist = try? PropertyListSerialization.propertyList(
                from: plistData, options: [], format: nil),
              let dictionary = plist as? [String: Any] else {
            return nil
        }
        return dictionary["ExpirationDate"] as? Date
    }
}
