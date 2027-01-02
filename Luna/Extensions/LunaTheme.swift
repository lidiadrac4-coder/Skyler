import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

class LunaTheme: ObservableObject {
    static let shared = LunaTheme()

    private var isReloadingForProfileSwitch = false

    /// Pandora is the only theme; stored Classic values are
    /// migrated away in init/reload.

    // MARK: Custom background image

    static let customBackgroundEnabledKey = "luna.customBackground.enabled"
    static let customBackgroundRevisionKey = "luna.customBackground.revision"

    /// When true (and the imported file still exists) the custom image
    /// replaces the Pandora backdrop everywhere
    /// KitsuneAppBackdrop is used. Selection persists per profile in
    /// ProfileSettingsStore.active; the image file itself lives in the
    /// app container (Application Support/Luna/CustomBackground).
    @Published var customBackgroundEnabled: Bool {
        didSet {
            guard !isReloadingForProfileSwitch else { return }
            ProfileSettingsStore.active.set(customBackgroundEnabled, forKey: Self.customBackgroundEnabledKey)
        }
    }

    /// Bumped on every import/remove so backdrops reload the file
    /// instead of showing a cached image.
    @Published var customBackgroundRevision: Int {
        didSet {
            guard !isReloadingForProfileSwitch else { return }
            ProfileSettingsStore.active.set(customBackgroundRevision, forKey: Self.customBackgroundRevisionKey)
        }
    }

    var hasCustomBackgroundImage: Bool {
        CustomBackgroundImageStore.fileExists
    }

    var usesCustomBackground: Bool {
        customBackgroundEnabled && hasCustomBackgroundImage
    }

    /// Cached SwiftUI image for the imported background, keyed by
    /// revision so re-importing a different picture takes effect
    /// immediately without an app restart.
    var customBackgroundImage: Image? {
        CustomBackgroundImageStore.image(revision: customBackgroundRevision)
    }

    /// Validate, normalise (orientation baked in, capped at 2560px on
    /// the long edge, JPEG) and store an imported image, then select
    /// it as the backdrop. Throws with a user-readable message when
    /// the data is not a usable image or cannot be written.
    func importCustomBackground(data: Data) throws {
        try CustomBackgroundImageStore.save(data: data)
        customBackgroundRevision += 1
        customBackgroundEnabled = true
    }

    /// Delete the imported image and fall back to the currently
    /// Pandora theme backdrop.
    func removeCustomBackground() {
        CustomBackgroundImageStore.remove()
        customBackgroundEnabled = false
        customBackgroundRevision += 1
    }

    /// Keep the imported image but stop using it (reset to the
    /// Pandora backdrop). Re-selecting it later needs no
    /// re-import.
    func resetToThemeBackground() {
        customBackgroundEnabled = false
    }

    var effectiveAccentColor: Color {
        KitsuneVisualTheme.kitsune.accent
    }

    let cardCornerRadius: CGFloat = 16

    var backgroundBase: Color { KitsuneVisualTheme.kitsune.background }

    var cardBackground: Color { KitsuneVisualTheme.kitsune.card }

    var separatorColor: Color { KitsuneVisualTheme.kitsune.border.opacity(0.55) }

    var sectionHeaderColor: Color { KitsuneVisualTheme.kitsune.secondaryText }

    private init() {
        Self.migrateRemovedAppearanceSettings(in: ProfileSettingsStore.active)
        self.customBackgroundEnabled = ProfileSettingsStore.active.bool(forKey: Self.customBackgroundEnabledKey)
        self.customBackgroundRevision = ProfileSettingsStore.active.integer(forKey: Self.customBackgroundRevisionKey)
    }

    func reloadForActiveProfile() {
        isReloadingForProfileSwitch = true
        defer { isReloadingForProfileSwitch = false }
        let defaults = ProfileSettingsStore.active
        Self.migrateRemovedAppearanceSettings(in: defaults)
        customBackgroundEnabled = defaults.bool(forKey: Self.customBackgroundEnabledKey)
        customBackgroundRevision = defaults.integer(forKey: Self.customBackgroundRevisionKey)
    }

    /// Classic/Interface/Animation/Startup settings were removed.
    /// Clear their stored values so an old Classic profile lands on
    /// Pandora and stale values cannot hide the native background.
    /// Custom background keys are intentionally preserved.
    static func migrateRemovedAppearanceSettings(in defaults: UserDefaults) {
        for key in [
            KitsuneVisualTheme.storageKey,
            "appearancePalette", "appearanceBackgroundIntensity", "appearanceMotion",
            "appearanceCustomColors", "appearanceBleedStrength",
            "atmosphereStyle", "atmosphereSolidColorSource", "atmosphereSolidColor",
            "accentColor", "eclipseThemeGradientColor", "selectedAppearance",
            "liquidGlassDarkBarColor", "liquidGlassLightBarColor", "liquidGlassBottomBarColor",
            "browseFilterChipColor", "browseFilterButtonColor", "browseFilterOptionsColor",
            "homeAnimatedBackgroundEnabled", "homeAnimatedBackgroundQuality",
            "homeAnimatedBackgroundFrameRate", "homeAnimatedBackgroundParticleColor",
            "homeAnimatedBackgroundCustomParticleColorData", "detailAnimatedBackgroundEnabled",
            "downloadsAnimatedBackgroundEnabled", "modeSwitchAnimationEnabled",
            "experimentalFeaturesEnabled", "experimentalFeaturesLastChangedAt",
            "experimentalMultiGradientPalette", "experimentalGradientBaseDarkness",
            "experimentalGradientAccentIntensity", "experimentalGradientScrollMotion",
            "experimentalGradientUseCustomColors", "experimentalGradientColorA",
            "experimentalGradientColorB", "experimentalGradientColorC",
            "hideSplashScreen", "splashScreenEnabled", "splashScreenMinimumDuration",
            "splashScreenMaximumDuration", "openAppInLibrary"
        ] {
            defaults.removeObject(forKey: key)
        }
        // Device-scoped removed keys.
        for key in ["experimentalFeaturesEnabled", "experimentalFeaturesLastChangedAt",
                    "splashScreenEnabled", "splashScreenMinimumDuration",
                    "splashScreenMaximumDuration", "openAppInLibrary"] {
            ProfileSettingsStore.device.removeObject(forKey: key)
        }
    }

    static func usableDominant(_ color: Color?) -> Color? {
        guard let color else { return nil }
        #if canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return color }
        if max(r, max(g, b)) < 0.06 { return nil }
        return color
        #else
        return color
        #endif
    }

}


/// In-flow page heading. Page titles must live inside each page's
/// scroll container so they stay where they are in the content and
/// scroll away with it, instead of following the scroll as a pinned
/// navigation-bar / safe-area overlay over the content. Insert this
/// as the first element of the page's ScrollView/List/Form content;
/// `lunaPageTitle`/`lunaLargePageTitle` keep the navigation title
/// only for the back-button label/accessibility and hide the pinned
/// bar title. Pandora keeps the Georgia cream-to-gold serif with
/// the ornament divider on small headings. iOS only: tvOS/macOS keep their
/// system/TV titles, so this renders nothing there.
struct LunaScrollingPageHeading: View {
    let title: Text
    var large: Bool = false
    var horizontalPadding: CGFloat = 16
    @ObservedObject private var theme = LunaTheme.shared

    init(_ title: LocalizedStringKey, large: Bool = false, horizontalPadding: CGFloat = 16) {
        self.title = Text(title)
        self.large = large
        self.horizontalPadding = horizontalPadding
    }

    init<S: StringProtocol>(_ title: S, large: Bool = false, horizontalPadding: CGFloat = 16) {
        self.title = Text(title)
        self.large = large
        self.horizontalPadding = horizontalPadding
    }

    @ViewBuilder
    var body: some View {
#if os(iOS)
        VStack(alignment: .leading, spacing: large ? 0 : 3) {
            title
                .font(KitsuneVisualTheme.kitsune.headingFont(size: large ? 34 : 23))
                .foregroundStyle(
                    AnyShapeStyle(LinearGradient(
                        colors: [
                            KitsuneVisualTheme.kitsune.primaryText,
                            KitsuneVisualTheme.kitsune.accent
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
                )
                .lineLimit(large ? 2 : 1)
                .minimumScaleFactor(0.7)
                .shadow(color: Color.black.opacity(0.75), radius: 5, x: 0, y: 2)
                .shadow(color: Color(red: 0.05, green: 0.05, blue: 0.16).opacity(0.9), radius: 12, x: 0, y: 0)
                .accessibilityAddTraits(.isHeader)
            if !large {
                // Ornament divider from the reference design:
                // hairline — diamond — hairline under the heading.
                HStack(spacing: 6) {
                    Rectangle()
                        .fill(KitsuneVisualTheme.kitsune.border.opacity(0.7))
                        .frame(width: 34, height: 0.7)
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 6))
                        .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                    Rectangle()
                        .fill(KitsuneVisualTheme.kitsune.border.opacity(0.7))
                        .frame(width: 34, height: 0.7)
                }
                .shadow(color: Color.black.opacity(0.7), radius: 4, x: 0, y: 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, horizontalPadding)
        .padding(.top, large ? 2 : 8)
        .padding(.bottom, large ? 6 : 2)
        // When the heading is a List/Form row it must not get the
        // grouped-card row background or a separator; in a ScrollView
        // these modifiers are ignored.
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
#else
        EmptyView()
#endif
    }
}

/// Which lining a Pandora glass surface carries. Gold is the
/// first Settings page, back buttons, detail episodes/buttons and
/// the player. Deeper/deepest Settings pages and their sheets use
/// silver: the exact gradient/weight of the Library/Browse poster
/// lining (white 0.95, silver-blue 0.75, white 0.55, 1.2pt,
/// top-leading to bottom-trailing). The default environment value
/// is gold, so a page only turns silver where it (or the Settings
/// destination wrapper) explicitly opts in with
/// `lunaSilverSettingsLining()`; the first Settings page, detail
/// pages and the player never do.
enum LunaGlassLining {
    case gold
    case silver

    var gradient: LinearGradient {
        switch self {
        case .gold:
            return LinearGradient(
                colors: [
                    KitsuneVisualTheme.kitsune.accent.opacity(0.85),
                    KitsuneVisualTheme.kitsune.border.opacity(0.45),
                    KitsuneVisualTheme.kitsune.accent.opacity(0.65)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .silver:
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.62),
                    Color(red: 0.72, green: 0.76, blue: 0.82).opacity(0.42),
                    Color.white.opacity(0.30)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    /// Vertical form for the side edges of a unified List section
    /// card, continuous across row boundaries.
    var sideGradient: LinearGradient {
        switch self {
        case .gold:
            return LinearGradient(
                colors: [
                    KitsuneVisualTheme.kitsune.accent.opacity(0.85),
                    KitsuneVisualTheme.kitsune.border.opacity(0.45),
                    KitsuneVisualTheme.kitsune.accent.opacity(0.65)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        case .silver:
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.62),
                    Color(red: 0.72, green: 0.76, blue: 0.82).opacity(0.42),
                    Color.white.opacity(0.30)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    var lineWidth: CGFloat { self == .gold ? 0.9 : 0.7 }

    /// Faint inner ring of the round settings icon discs.
    var innerRingColor: Color {
        self == .silver
            ? Color(red: 0.72, green: 0.76, blue: 0.82).opacity(0.45)
            : KitsuneVisualTheme.kitsune.border.opacity(0.35)
    }

    /// Sparkle points on the icon-disc ring.
    var sparkleColor: Color {
        self == .silver
            ? Color.white.opacity(0.85)
            : KitsuneVisualTheme.kitsune.accent
    }
}

private struct LunaGlassLiningKey: EnvironmentKey {
    static let defaultValue: LunaGlassLining = .gold
}

extension EnvironmentValues {
    var lunaGlassLining: LunaGlassLining {
        get { self[LunaGlassLiningKey.self] }
        set { self[LunaGlassLiningKey.self] = newValue }
    }
}

extension View {
    /// Deeper/deepest Settings pages carry the same gold lining
    /// as the first Settings page and the Anime Filters section
    /// (user, 2027-01-01 22:01: shown pages had no golden lining
    /// surrounding their sections, only faint silver side lines;
    /// the Anime Filters section is perfect). Silver lining is
    /// kept for posters/Downloads thumbnails only, which draw
    /// their own gradient and never read this environment value.
    /// Name kept so existing call sites stay untouched.
    func lunaSilverSettingsLining() -> some View {
        environment(\.lunaGlassLining, .gold)
    }

    /// Real liquid glass with a chosen lining. Gold delegates to
    /// the existing `lunaLiquidGlass`; silver draws the poster
    /// silver gradient inside the glass shape (before
    /// `glassEffect`, so it morphs with interactive glass) and
    /// falls back to material + tint + specular sheen + the same
    /// silver stroke before iOS 26.
    @ViewBuilder
    func lunaPandoraGlass<S: InsettableShape>(
        in shape: S,
        tint: Color,
        interactive: Bool = false,
        realGlass: Bool = false,
        lining: LunaGlassLining = .gold,
        showsLining: Bool = true,
        fallbackSheen: Bool = true
    ) -> some View {
        if lining == .gold {
            lunaLiquidGlass(
                in: shape,
                tint: tint,
                interactive: interactive,
                showsLining: showsLining,
                realGlass: realGlass,
                fallbackSheen: fallbackSheen
            )
        } else if interactive || realGlass {
#if compiler(>=6.0)
            if #available(iOS 26.0, tvOS 26.0, macOS 26.0, *) {
                if interactive {
                    self
                        .overlay {
                            if showsLining {
                                shape.strokeBorder(lining.gradient, lineWidth: lining.lineWidth)
                                    .allowsHitTesting(false)
                            }
                        }
                        .glassEffect(.regular.tint(tint).interactive(), in: shape)
                } else {
                    self
                        .overlay {
                            if showsLining {
                                shape.strokeBorder(lining.gradient, lineWidth: lining.lineWidth)
                                    .allowsHitTesting(false)
                            }
                        }
                        .glassEffect(.regular.tint(tint), in: shape)
                }
            } else {
                lunaSilverGlassFallback(in: shape, tint: tint, lining: lining, showsLining: showsLining, fallbackSheen: fallbackSheen)
            }
#else
            lunaSilverGlassFallback(in: shape, tint: tint, lining: lining, showsLining: showsLining, fallbackSheen: fallbackSheen)
#endif
        } else {
            background {
                shape
                    .fill(LinearGradient(
                        colors: [tint, tint.opacity(0.72)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay {
                        shape.fill(LinearGradient(
                            colors: [Color.white.opacity(0.22),
                                     Color.white.opacity(0.05),
                                     Color.clear,
                                     Color.clear],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                    .overlay {
                        shape.fill(LinearGradient(
                            colors: [Color.white.opacity(0.18), Color.clear],
                            startPoint: .top, endPoint: .center))
                    }
                    .overlay {
                        if showsLining {
                            shape.strokeBorder(lining.gradient, lineWidth: lining.lineWidth)
                        }
                    }
            }
        }
    }

    private func lunaSilverGlassFallback<S: InsettableShape>(
        in shape: S,
        tint: Color,
        lining: LunaGlassLining,
        showsLining: Bool,
        fallbackSheen: Bool
    ) -> some View {
        background {
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(tint))
                .overlay {
                    if fallbackSheen {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.28),
                                    Color.white.opacity(0.06),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                    }
                }
                .overlay {
                    if showsLining {
                        shape.strokeBorder(lining.gradient, lineWidth: lining.lineWidth)
                    }
                }
        }
    }

    /// Card background with a chosen lining (silver by default),
    /// for surfaces that used `applyLiquidGlassBackground`.
    func lunaPandoraGlassBackground(
        cornerRadius: CGFloat,
        tint: Color = Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
        lining: LunaGlassLining = .gold,
        realGlass: Bool = true
    ) -> some View {
        lunaPandoraGlass(
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            tint: tint,
            realGlass: realGlass,
            lining: lining
        )
    }
}

/// Standalone liquid-glass surface with a chosen lining, the
/// silver-capable counterpart of `LunaLiquidGlassSurface`.
struct LunaPandoraGlassSurface<S: InsettableShape>: View {
    let shape: S
    var tint: Color
    var lining: LunaGlassLining = .gold
    var showsLining: Bool = true
    var interactive: Bool = false
    var realGlass: Bool = false
    var fallbackSheen: Bool = true

    var body: some View {
        Color.clear
            .lunaPandoraGlass(
                in: shape,
                tint: tint,
                interactive: interactive,
                realGlass: realGlass,
                lining: lining,
                showsLining: showsLining,
                fallbackSheen: fallbackSheen
            )
    }
}

/// Gold Pandora serif heading for a List/Form section, replacing
/// the plain grey system section header on deeper Settings pages.
struct LunaSettingsSectionHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(KitsuneVisualTheme.kitsune.sectionHeadingFont)
            .foregroundStyle(KitsuneVisualTheme.kitsune.accent)
            .textCase(nil)
            .listRowBackground(Color.clear)
    }
}

/// Settings text field with a chosen lining (silver on deeper
/// pages): translucent indigo real glass, cream text.
struct LunaPandoraGlassTextFieldStyle: TextFieldStyle {
    var lining: LunaGlassLining = .gold

    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
            .tint(KitsuneVisualTheme.kitsune.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background {
                LunaPandoraGlassSurface(
                    shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                    tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                    lining: lining,
                    realGlass: true
                )
            }
    }
}

/// Pandora liquid-glass button with a chosen lining. Toolbar
/// Done/Cancel/Create call sites pass
/// fixedSize(horizontal: true, vertical: false) so the label can
/// never truncate to "D..." in the iOS 26 toolbar capsule even
/// when a principal title and a second button share the bar
/// (repeat, 2026-12-31); the style itself must not fixed-size
/// the label, or full-width buttons would shrink to content.
/// Prominent keeps deeper indigo glass with gold text; the
/// lining is what turns silver on deeper Settings pages.
struct LunaPandoraGlassButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var lining: LunaGlassLining = .gold

    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        // Prominent must stay translucent Pandora glass: the old
        // gold tint at 0.50 over glassEffect rendered as flat
        // beige/cream opaque Done/Add buttons (SkyStream and
        // Mangayomi sheets, repeat 2027-01-01). Prominence now
        // comes from a slightly deeper indigo glass, gold text
        // and the silver lining, never an opaque fill.
        let tint: Color = destructive
            ? Color.red.opacity(0.32)
            : prominent
                ? Color(red: 0.10, green: 0.10, blue: 0.30).opacity(0.46)
                : Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38)
        let foreground: Color = destructive
            ? Color.red.opacity(0.95)
            : prominent
                ? KitsuneVisualTheme.kitsune.accent
                : KitsuneVisualTheme.kitsune.primaryText
        return configuration.label
            .lineLimit(1)
            .foregroundStyle(foreground)
            .tint(foreground)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background {
                LunaPandoraGlassSurface(
                    shape: Capsule(style: .continuous),
                    tint: tint,
                    lining: lining,
                    interactive: true
                )
            }
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.32, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == LunaPandoraGlassButtonStyle {
    static var lunaPandoraSilverGlass: LunaPandoraGlassButtonStyle {
        LunaPandoraGlassButtonStyle(lining: .gold)
    }
    static var lunaPandoraSilverGlassProminent: LunaPandoraGlassButtonStyle {
        LunaPandoraGlassButtonStyle(prominent: true, lining: .gold)
    }
}

/// Pandora liquid-glass toolbar icon orb, matching the back
/// button orb exactly (38pt circle, real interactive liquid
/// glass, indigo tint 0.08/0.09/0.20 at 0.45, single gold
/// lining inside the glass, gold glyph). For plain toolbar
/// icon buttons that rendered as bare gold glyphs — refresh,
/// dots/ellipsis and the same class app-wide (user,
/// 2027-01-02). Text toolbar buttons use
/// LunaPandoraGlassButtonStyle instead.
struct PandoraGlassToolbarIcon: View {
    let systemName: String
    var size: CGFloat = 17

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: .semibold))
            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
            .frame(width: 38, height: 38)
            .background(
                LunaLiquidGlassSurface(
                    shape: Circle(),
                    tint: Color(red: 0.08, green: 0.09, blue: 0.20).opacity(0.45),
                    interactive: true
                )
            )
            .contentShape(Circle())
    }
}

/// Detail-page reliquary lining (complete detail redesign,
/// user 2027-01-02): an inner gold hairline inset 6pt inside a
/// GlassCardGroup section (radius 24 -> inner radius 18) with
/// small gold diamonds set into the top corners, over the
/// section's own continuous gold lining. Detail surfaces only —
/// Settings sections (perfect, do not change) never apply it.
struct PandoraReliquaryLiningModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        LunaGlassLining.gold.gradient.opacity(0.38),
                        lineWidth: 0.6
                    )
                    .padding(6)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) {
                reliquaryDiamond.offset(x: 10, y: 10)
            }
            .overlay(alignment: .topTrailing) {
                reliquaryDiamond.offset(x: -10, y: 10)
            }
    }

    private var reliquaryDiamond: some View {
        Image(systemName: "diamond.fill")
            .font(.system(size: 6))
            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    func pandoraReliquaryLining() -> some View {
        modifier(PandoraReliquaryLiningModifier())
    }
}

extension ToolbarContent {
    /// iOS 26 wraps toolbar items in a shared silver liquid-glass
    /// capsule. Luna's custom toolbar buttons already carry their
    /// own single gold-lined glass surface, so the system capsule
    /// must be hidden or it renders as a second silver lining
    /// around the gold one (Downloads back button, 2026-12-29).
    @ToolbarContentBuilder
    func lunaHideSharedToolbarBackground() -> some ToolbarContent {
        if #available(iOS 26.0, tvOS 26.0, macOS 26.0, *) {
            self.sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

/// Hides the pinned navigation-bar title on iOS: the visible title
/// is the in-flow LunaScrollingPageHeading inside the page's scroll
/// content, so it scrolls away instead of following the scroll and
/// overlaying content. The navigationTitle itself is kept for the
/// back-button label/accessibility.
struct KitsuneSerifHeadingModifier: ViewModifier {
    let title: Text
    var enabled: Bool = true

    @ViewBuilder
    func body(content: Content) -> some View {
#if os(iOS)
        if enabled {
            content
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Color.clear.frame(width: 1, height: 1)
                    }
                    .lunaHideSharedToolbarBackground()
                }
        } else {
            content
        }
#else
        content
#endif
    }
}

/// Large main-section heading (Library, Search, Browse, Downloads,
/// an opened collection): same in-flow rule as above. The visible
/// heading is LunaScrollingPageHeading(large: true) inside the
/// scroll content; this modifier only suppresses the pinned bar
/// title (previously it pinned the heading in a safeAreaInset,
/// where it followed the scroll over the posters).
struct KitsuneLargeHeadingModifier: ViewModifier {
    let title: Text
    var large: Bool = true

    @ViewBuilder
    func body(content: Content) -> some View {
#if os(iOS)
        content
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Color.clear.frame(width: 1, height: 1)
                }
                .lunaHideSharedToolbarBackground()
            }
#else
        content
#endif
    }
}

/// Keeps the UIKit navigation bar tint (liquid-glass back chevron +
/// label) Kitsune gold on pushed pages. SwiftUI tint alone does not
/// reach the bar on deeper NavigationStack destinations, which left
/// the back button white past the Settings root.
struct LunaNavigationBarTintModifier: ViewModifier {
    @ObservedObject private var theme = LunaTheme.shared
    func body(content: Content) -> some View {
#if os(iOS) && !targetEnvironment(macCatalyst)
        content
            .tint(theme.effectiveAccentColor)
            .background(AccentNavigationBarTint(color: UIColor(theme.effectiveAccentColor)))
#else
        content.tint(theme.effectiveAccentColor)
#endif
    }
}

/// Custom gold back button for Kitsune settings sub-pages. The system
/// liquid-glass back chevron ignores bar tint on deeper destinations
/// (rendered white in screenshots), so hide it and draw our own:
/// gold chevron in a dark glass circle, matching the Settings root.
struct KitsuneBackButtonModifier: ViewModifier {
    /// Deterministic override: true = this page is always pushed
    /// (Browsing/Browsing Filters), false = never (root/preload),
    /// nil = ask the navigation probe. Forced pages install no
    /// probe at all, so there is no latch/report race to lose.
    var showsBackButton: Bool? = nil

    @ObservedObject private var theme = LunaTheme.shared
    @Environment(\.dismiss) private var dismiss
    @State private var canPop = false

    private var isBackButtonVisible: Bool {
        showsBackButton ?? canPop
    }

    @ViewBuilder
    func body(content: Content) -> some View {
#if os(iOS)
        content
                // Probe first: only hide the system (white) chevron
                // and draw the gold one when this page was actually
                // pushed, so root tab/sheet pages get no stray back
                // button. This lets every settings/detail page apply
                // the modifier unconditionally.
                .background {
                    if showsBackButton == nil {
                        NavigationDepthProbe { isPushed in
                            // No latch: the probe now reports THIS
                            // page's own index in the stack, not the
                            // stack depth. Depth could not tell
                            // "I was pushed" from "something was
                            // pushed above me", so the root latched
                            // visible (duplication) and unlatching
                            // on transient depth-1 reports made the
                            // Browsing button disappear (2026-12-30).
                            if canPop != isPushed { canPop = isPushed }
                        }
                    }
                }
                // Hidden unconditionally, not only once
                // the probe reports: before it does, the system back
                // button rendered in its silver shared capsule over
                // the gold one on deeper settings/Browsing pages
                // (2026-12-29). Root pages have no system back button
                // to hide, so this is a no-op there.
                .navigationBarBackButtonHidden(true)
                .toolbar {
                    // Always present, never conditionally inserted:
                    // inserting/removing the item as canPop flipped
                    // made SwiftUI rebuild the toolbar and the button
                    // flickered or vanished on Browsing. On root pages
                    // it is simply invisible and inert.
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                                .frame(width: 38, height: 38)
                                .background(
                                    // Real interactive liquid glass;
                                    // its single gold lining is
                                    // inside the glass shape, so
                                    // it morphs with the glass.
                                    LunaLiquidGlassSurface(
                                        shape: Circle(),
                                        tint: Color(red: 0.08, green: 0.09, blue: 0.20).opacity(0.45),
                                        interactive: true
                                    )
                                )
                        }
                        .accessibilityLabel("Back")
                        .opacity(isBackButtonVisible ? 1 : 0)
                        .disabled(!isBackButtonVisible)
                        .accessibilityHidden(!isBackButtonVisible)
                    }
                    .lunaHideSharedToolbarBackground()
                }
#else
        content
#endif
    }
}

#if os(iOS)
/// Reports whether THIS page is a pushed (non-root) member of its
/// navigation stack, so the custom back button only appears on
/// pushed pages. It finds the ancestor view controller that is
/// itself in the stack and reports its index — stack depth alone
/// also rises for the root page while a child is pushed above it.
private struct NavigationDepthProbe: UIViewControllerRepresentable {
    var onPushedChange: (Bool) -> Void

    func makeUIViewController(context: Context) -> ProbeController {
        let controller = ProbeController()
        controller.onPushedChange = onPushedChange
        return controller
    }

    func updateUIViewController(_ controller: ProbeController, context: Context) {
        controller.onPushedChange = onPushedChange
        controller.report()
    }

    final class ProbeController: UIViewController {
        var onPushedChange: ((Bool) -> Void)?
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            report()
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            report()
        }
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            report()
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            // The probe can be created before it is attached to the
            // navigation stack; layout is the first moment its
            // navigationController is reliably reachable.
            if view.window != nil { report() }
        }
        func report() {
            // Walk up to the ancestor that is itself a member of
            // the navigation stack (the hosting controller for
            // this page). Its index is this page's position:
            // 0 = root (never a back button, even while a child
            // is pushed above it), >0 = pushed. If no ancestor is
            // in a stack yet, report nothing rather than guessing
            // root — a guessed root was the disappearing button.
            var node: UIViewController? = self
            while let current = node {
                if let nav = current.navigationController,
                   let index = nav.viewControllers.firstIndex(of: current) {
                    let isPushed = index > 0
                    DispatchQueue.main.async { [onPushedChange] in
                        onPushedChange?(isPushed)
                    }
                    return
                }
                node = current.parent
            }
        }
    }
}
#endif

enum LunaScrollIndicatorAppearance {
    static func hide() {
#if canImport(UIKit) && !os(tvOS)
        UIScrollView.appearance().showsVerticalScrollIndicator = false
        UIScrollView.appearance().showsHorizontalScrollIndicator = false
        UITableView.appearance().showsVerticalScrollIndicator = false
        UITableView.appearance().showsHorizontalScrollIndicator = false
        UICollectionView.appearance().showsVerticalScrollIndicator = false
        UICollectionView.appearance().showsHorizontalScrollIndicator = false
        UITextView.appearance().showsVerticalScrollIndicator = false
        UITextView.appearance().showsHorizontalScrollIndicator = false
#endif
    }
}

extension View {
    /// The white scroll-indicator line is removed app-wide. This is an
    /// environment-style modifier for SwiftUI ScrollView/List/TextEditor;
    /// LunaScrollIndicatorAppearance covers UIKit scroll views, and the
    /// few explicit UIKit/WKWebView surfaces set their own flags too.
    @ViewBuilder
    func lunaHideScrollIndicators() -> some View {
#if os(iOS) || os(tvOS)
        if #available(iOS 16.0, tvOS 16.0, *) {
            self.scrollIndicators(.hidden)
        } else {
            self
        }
#else
        self
#endif
    }

    func lunaKitsuneBackButton(showsBackButton: Bool? = nil) -> some View {
        modifier(KitsuneBackButtonModifier(showsBackButton: showsBackButton))
    }

    /// Removes the blurred band that appears under the navigation bar
    /// while scrolling (iOS 26 scroll-edge effect + toolbar material).
    /// The backdrop artwork must stay sharp edge to edge; titles and
    /// buttons float over it with no blur strip.
    @ViewBuilder
    func lunaNoScrollEdgeBlur() -> some View {
#if os(iOS)
        if #available(iOS 26.0, *) {
            self
                .scrollEdgeEffectHidden(true, for: .top)
                .toolbarBackground(.hidden, for: .navigationBar)
        } else if #available(iOS 16.0, *) {
            self.toolbarBackground(.hidden, for: .navigationBar)
        } else {
            self
        }
#else
        self
#endif
    }

    @ViewBuilder
    func lunaBackground() -> some View {
        self
            .lunaHideScrollIndicators()
            .lunaNoScrollEdgeBlur()
            .background(
                GlobalGradientBackground()
                    .ignoresSafeArea()
            )
    }

    func lunaGradientBackground() -> some View {
        self.modifier(LunaAutoGradientModifier())
    }

    @ViewBuilder
    func lunaHideScrollBackground() -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func lunaPageTitle(_ title: LocalizedStringKey) -> some View {
#if os(tvOS)
        self.modifier(TVPageTitleModifier(title: Text(title)))
#else
        // Inline with the bar title hidden: the visible heading is
        // LunaScrollingPageHeading inside the scroll content, so it
        // scrolls away instead of following over the content.
        self.navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .lunaNoScrollEdgeBlur()
            .modifier(LunaNavigationBarTintModifier())
            .lunaKitsuneBackButton()
            .modifier(KitsuneSerifHeadingModifier(title: Text(title)))
#endif
    }

    @ViewBuilder
    func lunaPageTitle<S: StringProtocol>(_ title: S) -> some View {
#if os(tvOS)
        self.modifier(TVPageTitleModifier(title: Text(title)))
#else
        self.navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .lunaNoScrollEdgeBlur()
            .modifier(LunaNavigationBarTintModifier())
            .lunaKitsuneBackButton()
            .modifier(KitsuneSerifHeadingModifier(title: Text(title)))
#endif
    }

    /// Main-section page title: the visible heading is
    /// LunaScrollingPageHeading(large:) inside the scroll content
    /// (see KitsuneLargeHeadingModifier); `large: false` is the
    /// small in-flow heading used by settings sub-pages.
    @ViewBuilder
    func lunaLargePageTitle(_ title: LocalizedStringKey, large: Bool = true, showsBackButton: Bool? = nil) -> some View {
#if os(tvOS)
        // tvOS keeps the system title: TVPageTitleModifier hides the
        // navigation bar, which would hide Search's searchable field
        // and Downloads' toolbar on TV.
        self.navigationTitle(title)
#else
        self.navigationTitle(title)
            .lunaNoScrollEdgeBlur()
            .modifier(LunaNavigationBarTintModifier())
            .lunaKitsuneBackButton(showsBackButton: showsBackButton)
            .modifier(KitsuneLargeHeadingModifier(title: Text(title), large: large))
#endif
    }

    @ViewBuilder
    func lunaLargePageTitle<S: StringProtocol>(_ title: S, large: Bool = true, showsBackButton: Bool? = nil) -> some View {
#if os(tvOS)
        self.navigationTitle(title)
#else
        self.navigationTitle(title)
            .lunaNoScrollEdgeBlur()
            .modifier(LunaNavigationBarTintModifier())
            .lunaKitsuneBackButton(showsBackButton: showsBackButton)
            .modifier(KitsuneLargeHeadingModifier(title: Text(title), large: large))
#endif
    }

    @ViewBuilder
    func lunaDarkToolbar() -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            self
                .toolbarColorScheme(.dark, for: .navigationBar)
                .tint(LunaTheme.shared.effectiveAccentColor)
        } else {
            self
        }
        #elseif os(tvOS)
        self.toolbarColorScheme(.dark, for: .navigationBar)
        #else
        self
        #endif
    }

    func lunaSettingsStyle() -> some View {
        // No back button here: lunaPageTitle/lunaLargePageTitle already
        // install exactly one gold back button. Adding it here too put
        // two chevrons in one glass capsule on every settings page
        // (screenshot 2026-12-29).
        self
            .lunaHideScrollIndicators()
            .labelStyle(.lunaPandora)
            .kitsuneToggleStyleIfNeeded()
            .textFieldStyle(LunaPandoraGlassTextFieldStyle(lining: .gold))
            .lunaNoScrollEdgeBlur()
            .lunaHideScrollBackground()
            .lunaGradientBackground()
            .lunaDarkToolbar()
            .modifier(LunaNavigationBarTintModifier())
            // Pandora gold for sliders, pickers and segmented
            // controls on every Settings page. Explicit here (not
            // only via the toolbar/navigation tint above, which
            // does not reach every platform) so it propagates to
            // all descendants; a local .tint at a call site still
            // wins over this. The custom lavender toggle style
            // draws its own track/knob colours and is unaffected.
            .tint(KitsuneVisualTheme.kitsune.accent)
    }

    /// Deeper/deepest Settings pages: every subject-related group of
    /// rows is ONE unified section card, matching the first Settings
    /// page (which uses GlassSection cards and is not touched by
    /// this modifier). Inset-grouped gives each List section its own
    /// card with rounded outer corners and spacing between subjects;
    /// the row background is a continuous square glass surface with
    /// no vertical gap, so rows inside a section read as one card
    /// divided by hairlines instead of separate pills per row
    /// (user, 2026-12-31). The lining (silver on deeper pages)
    /// runs down both sides of the
    /// card; per-row top/bottom strokes would re-split the card.
    @ViewBuilder
    func lunaExperimentalSettingsRows() -> some View {
        #if os(iOS)
        // Container level only. listRowBackground/listRowInsets are
        // per-row modifiers: attached to the List they never reached
        // the rows, so deeper Settings sections rendered as flat
        // opaque black inset-grouped cards while GlassSection pages
        // showed blue Pandora glass (repeat, 2026-12-31). The card
        // surface itself is applied per section by
        // lunaSettingsCardRow() below.
        self
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                .listRowSeparator(.visible)
                .listRowSeparatorTint(KitsuneVisualTheme.kitsune.border.opacity(0.28))
        #else
        self
        #endif
    }

    /// LEGACY, tvOS/unconverted pages only: new deeper Settings
    /// pages must use LunaSettingsGlassPage + GlassSection (one
    /// surface per section, as Anime Filters). Per-row
    /// listRowBackground outlines did not land visually: the glass
    /// restarts per row, the section shape clips the outline, and
    /// default .middle rows draw no top/bottom lining.
    ///
    /// Pandora liquid-glass card surface for one List/Form section
    /// (apply to the Section, so every row in the subject group
    /// shares it and the group reads as one unified card matching
    /// GlassSection on the first Settings page). SwiftUI List has
    /// no section-background hook, so listRowBackground is the
    /// only surface available: each row carries the same real
    /// liquid-glass surface GlassCardGroup uses (same shape tint,
    /// realGlass: true) with no material/tint/sheen stacking on
    /// top of it, so the backdrop shows through exactly as on
    /// the first page and adjacent rows meet with no banding.
    /// Rows are divided by hairline separators only.
    @ViewBuilder
    func lunaSettingsCardRow(position: LunaSettingsCardPosition = .middle) -> some View {
        #if os(iOS)
        self
            // Zero vertical insets: top/bottom 1pt left backdrop
            // gaps between rows, so unified sections read as
            // detached pills instead of one card (Appearance /
            // Media Detail Layout, repeat 2027-01-01).
            .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
            // The custom silver outline now supplies both the section
            // perimeter and the internal row dividers. Hide the system
            // separator so it cannot double the hand-drawn glass lining.
            .listRowSeparator(.hidden)
            .listRowBackground(LunaSettingsCardRowBackground(position: position))
        #else
        self
        #endif
    }

    /// Page-heading row inside a unified-sections List: the heading
    /// is not a subject section, so it must not get the section
    /// card background or insets.
    @ViewBuilder
    func lunaSettingsHeadingRow() -> some View {
        #if os(iOS)
        self
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            .listRowSeparator(.hidden)
        #else
        self
        #endif
    }

    @ViewBuilder
    func lunaHideListRowSeparator() -> some View {
        #if os(iOS)
        if #available(iOS 15.0, *) {
            self.listRowSeparator(.hidden)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// Row background for lunaSettingsCardRow(): the same real
/// liquid-glass surface as GlassCardGroup on the first Settings
/// page — LunaLiquidGlassSurface, indigo tint at 0.38,
/// realGlass: true (UIGlassEffect on iOS 26, translucent
/// material fallback before it) — so the Pandora backdrop shows
/// through deeper/deepest sections instead of the opaque slate
/// the old ultraThinMaterial + 0.42 tint + white sheen stack
/// produced, with the sheen restarting at every row top as
/// visible banding (Appearance/Services, 2026-12-31).
///
/// listRowBackground is sized to one row and cannot know whether
/// it is the section's first/last row, so the surface is square
/// and inset-grouped clipping rounds the unified card's outer
/// corners. The single lining (silver on deeper pages, gold
/// elsewhere) therefore runs continuously
/// down both sides of the card (same gradient colours and 0.9pt
/// weight as lunaGlassLining, vertical so it is continuous
/// across rows); a per-row top/bottom stroke would draw a gold
/// line between every pair of rows and re-split the card, so
/// the card's top/bottom edges are defined by the glass edge
/// itself, divided inside only by hairline separators.
/// Where a row sits inside its unified List section card, so the
/// gold lining can surround the whole section (top edge + corner
/// arcs on the first row, bottom edge + arcs on the last) instead
/// of running down the sides only. listRowBackground cannot know
/// a row's position by itself, so call sites pass it; the default
/// .middle keeps the continuous side lining for sections whose
/// rows have not been annotated yet.
enum LunaSettingsCardPosition {
    case first
    case middle
    case last
    case single

    var drawsTopEdge: Bool { self == .first || self == .single }
    var drawsBottomEdge: Bool { self == .last || self == .single }
}

/// Gold outline for one row of a unified section card: continuous
/// side lines on every row, top/bottom edges with corner arcs
/// (radius matching GlassCardGroup's 24pt card) only where the
/// row opens/closes the section, so the lining surrounds the
/// whole section exactly like the Anime Filters GlassSection
/// card (user, 2027-01-01 22:01).
struct LunaSettingsCardOutline: Shape {
    let position: LunaSettingsCardPosition
    var cornerRadius: CGFloat = 24

    func path(in rect: CGRect) -> Path {
        // Inset by half the lining width: the stroke is centred on
        // the path, and at the row edge the inset-grouped section
        // clipping cut the outer half of the gold line away.
        let rect = rect.insetBy(dx: 0.45, dy: 0.45)
        var path = Path()
        let r = min(cornerRadius, rect.height / 2, rect.width / 2)
        // Left side, stopping short of the corner arcs.
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + (position.drawsTopEdge ? r : 0)))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - (position.drawsBottomEdge ? r : 0)))
        // Right side.
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY + (position.drawsTopEdge ? r : 0)))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - (position.drawsBottomEdge ? r : 0)))
        if position.drawsTopEdge {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + r))
            path.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r),
                        radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
            path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
            path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
                        radius: r, startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
        }
        if position.drawsBottomEdge {
            path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
            path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r),
                        radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
            path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
            path.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r),
                        radius: r, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        }
        return path
    }
}

struct LunaSettingsCardRowBackground: View {
    var position: LunaSettingsCardPosition = .middle
    /// Gold on deeper/deepest Settings pages and everywhere else
    /// (user, 2027-01-01 22:01); silver is posters/Downloads only.
    @Environment(\.lunaGlassLining) private var lining

    var body: some View {
        // Same real liquid-glass surface as the Anime Filters
        // section (GlassCardGroup): LunaPandoraGlassSurface,
        // indigo tint at 0.38, realGlass: true. Square per row
        // because listRowBackground is row-sized; the gold
        // outline overlay supplies the section perimeter.
        LunaPandoraGlassSurface(
            shape: Rectangle(),
            tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
            lining: lining,
            showsLining: false,
            realGlass: true,
            fallbackSheen: false
        )
        .overlay {
            LunaSettingsCardOutline(position: position)
                .stroke(lining.gradient, lineWidth: lining.lineWidth)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            // Internal hairline divider, as in GlassSection;
            // the closing row's gold bottom edge replaces it.
            if !position.drawsBottomEdge {
                Rectangle()
                    .fill(lining.gradient.opacity(0.50))
                    .frame(height: 0.6)
                    .padding(.horizontal, 18)
            }
        }
    }
}

private struct LunaAutoGradientModifier: ViewModifier {

    func body(content: Content) -> some View {
        content
            .background(
                SettingsGradientBackground()
                    .ignoresSafeArea()
            )
    }
}

#if os(tvOS)
private struct TVPageTitleModifier: ViewModifier {
    @ObservedObject private var theme = LunaTheme.shared
    let title: Text

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                title
                    .font(KitsuneVisualTheme.kitsune.headingFont(size: 38))
                    .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 96)
                    .padding(.horizontal, 16)
                    .background(
                        // Transparent so the illustrated backdrop
                        // shows behind the title.
                        Color.clear
                            .ignoresSafeArea(edges: [.top, .horizontal])
                    )
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("tv.pageTitle")
            }
    }
}
#endif


// MARK: - Custom background image storage

/// Owns the imported background image file in the app container:
/// Application Support/Luna/CustomBackground/custom-background.jpg
/// (excluded from backup; it is user-imported decoration, and the
/// selection flag in defaults simply falls back to the theme
/// backdrop if the file is ever missing).
enum CustomBackgroundImageStore {
    enum StoreError: LocalizedError {
        case invalidImage
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .invalidImage:
                return "That file could not be read as an image. Choose a JPEG, PNG, or HEIC picture."
            case .writeFailed:
                return "The image could not be saved in Pandora's storage. Free up some space and try again."
            }
        }
    }

    private static let maxPixelDimension: CGFloat = 2560

    static var fileURL: URL? {
        guard let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        return support
            .appendingPathComponent("Luna", isDirectory: true)
            .appendingPathComponent("CustomBackground", isDirectory: true)
            .appendingPathComponent("custom-background.jpg", isDirectory: false)
    }

    static var fileExists: Bool {
        guard let fileURL else { return false }
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    // Single-entry cache: backdrops are rebuilt constantly while
    // scrolling, and decoding a multi-megapixel JPEG per rebuild
    // would jank. Keyed by the theme revision counter.
    private static var cachedRevision: Int?
    private static var cachedImage: Image?
    private static let cacheLock = NSLock()

    static func image(revision: Int) -> Image? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if cachedRevision == revision {
            return cachedImage
        }
        var loaded: Image?
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            #if canImport(UIKit)
            if let uiImage = UIImage(data: data) {
                loaded = Image(uiImage: uiImage)
            }
            #elseif canImport(AppKit)
            if let nsImage = NSImage(data: data) {
                loaded = Image(nsImage: nsImage)
            }
            #endif
        }
        cachedRevision = revision
        cachedImage = loaded
        return loaded
    }

    static func save(data: Data) throws {
        guard let jpeg = normalisedJPEG(from: data) else {
            throw StoreError.invalidImage
        }
        guard let fileURL else { throw StoreError.writeFailed }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try jpeg.write(to: fileURL, options: [.atomic])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableURL = fileURL
            try? mutableURL.setResourceValues(values)
        } catch {
            throw StoreError.writeFailed
        }
        invalidateCache()
    }

    static func remove() {
        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
        invalidateCache()
    }

    private static func invalidateCache() {
        cacheLock.lock()
        cachedRevision = nil
        cachedImage = nil
        cacheLock.unlock()
    }

    /// Bake EXIF orientation into the pixels (so portrait photos are
    /// not sideways as a backdrop), cap the long edge, and re-encode
    /// as JPEG so the stored file size stays predictable whatever
    /// format was imported.
    private static func normalisedJPEG(from data: Data) -> Data? {
        #if canImport(UIKit)
        guard let source = UIImage(data: data), source.size.width > 0, source.size.height > 0 else {
            return nil
        }
        let pixelSize = CGSize(
            width: source.size.width * source.scale,
            height: source.size.height * source.scale
        )
        let longest = max(pixelSize.width, pixelSize.height)
        let factor = longest > maxPixelDimension ? maxPixelDimension / longest : 1
        let target = CGSize(
            width: max(1, (pixelSize.width * factor).rounded()),
            height: max(1, (pixelSize.height * factor).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            source.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: 0.85)
        #elseif canImport(AppKit)
        guard let source = NSImage(data: data), source.size.width > 0, source.size.height > 0 else {
            return nil
        }
        let longest = max(source.size.width, source.size.height)
        let factor = longest > maxPixelDimension ? maxPixelDimension / longest : 1
        let target = NSSize(
            width: max(1, (source.size.width * factor).rounded()),
            height: max(1, (source.size.height * factor).rounded())
        )
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(target.width),
            pixelsHigh: Int(target.height),
            bitsPerSample: 8,
            samplesPerPixel: 3,
            hasAlpha: false,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        source.draw(
            in: NSRect(origin: .zero, size: target),
            from: .zero,
            operation: .copy,
            fraction: 1
        )
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(
            using: .jpeg,
            properties: [.compressionFactor: 0.85]
        )
        #else
        return nil
        #endif
    }
}
