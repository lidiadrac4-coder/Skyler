//
//  LiquidGlassBackground.swift
//  Luna
//
//  Created by Francesco on 02/11/25.
//

import SwiftUI

extension View {
    /// Liquid Glass for arbitrary shapes (toggle capsule, Browse card).
    /// iOS 26+ uses the real `glassEffect` with tint + interactivity;
    /// older systems get a material fill with a specular top highlight
    /// and a hairline rim, so the texture reads as glass either way.
    @ViewBuilder
    func lunaLiquidGlass<S: InsettableShape>(
        in shape: S,
        tint: Color,
        fallbackMaterial: Material = .ultraThinMaterial,
        interactive: Bool = true,
        showsLining: Bool = true,
        realGlass: Bool = false,
        fallbackSheen: Bool = true
    ) -> some View {
        // Scrolling surfaces (rows/cards, interactive == false) must
        // NOT each carry a live glassEffect/material blur: dozens of
        // backdrop-blur passes per frame was the main scroll-lag
        // cause. They get the same glass look from a translucent
        // gradient + specular sheen + rim (no blur pass), so the
        // backdrop still shows through. Only genuinely interactive
        // controls (toggles, buttons) use the real glassEffect.
        if interactive {
#if compiler(>=6.0)
            if #available(iOS 26.0, tvOS 26.0, macOS 26.0, *) {
                // The lining is part of the content the glass effect is
                // applied to (same shape, drawn before glassEffect),
                // NOT a separate overlay added afterwards: when the
                // interactive glass blubs/morphs under a finger, the
                // gold lining deforms with it and keeps surrounding
                // the glass. A post-glassEffect overlay stroke stays
                // at the resting frame while the glass moves.
                self
                    .overlay {
                        if showsLining {
                            shape.strokeBorder(Self.lunaGlassLining, lineWidth: 0.9)
                                .allowsHitTesting(false)
                        }
                    }
                    .glassEffect(.regular.tint(tint).interactive(), in: shape)
            } else {
                lunaLiquidGlassFallback(in: shape, tint: tint, fallbackMaterial: fallbackMaterial, showsLining: showsLining, fallbackSheen: fallbackSheen)
            }
#else
            lunaLiquidGlassFallback(in: shape, tint: tint, fallbackMaterial: fallbackMaterial, showsLining: showsLining, fallbackSheen: fallbackSheen)
#endif
        } else if realGlass {
            // Settings cards/rows: real liquid-glass texture (user:
            // the blur-free look read as flat, not glass). Only the
            // handful of visible List rows / section cards opt in, so
            // scroll cost stays bounded; everything else keeps the
            // blur-free texture below.
#if compiler(>=6.0)
            if #available(iOS 26.0, tvOS 26.0, macOS 26.0, *) {
                self
                    .overlay {
                        if showsLining {
                            shape.strokeBorder(Self.lunaGlassLining, lineWidth: 0.9)
                                .allowsHitTesting(false)
                        }
                    }
                    .glassEffect(.regular.tint(tint), in: shape)
            } else {
                lunaLiquidGlassFallback(in: shape, tint: tint, fallbackMaterial: fallbackMaterial, showsLining: showsLining, fallbackSheen: fallbackSheen)
            }
#else
            lunaLiquidGlassFallback(in: shape, tint: tint, fallbackMaterial: fallbackMaterial, showsLining: showsLining, fallbackSheen: fallbackSheen)
#endif
        } else {
            lunaGlassLook(in: shape, tint: tint, showsLining: showsLining)
        }
    }

    /// The single lining every glass surface carries: Pandora gold.
    /// Callers must not add a second stroke overlay on top of a glass
    /// surface — that was the double lining in Extra Source Settings.
    static var lunaGlassLining: LinearGradient {
        LinearGradient(
            colors: [
                KitsuneVisualTheme.kitsune.accent.opacity(0.85),
                KitsuneVisualTheme.kitsune.border.opacity(0.45),
                KitsuneVisualTheme.kitsune.accent.opacity(0.65)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func lunaLiquidGlassFallback<S: InsettableShape>(
        in shape: S,
        tint: Color,
        fallbackMaterial: Material,
        showsLining: Bool = true,
        fallbackSheen: Bool = true
    ) -> some View {
        self
            .background {
                shape
                    .fill(fallbackMaterial)
                    .overlay(shape.fill(tint))
                    .overlay {
                        // Specular sheen across the top half.
                        // Suppressed for stacked section rows
                        // (fallbackSheen: false): a sheen restarting
                        // at every row top is the visible banding
                        // that split one section card into slate
                        // stripes on deeper Settings pages.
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
                            shape.strokeBorder(Self.lunaGlassLining, lineWidth: 0.9)
                        }
                    }
            }
    }

    /// Blur-free glass texture for scrolling rows/cards: translucent
    /// tint gradient, specular top sheen and a hairline rim. Reads as
    /// liquid glass over the backdrop at a fraction of the cost of a
    /// per-row material/glassEffect backdrop pass.
    private func lunaGlassLook<S: InsettableShape>(in shape: S, tint: Color, showsLining: Bool = true) -> some View {
        self.background {
            shape
                .fill(LinearGradient(
                    colors: [tint, tint.opacity(0.72)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    // Diagonal specular streak + top highlight band +
                    // faint gold reflection along the bottom edge, so
                    // the blur-free texture still reads as liquid
                    // glass rather than a flat tint.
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
                    shape.fill(LinearGradient(
                        colors: [Color.clear,
                                 KitsuneVisualTheme.kitsune.accent.opacity(0.10)],
                        startPoint: .center, endPoint: .bottom))
                }
                .overlay {
                    if showsLining {
                        shape.strokeBorder(Self.lunaGlassLining, lineWidth: 0.9)
                    }
                }
        }
    }

    @ViewBuilder
    func applyLiquidGlassBackground(cornerRadius: CGFloat, fallbackFill: Color = Color.black.opacity(0.2), fallbackMaterial: Material = .ultraThinMaterial, glassTint: Color? = nil, realGlass: Bool = false) -> some View {
#if compiler(>=6.0)
        if #available(iOS 26.0, tvOS 26.0, macOS 26.0, *) {
            // One glass layer only: glassTint replaces the fill tint
            // instead of being overlaid as a second fill over the
            // whole surface (double layer + darkened content).
            self
                .lunaLiquidGlass(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), tint: glassTint ?? fallbackFill, fallbackMaterial: fallbackMaterial, interactive: false, realGlass: realGlass)
        } else {
            oldBackground(cornerRadius: cornerRadius, fallbackFill: fallbackFill, fallbackMaterial: fallbackMaterial)
        }
#else
        oldBackground(cornerRadius: cornerRadius, fallbackFill: fallbackFill, fallbackMaterial: fallbackMaterial)
#endif
    }

    @ViewBuilder
    private func oldBackground(cornerRadius: CGFloat, fallbackFill: Color, fallbackMaterial: Material) -> some View {
        // Texture only: same shape/tint as before, now real liquid
        // glass (material + specular sheen + rim) instead of a flat
        // gradient fill.
        self.lunaLiquidGlass(
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            tint: fallbackFill,
            fallbackMaterial: fallbackMaterial,
            interactive: false
        )
    }

    private func legacyBackground(cornerRadius: CGFloat, fallbackFill: Color, fallbackMaterial: Material) -> some View {
        self.lunaLiquidGlass(
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            tint: fallbackFill,
            fallbackMaterial: fallbackMaterial,
            interactive: false
        )
    }
}

/// A standalone liquid-glass surface for use as a card/row/button
/// background. Texture only: callers keep their existing shape, tint,
/// border overlays, padding and layout.
struct LunaLiquidGlassSurface<S: InsettableShape>: View {
    let shape: S
    var tint: Color
    /// The surface already carries its single (gold under Kitsune)
    /// lining; callers must not stroke it again.
    var showsLining: Bool = true
    var interactive: Bool = false
    /// Real glassEffect texture for settings cards/rows (bounded
    /// count on screen); default keeps the blur-free texture.
    var realGlass: Bool = false
    /// Pre-iOS 26 material fallback only: stacked section rows pass
    /// false so the fallback is one translucent material + tint with
    /// no per-row sheen banding. No effect on real glass.
    var fallbackSheen: Bool = true

    var body: some View {
        Color.clear
            .lunaLiquidGlass(in: shape, tint: tint, interactive: interactive, showsLining: showsLining, realGlass: realGlass, fallbackSheen: fallbackSheen)
    }
}

/// Settings text fields (Apple Account email/password, verification
/// code, …): Kitsune liquid-glass field — translucent indigo glass,
/// cream text, single gold lining. The system roundedBorder style
/// rendered as an opaque black box over the Kitsune backdrop
/// (screenshot 2026-12-29).
struct LunaLiquidGlassTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
            .tint(KitsuneVisualTheme.kitsune.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background {
                LunaLiquidGlassSurface(
                    shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                    tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                    realGlass: true
                )
            }
    }
}


/// Settings buttons: real interactive liquid glass (morphs under the
/// finger, gold lining inside the glass shape) instead of the flat
/// system bordered/borderedProminent fills, which read as opaque
/// grey/gold blocks over the Kitsune backdrop. Prominent = gold
/// tint; destructive role = red tint. Behaviour/layout of callers
/// unchanged; only the surface texture changes.
struct LunaLiquidGlassButtonStyle: ButtonStyle {
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        // Prominent must stay translucent Pandora glass with gold
        // text + gold lining, like LunaPandoraGlassButtonStyle:
        // gold tint at 0.50 rendered as flat beige/cream opaque
        // buttons (Sideloading Sign in / Create certificate,
        // repeat 2027-01-01 22:02).
        let tint: Color = destructive
            ? Color.red.opacity(0.32)
            : prominent
                ? Color(red: 0.10, green: 0.10, blue: 0.30).opacity(0.46)
                : Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38)
        // Prominent = cream text on 50%-opacity gold glass was
        // effectively invisible (SkyStream/Nuvio/Mangayomi "Done",
        // 2026-12-30): label and tint share hue and luminance, and
        // in a toolbar the gold bar tint compounded it. Prominent
        // labels are dark indigo on the gold glass, like a system
        // borderedProminent button; .tint pins the same colour so a
        // toolbar/bar tint cannot recolour the label back to gold.
        let foreground: Color = destructive
            ? Color.red.opacity(0.95)
            : prominent
                ? KitsuneVisualTheme.kitsune.accent
                : KitsuneVisualTheme.kitsune.primaryText
        return configuration.label
            // Toolbar Done buttons truncated to "D..." inside the
            // iOS 26 toolbar capsule (repeat, 2026-12-31).
            .lineLimit(1)
            .foregroundStyle(foreground)
            .tint(foreground)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background {
                LunaLiquidGlassSurface(
                    shape: Capsule(style: .continuous),
                    tint: tint,
                    interactive: true
                )
            }
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.32, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == LunaLiquidGlassButtonStyle {
    static var lunaLiquidGlass: LunaLiquidGlassButtonStyle { LunaLiquidGlassButtonStyle() }
    static var lunaLiquidGlassProminent: LunaLiquidGlassButtonStyle {
        LunaLiquidGlassButtonStyle(prominent: true)
    }
}
