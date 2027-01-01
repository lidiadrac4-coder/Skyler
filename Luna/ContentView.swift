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

    var body: some View {
        List {
            LunaScrollingPageHeading("Main Sections")
                .lunaSettingsHeadingRow()
            // One subject, one unified section card: the tab rows and
            // the Hide Downloads toggle together (user, 2026-12-31).
            // onMove stays on the ForEach, so reordering is unchanged.
            Section {
                ForEach(configuration.orderedSections) { section in
                    HStack(spacing: 12) {
                        KitsuneSettingsIcon(icon: section.systemImage, size: 38)
                        Text(section.title)
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: 17))
                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(2)
                        Spacer(minLength: 12)
                        // "Show" exactly once, as plain text beside
                        // an EMPTY-labelled toggle. KitsuneToggleStyle
                        // always renders configuration.label (plus an
                        // expanding Spacer) and ignores labelsHidden(),
                        // so Toggle("Show") + Text("Show") showed
                        // "Show Show" and the style's Spacer squeezed
                        // the section name to "..." (repeat,
                        // 2027-01-01 screenshots). Every other settings
                        // row already uses Toggle("") for this reason.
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
                    }
                    .accessibilityIdentifier("settings.tabs.\\(section.rawValue)")
                    // Gold lining surrounds the whole section:
                    // first row draws the top edge + corner arcs.
                    .lunaSettingsCardRow(position: section == configuration.orderedSections.first ? .first : .middle)
                }
                .onMove(perform: configuration.move)

                Toggle("Hide Downloads Tab When Empty", isOn: $hideDownloadsTabWhenEmpty)
                    .lunaSettingsCardRow(position: .last)
                    .tint(theme.effectiveAccentColor)
                    .accessibilityIdentifier("settings.tabs.hideDownloadsWhenEmpty")
                    .onChange(of: hideDownloadsTabWhenEmpty) { _ in
                        configuration.reload()
                    }
            }
            .lunaSettingsCardRow()
        }
        .lunaExperimentalSettingsRows()
        .lunaHideScrollIndicators()
        .lunaPageTitle("Main Sections")
        // Plain List painted its opaque system background over the
        // Kitsune backdrop; hide it and put the backdrop behind.
        .lunaSettingsStyle()
        .lunaSilverSettingsLining()
        .environment(\.editMode, .constant(.active))
    }
}


/// Pandora bottom liquid-glass bar (user-supplied reference image,
/// 2027-01-01): floating elongated capsule of deep midnight-blue
/// translucent glass with nebula/star sparkle inside, thin gold
/// lining with small diamond finials at both ends, ornate gold
/// open-book Library / gothic-arch Downloads / star-lens Search
/// icons, Pandora serif labels, and a glowing warm-gold oval
/// liquid-glass bubble around the selected tab. Drawn natively
/// (shapes/gradients/glass); the reference image is not embedded.
/// The native TabView still owns content, tab order/customisation,
/// Hide Downloads When Empty and selection state — this bar only
/// replaces its visible chrome, so switching behaviour, badges and
/// accessibility are preserved. The selection bubble morphs with
/// the finger during a drag and commits on release, like the
/// Browse segmented pill.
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

    private var selectedIndex: Int {
        sections.firstIndex(where: { $0.rawValue == selectedRawValue }) ?? 0
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let count = max(sections.count, 1)
            let tabWidth = width / CGFloat(count)
            // Bubble centre follows the finger while scrubbing,
            // clamped to the first/last tab centres.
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
                barBackground
                selectionBubble(width: tabWidth - 10)
                    .position(x: bubbleCenter, y: barHeight / 2)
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
                // onEnded may never fire, so snap the bubble back
                // to the committed selection instead of stranding it.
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

    private var barBackground: some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.05, green: 0.09, blue: 0.30).opacity(0.72),
                            Color(red: 0.03, green: 0.05, blue: 0.20).opacity(0.82),
                            Color(red: 0.10, green: 0.06, blue: 0.28).opacity(0.72)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            nebulaAndStars
                .clipShape(Capsule(style: .continuous))
            // Liquid-glass refraction: bright top rim light and a
            // soft diagonal specular streak, like the reference.
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.30),
                            Color.white.opacity(0.05),
                            Color.clear,
                            Color(red: 0.45, green: 0.60, blue: 1.0).opacity(0.10)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Capsule(style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color(red: 0.98, green: 0.85, blue: 0.55).opacity(0.95),
                            KitsuneVisualTheme.kitsune.border.opacity(0.55),
                            Color(red: 0.85, green: 0.65, blue: 0.32).opacity(0.90)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.1
                )
        }
        .allowsHitTesting(false)
    }

    private var nebulaAndStars: some View {
        ZStack {
            Ellipse()
                .fill(Color(red: 0.20, green: 0.35, blue: 0.95).opacity(0.35))
                .frame(width: 190, height: 54)
                .blur(radius: 22)
                .offset(x: -70, y: -8)
            Ellipse()
                .fill(Color(red: 0.45, green: 0.20, blue: 0.85).opacity(0.28))
                .frame(width: 170, height: 48)
                .blur(radius: 24)
                .offset(x: 90, y: 10)
            Ellipse()
                .fill(Color(red: 0.95, green: 0.75, blue: 0.40).opacity(0.16))
                .frame(width: 130, height: 40)
                .blur(radius: 20)
                .offset(x: 10, y: 14)
            // Deterministic star sparkle inside the glass.
            ForEach(0..<26, id: \.self) { index in
                let seed = Double(index * 37 + 11)
                let x = CGFloat((seed.truncatingRemainder(dividingBy: 97)) / 97.0 - 0.5) * 520
                let y = CGFloat((seed.truncatingRemainder(dividingBy: 53)) / 53.0 - 0.5) * (barHeight - 18)
                Circle()
                    .fill(Color.white.opacity(index % 4 == 0 ? 0.85 : 0.40))
                    .frame(width: index % 5 == 0 ? 2.2 : 1.2,
                           height: index % 5 == 0 ? 2.2 : 1.2)
                    .offset(x: x, y: y)
            }
        }
        .allowsHitTesting(false)
    }

    private func selectionBubble(width: CGFloat) -> some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 1.0, green: 0.88, blue: 0.58).opacity(0.42),
                            Color(red: 0.95, green: 0.72, blue: 0.35).opacity(0.22),
                            Color(red: 0.85, green: 0.58, blue: 0.22).opacity(0.08)
                        ],
                        center: .center,
                        startRadius: 4,
                        endRadius: max(width, barHeight) * 0.62
                    )
                )
            Capsule(style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.38), Color.clear],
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
        }
        .frame(width: width, height: barHeight - 10)
        .shadow(color: Color(red: 0.98, green: 0.76, blue: 0.38).opacity(0.55),
                radius: 14, x: 0, y: 0)
        .allowsHitTesting(false)
    }

    /// Small ornate diamond finial on each end of the gold lining.
    private var finial: some View {
        ZStack {
            DiamondShape()
                .fill(Color(red: 0.08, green: 0.08, blue: 0.22))
            DiamondShape()
                .stroke(KitsuneVisualTheme.kitsune.accent.opacity(0.95), lineWidth: 1.1)
            Circle()
                .fill(KitsuneVisualTheme.kitsune.accent)
                .frame(width: 3, height: 3)
        }
        .frame(width: 13, height: 19)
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
            VStack(spacing: isCompactHeight ? 1 : 3) {
                tabIcon(section, selected: isPreviewSelected)
                    .frame(height: isCompactHeight ? 26 : 34)
                    .overlay(alignment: .topTrailing) {
                        if section == .downloads && downloadsBadgeCount > 0 {
                            Text("\(downloadsBadgeCount)")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(Color(red: 0.10, green: 0.08, blue: 0.02))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(KitsuneVisualTheme.kitsune.accent))
                                .offset(x: 14, y: -5)
                        }
                    }
                Text(section.title)
                    .font(.custom("Georgia", size: isCompactHeight ? 12 : 13.5))
                    .foregroundStyle(
                        isPreviewSelected
                            ? Color(red: 0.99, green: 0.88, blue: 0.60)
                            : Color(red: 0.72, green: 0.78, blue: 0.92).opacity(0.92)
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
        let tint: Color = selected
            ? Color(red: 0.99, green: 0.85, blue: 0.52)
            : Color(red: 0.74, green: 0.80, blue: 0.94)
        switch section {
        case .library:
            // Ornate gold open book with a gothic diamond above.
            VStack(spacing: 0) {
                DiamondShape()
                    .stroke(tint, lineWidth: 1.1)
                    .frame(width: 7, height: 10)
                OpenBookShape()
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                    .frame(width: 36, height: 24)
                    .overlay {
                        // Centre spine of the open book.
                        Rectangle()
                            .fill(tint.opacity(0.85))
                            .frame(width: 1.2, height: 19)
                            .offset(y: 1)
                    }
                    .shadow(color: selected ? tint.opacity(0.65) : .clear, radius: 6)
            }
        case .downloads:
            // Down arrow inside a gothic arch frame.
            ZStack {
                GothicArchShape()
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 30, height: 36)
                Image(systemName: "arrow.down")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .offset(y: 2)
                DiamondShape()
                    .fill(tint)
                    .frame(width: 5, height: 7)
                    .offset(y: -19)
            }
            .shadow(color: selected ? tint.opacity(0.65) : .clear, radius: 6)
        case .search:
            // Ornate magnifying glass with a star inside the lens.
            ZStack {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 27, weight: .regular))
                    .foregroundStyle(tint)
                Image(systemName: "sparkle")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                    .offset(x: -3.5, y: -3.5)
                DiamondShape()
                    .stroke(tint.opacity(0.9), lineWidth: 1)
                    .frame(width: 6, height: 8)
                    .offset(y: -19)
            }
            .shadow(color: selected ? tint.opacity(0.65) : .clear, radius: 6)
        }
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
