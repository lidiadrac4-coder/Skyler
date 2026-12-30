import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum AtmosphereStyle: String, CaseIterable, Identifiable {
    case gradient
    case multiGradient
    // Kept for migrating older profiles; Aurora and Ember are palette choices,
    // not background rendering modes.
    case aurora
    case ember
    case solid

    static let selectableCases: [AtmosphereStyle] = [.gradient, .multiGradient, .solid]
    static var allCases: [AtmosphereStyle] { selectableCases }

    static func sanitized(_ rawValue: String?, fallback: AtmosphereStyle = .gradient) -> AtmosphereStyle {
        guard let rawValue, let style = AtmosphereStyle(rawValue: rawValue) else { return fallback }
        switch style {
        case .aurora, .ember:
            return .multiGradient
        case .gradient, .multiGradient, .solid:
            return style
        }
    }

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gradient: return "Classic Gradient"
        case .multiGradient: return "Multi Gradient"
        case .aurora: return "Aurora"
        case .ember: return "Ember"
        case .solid: return "Solid Colour"
        }
    }

    var isMultiGradient: Bool {
        switch self {
        case .multiGradient, .aurora, .ember:
            return true
        case .gradient, .solid:
            return false
        }
    }
}

enum AtmosphereSolidColorSource: String, CaseIterable, Identifiable {
    case dominant
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dominant: return "Poster Dominant"
        case .custom: return "Custom Color"
        }
    }
}


class LunaTheme: ObservableObject {
    static let shared = LunaTheme()

    private var isReloadingForProfileSwitch = false

    @Published var visualThemeRaw: String {
        didSet {
            guard !isReloadingForProfileSwitch else { return }
            ProfileSettingsStore.active.set(visualThemeRaw, forKey: KitsuneVisualTheme.storageKey)
        }
    }

    var usesKitsuneTheme: Bool { visualThemeRaw == KitsuneVisualTheme.kitsune.rawValue }

    // MARK: Custom background image

    static let customBackgroundEnabledKey = "luna.customBackground.enabled"
    static let customBackgroundRevisionKey = "luna.customBackground.revision"

    /// When true (and the imported file still exists) the custom image
    /// replaces the Kitsune/Classic backdrop everywhere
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
    /// selected Kitsune/Classic theme backdrop.
    func removeCustomBackground() {
        CustomBackgroundImageStore.remove()
        customBackgroundEnabled = false
        customBackgroundRevision += 1
    }

    /// Keep the imported image but stop using it (reset to the
    /// Kitsune/Classic backdrop). Re-selecting it later needs no
    /// re-import.
    func resetToThemeBackground() {
        customBackgroundEnabled = false
    }

    /// Accent and Liquid Glass colors are Classic-only customization:
    /// their pickers are hidden under Kitsune, so consumers must not
    /// apply the stored Classic values there. Views using these helpers
    /// should observe LunaTheme.shared (and the Classic color
    /// managers) so switching theme or color re-renders them.
    var effectiveAccentColor: Color {
        usesKitsuneTheme
            ? KitsuneVisualTheme.kitsune.accent
            : AccentColorManager.shared.currentAccentColor
    }

    /// Kitsune glass/bar surfaces use the Kitsune card color; callers
    /// keep applying their existing opacity to the returned color.
    func effectiveGlassColor(classic: Color) -> Color {
        usesKitsuneTheme ? KitsuneVisualTheme.kitsune.card : classic
    }

    @Published var settingsGradientColor: Color {
        didSet { guard !isReloadingForProfileSwitch else { return }; saveColor(settingsGradientColor, key: "eclipseThemeGradientColor") }
    }

    @Published var atmosphereStyle: AtmosphereStyle {
        didSet { guard !isReloadingForProfileSwitch else { return }; ProfileSettingsStore.active.set(atmosphereStyle.rawValue, forKey: "atmosphereStyle") }
    }

    @Published var atmosphereSolidColorSource: AtmosphereSolidColorSource {
        didSet { guard !isReloadingForProfileSwitch else { return }; ProfileSettingsStore.active.set(atmosphereSolidColorSource.rawValue, forKey: "atmosphereSolidColorSource") }
    }

    @Published var atmosphereSolidColor: Color {
        didSet { guard !isReloadingForProfileSwitch else { return }; saveColor(atmosphereSolidColor, key: "atmosphereSolidColor") }
    }

    @Published var appearancePaletteRaw: String {
        didSet { guard !isReloadingForProfileSwitch else { return }; ProfileSettingsStore.active.set(appearancePaletteRaw, forKey: AppearanceConfig.paletteKey) }
    }

    @Published var bleedStrength: Double {
        didSet { guard !isReloadingForProfileSwitch else { return }; ProfileSettingsStore.active.set(bleedStrength, forKey: AppearanceConfig.bleedStrengthKey) }
    }

    @Published var backgroundIntensity: Double {
        didSet { guard !isReloadingForProfileSwitch else { return }; ProfileSettingsStore.active.set(backgroundIntensity, forKey: AppearanceConfig.backgroundIntensityKey) }
    }

    @Published var atmosphereMotion: Double {
        didSet { guard !isReloadingForProfileSwitch else { return }; ProfileSettingsStore.active.set(atmosphereMotion, forKey: AppearanceConfig.motionKey) }
    }

    @Published var customPaletteColors: [Color] {
        didSet {
            guard !isReloadingForProfileSwitch else { return }
            if let data = AppearanceConfig.encodeColors(customPaletteColors) {
                ProfileSettingsStore.active.set(data, forKey: AppearanceConfig.customColorsKey)
            }
        }
    }

    let cardCornerRadius: CGFloat = 16

    var backgroundBase: Color {
        if usesKitsuneTheme { return KitsuneVisualTheme.kitsune.background }
        #if !os(tvOS)
        if ExperimentalFeatureState.isEnabledAtLaunch {
            return Color(red: 0.070, green: 0.060, blue: 0.095)
        }
        #endif
        return Color(red: 0.08, green: 0.08, blue: 0.08)
    }

    var cardBackground: Color {
        if usesKitsuneTheme { return KitsuneVisualTheme.kitsune.card }
        #if !os(tvOS)
        if ExperimentalFeatureState.isEnabledAtLaunch {
            return Color(red: 0.12, green: 0.105, blue: 0.17).opacity(0.72)
        }
        #endif
        return Color.white.opacity(0.08)
    }

    var separatorColor: Color {
        if usesKitsuneTheme { return KitsuneVisualTheme.kitsune.border.opacity(0.55) }
        #if !os(tvOS)
        if ExperimentalFeatureState.isEnabledAtLaunch {
            return Color.white.opacity(0.10)
        }
        #endif
        return Color.white.opacity(0.12)
    }

    var sectionHeaderColor: Color {
        if usesKitsuneTheme { return KitsuneVisualTheme.kitsune.secondaryText }
        #if !os(tvOS)
        if ExperimentalFeatureState.isEnabledAtLaunch {
            return Color.white.opacity(0.58)
        }
        #endif
        return Color.white.opacity(0.5)
    }

    static let gradientPresets: [(name: String, color: Color)] = [
        ("Purple", Color(red: 0.25, green: 0.12, blue: 0.45)),
        ("Blue", Color(red: 0.10, green: 0.15, blue: 0.40)),
        ("Teal", Color(red: 0.08, green: 0.28, blue: 0.30)),
        ("Red", Color(red: 0.38, green: 0.10, blue: 0.12)),
        ("Green", Color(red: 0.10, green: 0.28, blue: 0.14))
    ]

    private init() {
        AppearanceConfig.migrateIfNeeded()
        let styleRaw = ProfileSettingsStore.active.string(forKey: "atmosphereStyle") ?? Self.defaultAtmosphereStyle.rawValue
        let sourceRaw = ProfileSettingsStore.active.string(forKey: "atmosphereSolidColorSource") ?? AtmosphereSolidColorSource.dominant.rawValue
        self.visualThemeRaw = ProfileSettingsStore.active.string(forKey: KitsuneVisualTheme.storageKey) ?? KitsuneVisualTheme.defaultValue.rawValue
        self.customBackgroundEnabled = ProfileSettingsStore.active.bool(forKey: Self.customBackgroundEnabledKey)
        self.customBackgroundRevision = ProfileSettingsStore.active.integer(forKey: Self.customBackgroundRevisionKey)
        self.settingsGradientColor = Self.loadColor(key: "eclipseThemeGradientColor") ?? Self.gradientPresets[0].color
        self.atmosphereStyle = AtmosphereStyle.sanitized(styleRaw)
        self.atmosphereSolidColorSource = AtmosphereSolidColorSource(rawValue: sourceRaw) ?? .dominant
        self.atmosphereSolidColor = Self.loadColor(key: "atmosphereSolidColor") ?? Self.gradientPresets[0].color

        let defaults = ProfileSettingsStore.active
        self.appearancePaletteRaw = defaults.string(forKey: AppearanceConfig.paletteKey) ?? AtmospherePaletteID.defaultValue.rawValue
        self.bleedStrength = defaults.object(forKey: AppearanceConfig.bleedStrengthKey) != nil
            ? AppearanceConfig.clampBleed(defaults.double(forKey: AppearanceConfig.bleedStrengthKey))
            : AppearanceConfig.defaultBleedStrength
        self.backgroundIntensity = defaults.object(forKey: AppearanceConfig.backgroundIntensityKey) != nil
            ? AppearanceConfig.clampIntensity(defaults.double(forKey: AppearanceConfig.backgroundIntensityKey))
            : AppearanceConfig.defaultBackgroundIntensity
        self.atmosphereMotion = defaults.object(forKey: AppearanceConfig.motionKey) != nil
            ? AppearanceConfig.clampMotion(defaults.double(forKey: AppearanceConfig.motionKey))
            : AppearanceConfig.defaultMotion
        self.customPaletteColors = AppearanceConfig.decodeColors(defaults.data(forKey: AppearanceConfig.customColorsKey))
            ?? AppearanceConfig.defaultCustomColors
    }

    func reloadForActiveProfile() {
        isReloadingForProfileSwitch = true
        defer { isReloadingForProfileSwitch = false }
        let defaults = ProfileSettingsStore.active
        visualThemeRaw = defaults.string(forKey: KitsuneVisualTheme.storageKey) ?? KitsuneVisualTheme.defaultValue.rawValue
        customBackgroundEnabled = defaults.bool(forKey: Self.customBackgroundEnabledKey)
        customBackgroundRevision = defaults.integer(forKey: Self.customBackgroundRevisionKey)
        let styleRaw = defaults.string(forKey: "atmosphereStyle") ?? Self.defaultAtmosphereStyle.rawValue
        let sourceRaw = defaults.string(forKey: "atmosphereSolidColorSource") ?? AtmosphereSolidColorSource.dominant.rawValue
        settingsGradientColor = Self.loadColor(key: "eclipseThemeGradientColor") ?? Self.gradientPresets[0].color
        atmosphereStyle = AtmosphereStyle.sanitized(styleRaw)
        atmosphereSolidColorSource = AtmosphereSolidColorSource(rawValue: sourceRaw) ?? .dominant
        atmosphereSolidColor = Self.loadColor(key: "atmosphereSolidColor") ?? Self.gradientPresets[0].color
        appearancePaletteRaw = defaults.string(forKey: AppearanceConfig.paletteKey)
            ?? AtmospherePaletteID.defaultValue.rawValue
        bleedStrength = defaults.object(forKey: AppearanceConfig.bleedStrengthKey) != nil
            ? AppearanceConfig.clampBleed(defaults.double(forKey: AppearanceConfig.bleedStrengthKey))
            : AppearanceConfig.defaultBleedStrength
        backgroundIntensity = defaults.object(forKey: AppearanceConfig.backgroundIntensityKey) != nil
            ? AppearanceConfig.clampIntensity(defaults.double(forKey: AppearanceConfig.backgroundIntensityKey))
            : AppearanceConfig.defaultBackgroundIntensity
        atmosphereMotion = defaults.object(forKey: AppearanceConfig.motionKey) != nil
            ? AppearanceConfig.clampMotion(defaults.double(forKey: AppearanceConfig.motionKey))
            : AppearanceConfig.defaultMotion
        customPaletteColors = AppearanceConfig.decodeColors(defaults.data(forKey: AppearanceConfig.customColorsKey))
            ?? AppearanceConfig.defaultCustomColors
    }

    @MainActor
    func reloadMediaAppearanceFromDefaults() {
        let defaults = ProfileSettingsStore.active
        let styleRaw = defaults.string(forKey: "atmosphereStyle") ?? Self.defaultAtmosphereStyle.rawValue
        atmosphereStyle = AtmosphereStyle.sanitized(styleRaw, fallback: Self.defaultAtmosphereStyle)

        let paletteRaw = defaults.string(forKey: AppearanceConfig.paletteKey) ?? AtmospherePaletteID.defaultValue.rawValue
        appearancePaletteRaw = paletteRaw
        bleedStrength = defaults.object(forKey: AppearanceConfig.bleedStrengthKey) != nil
            ? AppearanceConfig.clampBleed(defaults.double(forKey: AppearanceConfig.bleedStrengthKey))
            : AppearanceConfig.defaultBleedStrength
        backgroundIntensity = defaults.object(forKey: AppearanceConfig.backgroundIntensityKey) != nil
            ? AppearanceConfig.clampIntensity(defaults.double(forKey: AppearanceConfig.backgroundIntensityKey))
            : AppearanceConfig.defaultBackgroundIntensity
        atmosphereMotion = defaults.object(forKey: AppearanceConfig.motionKey) != nil
            ? AppearanceConfig.clampMotion(defaults.double(forKey: AppearanceConfig.motionKey))
            : AppearanceConfig.defaultMotion
    }

    private static var defaultAtmosphereStyle: AtmosphereStyle {
        #if !os(tvOS)
        return ExperimentalFeatureState.isEnabledAtLaunch ? .multiGradient : .gradient
        #else
        return .gradient
        #endif
    }

    func atmosphereColor(dominant: Color) -> Color {
        // Under Kitsune the illustrated backdrop replaces the regular
        // atmosphere everywhere, including hero fades that blend into
        // this colour, so never leak the Classic solid/dominant colour.
        if usesKitsuneTheme { return KitsuneVisualTheme.kitsune.background }
        return atmosphereSolidColorSource == .custom ? atmosphereSolidColor : dominant
    }

    func scopedGradientColor() -> Color {
        settingsGradientColor
    }

    func scopedAtmosphereStyle() -> AtmosphereStyle {
        atmosphereStyle
    }

    func scopedAtmosphereColor(dominant: Color) -> Color {
        atmosphereColor(dominant: dominant)
    }

    func scopedPaletteID() -> AtmospherePaletteID {
        let palette = AtmospherePaletteID.from(appearancePaletteRaw)
#if os(tvOS)

        return palette == .custom ? .defaultValue : palette
#else
        return palette
#endif
    }

    func scopedCustomColors() -> [Color] {
        customPaletteColors
    }

    func scopedPalette() -> AtmospherePalette {
        AppearancePalettes.resolved(
            id: scopedPaletteID(),
            customColors: scopedCustomColors()
        )
    }

    func scopedBleedStrength() -> Double {
        AppearanceConfig.clampBleed(bleedStrength)
    }

    func scopedBackgroundIntensity() -> Double {
        AppearanceConfig.clampIntensity(backgroundIntensity)
    }

    func scopedMotion() -> Double {
        AppearanceConfig.clampMotion(atmosphereMotion)
    }

    func atmosphereBackgroundMode() -> AtmosphereBackgroundMode {
        switch scopedAtmosphereStyle() {
        case .solid: return .solid
        case .gradient: return .classicGradient
        case .multiGradient, .aurora, .ember: return .multiGradient
        }
    }

    func atmosphereInput(
        dominant: Color?,
        hasHeroBleed: Bool,
        heroHeight: CGFloat,
        fadeDistance: CGFloat
    ) -> AtmosphereInput {
        let usableDominant = Self.usableDominant(dominant)
        let mode = atmosphereBackgroundMode()
        let style = scopedAtmosphereStyle()
        let palette = scopedPalette()
        let paletteAccent = palette.topWash
        let classicColor: Color
        switch mode {
        case .solid:
            classicColor = scopedAtmosphereColor(dominant: usableDominant ?? paletteAccent)
        case .classicGradient, .multiGradient:
            classicColor = paletteAccent
        }
        return AtmosphereInput(
            mode: mode,
            style: style,
            palette: palette,
            classicColor: classicColor,
            baseColor: palette.mesh.last ?? backgroundBase,
            dominant: hasHeroBleed ? usableDominant : nil,
            hasHeroBleed: hasHeroBleed,
            heroHeight: heroHeight,
            fadeDistance: fadeDistance,
            bleedStrength: scopedBleedStrength(),
            backgroundIntensity: scopedBackgroundIntensity(),
            motion: scopedMotion()
        )
    }

    func atmosphereBackdropColor() -> Color {
        if usesKitsuneTheme { return KitsuneVisualTheme.kitsune.background }
        let intensity = scopedBackgroundIntensity()
        let palette = scopedPalette()
        switch atmosphereBackgroundMode() {
        case .solid:
            return scopedAtmosphereColor(dominant: palette.topWash)
        case .classicGradient:
            return palette.topWash.atmosphereScaled(intensity)
        case .multiGradient:
            let base = palette.mesh.indices.contains(4) ? palette.mesh[4] : backgroundBase
            return base.atmosphereScaled(intensity)
        }
    }

    func heroBlendColor(dominant: Color?) -> Color {
        // Hero overlays blend into the Kitsune backdrop under Kitsune,
        // not into the poster's extracted colour.
        if usesKitsuneTheme { return KitsuneVisualTheme.kitsune.background }
        return Self.usableDominant(dominant) ?? atmosphereBackdropColor()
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

    private func saveColor(_ color: Color, key: String) {
        do {
            let data = try PortableColorArchive.data(for: UIColor(color), requiringSecureCoding: true)
            ProfileSettingsStore.active.set(data, forKey: key)
        } catch {

        }
    }

    private static func loadColor(key: String) -> Color? {
        guard let data = ProfileSettingsStore.active.data(forKey: key),
              !data.isEmpty else { return nil }
        do {
            if let uiColor = try PortableColorArchive.color(from: data) {
                return Color(uiColor)
            }
        } catch { }
        return nil
    }
}


/// In-flow page heading. Page titles must live inside each page's
/// scroll container so they stay where they are in the content and
/// scroll away with it, instead of following the scroll as a pinned
/// navigation-bar / safe-area overlay over the content. Insert this
/// as the first element of the page's ScrollView/List/Form content;
/// `lunaPageTitle`/`lunaLargePageTitle` keep the navigation title
/// only for the back-button label/accessibility and hide the pinned
/// bar title. Kitsune keeps the Georgia cream-to-gold serif (with
/// the ornament divider on small headings); Classic gets a plain
/// bold heading in the same place. iOS only: tvOS/macOS keep their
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
                .font(theme.usesKitsuneTheme
                    ? KitsuneVisualTheme.kitsune.headingFont(size: large ? 34 : 23)
                    : .system(size: large ? 34 : 22, weight: .bold))
                .foregroundStyle(
                    theme.usesKitsuneTheme
                        ? AnyShapeStyle(LinearGradient(
                            colors: [
                                KitsuneVisualTheme.kitsune.primaryText,
                                KitsuneVisualTheme.kitsune.accent
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ))
                        : AnyShapeStyle(Color.primary)
                )
                .lineLimit(large ? 2 : 1)
                .minimumScaleFactor(0.7)
                .shadow(color: Color.black.opacity(theme.usesKitsuneTheme ? 0.75 : 0), radius: 5, x: 0, y: 2)
                .shadow(color: Color(red: 0.05, green: 0.05, blue: 0.16).opacity(theme.usesKitsuneTheme ? 0.9 : 0), radius: 12, x: 0, y: 0)
                .accessibilityAddTraits(.isHeader)
            if !large && theme.usesKitsuneTheme {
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
        if theme.usesKitsuneTheme {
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
                // Hidden unconditionally under Kitsune, not only once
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
        } else {
            content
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

extension View {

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
    func lunaBackground(allowsAnimatedBackground: Bool = true) -> some View {
        self
            .lunaNoScrollEdgeBlur()
            .background(
                GlobalGradientBackground(allowsAnimatedBackground: allowsAnimatedBackground)
                    .ignoresSafeArea()
            )
    }

    func lunaGradientBackground(allowsAnimatedBackground: Bool = true) -> some View {
        self.modifier(LunaAutoGradientModifier(allowsAnimatedBackground: allowsAnimatedBackground))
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

    func lunaSettingsStyle(allowsAnimatedBackground: Bool = true) -> some View {
        // No back button here: lunaPageTitle/lunaLargePageTitle already
        // install exactly one gold back button. Adding it here too put
        // two chevrons in one glass capsule on every settings page
        // (screenshot 2026-12-29).
        self
            .kitsuneToggleStyleIfNeeded()
            .textFieldStyle(LunaLiquidGlassTextFieldStyle())
            .lunaNoScrollEdgeBlur()
            .lunaHideScrollBackground()
            .lunaGradientBackground(allowsAnimatedBackground: allowsAnimatedBackground)
            .lunaDarkToolbar()
            .modifier(LunaNavigationBarTintModifier())
    }

    @ViewBuilder
    func lunaExperimentalSettingsRows() -> some View {
        #if os(iOS)
        if LunaTheme.shared.usesKitsuneTheme {
            self
                // Plain style: inset-grouped draws an opaque black
                // section card over the glass row backgrounds
                // (screenshots: Extra Source / Age Filters).
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
                .listRowInsets(EdgeInsets(top: 2, leading: 14, bottom: 2, trailing: 14))
                .listRowSeparator(.visible)
                .listRowSeparatorTint(KitsuneVisualTheme.kitsune.border.opacity(0.28))
                .listRowBackground(
                    // One glass layer with its single gold lining;
                    // no second stroke overlay (silver+gold double
                    // lining in Extra Source Settings).
                    LunaLiquidGlassSurface(
                        shape: RoundedRectangle(cornerRadius: 22, style: .continuous),
                        tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.30),
                        realGlass: true
                    )
                        .padding(.vertical, 4)
                )
        } else if ExperimentalFeatureState.isEnabledAtLaunch {
            self
                .listRowSeparator(.hidden)
                .listRowBackground(
                    LunaLiquidGlassSurface(
                        shape: RoundedRectangle(cornerRadius: 16, style: .continuous),
                        tint: Color(red: 0.12, green: 0.10, blue: 0.18).opacity(0.50),
                        realGlass: true
                    )
                        .padding(.vertical, 3)
                )
        } else {
            self
                .listRowBackground(
                    LunaLiquidGlassSurface(
                        shape: RoundedRectangle(cornerRadius: 16, style: .continuous),
                        tint: Color.white.opacity(0.05),
                        realGlass: true
                    )
                    .padding(.vertical, 3)
                )
        }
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

private struct LunaAutoGradientModifier: ViewModifier {
    var allowsAnimatedBackground: Bool

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: "lunaGradientScroll")
            .background(
                SettingsGradientBackground(allowsAnimatedBackground: allowsAnimatedBackground)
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
                    .font(theme.usesKitsuneTheme
                        ? KitsuneVisualTheme.kitsune.headingFont(size: 38)
                        : .system(size: 38, weight: .semibold))
                    .foregroundStyle(theme.usesKitsuneTheme
                        ? KitsuneVisualTheme.kitsune.primaryText
                        : Color.white.opacity(0.88))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 96)
                    .padding(.horizontal, 16)
                    .background(
                        // Transparent under Kitsune so the illustrated
                        // backdrop shows behind the title.
                        (theme.usesKitsuneTheme
                            ? Color.clear
                            : Color(red: 0.035, green: 0.035, blue: 0.045))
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
                return "The image could not be saved in Luna's storage. Free up some space and try again."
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
