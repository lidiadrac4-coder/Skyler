import Foundation
import Security

/// TMDB-S and MyDubList-S are Luna's own catalogues: their content is
/// always allowed and always trusted. No trust prompt, content-blocking
/// toggle, add-on catalogue switch, or second client-side eligibility
/// pass may block, filter out, or distrust what they return. User-chosen
/// Browse/Search filter preferences are still sent to the Workers, which
/// remain the single eligibility authority; everything they return is
/// shown as returned (deduplication only). Generic protections for other
/// sources are unchanged.
enum TrustedCataloguePolicy {
    static let names: Set<String> = ["tmdb-s", "mydublist-s", "tmdb s", "mydublist s"]
    static let hosts: Set<String> = [
        "tmdb-filter-s.lidiadrac4.workers.dev",
        "tmdb-proxy-s.lidiadrac4.workers.dev",
        "mydublist-eclipse.lidiadrac4.workers.dev"
    ]

    static func isTrusted(name: String?) -> Bool {
        guard let name else { return false }
        return names.contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func isTrusted(url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return hosts.contains(host)
    }

    static func isTrusted(urlString: String?) -> Bool {
        guard let urlString, let url = URL(string: urlString) else { return false }
        return isTrusted(url: url)
    }

    static func isTrusted(name: String?, urlString: String?) -> Bool {
        isTrusted(name: name) || isTrusted(urlString: urlString)
    }
}

/// Password gate for Luna's own TMDB-S / MyDubList-S catalogue Workers.
/// The user-entered password lives only in the Keychain (same generic-
/// password pattern as CloudSyncTokenStore); it is never hardcoded,
/// logged, or stored in UserDefaults. With no password stored the app
/// must not call those Workers at all, and a 401 from either Worker is
/// surfaced as the same locked state. Existing installs therefore stay
/// locked until the password is entered in Settings > Search & Privacy.
enum CataloguePasswordStore {
    static let headerField = "X-Luna-Catalogue-Pass"
    static let lockedWarning = "catalogue_locked"
    static let lockedMessage = "Catalogue locked. Enter the catalogue password in Settings > Search & Privacy to unlock TMDB-S and MyDubList-S."

    private static let service = "app.Eclipse.Soupy.catalogue"
    private static let account = "catalogue-password"

    static var password: String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static var hasPassword: Bool { password != nil }

    @discardableResult
    static func save(_ rawValue: String) -> Bool {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            clear()
            return true
        }
        guard let data = value.data(using: .utf8) else { return false }
        let updatedValues: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updatedValues as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        guard updateStatus == errSecItemNotFound else { return false }
        var attributes = baseQuery
        attributes.merge(updatedValues) { _, new in new }
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }

    /// Attaches the catalogue password header. Returns false when no
    /// password is stored, in which case the request must not be sent.
    @discardableResult
    static func authorize(_ request: inout URLRequest) -> Bool {
        guard let password else { return false }
        request.setValue(password, forHTTPHeaderField: headerField)
        return true
    }

    static func lockedError() -> NSError {
        NSError(
            domain: "Luna.CatalogueLocked",
            code: 401,
            userInfo: [NSLocalizedDescriptionKey: lockedMessage]
        )
    }

    static func isLockedError(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == "Luna.CatalogueLocked" && nsError.code == 401
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

struct LunaServerSearchResponse {
    let results: [TMDBSearchResult]
    let succeeded: Bool
    let isPartial: Bool
    let warnings: [String]
    let failedMediaTypes: [String]
}

struct LunaServerBrowseResponse {
    let results: [TMDBSearchResult]
    let hasMore: Bool
    let isPartial: Bool
    let warnings: [String]
}

/// Browse failures are thrown, never smuggled back through shared mutable
/// state: a superseded request must surface as CancellationError (which
/// the UI swallows), a locked catalogue as the locked message, and a
/// genuine network/server failure as a short retryable message. Raw
/// NSURLError text must never reach the user.
enum CatalogueBrowseError: LocalizedError {
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let message): return message
        }
    }
}

private struct MyDubListWorkerAnimeResponse: Decodable {
    let results: [TMDBSearchResult]
    let hasMore: Bool
    let providerPage: Int
    let providerOffset: Int
}

actor LunaServerCatalogService {
    static let shared = LunaServerCatalogService()

    // Retained only for non-catalogue metadata proxies (AniList, Fanart and TVMaze).
    static let providerBaseURL = URL(string: "https://catalogue-api-production-2d437ab5.up.railway.app")!
    private let baseURL = LunaServerCatalogService.providerBaseURL

    // Browse must always reach TMDB-S over the network. A cache-only URLSession
    // policy can surface NSURLErrorCannotLoadFromNetwork (-2000) when no cached
    // response exists, even while the Worker is healthy. Keep this transport
    // isolated from shared URLCache/session configuration.
    private static let tmdbBrowseSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 90
        // A sparse TMDB-S scan can need many bounded Worker continuations.
        // The resource timeout must cover the whole same-page resume loop, not
        // just one HTTP request, or the app abandons a valid page mid-scan.
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration)
    }()

    private var lastSearchSucceeded = false
    /// Identical concurrent Browse requests (the visible Browse page and
    /// the hidden preload host ask for the same anime/TV page whenever
    /// preferences change) share one network request instead of racing
    /// each other against the Worker. Keyed by media type, page, the
    /// full preference set and the catalog* settings, so a preference
    /// change always starts a fresh request with the latest values.
    private var inFlightBrowse: [String: (id: UUID, task: Task<LunaServerBrowseResponse, Error>)] = [:]
    private var animeWorkerCursors: [String: (providerPage: Int, providerOffset: Int)] = [:]
    private var searchCache: [String: (expiresAt: Date, response: LunaServerSearchResponse)] = [:]
    private var browseCache: [String: (expiresAt: Date, response: LunaServerBrowseResponse)] = [:]
    private let searchCacheLifetime: TimeInterval = 180

    private init() {}

    /// Called after the catalogue password is saved or removed so pages
    /// fetched under the previous password are never served again.
    func invalidateCatalogueCaches() {
        searchCache = [:]
        browseCache = [:]
        animeWorkerCursors = [:]
        // Requests issued under the previous password must not complete
        // into the caches after invalidation.
        for entry in inFlightBrowse.values { entry.task.cancel() }
        inFlightBrowse = [:]
    }

    var lastRequestSucceeded: Bool { lastSearchSucceeded }
    func search(query: String, mediaTypes: [String]) async -> LunaServerSearchResponse {
        lastSearchSucceeded = false
        let startedAt = Date.timeIntervalSinceReferenceDate
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let uniqueTypes = Array(Set(mediaTypes))
            .filter { ["movie", "series", "anime"].contains($0) }
            .sorted()
        guard !uniqueTypes.isEmpty, !query.isEmpty else {
            lastSearchSucceeded = true
            return LunaServerSearchResponse(results: [], succeeded: true, isPartial: false,
                                               warnings: [], failedMediaTypes: [])
        }
        // No stored password: never call TMDB-S/MyDubList-S (and never
        // serve cached catalogue results) until it is entered.
        guard CataloguePasswordStore.hasPassword else {
            lastSearchSucceeded = false
            return LunaServerSearchResponse(
                results: [], succeeded: false, isPartial: true,
                warnings: [CataloguePasswordStore.lockedWarning],
                failedMediaTypes: uniqueTypes
            )
        }

        // Include active profile filters in the cache identity so a result
        // accepted under one profile can never leak into another profile.
        let animeFilters = uniqueTypes.contains("anime") ? await savedSearchFilters(for: "anime") : [:]
        let movieFilters = uniqueTypes.contains("movie") ? await savedSearchFilters(for: "movie") : [:]
        let tvFilters = uniqueTypes.contains("series") ? await savedSearchFilters(for: "series") : [:]
        let filterKeyData = try? JSONSerialization.data(withJSONObject: [
            "anime": animeFilters, "movie": movieFilters, "series": tvFilters
        ], options: [.sortedKeys])
        let filterKey = filterKeyData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let searchCacheKey = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            + "|" + uniqueTypes.joined(separator: ",") + "|" + filterKey
        if let cached = searchCache[searchCacheKey], cached.expiresAt > Date() {
            lastSearchSucceeded = cached.response.succeeded
            return cached.response
        }

        let wantsTMDB = uniqueTypes.contains("movie") || uniqueTypes.contains("series")
        let wantsAnime = uniqueTypes.contains("anime")
        let tmdbTask = Task<Result<[TMDBSearchResult], Error>, Never> {
            guard wantsTMDB else { return .success([]) }
            do {
                guard let url = URL(string: "https://tmdb-filter-s.lidiadrac4.workers.dev/search-title") else {
                    throw URLError(.badURL)
                }
                let requestedTypes = (uniqueTypes.contains("movie") ? ["movie"] : [])
                    + (uniqueTypes.contains("series") ? ["tv"] : [])
                let body: [String: Any] = [
                    "query": query,
                    "mediaTypes": requestedTypes,
                    "filters": [
                        // Search intentionally ignores browse-only genre, rating,
                        // country and age-rating preferences. Keep non-browse
                        // constraints and the English/Spanish audio-language gate.
                        "minimumYear": max(1994, (movieFilters["minimumReleaseYear"] as? Int)
                            ?? (tvFilters["minimumReleaseYear"] as? Int) ?? 1994),
                        "minRuntime": 20,
                        "hideUnofficialProduction": true,
                        "languageInclude": ["en", "es"],
                        "languageExclude": [],
                        "yearInclude": (movieFilters["selectedYears"] as? [Int]) ?? (tvFilters["selectedYears"] as? [Int]) ?? [],
                        "yearExclude": (movieFilters["excludedYears"] as? [Int]) ?? (tvFilters["excludedYears"] as? [Int]) ?? []
                    ]
                ]
                let data = try JSONSerialization.data(withJSONObject: body)
                var request = URLRequest(url: url, timeoutInterval: 75)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                guard CataloguePasswordStore.authorize(&request) else {
                    throw CataloguePasswordStore.lockedError()
                }
                request.httpBody = data
                let (responseData, response) = try await Self.tmdbBrowseSession.data(for: request)
                if (response as? HTTPURLResponse)?.statusCode == 401 {
                    throw CataloguePasswordStore.lockedError()
                }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw NSError(domain: "TMDBSearchWorker", code: (response as? HTTPURLResponse)?.statusCode ?? -1)
                }
                let payload = try JSONSerialization.jsonObject(with: responseData) as? [String: Any]
                let rows = payload?["results"] as? [[String: Any]] ?? []
                let encoded = try JSONSerialization.data(withJSONObject: rows)
                return .success(try JSONDecoder().decode([TMDBSearchResult].self, from: encoded))
            } catch { return .failure(error) }
        }
        let animeTask = Task<Result<[TMDBSearchResult], Error>, Never> {
            guard wantsAnime else { return .success([]) }
            do {
                guard let url = URL(string: "https://mydublist-eclipse.lidiadrac4.workers.dev/api/luna/anime") else {
                    throw URLError(.badURL)
                }
                // Search ignores browse-only genre/tag, rating, age-rating
                // and country preferences on both catalogue servers. Send
                // an explicit allow-list only: production gate, the
                // 20-minute minimum runtime and the English/Spanish
                // language gate still apply.
                let body: [String: Any] = [
                    "mode": "search",
                    "query": query,
                    "minimumYear": max(1994, animeFilters["minimumYear"] as? Int ?? 1994),
                    "includeYears": animeFilters["selectedYears"] as? [Int] ?? [],
                    "excludeYears": animeFilters["excludedYears"] as? [Int] ?? [],
                    "minimumRuntime": true,
                    "minimumRuntimeMinutes": 20,
                    "hideUnofficialProduction": true,
                    "hideUnwantedCategories": true,
                    "hideSpecialsAndOVAs": animeFilters["hideSpecialsAndOVAs"] as? Bool ?? true,
                    "languageInclude": ["en", "es"],
                    "languageExclude": []
                ]
                let data = try JSONSerialization.data(withJSONObject: body)
                var request = URLRequest(url: url, timeoutInterval: 75)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                guard CataloguePasswordStore.authorize(&request) else {
                    throw CataloguePasswordStore.lockedError()
                }
                request.httpBody = data
                let (responseData, response) = try await Self.tmdbBrowseSession.data(for: request)
                if (response as? HTTPURLResponse)?.statusCode == 401 {
                    throw CataloguePasswordStore.lockedError()
                }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    throw NSError(domain: "MyDubListSearchWorker", code: (response as? HTTPURLResponse)?.statusCode ?? -1)
                }
                let payload = try JSONSerialization.jsonObject(with: responseData) as? [String: Any]
                let rows = payload?["results"] as? [[String: Any]] ?? []
                let encoded = try JSONSerialization.data(withJSONObject: rows)
                return .success(try JSONDecoder().decode([TMDBSearchResult].self, from: encoded))
            } catch { return .failure(error) }
        }

        let (tmdbResult, animeResult) = await (tmdbTask.value, animeTask.value)
        var results: [TMDBSearchResult] = []
        var warnings: [String] = []
        var failedMediaTypes: [String] = []
        switch tmdbResult {
        case .success(let rows): results.append(contentsOf: rows)
        case .failure(let error):
            if uniqueTypes.contains("movie") { failedMediaTypes.append("movie") }
            if uniqueTypes.contains("series") { failedMediaTypes.append("series") }
            warnings.append(CataloguePasswordStore.isLockedError(error)
                ? CataloguePasswordStore.lockedWarning : "tmdb_search_failed")
            Logger.shared.log("TMDB-S title search failed: \(error.localizedDescription)", type: "Catalog")
        }
        switch animeResult {
        case .success(let rows): results.append(contentsOf: rows)
        case .failure(let error):
            failedMediaTypes.append("anime")
            warnings.append(CataloguePasswordStore.isLockedError(error)
                ? CataloguePasswordStore.lockedWarning : "mydublist_search_failed")
            Logger.shared.log("MyDubList-S anime title search failed: \(error.localizedDescription)", type: "Catalog")
        }

        var uniqueByIdentity: [String: TMDBSearchResult] = [:]
        for result in results {
            if let existing = uniqueByIdentity[result.stableIdentity] {
                if (result.isAnime && !existing.isAnime) ||
                    (result.isAnime == existing.isAnime && result.popularity > existing.popularity) {
                    uniqueByIdentity[result.stableIdentity] = result
                }
            } else {
                uniqueByIdentity[result.stableIdentity] = result
            }
        }
        if warnings.contains(CataloguePasswordStore.lockedWarning) {
            searchCache = [:]
            browseCache = [:]
        }
        let unique = uniqueByIdentity.values.sorted { $0.popularity > $1.popularity }
        let succeeded = failedMediaTypes.isEmpty
        let response = LunaServerSearchResponse(
            results: unique, succeeded: succeeded,
            isPartial: !failedMediaTypes.isEmpty,
            warnings: warnings, failedMediaTypes: failedMediaTypes.sorted()
        )
        lastSearchSucceeded = succeeded
        Logger.shared.log(
            "SearchTiming: provider-owned title search completed in \(Int((Date.timeIntervalSinceReferenceDate - startedAt) * 1000))ms; results=\(unique.count); media=\(uniqueTypes.joined(separator: ","))",
            type: "Catalog"
        )
        if succeeded {
            if searchCache.count > 120 {
                searchCache = searchCache.filter { $0.value.expiresAt > Date() }
            }
            searchCache[searchCacheKey] = (Date().addingTimeInterval(searchCacheLifetime), response)
        }
        return response
    }

    private func savedSearchFilters(for mediaType: String) async -> [String: Any] {
        let saved: [String: Any] = await MainActor.run {
            guard let preferences = BrowseFilterPreferences.load(profile: ProfileManager.shared.activeProfileID),
                  let data = try? JSONEncoder().encode(preferences),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let configurations = root["configurationsByMediaType"] as? [String: Any] else { return [:] }
            return (configurations[mediaType] ?? configurations[mediaType.capitalized]) as? [String: Any] ?? [:]
        }
        var filters = saved
        let selected = filters["selectedGenreKeys"] as? [String] ?? []
        let excluded = filters["excludedGenreKeys"] as? [String] ?? []
        if mediaType == "anime" {
            filters["includeGenres"] = filters["animeGenres"] ?? selected.filter { !$0.lowercased().hasPrefix("keyword-") }
            filters["includeTags"] = filters["animeKeywords"] ?? selected.filter { $0.lowercased().hasPrefix("keyword-") }.map { String($0.dropFirst("keyword-".count)) }
            filters["excludeGenres"] = filters["excludedAnimeGenres"] ?? excluded.filter { !$0.lowercased().hasPrefix("keyword-") }
            filters["excludeTags"] = filters["excludedAnimeKeywords"] ?? excluded.filter { $0.lowercased().hasPrefix("keyword-") }.map { String($0.dropFirst("keyword-".count)) }
            filters["minimumYear"] = max(1994, filters["minimumReleaseYear"] as? Int ?? 1994)
            let rating = (filters["minimumRating"] as? Double) ?? (filters["voteAverageGte"] as? Double) ?? 6
            filters["minimumScore"] = Int(ceil(max(0, min(10, rating)) * 10))
            filters["minimumAge"] = (ProfileSettingsStore.active.object(forKey: "catalogHideBelowPG13Anime") as? Bool ?? true) ? 13 : 0
            filters["hideAllAges"] = ProfileSettingsStore.active.object(forKey: "catalogHideAllAgesAnime") as? Bool ?? true
            filters["hideBelowPG13"] = ProfileSettingsStore.active.object(forKey: "catalogHideBelowPG13Anime") as? Bool ?? true
            let hideUnder20 = ProfileSettingsStore.active.object(forKey: "catalogHideUnder20MinuteContent") as? Bool ?? true
            filters["minimumRuntime"] = hideUnder20
            filters["minimumRuntimeMinutes"] = hideUnder20 ? 20 : 0
            filters["originCountries"] = filters["originCountries"] ?? filters["selectedCountryCodes"] ?? ["US", "GB", "CA", "AU", "MX", "ES", "AR", "CU"]
            filters["hideSpecialsAndOVAs"] = ProfileSettingsStore.active.object(forKey: "catalogHideAnimeSpecialsAndOVAs") as? Bool ?? true
            filters["hideUnreleased"] = false
        } else {
            filters["minimumReleaseYear"] = max(1994, filters["minimumReleaseYear"] as? Int ?? 1994)
            filters["minimumRating"] = (filters["minimumRating"] as? Double) ?? (filters["voteAverageGte"] as? Double) ?? 6
            filters["originCountries"] = filters["originCountries"] ?? filters["selectedCountryCodes"] ?? ["US", "GB", "CA", "AU", "MX", "ES", "AR", "CU"]
            // Recorded so the search cache key distinguishes runtime-toggle state.
            filters["minRuntime"] = (ProfileSettingsStore.active.object(forKey: "catalogHideUnder20MinuteContent") as? Bool ?? true) ? 20 : 0
        }
        return filters
    }

    private func fetchAnimeBrowsePage(
        filters: [String: Any],
        page: Int
    ) async throws -> LunaServerBrowseResponse {
        guard CataloguePasswordStore.hasPassword else {
            throw CataloguePasswordStore.lockedError()
        }
        let defaults = ProfileSettingsStore.active
        func strings(_ value: Any?) -> [String] {
            (value as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        func boolSetting(_ key: String, default defaultValue: Bool) -> Bool {
            defaults.object(forKey: key) as? Bool ?? defaultValue
        }
        func firstNumber(_ keys: [String], fallback: Double) -> Double {
            for key in keys {
                if let value = filters[key] as? NSNumber { return value.doubleValue }
            }
            return fallback
        }
        let selectedKeys = strings(filters["selectedGenreKeys"])
        let excludedKeys = strings(filters["excludedGenreKeys"])
        let includeGenres = strings(filters["animeGenres"]).isEmpty
            ? selectedKeys.filter { !$0.lowercased().hasPrefix("keyword-") }
            : strings(filters["animeGenres"])
        let includeTags = strings(filters["animeKeywords"]).isEmpty
            ? selectedKeys.filter { $0.lowercased().hasPrefix("keyword-") }
                .map { String($0.dropFirst("keyword-".count)) }
            : strings(filters["animeKeywords"])
        let excludeGenres = strings(filters["excludedAnimeGenres"]).isEmpty
            ? excludedKeys.filter { !$0.lowercased().hasPrefix("keyword-") }
            : strings(filters["excludedAnimeGenres"])
        let excludeTags = strings(filters["excludedAnimeKeywords"]).isEmpty
            ? excludedKeys.filter { $0.lowercased().hasPrefix("keyword-") }
                .map { String($0.dropFirst("keyword-".count)) }
            : strings(filters["excludedAnimeKeywords"])
        func keywordMode(_ name: String) -> String {
            if includeTags.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                return "include"
            }
            if excludeTags.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                return "exclude"
            }
            return "any"
        }
        let minimumScore = Int(ceil(max(0, min(10, firstNumber(
            ["voteAverageGte", "minimumRating"], fallback: 6
        ))) * 10))
        let requestedFormats = strings(filters["formats"]).map { $0.uppercased() }
        let includeAnimeMovies = filters["includeMovies"] as? Bool ?? false
        let excludeAnimeMovies = (filters["excludeAnimeMovies"] as? Bool)
            ?? (filters["hideAnimeMovies"] as? Bool)
            ?? !includeAnimeMovies
        let upcomingOnly = (filters["upcomingOnly"] as? Bool)
            ?? (filters["showsUpcomingOnly"] as? Bool) ?? false
        let sortRaw = (filters["animeSort"] as? String ?? filters["sortBy"] as? String ?? "")
            .lowercased()
        let sort: String
        if sortRaw.contains("score") || sortRaw.contains("rating") { sort = "SCORE_DESC" }
        else if sortRaw == "start_date" || sortRaw.contains("oldest") { sort = "START_DATE" }
        else if sortRaw.contains("date") || sortRaw.contains("newest") { sort = "START_DATE_DESC" }
        else if sortRaw.contains("title") { sort = "TITLE_ROMAJI" }
        else { sort = "POPULARITY_DESC" }

        let minimumRuntimeMinutes = max(
            0,
            (filters["minimumRuntimeMinutes"] as? NSNumber)?.intValue
                ?? (boolSetting("catalogHideUnder20MinuteContent", default: true) ? 20 : 0)
        )
        var requestBody: [String: Any] = [
            "minimumRuntime": minimumRuntimeMinutes >= 20,
            "minimumRuntimeMinutes": minimumRuntimeMinutes,
            "maximumRuntimeMinutes": filters["maximumRuntimeMinutes"] as? Int ?? 0,
            "minimumVoteCount": filters["minimumVoteCount"] as? Int ?? 1,
            "minimumYear": max(1994, filters["minimumReleaseYear"] as? Int ?? 1994),
            "minimumScore": minimumScore,
            "minimumAge": boolSetting("catalogHideBelowPG13Anime", default: true) ? 13 : 0,
            "hideAllAges": boolSetting("catalogHideAllAgesAnime", default: true),
            "hideBelowPG13": boolSetting("catalogHideBelowPG13Anime", default: true),
            "hideHentai": boolSetting("catalogHideHentai", default: true),
            "hideYuri": boolSetting("catalogHideYuri", default: true),
            "hideYaoi": boolSetting("catalogHideYaoi", default: true),
            "hideUnwantedCategories": true,
            "hideSpecialsAndOVAs": boolSetting("catalogHideAnimeSpecialsAndOVAs", default: true),
            "hideUnreleased": upcomingOnly ? false : ((filters["hideUnreleased"] as? Bool)
                ?? boolSetting("catalogHideUnreleasedAnime", default: true)),
            "upcomingOnly": upcomingOnly,
            "harem": keywordMode("Harem"),
            "isekai": keywordMode("Isekai"),
            "includeGenres": includeGenres,
            "includeTags": includeTags,
            "excludeGenres": excludeGenres,
            "excludeTags": excludeTags,
            "includeYears": filters["selectedYears"] as? [Int] ?? [],
            "excludeYears": filters["excludedYears"] as? [Int] ?? [],
            "originCountries": strings(filters["originCountries"]).isEmpty
                ? strings(filters["selectedCountryCodes"]) : strings(filters["originCountries"]),
            "formats": requestedFormats,
            "includeMovies": includeAnimeMovies,
            "excludeMovies": excludeAnimeMovies,
            "statuses": upcomingOnly ? ["NOT_YET_RELEASED"] : strings(filters["statuses"]),
            "sort": sort
        ]
        if let maximumYear = filters["maximumReleaseYear"] as? Int {
            requestBody["maximumYear"] = maximumYear
        }

        guard let signatureData = try? JSONSerialization.data(
            withJSONObject: requestBody,
            options: [.sortedKeys]
        ) else {
            throw CatalogueBrowseError.unavailable(
                "Couldn't load the anime catalogue. Tap Try Again."
            )
        }
        let signature = signatureData.base64EncodedString()
        let cursor = page <= 1
            ? (providerPage: 1, providerOffset: 0)
            : (animeWorkerCursors[signature] ?? (providerPage: 1, providerOffset: 0))
        requestBody["providerPage"] = cursor.providerPage
        requestBody["providerOffset"] = cursor.providerOffset

        guard let url = URL(string: "https://mydublist-eclipse.lidiadrac4.workers.dev/api/luna/anime") else {
            throw CatalogueBrowseError.unavailable(
                "Couldn't load the anime catalogue. Tap Try Again."
            )
        }
        // A fresh preference set can make the Worker scan cold; the old
        // 8-second timeout abandoned those valid pages and the failure
        // surfaced to the user as a raw NSURLError. Allow a realistic
        // scan budget and retry one transient timeout/connection drop
        // before reporting a (friendly, retryable) failure. Cancellation
        // is never retried and never converted into a failure: a request
        // superseded by newer preferences must disappear silently.
        var attempt = 0
        while true {
            attempt += 1
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Luna/1.0", forHTTPHeaderField: "User-Agent")
            guard CataloguePasswordStore.authorize(&request) else {
                throw CataloguePasswordStore.lockedError()
            }
            do {
                try Task.checkCancellation()
                request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)
                let (data, response) = try await Self.tmdbBrowseSession.data(for: request)
                if (response as? HTTPURLResponse)?.statusCode == 401 {
                    searchCache = [:]
                    browseCache = [:]
                    Logger.shared.log("MyDubList anime Worker rejected the catalogue password (HTTP 401)", type: "Catalog")
                    throw CataloguePasswordStore.lockedError()
                }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                    Logger.shared.log("MyDubList anime Worker failed HTTP \(status)", type: "Catalog")
                    throw CatalogueBrowseError.unavailable(
                        "The anime catalogue is temporarily unavailable. Tap Try Again."
                    )
                }
                let decoded = try JSONDecoder().decode(MyDubListWorkerAnimeResponse.self, from: data)
                animeWorkerCursors[signature] = (
                    providerPage: decoded.providerPage,
                    providerOffset: decoded.providerOffset
                )
                return LunaServerBrowseResponse(
                    results: decoded.results,
                    hasMore: decoded.hasMore,
                    isPartial: false,
                    warnings: []
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as CatalogueBrowseError {
                throw error
            } catch {
                if CataloguePasswordStore.isLockedError(error) { throw error }
                let nsError = error as NSError
                Logger.shared.log(
                    "MyDubList anime Worker request failed [\(nsError.domain):\(nsError.code)]: \(error.localizedDescription) (attempt \(attempt))",
                    type: "Catalog"
                )
                let transient = (error as? URLError).map {
                    $0.code == .timedOut || $0.code == .networkConnectionLost
                } ?? false
                if transient, attempt < 2, !Task.isCancelled {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    continue
                }
                throw CatalogueBrowseError.unavailable(
                    "Couldn't reach the anime catalogue. Check your connection and tap Try Again."
                )
            }
        }
    }

    /// Latest preferences always win: identical concurrent requests
    /// coalesce onto one network call, a changed preference set starts a
    /// new request immediately, and a caller superseded by newer
    /// preferences gets CancellationError instead of a stale page or a
    /// spurious network error. Genuine failures throw
    /// CatalogueBrowseError with a user-readable message; the locked
    /// catalogue throws the locked error. No stored password means the
    /// Workers are never called and no cached page is served.
    func browse(mediaType: String, page: Int, filters: [String: Any]) async throws -> LunaServerBrowseResponse {
        guard CataloguePasswordStore.hasPassword else {
            lastSearchSucceeded = false
            throw CataloguePasswordStore.lockedError()
        }
        try Task.checkCancellation()

        guard let key = browseCoalescingKey(mediaType: mediaType, page: page, filters: filters) else {
            let response = try await performBrowse(mediaType: mediaType, page: page, filters: filters)
            try Task.checkCancellation()
            return response
        }
        if let existing = inFlightBrowse[key] {
            let response = try await existing.task.value
            // This caller may have been superseded while the shared
            // request finished for another caller; never hand it the
            // now-stale page.
            try Task.checkCancellation()
            return response
        }
        let id = UUID()
        let task = Task<LunaServerBrowseResponse, Error> {
            try await self.performBrowse(mediaType: mediaType, page: page, filters: filters)
        }
        inFlightBrowse[key] = (id: id, task: task)
        do {
            let response = try await task.value
            if inFlightBrowse[key]?.id == id { inFlightBrowse.removeValue(forKey: key) }
            try Task.checkCancellation()
            return response
        } catch {
            if inFlightBrowse[key]?.id == id { inFlightBrowse.removeValue(forKey: key) }
            throw error
        }
    }

    private func browseCoalescingKey(mediaType: String, page: Int, filters: [String: Any]) -> String? {
        func sanitized(_ value: Any) -> Any? {
            switch value {
            case let string as String: return string
            case let bool as Bool: return bool
            case let int as Int: return int
            case let double as Double: return double
            case let strings as [String]: return strings
            case let ints as [Int]: return ints
            case let array as [Any]: return array.compactMap(sanitized)
            case let dictionary as [String: Any]:
                var result: [String: Any] = [:]
                for (key, entry) in dictionary {
                    if let clean = sanitized(entry) { result[key] = clean }
                }
                return result
            default:
                // Optional.none and other non-JSON values are dropped:
                // an omitted preference and an explicit nil mean the
                // same thing to the Workers.
                return nil
            }
        }
        var cleanFilters: [String: Any] = [:]
        for (key, value) in filters {
            if let clean = sanitized(value) { cleanFilters[key] = clean }
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: cleanFilters, options: [.sortedKeys]
        ) else { return nil }
        // The catalog* content settings and profile are read inside the
        // request builders, so they are part of the request identity: a
        // toggle must never coalesce onto a request issued before it.
        let defaults = ProfileSettingsStore.active
        let catalogValues = defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix("catalog") }
            .sorted()
            .map { key in
                "\(key)=\(String(describing: defaults.object(forKey: key) ?? "<unset>"))"
            }
            .joined(separator: "|")
        return [
            ProfileManager.shared.activeProfileID.uuidString,
            mediaType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            String(page),
            data.base64EncodedString(),
            catalogValues
        ].joined(separator: "|")
    }

    private func performBrowse(mediaType: String, page: Int, filters: [String: Any]) async throws -> LunaServerBrowseResponse {
        let normalizedType = mediaType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalizedType {
        case "anime":
            // BrowseFilterPreferences is profile-scoped. Merge it with the live
            // screen request so changed controls are sent immediately while
            // persisted choices remain active when the screen omits a field.
            var animeFilters = filters
            let savedAnimeFilters: [String: Any] = await MainActor.run {
                guard let saved = BrowseFilterPreferences.load(profile: ProfileManager.shared.activeProfileID),
                      let data = try? JSONEncoder().encode(saved),
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let configurations = root["configurationsByMediaType"] as? [String: Any] else {
                    return [:]
                }
                return (configurations["anime"] ?? configurations["Anime"]) as? [String: Any] ?? [:]
            }
            // Genre preferences have several legacy/current representations.
            // If the live screen supplies any one of them, treat that as the
            // complete current selection and do not back-fill sibling fields
            // from saved preferences (which could resurrect stale genres).
            let liveIncludeGenreKeys: Set<String> = [
                "selectedGenreKeys", "animeGenres", "animeKeywords"
            ]
            let liveExcludeGenreKeys: Set<String> = [
                "excludedGenreKeys", "excludedAnimeGenres", "excludedAnimeKeywords"
            ]
            let hasLiveIncludeGenres = liveIncludeGenreKeys.contains { animeFilters[$0] != nil }
            let hasLiveExcludeGenres = liveExcludeGenreKeys.contains { animeFilters[$0] != nil }
            for (key, value) in savedAnimeFilters {
                if animeFilters[key] != nil { continue }
                if hasLiveIncludeGenres && liveIncludeGenreKeys.contains(key) { continue }
                if hasLiveExcludeGenres && liveExcludeGenreKeys.contains(key) { continue }
                animeFilters[key] = value
            }
            let selectedGenreKeys = animeFilters["selectedGenreKeys"] as? [String] ?? []
            let excludedGenreKeys = animeFilters["excludedGenreKeys"] as? [String] ?? []
            if animeFilters["animeGenres"] == nil {
                animeFilters["animeGenres"] = selectedGenreKeys.filter { !$0.lowercased().hasPrefix("keyword-") }
            }
            if animeFilters["animeKeywords"] == nil {
                animeFilters["animeKeywords"] = selectedGenreKeys
                    .filter { $0.lowercased().hasPrefix("keyword-") }
                    .map { String($0.dropFirst("keyword-".count)) }
            }
            if animeFilters["excludedAnimeGenres"] == nil {
                animeFilters["excludedAnimeGenres"] = excludedGenreKeys.filter { !$0.lowercased().hasPrefix("keyword-") }
            }
            if animeFilters["excludedAnimeKeywords"] == nil {
                animeFilters["excludedAnimeKeywords"] = excludedGenreKeys
                    .filter { $0.lowercased().hasPrefix("keyword-") }
                    .map { String($0.dropFirst("keyword-".count)) }
            }
            if animeFilters["originCountries"] == nil {
                animeFilters["originCountries"] = animeFilters["selectedCountryCodes"]
            }
            if animeFilters["minimumRating"] == nil {
                animeFilters["minimumRating"] = animeFilters["voteAverageGte"]
            }
            if animeFilters["browseAgeRating"] == nil {
                animeFilters["browseAgeRating"] = animeFilters["ageRatingRawValue"]
            }
            if animeFilters["upcomingOnly"] == nil {
                animeFilters["upcomingOnly"] = animeFilters["showsUpcomingOnly"]
            }
            if animeFilters["animeSort"] == nil {
                animeFilters["animeSort"] = animeFilters["sortRawValue"] ?? animeFilters["sortBy"]
            }
            if animeFilters["minimumReleaseYear"] == nil { animeFilters["minimumReleaseYear"] = 1994 }

            let pageResult = try await fetchAnimeBrowsePage(filters: animeFilters, page: page)
            var eligible = pageResult.results

            // All catalogue eligibility decisions (dub language, genre/theme,
            // year, score, runtime, content exclusions, official production and
            // TMDB PG-13+ certification) are already applied by the Worker.
            // Keep artwork/detail enrichment asynchronous so it cannot delay
            // the 30-result browse response.
            for result in eligible.prefix(6) {
                Task(priority: .utility) {
                    _ = await TMDBService.shared.getEnglishFullHDTitlePoster(
                        id: result.id, mediaType: result.isMovie ? "movie" : "tv"
                    )
                    if result.isMovie {
                        guard let detail = try? await TMDBService.shared.getMovieDetails(id: result.id) else { return }
                        async let logo = FanartTVLogoService.shared.logoURL(imdbID: detail.imdbId)
                        async let hero = FanartTVLogoService.shared.backgroundURL(
                            imdbID: detail.imdbId, tvdbID: nil, tmdbID: result.id, isMovie: true
                        )
                        _ = await (logo, hero)
                    } else {
                        guard let detail = try? await TMDBService.shared.getTVShowWithSeasons(id: result.id) else { return }
                        async let logo = FanartTVLogoService.shared.logoURL(
                            imdbID: detail.externalIds?.imdbId, tvdbID: detail.externalIds?.tvdbId
                        )
                        async let hero = FanartTVLogoService.shared.backgroundURL(
                            imdbID: detail.externalIds?.imdbId, tvdbID: detail.externalIds?.tvdbId,
                            tmdbID: result.id, isMovie: false
                        )
                        async let credits = TMDBService.shared.getTVCredits(id: result.id)
                        async let englishImages = TMDBService.shared.getTVShowImages(id: result.id, preferredLanguage: "en")
                        async let spanishImages = TMDBService.shared.getTVShowImages(id: result.id, preferredLanguage: "es")
                        _ = try? await (logo, hero, credits, englishImages, spanishImages)
                        if let firstSeason = detail.seasons
                            .filter({ $0.seasonNumber > 0 })
                            .sorted(by: { $0.seasonNumber < $1.seasonNumber })
                            .first {
                            _ = try? await TMDBService.shared.getSeasonDetails(
                                tvShowId: result.id, seasonNumber: firstSeason.seasonNumber
                            )
                        }
                    }
                }
            }

            // AniMap identity seeds are returned by the Worker. Keep the
            // existing season/episode mapping path, but do not re-run catalogue
            // filtering in the app.
            lastSearchSucceeded = true
            return LunaServerBrowseResponse(
                results: eligible, hasMore: pageResult.hasMore,
                isPartial: false, warnings: []
            )
        case "series", "tv":
            var tvFilters = filters
            let savedTVFilters: [String: Any] = await MainActor.run {
                guard let saved = BrowseFilterPreferences.load(profile: ProfileManager.shared.activeProfileID),
                      let data = try? JSONEncoder().encode(saved),
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let configurations = root["configurationsByMediaType"] as? [String: Any] else {
                    return [:]
                }
                return configurations["series"] as? [String: Any] ?? [:]
            }
            for (key, value) in savedTVFilters {
                // Preserve an explicit empty live selection; only omitted
                // request fields inherit the saved profile preference.
                if tvFilters[key] == nil { tvFilters[key] = value }
            }
            if tvFilters["genreIds"] == nil {
                tvFilters["genreIds"] = tvFilters["selectedGenreIDs"] ?? tvFilters["selectedGenreIds"]
            }
            if tvFilters["originCountries"] == nil {
                tvFilters["originCountries"] = tvFilters["selectedCountryCodes"]
            }
            if tvFilters["minimumRating"] == nil {
                tvFilters["minimumRating"] = tvFilters["voteAverageGte"] ?? tvFilters["minimumStars"]
            }
            if tvFilters["sortBy"] == nil {
                tvFilters["sortBy"] = tvFilters["sortRawValue"]
            }
            if tvFilters["minimumReleaseYear"] == nil { tvFilters["minimumReleaseYear"] = 1994 }
            return try await browseFromTMDBS(mediaType: "tv", page: page, filters: tvFilters)
        case "movie":
            var movieFilters = filters
            let savedMovieFilters: [String: Any] = await MainActor.run {
                guard let saved = BrowseFilterPreferences.load(profile: ProfileManager.shared.activeProfileID),
                      let data = try? JSONEncoder().encode(saved),
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let configurations = root["configurationsByMediaType"] as? [String: Any] else {
                    return [:]
                }
                return configurations["movie"] as? [String: Any] ?? [:]
            }
            for (key, value) in savedMovieFilters {
                // Preserve an explicit empty live selection; only omitted
                // request fields inherit the saved profile preference.
                if movieFilters[key] == nil { movieFilters[key] = value }
            }
            // Translate the saved BrowseFilterPreferences shape into the
            // TMDB in-app filter contract used for normal and Upcoming movies.
            if movieFilters["includedGenreNames"] == nil {
                movieFilters["includedGenreNames"] = movieFilters["selectedGenreKeys"]
            }
            if movieFilters["excludedGenreNames"] == nil {
                movieFilters["excludedGenreNames"] = movieFilters["excludedGenreKeys"]
            }
            if movieFilters["originCountries"] == nil {
                movieFilters["originCountries"] = movieFilters["selectedCountryCodes"]
            }
            if movieFilters["browseAgeRating"] == nil {
                movieFilters["browseAgeRating"] = movieFilters["ageRatingRawValue"]
            }
            if movieFilters["voteAverageGte"] == nil {
                movieFilters["voteAverageGte"] = movieFilters["minimumRating"]
            }
            if movieFilters["sortBy"] == nil {
                movieFilters["sortBy"] = movieFilters["sortRawValue"]
            }
            return try await browseFromTMDBS(mediaType: "movie", page: page, filters: movieFilters)
        default:
            lastSearchSucceeded = false
            Logger.shared.log("Unsupported local catalogue media type: \(mediaType)", type: "Catalog")
            throw CatalogueBrowseError.unavailable(
                "Couldn't load the catalogue. Tap Try Again."
            )
        }
    }

    /// TMDB-S is the single eligibility/filtering authority for ordinary TV and movie Browse.
    /// The app sends the complete active profile filter snapshot and only decodes the
    /// already-filtered page; it must never perform a second local eligibility pass.
    private func browseFromTMDBS(
        mediaType: String,
        page: Int,
        filters: [String: Any]
    ) async throws -> LunaServerBrowseResponse {
        guard CataloguePasswordStore.hasPassword else {
            lastSearchSucceeded = false
            throw CataloguePasswordStore.lockedError()
        }
        let browseStartedAt = Date.timeIntervalSinceReferenceDate
        let isMovie = mediaType == "movie"
        let defaults = ProfileSettingsStore.active
        func strings(_ value: Any?) -> [String] {
            (value as? [String] ?? []).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }
        }
        func number(_ keys: [String], default fallback: Int) -> Int {
            for key in keys {
                if let value = filters[key] as? NSNumber { return value.intValue }
            }
            return fallback
        }
        func double(_ keys: [String], default fallback: Double) -> Double {
            for key in keys {
                if let value = filters[key] as? NSNumber { return value.doubleValue }
            }
            return fallback
        }
        let genreNamesByID: [Int: String] = [
            28: "Action", 12: "Adventure", 16: "Animation", 35: "Comedy",
            80: "Crime", 99: "Documentary", 18: "Drama", 10751: "Family",
            14: "Fantasy", 36: "History", 27: "Horror", 10402: "Music",
            9648: "Mystery", 10749: "Romance", 878: "Science Fiction",
            10770: "TV Movie", 53: "Thriller", 10752: "War", 37: "Western",
            10759: "Action & Adventure", 10762: "Kids", 10763: "News",
            10764: "Reality", 10765: "Sci-Fi & Fantasy", 10766: "Soap",
            10767: "Talk", 10768: "War & Politics"
        ]
        func genreNames(_ keys: [String]) -> [String] {
            keys.compactMap { raw in
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if value.lowercased().hasPrefix("tmdb-"),
                   let id = Int(value.dropFirst(5)) {
                    return genreNamesByID[id]
                }
                if let id = Int(value) { return genreNamesByID[id] }
                if value.lowercased().hasPrefix("keyword-") { return nil }
                return value.isEmpty ? nil : value
            }
        }

        let includedGenreValues = filters["includedGenreNames"] != nil
            ? strings(filters["includedGenreNames"])
            : strings(filters["selectedGenreKeys"])
        let excludedGenreValues = filters["excludedGenreNames"] != nil
            ? strings(filters["excludedGenreNames"])
            : strings(filters["excludedGenreKeys"])
        let includedGenres = genreNames(includedGenreValues)
        let excludedGenres = genreNames(excludedGenreValues)
        let countries = filters["originCountries"] != nil
            ? strings(filters["originCountries"])
            : strings(filters["selectedCountryCodes"])
        let excludedCountries = strings(filters["excludedCountries"]).isEmpty
            ? strings(filters["excludedCountryCodes"])
            : strings(filters["excludedCountries"])
        let languages = strings(filters["originalLanguages"]).isEmpty
            ? (strings(filters["languageCodes"]).isEmpty ? ["en", "es"] : strings(filters["languageCodes"]))
            : strings(filters["originalLanguages"])
        let runtimeFilterEnabled = defaults.object(forKey: "catalogHideUnder20MinuteContent") as? Bool ?? true
        let minimumRuntime = number(
            ["minimumRuntimeMinutes"],
            default: runtimeFilterEnabled ? 20 : 0
        )
        let upcoming = (filters["upcomingOnly"] as? Bool)
            ?? (filters["showsUpcomingOnly"] as? Bool) ?? false
        let globalMinimumAge = isMovie
            ? ((defaults.object(forKey: "catalogHideBelowPG13Movies") as? Bool ?? true) ? 13 : 0)
            : ((defaults.object(forKey: "catalogHideBelowTV14Shows") as? Bool ?? true) ? 13 : 0)
        let selectedAge = filters["browseAgeRating"] as? String ?? "all"
        // Browse age selections are lower bounds, never upper bounds.
        // "13+" must include 14+, 15+, TV-MA and other older audiences.
        let minimumAge: Int = {
            switch selectedAge {
            case "general": return 0
            case "teen": return max(13, globalMinimumAge)
            case "mature": return max(15, globalMinimumAge)
            case "adult": return max(18, globalMinimumAge)
            case "all": return globalMinimumAge
            default: return globalMinimumAge
            }
        }()
        let maximumAge: Int = selectedAge == "general" ? 0 : 99
        let hideAllAges = isMovie
            ? (defaults.object(forKey: "catalogHideAllAgesMovies") as? Bool ?? true)
            : (defaults.object(forKey: "catalogHideAllAgesSeries") as? Bool ?? true)

        var query: [URLQueryItem] = [
            URLQueryItem(name: "page", value: String(max(1, page))),
            URLQueryItem(name: "yearFrom", value: String(max(1994, number(["minimumReleaseYear"], default: 1994)))),
            URLQueryItem(name: "minRating", value: String(double(["minimumRating", "voteAverageGte"], default: 6))),
            URLQueryItem(name: "minVotes", value: String(number(["minimumVoteCount"], default: 1))),
            URLQueryItem(name: "minRuntime", value: String(max(0, minimumRuntime))),
            URLQueryItem(name: "minAgeRating", value: String(minimumAge)),
            URLQueryItem(name: "maxAgeRating", value: String(maximumAge)),
            URLQueryItem(name: "hideAllAges", value: hideAllAges ? "1" : "0"),
            URLQueryItem(name: "certificationCountry", value: "CA"),
            URLQueryItem(name: "sort_by", value: (filters["sortBy"] as? String)
                ?? (filters["sortRawValue"] as? String) ?? "popularity.desc")
        ]
        if let maximumYear = filters["maximumReleaseYear"] as? Int {
            query.append(URLQueryItem(name: "yearTo", value: String(maximumYear)))
        }
        let selectedYears = (filters["selectedYears"] as? [Int] ?? []).sorted()
        let excludedYears = (filters["excludedYears"] as? [Int] ?? []).sorted()
        if !selectedYears.isEmpty {
            query.append(URLQueryItem(name: "includeYears", value: selectedYears.map(String.init).joined(separator: ",")))
        }
        if !excludedYears.isEmpty {
            query.append(URLQueryItem(name: "excludeYears", value: excludedYears.map(String.init).joined(separator: ",")))
        }
        if !includedGenres.isEmpty {
            query.append(URLQueryItem(name: "genreInclude", value: includedGenres.joined(separator: ",")))
        }
        if !excludedGenres.isEmpty {
            query.append(URLQueryItem(name: "genreExclude", value: excludedGenres.joined(separator: ",")))
        }
        if !languages.isEmpty {
            query.append(URLQueryItem(name: "languageInclude", value: languages.joined(separator: ",")))
        }
        if !countries.isEmpty {
            query.append(URLQueryItem(name: "countryInclude", value: countries.joined(separator: ",")))
        }
        if !excludedCountries.isEmpty {
            query.append(URLQueryItem(name: "countryExclude", value: excludedCountries.joined(separator: ",")))
        }
        if upcoming {
            query.append(URLQueryItem(name: "upcoming", value: "1"))
        }
        let endpoint = isMovie ? "movies" : "tv"
        var components = URLComponents(
            string: "https://tmdb-proxy-s.lidiadrac4.workers.dev/api/luna/\(endpoint)"
        )
        components?.queryItems = query
        guard let url = components?.url else {
            Logger.shared.log("TMDB-S \(mediaType) Browse could not construct a valid request URL.", type: "Catalog")
            lastSearchSucceeded = false
            throw CatalogueBrowseError.unavailable(
                "Couldn't load the catalogue. Tap Try Again."
            )
        }

        // Re-entering Browse with identical filters must not restart a
        // sparse Worker scan from zero.
        if let cached = browseCache[url.absoluteString], cached.expiresAt > Date() {
            lastSearchSucceeded = true
            return cached.response
        }

        do {
            var request = URLRequest(
                url: url,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 90
            )
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            request.setValue("no-cache", forHTTPHeaderField: "Pragma")
            request.setValue("Luna/1.0", forHTTPHeaderField: "User-Agent")
            guard CataloguePasswordStore.authorize(&request) else {
                lastSearchSucceeded = false
                throw CataloguePasswordStore.lockedError()
            }

            // TMDB-S deliberately bounds each Worker invocation. Sparse filters
            // can therefore return a resumable partial page; repeat the same
            // logical page until the Worker fills it or exhausts its source.
            var root: [String: Any]?
            var scanAttempts = 0
            var lastResultCount = -1
            var lastScannedPages = -1
            var stagnantAttempts = 0
            var usedFreshScanReset = false
            // Bounded budget: sparse filters can keep the Worker partial
            // for many continuations while yielding few results. Accept a
            // usable partial page instead of blocking Browse; has_more
            // stays true so paging can continue. Each repeated request
            // advances the Worker's persisted scan cursor
            // (tmdbPagesScanned grows), so a flat usable count is NOT
            // stagnation while the scan itself is progressing — sparse
            // filters legitimately yield 0 usable rows for several
            // continuations before the first match. Never accept an
            // empty partial page: keep scanning while has_more, and if
            // the budget runs out with 0 usable, fail so Browse shows a
            // retryable error instead of an empty success.
            let scanDeadline = browseStartedAt + 45
            while scanAttempts < 60 {
                try Task.checkCancellation()
                let (data, response) = try await Self.tmdbBrowseSession.data(for: request)
                if (response as? HTTPURLResponse)?.statusCode == 401 {
                    searchCache = [:]
                    browseCache = [:]
                    Logger.shared.log("TMDB-S \(mediaType) Browse rejected the catalogue password (HTTP 401)", type: "Catalog")
                    lastSearchSucceeded = false
                    throw CataloguePasswordStore.lockedError()
                }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                    let responseText = String(data: data, encoding: .utf8)?
                        .replacingOccurrences(of: "\\n", with: " ")
                        .prefix(700) ?? ""
                    let detail = "TMDB-S \(mediaType) Browse returned HTTP \(status). Response: \(responseText)"
                    Logger.shared.log(detail, type: "Catalog")
                    lastSearchSucceeded = false
                    throw CatalogueBrowseError.unavailable(
                        "The catalogue is temporarily unavailable. Tap Try Again."
                    )
                }
                guard let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    let responseText = String(data: data, encoding: .utf8)?.prefix(700) ?? "<non-UTF8 response>"
                    let detail = "TMDB-S \(mediaType) Browse returned invalid JSON: \(responseText)"
                    Logger.shared.log(detail, type: "Catalog")
                    lastSearchSucceeded = false
                    throw CatalogueBrowseError.unavailable(
                        "The catalogue is temporarily unavailable. Tap Try Again."
                    )
                }
                root = decoded
                guard decoded["partial"] as? Bool == true else { break }
                scanAttempts += 1
                let count = (decoded["results"] as? [Any])?.count ?? 0
                let scannedPages = (decoded["tmdbPagesScanned"] as? NSNumber)?.intValue ?? -1
                let scanProgressing = scannedPages > lastScannedPages
                if count > lastResultCount || scanProgressing {
                    stagnantAttempts = 0
                } else {
                    stagnantAttempts += 1
                }
                lastResultCount = max(lastResultCount, count)
                lastScannedPages = max(lastScannedPages, scannedPages)
                let hasMorePartial = (decoded["has_more"] as? Bool) ?? true
                // Stop only when we have a usable page worth showing, the
                // scan truly stops progressing, or the budget is hit.
                // With 0 usable and has_more, always continue: the next
                // continuation advances the Worker cursor.
                // A partial response whose result count AND scanned-page
                // count both stay flat is a stuck Worker seed, not a
                // sparse scan: repeating the identical request returns
                // the identical response (observed: 60 attempts, 0
                // usable, ~14s). Break out early; with 0 usable, retry
                // once with a fresh-scan parameter, which changes the
                // Worker's scan identity and bypasses the stale seed.
                if stagnantAttempts >= 3 {
                    if count == 0, hasMorePartial, !usedFreshScanReset,
                       let currentURL = request.url,
                       var resetComponents = URLComponents(url: currentURL, resolvingAgainstBaseURL: false) {
                        usedFreshScanReset = true
                        var items = resetComponents.queryItems ?? []
                        items.append(URLQueryItem(
                            name: "scanReset",
                            value: String(Int(Date().timeIntervalSince1970))
                        ))
                        resetComponents.queryItems = items
                        if let resetURL = resetComponents.url {
                            request.url = resetURL
                            stagnantAttempts = 0
                            lastResultCount = -1
                            lastScannedPages = -1
                            continue
                        }
                    }
                    break
                }
                if Date.timeIntervalSinceReferenceDate >= scanDeadline
                    || (count >= 12 && scanAttempts >= 8)
                    || (count == 0 && !hasMorePartial) {
                    break
                }
            }
            guard let root,
                  let rawResults = root["results"] as? [Any] else {
                let responseKeys = root?.keys.sorted().joined(separator: ",") ?? "no JSON object"
                let partial = root?["partial"] as? Bool
                let detail = "TMDB-S \(mediaType) Browse returned an invalid envelope (expected results array; keys: \(responseKeys); partial: \(String(describing: partial)); attempts: \(scanAttempts))."
                Logger.shared.log(detail, type: "Catalog")
                lastSearchSucceeded = false
                throw CatalogueBrowseError.unavailable(
                    "The catalogue is temporarily unavailable. Tap Try Again."
                )
            }

            // A single malformed catalogue row must not invalidate an otherwise
            // usable page. Decode rows independently and retain every valid title.
            // This also makes the failing row count visible in diagnostics rather
            // than presenting a generic "invalid browse response" for the whole page.
            var results: [TMDBSearchResult] = []
            results.reserveCapacity(rawResults.count)
            var rejectedRows = 0
            let decoder = JSONDecoder()
            for rawResult in rawResults {
                guard JSONSerialization.isValidJSONObject(rawResult),
                      let rowData = try? JSONSerialization.data(withJSONObject: rawResult),
                      let result = try? decoder.decode(TMDBSearchResult.self, from: rowData) else {
                    rejectedRows += 1
                    continue
                }
                results.append(result)
            }
            if rejectedRows > 0 {
                Logger.shared.log(
                    "TMDB-S browse skipped \(rejectedRows) malformed result row(s); kept \(results.count)",
                    type: "Catalog"
                )
            }
            guard rawResults.isEmpty || !results.isEmpty else {
                Logger.shared.log(
                    "TMDB-S browse response contained \(rawResults.count) rows but none matched the app response model",
                    type: "Catalog"
                )
                lastSearchSucceeded = false
                throw CatalogueBrowseError.unavailable(
                    "The catalogue is temporarily unavailable. Tap Try Again."
                )
            }

            let totalPages = (root["total_pages"] as? NSNumber)?.intValue ?? page
            let hasMore = (root["has_more"] as? Bool) ?? (page < totalPages)
            let isPartial = (root["partial"] as? Bool) ?? false
            if isPartial && results.isEmpty {
                // An empty partial page is never a success and must not
                // be cached: report a retryable failure. The Worker
                // cursor has advanced, so a retry continues the scan.
                let detail = "TMDB-S \(mediaType) Browse page \(page) still partial with 0 usable results after \(scanAttempts) scan attempts (has_more=\(hasMore), elapsed=\(Int((Date.timeIntervalSinceReferenceDate - browseStartedAt) * 1000))ms). Tap retry to continue scanning."
                Logger.shared.log(detail, type: "Catalog")
                lastSearchSucceeded = false
                throw CatalogueBrowseError.unavailable(
                    "The catalogue is still loading these preferences. Tap Try Again to continue."
                )
            }
            if isPartial {
                let detail = "TMDB-S \(mediaType) Browse page \(page) accepted partial after \(scanAttempts) scan attempts; kept \(results.count) usable result(s), has_more=\(hasMore), elapsed=\(Int((Date.timeIntervalSinceReferenceDate - browseStartedAt) * 1000))ms."
                Logger.shared.log(detail, type: "Catalog")
                // Usable partial results are shown, not treated as failure.
                lastSearchSucceeded = true
            } else {
                lastSearchSucceeded = true
                Logger.shared.log(
                    "TMDB-S \(mediaType) Browse page \(page) completed in \(Int((Date.timeIntervalSinceReferenceDate - browseStartedAt) * 1000))ms; results=\(results.count), hasMore=\(hasMore), scanAttempts=\(scanAttempts)",
                    type: "Catalog"
                )
            }
            let browseResponse = LunaServerBrowseResponse(
                results: results,
                hasMore: hasMore,
                isPartial: isPartial,
                warnings: []
            )
            if !results.isEmpty {
                browseCache[url.absoluteString] = (
                    expiresAt: Date().addingTimeInterval(searchCacheLifetime),
                    response: browseResponse
                )
            }
            return browseResponse
        } catch is CancellationError {
            // Superseded by newer preferences: disappear silently, never
            // as a network failure.
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as CatalogueBrowseError {
            throw error
        } catch {
            if CataloguePasswordStore.isLockedError(error) { throw error }
            let nsError = error as NSError
            let detail = "TMDB-S \(mediaType) Browse network/request failure [\(nsError.domain):\(nsError.code)]: \(error.localizedDescription)"
            Logger.shared.log(detail, type: "Catalog")
            lastSearchSucceeded = false
            throw CatalogueBrowseError.unavailable(
                "Couldn't reach the catalogue. Check your connection and tap Try Again."
            )
        }
    }

    /// Resolve title-free detail hero artwork: TMDB titleless Full/Ultra
    /// HD first, Fanart.tv textless artwork only when TMDB lacks it or
    /// Fanart is higher resolution (see TitlelessHeroArtworkService).
    func fetchTitlelessArtwork(mediaType: String, id: Int, title: String? = nil, malId: Int? = nil) async -> String? {
        guard ["movie", "series", "anime"].contains(mediaType), id > 0 else { return nil }
        let isMovie = mediaType == "movie"
        var imdbID: String?
        var tvdbID: Int?
        if isMovie {
            imdbID = (try? await TMDBService.shared.getMovieDetails(id: id))?.imdbId
        } else if let detail = try? await TMDBService.shared.getTVShowDetails(id: id) {
            imdbID = detail.externalIds?.imdbId
            tvdbID = detail.externalIds?.tvdbId
        }
        return await TitlelessHeroArtworkService.shared.firstTitlelessURL(
            cacheKey: "catalogue|\(mediaType)|\(id)|\(imdbID ?? "")|\(tvdbID.map(String.init) ?? "")",
            tmdbID: id,
            backdropPath: nil,
            isMovie: isMovie,
            isAnime: mediaType == "anime",
            title: title ?? "",
            anilistID: nil,
            malID: malId,
            imdbID: imdbID,
            tvdbID: tvdbID
        )
    }

    func fetchFanartProvider(mediaType: String, id: String) async -> Data? {
        guard mediaType == "movie" || mediaType == "tv",
              !id.isEmpty, id.utf8.count <= 32 else { return nil }
        do {
            var request = URLRequest(url: baseURL.appendingPathComponent("/api/v1/provider/fanart"))
            request.httpMethod = "POST"
            request.timeoutInterval = 10
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["mediaType": mediaType, "id": id])
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return nil }
            return data
        } catch {
            return nil
        }
    }

    func fetchTVMazeProvider(imdbID: String?, tvdbID: Int?) async -> Data? {
        var body: [String: Any] = [:]
        if let imdbID, imdbID.range(of: #"^tt[0-9]{7,12}$"#, options: .regularExpression) != nil {
            body["imdbID"] = imdbID
        } else if let tvdbID, tvdbID > 0 {
            body["tvdbID"] = tvdbID
        } else {
            return nil
        }
        do {
            var request = URLRequest(url: baseURL.appendingPathComponent("/api/v1/provider/tvmaze"))
            request.httpMethod = "POST"
            request.timeoutInterval = 12
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return nil }
            return data
        } catch {
            return nil
        }
    }

}
