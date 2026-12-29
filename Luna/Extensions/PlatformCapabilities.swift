import Foundation
#if canImport(AVKit)
import AVKit
#endif
#if canImport(UIKit)
import UIKit
#endif

enum LunaPlatform: String, Sendable {
    case iOS
    case macOS
    case tvOS
    case visionOS
}

struct IntelMacCompatibilityPolicy: Equatable, Sendable {
    let isEnabled: Bool

    init(platform: LunaPlatform, isX86_64: Bool) {
        isEnabled = platform == .macOS && isX86_64
    }

    var supportsEnhancedMPVRendering: Bool { !isEnabled }
    var supportsMPVPictureInPicture: Bool { !isEnabled }
    var supportsAtmosPassthrough: Bool { !isEnabled }

    static var isX86_64Build: Bool {
        #if arch(x86_64)
        true
        #else
        false
        #endif
    }
}

enum SettingScope: Sendable {
    case shared
    case iOS
    case macOS
    case tvOS
}

enum SettingAvailability: Equatable, Sendable {
    case available
    case hidden(reason: String)

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

struct SettingDescriptor<ID: Hashable>: Identifiable {
    let id: ID
    let title: String
    let scope: SettingScope
    let requiredCapability: KeyPath<PlatformCapabilities, Bool>?

    init(
        id: ID,
        title: String,
        scope: SettingScope = .shared,
        requiredCapability: KeyPath<PlatformCapabilities, Bool>? = nil
    ) {
        self.id = id
        self.title = title
        self.scope = scope
        self.requiredCapability = requiredCapability
    }

    func availability(on capabilities: PlatformCapabilities = .current) -> SettingAvailability {
        switch scope {
        case .shared:
            break
        case .iOS where capabilities.platform != .iOS:
            return .hidden(reason: "This setting applies only to iPhone and iPad.")
        case .macOS where capabilities.platform != .macOS:
            return .hidden(reason: "This setting applies only to Mac.")
        case .tvOS where capabilities.platform != .tvOS:
            return .hidden(reason: "This setting applies only to Apple TV.")
        default:
            break
        }

        if let requiredCapability, !capabilities[keyPath: requiredCapability] {
            return .hidden(reason: "This feature is unavailable on the current platform.")
        }
        return .available
    }
}

struct PlatformCapabilities: Equatable, Sendable {
    let platform: LunaPlatform
    let supportsDownloads: Bool
    let supportsBrowserAutomation: Bool
    let supportsFileSharing: Bool
    let supportsTouchInput: Bool
    let supportsCellularSettings: Bool
    let supportsExternalPlayers: Bool
    let supportsPictureInPicture: Bool
    let supportsMPV: Bool
    let supportsStoreKit: Bool
    let supportsGitHubUpdates: Bool
    let supportsSkyStreamPlugins: Bool
    let supportsNuvioPlugins: Bool

    static var current: PlatformCapabilities { resolved }

    var intelMacCompatibility: IntelMacCompatibilityPolicy {
        IntelMacCompatibilityPolicy(platform: platform, isX86_64: IntelMacCompatibilityPolicy.isX86_64Build)
    }

    var supportsKeyboardInput: Bool { platform == .macOS || platform == .iOS }
    var supportsPointerInput: Bool { platform == .macOS || platform == .iOS }
    var supportsMangayomiMedia: Bool { supportsNuvioPlugins }

    var supportsHLSBackgroundDownloads: Bool {
#if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { return platform == .iOS && supportsDownloads }
#endif
        return false
    }

    private static let resolved: PlatformCapabilities = {
#if os(tvOS)
        return PlatformCapabilities(
            platform: .tvOS,
            supportsDownloads: false,
            supportsBrowserAutomation: false,
            supportsFileSharing: false,
            supportsTouchInput: false,
            supportsCellularSettings: false,
            supportsExternalPlayers: false,
            supportsPictureInPicture: AVPictureInPictureController.isPictureInPictureSupported(),
            supportsMPV: true,
            supportsStoreKit: true,
            supportsGitHubUpdates: false,
            supportsSkyStreamPlugins: Bundle.main.allowsSkyStreamPlugins,
            supportsNuvioPlugins: Bundle.main.allowsNuvioPlugins
        )
#elseif os(macOS)
        return PlatformCapabilities(
            platform: .macOS,
            supportsDownloads: true,
            supportsBrowserAutomation: true,
            supportsFileSharing: true,
            supportsTouchInput: false,
            supportsCellularSettings: false,
            supportsExternalPlayers: true,
            supportsPictureInPicture: AVPictureInPictureController.isPictureInPictureSupported(),
            supportsMPV: true,
            supportsStoreKit: true,
            supportsGitHubUpdates: false,
            supportsSkyStreamPlugins: Bundle.main.allowsSkyStreamPlugins,
            supportsNuvioPlugins: Bundle.main.allowsNuvioPlugins
        )
#elseif os(visionOS)
        return PlatformCapabilities(
            platform: .visionOS,
            supportsDownloads: false,
            supportsBrowserAutomation: false,
            supportsFileSharing: false,
            supportsTouchInput: false,
            supportsCellularSettings: false,
            supportsExternalPlayers: false,
            supportsPictureInPicture: false,
            supportsMPV: false,
            supportsStoreKit: true,
            supportsGitHubUpdates: false,
            supportsSkyStreamPlugins: false,
            supportsNuvioPlugins: false
        )
#else
#if canImport(UIKit)

        if #available(iOS 17.0, *),
           UIDevice.current.userInterfaceIdiom == .vision {
            return PlatformCapabilities(
                platform: .visionOS,
                    supportsDownloads: false,
                supportsBrowserAutomation: false,
                supportsFileSharing: false,
                supportsTouchInput: false,
                supportsCellularSettings: false,
                supportsExternalPlayers: false,
                supportsPictureInPicture: false,
                supportsMPV: false,
                supportsStoreKit: true,
                    supportsGitHubUpdates: false,
                supportsSkyStreamPlugins: false,
                supportsNuvioPlugins: false
            )
        }
#endif
#if targetEnvironment(macCatalyst)
        let supportsSkyStreamPlugins = false
        let supportsNuvioPlugins = false
#else
        let supportsSkyStreamPlugins = Bundle.main.allowsSkyStreamPlugins
        let supportsNuvioPlugins = Bundle.main.allowsNuvioPlugins
#endif
        return PlatformCapabilities(
            platform: .iOS,
            supportsDownloads: true,
            supportsBrowserAutomation: true,
            supportsFileSharing: true,
            supportsTouchInput: true,
            supportsCellularSettings: true,
            supportsExternalPlayers: true,

            supportsPictureInPicture: true,
            supportsMPV: true,
            supportsStoreKit: true,
            supportsGitHubUpdates: GitHubReleaseChecker.isGitHubReleaseUpdatesAvailable,
            supportsSkyStreamPlugins: supportsSkyStreamPlugins,
            supportsNuvioPlugins: supportsNuvioPlugins
        )
#endif
    }()
}
