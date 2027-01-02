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


/// Pandora bottom liquid-glass bar, completely redesigned
/// (user, 2027-01-02: "redesign the bottom liquid glass bar
/// completely"). Visibly new against the 2027-01-01 bar: the
/// midnight-blue nebula capsule, its star field and the wide
/// oval bubble enclosing icon + label are gone. The bar is now
/// a reliquary-style layered rim — the exact Anime Filters
/// glass (GlassCardGroup: LunaPandoraGlassSurface, indigo tint
/// 0.07/0.08/0.20 at 0.38, realGlass: true, continuous gold
/// lining accent 0.85 / border 0.45 / accent 0.65 at 0.9pt
/// surrounding the whole capsule) plus an inset inner gold
/// hairline, a diagonal specular streak, diamond-set double
/// finials on both ends, gold hairline dividers with a diamond
/// between tabs, and sparse diamond dust along the rim. The
/// selected tab sits in a glowing double-ring gold oval
/// medallion around the icon only, crowned by a diamond
/// marker, with its Pandora serif label below the medallion;
/// unselected tabs are silver-blue. Drawn natively; no image
/// is embedded. Behaviour is unchanged: the native TabView
/// still owns content, tab order/customisation, Hide
/// Downloads When Empty and selection state, the medallion
/// morphs with the finger during a drag and commits on
/// release like the Browse segmented pill, and badges and
/// accessibility identifiers are preserved.
struct PandoraBottomTabBar: View {
    let sections: [MainAppSection]
    let selectedRawValue: String
    let downloadsBadgeCount: Int
    let onSelect: (MainAppSection) -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var dragTranslation: CGFloat = 0
    @State private var isDragging = false
    @State private var suppressTapUntil: Date? = nil
    @GestureState private var dragTouching = false

    private var isCompactHeight: Bool { verticalSizeClass == .compact }
    private var barHeight: CGFloat { isCompactHeight ? 62 : 78 }

    /// Medallion (selected oval) geometry: around the icon
    /// only, above the serif label.
    private var medallionHeight: CGFloat { isCompactHeight ? 36 : 44 }
    private var medallionCenterY: CGFloat { isCompactHeight ? 21 : 27 }

    private var selectedIndex: Int {
        sections.firstIndex(where: { $0.rawValue == selectedRawValue }) ?? 0
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let count = max(sections.count, 1)
            let tabWidth = width / CGFloat(count)
            // Medallion centre follows the finger while
            // scrubbing, clamped to the first/last tab centres.
            let restingCenter = tabWidth * (CGFloat(selectedIndex) + 0.5)
            let bubbleCenter = min(
                max(restingCenter + dragTranslation, tabWidth * 0.5),
                width - tabWidth * 0.5
            )
            let previewIndex = min(
                max(Int(bubbleCenter / tabWidth), 0),
                count - 1
            )

            ZStack {
                barBackground(width: width)
                tabDividers(width: width, tabWidth: tabWidth, count: count)
                selectionMedallion(width: min(tabWidth - 22, 84))
                    .position(x: bubbleCenter, y: medallionCenterY)
                HStack(spacing: 0) {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        tabButton(section, isPreviewSelected: index == previewIndex)
                            .frame(width: tabWidth, height: barHeight)
                    }
                }
                finial.offset(x: -width / 2 + 1)
                finial.offset(x: width / 2 - 1)
            }
            .frame(width: width, height: barHeight)
            .contentShape(Capsule(style: .continuous))
            .simultaneousGesture(scrubGesture(tabWidth: tabWidth, count: count))
            .onChange(of: dragTouching) { touching in
                // Gesture cancelled by the system/scroll view:
                // onEnded may never fire, so snap the medallion
                // back to the committed selection instead of
                // stranding it.
                if !touching && isDragging {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                        dragTranslation = 0
                        isDragging = false
                    }
                }
            }
        }
        .frame(height: barHeight)
        .frame(maxWidth: 620)
        .padding(.horizontal, 14)
        .padding(.bottom, 2)
        .shadow(color: Color.black.opacity(0.45), radius: 18, x: 0, y: 8)
    }

    private func scrubGesture(tabWidth: CGFloat, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .updating($dragTouching) { _, state, _ in state = true }
            .onChanged { value in
                isDragging = true
                dragTranslation = value.translation.width
            }
            .onEnded { value in
                let restingCenter = tabWidth * (CGFloat(selectedIndex) + 0.5)
                let endCenter = min(
                    max(restingCenter + value.translation.width, tabWidth * 0.5),
                    tabWidth * CGFloat(count) - tabWidth * 0.5
                )
                let target = min(max(Int(endCenter / tabWidth), 0), count - 1)
                // The button under the finger must not fire on
                // touch-up and override the drag's snap target.
                suppressTapUntil = Date().addingTimeInterval(0.35)
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    dragTranslation = 0
                    isDragging = false
                    if sections.indices.contains(target) {
                        onSelect(sections[target])
                    }
                }
            }
    }

    // MARK: - Chrome

    /// Layered reliquary rim. The base is the exact Anime
    /// Filters section material (see the type comment); the
    /// inset hairline is a deliberate second rim inside the
    /// lining, not a duplicate stroke on the same edge.
    private func barBackground(width: CGFloat) -> some View {
        ZStack {
            LunaPandoraGlassSurface(
                shape: Capsule(style: .continuous),
                tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                lining: .gold,
                realGlass: true
            )
            // Deep indigo depth at the base of the glass,
            // fading out before the medallion row.
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.clear,
                            Color(red: 0.04, green: 0.05, blue: 0.18).opacity(0.35)
                        ],
                        startPoint: .center,
                        endPoint: .bottom
                    )
                )
            // Diagonal specular streak across the upper glass.
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.clear,
                            Color.white.opacity(0.16),
                            Color.white.opacity(0.03),
                            Color.clear
                        ],
                        startPoint: UnitPoint(x: 0.08, y: 0),
                        endPoint: UnitPoint(x: 0.62, y: 1)
                    )
                )
            // Inner gold hairline rim, inset from the lining.
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            KitsuneVisualTheme.kitsune.accent.opacity(0.55),
                            KitsuneVisualTheme.kitsune.border.opacity(0.28),
                            KitsuneVisualTheme.kitsune.accent.opacity(0.45)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.7
                )
                .padding(4.5)
            // Sparse diamond dust set into the upper rim.
            ForEach(0..<9, id: \.self) { index in
                let fraction = CGFloat(index) / 8
                DiamondShape()
                    .fill(KitsuneVisualTheme.kitsune.accent.opacity(index % 2 == 0 ? 0.75 : 0.40))
                    .frame(width: 3.4, height: 4.6)
                    .offset(
                        x: -width / 2 + 34 + fraction * max(width - 68, 0),
                        y: -barHeight / 2 + 8.5
                    )
            }
        }
        .allowsHitTesting(false)
    }

    /// Gold hairline between neighbouring tabs, with a small
    /// diamond at its centre.
    private func tabDividers(width: CGFloat, tabWidth: CGFloat, count: Int) -> some View {
        ZStack {
            ForEach(1..<max(count, 1), id: \.self) { index in
                ZStack {
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.clear,
                                    KitsuneVisualTheme.kitsune.accent.opacity(0.45),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 0.7, height: barHeight - 30)
                    DiamondShape()
                        .fill(KitsuneVisualTheme.kitsune.accent.opacity(0.85))
                        .frame(width: 5, height: 7)
                }
                .offset(x: -width / 2 + tabWidth * CGFloat(index))
            }
        }
        .allowsHitTesting(false)
    }

    /// Glowing gold selected oval: a double-ring medallion
    /// around the icon, radial gold glow inside, diamond
    /// marker crowning its top edge.
    private func selectionMedallion(width: CGFloat) -> some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 1.0, green: 0.88, blue: 0.58).opacity(0.46),
                            Color(red: 0.95, green: 0.72, blue: 0.35).opacity(0.24),
                            Color(red: 0.85, green: 0.58, blue: 0.22).opacity(0.08)
                        ],
                        center: .center,
                        startRadius: 3,
                        endRadius: max(width, medallionHeight) * 0.62
                    )
                )
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.34), Color.clear],
                        startPoint: .top,
                        endPoint: .center
                    )
                )
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color(red: 1.0, green: 0.92, blue: 0.66),
                            Color(red: 0.92, green: 0.70, blue: 0.34).opacity(0.85)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.3
                )
            Capsule(style: .continuous)
                .strokeBorder(
                    KitsuneVisualTheme.kitsune.accent.opacity(0.45),
                    lineWidth: 0.7
                )
                .padding(3)
            // Diamond marker on the crown of the oval.
            ZStack {
                DiamondShape()
                    .fill(Color(red: 0.08, green: 0.08, blue: 0.22))
                DiamondShape()
                    .stroke(KitsuneVisualTheme.kitsune.accent, lineWidth: 1)
                Circle()
                    .fill(KitsuneVisualTheme.kitsune.accent)
                    .frame(width: 2.6, height: 2.6)
            }
            .frame(width: 10, height: 14)
            .offset(y: -medallionHeight / 2)
        }
        .frame(width: width, height: medallionHeight)
        .shadow(color: Color(red: 0.98, green: 0.76, blue: 0.38).opacity(0.55),
                radius: 14, x: 0, y: 0)
        .allowsHitTesting(false)
    }

    /// Diamond-set finial on each end of the gold lining:
    /// double diamond (outer ring, inner filled stone) with
    /// sparkle points above and below.
    private var finial: some View {
        ZStack {
            DiamondShape()
                .fill(Color(red: 0.07, green: 0.08, blue: 0.20))
            DiamondShape()
                .stroke(KitsuneVisualTheme.kitsune.accent.opacity(0.95), lineWidth: 1.1)
            DiamondShape()
                .fill(KitsuneVisualTheme.kitsune.accent.opacity(0.90))
                .frame(width: 5.5, height: 8)
            SparkleShape()
                .fill(KitsuneVisualTheme.kitsune.accent.opacity(0.85))
                .frame(width: 7, height: 7)
                .offset(y: -15)
            SparkleShape()
                .fill(KitsuneVisualTheme.kitsune.accent.opacity(0.85))
                .frame(width: 7, height: 7)
                .offset(y: 15)
        }
        .frame(width: 15, height: 22)
        .allowsHitTesting(false)
    }

    // MARK: - Tabs

    private func tabButton(_ section: MainAppSection, isPreviewSelected: Bool) -> some View {
        Button {
            if let suppressTapUntil, Date() < suppressTapUntil { return }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                onSelect(section)
            }
        } label: {
            VStack(spacing: isCompactHeight ? 3 : 5) {
                tabIcon(section, selected: isPreviewSelected)
                    .frame(height: isCompactHeight ? 30 : 38)
                    .overlay(alignment: .topTrailing) {
                        if section == .downloads && downloadsBadgeCount > 0 {
                            Text("\(downloadsBadgeCount)")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(Color(red: 0.10, green: 0.08, blue: 0.02))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(KitsuneVisualTheme.kitsune.accent))
                                .offset(x: 16, y: -4)
                        }
                    }
                Text(section.title)
                    .font(.custom("Georgia", size: isCompactHeight ? 11.5 : 13))
                    .foregroundStyle(
                        isPreviewSelected
                            ? Color(red: 0.99, green: 0.88, blue: 0.60)
                            : Color(red: 0.72, green: 0.76, blue: 0.82).opacity(0.92)
                    )
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(section.title)
        .accessibilityIdentifier("tab.\(section.rawValue)")
        .accessibilityAddTraits(isPreviewSelected ? [.isSelected] : [])
    }

    @ViewBuilder
    private func tabIcon(_ section: MainAppSection, selected: Bool) -> some View {
        // Selected gold, unselected silver-blue (the silver
        // lining colour), both drawn as ornate line icons.
        let tint: Color = selected
            ? Color(red: 0.99, green: 0.85, blue: 0.52)
            : Color(red: 0.72, green: 0.76, blue: 0.82)
        switch section {
        case .library:
            // Open book with page lines and a diamond bookmark
            // ribbon hanging from the spine.
            ZStack {
                OpenBookShape()
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                    .frame(width: 38, height: 26)
                    .overlay {
                        // Page lines either side of the spine.
                        HStack(spacing: 13) {
                            VStack(spacing: 3.5) {
                                ForEach(0..<3, id: \.self) { _ in
                                    Capsule().fill(tint.opacity(0.65))
                                        .frame(width: 9, height: 1.1)
                                }
                            }
                            VStack(spacing: 3.5) {
                                ForEach(0..<3, id: \.self) { _ in
                                    Capsule().fill(tint.opacity(0.65))
                                        .frame(width: 9, height: 1.1)
                                }
                            }
                        }
                        .offset(y: 1)
                    }
                Rectangle()
                    .fill(tint.opacity(0.85))
                    .frame(width: 1.2, height: 20)
                    .offset(y: 1)
                DiamondShape()
                    .fill(tint)
                    .frame(width: 6, height: 8.5)
                    .offset(y: 15)
            }
            .shadow(color: selected ? tint.opacity(0.65) : .clear, radius: 6)
        case .downloads:
            // Down arrow inside a double gothic arch, diamond
            // keystone at the apex, plinth diamonds at the base.
            ZStack {
                GothicArchShape()
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 30, height: 34)
                GothicArchShape()
                    .stroke(tint.opacity(0.55), style: StrokeStyle(lineWidth: 0.9, lineCap: .round, lineJoin: .round))
                    .frame(width: 23, height: 28)
                    .offset(y: 2)
                Image(systemName: "arrow.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .offset(y: 3)
                DiamondShape()
                    .fill(tint)
                    .frame(width: 5.5, height: 7.5)
                    .offset(y: -18)
                DiamondShape()
                    .fill(tint.opacity(0.8))
                    .frame(width: 4, height: 5.5)
                    .offset(x: -13, y: 17)
                DiamondShape()
                    .fill(tint.opacity(0.8))
                    .frame(width: 4, height: 5.5)
                    .offset(x: 13, y: 17)
            }
            .shadow(color: selected ? tint.opacity(0.65) : .clear, radius: 6)
        case .search:
            // Hand-drawn lens with a four-point sparkle inside,
            // a diamond-set handle end and a diamond above.
            ZStack {
                Circle()
                    .stroke(tint, lineWidth: 1.8)
                    .frame(width: 24, height: 24)
                    .offset(x: -3, y: -3)
                Circle()
                    .stroke(tint.opacity(0.45), lineWidth: 0.8)
                    .frame(width: 19, height: 19)
                    .offset(x: -3, y: -3)
                SparkleShape()
                    .fill(tint)
                    .frame(width: 11, height: 11)
                    .offset(x: -3, y: -3)
                Capsule()
                    .fill(tint)
                    .frame(width: 3, height: 13)
                    .rotationEffect(.degrees(-45))
                    .offset(x: 9.5, y: 9.5)
                DiamondShape()
                    .stroke(tint.opacity(0.9), lineWidth: 1)
                    .frame(width: 6, height: 8)
                    .offset(x: 15, y: 15)
                DiamondShape()
                    .fill(tint.opacity(0.85))
                    .frame(width: 4.5, height: 6)
                    .offset(x: -3, y: -18)
            }
            .shadow(color: selected ? tint.opacity(0.65) : .clear, radius: 6)
        }
    }
}

/// Four-point sparkle (concave diamond) for the bar finials
/// and the Search lens.
private struct SparkleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let cx = rect.midX
        let cy = rect.midY
        let waistX = rect.width * 0.16
        let waistY = rect.height * 0.16
        path.move(to: CGPoint(x: cx, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: cy),
                          control: CGPoint(x: cx + waistX, y: cy - waistY))
        path.addQuadCurve(to: CGPoint(x: cx, y: rect.maxY),
                          control: CGPoint(x: cx + waistX, y: cy + waistY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: cy),
                          control: CGPoint(x: cx - waistX, y: cy + waistY))
        path.addQuadCurve(to: CGPoint(x: cx, y: rect.minY),
                          control: CGPoint(x: cx - waistX, y: cy - waistY))
        path.closeSubpath()
        return path
    }
}

private struct DiamondShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.closeSubpath()
        return path
    }
}

/// Open book outline: two curved pages meeting at a centre spine,
/// with a shallow base curve like the reference icon.
private struct OpenBookShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let spineTop = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.22)
        let spineBottom = CGPoint(x: rect.midX, y: rect.maxY - rect.height * 0.08)
        // Left page.
        path.move(to: spineTop)
        path.addCurve(
            to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.08),
            control1: CGPoint(x: rect.minX + rect.width * 0.28, y: rect.minY),
            control2: CGPoint(x: rect.minX + rect.width * 0.10, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - rect.height * 0.22))
        path.addCurve(
            to: spineBottom,
            control1: CGPoint(x: rect.minX + rect.width * 0.16, y: rect.maxY - rect.height * 0.30),
            control2: CGPoint(x: rect.minX + rect.width * 0.34, y: rect.maxY - rect.height * 0.20)
        )
        // Right page.
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.maxY - rect.height * 0.22),
            control1: CGPoint(x: rect.maxX - rect.width * 0.34, y: rect.maxY - rect.height * 0.20),
            control2: CGPoint(x: rect.maxX - rect.width * 0.16, y: rect.maxY - rect.height * 0.30)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.08))
        path.addCurve(
            to: spineTop,
            control1: CGPoint(x: rect.maxX - rect.width * 0.10, y: rect.minY),
            control2: CGPoint(x: rect.maxX - rect.width * 0.28, y: rect.minY)
        )
        return path
    }
}

/// Pointed gothic arch frame for the Downloads icon.
private struct GothicArchShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let shoulderY = rect.minY + rect.height * 0.34
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: shoulderY))
        path.addQuadCurve(
            to: CGPoint(x: rect.midX, y: rect.minY),
            control: CGPoint(x: rect.minX + rect.width * 0.06, y: rect.minY + rect.height * 0.10)
        )
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: shoulderY),
            control: CGPoint(x: rect.maxX - rect.width * 0.06, y: rect.minY + rect.height * 0.10)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        // Base plinth line.
        path.move(to: CGPoint(x: rect.minX - 2, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX + 2, y: rect.maxY))
        return path
    }
}

private struct PandoraTabBarContentInsetModifier: ViewModifier {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: verticalSizeClass == .compact ? 70 : 88)
        }
    }
}

extension View {
    /// Bottom safe-area room for the floating Pandora tab bar, so
    /// tab content is never hidden behind it (the native tab bar
    /// that used to provide this inset is hidden).
    func pandoraTabBarContentInset() -> some View {
#if os(tvOS)
        self
#else
        modifier(PandoraTabBarContentInsetModifier())
#endif
    }
}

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
        let availableTabs = MainTabConfiguration.shared.tabsForDisplay
        let firstAvailable = availableTabs.first ?? .library
        return AppTab(rawValue: firstAvailable.rawValue) ?? .library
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
        // The floating PandoraBottomTabBar replaces the native bar
        // (user reference image, 2027-01-01); hide the system one
        // so it cannot resurface over pushed pages. TabView still
        // owns content/selection/order underneath.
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
                            tvPlacementActive: false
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
                            tvPlacementActive: false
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
                        tvPlacementActive: false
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
                        DownloadsView().pandoraTabBarContentInset()
                    }
#if !os(tvOS)
                    .badge(downloadManager.activeDownloadCount > 0 ? downloadManager.activeDownloadCount : 0)
#endif
                case .search:
                    Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                        SearchView().pandoraTabBarContentInset()
                    }
                case .library:
                    Tab("Library", systemImage: "books.vertical.fill", value: AppTab.library) {
                        LibraryView().pandoraTabBarContentInset()
                    }
                }
            }
        }
#if !os(tvOS)
        .tabBarMinimizeBehavior(.never)
        .lunaHideTabBar()
        .overlay(alignment: .bottom) {
            if !showingSettings && !playerCoversInterface {
                PandoraBottomTabBar(
                    sections: tabConfiguration.tabsForDisplay,
                    selectedRawValue: selectedTab.rawValue,
                    downloadsBadgeCount: downloadManager.activeDownloadCount
                ) { section in
                    if let tab = AppTab(rawValue: section.rawValue) {
                        selectedTab = tab
                    }
                }
            }
        }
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
                        DownloadsView().pandoraTabBarContentInset()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(AppTab.downloads)
#if !os(tvOS)
                            .badge(downloadManager.activeDownloadCount > 0 ? downloadManager.activeDownloadCount : 0)
#endif
                    case .search:
                        SearchView().pandoraTabBarContentInset()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(AppTab.search)
                    case .library:
                        LibraryView().pandoraTabBarContentInset()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(AppTab.library)
                    }
                }
            }
        }
        .tint(theme.effectiveAccentColor)
#if !os(tvOS)
        .lunaHideTabBar()
        .overlay(alignment: .bottom) {
            if !showingSettings && !playerCoversInterface {
                PandoraBottomTabBar(
                    sections: tabConfiguration.tabsForDisplay,
                    selectedRawValue: selectedTab.rawValue,
                    downloadsBadgeCount: downloadManager.activeDownloadCount
                ) { section in
                    if let tab = AppTab(rawValue: section.rawValue) {
                        selectedTab = tab
                    }
                }
            }
        }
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
        return availableTabs.first ?? .library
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
        // See ContentView: PandoraBottomTabBar replaces the native
        // bar; hide the system one so it cannot resurface.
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
                    tvPlacementActive: false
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
                        DownloadsView().pandoraTabBarContentInset()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(ExperimentalMediaTab.downloads)
                            .badge(downloadManager.activeDownloadCount > 0 ? downloadManager.activeDownloadCount : 0)
                    case .search:
                        SearchView().pandoraTabBarContentInset()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(ExperimentalMediaTab.search)
                    case .library:
                        LibraryView().pandoraTabBarContentInset()
                            .tabItem { Image(systemName: section.systemImage); Text(section.title) }
                            .tag(ExperimentalMediaTab.library)
                    }
                }
            }
        }
        .tint(theme.effectiveAccentColor)
        .lunaHideTabBar()
        .overlay(alignment: .bottom) {
            if !showingSettings && !playerCoversInterface {
                PandoraBottomTabBar(
                    sections: tabConfiguration.tabsForDisplay,
                    selectedRawValue: selectedTab.rawValue,
                    downloadsBadgeCount: downloadManager.activeDownloadCount
                ) { section in
                    if let tab = ExperimentalMediaTab(rawValue: section.rawValue) {
                        selectedTab = tab
                    }
                }
            }
        }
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
