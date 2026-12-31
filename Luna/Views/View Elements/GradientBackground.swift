import SwiftUI
#if os(macOS)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

struct ScrollOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

enum ExperimentalMediaDesignPreset: String, CaseIterable, Identifiable {
    static let storageKey = "experimentalMediaDesignPreset"

    case cinematic
    case balanced
    case compact

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cinematic: return "Cinematic"
        case .balanced: return "Balanced"
        case .compact: return "Compact"
        }
    }

    static var defaultValue: ExperimentalMediaDesignPreset { .cinematic }

    static var current: ExperimentalMediaDesignPreset {
        let rawValue = ProfileSettingsStore.active.string(forKey: storageKey)
        return ExperimentalMediaDesignPreset(rawValue: rawValue ?? "") ?? defaultValue
    }
}

enum ExperimentalHeroBleedLevel: String, CaseIterable, Identifiable {
    static let storageKey = "experimentalHeroBleedLevel"

    case soft
    case standard
    case strong

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .soft: return "Soft"
        case .standard: return "Standard"
        case .strong: return "Strong"
        }
    }

    var strengthMultiplier: Double {
        switch self {
        case .soft: return 0.72
        case .standard: return 1.0
        case .strong: return 1.24
        }
    }

    static var defaultValue: ExperimentalHeroBleedLevel { .standard }

    static var current: ExperimentalHeroBleedLevel {
        let rawValue = ProfileSettingsStore.active.string(forKey: storageKey)
        return ExperimentalHeroBleedLevel(rawValue: rawValue ?? "") ?? defaultValue
    }
}


struct ExperimentalVisualTuning {
    static let heroHeightScaleKey = "experimentalHeroHeightScale"
    static let heroBleedStrengthKey = "experimentalHeroBleedStrength"
    static let heroFadeDistanceScaleKey = "experimentalHeroFadeDistanceScale"
    static let sectionSpacingScaleKey = "experimentalSectionSpacingScale"
    static let cardRadiusScaleKey = "experimentalCardRadiusScale"
    static let mediaCardScaleKey = "experimentalMediaCardScale"
    static let glassStrengthKey = "experimentalGlassStrength"

    static let defaultHeroHeightScale = 1.0
    static let defaultHeroBleedStrength = 1.0
    static let defaultHeroFadeDistanceScale = 1.0
    static let defaultSectionSpacingScale = 1.0
    static let defaultCardRadiusScale = 1.0
    static let defaultMediaCardScale = 1.0
    static let defaultGlassStrength = 1.0

    var heroHeightScale: Double
    var heroBleedStrength: Double
    var heroFadeDistanceScale: Double
    var sectionSpacingScale: Double
    var cardRadiusScale: Double
    var mediaCardScale: Double
    var glassStrength: Double

    static var current: ExperimentalVisualTuning {
        let defaults = ProfileSettingsStore.active
#if os(tvOS)
        let mediaCardScale: Double
        switch defaults.string(forKey: "tvCardDensity") ?? "standard" {
        case "spacious": mediaCardScale = 1.12
        case "compact": mediaCardScale = 0.86
        default: mediaCardScale = 1.0
        }
#else
        let mediaCardScale = sanitizedMediaCardScale(
            defaults.doubleValue(forKey: mediaCardScaleKey, defaultValue: defaultMediaCardScale)
        )
#endif
        return ExperimentalVisualTuning(
            heroHeightScale: sanitizedHeroHeightScale(defaults.doubleValue(forKey: heroHeightScaleKey, defaultValue: defaultHeroHeightScale)),
            heroBleedStrength: sanitizedHeroBleedStrength(defaults.doubleValue(forKey: heroBleedStrengthKey, defaultValue: defaultHeroBleedStrength)),
            heroFadeDistanceScale: sanitizedHeroFadeDistanceScale(defaults.doubleValue(forKey: heroFadeDistanceScaleKey, defaultValue: defaultHeroFadeDistanceScale)),
            sectionSpacingScale: sanitizedSectionSpacingScale(defaults.doubleValue(forKey: sectionSpacingScaleKey, defaultValue: defaultSectionSpacingScale)),
            cardRadiusScale: sanitizedCardRadiusScale(defaults.doubleValue(forKey: cardRadiusScaleKey, defaultValue: defaultCardRadiusScale)),
            mediaCardScale: mediaCardScale,
            glassStrength: sanitizedGlassStrength(defaults.doubleValue(forKey: glassStrengthKey, defaultValue: defaultGlassStrength))
        )
    }

    static func sanitizedHeroHeightScale(_ value: Double?) -> Double { clamp(value, defaultValue: defaultHeroHeightScale, range: 0.75...1.15) }
    static func sanitizedHeroBleedStrength(_ value: Double?) -> Double { clamp(value, defaultValue: defaultHeroBleedStrength, range: 0.0...1.5) }
    static func sanitizedHeroFadeDistanceScale(_ value: Double?) -> Double { clamp(value, defaultValue: defaultHeroFadeDistanceScale, range: 0.6...1.6) }
    static func sanitizedSectionSpacingScale(_ value: Double?) -> Double { clamp(value, defaultValue: defaultSectionSpacingScale, range: 0.75...1.35) }
    static func sanitizedCardRadiusScale(_ value: Double?) -> Double { clamp(value, defaultValue: defaultCardRadiusScale, range: 0.7...1.4) }
    static let mediaCardScaleRange: ClosedRange<Double> = 0.75...1.35
    static func sanitizedMediaCardScale(_ value: Double?) -> Double { clamp(value, defaultValue: defaultMediaCardScale, range: mediaCardScaleRange) }
    static func sanitizedGlassStrength(_ value: Double?) -> Double { clamp(value, defaultValue: defaultGlassStrength, range: 0.0...1.4) }

    private static func clamp(_ value: Double?, defaultValue: Double, range: ClosedRange<Double>) -> Double {
        guard let value, value.isFinite else { return defaultValue }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

private extension UserDefaults {
    func doubleValue(forKey key: String, defaultValue: Double) -> Double {
        object(forKey: key) == nil ? defaultValue : double(forKey: key)
    }
}

struct ExperimentalMediaDesignMetrics {
    let preset: ExperimentalMediaDesignPreset
    let heroBleedLevel: ExperimentalHeroBleedLevel
    let tuning: ExperimentalVisualTuning

    init(
        preset: ExperimentalMediaDesignPreset,
        heroBleedLevel: ExperimentalHeroBleedLevel,
        tuning: ExperimentalVisualTuning = .current
    ) {
        self.preset = preset
        self.heroBleedLevel = heroBleedLevel
        self.tuning = tuning
    }

    var detailHeroHeightRatio: CGFloat {
        switch preset {
        case .cinematic: return 0.90
        case .balanced: return 0.80
        case .compact: return 0.70
        }
    }

    var heroBleedDistance: CGFloat {
        let base: CGFloat
        switch preset {
        case .cinematic: base = 560
        case .balanced: base = 440
        case .compact: base = 320
        }
        return base * CGFloat(tuning.heroFadeDistanceScale)
    }

    var heroWashStrength: Double {
        let base: Double
        switch preset {
        case .cinematic: base = 0.94
        case .balanced: base = 0.76
        case .compact: base = 0.58
        }
        return base * heroBleedLevel.strengthMultiplier * tuning.heroBleedStrength
    }

    var contentTopOverlap: CGFloat {
        switch preset {
        case .cinematic: return 34
        case .balanced: return 22
        case .compact: return 10
        }
    }

    var sectionSpacing: CGFloat {
        let base: CGFloat
        switch preset {
        case .cinematic: base = 30
        case .balanced: base = 24
        case .compact: base = 18
        }
        return base * CGFloat(tuning.sectionSpacingScale)
    }

    var tvSectionSpacing: CGFloat { sectionSpacing * 4 / 3 }

    var cardRadius: CGFloat {
        let base: CGFloat
        switch preset {
        case .cinematic: base = 20
        case .balanced: base = 18
        case .compact: base = 16
        }
        return base * CGFloat(tuning.cardRadiusScale)
    }

    var glassOpacity: Double {
        let base: Double
        switch preset {
        case .cinematic: base = 0.72
        case .balanced: base = 0.64
        case .compact: base = 0.56
        }
        return min(max(base * tuning.glassStrength, 0), 0.95)
    }

    var heroBottomFadeHeight: CGFloat {
        let base: CGFloat
        switch preset {
        case .cinematic: base = 520
        case .balanced: base = 420
        case .compact: base = 320
        }
        return base * CGFloat(tuning.heroFadeDistanceScale)
    }

    var scrollOffsetThreshold: CGFloat {
        switch preset {
        case .cinematic: return 18
        case .balanced: return 20
        case .compact: return 24
        }
    }

    func detailHeroHeight(screenHeight: CGFloat, isIPad: Bool) -> CGFloat {
        if isIPad {
            let base: CGFloat
            switch preset {
            case .cinematic: base = 760
            case .balanced: base = 700
            case .compact: base = 620
            }
            return base * CGFloat(tuning.heroHeightScale)
        }
        let minimum: CGFloat = preset == .compact ? 560 : 650
        let maximum: CGFloat = preset == .cinematic ? 850 : 780
        return min(max(screenHeight * detailHeroHeightRatio * CGFloat(tuning.heroHeightScale), minimum), maximum)
    }

    func landscapeCardSize(isIPad: Bool) -> CGSize {
        if isIPad {
            switch preset {
            case .cinematic: return scaled(CGSize(width: 330, height: 186))
            case .balanced: return scaled(CGSize(width: 300, height: 169))
            case .compact: return scaled(CGSize(width: 270, height: 152))
            }
        }
        switch preset {
        case .cinematic: return scaled(CGSize(width: 196, height: 110))
        case .balanced: return scaled(CGSize(width: 184, height: 104))
        case .compact: return scaled(CGSize(width: 168, height: 95))
        }
    }

    func posterCardSize(isIPad: Bool) -> CGSize {
        if isIPad {
            switch preset {
            case .cinematic: return scaled(CGSize(width: 156, height: 234))
            case .balanced: return scaled(CGSize(width: 142, height: 213))
            case .compact: return scaled(CGSize(width: 128, height: 192))
            }
        }
        switch preset {
        case .cinematic: return scaled(CGSize(width: 116, height: 174))
        case .balanced: return scaled(CGSize(width: 108, height: 162))
        case .compact: return scaled(CGSize(width: 100, height: 150))
        }
    }

    var mediaCardScale: CGFloat { CGFloat(tuning.mediaCardScale) }

    private func scaled(_ size: CGSize) -> CGSize {
        CGSize(
            width: size.width * CGFloat(tuning.mediaCardScale),
            height: size.height * CGFloat(tuning.mediaCardScale)
        )
    }

    static var current: ExperimentalMediaDesignMetrics {
        ExperimentalMediaDesignMetrics(
            preset: ExperimentalMediaDesignPreset.current,
            heroBleedLevel: ExperimentalHeroBleedLevel.current,
            tuning: .current
        )
    }
}


/// Pandora backdrop for settings and other broad app surfaces.
/// A user-imported custom background, when enabled, replaces the
/// native Pandora artwork inside KitsuneAppBackdrop.
struct SettingsGradientBackground: View {
    var body: some View {
        KitsuneAppBackdrop()
    }
}

struct GlobalGradientBackground: View {
    var overrideColor: Color? = nil
    var scrollOffset: CGFloat = 0
    var animatedBackgroundTopClearance: CGFloat = 0

    var body: some View {
        KitsuneAppBackdrop()
    }
}

struct LunaScrollTracker: View {
    var body: some View {
        GeometryReader { geo in
            Color.clear.preference(
                key: ScrollOffsetPreferenceKey.self,
                value: -geo.frame(in: .named("lunaGradientScroll")).origin.y
            )
        }
        .frame(height: 0)
    }
}


enum LunaRadius {

    static var card: CGFloat { ExperimentalMediaDesignMetrics.current.cardRadius }
    static let chip: CGFloat = 10
    static let control: CGFloat = 14
    static let hero: CGFloat = 20
}

enum LunaType {
    static func screenTitle(_ pad: Bool = false) -> Font { .system(size: isIPad ? 34 : 28, weight: .heavy) }
    static var sectionHeader: Font { .system(size: isIPad ? 24 : 21, weight: .bold) }
    static var cardTitle: Font { .system(size: isIPad ? 19 : 17, weight: .semibold) }
    static var cardSubtitle: Font { .system(size: isIPad ? 15 : 14, weight: .regular) }
    static var badge: Font { .system(size: 11, weight: .bold) }
}


extension View {

}


struct HeroBannerBleed: View {
    @ObservedObject private var theme = LunaTheme.shared
    var color: Color
    var heroHeight: CGFloat
    var tail: CGFloat
    var strength: Double
    var startOffset: CGFloat = 0

    var body: some View {
        // Render under Kitsune too: returning Color.clear here removed
        // the colour-bleed tail entirely, so the hero's dark lower part
        // ended in a hard line against the Kitsune backdrop. The
        // gradient alpha-fades to clear over its tail, washing the
        // backdrop with the artwork colour before disappearing.
        heroBleedGradient
    }

    private var heroBleedGradient: some View {
        let h = max(heroHeight + tail, 1)
        let start = min(max(startOffset / h, 0), 0.90)
        let hold = min(max(heroHeight / h, start + 0.02), 0.94)
        let s = max(0, strength)
        // Smooth ramp in only from `start` (the hero's lower part):
        // the previous near-opaque jump at start+0.01 painted a solid
        // colour field behind the whole hero, which showed as the
        // dark empty gap whenever the artwork did not cover it.
        //
        // The profile is a smooth bump through `hold` (the hero's
        // bottom edge, just below the ratings): it eases into its
        // peak and back out with a near-zero slope on both sides.
        // The previous stops rose steeply to the peak exactly at
        // `hold` and then fell steeply, so the slope flipped sign
        // at one scanline and drew a dark horizontal ridge/band
        // across the page at the hero boundary (BNA detail,
        // 2026-12-29). No stop may create a step or a sharp ridge
        // at `hold`; the bleed must read as one continuous wash
        // from the lower hero into the background below it.
        let peak = min(0.72, 0.72 * s)
        func bleedStop(_ fractionOfPeak: Double, at location: CGFloat) -> Gradient.Stop {
            .init(color: color.opacity(peak * fractionOfPeak), location: location)
        }
        let rise = hold - start
        let fall = 1 - hold
        return LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: .clear, location: start),
                // Rise/fall values sample sin^2.5 / cos^1.5 curves,
                // so the slope eases to ~0 at the peak and at both
                // clear ends instead of kinking at each stop.
                bleedStop(0.07, at: start + rise * 0.22),
                bleedStop(0.39, at: start + rise * 0.48),
                bleedStop(0.78, at: start + rise * 0.72),
                bleedStop(0.97, at: start + rise * 0.90),
                bleedStop(1.0, at: hold),
                bleedStop(0.96, at: hold + fall * 0.14),
                bleedStop(0.80, at: hold + fall * 0.34),
                bleedStop(0.51, at: hold + fall * 0.56),
                bleedStop(0.20, at: hold + fall * 0.78),
                bleedStop(0.04, at: hold + fall * 0.92),
                .init(color: .clear, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(maxWidth: .infinity)
        .frame(height: h)
        .allowsHitTesting(false)
    }
}

extension View {

    @ViewBuilder
    func heroBannerBleed(color: Color?, heroHeight: CGFloat, tail: CGFloat, strength: Double, startOffset: CGFloat = 0) -> some View {
        if let color, strength > 0.001, heroHeight > 0 {
            background(alignment: .top) {
                HeroBannerBleed(color: color, heroHeight: heroHeight, tail: tail, strength: strength, startOffset: startOffset)
            }
        } else {
            self
        }
    }
}



// MARK: - Pandora app-wide visual theme
// The persisted raw value remains "kitsune" for profile compatibility;
// Pandora is the only theme and there is no Classic alternative.

enum KitsuneVisualTheme: String, CaseIterable, Identifiable {
    case kitsune

    static let storageKey = "luna.visualTheme"
    static let defaultValue: KitsuneVisualTheme = .kitsune

    /// Lavender switch track from the designs/ reference screenshots.
    var toggleTint: Color {
        Color(red: 0.66, green: 0.55, blue: 0.98)
    }

    var id: String { rawValue }
    var displayName: String { "Pandora" }

    var accent: Color {
        Color(red: 0.91, green: 0.75, blue: 0.48)
    }

    var background: Color {
        Color(red: 0.025, green: 0.035, blue: 0.095)
    }

    var card: Color {
        Color(red: 0.075, green: 0.085, blue: 0.17).opacity(0.88)
    }

    var border: Color {
        Color(red: 0.82, green: 0.68, blue: 0.43).opacity(0.62)
    }

    var primaryText: Color {
        Color(red: 0.98, green: 0.94, blue: 0.86)
    }

    var secondaryText: Color {
        Color(red: 0.72, green: 0.72, blue: 0.82)
    }

    var headingFontName: String {
        // The reference artwork uses a high-contrast classical serif for page headings.
        "Georgia"
    }

    func headingFont(size: CGFloat) -> Font {
        .custom(headingFontName, size: size, relativeTo: .largeTitle)
    }

    // Shared type scale: editorial serif for hierarchy, clean rounded sans for controls.
    var pageTitleFont: Font { headingFont(size: 34) }
    var sectionHeadingFont: Font { headingFont(size: 18) }
    var bodyFont: Font { .system(size: 16, weight: .regular, design: .rounded) }
    var itemTitleFont: Font { .system(size: 16, weight: .semibold, design: .rounded) }
    var descriptionFont: Font { .system(size: 13, weight: .regular, design: .rounded) }
    var metadataFont: Font { .system(size: 11, weight: .medium, design: .rounded) }
}

enum KitsuneThemeAppearance {
    static func apply() {
#if os(iOS)
        let theme = KitsuneVisualTheme.kitsune
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.backgroundColor = .clear
        appearance.backgroundEffect = nil
        appearance.shadowColor = .clear
        appearance.titleTextAttributes = [
            .font: UIFont(name: "Georgia", size: 17) ?? UIFont.systemFont(ofSize: 17),
            .foregroundColor: UIColor(theme.primaryText)
        ]
        appearance.largeTitleTextAttributes = [
            .font: UIFont(name: "Georgia-Bold", size: 34) ?? UIFont.boldSystemFont(ofSize: 34),
            .foregroundColor: UIColor(theme.primaryText)
        ]
        // Back button (chevron + label) and bar buttons: Pandora gold
        // on every pushed page. iOS 26 liquid-glass back button takes
        // its icon/text colour from the bar tint + button appearances.
        let barButtonColor = UIColor(theme.accent)
        let buttonAppearance = UIBarButtonItemAppearance(style: .plain)
        buttonAppearance.normal.titleTextAttributes = [.foregroundColor: barButtonColor]
        buttonAppearance.highlighted.titleTextAttributes = [.foregroundColor: barButtonColor]
        buttonAppearance.focused.titleTextAttributes = [.foregroundColor: barButtonColor]
        appearance.buttonAppearance = buttonAppearance
        appearance.backButtonAppearance = buttonAppearance
        appearance.doneButtonAppearance = buttonAppearance
        UINavigationBar.appearance().standardAppearance = appearance
        UINavigationBar.appearance().scrollEdgeAppearance = appearance
        UINavigationBar.appearance().compactAppearance = appearance
        UINavigationBar.appearance().tintColor = barButtonColor
#endif
    }
}

struct KitsuneAppBackdrop: View {
    @ObservedObject private var theme = LunaTheme.shared

    /// One native Pandora artwork per orientation, both 4K sources:
    /// the supplied portrait image (2160x4800) in portrait and the
    /// matching generated landscape image (4800x2160) in landscape,
    /// so rotating never stretches or upscales a portrait crop.
    /// The persisted theme raw value stays "kitsune"; only the
    /// user-visible name changed (Sakura -> Pandora).
    private struct NativeArtwork {
        let assetName: String
        let aspectRatio: CGFloat
        /// Subject centre (clock tower / hourglass / black rabbit),
        /// kept in frame when the container aspect crops the artwork.
        let focalPoint: UnitPoint
    }

    private static let portraitArtwork = NativeArtwork(
        assetName: "PandoraBackgroundPortrait",
        aspectRatio: 2160.0 / 4800.0,
        focalPoint: UnitPoint(x: 0.50, y: 0.45)
    )
    private static let landscapeArtwork = NativeArtwork(
        assetName: "PandoraBackgroundLandscape",
        aspectRatio: 4800.0 / 2160.0,
        focalPoint: UnitPoint(x: 0.48, y: 0.42)
    )

#if canImport(UIKit)
    /// Shared downsampled decodes, one per orientation, each decoded
    /// lazily on first use in that orientation and then cached, so
    /// launching in portrait never decodes the landscape artwork
    /// (and vice versa). Previously every screen instantiated the
    /// full-size image, so scrolling composited an oversized 4K
    /// layer under every list — a major scroll-lag cost. The
    /// 3072pt long-edge cap stays above the physical long edge of
    /// current iPhones/iPads, so the 4K source is not visibly
    /// downscaled on screen.
    private static let cachedPortraitArtwork: UIImage? =
        downsampledArtwork(named: portraitArtwork.assetName)
    private static let cachedLandscapeArtwork: UIImage? =
        downsampledArtwork(named: landscapeArtwork.assetName)

    private static func downsampledArtwork(named name: String) -> UIImage? {
        guard let full = UIImage(named: name) else { return nil }
        let maxDimension: CGFloat = 3072
        let longest = max(full.size.width, full.size.height) * full.scale
        guard longest > maxDimension else { return full }
        let scale = maxDimension / longest
        let target = CGSize(width: full.size.width * scale,
                            height: full.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            full.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    private static func cachedArtwork(for artwork: NativeArtwork) -> UIImage? {
        artwork.assetName == portraitArtwork.assetName
            ? cachedPortraitArtwork
            : cachedLandscapeArtwork
    }
#endif

    /// Decode/downsample the launch orientation's artwork
    /// synchronously during app init, before the first frame, so
    /// reopening never shows a few seconds of untinted/bright
    /// backdrop while the lazy static decode runs on first body
    /// evaluation. The other orientation decodes on first rotation
    /// and is cached from then on.
    static func prewarm() {
#if canImport(UIKit)
        let bounds = UIScreen.main.bounds
        _ = cachedArtwork(for: bounds.width >= bounds.height
                            ? landscapeArtwork
                            : portraitArtwork)
#endif
    }

    /// The darker tint over the artwork/glass, applied as a plain
    /// gradient in the same first-paint layer as the image (no
    /// async load, no animation): present from the first frame.
    static var darkTintGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .black.opacity(0.04), location: 0),
                .init(color: .black.opacity(0.18), location: 0.45),
                .init(color: KitsuneVisualTheme.kitsune.background.opacity(0.72), location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        Group {
            if theme.usesCustomBackground, let customImage = theme.customBackgroundImage {
                // User-imported background (Appearance > Custom
                // Background). Centre-cropped scaledToFill covers the
                // whole screen in portrait and landscape whatever the
                // source aspect ratio; the same readability gradient
                // as the Pandora artwork sits over it.
                GeometryReader { proxy in
                    ZStack {
                        KitsuneVisualTheme.kitsune.background
                        customImage
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                        Self.darkTintGradient
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                }
            } else {
                GeometryReader { proxy in
                    let width = max(proxy.size.width, 1)
                    let height = max(proxy.size.height, 1)
                    // Orientation is read from the container itself,
                    // so rotation, split view and window resizing all
                    // swap to the matching 4K artwork immediately —
                    // no stale stretched portrait image in landscape.
                    let artwork = width >= height
                        ? Self.landscapeArtwork
                        : Self.portraitArtwork
                    // Cover-fit without distortion: scale to the
                    // larger requirement, then offset so the focal
                    // point sits at the same relative position in
                    // the container, clamped so the artwork always
                    // covers the whole container.
                    let displayedWidth = max(width, height * artwork.aspectRatio)
                    let displayedHeight = displayedWidth / artwork.aspectRatio
                    let offsetX = min(0, max(width - displayedWidth,
                                             width * artwork.focalPoint.x
                                                - displayedWidth * artwork.focalPoint.x))
                    let offsetY = min(0, max(height - displayedHeight,
                                             height * artwork.focalPoint.y
                                                - displayedHeight * artwork.focalPoint.y))

                    ZStack(alignment: .topLeading) {
                        KitsuneVisualTheme.kitsune.background
                        // Bundled 4K asset for this orientation, not a
                        // remote download: the artwork must be visible
                        // immediately and offline, on every screen.
#if canImport(UIKit)
                        if let image = Self.cachedArtwork(for: artwork) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: displayedWidth, height: displayedHeight)
                                .offset(x: offsetX, y: offsetY)
                        } else {
                            Image(artwork.assetName)
                                .resizable()
                                .scaledToFill()
                                .frame(width: displayedWidth, height: displayedHeight)
                                .offset(x: offsetX, y: offsetY)
                        }
#else
                        Image(artwork.assetName)
                            .resizable()
                            .scaledToFill()
                            .frame(width: displayedWidth, height: displayedHeight)
                            .offset(x: offsetX, y: offsetY)
#endif
                        Self.darkTintGradient
                        .frame(width: width, height: height)
                    }
                    // alignment is load-bearing: the ZStack is as wide as
                    // the oversized image, and a centred frame shifted it
                    // left by half the overflow, leaving only a ~20% strip
                    // of artwork on the left edge of the screen.
                    .frame(width: width, height: height, alignment: .topLeading)
                    .clipped()
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        // Tint/artwork are first-paint state, never animated: an
        // inherited launch/splash animation must not fade the dark
        // tint out for the first seconds after reopening.
        .transaction { $0.animation = nil }
    }
}



extension View {

    func kitsuneToggleStyleIfNeeded() -> some View {
        modifier(KitsuneToggleStyleModifier())
    }
}

/// Lavender moon switch from the designs/ reference screenshots: a violet
/// capsule track with a small cream moon and a white knob when on, and a
/// dark indigo track with a faint gold ring when off.
struct KitsuneToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 8)
            Button {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) {
                    configuration.isOn.toggle()
                }
            } label: {
                ZStack {
                    // Truly translucent glass track: low-opacity tint over
                    // real glassEffect/material so the backdrop shows
                    // through, specular streak on top, bright rim.
                    Color.clear
                        .lunaLiquidGlass(
                            in: Capsule(),
                            tint: configuration.isOn
                                ? KitsuneVisualTheme.kitsune.toggleTint.opacity(0.34)
                                : Color(red: 0.13, green: 0.13, blue: 0.22).opacity(0.28)
                        )
                        // Single glass layer; its gold lining is
                        // inside the glass shape and morphs with it.
                        .shadow(color: configuration.isOn
                                    ? KitsuneVisualTheme.kitsune.toggleTint.opacity(0.35)
                                    : Color.black.opacity(0.25),
                                radius: 5, x: 0, y: 2)
                    Image(systemName: "moon.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(red: 0.98, green: 0.94, blue: 0.86))
                        .opacity(configuration.isOn ? 1 : 0)
                        .offset(x: configuration.isOn ? -13 : -6)
                    // Glass knob slid by offset (smooth spring), translucent
                    // white with specular highlight and rim, not flat opaque.
                    Circle()
                        .fill(LinearGradient(
                            colors: configuration.isOn
                                ? [Color.white.opacity(0.95), Color.white.opacity(0.55),
                                   Color(red: 0.85, green: 0.82, blue: 0.98).opacity(0.65)]
                                : [Color.white.opacity(0.55), Color.white.opacity(0.25),
                                   Color(red: 0.45, green: 0.45, blue: 0.55).opacity(0.45)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(alignment: .top) {
                            // Specular highlight without a blur pass:
                            // blurred ellipses + material knobs on every
                            // toggle row cost scroll frames in Settings.
                            Ellipse()
                                .fill(LinearGradient(
                                    colors: [Color.white.opacity(configuration.isOn ? 0.85 : 0.35),
                                             Color.clear],
                                    startPoint: .top, endPoint: .bottom))
                                .frame(width: 13, height: 7)
                                .padding(.top, 3)
                        }
                        .overlay(Circle().strokeBorder(LinearGradient(
                            colors: [Color.white.opacity(0.9), Color.white.opacity(0.25)],
                            startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 0.7))
                        .frame(width: 25, height: 25)
                        .shadow(color: Color.black.opacity(0.30), radius: 3, x: 0, y: 1)
                        .offset(x: configuration.isOn ? 10.5 : -10.5)
                }
                .frame(width: 52, height: 31)
                .contentShape(Capsule())
                .animation(.spring(response: 0.42, dampingFraction: 0.72),
                           value: configuration.isOn)
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isOn ? "On" : "Off")
        }
    }
}

private struct KitsuneToggleStyleModifier: ViewModifier {
    @ObservedObject private var theme = LunaTheme.shared

    @ViewBuilder
    func body(content: Content) -> some View {
#if os(tvOS)
        content
#else
        content.toggleStyle(KitsuneToggleStyle())
#endif
    }
}
