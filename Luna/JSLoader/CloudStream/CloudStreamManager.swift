import Foundation

/// CloudStream repository/plugin management plus the integrated
/// engine client. No bridge and no user configuration: enabling
/// a supported plugin is the only step. See
/// CloudStreamModels.swift / CloudStreamEngine.swift.
@MainActor
final class CloudStreamManager: ObservableObject {
    static let shared = CloudStreamManager()

    @Published private(set) var repositories: [CloudStreamRepositoryRecord] = []
    @Published private(set) var plugins: [CloudStreamPluginRecord] = []
    @Published private(set) var isLoaded = false

    private let stateKey = "cloudStreamState.v1"
    private var defaults: UserDefaults { ProfileSettingsStore.services }

    private init() {}

    var enabledPlugins: [CloudStreamPluginRecord] {
        plugins.filter(\.isEnabled)
    }

    func isSupported(_ plugin: CloudStreamPluginRecord) -> Bool {
        CloudStreamEngine.isSupported(plugin)
    }

    var supportedEnabledPlugins: [CloudStreamPluginRecord] {
        enabledPlugins.filter { isSupported($0) }
    }

    /// Streams/subtitles are fetched by the integrated engine;
    /// no configuration exists or is needed.
    var canFetchStreams: Bool { !supportedEnabledPlugins.isEmpty }

    func load() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let data = defaults.data(forKey: stateKey),
              let decoded = try? JSONDecoder().decode(CloudStreamPersistedState.self, from: data) else {
            return
        }
        repositories = decoded.repositories
        plugins = decoded.plugins
    }

    private func persist() {
        let state = CloudStreamPersistedState(
            repositories: repositories,
            plugins: plugins
        )
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: stateKey)
        }
    }

    // MARK: - Repositories

    /// Accepts a repo.json URL, a plugins.json URL, or a
    /// cloudstreamrepo:// link. Returns the number of plugins imported.
    @discardableResult
    func importRepository(urlString rawValue: String) async throws -> Int {
        load()
        guard let repositoryURL = Self.normalizedRepositoryURL(rawValue) else {
            throw CloudStreamError.invalidRepositoryURL
        }
        let (name, entries) = try await Self.fetchRepository(at: repositoryURL)
        guard !entries.isEmpty else { throw CloudStreamError.noPluginsFound }

        let repositoryID = repositoryURL.absoluteString
        let record = CloudStreamRepositoryRecord(
            id: repositoryID,
            name: name ?? repositoryURL.host ?? "CloudStream Repository",
            urlString: repositoryID,
            addedAt: repositories.first(where: { $0.id == repositoryID })?.addedAt ?? Date()
        )
        if let index = repositories.firstIndex(where: { $0.id == repositoryID }) {
            repositories[index] = record
        } else {
            repositories.append(record)
        }

        let previouslyEnabled = Set(plugins.filter(\.isEnabled).map(\.id))
        plugins.removeAll { $0.repositoryURLString == repositoryID }
        for entry in entries {
            guard let internalName = entry.internalName?.trimmingCharacters(in: .whitespaces),
                  !internalName.isEmpty else { continue }
            let id = "\(repositoryID)|\(internalName)"
            plugins.append(CloudStreamPluginRecord(
                id: id,
                internalName: internalName,
                name: entry.name ?? internalName,
                version: entry.version ?? 0,
                pluginURLString: entry.url ?? "",
                language: entry.language,
                status: entry.status,
                tvTypes: entry.tvTypes ?? [],
                repositoryURLString: repositoryID,
                isEnabled: previouslyEnabled.contains(id)
            ))
        }
        plugins.sort {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
        persist()
        Logger.shared.log(
            "CloudStream repository imported host=\(repositoryURL.host ?? "nil") plugins=\(entries.count)",
            type: "Plugin"
        )
        return entries.count
    }

    func removeRepository(id: String) {
        repositories.removeAll { $0.id == id }
        plugins.removeAll { $0.repositoryURLString == id }
        persist()
    }

    func setPluginEnabled(id: String, enabled: Bool) {
        guard let index = plugins.firstIndex(where: { $0.id == id }) else { return }
        plugins[index].isEnabled = enabled
        persist()
    }

    func plugins(inRepository id: String) -> [CloudStreamPluginRecord] {
        plugins.filter { $0.repositoryURLString == id }
    }

    static func normalizedRepositoryURL(_ rawValue: String) -> URL? {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.lowercased().hasPrefix("cloudstreamrepo://") {
            value = "https://" + String(value.dropFirst("cloudstreamrepo://".count))
        } else if !value.contains("://") {
            value = "https://" + value
        }
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    private static func fetchRepository(
        at url: URL
    ) async throws -> (name: String?, entries: [CloudStreamPluginManifestEntry]) {
        let data = try await fetchData(url)
        // plugins.json is a bare array; repo.json is an object pointing at
        // one or more plugin lists.
        if let entries = try? JSONDecoder().decode([CloudStreamPluginManifestEntry].self, from: data) {
            return (nil, entries)
        }
        guard let manifest = try? JSONDecoder().decode(CloudStreamRepoManifest.self, from: data),
              let pluginLists = manifest.pluginLists,
              !pluginLists.isEmpty else {
            throw CloudStreamError.noPluginsFound
        }
        var entries: [CloudStreamPluginManifestEntry] = []
        for listValue in pluginLists {
            guard let listURL = URL(string: listValue, relativeTo: url)?.absoluteURL else { continue }
            let listData = try await fetchData(listURL)
            if let decoded = try? JSONDecoder().decode([CloudStreamPluginManifestEntry].self, from: listData) {
                entries.append(contentsOf: decoded)
            }
        }
        return (manifest.name, entries)
    }

    private static func fetchData(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw CloudStreamError.repositoryFetchFailed("HTTP \(http.statusCode).")
            }
            return data
        } catch let error as CloudStreamError {
            throw error
        } catch {
            throw CloudStreamError.repositoryFetchFailed(error.localizedDescription)
        }
    }

    // MARK: - Integrated engine

    func fetchStreams(
        plugin: CloudStreamPluginRecord,
        title: String,
        year: Int?,
        tmdbId: Int?,
        imdbId: String?,
        isMovie: Bool,
        season: Int?,
        episode: Int?
    ) async throws -> [CloudStreamStream] {
        await CloudStreamEngine.fetchStreams(
            plugin: plugin, title: title, year: year, tmdbId: tmdbId,
            imdbId: imdbId, isMovie: isMovie, season: season, episode: episode
        )
    }

    func fetchSubtitles(
        plugin: CloudStreamPluginRecord,
        title: String,
        year: Int?,
        tmdbId: Int?,
        imdbId: String?,
        isMovie: Bool,
        season: Int?,
        episode: Int?
    ) async throws -> [CloudStreamSubtitle] {
        await CloudStreamEngine.fetchSubtitles(
            tmdbId: tmdbId, imdbId: imdbId, isMovie: isMovie,
            season: season, episode: episode
        )
    }

    static func isPlayableHTTPURL(_ value: String) -> Bool {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        return url.host?.isEmpty == false
    }
}
