//
//  ServiceSettingsView.swift
//  Sora
//
//  Created by Francesco on 15/08/25.
//

import SwiftUI
import Kingfisher

struct ServiceSettingsView: View {
    let service: Service
    @ObservedObject var serviceManager: ServiceManager
    @Environment(\.dismiss) private var dismiss

    @State private var settings: [ServiceSetting] = []
    @State private var editedSettings: [String: String] = [:]
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var showSuccessAlert = false
    @State private var showErrorAlert = false
    @State private var errorMessage = ""

    var body: some View {
        ProviderNavigationContainer {
            Group {
                if isLoading {
                    VStack(spacing: 0) {
                        LunaScrollingPageHeading("\(service.metadata.sourceName)")
                        loadingView
                    }
                } else if settings.isEmpty {
                    VStack(spacing: 0) {
                        LunaScrollingPageHeading("\(service.metadata.sourceName)")
                        emptyStateView
                    }
                } else {
                    settingsList
                }
            }
            .lunaPageTitle("\(service.metadata.sourceName)")
            .lunaSettingsStyle()
            .lunaSilverSettingsLining()
#if os(tvOS)
            .lunaDarkToolbar()
#endif
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
#if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                    .buttonStyle(.lunaPandoraSilverGlass)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .lunaHideSharedToolbarBackground()

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveSettings()
                    }
                    .buttonStyle(.lunaPandoraSilverGlassProminent)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(isSaving || !hasChanges)
                }
                .lunaHideSharedToolbarBackground()
            }
#endif
        }
        .providerNavigationStyle()
        .task {
            loadSettings()
        }
        .alert("Settings Saved", isPresented: $showSuccessAlert) {
            Button("OK") {
                dismiss()
            }
        } message: {
            Text("The service settings have been updated successfully.")
        }
        .alert("Error", isPresented: $showErrorAlert) {
            Button("OK") { }
        } message: {
            Text(errorMessage)
        }
    }

    @ViewBuilder
    private var loadingView: some View {
        VStack {
            LunaLoadingIndicator()
                .scaleEffect(1.5)
            Text("Loading settings...")
                .font(.caption)
                .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                .padding(.top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var emptyStateView: some View {
        VStack(spacing: 20) {
            Image(systemName: "gear.badge.xmark")
                .font(.system(size: 60))
                .foregroundColor(KitsuneVisualTheme.kitsune.accent)

            Text("No Settings Available")
                .font(KitsuneVisualTheme.kitsune.headingFont(size: 22))
                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)

#if os(tvOS)

            Button {
                dismiss()
            } label: {
                Label("Close", systemImage: "xmark.circle")
            }
            .buttonStyle(.lunaPandoraSilverGlassProminent)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("tv.serviceSettings.close")
#endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var settingsList: some View {
        // Anime Filters construction: one GlassSection surface
        // per subject, gold lining surrounding the whole section.
        LunaSettingsGlassPage {
            LunaScrollingPageHeading("\(service.metadata.sourceName)")

            GlassSection {
                serviceHeaderView
                    .lunaSettingsGlassRow()
            }

            GlassSection(header: "Configuration") {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(settings.enumerated()), id: \.element.key) { index, setting in
                        if index > 0 { GlassDivider(leadingInset: 18) }
                        SettingRow(
                            setting: setting,
                            value: Binding(
                                get: { editedSettings[setting.key] ?? setting.value },
                                set: { editedSettings[setting.key] = $0 }
                            )
                        )
                        .lunaSettingsGlassRow()
                    }
                }
            }

#if os(tvOS)
            GlassSection {
                VStack(alignment: .leading, spacing: 0) {
                    Button {
                        saveSettings()
                    } label: {
                        Label("Save", systemImage: "checkmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.lunaPandoraSilverGlassProminent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .disabled(isSaving || !hasChanges)
                    .accessibilityIdentifier("tv.serviceSettings.save")

                    GlassDivider(leadingInset: 18)

                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Label("Cancel", systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.lunaPandoraSilverGlass)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .accessibilityIdentifier("tv.serviceSettings.cancel")
                }
            }
#endif
        }
        .lunaHideScrollIndicators()
    }

    @ViewBuilder
    private var serviceHeaderView: some View {
        HStack(spacing: 16) {
            PinnedProviderImage(URL(string: service.metadata.iconUrl)) {
                LunaPandoraGlassSurface(
                    shape: RoundedRectangle(cornerRadius: 12, style: .continuous),
                    tint: Color(red: 0.11, green: 0.11, blue: 0.25).opacity(0.55),
                    realGlass: true
                )
                    .overlay(
                        Image(systemName: "app.dashed")
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                    )
            }
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 4) {
                Text(service.metadata.sourceName)
                    .font(KitsuneVisualTheme.kitsune.headingFont(size: 22))
                    .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)

                // Version only: no author/language description.
                Text("v\(service.metadata.version)")
                    .font(.caption)
                    .foregroundStyle(KitsuneVisualTheme.kitsune.secondaryText)
            }

            Spacer()
        }
        .padding(.vertical, 8)
    }

    private var hasChanges: Bool {
        for setting in settings {
            if editedSettings[setting.key] != setting.value {
                return true
            }
        }
        return false
    }

    private func loadSettings() {
        settings = serviceManager.getServiceSettings(service)
        isLoading = false

        for setting in settings {
            editedSettings[setting.key] = setting.value
        }
    }

    private func saveSettings() {
        isSaving = true

        let updatedSettings = settings.map { setting in
            ServiceSetting(
                key: setting.key,
                value: editedSettings[setting.key] ?? setting.value,
                type: setting.type,
                comment: setting.comment,
                options: setting.options
            )
        }

        if serviceManager.updateServiceSettings(service, settings: updatedSettings) {
            showSuccessAlert = true
        } else {
            errorMessage = "Failed to save settings. Please try again."
            showErrorAlert = true
        }

        isSaving = false
    }
}

struct SettingRow: View {
    let setting: ServiceSetting
    @Binding var value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(setting.key)
                .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)

            settingInputView
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var settingInputView: some View {
        switch setting.type {
        case .bool:
            HStack {
                Text(setting.key)
                    .font(.body)

                Spacer()

                Toggle("", isOn: Binding(
                    get: { value.lowercased() == "true" },
                    set: { value = $0 ? "true" : "false" }
                ))
                .labelsHidden()
#if os(tvOS)
                .accessibilityLabel(setting.key)
#endif
            }

        case .int:
            TextField("Enter number", text: Binding(
                get: { value },
                set: { newValue in
                    let filtered = newValue.filter { "0123456789-".contains($0) }
                    value = filtered
                }
            ))
            .textFieldStyle(modernTextFieldStyle)
#if os(iOS)
            .keyboardType(.numberPad)
#endif

        case .float:
            TextField("Enter decimal number", text: Binding(
                get: { value },
                set: { newValue in
                    let filtered = newValue.filter { "0123456789.,-".contains($0) }
                    value = filtered
                }
            ))
            .textFieldStyle(modernTextFieldStyle)
#if os(iOS)
            .keyboardType(.decimalPad)
#endif

        case .string:
            if let options = setting.options, !options.isEmpty {
                Menu {
                    ForEach(options, id: \.self) { opt in
                        Button {
                            value = opt
                        } label: {
                            HStack {
                                Text(opt)
                                Spacer()
                                if value == opt {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(value.isEmpty ? "Select" : value)
                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
#if !os(tvOS)
                    .background(
                        LunaPandoraGlassSurface(
                            shape: RoundedRectangle(cornerRadius: 10, style: .continuous),
                            tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.30),
                            interactive: true
                        )
                    )
#endif
                }
            } else {
#if os(tvOS)
                if setting.isSensitive {
                    SecureField("Enter secure value", text: $value)
                        .textFieldStyle(modernTextFieldStyle)
                        .privacySensitive()
                } else {
                    TextField("Enter text", text: $value)
                        .textFieldStyle(modernTextFieldStyle)
                }
#else
                TextField("Enter text", text: $value)
                    .textFieldStyle(modernTextFieldStyle)
#endif
            }
        }
    }

    private var modernTextFieldStyle: some TextFieldStyle {
        ModernTextFieldStyle()
    }
}

struct ModernTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        // Same real liquid-glass field as the rest of Settings.
        configuration
            .foregroundStyle(KitsuneVisualTheme.kitsune.primaryText)
            .tint(KitsuneVisualTheme.kitsune.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background {
                LunaPandoraGlassSurface(
                    shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                    tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                    realGlass: true
                )
            }
    }
}
