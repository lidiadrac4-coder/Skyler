import SwiftUI

struct MangayomiMediaSettingsView: View {
    @ObservedObject private var manager = MangayomiMediaManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var repositoryURL = ""
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        NavigationView {
            // Anime Filters construction: ScrollView + one
            // GlassSection surface per subject, continuous gold
            // lining surrounding the whole section, serif gold
            // header inside the card, dividers inset 18, rows
            // 18/14. The List version drew glass/outline per row
            // (lunaSettingsCardRow), which did not land visually
            // as one gold-lined section (repeat 2027-01-02).
            LunaSettingsGlassPage {
                LunaScrollingPageHeading("Mangayomi Media")
                if !manager.storeIsReadable {
                    GlassSection {
                        Text("Saved Mangayomi settings could not be read. They have been preserved.")
                            .foregroundColor(.orange)
                            .lunaSettingsGlassRow()
                    }
                }
                GlassSection {
                    VStack(alignment: .leading, spacing: 0) {
                        TextField("Anime repository URL", text: $repositoryURL)
                            .lunaSettingsGlassRow()
                            .accessibilityIdentifier("mangayomi.repositoryURL")

                        GlassDivider(leadingInset: 18)

                        // Add spans the card width: dark indigo
                        // glass, gold text, gold lining, whole
                        // label visible (no fixedSize pill).
                        Button {
                            run { try await manager.addRepository(repositoryURL); repositoryURL = "" }
                        } label: {
                            Text(busy ? "Loading…" : "Add Repository")
                                .fixedSize(horizontal: true, vertical: false)
                                .layoutPriority(1)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaPandoraSilverGlassProminent)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .disabled(busy || repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("mangayomi.addRepository")
                    }
                }
                GlassSection(header: "Repositories") {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(manager.state.repositories.enumerated()), id: \.element.id) { index, repository in
                            if index > 0 { GlassDivider(leadingInset: 18) }
                            HStack(spacing: 12) {
                                NavigationLink {
                                    MangayomiMediaRepositoryView(repositoryURL: repository.url)
                                } label: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(URL(string: repository.url)?.host ?? "Repository")
                                                .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                                                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                                            Text("\(repository.sources.count) anime sources")
                                                .font(.caption).foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                                        }
                                        Spacer(minLength: 12)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(Color.white.opacity(0.3))
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                // Explicit delete replacing List
                                // onDelete, same remove path.
                                Button(role: .destructive) {
                                    do { try manager.removeRepository(repository) } catch { failure = error.localizedDescription }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 15, weight: .regular))
                                        .foregroundColor(Color.red.opacity(0.95))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Delete repository")
                            }
                            .lunaSettingsGlassRow()
                        }
                    }
                }
                GlassSection(header: "Installed Sources") {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(manager.state.installed.enumerated()), id: \.element.id) { index, source in
                            if index > 0 { GlassDivider(leadingInset: 18) }
                            NavigationLink {
                                MangayomiMediaSourceView(sourceID: source.id)
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(source.name)
                                            .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                                        Text(manager.readySourceIDs.contains(source.id) ? (source.enabled ? "Enabled" : "Disabled") : "Code missing · repair required")
                                            .font(.caption).foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                                    }
                                    Spacer(minLength: 12)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(Color.white.opacity(0.3))
                                }
                                .lunaSettingsGlassRow()
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if let failure {
                    GlassSection {
                        Text(failure)
                            .foregroundColor(.orange)
                            .lunaSettingsGlassRow()
                    }
                }
            }
            .lunaHideScrollIndicators()
            .lunaSettingsStyle()
            .lunaSilverSettingsLining()
            .lunaPageTitle("Mangayomi Media")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .buttonStyle(.lunaPandoraSilverGlassProminent)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .lunaHideSharedToolbarBackground()
            }
            .disabled(ProfileManager.shared.isKidsModeActive)
        }
        .preferredColorScheme(.dark)
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true
        failure = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await action() } catch { failure = error.localizedDescription }
        }
    }
}

private struct MangayomiMediaRepositoryView: View {
    let repositoryURL: String
    @ObservedObject private var manager = MangayomiMediaManager.shared
    @State private var query = ""
    @State private var language = "all"
    @State private var busy: UUID?
    @State private var failure: String?

    private var sources: [MangayomiMediaSource] {
        manager.state.repositories.first(where: { $0.url == repositoryURL })?.sources ?? []
    }

    private var filteredSources: [MangayomiMediaSource] {
        sources.filter { source in
            (language == "all" || source.language == language)
                && (query.isEmpty || source.name.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        LunaSettingsGlassPage {
            LunaScrollingPageHeading("Anime Sources")
            GlassSection {
                VStack(alignment: .leading, spacing: 0) {
                    TextField("Search sources", text: $query)
                        .lunaSettingsGlassRow()

                    GlassDivider(leadingInset: 18)

                    Picker("Language", selection: $language) {
                        Text("All languages").tag("all")
                        ForEach(Array(Set(sources.map(\.language))).filter { $0 != "all" }.sorted(), id: \.self) { value in
                            Text(Locale.current.localizedString(forLanguageCode: value) ?? value).tag(value)
                        }
                    }
                    .lunaSettingsGlassRow()

                    GlassDivider(leadingInset: 18)

                    Button {
                        failure = nil
                        Task { @MainActor in
                            do { try await manager.addRepository(repositoryURL) } catch { failure = error.localizedDescription }
                        }
                    } label: {
                        Text("Refresh Repository")
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.lunaPandoraSilverGlass)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                }
            }
            GlassSection {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(filteredSources.enumerated()), id: \.element.id) { index, source in
                        if index > 0 { GlassDivider(leadingInset: 18) }
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(source.name)
                                    .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                                    .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                                Text("\(source.language.uppercased()) · \(source.version)")
                                    .font(.caption).foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                            }
                            Spacer(minLength: 12)
                            if manager.state.installed.contains(where: { $0.id == source.id && $0.version == source.version && manager.readySourceIDs.contains($0.id) }) {
                                Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
                            } else {
                                Button(busy == source.id ? "Installing…" : "Install") {
                                    busy = source.id
                                    failure = nil
                                    Task { @MainActor in
                                        defer { busy = nil }
                                        do { try await manager.install(source) } catch { failure = error.localizedDescription }
                                    }
                                }
                                .buttonStyle(.lunaPandoraSilverGlass)
                                .fixedSize(horizontal: true, vertical: false)
                                .disabled(busy != nil)
                            }
                        }
                        .lunaSettingsGlassRow()
                    }
                }
            }
            if let failure {
                GlassSection {
                    Text(failure)
                        .foregroundColor(.orange)
                        .lunaSettingsGlassRow()
                }
            }
        }
        .lunaHideScrollIndicators()
        .lunaSettingsStyle()
        .lunaSilverSettingsLining()
        .lunaPageTitle("Anime Sources")
        .preferredColorScheme(.dark)
    }
}

struct MangayomiMediaSourceView: View {
    let sourceID: UUID
    @ObservedObject private var manager = MangayomiMediaManager.shared
    @State private var schema: [[String: Any]] = []
    @State private var failure: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    private var source: MangayomiMediaSource? { manager.state.installed.first { $0.id == sourceID } }

    var body: some View {
        LunaSettingsGlassPage {
            LunaScrollingPageHeading(source?.name ?? "Source")
            if let source {
                GlassSection {
                    VStack(alignment: .leading, spacing: 0) {
                        Toggle("Enabled", isOn: Binding(get: { self.source?.enabled ?? false }, set: { value in
                            do { try manager.setEnabled(value, id: sourceID) } catch { failure = error.localizedDescription }
                        }))
                        .lunaSettingsGlassRow()

                        GlassDivider(leadingInset: 18)

                        Button {
                            busy = true
                            Task { @MainActor in
                                defer { busy = false }
                                do { try await manager.install(source); await loadPreferences() } catch { failure = error.localizedDescription }
                            }
                        } label: {
                            Text(busy ? "Repairing…" : "Update or Repair Source")
                                .fixedSize(horizontal: true, vertical: false)
                                .layoutPriority(1)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.lunaPandoraSilverGlass)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .disabled(busy)
                    }
                }
                if !schema.isEmpty {
                    GlassSection(header: "Source Preferences") {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(schema.indices, id: \.self) { index in
                                if index > 0 { GlassDivider(leadingInset: 18) }
                                preferenceRow(schema[index])
                            }
                        }
                    }
                }
                GlassSection {
                    Button(role: .destructive) {
                        do { try manager.remove(id: sourceID); dismiss() } catch { failure = error.localizedDescription }
                    } label: {
                        Text("Remove Source")
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.lunaPandoraSilverGlass)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                }
            }
            if let failure {
                GlassSection {
                    Text(failure)
                        .foregroundColor(.orange)
                        .lunaSettingsGlassRow()
                }
            }
        }
        .lunaHideScrollIndicators()
        .lunaSettingsStyle()
        .lunaSilverSettingsLining()
        .lunaPageTitle(source?.name ?? "Source")
        .preferredColorScheme(.dark)
        .task(id: sourceID) { await loadPreferences() }
    }

    @ViewBuilder
    private func preferenceRow(_ row: [String: Any]) -> some View {
        if let key = row["key"] as? String {
            if let setting = row["listPreference"] as? [String: Any],
               let values = setting["entryValues"] as? [String],
               let labels = setting["entries"] as? [String], values.count == labels.count {
                let index = setting["valueIndex"] as? Int ?? 0
                Picker(setting["title"] as? String ?? key, selection: Binding(
                    get: { manager.preferences(for: sourceID)[key] as? String ?? (values.indices.contains(index) ? values[index] : "") },
                    set: { save($0, key: key) }
                )) {
                    ForEach(values.indices, id: \.self) { item in Text(labels[item]).tag(values[item]) }
                }
                .lunaSettingsGlassRow()
            } else if let setting = (row["switchPreferenceCompat"] ?? row["checkBoxPreference"]) as? [String: Any] {
                Toggle(setting["title"] as? String ?? key, isOn: Binding(
                    get: { manager.preferences(for: sourceID)[key] as? Bool ?? setting["value"] as? Bool ?? false },
                    set: { save($0, key: key) }
                ))
                .lunaSettingsGlassRow()
            } else if let setting = row["editTextPreference"] as? [String: Any] {
                SecureField(setting["title"] as? String ?? key, text: Binding(
                    get: { manager.preferences(for: sourceID)[key] as? String ?? setting["text"] as? String ?? setting["value"] as? String ?? "" },
                    set: { save($0, key: key) }
                ))
                .lunaSettingsGlassRow()
            } else if let setting = row["multiSelectListPreference"] as? [String: Any],
                      let values = setting["entryValues"] as? [String],
                      let labels = setting["entries"] as? [String], values.count == labels.count {
                VStack(alignment: .leading, spacing: 0) {
                    LunaSettingsGroupHeader(setting["title"] as? String ?? key)
                    ForEach(values.indices, id: \.self) { index in
                        if index > 0 { GlassDivider(leadingInset: 18) }
                        Toggle(labels[index], isOn: Binding(
                            get: { selections(key: key, setting: setting).contains(values[index]) },
                            set: { selected in
                                var current = selections(key: key, setting: setting)
                                if selected { current.insert(values[index]) } else { current.remove(values[index]) }
                                save(current.sorted(), key: key)
                            }
                        ))
                        .lunaSettingsGlassRow()
                    }
                }
            }
        }
    }

    private func selections(key: String, setting: [String: Any]) -> Set<String> {
        Set(manager.preferences(for: sourceID)[key] as? [String] ?? setting["values"] as? [String] ?? [])
    }

    private func save(_ value: Any, key: String) {
        do { try manager.setPreference(value, key: key, sourceID: sourceID) } catch { failure = error.localizedDescription }
    }

    private func loadPreferences() async {
        guard let source, manager.readySourceIDs.contains(source.id) else { return }
        do {
            let data = try await manager.execute(source: source, operation: "preferences", arguments: [:])
            schema = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        } catch { failure = error.localizedDescription }
    }
}
