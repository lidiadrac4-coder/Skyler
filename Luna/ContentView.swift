//
//  ContentView.swift
//  Sora
//
//  Created by Francesco on 07/08/25.
//

import SwiftUI

@MainActor
private enum SkyStreamAutoUpdateState {
    static var isRunning = false
}

@MainActor
private func autoUpdateSkyStreamSourcesIfNeeded() async {
#if os(iOS) && !targetEnvironment(macCatalyst)
    guard PlatformCapabilities.current.supportsSkyStreamPlugins,
          ProfileSettingsStore.services.object(forKey: "autoUpdateServicesEnabled") == nil
            || ProfileSettingsStore.services.bool(forKey: "autoUpdateServicesEnabled") else {
        return
    }

    let timestampKey = "lastSkyStreamAutoUpdateTimestamp"
    let lastTimestamp = UserDefaults.standard.double(forKey: timestampKey)
    if lastTimestamp > 0,
       Date().timeIntervalSince1970 - lastTimestamp < 3_600 {
        return
    }
    guard !SkyStreamAutoUpdateState.isRunning else { return }
    SkyStreamAutoUpdateState.isRunning = true
    defer { SkyStreamAutoUpdateState.isRunning = false }

    let manager = SkyStreamPluginManager.shared
    for _ in 0..<40 where !manager.isLoaded {
        do {
            try await Task.sleep(nanoseconds: 50_000_000)
        } catch {
            return
        }
    }
    guard !Task.isCancelled,
          manager.isLoaded,
          !manager.installedPlugins.isEmpty || !manager.repositories.isEmpty else {
        return
    }
    await manager.refreshRepositoriesAndInstalledPlugins(autoUpdate: true)
    guard !Task.isCancelled else { return }
    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: timestampKey)
#endif
}


enum MainAppSection: String, CaseIterable, Identifiable {
    case downloads, search, library
    var id: String { rawValue }
    var title: String {
        switch self {
        case .downloads: return "Downloads"
        case .search: return "Search"
        case .library: return "Library"
        }
    }
    var systemImage: String {
        switch self {
        case .downloads: return "arrow.down.circle.fill"
        case .search: return "magnifyingglass"
        case .library: return "books.vertical.fill"
        }
    }
}

@MainActor
final class MainTabConfiguration: ObservableObject {
    static let shared = MainTabConfiguration()
    private let visibilityKey = "mainTabVisibilityV1"
    private let orderKey = "mainTabOrderV1"
    @Published private(set) var visibleSections: [MainAppSection] = MainAppSection.allCases
    @Published private(set) var orderedSections: [MainAppSection] = MainAppSection.allCases

    private init() {
        reload()
        NotificationCenter.default.addObserver(forName: .activeProfileDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    func reload() {
        let defaults = ProfileSettingsStore.active
        let all = MainAppSection.allCases
        let hidden = Set(defaults.stringArray(forKey: visibilityKey) ?? [])
        var visible = all.filter { !hidden.contains($0.rawValue) }
        visibleSections = visible.isEmpty ? [.library] : visible
        let savedOrder = defaults.stringArray(forKey: orderKey) ?? []
        let decoded = savedOrder.compactMap(MainAppSection.init(rawValue:))
        orderedSections = (decoded + all.filter { !decoded.contains($0) }).reduce(into: [MainAppSection]()) { result, item in
            if !result.contains(item) { result.append(item) }
        }
    }

    func setVisible(_ section: MainAppSection, _ isVisible: Bool) {
        let defaults = ProfileSettingsStore.active
        var hidden = Set(defaults.stringArray(forKey: visibilityKey) ?? [])
        if isVisible { hidden.remove(section.rawValue) } else { hidden.insert(section.rawValue) }
        if hidden.count == MainAppSection.allCases.count { hidden.remove(section.rawValue) }
        defaults.set(Array(hidden), forKey: visibilityKey)
        reload()
    }

    func move(from source: IndexSet, to destination: Int) {
        var order = orderedSections
        order.move(fromOffsets: source, toOffset: destination)
        orderedSections = order
        ProfileSettingsStore.active.set(order.map(\.rawValue), forKey: orderKey)
    }

    var tabsForDisplay: [MainAppSection] {
        let hidesEmptyDownloads = ProfileSettingsStore.active.bool(forKey: "hideDownloadsTabWhenEmpty")
        let hasRelevantDownloads = DownloadManager.shared.downloads.contains {
            $0.status == .queued || $0.status == .downloading || $0.status == .paused || $0.status == .completed
        }
        let displayed = orderedSections.filter { section in
            guard visibleSections.contains(section) else { return false }
            if section == .downloads && hidesEmptyDownloads && !hasRelevantDownloads {
                return false
            }
            return true
        }
        // Never create a TabView with zero tabs. This can happen when Downloads
        // is the only visible section and the user also hides the empty Downloads
        // tab. Keep a stable fallback tab instead of letting SwiftUI render an
        // invalid selection during the first launch frame.
        return displayed.isEmpty ? [.library] : displayed
    }
}

struct MainTabCustomizationView: View {
    @StateObject private var configuration = MainTabConfiguration.shared
    @ObservedObject private var theme = LunaTheme.shared
    @AppStorage("hideDownloadsTabWhenEmpty", store: ProfileSettingsStore.active) private var hideDownloadsTabWhenEmpty = false
    @State private var draggingSection: MainAppSection?
    @State private var dragStartIndex: Int?

    /// Height of one section row (44pt drag handle + 14pt
    /// padding top and bottom, the Anime Filters toggle-row
    /// padding), used to turn a reorder drag into a target
    /// index. The 0.6pt GlassDivider between rows is ignored;
    /// step rounding absorbs it.
    private let rowHeight: CGFloat = 72

    var body: some View {
        // Same construction as the Anime Filters page the user
        // called perfect (2027-01-01): a ScrollView whose subject
        // group is ONE GlassSection surface — GlassCardGroup's
        // real liquid glass (indigo tint 0.07/0.08/0.20 at 0.38,
        // realGlass: true) with the continuous gold lining
        // (accent 0.85 / border 0.45 / accent 0.65, 0.9pt)
        // surrounding the whole section. The previous List drew
        // that lining per row via listRowBackground outlines,
        // which read as separate outlined rows on device
        // (repeat), so the List is gone; reordering is a
        // long-press drag on each row's handle instead of
        // List onMove, writing through the same
        // MainTabConfiguration.move(from:to:).
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LunaScrollingPageHeading("Main Sections")
                GlassSection(header: "Sections") {
                    VStack(spacing: 0) {
                        ForEach(Array(configuration.orderedSections.enumerated()), id: \.element.id) { index, section in
                            sectionRow(section, index: index)
                            GlassDivider(leadingInset: 18)
                        }

                        Toggle("Hide Downloads Tab When Empty", isOn: $hideDownloadsTabWhenEmpty)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                            .tint(theme.effectiveAccentColor)
                            .accessibilityIdentifier("settings.tabs.hideDownloadsWhenEmpty")
                            .onChange(of: hideDownloadsTabWhenEmpty) { _ in
                                configuration.reload()
                            }
                    }
                }
            }
            .padding(.vertical, 16)
        }
        .lunaHideScrollIndicators()
        .lunaPageTitle("Main Sections")
        .lunaSettingsStyle()
        .lunaSilverSettingsLining()
        .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
        .preferredColorScheme(.dark)
    }

    private func sectionRow(_ section: MainAppSection, index: Int) -> some View {
        HStack(spacing: 12) {
            KitsuneSettingsIcon(icon: section.systemImage, size: 38)
            Text(section.title)
                .font(KitsuneVisualTheme.kitsune.headingFont(size: 17))
                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(2)
            Spacer(minLength: 12)
            // "Show" exactly once, as plain text beside an
            // EMPTY-labelled toggle. KitsuneToggleStyle always
            // renders configuration.label (plus an expanding
            // Spacer) and ignores labelsHidden(), so
            // Toggle("Show") + Text("Show") showed "Show Show"
            // and the style's Spacer squeezed the section name
            // to "..." (repeat, 2027-01-01 screenshots). Every
            // other settings row already uses Toggle("") for
            // this reason. The toggle itself is untouched.
            Text("Show")
                .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            Toggle("", isOn: Binding(
                get: { configuration.visibleSections.contains(section) },
                set: { configuration.setVisible(section, $0) }
            ))
            .labelsHidden()
            .accessibilityLabel("Show \(section.title)")
            .fixedSize(horizontal: true, vertical: false)

            Image(systemName: "line.3.horizontal")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(
                    draggingSection == section
                        ? KitsuneVisualTheme.kitsune.accent
                        : Color(red: 0.72, green: 0.76, blue: 0.82).opacity(0.75)
                )
                .frame(width: 30, height: 44)
                .contentShape(Rectangle())
                .gesture(reorderGesture(for: section, index: index))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background {
            if draggingSection == section {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(KitsuneVisualTheme.kitsune.accent.opacity(0.14))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(KitsuneVisualTheme.kitsune.accent.opacity(0.55), lineWidth: 0.8)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
        }
        .accessibilityIdentifier("settings.tabs.\(section.rawValue)")
        .accessibilityAction(named: Text("Move up")) { move(section, by: -1) }
        .accessibilityAction(named: Text("Move down")) { move(section, by: 1) }
    }

    /// Long-press then drag on the handle reorders the row
    /// live, committing through the same configuration move
    /// (and persisted order key) List onMove used.
    private func reorderGesture(for section: MainAppSection, index: Int) -> some Gesture {
        LongPressGesture(minimumDuration: 0.22)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .onChanged { value in
                switch value {
                case .first(true):
                    if draggingSection == nil {
                        draggingSection = section
                        dragStartIndex = index
                    }
                case .second(true, let drag):
                    guard let drag, let start = dragStartIndex,
                          let current = configuration.orderedSections.firstIndex(of: section)
                    else { return }
                    let steps = Int((drag.translation.height / rowHeight).rounded())
                    let proposed = min(
                        max(start + steps, 0),
                        configuration.orderedSections.count - 1
                    )
                    if proposed != current {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                            configuration.move(
                                from: IndexSet(integer: current),
                                to: proposed > current ? proposed + 1 : proposed
                            )
                        }
                    }
                default:
                    break
                }
            }
            .onEnded { _ in
                draggingSection = nil
                dragStartIndex = nil
            }
    }

    private func move(_ section: MainAppSection, by offset: Int) {
        guard let current = configuration.orderedSections.firstIndex(of: section) else { return }
        let proposed = min(max(current + offset, 0), configuration.orderedSections.count - 1)
        guard proposed != current else { return }
        configuration.move(
            from: IndexSet(integer: current),
            to: proposed > current ? proposed + 1 : proposed
        )
    }
}

// The bottom liquid-glass bar was removed completely (user,
// 2027-01-02: "remive the bottom liquid glass bar. Instead ...
// The button that calls the settings gear. When I am in library
// make it be able to call searrch section as well and downloads
// one (if I have enabled it to be hidden untill there are
// actuall downloads then it should be able to call it when
// there are downloads)"). Navigation is the AppHub gear edge
// button's fan (AppHub.swift): from any section it offers the
// other sections in the user's Main Sections order plus
// Settings. tabsForDisplay already applies section visibility
// and Hide Downloads When Empty, so Downloads is callable
// exactly when downloads exist under that setting. The native
// tab bar stays hidden (configureTabBarAppearance); TabView
// still owns content/selection underneath, and tab content no
// longer carries a bottom-bar safe-area inset.

#if !os(tvOS)
private struct PendingNotificationDetail: Identifiable {
    let id = UUID()
    let result: TMDBSearchResult
    let selection: MediaDetailInitialNotificationSelection
}
#endif

struct ContentView: View {
    private enum AppTab: String, Hashable {
        case downloads, library, search
    }

    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var theme = LunaTheme.shared
    @StateObject private var tabConfiguration = MainTabConfiguration.shared
    @AppStorage("githubReleaseShowAlertPending", store: .standard) private var githubReleaseShowAlertPending = false
    @AppStorage("githubReleaseLatestVersion", store: .standard) private var githubReleaseLatestVersion = ""
    @AppStorage("githubReleaseURL", store: .standard) private var githubReleaseURL = ""

    // Resolve the initial tab before TabView is created. Switching tabs in
    // onAppear made SwiftUI animate from a hidden tab to Library
    // during launch, producing a clipped/sliding first frame.
    @State private var selectedTab: AppTab
    @State private var showingSettings = false
    @State private var showingReleaseAlert = false
    @State private var showingAniListUnavailableAlert = false
    @State private var playerInterfaceCoverage = PlayerInterfaceCoverageState()
    @State private var browsePreloadReady = false
#if !os(tvOS)
    @State private var pendingNotificationDetail: PendingNotificationDetail?
    @State private var loadingNotificationDetail = false
#endif

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.lunaWindowSceneSessionIdentifier) private var windowSceneSessionIdentifier
    @Namespace private var heroNamespace
    private let onStartupReady: () -> Void

    private static func resolveInitialTab() -> AppTab {
        // Library is home now that navigation is the gear button
        // (user, 2027-01-02); fall back to the first displayed
        // section only if Library itself is hidden.
        let availableTabs = MainTabConfiguration.shared.tabsForDisplay
        if availableTabs.contains(.library) { return .library }
        let firstAvailable = availableTabs.first ?? .library
        return AppTab(rawValue: firstAvailable.rawValue) ?? .library
    }

    /// Gear-button navigation replacing the removed bottom bar:
    /// sections in Main Sections order (Hide Downloads When
    /// Empty already applied by tabsForDisplay), current section
    /// excluded by the fan, Downloads badge preserved.
    private var appHubNavigation: AppHubNavigation {
        AppHubNavigation(
            sections: tabConfiguration.tabsForDisplay,
            currentSection: MainAppSection(rawValue: selectedTab.rawValue),
            downloadsBadgeCount: downloadManager.activeDownloadCount,
            onSelectSection: { section in
                if let tab = AppTab(rawValue: section.rawValue) {
                    selectedTab = tab
                }
            }
        )
    }

    init(onStartupReady: @escaping () -> Void = {}) {
        self.onStartupReady = onStartupReady
        // The selection must match the actual profile-visible tab set before
        // TabView is created. Starting on a hidden tab and correcting
        // it in onReceive caused a visible tab/layout jump during launch.
        _selectedTab = State(initialValue: Self.resolveInitialTab())
        configureTabBarAppearance()
    }

    private var playerCoversInterface: Bool {
        playerInterfaceCoverage.isCovered(in: windowSceneSessionIdentifier)
    }

    private func configureTabBarAppearance() {
        #if !os(tvOS)
        // No bottom bar (removed 2027-01-02; navigation is the
        // gear edge button): hide the system bar so it cannot
        // resurface over pushed pages. TabView still owns
        // content/selection/order underneath.
        UITabBar.appearance().isHidden = true
        let accent = UIColor(theme.effectiveAccentColor)
        if #available(iOS 26.0, *) {
            // Keep the system's Liquid Glass material/capsule. Only configure
            // item foregrounds so the active item is accented as the capsule moves.
            let tabBar = UITabBar.appearance()
            tabBar.tintColor = accent
            tabBar.unselectedItemTintColor = .secondaryLabel
            return
        }

        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundColor = UIColor(KitsuneVisualTheme.kitsune.card).withAlphaComponent(0.46)
        appearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
        appearance.shadowColor = .clear

        let itemAppearance = UITabBarItemAppearance()
        itemAppearance.normal.iconColor = UIColor.gray
        itemAppearance.normal.titleTextAttributes = [.foregroundColor: UIColor.gray]
        itemAppearance.selected.iconColor = accent
        itemAppearance.selected.titleTextAttributes = [.foregroundColor: accent]

        appearance.stackedLayoutAppearance = itemAppearance
        appearance.inlineLayoutAppearance = itemAppearance
        appearance.compactInlineLayoutAppearance = itemAppearance

        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
        #endif
    }

    var body: some View {
        Group {
#if compiler(>=6.0)
            if #available(iOS 26.0, tvOS 26.0, *) {
                ZStack {
                    modernTabView
                        .heroNamespace(heroNamespace)
                        .appHub(
                            showingSettings: $showingSettings,
                            isSuppressed: showingSettings || playerCoversInterface,
                            tvPlacementActive: false,
                            navigation: appHubNavigation
                        )

                    if showingSettings {
                        settingsFullScreen
                            .zIndex(1)
                            .transition(.asymmetric(
                                insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal: .move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.95, anchor: .trailing))
                            ))
                    }
                }
            } else {
                ZStack {
                    olderTabView
                        .heroNamespace(heroNamespace)
                        .appHub(
                            showingSettings: $showingSettings,
                            isSuppressed: showingSettings || playerCoversInterface,
                            tvPlacementActive: false,
                            navigation: appHubNavigation
                        )

                    if showingSettings {
                        settingsFullScreen
                            .zIndex(1)
                            .transition(.asymmetric(
                                insertion: .move(edge: .trailing).combined(with: .opacity),
                                removal: .move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.95, anchor: .trailing))
                            ))
                    }
                }
            }
#else
            ZStack {
                olderTabView
                    .heroNamespace(heroNamespace)
                    .appHub(
                        showingSettings: $showingSettings,
                        isSuppressed: showingSettings || playerCoversInterface,
                        tvPlacementActive: false,
                        navigation: appHubNavigation
                    )

                if showingSettings {
                    settingsFullScreen
                        .zIndex(1)
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.95, anchor: .trailing))
                        ))
                }
            }
#endif
        }
        .overlay(alignment: .topLeading) {
            if scenePhase == .active && browsePreloadReady && !playerCoversInterface {
                BrowseCatalogPreloadHost()
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: showingSettings)
#if !os(tvOS)
        .fullScreenCover(item: $pendingNotificationDetail) { pending in
            MediaDetailView(
                searchResult: pending.result,
                initialNotificationSelection: pending.selection
            )
        }
#endif
        .task { await runBackgroundAutoChecks() }
        // Let the first screen and launch transitions settle before starting
        // background catalogue preloads that compete for startup resources.
        .task {
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            browsePreloadReady = true
        }
        .onChange(of: scenePhase) { newPhase in
            publishScenePhase(newPhase)
            if newPhase == .active {
#if !os(tvOS)
                openPendingNotificationRouteIfNeeded()
#endif
                Task { await runBackgroundAutoChecks() }
            }
        }
        .onAppear {
            onStartupReady()
            updatePerformanceSurface()
            publishScenePhase(scenePhase)
            presentUpdateAlertIfNeeded()
#if !os(tvOS)
            openPendingNotificationRouteIfNeeded()
#endif
        }
#if !os(tvOS)
        .onChange(of: windowSceneSessionIdentifier) { _ in
            openPendingNotificationRouteIfNeeded()
        }
#endif
        .onChange(of: githubReleaseShowAlertPending) { pending in
            if pending {
                presentUpdateAlertIfNeeded()
            }
        }
        .onChange(of: selectedTab) { _ in
            updatePerformanceSurface()
        }
        // Keep the selected tab synchronized with the rendered tab list.
        // tabsForDisplay also depends on download state and ordering, not only
        // visibleSections. Listening only to visibleSections left a stale
        // Downloads selection when the empty-download tab disappeared after
        // launch, which caused SwiftUI to jump/rebuild the TabView.
        .onChange(of: tabConfiguration.tabsForDisplay) { available in
            let availableTabs = available.compactMap { AppTab(rawValue: $0.rawValue) }
            guard !availableTabs.contains(selectedTab) else { return }
            let preferred = availableTabs.first ?? .library
            selectedTab = availableTabs.contains(preferred) ? preferred : (availableTabs.first ?? .library)
        }
        .onChange(of: showingSettings) { _ in
            updatePerformanceSurface()
        }
        .onReceive(NotificationCenter.default.publisher(for: .playerInterfaceCoverageDidChange)) { notification in
            playerInterfaceCoverage.consume(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: .animeMetadataAniListUnavailable)) { _ in
            showingAniListUnavailableAlert = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .openScheduleFromLocalNotification)) { _ in
#if !os(tvOS)
            openPendingNotificationRouteIfNeeded()
#endif
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("luna.openLibraryAfterNotificationDetail"))) { _ in
            selectedTab = .library
        }
#if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .lunaDebugOpenSettings)) { _ in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                showingSettings = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .lunaDebugOpenTab)) { notification in
            guard let raw = notification.userInfo?["tab"] as? String else { return }
            showingSettings = false
            switch raw {
            case "downloads": selectedTab = .downloads
            case "library": selectedTab = .library
            case "search": selectedTab = .search
            default: break
            }
        }
#endif
        .alert("Update Available", isPresented: $showingReleaseAlert) {
            Button("Later", role: .cancel) {
                consumeUpdateAlert()
            }

            Button("Open Release") {
                consumeUpdateAlert()
                if let url = URL(string: githubReleaseURL), !githubReleaseURL.isEmpty {
                    openURL(url)
                }
            }
        } message: {
            if githubReleaseLatestVersion.isEmpty {
                Text("A new Pandora build is available. Update in Settings → Sideloading → Update Pandora to install it in place and keep your data.")
            } else {
                Text("A new Pandora build (\(githubReleaseLatestVersion)) is available. Update in Settings → Sideloading → Update Pandora to install it in place and keep your data.")
            }
        }
        .alert("AniList Unavailable", isPresented: $showingAniListUnavailableAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("AniList is currently unavailable. Some anime metadata, genre and identity mappings may be incomplete until AniList recovers.")
        }
    }

    private func runBackgroundAutoChecks() async {
        do {
            try await Task.sleep(nanoseconds: 6_000_000_000)
        } catch {
            return
        }
        guard !Task.isCancelled else { return }

        await ServiceManager.shared.autoUpdateServicesIfNeeded()
        await autoUpdateSkyStreamSourcesIfNeeded()
        await SourceHealthMonitor.shared.runDailyEnabledSourceChecksIfNeeded()
        await GitHubReleaseChecker.checkForUpdatesIfNeeded()

        await MainActor.run {
            presentUpdateAlertIfNeeded()
        }
    }

    private func presentUpdateAlertIfNeeded() {
        guard GitHubReleaseChecker.shouldShowPendingUpdatePrompt else {
            githubReleaseShowAlertPending = false
            return
        }
        showingReleaseAlert = true
    }

    private func consumeUpdateAlert() {
        GitHubReleaseChecker.consumePendingUpdatePrompt()
        githubReleaseShowAlertPending = false
        showingReleaseAlert = false
    }

#if compiler(>=6.0)
    @available(iOS 26.0, tvOS 26.0, *)
    private var modernTabView: some View {
        TabView(selection: $selectedTab) {
            ForEach(tabConfiguration.tabsForDisplay) { section in
                switch section {
                case .downloads:
                    Tab("Downloads", systemImage: "arrow.down.circle.fill", value: AppTab.downloads) {
                        DownloadsView()
                    }
#if !os(tvOS)
                    .badge(downloadManager.activeDownloadCount > 0 ? downloadManager.activeDownloadCount : 0)
#endif
                case .search:
                    Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                        SearchView()
                    }
                case .library:
                    Tab("Library", systemImage: "books.vertical.fill", value: AppTab.library) {
                        LibraryView()
                    }
                }
            }
        }
#if !os(tvOS)
        .tabBarMinimizeBehavior(.never)
        .lunaHideTabBar()
#endif
        .tint(theme.effectiveAccentColor)
    }
#endif

    private var settingsFullScreen: some View {
        ZStack {
            SettingsGradientBackground()
                .ignoresSafeArea()

#if os(tvOS)
            if #available(iOS 16.0, *) {
                NavigationStack {
                    SettingsView(onRootDismiss: dismissSettings)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button(action: dismissSettings) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "chevron.left")
                                        Text("Back")
                                    }
                                }
                            }
                            .lunaHideSharedToolbarBackground()
                        }
                }
            } else {
                NavigationView {
                    SettingsView(onRootDismiss: dismissSettings)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button(action: dismissSettings) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "chevron.left")
                                        Text("Back")
                                    }
                                }
                            }
                            .lunaHideSharedToolbarBackground()
                        }
                }
                .navigationViewStyle(StackNavigationViewStyle())
            }
#else
            SettingsView(onRootDismiss: dismissSettings)
#endif
        }
        .preferredColorScheme(.dark)
    }

    private func dismissSettings() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
            showingSettings = false
        }
    }

#if !os(tvOS)
    private func openPendingNotificationRouteIfNeeded() {
        guard scenePhase == .active, !loadingNotificationDetail,
              let target = LocalNotificationManager.shared.takePendingNavigationTarget(
                forSceneSessionIdentifier: windowSceneSessionIdentifier
              ) else { return }
        showingSettings = false
        selectedTab = .library
        guard let tmdbID = target.tmdbID, tmdbID > 0 else {
            Logger.shared.log("Notification navigation has no TMDB title ID.", type: "Notifications")
            return
        }
        let mediaType = target.source == .anime ? "anime" : "series"
        loadingNotificationDetail = true
        Task { @MainActor in
            defer { loadingNotificationDetail = false }
            do {
                let detail = try await TMDBService.shared.getTVShowDetails(id: tmdbID)
                let result = detail.asSearchResult.withAnimeHint(mediaType == "anime")
                pendingNotificationDetail = PendingNotificationDetail(
                    result: result,
                    selection: MediaDetailInitialNotificationSelection(target)
                )
            } catch {
                Logger.shared.log(
                    "Could not open notification title TMDB:\(tmdbID): \(error.localizedDescription)",
                    type: "Notifications"
                )
            }
        }
    }
#endif

    private func publishScenePhase(_ phase: ScenePhase) {
        let phaseName: String
        switch phase {
        case .active:
            phaseName = "active"
        case .inactive:
            phaseName = "inactive"
        case .background:
            phaseName = "background"
        @unknown default:
            phaseName = "unknown"
        }
        NotificationCenter.default.post(
            name: .lunaScenePhaseDidChange,
            object: nil,
            userInfo: ["phase": phaseName]
        )
    }

    private func updatePerformanceSurface() {
        if showingSettings {
            AppPerformanceRuntimeContext.shared.setSurface("settings")
            return
        }
        switch selectedTab {
        case .downloads: AppPerformanceRuntimeContext.shared.setSurface("downloads")
        case .library: AppPerformanceRuntimeContext.shared.setSurface("library")
        case .search: AppPerformanceRuntimeContext.shared.setSurface("search")
        }
    }

    private var olderTabView: some View {
        TabView(selection: $selectedTab) {
            ForEach(tabConfiguration.tabsForDisplay) { section in
                Group {
                    switch section {
                    case .downloads:
                        DownloadsView()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(AppTab.downloads)
#if !os(tvOS)
                            .badge(downloadManager.activeDownloadCount > 0 ? downloadManager.activeDownloadCount : 0)
#endif
                    case .search:
                        SearchView()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(AppTab.search)
                    case .library:
                        LibraryView()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(AppTab.library)
                    }
                }
            }
        }
        .tint(theme.effectiveAccentColor)
#if !os(tvOS)
        .lunaHideTabBar()
#endif
    }
}


#if !os(tvOS)
private enum ExperimentalMediaTab: String, Hashable {
    case downloads
    case library
    case search
}

struct ExperimentalContentView: View {
    @ObservedObject private var downloadManager = DownloadManager.shared
    @ObservedObject private var theme = LunaTheme.shared
    @AppStorage("githubReleaseShowAlertPending", store: .standard) private var githubReleaseShowAlertPending = false
    @AppStorage("githubReleaseLatestVersion", store: .standard) private var githubReleaseLatestVersion = ""
    @AppStorage("githubReleaseURL", store: .standard) private var githubReleaseURL = ""

    // Match the standard root: select the startup tab before rendering so
    // the initial TabView never animates across tabs during launch.
    @State private var selectedTab: ExperimentalMediaTab
    @StateObject private var tabConfiguration = MainTabConfiguration.shared
    @State private var showingSettings = false
    @State private var showingReleaseAlert = false
    @State private var showingAniListUnavailableAlert = false
    @State private var pendingNotificationDetail: PendingNotificationDetail?
    @State private var loadingNotificationDetail = false
    @State private var playerInterfaceCoverage = PlayerInterfaceCoverageState()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.lunaWindowSceneSessionIdentifier) private var windowSceneSessionIdentifier
    @Namespace private var heroNamespace

    private let onStartupReady: () -> Void

    private static func resolveInitialTab() -> ExperimentalMediaTab {
        let availableTabs = MainTabConfiguration.shared.tabsForDisplay
            .compactMap { ExperimentalMediaTab(rawValue: $0.rawValue) }
        if availableTabs.contains(.library) { return .library }
        return availableTabs.first ?? .library
    }

    private var appHubNavigation: AppHubNavigation {
        AppHubNavigation(
            sections: tabConfiguration.tabsForDisplay,
            currentSection: MainAppSection(rawValue: selectedTab.rawValue),
            downloadsBadgeCount: downloadManager.activeDownloadCount,
            onSelectSection: { section in
                if let tab = ExperimentalMediaTab(rawValue: section.rawValue) {
                    selectedTab = tab
                }
            }
        )
    }

    init(onStartupReady: @escaping () -> Void = {}) {
        self.onStartupReady = onStartupReady
        _selectedTab = State(initialValue: Self.resolveInitialTab())
        configureTabBarAppearance()
    }

    private var playerCoversInterface: Bool {
        playerInterfaceCoverage.isCovered(in: windowSceneSessionIdentifier)
    }

    private func configureTabBarAppearance() {
        // See ContentView: no bottom bar; hide the system one so
        // it cannot resurface.
        UITabBar.appearance().isHidden = true
        let accent = UIColor(theme.effectiveAccentColor)
        if #available(iOS 26.0, *) {
            // Do not install a legacy UITabBarAppearance on iOS 26: it replaces
            // the native Liquid Glass tab surface and its moving selection capsule.
            let tabBar = UITabBar.appearance()
            tabBar.tintColor = accent
            tabBar.unselectedItemTintColor = .secondaryLabel
            return
        }

        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundColor = UIColor(KitsuneVisualTheme.kitsune.card).withAlphaComponent(0.46)
        appearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
        appearance.shadowColor = .clear

        let itemAppearance = UITabBarItemAppearance()
        itemAppearance.normal.iconColor = UIColor.gray
        itemAppearance.normal.titleTextAttributes = [.foregroundColor: UIColor.gray]
        itemAppearance.selected.iconColor = accent
        itemAppearance.selected.titleTextAttributes = [.foregroundColor: accent]

        appearance.stackedLayoutAppearance = itemAppearance
        appearance.inlineLayoutAppearance = itemAppearance
        appearance.compactInlineLayoutAppearance = itemAppearance

        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
    }

    var body: some View {
        ZStack {
            GlobalGradientBackground()
                .ignoresSafeArea()

            experimentalTabView
                .heroNamespace(heroNamespace)
                .appHub(
                    showingSettings: $showingSettings,
                    isSuppressed: showingSettings || playerCoversInterface,
                    tvPlacementActive: false,
                    navigation: appHubNavigation
                )

            if showingSettings {
                experimentalSettingsFullScreen
                    .zIndex(2)
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    ))
            }
        }
        .preferredColorScheme(.dark)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: showingSettings)
#if !os(tvOS)
        .fullScreenCover(item: $pendingNotificationDetail) { pending in
            MediaDetailView(
                searchResult: pending.result,
                initialNotificationSelection: pending.selection
            )
        }
#endif
        .task { await runBackgroundAutoChecks() }
        .onChange(of: scenePhase) { newPhase in
            publishScenePhase(newPhase)
            if newPhase == .active {
                openPendingNotificationRouteIfNeeded()
                Task { await runBackgroundAutoChecks() }
            }
        }
        .onAppear {
            onStartupReady()
            updatePerformanceSurface()
            publishScenePhase(scenePhase)
            presentUpdateAlertIfNeeded()
            openPendingNotificationRouteIfNeeded()
        }
        .onChange(of: windowSceneSessionIdentifier) { _ in
            openPendingNotificationRouteIfNeeded()
        }
        .onChange(of: githubReleaseShowAlertPending) { pending in
            if pending {
                presentUpdateAlertIfNeeded()
            }
        }
        .onChange(of: selectedTab) { _ in
            updatePerformanceSurface()
        }
        .onChange(of: tabConfiguration.tabsForDisplay) { available in
            let visibleTabs = available.compactMap { ExperimentalMediaTab(rawValue: $0.rawValue) }
            guard !visibleTabs.contains(selectedTab) else { return }
            selectedTab = visibleTabs.contains(.library) ? .library : (visibleTabs.first ?? .library)
        }
        .onChange(of: showingSettings) { _ in
            updatePerformanceSurface()
        }
        .onReceive(NotificationCenter.default.publisher(for: .playerInterfaceCoverageDidChange)) { notification in
            playerInterfaceCoverage.consume(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: .animeMetadataAniListUnavailable)) { _ in
            showingAniListUnavailableAlert = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .openScheduleFromLocalNotification)) { _ in
            openPendingNotificationRouteIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("luna.openLibraryAfterNotificationDetail"))) { _ in
            selectedTab = .library
        }
#if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .lunaDebugOpenSettings)) { _ in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                showingSettings = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .lunaDebugOpenTab)) { notification in
            guard let raw = notification.userInfo?["tab"] as? String else { return }
            showingSettings = false
            switch raw {
            case "downloads": selectedTab = .downloads
            case "library": selectedTab = .library
            case "search": selectedTab = .search
            default: break
            }
        }
#endif
        .alert("Update Available", isPresented: $showingReleaseAlert) {
            Button("Later", role: .cancel) { consumeUpdateAlert() }
            Button("Open Release") {
                consumeUpdateAlert()
                if let url = URL(string: githubReleaseURL), !githubReleaseURL.isEmpty {
                    openURL(url)
                }
            }
        } message: {
            if githubReleaseLatestVersion.isEmpty {
                Text("A new Pandora build is available. Update in Settings → Sideloading → Update Pandora to install it in place and keep your data.")
            } else {
                Text("A new Pandora build (\(githubReleaseLatestVersion)) is available. Update in Settings → Sideloading → Update Pandora to install it in place and keep your data.")
            }
        }
        .alert("AniList Unavailable", isPresented: $showingAniListUnavailableAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("AniList is currently unavailable. Some anime metadata, genre and identity mappings may be incomplete until AniList recovers.")
        }
    }


    private var experimentalTabView: some View {
        TabView(selection: $selectedTab) {
            ForEach(tabConfiguration.tabsForDisplay) { section in
                Group {
                    switch section {
                    case .downloads:
                        DownloadsView()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(ExperimentalMediaTab.downloads)
                            .badge(downloadManager.activeDownloadCount > 0 ? downloadManager.activeDownloadCount : 0)
                    case .search:
                        SearchView()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(ExperimentalMediaTab.search)
                    case .library:
                        LibraryView()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(ExperimentalMediaTab.library)
                    }
                }
            }
        }
        .tint(theme.effectiveAccentColor)
        .lunaHideTabBar()
    }

    private var experimentalSettingsFullScreen: some View {
        ZStack(alignment: .topLeading) {
            GlobalGradientBackground()
                .ignoresSafeArea()

            SettingsView(onRootDismiss: dismissSettings)
        }
    }

    private func dismissSettings() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
            showingSettings = false
        }
    }

    private func openPendingNotificationRouteIfNeeded() {
        guard scenePhase == .active, !loadingNotificationDetail,
              let target = LocalNotificationManager.shared.takePendingNavigationTarget(
                forSceneSessionIdentifier: windowSceneSessionIdentifier
              ) else { return }
        showingSettings = false
        selectedTab = .library
        guard let tmdbID = target.tmdbID, tmdbID > 0 else {
            Logger.shared.log("Notification navigation has no TMDB title ID.", type: "Notifications")
            return
        }
        let mediaType = target.source == .anime ? "anime" : "series"
        loadingNotificationDetail = true
        Task { @MainActor in
            defer { loadingNotificationDetail = false }
            do {
                let detail = try await TMDBService.shared.getTVShowDetails(id: tmdbID)
                let result = detail.asSearchResult.withAnimeHint(mediaType == "anime")
                pendingNotificationDetail = PendingNotificationDetail(
                    result: result,
                    selection: MediaDetailInitialNotificationSelection(target)
                )
            } catch {
                Logger.shared.log(
                    "Could not open notification title TMDB:\(tmdbID): \(error.localizedDescription)",
                    type: "Notifications"
                )
            }
        }
    }

    private func runBackgroundAutoChecks() async {
        do {
            try await Task.sleep(nanoseconds: 6_000_000_000)
        } catch {
            return
        }
        guard !Task.isCancelled else { return }

        await ServiceManager.shared.autoUpdateServicesIfNeeded()
        await autoUpdateSkyStreamSourcesIfNeeded()
        await SourceHealthMonitor.shared.runDailyEnabledSourceChecksIfNeeded()
        await GitHubReleaseChecker.checkForUpdatesIfNeeded()

        await MainActor.run {
            presentUpdateAlertIfNeeded()
        }
    }

    private func publishScenePhase(_ phase: ScenePhase) {
        let phaseName: String
        switch phase {
        case .active:
            phaseName = "active"
        case .inactive:
            phaseName = "inactive"
        case .background:
            phaseName = "background"
        @unknown default:
            phaseName = "unknown"
        }
        NotificationCenter.default.post(
            name: .lunaScenePhaseDidChange,
            object: nil,
            userInfo: ["phase": phaseName]
        )
    }

    private func updatePerformanceSurface() {
        if showingSettings {
            AppPerformanceRuntimeContext.shared.setSurface("settings")
            return
        }
        switch selectedTab {
        case .downloads: AppPerformanceRuntimeContext.shared.setSurface("downloads")
        case .library: AppPerformanceRuntimeContext.shared.setSurface("library")
        case .search: AppPerformanceRuntimeContext.shared.setSurface("search")
        }
    }

    private func presentUpdateAlertIfNeeded() {
        guard GitHubReleaseChecker.shouldShowPendingUpdatePrompt else {
            githubReleaseShowAlertPending = false
            return
        }
        showingReleaseAlert = true
    }

    private func consumeUpdateAlert() {
        GitHubReleaseChecker.consumePendingUpdatePrompt()
        githubReleaseShowAlertPending = false
        showingReleaseAlert = false
    }
}

#endif

extension Notification.Name {
#if DEBUG
    static let lunaDebugOpenSettings = Notification.Name("lunaDebugOpenSettings")
    static let lunaDebugOpenTab = Notification.Name("lunaDebugOpenTab")
#endif
}

#Preview {
    ContentView()
}
