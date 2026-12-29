import SwiftUI

struct GlassCardGroup<Content: View>: View {
    @ObservedObject private var theme = LunaTheme.shared
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .background(cardBackground)
    }

    @ViewBuilder
    private var cardBackground: some View {
#if !os(tvOS)
        if theme.usesKitsuneTheme {
            // Reference design: translucent dark glass grouped card —
            // material blur over the backdrop, indigo tint, thin gold
            // gradient border and a specular top edge. Background image
            // itself is untouched.
            LunaLiquidGlassSurface(
                    shape: RoundedRectangle(cornerRadius: 24, style: .continuous),
                    tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                    realGlass: true
                )
                // Single glass layer: LunaLiquidGlassSurface carries
                // the specular sheen and the one gold lining.
                .shadow(color: Color.black.opacity(0.22), radius: 12, x: 0, y: 7)
        } else if ExperimentalFeatureState.isEnabledAtLaunch {
            LunaLiquidGlassSurface(
                    shape: RoundedRectangle(cornerRadius: 18, style: .continuous),
                    tint: Color(red: 0.12, green: 0.10, blue: 0.19).opacity(0.55), realGlass: true)
                .shadow(color: Color(red: 0.05, green: 0.03, blue: 0.12).opacity(0.30), radius: 14, x: 0, y: 8)
        } else {
            legacyCardBackground
        }
#else
        if theme.usesKitsuneTheme {
            // Reference design: translucent dark glass grouped card —
            // material blur over the backdrop, indigo tint, thin gold
            // gradient border and a specular top edge. Background image
            // itself is untouched.
            LunaLiquidGlassSurface(
                    shape: RoundedRectangle(cornerRadius: 24, style: .continuous),
                    tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                    realGlass: true
                )
                // Single glass layer: LunaLiquidGlassSurface carries
                // the specular sheen and the one gold lining.
        } else {
            legacyCardBackground
        }
#endif
    }

    private var legacyCardBackground: some View {
        LunaLiquidGlassSurface(
            shape: RoundedRectangle(cornerRadius: LunaTheme.shared.cardCornerRadius, style: .continuous),
            tint: LunaTheme.shared.cardBackground.opacity(0.55), realGlass: true)
    }
}

/// Circular gold-ring icon container from the designs/ reference
/// screenshots: dark indigo disc, thin champagne-gold outer ring with a
/// fainter inner ring, and a cream glyph.
struct KitsuneSettingsIcon: View {
    let icon: String
    var size: CGFloat = 42

    var body: some View {
        ZStack {
            LunaLiquidGlassSurface(
                shape: Circle(),
                tint: Color(red: 0.11, green: 0.11, blue: 0.25).opacity(0.55), realGlass: true)
            // Outer gold ring = the glass surface's own lining.
            Circle()
                .strokeBorder(KitsuneVisualTheme.kitsune.border.opacity(0.35), lineWidth: 0.7)
                .padding(3)
            // Sparkle points on the ring, as in the reference artwork.
            ForEach(0..<4, id: \.self) { index in
                Circle()
                    .fill(KitsuneVisualTheme.kitsune.accent)
                    .frame(width: 2.2, height: 2.2)
                    .offset(
                        x: cos(Double(index) * .pi / 2 + .pi / 4) * Double(size) / 2,
                        y: sin(Double(index) * .pi / 2 + .pi / 4) * Double(size) / 2
                    )
            }
            Image(systemName: icon)
                .font(.system(size: size * 0.42, weight: .regular))
                .foregroundStyle(
                    LinearGradient(
                        colors: [
                            KitsuneVisualTheme.kitsune.primaryText,
                            KitsuneVisualTheme.kitsune.accent
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
        .frame(width: size, height: size)
        // Single small glow; two shadow passes per row icon cost scroll frames.
        .shadow(color: KitsuneVisualTheme.kitsune.accent.opacity(0.30), radius: 4)
    }
}

struct GlassSettingsRow<Trailing: View>: View {
    @ObservedObject private var theme = LunaTheme.shared
    @StateObject private var accentColorManager = AccentColorManager.shared
    let icon: String
    let iconColor: Color
    let title: String
    let trailing: Trailing

    init(
        icon: String,
        iconColor: Color = .white,
        title: String,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            settingsIcon

            Text(title)
                .font(rowTitleFont)
                .foregroundColor(isTvOS ? Color.primary : (theme.usesKitsuneTheme ? KitsuneVisualTheme.kitsune.primaryText : Color.white))

            Spacer()

            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, rowVerticalPadding)
        .contentShape(Rectangle())
    }

    private var iconSize: CGFloat {
        ExperimentalFeatureState.isEnabledAtLaunch ? 16 : 15
    }

    private var iconFrame: CGFloat {
        if theme.usesKitsuneTheme { return 42 }
        return ExperimentalFeatureState.isEnabledAtLaunch ? 36 : 32
    }

    @ViewBuilder
    private var settingsIcon: some View {
        if theme.usesKitsuneTheme {
            KitsuneSettingsIcon(icon: icon, size: iconFrame)
        } else if ExperimentalFeatureState.isEnabledAtLaunch {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: iconFrame, height: iconFrame)
                .background(
                    LunaLiquidGlassSurface(shape: Circle(), tint: Color.white.opacity(0.18), realGlass: true)
                )
        } else {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundColor(.white)
                .frame(width: iconFrame, height: iconFrame)
                .background(LunaLiquidGlassSurface(shape: RoundedRectangle(cornerRadius: 8, style: .continuous), tint: Color.white.opacity(0.10), realGlass: true))
        }
    }

    private var rowTitleFont: Font {
        theme.usesKitsuneTheme
            ? KitsuneVisualTheme.kitsune.itemTitleFont
            : (ExperimentalFeatureState.isEnabledAtLaunch ? .body.weight(.medium) : .body)
    }

    private var rowVerticalPadding: CGFloat {
        isTvOS ? 14 : (ExperimentalFeatureState.isEnabledAtLaunch ? 12 : 13)
    }
}

extension GlassSettingsRow where Trailing == AnyView {
    init(icon: String, iconColor: Color = .white, title: String) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
#if os(tvOS)
        self.trailing = AnyView(
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.secondary)
        )
#else
        self.trailing = AnyView(
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color.white.opacity(0.3))
        )
#endif
    }
}

struct GlassSection<Content: View>: View {
    @ObservedObject private var theme = LunaTheme.shared
    let header: String?
    let content: Content

    init(header: String? = nil, @ViewBuilder content: () -> Content) {
        self.header = header
        self.content = content()
    }

    var body: some View {
        if theme.usesKitsuneTheme {
            // Reference design: gold section label inside the glass card,
            // hairline divider under it, then the rows.
            GlassCardGroup {
                VStack(alignment: .leading, spacing: 0) {
                    if let header = header {
                        Text(header)
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: 17))
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                            .padding(.horizontal, 18)
                            .padding(.top, 16)
                            .padding(.bottom, 10)
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        KitsuneVisualTheme.kitsune.border.opacity(0.55),
                                        KitsuneVisualTheme.kitsune.border.opacity(0.15)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(height: 0.6)
                            .padding(.horizontal, 18)
                    }
                    content
                }
            }
            .padding(.horizontal, 14)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let header = header {
                    Text(header)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(LunaTheme.shared.sectionHeaderColor)
                        .padding(.horizontal, 18)
                }

                GlassCardGroup {
                    content
                }
                .padding(.horizontal, 14)
            }
        }
    }
}

struct GlassDivider: View {
    @ObservedObject private var theme = LunaTheme.shared

    var leadingInset: CGFloat = 68

    var body: some View {
        Rectangle()
            .fill(
                theme.usesKitsuneTheme
                    ? AnyShapeStyle(
                        LinearGradient(
                            colors: [
                                KitsuneVisualTheme.kitsune.border.opacity(0.50),
                                KitsuneVisualTheme.kitsune.border.opacity(0.12)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    : AnyShapeStyle(theme.separatorColor)
            )
            .frame(height: 0.6)
            .padding(.leading, leadingInset)
            .padding(.trailing, theme.usesKitsuneTheme ? 18 : 0)
    }
}

struct GlassRowIcon: View {
    @ObservedObject private var theme = LunaTheme.shared
    let icon: String
    var iconColor: Color = .white

    @ViewBuilder
    var body: some View {
        if theme.usesKitsuneTheme {
            KitsuneSettingsIcon(icon: icon)
        } else if ExperimentalFeatureState.isEnabledAtLaunch {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 36, height: 36)
                .background(
                    LunaLiquidGlassSurface(shape: Circle(), tint: Color.white.opacity(0.18), realGlass: true)
                )
        } else {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(iconColor)
                .frame(width: 32, height: 32)
                .background(LunaLiquidGlassSurface(shape: RoundedRectangle(cornerRadius: 8, style: .continuous), tint: Color.white.opacity(0.10), realGlass: true))
        }
    }
}

struct GlassDetailRow<Trailing: View>: View {
    let icon: String?
    let iconColor: Color
    let title: String
    let subtitle: String?
    let trailing: () -> Trailing

    init(
        icon: String? = nil,
        iconColor: Color = .white,
        title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.icon = icon
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                GlassRowIcon(icon: icon, iconColor: iconColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(LunaTheme.shared.usesKitsuneTheme ? KitsuneVisualTheme.kitsune.itemTitleFont : (ExperimentalFeatureState.isEnabledAtLaunch ? .body.weight(.medium) : .body))
                    .foregroundColor(isTvOS ? Color.primary : (LunaTheme.shared.usesKitsuneTheme ? KitsuneVisualTheme.kitsune.primaryText : Color.white))

                if let subtitle {
                    Text(subtitle)
                        .font(LunaTheme.shared.usesKitsuneTheme ? KitsuneVisualTheme.kitsune.descriptionFont : .caption)
                        .foregroundColor(isTvOS ? Color.secondary : (LunaTheme.shared.usesKitsuneTheme ? KitsuneVisualTheme.kitsune.secondaryText : Color.white.opacity(0.5)))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 12)

            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, isTvOS ? 14 : 12)
        .contentShape(Rectangle())
    }
}



struct GlassSectionFooter: View {
    @ObservedObject private var theme = LunaTheme.shared
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        if theme.usesKitsuneTheme && !isTvOS {
            // Readable over bright artwork: cream text on a translucent
            // dark glass backing with a thin gold border (footers were
            // washed-out grey directly on the background).
            Text(text)
                .font(.caption)
                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText.opacity(0.92))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(
                    LunaLiquidGlassSurface(
                        shape: RoundedRectangle(cornerRadius: 18, style: .continuous),
                        tint: Color(red: 0.06, green: 0.07, blue: 0.18).opacity(0.42), realGlass: true)
                )
        } else {
            Text(text)
                .font(isTvOS ? .system(size: 27) : .caption)
                .foregroundColor(.white.opacity(isTvOS ? 0.6 : 0.45))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.top, -2)
        }
    }
}

extension View {

    func glassCard(cornerRadius: CGFloat? = nil) -> some View {
        applyLiquidGlassBackground(cornerRadius: cornerRadius ?? LunaRadius.card, realGlass: true)
    }
}

struct LunaSectionHeader: View {
    let title: String
    var count: Int? = nil
    var showsChevron: Bool = false
    @ObservedObject private var theme = LunaTheme.shared

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                // Bookmarks / Collections headings use the Kitsune
                // serif, matching the page title above them.
                .font(theme.usesKitsuneTheme
                    ? KitsuneVisualTheme.kitsune.headingFont(size: 26)
                    : LunaType.sectionHeader)
                .foregroundStyle(theme.usesKitsuneTheme
                    ? LinearGradient(
                        colors: [
                            KitsuneVisualTheme.kitsune.primaryText,
                            KitsuneVisualTheme.kitsune.accent
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    : LinearGradient(colors: [.white, .white], startPoint: .top, endPoint: .bottom))
                .shadow(color: theme.usesKitsuneTheme ? Color.black.opacity(0.7) : .clear, radius: 4, x: 0, y: 1)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            if let count {
                Text("\(count)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.6))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(LunaLiquidGlassSurface(shape: Capsule(), tint: Color.white.opacity(0.08), realGlass: true))
            }

            Spacer(minLength: 0)

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white.opacity(0.4))
            }
        }
    }
}


struct LunaEmptyState: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 46, weight: .regular))
                .foregroundColor(.white.opacity(0.5))

            Text(title)
                .font(.system(size: isTvOS ? 34 : 19, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)

            Text(message)
                .font(.system(size: isTvOS ? 27 : 14))
                .foregroundColor(.white.opacity(0.6))
                .multilineTextAlignment(.center)

            if let actionTitle, let action {
#if os(tvOS)
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 29, weight: .semibold))
                }
                .padding(.top, 6)
#else
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(LunaLiquidGlassSurface(shape: Capsule(), tint: Color.white.opacity(0.08), realGlass: true))
                }
                .buttonStyle(.plain)
#endif
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.vertical, 28)
    }
}

#if os(tvOS)
struct TVGlassRowButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                LunaLiquidGlassSurface(
                    shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                    tint: Color.white.opacity(configuration.isPressed ? 0.10 : (isFocused ? 0.06 : 0.02)), realGlass: true)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(isFocused ? 0.45 : 0), lineWidth: 1.5)
            )
            .opacity(isEnabled ? 1 : 0.45)
            .focusEffectDisabled()
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
    }
}

struct TVMediaCardButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 20
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(isFocused ? 0.60 : 0), lineWidth: 2)
            )
            .shadow(color: .black.opacity(isFocused ? 0.24 : 0), radius: 12, x: 0, y: 6)
            .scaleEffect(isFocused && !reduceMotion && !configuration.isPressed ? 1.025 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .focusEffectDisabled()
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
    }
}

#endif
