import SwiftUI

struct MangayomiMediaSettingsView: View {
    @ObservedObject private var manager = MangayomiMediaManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var repositoryURL = ""
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        NavigationView {
            List {
                LunaScrollingPageHeading("Mangayomi Media")
                    .lunaSettingsHeadingRow()
                if !manager.storeIsReadable {
                    Section {
                        Text("Saved Mangayomi settings could not be read. They have been preserved.")
                            .foregroundColor(.orange)
                    }
                    .lunaSettingsCardRow()
                }
                Section {
                    TextField("Anime repository URL", text: $repositoryURL)
                        .lunaSettingsCardRow(position: .first)
                        .accessibilityIdentifier("mangayomi.repositoryURL")
                    Button(busy ? "Loading…" : "Add Repository") {
                        run { try await manager.addRepository(repositoryURL); repositoryURL = "" }
                    }
                    .buttonStyle(.lunaPandoraSilverGlassProminent)
                    .fixedSize(horizontal: true, vertical: false)
                    .lunaSettingsCardRow(position: .last)
                    .disabled(busy || repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("mangayomi.addRepository")
                }
                .lunaSettingsCardRow()
                Section(header: LunaSettingsSectionHeader("Repositories")) {
                    ForEach(manager.state.repositories) { repository in
                        NavigationLink {
                            MangayomiMediaRepositoryView(repositoryURL: repository.url)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(URL(string: repository.url)?.host ?? "Repository")
                                    .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                                    .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                                Text("\(repository.sources.count) anime sources")
                                    .font(.caption).foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                            }
                        }
                        .lunaSettingsCardRow(position: manager.state.repositories.count == 1 ? .single : repository.url == manager.state.repositories.first?.url ? .first : repository.url == manager.state.repositories.last?.url ? .last : .middle)
                    }
                    .onDelete { offsets in
                        let repositories = offsets.compactMap { manager.state.repositories.indices.contains($0) ? manager.state.repositories[$0] : nil }
                        for repository in repositories {
                            do { try manager.removeRepository(repository) } catch { failure = error.localizedDescription }
                        }
                    }
                }
                .lunaSettingsCardRow()
                Section(header: LunaSettingsSectionHeader("Installed Sources")) {
                    ForEach(manager.state.installed) { source in
                        NavigationLink {
                            MangayomiMediaSourceView(sourceID: source.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(source.name)
                                    .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                                    .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                                Text(manager.readySourceIDs.contains(source.id) ? (source.enabled ? "Enabled" : "Disabled") : "Code missing · repair required")
                                    .font(.caption).foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                            }
                        }
                        .lunaSettingsCardRow(position: manager.state.installed.count == 1 ? .single : source.id == manager.state.installed.first?.id ? .first : source.id == manager.state.installed.last?.id ? .last : .middle)
                    }
                }
                .lunaSettingsCardRow()
                if let failure {
                    Section { Text(failure).foregroundColor(.orange) }
                    .lunaSettingsCardRow()
                }
            }
            .lunaExperimentalSettingsRows()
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

    var body: some View {
        List {
            LunaScrollingPageHeading("Anime Sources")
                .lunaSettingsHeadingRow()
            Section {
                TextField("Search sources", text: $query)
                Picker("Language", selection: $language) {
                    Text("All languages").tag("all")
                    ForEach(Array(Set(sources.map(\.language))).filter { $0 != "all" }.sorted(), id: \.self) { value in
                        Text(Locale.current.localizedString(forLanguageCode: value) ?? value).tag(value)
                    }
                }
                Button("Refresh Repository") {
                    failure = nil
                    Task { @MainActor in
                        do { try await manager.addRepository(repositoryURL) } catch { failure = error.localizedDescription }
                    }
                }
                .buttonStyle(.lunaPandoraSilverGlass)
                .fixedSize(horizontal: true, vertical: false)
            }
            .lunaSettingsCardRow()
            Section {
                ForEach(sources.filter { source in
                    (language == "all" || source.language == language)
                        && (query.isEmpty || source.name.localizedCaseInsensitiveContains(query))
                }) { source in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(source.name)
                                    .font(KitsuneVisualTheme.kitsune.itemTitleFont)
                                    .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                            Text("\(source.language.uppercased()) · \(source.version)")
                                .font(.caption).foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
                        }
                        Spacer()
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
                }
            }
            .lunaSettingsCardRow()
            if let failure {
                Section { Text(failure).foregroundColor(.orange) }
                .lunaSettingsCardRow()
            }
        }
        .lunaExperimentalSettingsRows()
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
        List {
            LunaScrollingPageHeading(source?.name ?? "Source")
                .lunaSettingsHeadingRow()
            if let source {
                Section {
                    Toggle("Enabled", isOn: Binding(get: { self.source?.enabled ?? false }, set: { value in
                        do { try manager.setEnabled(value, id: sourceID) } catch { failure = error.localizedDescription }
                    }))
                    Button(busy ? "Repairing…" : "Update or Repair Source") {
                        busy = true
                        Task { @MainActor in
                            defer { busy = false }
                            do { try await manager.install(source); await loadPreferences() } catch { failure = error.localizedDescription }
                        }
                    }
                    .buttonStyle(.lunaPandoraSilverGlass)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(busy)
                }
                .lunaSettingsCardRow()
                if !schema.isEmpty {
                    Section(header: LunaSettingsSectionHeader("Source Preferences")) {
                        ForEach(schema.indices, id: \.self) { index in
                            preferenceRow(schema[index])
                        }
                    }
                    .lunaSettingsCardRow()
                }
                Section {
                    Button("Remove Source", role: .destructive) {
                        do { try manager.remove(id: sourceID); dismiss() } catch { failure = error.localizedDescription }
                    }
                }
                .lunaSettingsCardRow()
            }
            if let failure {
                Section { Text(failure).foregroundColor(.orange) }
                .lunaSettingsCardRow()
            }
        }
        .lunaExperimentalSettingsRows()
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
            } else if let setting = (row["switchPreferenceCompat"] ?? row["checkBoxPreference"]) as? [String: Any] {
                Toggle(setting["title"] as? String ?? key, isOn: Binding(
                    get: { manager.preferences(for: sourceID)[key] as? Bool ?? setting["value"] as? Bool ?? false },
                    set: { save($0, key: key) }
                ))
            } else if let setting = row["editTextPreference"] as? [String: Any] {
                SecureField(setting["title"] as? String ?? key, text: Binding(
                    get: { manager.preferences(for: sourceID)[key] as? String ?? setting["text"] as? String ?? setting["value"] as? String ?? "" },
                    set: { save($0, key: key) }
                ))
            } else if let setting = row["multiSelectListPreference"] as? [String: Any],
                      let values = setting["entryValues"] as? [String],
                      let labels = setting["entries"] as? [String], values.count == labels.count {
                Section(header: LunaSettingsSectionHeader(setting["title"] as? String ?? key)) {
                    ForEach(values.indices, id: \.self) { index in
                        Toggle(labels[index], isOn: Binding(
                            get: { selections(key: key, setting: setting).contains(values[index]) },
                            set: { selected in
                                var current = selections(key: key, setting: setting)
                                if selected { current.insert(values[index]) } else { current.remove(values[index]) }
                                save(current.sorted(), key: key)
                            }
                        ))
                    }
                }
                .lunaSettingsCardRow()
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
