//
//  SoraApp.swift
//  Sora
//
//  Created by Francesco on 12/08/25.
//

import SwiftUI
import Combine
#if os(iOS)
import BackgroundTasks
#endif
import GoogleCast
#if canImport(Kingfisher)
import Kingfisher
#endif

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        LunaCastCoordinator.shared.configure()
#if os(iOS)
        // Pandora has one default icon only (user, 2026-12-31): if a
        // previously chosen alternate icon is still applied, reset to
        // the primary icon so nobody is stuck on an old fox icon.
        if application.supportsAlternateIcons,
           application.alternateIconName != nil {
            application.setAlternateIconName(nil) { _ in }
        }
        LocalFileLANServer.shared.start()
        if #available(iOS 26.0, *) {
            // Register the continued-processing wildcard during launch, before
            // BGTaskScheduler's registration window closes.
            _ = HLSBackgroundDownloadCoordinator.shared
        }
        registerTMDBNotificationRefresh()
#endif
        return true
    }

#if os(iOS)
    func applicationDidBecomeActive(_ application: UIApplication) {
        LocalFileLANServer.shared.start()
        // Keep the home-screen expiry widget current: after a re-sign
        // the embedded profile carries the new expiry date.
        LunaExpiryShared.refreshFromEmbeddedProfile()
    }
#endif

#if os(iOS)
    private var tmdbNotificationRefreshIdentifier: String {
        "\(Bundle.main.bundleIdentifier ?? "app.Eclipse.Soupy").tmdb-notification-refresh"
    }

    private func registerTMDBNotificationRefresh() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: tmdbNotificationRefreshIdentifier,
            using: nil
        ) { [weak self] task in
            guard let self, let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleTMDBNotificationRefresh(refreshTask)
        }
        scheduleNextTMDBNotificationRefresh()
    }

    private func scheduleNextTMDBNotificationRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: tmdbNotificationRefreshIdentifier)
        request.earliestBeginDate = AppCalendar.nextDailyRefreshDate(after: Date())
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Logger.shared.log(
                "Daily TMDB notification refresh could not be scheduled: \(error.localizedDescription)",
                type: "Anime"
            )
        }
    }

    private func handleTMDBNotificationRefresh(_ task: BGAppRefreshTask) {
        scheduleNextTMDBNotificationRefresh()
        let refreshWork = Task {
            await LocalNotificationManager.shared.refreshSchedulesIfNeeded(force: true)
        }
        task.expirationHandler = { refreshWork.cancel() }
        Task {
            _ = await refreshWork.value
            task.setTaskCompleted(success: true)
        }
    }
#endif

#if !os(tvOS)
    private static var orientationLocksByScene: [String: UIInterfaceOrientationMask] = [:]

    static func setOrientationLock(_ mask: UIInterfaceOrientationMask, for scene: UIWindowScene) {
        let identifier = scene.session.persistentIdentifier
        // Players re-apply their lock state on every appear/disappear.
        // Requesting a geometry update for an unchanged mask (the
        // common unlocked `.all` case) fights an in-flight rotation:
        // UIKit reconfigures the presentation mid-transition and the
        // full-screen player can be torn down. Only a real mask
        // change may touch scene geometry.
        let currentMask = orientationLocksByScene[identifier] ?? .all
        guard currentMask != mask else { return }
        if mask == .all {
            orientationLocksByScene.removeValue(forKey: identifier)
        } else {
            orientationLocksByScene[identifier] = mask
        }
        if #available(iOS 16.0, *) {
            scene.requestGeometryUpdate(
                .iOS(interfaceOrientations: mask)
            ) { error in
                Logger.shared.log(
                    "Player orientation geometry update failed: \(error.localizedDescription)",
                    type: "Player"
                )
            }
        }
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if let identifier = window?.windowScene?.session.persistentIdentifier {
            return AppDelegate.orientationLocksByScene[identifier] ?? .all
        }

        let activeMasks = Array(AppDelegate.orientationLocksByScene.values)
        return activeMasks.count == 1 ? activeMasks[0] : .all
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        for session in sceneSessions {
            AppDelegate.orientationLocksByScene.removeValue(forKey: session.persistentIdentifier)
        }
    }
#endif

    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        switch identifier {
        case "app.eclipse.soupy.downloads":
            DownloadManager.shared.backgroundCompletionHandler = completionHandler
#if os(iOS) && !targetEnvironment(macCatalyst)
        case HLSBackgroundURLSessionCoordinator.identifier:
            HLSBackgroundURLSessionCoordinator.shared.handleEvents(completionHandler: completionHandler)
            // Recreate the download manager while iOS is delivering the
            // background-session wake-up. It reattaches persisted downloads
            // and resumes from the last durable segment checkpoint.
            _ = DownloadManager.shared
#endif
        default:
            completionHandler()
        }
    }
}

@main
struct SoraApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var settings = Settings.shared
    @StateObject private var theme = LunaTheme.shared
    @StateObject private var localization = LocalizationManager.shared
    @StateObject private var profileManager = ProfileManager.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var startupReady = false
    @State private var startupFallbackScheduled = false
    @State private var showProfilePicker: Bool
    @State private var didEvaluateLaunchPicker = false
    @State private var launchUnlockProfile: Profile?
    /// Whether this install had already completed the (now removed)
    /// first-install introduction before this launch. Existing users keep
    /// their profile-picker / App Hub notice behaviour; fresh installs go
    /// straight into the app.
    private let hadCompletedOnboardingAtLaunch: Bool


#if !os(tvOS)
    @State private var showAppHubNotice = false

    @AppStorage(OnboardingState.appHubNoticeSeenKey, store: .standard)
    private var appHubNoticeSeen = false
#endif
    private let startupFallbackDelay: TimeInterval = 20
#if os(iOS)
    @State private var lastNotificationMaintenanceDay = AppCalendar.current.startOfDay(for: Date())
    private let notificationMaintenanceTimer = Timer.publish(every: 300, on: .main, in: .common).autoconnect()

    private let cloudSyncMaintenanceTimer = Timer.publish(every: 900, on: .main, in: .common).autoconnect()
#endif


    init() {
        // Register the age-filter defaults before any catalog or schedule
        // service reads UserDefaults. AppStorage's view-level fallback alone
        // does not guarantee these values are visible to non-UI filter code
        // on a fresh install.
        UserDefaults.standard.register(defaults: [
            "catalogHideBelowPG13Movies": true,
            "catalogHideBelowTV14Shows": true,
            "catalogHideBelowPG13Anime": true
        ])

        OnboardingState.bootstrapIfNeeded()
        _ = AppPerformanceRuntimeContext.shared
        _ = LocalizationManager.shared
#if canImport(Kingfisher)
        KingfisherImageCacheConfigurator.configureIfNeeded()
#endif
        LunaScrollIndicatorAppearance.hide()
        CrashReportManager.shared.start()
        GitHubReleaseChecker.registerDefaults()
        ExperimentalFeatureState.configureLaunchState()
        // Synchronous first-frame tint: decode the backdrop artwork
        // and apply the Pandora appearance now, in init, instead of
        // onAppear after the first frames have already rendered
        // untinted for a few seconds on reopen.
        KitsuneAppBackdrop.prewarm()
        KitsuneThemeAppearance.apply()
        MediaStateSyncBootstrap.startIfAvailable()
#if !os(tvOS)
        LocalNotificationManager.shared.configure()
#endif

        DispatchQueue.global(qos: .background).async {
            CacheManager.shared.checkAndAutoClearIfNeeded()
        }
        _ = DownloadManager.shared

        let onboardingCompletedAtLaunch = UserDefaults.standard.bool(forKey: OnboardingState.completedKey)
        hadCompletedOnboardingAtLaunch = onboardingCompletedAtLaunch
        if !onboardingCompletedAtLaunch {
            // The first-install introduction has been removed: fresh
            // installs (and installs that never finished it) go straight
            // into the app. Mark it completed and suppress the App Hub
            // notice/hint that finishing onboarding used to set, so no
            // introduction screen replaces it.
            UserDefaults.standard.set(true, forKey: OnboardingState.completedKey)
            UserDefaults.standard.set(true, forKey: OnboardingState.appHubNoticeSeenKey)
            UserDefaults.standard.set(false, forKey: OnboardingState.appHubHintPendingKey)
        }
#if (DEBUG || LUNA_PERF_HARNESS) && os(iOS)
        let debugAutoplayRequested = LunaDebugAutoplay.isRequested
            || ProcessInfo.processInfo.environment["LUNA_DEBUG_RATINGS_FIXTURE"] == "1"
#else
        let debugAutoplayRequested = false
#endif
        _showProfilePicker = State(initialValue: onboardingCompletedAtLaunch && !debugAutoplayRequested && ProfileManager.shared.shouldPresentLaunchPicker)
        _launchUnlockProfile = State(initialValue: ProfileManager.shared.launchProfileRequiringUnlock)
    }

    var body: some Scene {
        WindowGroup {
#if DEBUG && os(iOS)
            if ProcessInfo.processInfo.environment["LUNA_DEBUG_RATINGS_FIXTURE"] == "1" {
                LunaRatingsFixtureView()
                    .environmentObject(theme)
            } else {
                applicationRoot
            }
#else
            applicationRoot
#endif
        }
    }

    private var applicationRoot: some View {
            ZStack {
                // Solid dark base under everything from the first
                // frame, so no untinted flash shows through while
                // content/backdrop layers mount on reopen.
KitsuneVisualTheme.kitsune.background
                    .ignoresSafeArea()
                    .zIndex(-2)
                KitsuneAppBackdrop()
                    .zIndex(-1)
#if os(tvOS)
                ContentView(onStartupReady: markStartupReady)
                    .onAppear { scheduleStartupFallback() }
#else
                ExperimentalContentView(onStartupReady: markStartupReady)
                    .environmentObject(theme)
                .onAppear { scheduleStartupFallback() }
#endif

                if showProfilePicker {
                    ProfilePickerView(
                        autoUnlockProfile: launchUnlockProfile
                    ) {
                        showProfilePicker = false
                    }
                    .ignoresSafeArea()
                    .zIndex(4)
                }

#if !os(tvOS)
                if showAppHubNotice {

                    AppHubUpdateNoticeView {
                        withAnimation(.easeInOut(duration: 0.28)) {
                            showAppHubNotice = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(5)
                }
#endif
            }
            .onAppear {

                guard !didEvaluateLaunchPicker else { return }
                didEvaluateLaunchPicker = true
#if (DEBUG || LUNA_PERF_HARNESS) && os(iOS)
                if LunaDebugAutoplay.isRequested {
                    showProfilePicker = false
                    LunaDebugAutoplay.scheduleLaunch()
                    return
                }
#endif
#if !os(tvOS)
                showAppHubNotice = hadCompletedOnboardingAtLaunch && !appHubNoticeSeen
#endif

                showProfilePicker = hadCompletedOnboardingAtLaunch && ProfileManager.shared.shouldPresentLaunchPicker
                launchUnlockProfile = ProfileManager.shared.launchProfileRequiringUnlock
            }
            .modifier(AppPerformanceOverlayPresentation(
                startupReady: startupReady,
                appMode: performanceAppMode,
                modeSwitchActive: performanceModeSwitchActive
            ))
#if os(iOS)
            .modifier(LunaWindowSceneScopeModifier())
#endif

            .lunaHideScrollIndicators()
            .tint(KitsuneVisualTheme.kitsune.accent)
            .kitsuneToggleStyleIfNeeded()
            // Default text throughout every app section follows the Kitsune sans-serif scale;
            // explicit editorial headings and navigation titles use the serif display face.
            .environment(\.font, KitsuneVisualTheme.kitsune.bodyFont)
            .preferredColorScheme(.dark)
            .onAppear {
                KitsuneThemeAppearance.apply()
            }
            .defaultAppStorage(ProfileSettingsStore.shared.store(for: profileManager.activeProfileID))
            .environment(\.locale, localization.locale)
            .environment(\.calendar, AppCalendar.current)
            .environment(\.layoutDirection, localization.layoutDirection)
            .environmentObject(localization)
#if DEBUG
            .onOpenURL { url in
                guard url.scheme?.lowercased() == "luna",
                      url.host?.lowercased() == "open" else { return }
                let components = url.pathComponents.dropFirst()
                switch components.first?.lowercased() {
#if !os(tvOS)
#endif
                case "settings":
                    NotificationCenter.default.post(name: .lunaDebugOpenSettings, object: nil)
                case "tab":
                    guard let tab = components.dropFirst().first?.lowercased() else { return }
                    NotificationCenter.default.post(
                        name: .lunaDebugOpenTab,
                        object: nil,
                        userInfo: ["tab": tab]
                    )
                default:
                    break
                }
            }
#endif
#if os(iOS)
            .onAppear {
                MediaStateSyncBootstrap.syncOnActivation()
                ExperimentalCloudSyncManager.shared.syncOnActivationIfNeeded(reason: "launch")
                Task {
                    await LocalNotificationManager.shared.refreshAuthorizationStatus()
                }
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active {
                    MediaStateSyncBootstrap.syncOnActivation()
                    ExperimentalCloudSyncManager.shared.syncOnActivationIfNeeded(reason: "active")
                    Task {
                        await LocalNotificationManager.shared.refreshAuthorizationStatus()
                        await LocalNotificationManager.shared.syncDeliveredNotificationHistory()
                        await LocalNotificationManager.shared.refreshSchedulesIfNeeded(force: true)
                    }
                }
            }
            .onReceive(notificationMaintenanceTimer) { _ in
                guard scenePhase == .active else { return }
                let today = AppCalendar.current.startOfDay(for: Date())
                guard today != lastNotificationMaintenanceDay else { return }
                lastNotificationMaintenanceDay = today
                guard LocalNotificationManager.shared.hasNotificationSelections else { return }
                Task {

                    await LocalNotificationManager.shared.refreshSchedulesIfNeeded(force: true)
                }
            }
            .onReceive(cloudSyncMaintenanceTimer) { _ in
                guard scenePhase == .active else { return }
                ExperimentalCloudSyncManager.shared.syncOnActivationIfNeeded(
                    reason: "foreground-periodic"
                )

                MediaStateSyncBootstrap.syncOnActivation()
            }
#endif
    }




    private var performanceAppMode: String { "media" }

    private var performanceModeSwitchActive: Bool { false }

    private func markStartupReady() {
        guard !startupReady else { return }
        startupReady = true
        Task(priority: .utility) {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            await LocalNotificationManager.shared.refreshSchedulesIfNeeded(force: true)
        }
    }

    private func scheduleStartupFallback() {
        guard !startupFallbackScheduled else { return }
        startupFallbackScheduled = true

        DispatchQueue.main.asyncAfter(deadline: .now() + startupFallbackDelay) {
            markStartupReady()
        }
    }
}

#if (DEBUG || LUNA_PERF_HARNESS) && os(iOS)
enum LunaDebugAutoplay {

    static var isRequested: Bool {
        requestedURL != nil
    }

    private static var requestedURL: URL? {
        guard let urlString = ProcessInfo.processInfo.environment["LUNA_DEBUG_AUTOPLAY_URL"],
              !urlString.isEmpty else { return nil }
        return URL(string: urlString)
    }

    static func scheduleLaunch() {
        let environment = ProcessInfo.processInfo.environment
        guard let url = requestedURL else { return }

        if let modeRaw = environment["LUNA_DEBUG_UPSCALING_MODE"],
           let mode = MPVUpscalingMode(rawValue: modeRaw) {
            Settings.shared.mpvUpscalingMode = mode
        }
        if let upscalerRaw = environment["LUNA_DEBUG_NEURAL_UPSCALER"],
           let upscaler = MPVNeuralUpscaler(rawValue: upscalerRaw) {
            Settings.shared.mpvNeuralUpscaler = upscaler
        }
        let animationHint = environment["LUNA_DEBUG_ANIMATION_HINT"] == "1"

        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            present(url: url, animationHint: animationHint)
        }
    }

    private static func present(url: URL, animationHint: Bool) {
        guard let root = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow })
            .first?.rootViewController else {
            Logger.shared.log("[LunaDebugAutoplay] no root view controller", type: "Plugin")
            return
        }
        var host = root
        while let presented = host.presentedViewController {
            host = presented
        }
        let preset = PlayerPreset.presets.first
            ?? PlayerPreset(id: .sdrRec709, title: "Default", summary: "", stream: nil, commands: [])
        let controller = PlayerViewController(
            url: url,
            preset: preset,
            mediaSelectionIntent: .currentDefaults(isAnime: animationHint)
        )
        controller.isAnimationContentHint = animationHint
        controller.playerTitleOverride = "Debug Autoplay"
        controller.modalPresentationStyle = .fullScreen
        Logger.shared.log(
            "[LunaDebugAutoplay] presenting url=\(url.absoluteString) animationHint=\(animationHint) mode=\(Settings.shared.mpvUpscalingMode.rawValue) neural=\(Settings.shared.mpvNeuralUpscaler.rawValue)",
            type: "Plugin"
        )
        host.present(controller, animated: false)
    }
}
#endif

