//
//  AccentColorManager.swift
//  Sora
//
//  Created by Francesco on 20/08/25.
//

import SwiftUI

class AccentColorManager: ObservableObject {
    static let shared = AccentColorManager()

    static let defaultAccentColor = Color(red: 0.25, green: 0.12, blue: 0.45)

    /// Stored Classic accent. Published so Classic consumers re-render
    /// when the picker changes it.
    @Published var storedAccentColor: Color = AccentColorManager.defaultAccentColor

    /// Effective accent: the Kitsune palette accent under the Kitsune
    /// theme (accent customization is Classic-only and its picker is
    /// hidden there), otherwise the stored Classic accent. Every
    /// consumer reading this is therefore theme-gated centrally.
    var currentAccentColor: Color {
        get {
            LunaTheme.shared.usesKitsuneTheme
                ? KitsuneVisualTheme.kitsune.accent
                : storedAccentColor
        }
        set { storedAccentColor = newValue }
    }

    private init() {
        loadAccentColor()
    }

    func saveAccentColor(_ color: Color) {
        storedAccentColor = color

        do {
            let colorData = try PortableColorArchive.data(for: UIColor(color), requiringSecureCoding: true)
            ProfileSettingsStore.active.set(colorData, forKey: "accentColor")
        } catch {
            Logger.shared.log("Failed to save accent color", type: "Error")
        }
    }

    func reloadForActiveProfile() {
        loadAccentColor()
    }

    private func loadAccentColor() {
        guard let colorData = ProfileSettingsStore.active.data(forKey: "accentColor"), !colorData.isEmpty else {
            storedAccentColor = Self.defaultAccentColor
            return
        }

        do {
            if let uiColor = try PortableColorArchive.color(from: colorData) {
                storedAccentColor = Color(uiColor)
            }
        } catch {
            storedAccentColor = Self.defaultAccentColor
        }
    }
}
