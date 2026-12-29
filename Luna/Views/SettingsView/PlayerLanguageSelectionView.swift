import SwiftUI

struct PlayerLanguageSelectionView: View {
    let title: String
    @Binding var selectedLanguage: String
    var allowedLanguageIDs: Set<String>? = nil
    var displayNameOverrides: [String: String] = [:]
    @Environment(\.dismiss) private var dismiss
    @StateObject private var accentColorManager = AccentColorManager.shared
    @StateObject private var profileManager = ProfileManager.shared
    @State private var searchText = ""
    @State private var visibleLanguages = MediaLanguageCatalog.languages
    @State private var selectionOwner: LanguageSelectionOwner?

    private var canSelect: Bool {
        profileManager.rosterStoreIsReadable && selectionOwner?.isCurrent == true
    }

    private var savedVariant: MediaLanguageCatalog.Entry? {
        guard let language = MediaLanguageCatalog.language(for: selectedLanguage),
              !MediaLanguageCatalog.languages.contains(where: { $0.id == language.id }) else { return nil }
        return language
    }

    private var displayedLanguages: [MediaLanguageCatalog.Entry] {
        guard let allowedLanguageIDs else { return visibleLanguages }
        return visibleLanguages.filter { allowedLanguageIDs.contains($0.id) }
    }

    private var selectedID: String? {
        MediaLanguageCatalog.canonicalID(for: selectedLanguage)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                LunaScrollingPageHeading(title)
                if let savedVariant, savedVariant.matches(query: searchText) {
                    GlassSection(header: "Saved Language Variant") {
                        languageButton(savedVariant)
                    }
                    GlassSectionFooter("Your saved variant stays selected until you choose another language.")
                        .padding(.horizontal, 14)
                }
                GlassSection(header: "Languages") {
                    LazyVStack(spacing: 0) {
                        ForEach(displayedLanguages) { language in
                            languageButton(language)
                            if language.id != displayedLanguages.last?.id {
                                GlassDivider(leadingInset: 18)
                            }
                        }
                    }
                }
                if displayedLanguages.isEmpty, savedVariant?.matches(query: searchText) != true {
                    Text("No matching languages")
                        .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                        .padding(.horizontal, 18)
                }
            }
            .padding(.vertical, 16)
        }
        .scrollContentBackground(.hidden)
        .searchable(text: $searchText, prompt: "Search languages or codes")
        .onChangeComp(of: searchText) { _, query in
            visibleLanguages = MediaLanguageCatalog.search(query: query)
        }
        .onAppear {
            if selectionOwner == nil { selectionOwner = LanguageSelectionOwner.capture() }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    guard canSelect else { return }
                    dismiss()
                }
                .disabled(!canSelect)
                .accessibilityIdentifier("player-language-done")
            }
            .lunaHideSharedToolbarBackground()
        }
        .lunaPageTitle(title)
        .lunaSettingsStyle()
        .foregroundStyle(LunaTheme.shared.usesKitsuneTheme ? KitsuneVisualTheme.kitsune.primaryText : Color.white)
        .preferredColorScheme(.dark)
        .tint(accentColorManager.currentAccentColor)
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
    }

    private func languageButton(_ language: MediaLanguageCatalog.Entry) -> some View {
        let isSelected = selectedID == language.id
        return Button {
            guard canSelect else { return }
            selectedLanguage = language.id
        } label: {
            LanguageCatalogRow(
                language: language,
                isSelected: isSelected,
                accent: accentColorManager.currentAccentColor,
                displayName: displayNameOverrides[language.id]
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canSelect)
        .accessibilityIdentifier("player-language-option-\(language.id)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }
}

struct StreamLanguageSelectionView: View {
    let title: String
    @Binding var selectedLanguages: [String]
    var conflictingLanguages: [String] = []
    var isAdministrable: Bool = true
    @Environment(\.dismiss) private var dismiss
    @StateObject private var accentColorManager = AccentColorManager.shared
    @StateObject private var profileManager = ProfileManager.shared
    @State private var searchText = ""
    @State private var visibleLanguages = MediaLanguageCatalog.languages
    @State private var selectionOwner: LanguageSelectionOwner?

    private let maximumSelectionCount = 20

    private var canSelect: Bool {
        isAdministrable && profileManager.rosterStoreIsReadable && selectionOwner?.isCurrent == true
    }

    private var selectedIDs: Set<String> {
        Set(selectedLanguages.compactMap { MediaLanguageCatalog.filterCanonicalID(for: $0) })
    }

    private var needsReview: [String] {
        selectedLanguages.filter {
            MediaLanguageCatalog.filterCanonicalID(for: $0) == nil && audioTag(for: $0) == nil
        }
    }

    private var savedVariants: [MediaLanguageCatalog.Entry] {
        var seen = Set<String>()
        return selectedLanguages.compactMap { value in
            guard let language = MediaLanguageCatalog.filterLanguage(for: value),
                  !MediaLanguageCatalog.languages.contains(where: { $0.id == language.id }),
                  language.matches(query: searchText),
                  seen.insert(language.id).inserted else { return nil }
            return language
        }
    }

    private var visibleAudioTags: [String] {
        ["Dual Audio", "Multi Audio"].filter {
            searchText.isEmpty || $0.localizedCaseInsensitiveContains(searchText)
        }
    }

    private func hasConflict(with languageID: String) -> Bool {
        conflictingLanguages.contains {
            MediaLanguageCatalog.filterCanonicalID(for: $0) == languageID
        }
    }

    var body: some View {
        // Same repeat fix as Extra Source Settings: no system List
        // (its opaque grouped background rendered black over the
        // Kitsune backdrop; per-section row modifiers never reached
        // the rows). ScrollView + GlassSections instead.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                LunaScrollingPageHeading(title)
                if !needsReview.isEmpty {
                    GlassSection(header: "Needs Review") {
                        VStack(spacing: 0) {
                            ForEach(needsReview, id: \.self) { value in
                                Button {
                                    guard canSelect else { return }
                                    selectedLanguages.removeAll { $0 == value }
                                } label: {
                                    HStack {
                                        Text(value)
                                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                                        Spacer()
                                        Image(systemName: "minus.circle")
                                            .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!canSelect)
                                .accessibilityLabel("Remove saved language rule \(value)")
                                .padding(.horizontal, 18)
                                .padding(.vertical, 14)
                                if value != needsReview.last {
                                    GlassDivider(leadingInset: 18)
                                }
                            }
                        }
                    }
                    GlassSectionFooter("These saved rules are not recognized languages. They stay active until you remove them.")
                        .padding(.horizontal, 14)
                }

                if !savedVariants.isEmpty {
                    GlassSection(header: "Saved Language Variants") {
                        VStack(spacing: 0) {
                            ForEach(savedVariants) { language in
                                Button {
                                    toggleLanguage(language)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        LanguageCatalogRow(
                                            language: language,
                                            isSelected: true,
                                            accent: accentColorManager.currentAccentColor
                                        )
                                        if hasConflict(with: language.id) {
                                            Text("Excluded languages take priority")
                                                .font(.caption)
                                                .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!canSelect)
                                .accessibilityIdentifier("stream-language-option-\(language.id)")
                                .padding(.horizontal, 18)
                                .padding(.vertical, 14)
                                if language.id != savedVariants.last?.id {
                                    GlassDivider(leadingInset: 18)
                                }
                            }
                        }
                    }
                    GlassSectionFooter("Select a saved variant to remove it.")
                        .padding(.horizontal, 14)
                }

                GlassSection(header: "Languages") {
                    LazyVStack(spacing: 0) {
                        ForEach(visibleLanguages) { language in
                            let isSelected = selectedIDs.contains(language.id)
                            Button {
                                toggleLanguage(language)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    LanguageCatalogRow(
                                        language: language,
                                        isSelected: isSelected,
                                        accent: accentColorManager.currentAccentColor
                                    )
                                    if hasConflict(with: language.id) {
                                        Text("Excluded languages take priority")
                                            .font(.caption)
                                            .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!canSelect || (!isSelected && selectedLanguages.count >= maximumSelectionCount))
                            .accessibilityIdentifier("stream-language-option-\(language.id)")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                            if language.id != visibleLanguages.last?.id {
                                GlassDivider(leadingInset: 18)
                            }
                        }
                    }
                }
                GlassSectionFooter("\(selectedLanguages.count) of \(maximumSelectionCount) rules selected. Changes save immediately.")
                    .padding(.horizontal, 14)

                if visibleLanguages.isEmpty,
                   !savedVariants.contains(where: { $0.matches(query: searchText) }),
                   visibleAudioTags.isEmpty {
                    Text("No matching languages")
                        .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                        .padding(.horizontal, 18)
                }

                if !visibleAudioTags.isEmpty {
                    GlassSection(header: "Audio Tags") {
                        VStack(spacing: 0) {
                            ForEach(visibleAudioTags, id: \.self) { tag in
                                let isSelected = selectedLanguages.contains { audioTag(for: $0) == tag }
                                Button {
                                    toggleAudioTag(tag)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(tag)
                                                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                                            Spacer()
                                            if isSelected {
                                                Image(systemName: "checkmark")
                                                    .foregroundColor(accentColorManager.currentAccentColor)
                                            }
                                        }
                                        if conflictingLanguages.contains(where: { audioTag(for: $0) == tag }) {
                                            Text("Excluded audio tags take priority")
                                                .font(.caption)
                                                .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!canSelect || (!isSelected && selectedLanguages.count >= maximumSelectionCount))
                                .accessibilityIdentifier(tag == "Dual Audio" ? "stream-language-tag-dual" : "stream-language-tag-multi")
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                                .padding(.horizontal, 18)
                                .padding(.vertical, 14)
                                if tag != visibleAudioTags.last {
                                    GlassDivider(leadingInset: 18)
                                }
                            }
                        }
                    }
                    GlassSectionFooter("Dual and Multi Audio describe multiple tracks without identifying their languages.")
                        .padding(.horizontal, 14)
                }
            }
            .padding(.vertical, 16)
        }
        .scrollContentBackground(.hidden)
        .searchable(text: $searchText, prompt: "Search languages or codes")
        .onChangeComp(of: searchText) { _, query in
            visibleLanguages = MediaLanguageCatalog.search(query: query)
        }
        .onAppear {
            if selectionOwner == nil { selectionOwner = LanguageSelectionOwner.capture() }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    guard canSelect else { return }
                    dismiss()
                }
                .disabled(!canSelect)
                .accessibilityIdentifier("stream-language-done")
            }
            .lunaHideSharedToolbarBackground()
        }
        .lunaPageTitle(title)
        .lunaSettingsStyle()
        .foregroundStyle(LunaTheme.shared.usesKitsuneTheme ? KitsuneVisualTheme.kitsune.primaryText : Color.white)
        .preferredColorScheme(.dark)
        .tint(accentColorManager.currentAccentColor)
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
    }

    private func toggleLanguage(_ language: MediaLanguageCatalog.Entry) {
        guard canSelect else { return }
        if selectedIDs.contains(language.id) {
            selectedLanguages.removeAll { MediaLanguageCatalog.filterCanonicalID(for: $0) == language.id }
        } else if selectedLanguages.count < maximumSelectionCount {
            selectedLanguages.append(language.filterValue)
        }
    }

    private func toggleAudioTag(_ tag: String) {
        guard canSelect else { return }
        if selectedLanguages.contains(where: { audioTag(for: $0) == tag }) {
            selectedLanguages.removeAll { audioTag(for: $0) == tag }
        } else if selectedLanguages.count < maximumSelectionCount {
            selectedLanguages.append(tag)
        }
    }

    private func audioTag(for value: String) -> String? {
        switch AutoModeStreamSelection.normalizedStremioLanguageName(value) {
        case "Dual Audio": return "Dual Audio"
        case "Multi Audio": return "Multi Audio"
        default: return nil
        }
    }
}

private struct LanguageCatalogRow: View {
    let language: MediaLanguageCatalog.Entry
    let isSelected: Bool
    let accent: Color
    var displayName: String? = nil

    var body: some View {
        let resolvedName = displayName ?? language.name
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(resolvedName)
                    .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                Text(language.nativeName == resolvedName
                     ? language.id.uppercased()
                     : "\(language.nativeName) · \(language.id.uppercased())")
                    .font(.caption)
                    .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
            }
            Spacer()
            if isSelected {
                Image(systemName: "checkmark")
                    .foregroundColor(accent)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct LanguageSelectionOwner {
    let profileID: UUID
    let serviceGeneration: Int

    static func capture() -> Self {
        Self(
            profileID: ProfileManager.shared.activeProfileID,
            serviceGeneration: ServiceStoreScope.generation
        )
    }

    var isCurrent: Bool {
        ProfileManager.shared.activeProfileID == profileID
            && ServiceStoreScope.isCurrent(serviceGeneration)
    }
}

#Preview {
    NavigationView {
        PlayerLanguageSelectionView(
            title: "Default Subtitle Language",
            selectedLanguage: .constant("eng")
        )
    }
}
