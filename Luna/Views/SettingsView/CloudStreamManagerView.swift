import SwiftUI

/// CloudStream plugins: repository import and plugin
/// enable/disable. The engine is integrated in the app — no
/// bridge, no configuration. Supported plugins show
/// "Integrated"; unsupported plugins show "Not Supported Yet"
/// and contribute no streams. See
/// Luna/JSLoader/CloudStream/BRIDGE.md.
struct CloudStreamManagerView: View {
    @Environment(\.presentationMode) private var presentationMode
    @StateObject private var manager = CloudStreamManager.shared
    @StateObject private var profileManager = ProfileManager.shared

    @State private var repositoryURL = ""
    @State private var isImporting = false
    @State private var alertMessage: String?
    @State private var pendingRemoval: CloudStreamRepositoryRecord?

    private var canAdminister: Bool {
        profileManager.rosterStoreIsReadable && profileManager.activeProfile?.isKidsProfile == false
    }

    var body: some View {
        ProviderNavigationContainer {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LunaScrollingPageHeading("CloudStream Plugins")
                    addRepositorySection
                    if manager.repositories.isEmpty {
                        emptySection
                    } else {
                        ForEach(manager.repositories) { repository in
                            repositorySection(repository)
                        }
                    }
                }
                .padding(.vertical, 16)
            }
            .lunaHideScrollIndicators()
            .lunaSettingsStyle()
            .lunaPageTitle("CloudStream Plugins")
#if !os(tvOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .background(SettingsGradientBackground().ignoresSafeArea())
            .lunaDarkToolbar()
            .lunaSilverSettingsLining()
#if !os(tvOS)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { presentationMode.wrappedValue.dismiss() }
                        .buttonStyle(.lunaPandoraSilverGlassProminent)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .lunaHideSharedToolbarBackground()
            }
#endif
            .alert(
                "CloudStream",
                isPresented: Binding(
                    get: { alertMessage != nil },
                    set: { if !$0 { alertMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) { alertMessage = nil }
            } message: {
                Text(alertMessage ?? "")
            }
            .confirmationDialog(
                "Remove Repository?",
                isPresented: Binding(
                    get: { pendingRemoval != nil },
                    set: { if !$0 { pendingRemoval = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Remove Repository", role: .destructive) {
                    guard canAdminister, let repository = pendingRemoval else { return }
                    pendingRemoval = nil
                    manager.removeRepository(id: repository.id)
                }
                Button("Cancel", role: .cancel) { pendingRemoval = nil }
            }
            .onAppear {
                manager.load()
            }
        }
        .providerNavigationStyle()
    }

    private var addRepositorySection: some View {
        GlassSection(header: "Add Repository") {
            VStack(spacing: 0) {
                TextField("Repository URL", text: $repositoryURL)
                    .providerURLInput()
                    .providerUncapitalizedInput()
                    .autocorrectionDisabled()
                    .textFieldStyle(LunaPandoraGlassTextFieldStyle(lining: .gold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                GlassDivider(leadingInset: 18)

                Button {
                    importRepository()
                } label: {
                    GlassDetailRow(icon: "plus.circle.fill", iconColor: .green, title: "Import Repository") {
                        if isImporting {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.white.opacity(0.6))
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(
                    !canAdminister || isImporting
                        || repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
    }

    private var emptySection: some View {
        GlassSection {
            VStack(spacing: 10) {
                Image(systemName: "cloud.fill")
                    .font(.system(size: 30))
                    .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                Text("No Repositories")
                    .font(KitsuneVisualTheme.kitsune.headingFont(size: 19))
                    .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 26)
            .padding(.horizontal, 16)
        }
    }

    private func repositorySection(_ repository: CloudStreamRepositoryRecord) -> some View {
        let plugins = manager.plugins(inRepository: repository.id)
        return GlassSection(header: repository.name) {
            VStack(spacing: 0) {
                ForEach(Array(plugins.enumerated()), id: \.element.id) { index, plugin in
                    if index > 0 { GlassDivider(leadingInset: 18) }
                    pluginRow(plugin)
                }
                if !plugins.isEmpty { GlassDivider(leadingInset: 18) }
                Button(role: .destructive) {
                    guard canAdminister else { return }
                    pendingRemoval = repository
                } label: {
                    GlassDetailRow(icon: "trash", iconColor: .red, title: "Remove Repository") {
                        EmptyView()
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canAdminister)
            }
        }
    }

    private func pluginRow(_ plugin: CloudStreamPluginRecord) -> some View {
        GlassDetailRow(
            icon: "cloud.fill",
            iconColor: .cyan,
            title: plugin.displayName,
            subtitle: pluginSubtitle(plugin)
        ) {
            Toggle(
                "",
                isOn: Binding(
                    get: { plugin.isEnabled },
                    set: { manager.setPluginEnabled(id: plugin.id, enabled: $0) }
                )
            )
            .labelsHidden()
            .disabled(!canAdminister)
            .accessibilityLabel("Enable \(plugin.displayName)")
        }
    }

    private func pluginSubtitle(_ plugin: CloudStreamPluginRecord) -> String {
        var parts: [String] = []
        if plugin.version > 0 { parts.append("v\(plugin.version)") }
        if let language = plugin.language, !language.isEmpty { parts.append(language) }
        if let status = plugin.statusLabel { parts.append(status) }
        parts.append(manager.isSupported(plugin) ? "Integrated" : "Not Supported Yet")
        return parts.joined(separator: " · ")
    }

    private func importRepository() {
        let value = repositoryURL
        isImporting = true
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let count = try await manager.importRepository(urlString: value)
                repositoryURL = ""
                alertMessage = "Imported \(count) CloudStream plugins."
            } catch {
                alertMessage = error.localizedDescription
            }
        }
    }

}
