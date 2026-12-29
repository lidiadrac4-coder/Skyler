import SwiftUI
#if os(macOS)
import AppKit
typealias LunaPresentationController = NSViewController
enum LunaSizeClass { case compact, regular }
#else
import UIKit
typealias LunaPresentationController = UIViewController
typealias LunaSizeClass = UserInterfaceSizeClass
#endif

enum LunaViewport {
#if os(macOS)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var contentSize = CGSize(width: 1200, height: 800)
    nonisolated(unsafe) private static var backingScale: CGFloat = 2

    static var bounds: CGRect {
        lock.lock()
        defer { lock.unlock() }
        return CGRect(origin: .zero, size: contentSize)
    }

    static var scale: CGFloat {
        lock.lock()
        defer { lock.unlock() }
        return backingScale
    }

    static func updateMac(size: CGSize, scale: CGFloat) {
        lock.lock()
        defer { lock.unlock() }
        contentSize = size
        backingScale = scale
    }
#else
    static var bounds: CGRect { UIScreen.main.bounds }
    static var scale: CGFloat { UIScreen.main.scale }
#endif
}

extension EnvironmentValues {
    var lunaVerticalSizeClass: LunaSizeClass? {
#if os(macOS)
        macWindowSize.height < 650 ? .compact : .regular
#else
        verticalSizeClass
#endif
    }

    var lunaHorizontalSizeClass: LunaSizeClass? {
#if os(macOS)
        macWindowSize.width < 800 ? .compact : .regular
#else
        horizontalSizeClass
#endif
    }
}

@MainActor
enum LunaPresentation {
    static func current(sceneIdentifier: String? = nil) -> LunaPresentationController? {
#if os(macOS)
        guard let window = MacWindowCoordinator.shared.mainWindow, window.isVisible else { return nil }
        if let sceneIdentifier, sceneIdentifier != MacWindowCoordinator.presentationIdentifier { return nil }
        return window.contentViewController
#elseif os(tvOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.filter { $0.activationState == .foregroundActive }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow)?.rootViewController
#else
        return UIApplication.shared.lunaTopmostViewController(forSceneSessionIdentifier: sceneIdentifier)
#endif
    }

    static func openSystemSettings() {
#if os(macOS)
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
#elseif os(iOS)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
#endif
    }
}

extension View {
    @ViewBuilder func lunaHideTabBar() -> some View {
#if os(macOS)
        self
#else
        if #available(iOS 16.0, tvOS 16.0, *) {
            toolbar(.hidden, for: .tabBar)
        } else {
            self
        }
#endif
    }
}

extension ToolbarItemPlacement {
    static var lunaLeading: ToolbarItemPlacement {
#if os(macOS)
        .navigation
#else
        .navigationBarLeading
#endif
    }

    static var lunaTrailing: ToolbarItemPlacement {
#if os(macOS)
        .primaryAction
#else
        .navigationBarTrailing
#endif
    }
}

extension SearchFieldPlacement {
    /// Settings search field placement. The drawer must NOT be
    /// `.always`: that pinned "Search settings" over the content on
    /// every settings page while scrolling (and overlapped the page
    /// heading). `.automatic` lets the field scroll away with the
    /// content like the in-flow page headings.
    static var lunaPersistent: SearchFieldPlacement {
#if os(macOS)
        .toolbar
#elseif os(tvOS)
        .automatic
#else
        .navigationBarDrawer(displayMode: .automatic)
#endif
    }
}
