import SwiftUI

struct AppHubSuppressionPreferenceKey: PreferenceKey {
    static var defaultValue: Bool = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension View {

    func hidesAppHub(_ hidden: Bool = true) -> some View {
        preference(key: AppHubSuppressionPreferenceKey.self, value: hidden)
    }
}

/// Section navigation carried by the gear edge button since the
/// bottom liquid-glass bar was removed (user, 2027-01-02). The
/// caller passes MainTabConfiguration.tabsForDisplay, which
/// already applies Main Sections visibility/order and Hide
/// Downloads When Empty, so Downloads is offered exactly when
/// it should be callable. The fan offers every section except
/// the current one, then Settings, so return navigation works
/// from Search/Downloads/Settings back to Library (and between
/// every pair of sections).
struct AppHubNavigation {
    let sections: [MainAppSection]
    let currentSection: MainAppSection?
    let downloadsBadgeCount: Int
    let onSelectSection: (MainAppSection) -> Void
}

struct AppHubPresentation: ViewModifier {
    @Binding var showingSettings: Bool
    let isSuppressed: Bool

    let tvPlacementActive: Bool
    var navigation: AppHubNavigation? = nil

    @State private var suppressedByScreen = false

    func body(content: Content) -> some View {
#if os(macOS)
        content
#elseif os(tvOS)
        content
            .overlay(alignment: .topTrailing) {
                if tvPlacementActive && !isSuppressed {
                    FloatingSettingsOverlay(showingSettings: $showingSettings)
                }
            }
#else
        content
            .onPreferenceChange(AppHubSuppressionPreferenceKey.self) { hidden in
                // Debounce: preference republishes with the same value
                // must not invalidate the overlay (handle flicker).
                guard hidden != suppressedByScreen else { return }
                suppressedByScreen = hidden
            }
            .overlay {
                // Always in the tree. Removing/re-inserting the overlay
                // when Settings or the player toggled suppression
                // recreated the handle (state reset + opacity
                // transition), which read as flicker. Suppression is
                // now visual + hit-testing only, with no animation.
                AppHubOverlay(showingSettings: $showingSettings, navigation: navigation)
                    .opacity(isSuppressed || suppressedByScreen ? 0 : 1)
                    .allowsHitTesting(!isSuppressed && !suppressedByScreen)
                    .accessibilityHidden(isSuppressed || suppressedByScreen)
            }
#endif
    }
}

extension View {
    func appHub(
        showingSettings: Binding<Bool>,
        isSuppressed: Bool,
        tvPlacementActive: Bool,
        navigation: AppHubNavigation? = nil
    ) -> some View {
        modifier(AppHubPresentation(
            showingSettings: showingSettings,
            isSuppressed: isSuppressed,
            tvPlacementActive: tvPlacementActive,
            navigation: navigation
        ))
    }
}

#if !os(tvOS)

struct AppHubAction: Identifiable {
    let id: String
    let systemImage: String
    let label: String

    var pulseTint: Color?
    /// Downloads active-count badge, carried over from the
    /// removed bottom bar; 0 shows nothing.
    var badgeCount: Int = 0

    let activate: (CGPoint) -> Void
}

enum AppHubMetrics {

    static let positionKey = "appHubHandlePosition"
    static let defaultPosition: Double = 0.45

    static var handleWidth: CGFloat { isIPad ? 12 : 10 }
    static var handleHeight: CGFloat { isIPad ? 64 : 44 }

    static let handleOverhang: CGFloat = 2
    static var hitWidth: CGFloat { isIPad ? 44 : 32 }
    static var hitHeight: CGFloat { isIPad ? 84 : 56 }

    static var buttonDiameter: CGFloat { isIPad ? 56 : 44 }
    static var buttonIconSize: CGFloat { isIPad ? 23 : 18 }
    static var buttonHitDiameter: CGFloat { buttonDiameter + 12 }
    static var fanRadius: CGFloat { isIPad ? 112 : 88 }

    static let fanStep: Double = 38

    static let trackTopInset: CGFloat = 56

    static let trackBottomInset: CGFloat = 120

    static let fanTopGuard: CGFloat = 120
    static let fanBottomGuard: CGFloat = 140

    // Glass is translucent, so the handle needs more presence than
    // the old solid white capsule to stay visible over artwork.
    static let restingOpacity: Double = 1.0
    static let idleDelay: UInt64 = 4_000_000_000
    static let expandedIdleDelay: UInt64 = 24_000_000_000
}

private struct AppHubActionFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private enum AppHubDragIntent {
    case undecided
    case reposition
    case pull
}

#if !os(macOS)
struct AppHubOverlay: View {
    @Binding var showingSettings: Bool
    var navigation: AppHubNavigation? = nil

    @AppStorage(AppHubMetrics.positionKey, store: .standard) private var storedPosition: Double = AppHubMetrics.defaultPosition
    @AppStorage(OnboardingState.appHubHintPendingKey, store: .standard) private var onboardingHintPending = false

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion


    @State private var isExpanded = false
    @State private var showingOnboardingHint = false
    @State private var isIdle = false
    @State private var activatingActionID: String?
    @State private var actionFrames: [String: CGRect] = [:]
    @State private var isDraggingHandle = false
    @State private var interactionToken = 0

    private var inwardSign: CGFloat {
        layoutDirection == .rightToLeft ? 1 : -1
    }

    private var onboardingTint: Color {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        guard UIColor(KitsuneVisualTheme.kitsune.accent).getRed(&red, green: &green, blue: &blue, alpha: nil) else {
            return .white
        }
        return Color(red: Double(red * 0.45 + 0.55), green: Double(green * 0.45 + 0.55), blue: Double(blue * 0.45 + 0.55))
    }

    private var actions: [AppHubAction] {
        // Gear-button navigation (user, 2027-01-02): the bottom
        // bar is gone, so the fan calls the other sections —
        // from Library that is Search and Downloads (Downloads
        // only when tabsForDisplay includes it, i.e. downloads
        // exist under Hide Downloads When Empty) — and Settings
        // last, in the user's Main Sections order. From Search
        // or Downloads the same fan calls Library back.
        var result: [AppHubAction] = []
        if let navigation {
            for section in navigation.sections where section != navigation.currentSection {
                result.append(AppHubAction(
                    id: "section.\(section.rawValue)",
                    systemImage: section.systemImage,
                    label: section.title,
                    pulseTint: nil,
                    badgeCount: section == .downloads ? navigation.downloadsBadgeCount : 0,
                    activate: { _ in
                        navigation.onSelectSection(section)
                    }
                ))
            }
        }
        result.append(AppHubAction(
            id: "settings",
            systemImage: "gear",
            label: "Settings",
            pulseTint: nil,
            activate: { _ in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                    showingSettings = true
                }
            }
        ))
        return result
    }

    var body: some View {
        GeometryReader { proxy in
            let track = handleTrack(in: proxy)
            let handleY = resolvedHandleY(in: track)
            let anchor = fanAnchor(handleY: handleY, in: proxy)
            let items = actions

            ZStack(alignment: .topLeading) {
                Color.clear
                    .allowsHitTesting(false)

                // Only in the tree while expanded: the liquid-glass action
                // button must not redraw on every handle-drag event.
                if isExpanded {
                    scrim

                    ForEach(Array(items.enumerated()), id: \.element.id) { index, action in
                        actionButton(action, index: index, count: items.count, anchor: anchor)
                    }
                }

                handle(centerY: handleY, in: proxy, track: track)
                    .id("appHubHandle")

                if showingOnboardingHint {
                    onboardingHint(centerY: handleY, in: proxy)
                        .transition(.opacity)
                }
            }
        }
        // Anchor to the physical screen edge in both orientations. Without
        // this the overlay lives inside the safe area, so landscape's large
        // side inset (notch/Dynamic Island) shifts the handle inwards.
        .ignoresSafeArea()
        .coordinateSpace(name: "AppHubOverlay")
        .onPreferenceChange(AppHubActionFramePreferenceKey.self) { frames in
            // Guarded: an equal-value assignment still invalidates
            // this overlay and recreates the handle mid-drag.
            guard frames != actionFrames else { return }
            actionFrames = frames
        }
        .task(id: onboardingHintPending) {
            guard onboardingHintPending else {
                showingOnboardingHint = false
                return
            }
            do {
                try await Task.sleep(nanoseconds: 650_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, onboardingHintPending, !isExpanded else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) {
                showingOnboardingHint = true
                isIdle = false
            }
        }
        .task(id: interactionToken) {
            let wasExpanded = isExpanded
            let delay = wasExpanded ? AppHubMetrics.expandedIdleDelay : AppHubMetrics.idleDelay
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            guard isExpanded == wasExpanded else { return }
            guard !onboardingHintPending else { return }
            guard !isDraggingHandle, activatingActionID == nil else { return }
            guard isExpanded || !isIdle else { return }
            withAnimation(.easeOut(duration: 0.5)) {
                isIdle = true
                isExpanded = false
            }
        }
    }

    private var scrim: some View {
        Color.black
            .opacity(isExpanded ? 0.28 : 0)
            .ignoresSafeArea()
            .allowsHitTesting(isExpanded)
            .onTapGesture { collapse() }
            .animation(.easeOut(duration: 0.22), value: isExpanded)
    }

    private func handle(centerY: CGFloat, in proxy: GeometryProxy, track: ClosedRange<CGFloat>) -> some View {
        let hitWidth = max(AppHubMetrics.hitWidth, 44)
        let x = layoutDirection == .rightToLeft
            ? hitWidth / 2
            : proxy.size.width - hitWidth / 2

        return AppHubHandleView(
            centerX: x,
            baseCenterY: centerY,
            track: track,
            inwardSign: inwardSign,
            isExpanded: isExpanded,
            // Read, not observed, here: ContentView observes
            // LunaTheme and re-renders this overlay on a theme
            // change. The handle itself must not observe the theme
            // (every publish recreated it mid-drag: flicker).
            glassTint: true
                ? KitsuneVisualTheme.kitsune.background.opacity(0.42)
                : Color.white.opacity(0.18),
            opacity: handleOpacity,
            showingOnboardingHint: showingOnboardingHint,
            onboardingTint: onboardingTint,
            onTap: { toggleExpansion() },
            onDragBegan: {
                if onboardingHintPending { dismissOnboardingHint() }
                // Guarded assignments only: every unguarded @State
                // write here re-runs this whole GeometryReader body
                // and recreates the handle view during the drag.
                if isIdle { isIdle = false }
                if !isDraggingHandle { isDraggingHandle = true }
            },
            onPull: {
                interactionToken &+= 1
                if !isExpanded { expand() }
            },
            onCommit: { newCenterY in
                commitPosition(centerY: newCenterY, track: track)
            },
            onDragEnded: {
                if isDraggingHandle { isDraggingHandle = false }
                interactionToken &+= 1
            }
        )
    }

    private func onboardingHint(centerY: CGFloat, in proxy: GeometryProxy) -> some View {
        let width = min(330, max(0, proxy.size.width - 32))
        let x = layoutDirection == .rightToLeft ? 16 + width / 2 : proxy.size.width - 16 - width / 2
        let accent = onboardingTint

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text("QUICK TIP").tracking(1.4)
                } icon: {
                    Image(systemName: "gearshape.fill")
                }
                .font(.system(.caption2, design: .rounded).weight(.bold))
                .foregroundColor(accent)

                Text("Sections and Settings live here")
                    .font(.system(.headline, design: .rounded))
                    .foregroundColor(.white)

                Text("Tap the glowing capsule to switch sections or open Settings.")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)

                Button(action: dismissOnboardingHint) {
                    Text("Got it")
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .foregroundColor(accent)
                        .frame(minHeight: 44)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss settings tip")
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(red: 0.075, green: 0.065, blue: 0.11).opacity(0.97))
                    .overlay {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(accent.opacity(0.35), lineWidth: 1)
                    }
            }
            .shadow(color: .black.opacity(0.25), radius: 18, y: 8)

            AppHubHintArrow()
                .stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: 36, height: 24)
                .scaleEffect(x: layoutDirection == .rightToLeft ? -1 : 1)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
        .frame(width: width)
        .accessibilityElement(children: .contain)
        .accessibilitySortPriority(1)
        .position(x: x, y: centerY)
    }

    private func dismissOnboardingHint() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            showingOnboardingHint = false
            onboardingHintPending = false
        }
        interactionToken &+= 1
    }

    private func actionButton(
        _ action: AppHubAction,
        index: Int,
        count: Int,
        anchor: CGPoint
    ) -> some View {
        let offset = fanOffset(index: index, count: count)
        let isActivating = activatingActionID == action.id

        return Button {
            activate(action)
        } label: {
            ZStack {
                if let tint = action.pulseTint {
                    AppHubActionPulse(isActive: isActivating, tint: tint)
                }

                Image(systemName: action.systemImage)
                    .font(.system(size: AppHubMetrics.buttonIconSize, weight: .semibold))
                    .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                    .rotationEffect(.degrees(isActivating ? -12 : 0))
                    .scaleEffect(isActivating ? 1.16 : 1)
            }
            .frame(width: AppHubMetrics.buttonDiameter, height: AppHubMetrics.buttonDiameter)
            // Real interactive liquid glass (applyLiquidGlassBackground's
            // default blur-free look read as a flat disc); single gold
            // lining inside the glass shape morphs with it.
            .lunaLiquidGlass(
                in: Circle(),
                tint: Color.white.opacity(0.10),
                interactive: true
            )
            .scaleEffect(isActivating ? 0.94 : 1)
            .frame(width: AppHubMetrics.buttonHitDiameter, height: AppHubMetrics.buttonHitDiameter)
            .contentShape(Circle())
            .overlay(alignment: .topTrailing) {
                if action.badgeCount > 0 {
                    Text("\(action.badgeCount)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(red: 0.10, green: 0.08, blue: 0.02))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background {
                            Capsule(style: .continuous)
                                .fill(KitsuneVisualTheme.kitsune.accent)
                        }
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: AppHubActionFramePreferenceKey.self,
                    value: [action.id: proxy.frame(in: .named("AppHubOverlay"))]
                )
            }
        }
        .shadow(color: .black.opacity(0.3), radius: 8, x: 0, y: 4)
        .accessibilityLabel(action.badgeCount > 0 ? "\(action.label), \(action.badgeCount) active" : action.label)
        .transition(.scale(scale: 0.3).combined(with: .opacity))
        .allowsHitTesting(isExpanded)
        .animation(
            .spring(response: 0.34, dampingFraction: 0.76).delay(Double(index) * 0.035),
            value: isExpanded
        )
        .position(
            x: anchor.x + (isExpanded ? offset.width : 0),
            y: anchor.y + (isExpanded ? offset.height : 0)
        )
    }

    private func handleTrack(in proxy: GeometryProxy) -> ClosedRange<CGFloat> {
        // Proportional track (15%...85% of height): the stored fraction maps
        // to the same relative place in portrait and landscape. The old
        // fixed 56/120pt insets compressed and shifted the handle in
        // landscape's short height.
        let height = proxy.size.height
        let midpoint = height / 2
        let lower = min(max(height * 0.15, proxy.safeAreaInsets.top + 28), midpoint)
        let upper = max(min(height * 0.85, height - proxy.safeAreaInsets.bottom - 28), midpoint)
        return lower...upper
    }

    private func resolvedHandleY(in track: ClosedRange<CGFloat>) -> CGFloat {
        let span = track.upperBound - track.lowerBound
        return track.lowerBound + CGFloat(storedPosition.clampedToUnitInterval) * span
    }

    private func fanAnchor(handleY: CGFloat, in proxy: GeometryProxy) -> CGPoint {
        let midpoint = proxy.size.height / 2
        let lower = min(max(proxy.size.height * 0.18, AppHubMetrics.fanTopGuard * 0.6), midpoint)
        let upper = max(min(proxy.size.height * 0.82, proxy.size.height - AppHubMetrics.fanBottomGuard * 0.6), midpoint)
        let x = layoutDirection == .rightToLeft
            ? AppHubMetrics.hitWidth / 2
            : proxy.size.width - AppHubMetrics.hitWidth / 2
        return CGPoint(x: x, y: min(max(handleY, lower), upper))
    }

    private func fanOffset(index: Int, count: Int) -> CGSize {
        guard count > 0 else { return .zero }
        let middle = Double(count - 1) / 2
        let angle = (Double(index) - middle) * AppHubMetrics.fanStep * .pi / 180
        return CGSize(
            width: inwardSign * AppHubMetrics.fanRadius * CGFloat(cos(angle)),
            height: AppHubMetrics.fanRadius * CGFloat(sin(angle))
        )
    }

    private var handleOpacity: Double {
        // Constant: the old idle dim (0.9 -> 0.55 after 4s, back to
        // full on touch) made the handle visibly flicker/pulse.
        AppHubMetrics.restingOpacity
    }

    private func commitPosition(centerY: CGFloat, track: ClosedRange<CGFloat>) {
        let span = track.upperBound - track.lowerBound
        guard span > 0 else { return }
        let clamped = min(max(centerY, track.lowerBound), track.upperBound)
        storedPosition = Double((clamped - track.lowerBound) / span).clampedToUnitInterval
    }

    private func toggleExpansion() {
        if isExpanded {
            collapse()
        } else {
            expand()
        }
    }

    private func expand() {
        if onboardingHintPending { dismissOnboardingHint() }
        wake()
        interactionToken &+= 1
#if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
#endif
        withAnimation(.spring(response: 0.34, dampingFraction: 0.76)) {
            isExpanded = true
        }
    }

    private func collapse() {
        interactionToken &+= 1
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            isExpanded = false
        }
    }

    private func wake() {
        // No animation: idle no longer changes opacity, and an
        // easeOut transaction here fought the expand spring.
        isIdle = false
    }

    private func activate(_ action: AppHubAction) {
        guard activatingActionID == nil else { return }
        wake()
        interactionToken &+= 1

        let frame = actionFrames[action.id]
        let origin = frame.map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero

        if action.pulseTint != nil {

            withAnimation(.spring(response: 0.28, dampingFraction: 0.58)) {
                activatingActionID = action.id
            }
        } else {
            collapse()
        }

        action.activate(origin)
    }

}


/// The edge handle. It owns ONE absolute centre-Y while touched
/// (`heldCenterY`) and renders exactly that; the committed
/// `baseCenterY` is only read when no drag/commit is in flight.
///
/// Why the previous offset design flickered (2026-12-30 repeat):
/// 1. Rendered Y was baseCenterY + dragOffsetY. On drag end the
///    commit updated baseCenterY first, so one frame rendered
///    newBase + oldOffset (double-applied, past the finger), then
///    onChange cleared the offset and it snapped back.
/// 2. DragGesture used the default .local coordinate space, whose
///    origin moves with the offset view, feeding the translation
///    back into itself as jitter while moving up/down.
/// 3. `.transaction { animation = nil }` sat BEFORE .position/
///    .offset in the modifier chain, so it never covered the
///    transform: parent springs (expand/idle/suppression) could
///    animate the offset, stretching the capsule.
/// 4. clampedOffsetY returned 0 the moment intent became .pull or
///    isExpanded flipped, snapping the capsule back to base
///    mid-gesture, away from the finger.
/// 5. The handle observed LunaTheme.shared, so any theme publish
///    recreated it during a drag.
/// Fixes: absolute held Y (no double-apply frame is possible),
/// gesture in the overlay's named (fixed) coordinate space, a
/// single .position transform with the no-animation transaction
/// outermost, Y frozen (not snapped) on pull, tint passed in.
private struct AppHubHandleView: View {
    let centerX: CGFloat
    let baseCenterY: CGFloat
    let track: ClosedRange<CGFloat>
    let inwardSign: CGFloat
    let isExpanded: Bool
    let glassTint: Color
    let opacity: Double
    let showingOnboardingHint: Bool
    let onboardingTint: Color
    let onTap: () -> Void
    let onDragBegan: () -> Void
    let onPull: () -> Void
    let onCommit: (CGFloat) -> Void
    let onDragEnded: () -> Void

    /// Absolute centre-Y while dragging and until the committed
    /// baseCenterY catches up. Nil = follow baseCenterY.
    @State private var heldCenterY: CGFloat?
    /// baseCenterY captured on the first drag event, so parent
    /// re-renders during the drag cannot shift the reference.
    @State private var dragStartCenterY: CGFloat?
    @State private var intent: AppHubDragIntent = .undecided
    @State private var beganNotified = false

    private var displayedCenterY: CGFloat {
        // Clamp even the held value: rotating mid-drag otherwise
        // leaves the handle below the landscape screen.
        clamped(heldCenterY ?? baseCenterY)
    }

    private func clamped(_ y: CGFloat) -> CGFloat {
        min(max(y, track.lowerBound), track.upperBound)
    }

    var body: some View {
        AppHubHandleGlass(tint: glassTint, inwardSign: inwardSign)
            .equatable()
            .background {
                if showingOnboardingHint {
                    AppHubOnboardingGlow(tint: onboardingTint)
                }
            }
            .offset(x: -inwardSign * AppHubMetrics.handleOverhang)
            .opacity(opacity)
            // 44pt-wide hit area so it is easy to grab at the edge.
            .frame(width: max(AppHubMetrics.hitWidth, 44), height: max(AppHubMetrics.hitHeight, 72), alignment: inwardSign < 0 ? .trailing : .leading)
            .contentShape(Rectangle())
            .onTapGesture { onTap() }
            .simultaneousGesture(dragGesture)
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Quick Actions")
            .accessibilityHint("Opens section and Settings shortcuts. Drag to move.")
            // One transform only (was .position + .offset, two
            // layers that could separate under animation), and the
            // no-animation transaction is outermost so it actually
            // covers the transform.
            .position(x: centerX, y: displayedCenterY)
            .transaction { $0.animation = nil }
            .onChange(of: baseCenterY) { _ in
                // The committed position arrived (or the track
                // moved, e.g. rotation): adopt baseCenterY. While
                // a drag is in flight, keep holding the finger Y.
                // Because rendering preferred heldCenterY, there
                // was no double-applied frame before this fires.
                if intent == .undecided {
                    heldCenterY = nil
                }
            }
    }

    private var dragGesture: some Gesture {
        // Named overlay space, NOT .local: the local origin moves
        // with this view, which fed translation back into itself.
        DragGesture(minimumDistance: 6, coordinateSpace: .named("AppHubOverlay"))
            .onChanged { value in
                if dragStartCenterY == nil {
                    dragStartCenterY = displayedCenterY
                }
                if !beganNotified {
                    beganNotified = true
                    onDragBegan()
                }
                if intent == .undecided {
                    let horizontal = value.translation.width * inwardSign
                    if horizontal > 10, abs(value.translation.width) > abs(value.translation.height) {
                        intent = .pull
                        onPull()
                    } else if abs(value.translation.height) >= 6 {
                        intent = .reposition
                    }
                }
                // On pull, freeze Y where it is instead of snapping
                // back to base; the fan opens around a still handle.
                guard intent != .pull, let start = dragStartCenterY else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    heldCenterY = clamped(start + value.translation.height)
                }
            }
            .onEnded { value in
                let start = dragStartCenterY ?? baseCenterY
                // Commit wherever the handle visually is (pull
                // included) and keep holding that exact Y until
                // baseCenterY catches up: no snap, no overshoot.
                let finalY = intent == .pull
                    ? displayedCenterY
                    : clamped(start + value.translation.height)
                heldCenterY = finalY
                intent = .undecided
                dragStartCenterY = nil
                beganNotified = false
                onCommit(finalY)
                onDragEnded()
            }
    }
}

/// The handle's liquid-glass capsule, isolated and Equatable so
/// unrelated theme/backdrop publishes never redraw (flicker) the
/// glass. Only a tint or edge change re-renders it.
private struct AppHubHandleGlass: View, Equatable {
    let tint: Color
    let inwardSign: CGFloat

    var body: some View {
        // Real liquid-glass texture with the single gold lining,
        // like every other Pandora orb (user, 2026-12-31: the
        // handle was a flat tint fill with no glass texture).
        // Non-interactive glass: interactive glass morphs/stretches
        // under the finger, which was the drag flicker. The surface
        // carries its own lining; no second stroke on top.
        LunaLiquidGlassSurface(
            shape: Capsule(style: .continuous),
            tint: tint,
            realGlass: true
        )
        .frame(width: AppHubMetrics.handleWidth, height: AppHubMetrics.handleHeight)
        // No shadow: its redraw trailed behind the capsule
        // during vertical drags, reading as separated lines.
    }
}

private struct AppHubHintArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY + 4))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.midY),
            control: CGPoint(x: rect.midX, y: rect.minY)
        )
        path.move(to: CGPoint(x: rect.maxX - 8, y: rect.midY - 7))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX - 9, y: rect.midY + 6))
        return path
    }
}

private struct AppHubOnboardingGlow: View {
    let tint: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isGlowing = false

    var body: some View {
        Capsule(style: .continuous)
            .fill(tint.opacity(0.65))
            .frame(width: AppHubMetrics.handleWidth + 4, height: AppHubMetrics.handleHeight + 8)
            .shadow(color: tint.opacity(0.9), radius: isGlowing ? 16 : 8)
            .shadow(color: tint.opacity(0.5), radius: isGlowing ? 30 : 18)
            .scaleEffect(isGlowing ? 1.12 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 1.4).repeatForever(autoreverses: true), value: isGlowing)
            .onAppear { isGlowing = !reduceMotion }
            .onChange(of: reduceMotion) { isGlowing = !$0 }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private extension Double {
    var clampedToUnitInterval: Double {
        guard isFinite else { return AppHubMetrics.defaultPosition }
        return Swift.min(Swift.max(self, 0), 1)
    }
}

#endif

#endif
