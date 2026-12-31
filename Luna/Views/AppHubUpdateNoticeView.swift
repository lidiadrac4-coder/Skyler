import SwiftUI

enum OnboardingState {
    static let completedKey = "eclipseOnboardingCompletedV1"
    static let appHubNoticeSeenKey = "eclipseAppHubNoticeSeenV1"
    static let appHubHintPendingKey = "eclipseAppHubHintPendingV1"

    private static let priorHistoryKeys: Set<String> = [
        "enabledCatalogs",
        "accentColor",
        "selectedAppearance",
        "searchHistory",
        "externalPlayer",
        "inAppPlayer",
        "hideSplashScreen"
    ]

    private static let priorHistoryKeyPrefixes = [
        "appearance",
        "atmosphere",
        "eclipse",
        "githubRelease",
        "mpv",
        "nuvio",
        "player",
        "services",
        "skyStream",
        "stremio",
        "subtitles_"
    ]

    static func bootstrapIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: completedKey) == nil else { return }
        defaults.set(installHasPriorHistory(defaults), forKey: completedKey)
    }

    private static func installHasPriorHistory(_ defaults: UserDefaults) -> Bool {
        let domain = defaults.persistentDomain(
            forName: Bundle.main.bundleIdentifier ?? "app.Eclipse"
        ) ?? [:]
        let hasAppWrittenKey = domain.keys.contains { key in
            priorHistoryKeys.contains(key)
                || priorHistoryKeyPrefixes.contains(where: key.hasPrefix)
        }
        if hasAppWrittenKey { return true }

        return FileManager.default.fileExists(atPath: ServiceStoreScope.sharedStoreURL.path)
    }
}

#if !os(tvOS)
private struct LunaStaggeredReveal<Content: View>: View {
    let index: Int
    let enabled: Bool
    private let content: Content
    @State private var revealed = false

    init(index: Int, enabled: Bool = true, @ViewBuilder content: () -> Content) {
        self.index = index
        self.enabled = enabled
        self.content = content()
    }

    var body: some View {
        if enabled {
            content
                .opacity(revealed ? 1 : 0)
                .offset(y: revealed ? 0 : 14)
                .onAppear {
                    guard !revealed else { return }
                    withAnimation(.easeOut(duration: 0.5).delay(Double(index) * 0.10)) {
                        revealed = true
                    }
                }
        } else {
            content
        }
    }
}

struct AppHubUpdateNoticeView: View {
    let onFinished: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var entered = false

    private var accent: Color { KitsuneVisualTheme.kitsune.accent }

    private var staggerEnabled: Bool { !reduceMotion }

    private var ctaRadius: CGFloat { isIPad ? 20 : 17 }

    var body: some View {
        ZStack {
            SettingsGradientBackground().ignoresSafeArea()

            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 22) {
                        LunaStaggeredReveal(index: 0, enabled: staggerEnabled) {
                            VStack(spacing: 6) {
                                Text("Welcome back")
                                    .font(.system(size: 28, weight: .semibold))
                                    .foregroundColor(.white)
                                    .multilineTextAlignment(.center)
                                    .minimumScaleFactor(0.7)

                                Text("Settings moved somewhere easier to reach. Tap the handle on the edge of the screen.")
                                    .font(.footnote)
                                    .foregroundColor(.white.opacity(0.6))
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 24)
                            }
                        }

                        LunaStaggeredReveal(index: 1, enabled: staggerEnabled) {
                            AppHubOnboardingDiagram(accent: accent)
                        }

                        LunaStaggeredReveal(index: 2, enabled: staggerEnabled) {
                            GlassSection {
                                VStack(spacing: 0) {
                                    GlassDetailRow(
                                        icon: "gear",
                                        iconColor: .gray,
                                        title: "Settings"
                                    ) {
                                        EmptyView()
                                    }
                                }
                            }
                        }

                        LunaStaggeredReveal(index: 3, enabled: staggerEnabled) {
                            GlassSectionFooter("Drag the handle to move it up or down. Nothing else changed — your library, history and sources are where you left them.")
                        }
                    }
                    .padding(.top, 28)
                    .padding(.bottom, 24)
                    .frame(maxWidth: 620)
                    .frame(maxWidth: .infinity)
                }

                Button {
                    finish()
                } label: {
                    Text("Got it")
                        .font(.system(size: isIPad ? 25 : 22, weight: .bold))
                        .foregroundColor(.black)
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: isIPad ? 58 : 52)
                        .background(
                            RoundedRectangle(cornerRadius: ctaRadius, style: .continuous)
                                .fill(Color.white.opacity(0.72))
                                .background(
                                    RoundedRectangle(cornerRadius: ctaRadius, style: .continuous)
                                        .fill(.ultraThinMaterial)
                                        .opacity(0.72)
                                )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ctaRadius, style: .continuous)
                                .stroke(Color.white.opacity(0.32), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .opacity(entered ? 1 : 0)
            .scaleEffect(entered ? 1 : 1.04)
            .onAppear { playEntrance() }
        }
        .preferredColorScheme(.dark)
        .accessibilityAddTraits(.isModal)
    }

    private func playEntrance() {
        guard !entered else { return }
        guard !reduceMotion else {
            entered = true
            return
        }
        withAnimation(.spring(response: 0.72, dampingFraction: 0.78)) { entered = true }
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: OnboardingState.appHubNoticeSeenKey)
        onFinished()
    }
}

private struct AppHubOnboardingDiagram: View {
    let accent: Color

    @Environment(\.layoutDirection) private var layoutDirection
    @ScaledMetric(relativeTo: .body) private var scaledWidth: CGFloat = 140

    private static let referenceWidth: CGFloat = 402
    private static let referenceHeight: CGFloat = 874
    private static let referenceTopInset: CGFloat = 62
    private static let legibilityBoost: CGFloat = 1.9

    private var frameWidth: CGFloat { min(max(scaledWidth, 140), 200) }

    private var frameHeight: CGFloat {
        frameWidth * Self.referenceHeight / Self.referenceWidth
    }

    private var deviceScale: CGFloat { frameHeight / Self.referenceHeight }

    private var ornamentScale: CGFloat { deviceScale * Self.legibilityBoost }

    private var cornerRadius: CGFloat { frameWidth * 0.17 }

    private var handleY: CGFloat {
        let topInset = frameHeight * Self.referenceTopInset / Self.referenceHeight
        let lower = min(topInset + AppHubMetrics.trackTopInset * deviceScale, frameHeight / 2)
        let upper = max(frameHeight - AppHubMetrics.trackBottomInset * deviceScale, frameHeight / 2)
        return lower + CGFloat(AppHubMetrics.defaultPosition) * (upper - lower)
    }

    private var handleWidth: CGFloat { AppHubMetrics.handleWidth * ornamentScale }
    private var handleHeight: CGFloat { AppHubMetrics.handleHeight * ornamentScale }
    private var handleOverhang: CGFloat { AppHubMetrics.handleOverhang * ornamentScale }
    private var hitWidth: CGFloat { AppHubMetrics.hitWidth * ornamentScale }
    private var hitHeight: CGFloat { AppHubMetrics.hitHeight * ornamentScale }
    private var buttonDiameter: CGFloat { AppHubMetrics.buttonDiameter * ornamentScale }

    private var inwardSign: CGFloat {
        layoutDirection == .rightToLeft ? 1 : -1
    }

    private var hubEdgeX: CGFloat {
        layoutDirection == .rightToLeft
            ? hitWidth / 2
            : frameWidth - hitWidth / 2
    }

    private var fanOffset: CGPoint {
        let radians = AppHubMetrics.fanStep / 2 * .pi / 180
        let radius = AppHubMetrics.fanRadius * ornamentScale
        return CGPoint(x: radius * CGFloat(cos(radians)), y: radius * CGFloat(sin(radians)))
    }

    private var outline: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    var body: some View {
        ZStack {
            outline.fill(Color.white.opacity(0.05))
            screen
        }
        .frame(width: frameWidth, height: frameHeight)
        .clipShape(outline)
        .overlay { outline.strokeBorder(Color.white.opacity(0.22), lineWidth: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Illustration. A slim handle sits on the edge of the screen, a little above the middle. Tapping it opens Settings.")
    }

    private var screen: some View {
        ZStack {
            Color.black.opacity(0.3)

            chromeHints

            Capsule()
                .fill(
                    RadialGradient(
                        colors: [accent.opacity(0.34), Color.clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: hitHeight * 0.7
                    )
                )
                .frame(width: hitWidth * 2, height: hitHeight * 1.5)
                .position(x: hubEdgeX, y: handleY)

            RoundedRectangle(cornerRadius: hitWidth / 2, style: .continuous)
                .strokeBorder(accent.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                .frame(width: hitWidth, height: hitHeight)
                .position(x: hubEdgeX, y: handleY)

            Capsule()
                .fill(Color.white.opacity(0.92))
                .frame(width: handleWidth, height: handleHeight)
                .offset(x: -inwardSign * handleOverhang)
                .frame(width: hitWidth, height: hitHeight, alignment: .trailing)
                .position(x: hubEdgeX, y: handleY)

            fanButton(symbol: "gear", dy: 0)
        }
    }

    private var chromeHints: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.white.opacity(0.14))
                .frame(width: frameWidth * 0.42, height: frameHeight * 0.018)
                .padding(.top, frameHeight * 0.055)

            Spacer(minLength: 0)

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: frameHeight * 0.07)
        }
    }

    private func fanButton(symbol: String, dy: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.16))

            Circle()
                .strokeBorder(Color.white.opacity(0.34), lineWidth: 1)

            Image(systemName: symbol)
                .font(.system(size: buttonDiameter * 0.44, weight: .semibold))
                .foregroundColor(.white)
        }
        .frame(width: buttonDiameter, height: buttonDiameter)
        .position(x: hubEdgeX + inwardSign * fanOffset.x, y: handleY + dy)
    }
}
#endif
