//
//  SearchView.swift
//  Sora
//
//  Created by Francesco on 07/08/25.
//

import SwiftUI

enum SearchGridLayoutPolicy {
    static func columnCount(_ storedCount: Int) -> Int {
        min(max(storedCount, 1), 10)
    }
}

enum BrowsePaginationPolicy {
    static let targetPageSize = 50
    static let animeTargetPageSize = 30
    // Sparse year/genre/country filters can require more than ten small
    // provider batches before the 50-card viewport is filled.
    static let maximumAutoFillBatches = 30

    static func shouldAutoFill(
        resultCount: Int,
        hasMore: Bool,
        completedBatches: Int,
        isAnime: Bool = false
    ) -> Bool {
        resultCount < (isAnime ? animeTargetPageSize : targetPageSize)
            && hasMore
            && completedBatches < maximumAutoFillBatches
    }
}


/// Cached catalogue index for Cuevana's public movie and series listings.
/// A complete listing crawl is required before a negative match is trusted.

struct SearchView: View {
    @AppStorage("mediaColumnsPortrait") private var mediaColumnsPortrait: Int = 3
    @AppStorage("mediaColumnsLandscape") private var mediaColumnsLandscape: Int = 5
#if os(tvOS)
    @AppStorage("tvCardDensity") private var tvCardDensity = "standard"
#endif
    @AppStorage("tmdbLanguage", store: ProfileSettingsStore.active) private var selectedLanguage = "en-US"
    @AppStorage("searchHistory", store: ProfileSettingsStore.active) private var searchHistoryData: Data = Data()
    @AppStorage("searchHistorySavingEnabled", store: ProfileSettingsStore.active) private var searchHistorySavingEnabled = false

    @State private var searchText = ""
    @State private var searchResults: [TMDBSearchResult] = []
    @State private var cachedCatalogResults: [TMDBSearchResult] = []
    @State private var filterRefreshRevision = 0
    @State private var lastContentFilterSettingsSignature = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var searchFilter: SearchFilter = .all
    @State private var searchHistory: [String] = []
    @State private var showingBrowse = false
    @State private var pendingSearchTask: Task<Void, Never>?
    @State private var activeSearchTask: Task<Void, Never>?
    @State private var lastSubmittedSearchQuery = ""
    @State private var searchRequestSerial = 0
#if os(tvOS)
    @FocusState private var tvFocusedResultID: String?
    @State private var tvSearchIsVisible = false
    @State private var tvSearchPresentationGeneration = UUID()
#endif

    @StateObject private var tmdbService = TMDBService.shared
    @StateObject private var contentFilter = TMDBContentFilter.shared
    @ObservedObject private var theme = LunaTheme.shared
    @Environment(\.lunaVerticalSizeClass) var verticalSizeClass

    enum SearchFilter: String, CaseIterable {
        case all = "All"
        case movies = "Movies"
        case tvShows = "TV Shows"
        case anime = "Anime"

        var mediaTypes: [String] {
            switch self {
            case .all: return ["anime", "movie", "series"]
            case .movies: return ["movie"]
            case .tvShows: return ["series"]
            case .anime: return ["anime"]
            }
        }
    }

    var filteredResults: [TMDBSearchResult] {
        // SearchFilter is translated into mediaTypes before the server request.
        // The server owns media classification and eligibility; never post-filter
        // its returned rows by local TMDB genre/language heuristics.
        _ = filterRefreshRevision
        return cachedCatalogResults
    }

    private var columnsCount: Int {
#if os(tvOS)
        switch tvCardDensity {
        case "spacious": return 4
        case "compact": return 6
        default: return 5
        }
#elseif os(macOS)
        max(2, Int((LunaViewport.bounds.width - 280) / 190))
#else
        if UIDevice.current.userInterfaceIdiom == .pad {
            let screenWidth = UIApplication.shared.connectedScenes
                .compactMap({ ($0 as? UIWindowScene)?.screen })
                .first?.bounds.width ?? 1024

            let isLandscape = screenWidth > (UIApplication.shared.connectedScenes
                .compactMap({ ($0 as? UIWindowScene)?.screen })
                .first?.bounds.height ?? 768)
            return isLandscape ? mediaColumnsLandscape : mediaColumnsPortrait
        } else {
            return verticalSizeClass == .compact ? mediaColumnsLandscape : mediaColumnsPortrait
        }
#endif
    }

    private var searchGridColumns: [GridItem] {
#if os(tvOS)
        Array(repeating: GridItem(.flexible(), spacing: 16), count: SearchGridLayoutPolicy.columnCount(columnsCount))
#else
        // Catalogue browsing posters use the downloaded-poster grid
        // geometry, so they are the same size as downloaded posters.
        return UnifiedPosterGridLayout.columns
#endif
    }

    var body: some View {
        Group {
#if os(tvOS)
            searchContent
#else
            if #available(iOS 16.0, *) {
                NavigationStack {
                    searchContent
                }
                .tint(theme.effectiveAccentColor)
            } else {
                NavigationView {
                    searchContent
                }
                .tint(theme.effectiveAccentColor)
                .providerNavigationStyle()
            }
#endif
        }
        .background(KitsuneAppBackdrop())
        // A category change is a new server query, not a local presentation filter.
        // Clear the previous category immediately so stale results cannot appear
        // under the newly selected Anime/Movies/TV Shows category.
        .onChange(of: searchFilter) { _ in
            guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            searchResults.removeAll(keepingCapacity: true)
            cachedCatalogResults.removeAll(keepingCapacity: true)
            performSearch(force: true)
        }
    }

    private var searchContent: some View {
        ScrollView {
            LunaScrollingPageHeading("Search", large: true)
#if os(tvOS)
            if !searchResults.isEmpty {
                HStack {
                    Spacer()
                    searchFilterMenu
                }
                .padding()
            }
#else
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    SearchBarLuna(text: $searchText) {
                        performSearch(force: true)
                    }

                    if !searchResults.isEmpty {
                        searchFilterMenu
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: searchResults.isEmpty)

                browseButton
            }
            .padding()
#endif

            if isLoading && searchResults.isEmpty {
                VStack {
                    LunaLoadingIndicator()
                        .scaleEffect(1.2)

                    Text("Searching...")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.top, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage = errorMessage, searchResults.isEmpty {
                VStack {
                    Image(systemName: "exclamationmark.triangle")
                        .imageScale(.large)
                        .font(.system(size: 60))
                        .foregroundColor(.orange)

                    Text("Error")
                        .font(.title2)
                        .foregroundColor(.primary)
                        .padding(.top)

                    Text(errorMessage)
                        .font(.body)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)

                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if searchText.isEmpty {
                if searchHistory.isEmpty {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("Recent Searches")
                                .font(.headline)
                                .foregroundColor(.primary)

                            Spacer()

                             Button("Clear") {
                                clearSearchHistory()
                            }
                            .font(isTvOS ? .system(size: 26) : .caption)
                        }
                        .padding(.horizontal)
                        .padding(.top)

                        VStack(spacing: 0) {
                            ForEach(Array(searchHistory.enumerated()), id: \.offset) { index, historyItem in
                                HStack(spacing: 12) {
                                    Button(action: {
                                        searchText = historyItem
                                    }) {
                                        HStack {
                                            Image(systemName: "clock")
                                                .foregroundColor(.secondary)
                                                .font(.system(size: isTvOS ? 24 : 16))

                                            Text(historyItem)
                                                .foregroundColor(.primary)
                                                .font(.body)
                                                .multilineTextAlignment(.leading)

                                            Spacer()
                                        }
                                        .contentShape(Rectangle())
                                    }
#if os(tvOS)
                                    .buttonStyle(.bordered)
#else
                                    .buttonStyle(PlainButtonStyle())
#endif

                                    Button(action: {
                                        removeFromSearchHistory(at: index)
                                    }) {
                                        Image(systemName: "xmark")
                                            .foregroundColor(.secondary)
                                            .font(.system(size: isTvOS ? 24 : 14))
                                    }
#if os(tvOS)
                                    .buttonStyle(.bordered)
#else
                                    .buttonStyle(PlainButtonStyle())
#endif
                                }
                                .padding(.horizontal)
                                .padding(.vertical, 8)

                                if index < searchHistory.count - 1 {
                                    Divider()
                                        .padding(.leading, 40)
                                }
                            }
                        }
                        .clipped()

                        Spacer()
                    }
                }
            } else if filteredResults.isEmpty && !searchResults.isEmpty {
                VStack(spacing: 12) {
                    if contentFilter.isResolvingSelectedAudio(for: searchResults) {
                        LunaLoadingIndicator()
                            .scaleEffect(1.15)
                        Text("Checking selected audio languages…")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    } else {
                        Image(systemName: "tv.and.hifispeaker.fill")
                            .imageScale(.large)
                            .font(.system(size: 60))
                            .foregroundColor(.secondary)

                        Text("No \(searchFilter.rawValue.lowercased()) found")
                            .font(.title2)
                            .foregroundColor(.secondary)
                            .padding()

                        Text("Try adjusting your filter or search for something else")
                            .font(.body)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if searchResults.isEmpty {
                VStack {
                    Image(systemName: "questionmark.circle")
                        .imageScale(.large)
                        .font(.system(size: 60))
                        .foregroundColor(.secondary)

                    Text("No results found")
                        .font(.title2)
                        .foregroundColor(.secondary)
                        .padding()

                    Text("Try searching for a different movie or TV show")
                        .font(.body)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                LazyVGrid(
                    columns: searchGridColumns,
                    spacing: isTvOS ? 16 : UnifiedPosterGridLayout.spacing
                ) {
                    ForEach(filteredResults, id: \.stableIdentity) { result in
                        SearchResultCard(result: result)
#if os(tvOS)
                            .focused($tvFocusedResultID, equals: result.stableIdentity)
                            .accessibilityIdentifier("tv.search.result.\(result.stableIdentity)")
#endif
                    }
                }
#if os(tvOS)
                .padding(.horizontal)
#else
                // Explicit 16pt, not the unspecified system default, so
                // catalogue posters are exactly the downloaded-poster size.
                .padding(.horizontal, UnifiedPosterGridLayout.horizontalPadding)
#endif
                .padding(.top)
            }

#if os(tvOS)
            VStack(spacing: 24) {
                browseButton
            }
            .padding()
#endif
        }
        .overlay(alignment: .bottom) {
            if !searchText.isEmpty && !filteredResults.isEmpty {
                if isLoading {
                    HStack(spacing: 10) {
                        LunaLoadingIndicator()
                        Text("Updating results")
                            .font(.caption)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(24)
                    .allowsHitTesting(false)
                    .accessibilityLabel("Updating search results")
                } else if errorMessage != nil {
                    Label("Could not refresh results", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(24)
                        .allowsHitTesting(false)
                }
            }
        }
        .lunaNoScrollEdgeBlur()
        .lunaLargePageTitle("Search")
#if os(tvOS)
        .searchable(text: $searchText, prompt: "Movies & TV Shows")
        .onSubmit(of: .search) {
            performSearch(force: true)
        }
#endif
        .onChangeComp(of: searchText) { _, newValue in
            handleSearchTextChanged(newValue)
        }
        .lunaBackground()
        .background {
            browseNavigationLink
        }
        // Changing category or preferences never starts a provider search.
        // The user explicitly submits the current query with the keyboard Search key.
        .onAppear {
            lastContentFilterSettingsSignature = contentFilterSettingsSignature
#if os(tvOS)
            tvSearchIsVisible = true
            tvSearchPresentationGeneration = UUID()
#endif
            let hasSavedHistoryPreference = ProfileSettingsStore.active
                .object(forKey: "searchHistorySavingEnabled") != nil
            if !hasSavedHistoryPreference, !searchHistoryData.isEmpty {
                searchHistorySavingEnabled = true
            }
            loadSearchHistory()
        }
        .onChangeComp(of: searchHistorySavingEnabled) { _, enabled in
            guard !enabled else { return }
            searchHistory.removeAll()
            searchHistoryData = Data()
        }

        .onReceive(NotificationCenter.default.publisher(for: .activeProfileDidChange)) { _ in
            reloadSearchResultsForProfileChange()
        }
        .onDisappear {
#if os(tvOS)
            tvSearchIsVisible = false
            tvSearchPresentationGeneration = UUID()
#endif
            pendingSearchTask?.cancel()
            activeSearchTask?.cancel()
            activeSearchTask = nil
        }
    }

    private var browseButton: some View {
        Group {
#if os(iOS)
            if UIDevice.current.userInterfaceIdiom == .pad {
                Button(action: { showingBrowse = true }) {
                    browseButtonContent
                }
            } else {
                NavigationLink(destination: BrowseMediaView()) {
                    browseButtonContent
                }
            }
#else
            NavigationLink(destination: BrowseMediaView()) {
                browseButtonContent
            }
#endif
        }
#if os(tvOS)
        .buttonStyle(TVMediaCardButtonStyle())
#else
        .buttonStyle(PlainButtonStyle())
#endif
    }

    private var searchFilterMenu: some View {
        Menu {
            ForEach(SearchFilter.allCases, id: \.self) { filter in
                Button(action: {
                    searchFilter = filter
                }) {
                    HStack {
                        Text(filter.rawValue)
                        if searchFilter == filter {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
#if os(tvOS)
            HStack(spacing: 10) {
                Image(systemName: searchFilter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                Text(searchFilter == .all ? "Filter" : searchFilter.rawValue)
            }
            .font(.system(size: 28, weight: .semibold))
            .foregroundColor(.primary)
#else
            Image(systemName: searchFilter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                .font(.system(size: 20))
                .foregroundColor(theme.effectiveAccentColor)
#endif
        }
    }

    private var browseNavigationLink: some View {
        NavigationLink(
            destination: BrowseMediaView(),
            isActive: $showingBrowse
        ) {
            EmptyView()
        }
        .hidden()
    }

    private var browseButtonContent: some View {
        // New design: Liquid Glass catalogue card — gold-ring icon,
        // serif title and glass chevron under Kitsune; neutral glass
        // Real glassEffect on iOS 26 via lunaLiquidGlass.
        HStack(spacing: 14) {
            KitsuneSettingsIcon(icon: "square.grid.2x2", size: 46)

            VStack(alignment: .leading, spacing: 3) {
                Text("Browse")
                    .font(KitsuneVisualTheme.kitsune.headingFont(size: 21))
                    .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)

                Text("Movies, TV Shows & Anime catalogues")
                    .font(KitsuneVisualTheme.kitsune.descriptionFont)
                    .foregroundColor(KitsuneVisualTheme.kitsune.secondaryText)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                .frame(width: 30, height: 30)
                .lunaLiquidGlass(
                    in: Circle(),
                    tint: KitsuneVisualTheme.kitsune.accent.opacity(0.18)
                )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .lunaLiquidGlass(
            in: RoundedRectangle(cornerRadius: 24, style: .continuous),
            tint: Color(red: 0.08, green: 0.09, blue: 0.22).opacity(0.55)
        )
        // Single glass layer; gold lining is inside the glass shape
        // and morphs with it on tap.
        .shadow(
            color: KitsuneVisualTheme.kitsune.accent.opacity(0.18),
            radius: 10, x: 0, y: 5
        )
    }

    private func loadSearchHistory() {
        guard searchHistorySavingEnabled else {
            searchHistory.removeAll()
            searchHistoryData = Data()
            return
        }
        guard let decodedHistory = BackupSearchHistory.decodedQueries(from: searchHistoryData) else {
            searchHistory = []
            return
        }
        searchHistory = decodedHistory
        saveSearchHistory()
    }

    private func saveSearchHistory() {
        guard searchHistorySavingEnabled else {
            searchHistory.removeAll()
            searchHistoryData = Data()
            return
        }
#if DEBUG
        if ProcessInfo.processInfo.environment["LUNA_UI_POSTER_AUDIT"] == "1" { return }
#endif
        searchHistory = BackupSearchHistory.sanitizedQueries(searchHistory)
        if let encodedHistory = try? JSONEncoder().encode(searchHistory),
           encodedHistory.count <= BackupSearchHistory.maximumEncodedBytes {
            searchHistoryData = encodedHistory
        }
    }

    private func addToSearchHistory(_ query: String) {
        guard searchHistorySavingEnabled else { return }
        guard let trimmedQuery = BackupSearchHistory.sanitizedQueries([query]).first else { return }

        searchHistory.removeAll { $0.lowercased() == trimmedQuery.lowercased() }
        searchHistory.insert(trimmedQuery, at: 0)

        saveSearchHistory()
    }

    private func removeFromSearchHistory(at index: Int) {
        guard index < searchHistory.count else { return }
        searchHistory.remove(at: index)
        saveSearchHistory()
    }

    private func clearSearchHistory() {
        searchHistory.removeAll()
        saveSearchHistory()
    }

    private var contentFilterSettingsSignature: String {
        let defaults = ProfileSettingsStore.active
        let keys = defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix("catalog") || $0 == "filterHorror" }
            .sorted()
        let catalogValues = keys.map { key in
            "\(key)=\(String(describing: defaults.object(forKey: key) ?? "<unset>"))"
        }.joined(separator: "|")
        let dubLanguages = MyDubListDubFilter.shared.selectedLanguages.sorted().joined(separator: ",")
        // filterHorror is a content preference stored outside the catalog*
        // key namespace. Include it in the signature so a setting change
        // invalidates the in-memory Browse session and sends a fresh request.
        let filterHorror = TMDBContentFilter.shared.filterHorror
        let kidsMode = ProfileManager.shared.isKidsModeActive
        let profileID = ProfileManager.shared.activeProfileID
        let browsePreferences = BrowseFilterPreferences.load(profile: ProfileManager.shared.activeProfileID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let browseFilterData = (try? encoder.encode(browsePreferences))?.base64EncodedString() ?? ""
        return "\(profileID)|\(catalogValues)|filterHorror=\(filterHorror)|kidsMode=\(kidsMode)|myDubListSelectedLanguages=\(dubLanguages)|browseFilters=\(browseFilterData)"
    }

    private func handleCatalogFilterSettingsChange() {
        lastContentFilterSettingsSignature = contentFilterSettingsSignature
        // Updated preferences are included the next time the user submits a
        // query. Settings changes must not silently trigger provider traffic.
    }

    private func reloadSearchResultsForProfileChange() {
        pendingSearchTask?.cancel()
        pendingSearchTask = nil
        activeSearchTask?.cancel()
        activeSearchTask = nil

        searchRequestSerial += 1
        searchResults = []
        cachedCatalogResults = []
#if os(tvOS)
        tvFocusedResultID = nil
#endif
        errorMessage = nil
        isLoading = false
        lastSubmittedSearchQuery = ""
    }

    /// Editing a query only invalidates an in-flight submission. It never
    /// starts a new request; provider search begins exclusively in performSearch,
    /// which is called by the keyboard's Search submit action.
    private func handleSearchTextChanged(_ value: String) {
        let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.caseInsensitiveCompare(lastSubmittedSearchQuery) != .orderedSame else { return }

        pendingSearchTask?.cancel()
        pendingSearchTask = nil
        activeSearchTask?.cancel()
        activeSearchTask = nil
        searchRequestSerial += 1
        isLoading = false
        errorMessage = nil

        guard query.isEmpty else { return }
        searchResults = []
        cachedCatalogResults = []
#if os(tvOS)
        tvFocusedResultID = nil
#endif
        searchFilter = .all
        lastSubmittedSearchQuery = ""
    }

    /// Search providers can return the same anime through multiple title/identity
    /// matches. Prefer canonical AniList/MAL identity, then normalized anime
    /// title, and collapse movie/TV aliases by their canonical TMDB ID.
    private static func deduplicatedSearchResults(_ results: [TMDBSearchResult]) -> [TMDBSearchResult] {
        var seenMediaIDs = Set<String>()
        var seenAnimeTitles = Set<String>()
        var seenTitleYears = Set<String>()

        return results.filter { result in
            if result.isAnime {
                // An anime may also arrive through the generic TMDB TV lane.
                // Its TMDB show ID is still canonical across both search lanes.
                guard seenMediaIDs.insert("tv-" + String(result.id)).inserted else { return false }

                let identityKey: String
                if let aniListID = result.animeIdentitySeed?.anilistId, aniListID > 0 {
                    identityKey = "anime-anilist-" + String(aniListID)
                } else if let malID = result.animeIdentitySeed?.malId, malID > 0 {
                    identityKey = "anime-mal-" + String(malID)
                } else if let kitsuID = result.animeIdentitySeed?.kitsuId, kitsuID > 0 {
                    identityKey = "anime-kitsu-" + String(kitsuID)
                } else {
                    identityKey = "anime-tmdb-" + String(result.id)
                }

                guard seenMediaIDs.insert(identityKey).inserted else { return false }

                let normalizedTitle = result.displayTitle
                    .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                let year = String((result.firstAirDate ?? result.releaseDate ?? "").prefix(4))
                let animeTitleKey = normalizedTitle + "|" + year
                if !normalizedTitle.isEmpty,
                   !seenAnimeTitles.insert(animeTitleKey).inserted {
                    return false
                }
                return true
            }

            let mediaKind = result.isMovie ? "movie" : "tv"
            guard seenMediaIDs.insert(mediaKind + "-" + String(result.id)).inserted else { return false }
            let normalizedTitle = result.displayTitle
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let year = String((result.releaseDate ?? result.firstAirDate ?? "").prefix(4))
            let titleYearKey = mediaKind + "|" + normalizedTitle + "|" + year
            return normalizedTitle.isEmpty || seenTitleYears.insert(titleYearKey).inserted
        }
    }

    private func performSearch(force: Bool = false) {
        pendingSearchTask?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        if !force && query.caseInsensitiveCompare(lastSubmittedSearchQuery) == .orderedSame { return }

        searchRequestSerial += 1
        let serial = searchRequestSerial
        lastSubmittedSearchQuery = query
        let mediaTypes = searchFilter.mediaTypes
        isLoading = true
        errorMessage = nil
        activeSearchTask?.cancel()
        activeSearchTask = Task {
            let response = await LunaServerCatalogService.shared.search(
                query: query,
                mediaTypes: mediaTypes
            )
            await MainActor.run {
                guard serial == searchRequestSerial else { return }
                // TMDB and AniList/MyDubList apply the active search eligibility
                // rules before the result page is presented.
                let uniqueResults = Self.deduplicatedSearchResults(response.results)
                self.searchResults = uniqueResults
                self.cachedCatalogResults = uniqueResults
                if response.isPartial {
                    Logger.shared.log(
                        "Search returned partial server catalogue data: \(response.warnings.joined(separator: ", "))",
                        type: "Catalog"
                    )
                }
                if response.succeeded {
                    self.errorMessage = nil
                } else if response.warnings.contains(CataloguePasswordStore.lockedWarning) {
                    self.errorMessage = CataloguePasswordStore.lockedMessage
                } else {
                    self.errorMessage = "TMDB or the anime metadata provider is temporarily unavailable. Try again shortly."
                }
                self.isLoading = false
                self.activeSearchTask = nil
                if response.succeeded && !response.results.isEmpty { self.addToSearchHistory(query) }
            }
        }
    }

#if os(tvOS)
    private func restoredTVResultFocus(
        previousID: String?,
        previousResults: [TMDBSearchResult],
        nextResults: [TMDBSearchResult]
    ) -> String? {
        guard let previousID else { return nil }
        if nextResults.contains(where: { $0.stableIdentity == previousID }) {
            return previousID
        }
        guard !nextResults.isEmpty else { return nil }
        let previousIndex = previousResults.firstIndex(where: { $0.stableIdentity == previousID }) ?? 0
        return nextResults[min(previousIndex, nextResults.count - 1)].stableIdentity
    }
#endif
}

private enum BrowseMediaType: String, CaseIterable, Identifiable {
    case movie = "Movies"
    case tv = "TV Shows"
    case anime = "Anime"

    // Stable persistence identifiers must not depend on user-facing labels.
    var storageKey: String {
        switch self {
        case .movie: return "movie"
        case .tv: return "tv"
        case .anime: return "anime"
        }
    }

    static func fromStorageKey(_ value: String) -> BrowseMediaType? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "movie", "movies": return .movie
        case "tv", "tv shows", "series": return .tv
        case "anime", "animes": return .anime
        default: return nil
        }
    }

    static func available(hideMovies: Bool) -> [BrowseMediaType] {
        allCases.filter { !hideMovies || $0 != .movie }
    }

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .movie: return "film.fill"
        case .tv: return "tv.fill"
        case .anime: return "sparkles"
        }
    }

    var tmdbValue: String {
        switch self {
        case .movie:
            return "movie"
        case .tv, .anime:
            return "tv"
        }
    }

    var isAnime: Bool {
        self == .anime
    }

    var genres: [BrowseGenre] {
        switch self {
        case .movie:
            return BrowseGenre.movieGenres
        case .tv:
            return BrowseGenre.tvGenres
        case .anime:
            return BrowseGenre.animeGenres
        }
    }

    var countries: [BrowseCountry] {
        isAnime ? BrowseCountry.animeCountries : BrowseCountry.all
    }
}

private enum BrowseSort: String, CaseIterable, Identifiable {
    case popularity = "popularity.desc"
    case newest = "newest"
    case oldest = "oldest"
    case rank = "vote_average.desc"
    case title = "title.asc"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .popularity:
            return "Most Popular"
        case .newest:
            return "Newest"
        case .oldest:
            return "Oldest"
        case .rank:
            return "Rank"
        case .title:
            return "Title A-Z"
        }
    }

    func tmdbValue(for mediaType: BrowseMediaType) -> String {
        switch self {
        case .popularity:
            return "popularity.desc"
        case .newest:
            return mediaType.tmdbValue == "tv" ? "first_air_date.desc" : "primary_release_date.desc"
        case .oldest:
            return mediaType.tmdbValue == "tv" ? "first_air_date.asc" : "primary_release_date.asc"
        case .rank:
            return "vote_average.desc"
        case .title:
            return mediaType.tmdbValue == "tv" ? "name.asc" : "original_title.asc"
        }
    }

}

enum BrowseDiscoverRatingPolicy {
    static func minimumVoteCount(isRankSort: Bool, minimumRating _: Double) -> Int? {
        isRankSort ? 100 : nil
    }
}

enum BrowseAgeRating: String, Codable, CaseIterable, Identifiable {
    case all
    case general
    case teen
    case mature
    case adult

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all:
            return "Any Age Rating"
        case .general:
            return "All Ages (G / U)"
        case .teen:
            return "13+ and above (PG-13 / TV-14)"
        case .mature:
            return "15+ and above (R / TV-MA)"
        case .adult:
            return "18+ Only"
        }
    }

    func includes(_ rating: MaturityRating?, hasExplicitContent: Bool = false) -> Bool {
        guard self != .all else { return true }
        if hasExplicitContent {
            guard rating == nil || rating == .unknown || rating == .adult else { return false }
            return self == .adult
        }
        guard let rating, rating != .unknown else { return false }

        switch self {
        case .all:
            return true
        case .general:
            return rating == .general
        case .teen:
            return rating >= .teen
        case .mature:
            return rating >= .mature
        case .adult:
            return rating >= .adult
        }
    }
}

enum BrowseAnimeClassifier {
    private static let originCountries: Set<String> = ["JP", "CN", "KR", "TW"]
    private static let originalLanguages: Set<String> = ["ja", "zh", "ko"]

    private enum Classification: Equatable {
        case anime
        case nonAnime

        case unknownAnimation
    }

    static func isAnime(_ result: TMDBSearchResult) -> Bool {
        // Browse already queries TV animation with anime country/language
        // constraints. Some TMDB rows omit originCountry/originalLanguage;
        // classify those as unknown animation rather than silently dropping
        // every result from an otherwise valid Anime Browse page.
        classification(for: result) != .nonAnime
    }

    static func shouldIncludeInTV(_ result: TMDBSearchResult) -> Bool {
        // Do not discard animation rows from the TV catalog when TMDB omits
        // both originCountry and originalLanguage. Only exclude confirmed anime;
        // incomplete metadata must not collapse the TV catalog to a few titles.
        classification(for: result) != .anime
    }

    private static func classification(for result: TMDBSearchResult) -> Classification {
        if result.isAnimeHint == true {
            return .anime
        }
        guard result.mediaType == "tv" else { return .nonAnime }

        guard result.genreIds?.contains(16) == true else { return .nonAnime }

        if let origins = result.originCountry, !origins.isEmpty {
            return origins.contains(where: originCountries.contains) ? .anime : .nonAnime
        }

        if let language = result.originalLanguage?.lowercased(), !language.isEmpty {
            return originalLanguages.contains(language) ? .anime : .nonAnime
        }

        // TMDB often omits originCountry/originalLanguage. Keep the row
        // eligible for both browse surfaces until its origin is verified:
        // Anime Browse is already constrained to animation, while TV Browse
        // must not silently lose every metadata-incomplete animated series.
        return .unknownAnimation
    }
}

struct BrowseFilterConfiguration: Codable, Equatable {
    var selectedGenreKeys: [String]
    var excludedGenreKeys: [String]
    var selectedYears: [Int]
    var excludedYears: [Int]
    var selectedCountryCodes: [String]
    var sortRawValue: String
    var minimumRating: Double
    var ageRatingRawValue: String
    var showsUpcomingOnly: Bool? = nil

    func sanitized(
        validGenreKeys: Set<String>,
        validCountryCodes: Set<String>,
        validYearRange: ClosedRange<Int>
    ) -> BrowseFilterConfiguration {
        let selectedGenres = Set(selectedGenreKeys).intersection(validGenreKeys)
        let excludedGenres = Set(excludedGenreKeys)
            .intersection(validGenreKeys)
            .subtracting(selectedGenres)
        let selectedYearSet = Set(selectedYears.filter(validYearRange.contains))
        let excludedYearSet = Set(excludedYears.filter(validYearRange.contains))
            .subtracting(selectedYearSet)
        let countries = Set(selectedCountryCodes.map { $0.uppercased() })
            .intersection(validCountryCodes)
        let boundedMinimumRating = minimumRating.isFinite
            ? min(max(minimumRating, 0), 10)
            : 0

        return BrowseFilterConfiguration(
            selectedGenreKeys: selectedGenres.sorted(),
            excludedGenreKeys: excludedGenres.sorted(),
            selectedYears: selectedYearSet.sorted(),
            excludedYears: excludedYearSet.sorted(),
            selectedCountryCodes: countries.sorted(),
            sortRawValue: BrowseSort(rawValue: sortRawValue)?.rawValue ?? BrowseSort.popularity.rawValue,
            minimumRating: boundedMinimumRating,
            ageRatingRawValue: BrowseAgeRating(rawValue: ageRatingRawValue)?.rawValue ?? BrowseAgeRating.all.rawValue,
            showsUpcomingOnly: showsUpcomingOnly
        )
    }
}

struct BrowseFilterPreferences: Codable, Equatable {
    static let storageKey = "browseFilterPreferences"

    let mediaTypeRawValue: String
    let configurationsByMediaType: [String: BrowseFilterConfiguration]

    private enum CodingKeys: String, CodingKey {
        case mediaTypeRawValue
        case configurationsByMediaType
        case selectedGenreKeys
        case excludedGenreKeys
        case selectedYears
        case excludedYears
        case selectedCountryCode
        case sortRawValue
        case minimumRating
        case animeAgeRatingRawValue
    }

    init(
        mediaTypeRawValue: String,
        configurationsByMediaType: [String: BrowseFilterConfiguration]
    ) {
        self.mediaTypeRawValue = mediaTypeRawValue
        self.configurationsByMediaType = configurationsByMediaType
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let storedMediaType = try container.decodeIfPresent(String.self, forKey: .mediaTypeRawValue)
            ?? BrowseMediaType.movie.storageKey
        mediaTypeRawValue = BrowseMediaType.fromStorageKey(storedMediaType)?.storageKey
            ?? storedMediaType.lowercased()

        if let configurations = try container.decodeIfPresent(
            [String: BrowseFilterConfiguration].self,
            forKey: .configurationsByMediaType
        ) {
            // Migrate old display-label keys ("Movies", "TV Shows", "Anime")
            // to stable lowercase keys without losing any saved category.
            var normalized: [String: BrowseFilterConfiguration] = [:]
            for key in configurations.keys.sorted() {
                guard let configuration = configurations[key] else { continue }
                if let mediaType = BrowseMediaType.fromStorageKey(key) {
                    let canonical = mediaType.storageKey
                    if normalized[canonical] == nil || key == canonical {
                        normalized[canonical] = configuration
                    }
                } else {
                    normalized[key] = configuration
                }
            }
            configurationsByMediaType = normalized
            return
        }

        let legacyCountry = try container.decodeIfPresent(String.self, forKey: .selectedCountryCode) ?? ""
        let legacyAgeRating = try container.decodeIfPresent(String.self, forKey: .animeAgeRatingRawValue)
        let excludesAdultAnime = legacyAgeRating == "excludeAdults"
        let legacyMediaTypeKey = BrowseMediaType.fromStorageKey(mediaTypeRawValue)?.storageKey ?? mediaTypeRawValue
        var migrated: [String: BrowseFilterConfiguration] = [
            legacyMediaTypeKey: BrowseFilterConfiguration(
                selectedGenreKeys: try container.decodeIfPresent([String].self, forKey: .selectedGenreKeys) ?? [],
                excludedGenreKeys: try container.decodeIfPresent([String].self, forKey: .excludedGenreKeys) ?? [],
                selectedYears: try container.decodeIfPresent([Int].self, forKey: .selectedYears) ?? [],
                excludedYears: try container.decodeIfPresent([Int].self, forKey: .excludedYears) ?? [],
                selectedCountryCodes: legacyCountry.isEmpty ? [] : [legacyCountry],
                sortRawValue: try container.decodeIfPresent(String.self, forKey: .sortRawValue)
                    ?? BrowseSort.popularity.rawValue,
                minimumRating: try container.decodeIfPresent(Double.self, forKey: .minimumRating) ?? 0,
                ageRatingRawValue: legacyMediaTypeKey == BrowseMediaType.anime.storageKey && excludesAdultAnime
                    ? BrowseAgeRating.mature.rawValue
                    : BrowseAgeRating.all.rawValue
            )
        ]
        if excludesAdultAnime, legacyMediaTypeKey != BrowseMediaType.anime.storageKey {
            migrated[BrowseMediaType.anime.storageKey] = BrowseFilterConfiguration(
                selectedGenreKeys: [],
                excludedGenreKeys: [],
                selectedYears: [],
                excludedYears: [],
                selectedCountryCodes: ["JP"],
                sortRawValue: BrowseSort.popularity.rawValue,
                minimumRating: 0,
                ageRatingRawValue: BrowseAgeRating.mature.rawValue
            )
        }
        configurationsByMediaType = migrated
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mediaTypeRawValue, forKey: .mediaTypeRawValue)
        try container.encode(configurationsByMediaType, forKey: .configurationsByMediaType)
    }

    static func load(profile id: UUID) -> BrowseFilterPreferences? {
        guard let data = ProfileSettingsStore.shared.store(for: id).data(forKey: storageKey) else {
            return nil
        }
        return try? JSONDecoder().decode(BrowseFilterPreferences.self, from: data)
    }
}

private struct BrowseGenre: Identifiable, Hashable {
    let id: String
    let name: String
    let tmdbGenreID: Int?
    let keyword: String?

    init(id: Int, name: String) {
        self.id = "tmdb-\(id)"
        self.name = name
        self.tmdbGenreID = id
        self.keyword = nil
    }

    init(animeGenre name: String) {
        let key = name.lowercased().replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "'", with: "")
        self.id = "anime-genre-\(key)"
        self.name = name
        self.tmdbGenreID = nil
        self.keyword = nil
    }

    // TMDB groups TV fantasy and science-fiction under genre 10765.
    // Keep the choices independently selectable in the Browse UI.
    init(tvGenre name: String, tmdbGenreID: Int? = 10765) {
        let key = name.lowercased().replacingOccurrences(of: " ", with: "-")
        self.id = "tv-genre-\(key)"
        self.name = name
        self.tmdbGenreID = tmdbGenreID
        self.keyword = nil
    }

    init(keyword: String, name: String) {
        self.id = "keyword-\(keyword)"
        self.name = name
        self.tmdbGenreID = nil
        self.keyword = keyword
    }

    static let movieGenres: [BrowseGenre] = [
        BrowseGenre(id: 28, name: "Action"),
        BrowseGenre(id: 12, name: "Adventure"),
        BrowseGenre(id: 16, name: "Animation"),
        BrowseGenre(id: 35, name: "Comedy"),
        BrowseGenre(id: 80, name: "Crime"),
        BrowseGenre(id: 99, name: "Documentary"),
        BrowseGenre(id: 18, name: "Drama"),
        BrowseGenre(id: 10751, name: "Family"),
        BrowseGenre(id: 14, name: "Fantasy"),
        BrowseGenre(id: 36, name: "History"),
        BrowseGenre(id: 27, name: "Horror"),
        BrowseGenre(id: 10402, name: "Music"),
        BrowseGenre(id: 9648, name: "Mystery"),
        BrowseGenre(id: 10749, name: "Romance"),
        BrowseGenre(id: 878, name: "Sci-Fi"),
        BrowseGenre(id: 10770, name: "TV Movie"),
        BrowseGenre(id: 53, name: "Thriller"),
        BrowseGenre(id: 10752, name: "War"),
        BrowseGenre(id: 37, name: "Western")
    ]

    static let tvGenres: [BrowseGenre] = [
        BrowseGenre(tvGenre: "Action", tmdbGenreID: nil),
        BrowseGenre(tvGenre: "Adventure", tmdbGenreID: nil),
        BrowseGenre(id: 16, name: "Animation"),
        BrowseGenre(id: 35, name: "Comedy"),
        BrowseGenre(id: 80, name: "Crime"),
        BrowseGenre(id: 99, name: "Documentary"),
        BrowseGenre(id: 18, name: "Drama"),
        BrowseGenre(id: 10751, name: "Family"),
        BrowseGenre(id: 10762, name: "Kids"),
        BrowseGenre(id: 9648, name: "Mystery"),
        BrowseGenre(id: 10763, name: "News"),
        BrowseGenre(id: 10764, name: "Reality"),
        BrowseGenre(tvGenre: "Fantasy"),
        BrowseGenre(tvGenre: "Sci-Fi"),
        BrowseGenre(id: 10766, name: "Soap"),
        BrowseGenre(id: 10767, name: "Talk"),
        BrowseGenre(id: 10768, name: "War & Politics"),
        BrowseGenre(tvGenre: "History", tmdbGenreID: nil),
        BrowseGenre(tvGenre: "Romance", tmdbGenreID: nil),
        BrowseGenre(id: 37, name: "Western")
    ]

    // AniList genre taxonomy, matched only against AniList anime metadata on the server.
    static let animeGenres: [BrowseGenre] = [
        BrowseGenre(animeGenre: "Action"),
        BrowseGenre(animeGenre: "Adventure"),
        BrowseGenre(animeGenre: "Avant Garde"),
        BrowseGenre(animeGenre: "Award Winning"),
        BrowseGenre(animeGenre: "Boys' Love"),
        BrowseGenre(animeGenre: "Comedy"),
        BrowseGenre(animeGenre: "Drama"),
        BrowseGenre(animeGenre: "Ecchi"),
        BrowseGenre(animeGenre: "Fantasy"),
        BrowseGenre(animeGenre: "Girls' Love"),
        BrowseGenre(animeGenre: "Gourmet"),
        BrowseGenre(animeGenre: "Horror"),
        BrowseGenre(animeGenre: "Historical"),
        // AniList classifies Isekai as a tag rather than a genre. The keyword
        // initializer routes include/exclude selections to tag_in/tag_not_in.
        BrowseGenre(keyword: "Isekai", name: "Isekai"),
        BrowseGenre(keyword: "Harem", name: "Harem"),
        BrowseGenre(animeGenre: "Josei"),
        BrowseGenre(animeGenre: "Mahou Shoujo"),
        BrowseGenre(animeGenre: "Mythology"),
        BrowseGenre(animeGenre: "Mecha"),
        BrowseGenre(animeGenre: "Music"),
        BrowseGenre(animeGenre: "Mystery"),
        BrowseGenre(animeGenre: "Psychological"),
        BrowseGenre(animeGenre: "Romance"),
        BrowseGenre(animeGenre: "Sci-Fi"),
        BrowseGenre(animeGenre: "Slice of Life"),
        BrowseGenre(animeGenre: "Sports"),
        BrowseGenre(animeGenre: "Supernatural"),
        BrowseGenre(animeGenre: "Super Power"),
        BrowseGenre(animeGenre: "Shounen"),
        BrowseGenre(animeGenre: "School"),
        BrowseGenre(animeGenre: "Vampire"),
        BrowseGenre(animeGenre: "Anime Movies"),
        BrowseGenre(animeGenre: "Suspense"),
        BrowseGenre(animeGenre: "Thriller"),
    ]
}

private struct BrowseCountry: Identifiable, Hashable {
    let code: String
    let name: String

    var id: String { code }

    static let all: [BrowseCountry] = [
        BrowseCountry(code: "US", name: "United States"),
        BrowseCountry(code: "JP", name: "Japan"),
        BrowseCountry(code: "KR", name: "South Korea"),
        BrowseCountry(code: "GB", name: "United Kingdom"),
        BrowseCountry(code: "CA", name: "Canada"),
        BrowseCountry(code: "FR", name: "France"),
        BrowseCountry(code: "DE", name: "Germany"),
        BrowseCountry(code: "CN", name: "China"),
        BrowseCountry(code: "IN", name: "India"),
        BrowseCountry(code: "ES", name: "Spain"),
        BrowseCountry(code: "MX", name: "Mexico"),
        BrowseCountry(code: "BR", name: "Brazil"),
        BrowseCountry(code: "AU", name: "Australia"),
        BrowseCountry(code: "TH", name: "Thailand")
    ]

    static let animeCountries: [BrowseCountry] = [
        BrowseCountry(code: "JP", name: "Japan"),
        BrowseCountry(code: "CN", name: "China"),
        BrowseCountry(code: "KR", name: "South Korea"),
        BrowseCountry(code: "TW", name: "Taiwan")
    ]
}

struct BrowseMediaView: View {
    private let settingsOnly: Bool
    /// Every visible Browse/Browsing Filters page is pushed
    /// (NavigationLink from Search or Settings), so its back
    /// button is installed deterministically, never probed. Only
    /// the hidden catalogue preload host opts out, so its toolbar
    /// item can never surface on a root screen.
    private let showsBackButton: Bool
    @AppStorage("mediaColumnsPortrait") private var mediaColumnsPortrait: Int = 3
    @AppStorage("mediaColumnsLandscape") private var mediaColumnsLandscape: Int = 5
#if os(tvOS)
    @AppStorage("tvCardDensity") private var tvCardDensity = "standard"
#endif
    @AppStorage("tmdbLanguage", store: ProfileSettingsStore.active) private var selectedLanguage = "en-US"
    @AppStorage("hideMoviesBrowsingSection") private var hideMoviesBrowsingSection = false

    @State private var mediaType: BrowseMediaType
    // Segmented selector pill motion: drag start segment + finger
    // translation while scrubbing, and a brief stretch pulse on tap.
    // `mediaType` itself is NOT touched during a drag (see
    // mediaTypeScrubGesture): it commits once, on release.
    @State private var mediaTypeDragStartIndex: Int? = nil
    @State private var mediaTypeDragTranslation: CGFloat = 0
    @State private var mediaTypePillStretching = false
    // A touch that starts vertical-dominant is a page scroll, not a
    // scrub: once it is clearly vertical it must never activate the
    // pill later in the same touch.
    @State private var mediaTypeDragRejected = false
    // Watchdog for gesture cancellation (scroll view / system takes
    // the touch): GestureState resets even when DragGesture.onEnded
    // is never called, so a cancelled drag cannot leave the pill
    // stranded away from the committed selection.
    @GestureState private var mediaTypeDragTouching = false
    // The segment Buttons sit under the scrub gesture; without this,
    // the button under the finger can fire on touch-up and override
    // the snap target the drag just committed (pill "returns on its
    // own"). Suppressed while scrubbing and briefly after release.
    @State private var mediaTypeSuppressTapUntil: Date? = nil
    @State private var filterConfigurations: [BrowseMediaType: BrowseFilterConfiguration]
    @State private var showingFilters = false
    @State private var expandedFilterMenu: String?
    @State private var results: [TMDBSearchResult] = []
    // Keep an independent in-memory session for each Browse category. Switching
    // TV/Anime/Movies restores already-loaded pages immediately instead of
    // issuing the same catalogue requests again.
    @StateObject private var browseSessionCache = BrowseSessionCache.shared
    // Retain server pages for pagination and per-category session caching.
    @State private var unfilteredResults: [TMDBSearchResult] = []
    @State private var currentPage = 1
    @State private var hasMorePages = true
    @State private var emptyAutoFillBatches = 0
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var requestSerial = 0
    @State private var loadTask: Task<Void, Never>?
    @State private var activeBrowseLoadPage: Int?
    @State private var activeBrowseLoadReplacesResults = false
    @State private var interruptedBrowseLoad: (page: Int, replacing: Bool)?
    @State private var failedBrowseLoad: (page: Int, replacing: Bool)?
    @State private var browseQueryGeneration = UUID()
    @State private var lastBrowseCatalogSettingsSignature = ""
    /// Identity of the load currently in flight (preference signature +
    /// page). A second trigger for the identical load — preference
    /// notification, UserDefaults change and the explicit reload can all
    /// fire for one edit — must join it, not cancel and restart it.
    @State private var activeBrowseLoadSignature: String?
    /// Preference signature the currently displayed results were actually
    /// fetched under. Retained results keep their old signature while a
    /// newer-preference load runs or after it fails, so they are never
    /// saved/restored as if they already matched the new preferences.
    @State private var displayedBrowseSignature: String?
    @State private var displayedBrowseMediaType: BrowseMediaType?

    @State private var filterOwner: UUID

    @State private var profileAppliedMediaType: BrowseMediaType?

    @StateObject private var tmdbService = TMDBService.shared
    @StateObject private var contentFilter = TMDBContentFilter.shared
    @ObservedObject private var theme = LunaTheme.shared
    @Environment(\.lunaVerticalSizeClass) private var verticalSizeClass

    private struct RestoredBrowseFilters {
        let mediaType: BrowseMediaType
        let configurations: [BrowseMediaType: BrowseFilterConfiguration]
    }

    private struct BrowseSessionSnapshot {
        let signature: String
        let results: [TMDBSearchResult]
        let unfilteredResults: [TMDBSearchResult]
        let currentPage: Int
        let hasMorePages: Bool
    }

    @MainActor
    private final class BrowseSessionCache: ObservableObject {
        static let shared = BrowseSessionCache()
        @Published var sessions: [BrowseMediaType: BrowseSessionSnapshot] = [:]
    }

    private func browseSessionSignature(
        for mediaType: BrowseMediaType,
        configuration: BrowseFilterConfiguration
    ) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let filterData = (try? encoder.encode(configuration)).map {
            $0.base64EncodedString()
        } ?? ""
        return [
            ProfileManager.shared.activeProfileID.uuidString,
            mediaType.rawValue,
            selectedLanguage,
            browseCatalogSettingsSignature,
            filterData
        ].joined(separator: "|")
    }

    private func browseLoadSignature(page: Int, replacing: Bool) -> String {
        let configuration = filterConfigurations[mediaType]
            ?? Self.defaultConfiguration(for: mediaType)
        return browseSessionSignature(for: mediaType, configuration: configuration)
            + "|page=\(page)|replacing=\(replacing)"
    }

    private func saveBrowseSession(for mediaType: BrowseMediaType) {
        let configuration = filterConfigurations[mediaType]
            ?? Self.defaultConfiguration(for: mediaType)
        guard !results.isEmpty || !unfilteredResults.isEmpty else { return }
        // Label the snapshot with the preferences these results were
        // fetched under, not whatever is selected now: after a failed
        // preference reload the retained (stale) page must not be saved
        // as the new-preference catalogue.
        let signature = displayedBrowseMediaType == mediaType
            ? (displayedBrowseSignature
                ?? browseSessionSignature(for: mediaType, configuration: configuration))
            : browseSessionSignature(for: mediaType, configuration: configuration)
        browseSessionCache.sessions[mediaType] = BrowseSessionSnapshot(
            signature: signature,
            results: results,
            unfilteredResults: unfilteredResults,
            currentPage: currentPage,
            hasMorePages: hasMorePages
        )
    }

    private func restoreBrowseSession(for mediaType: BrowseMediaType) -> Bool {
        let configuration = filterConfigurations[mediaType]
            ?? Self.defaultConfiguration(for: mediaType)
        guard let cached = browseSessionCache.sessions[mediaType],
              cached.signature == browseSessionSignature(for: mediaType, configuration: configuration),
              !cached.results.isEmpty else {
            browseSessionCache.sessions.removeValue(forKey: mediaType)
            return false
        }

        results = cached.results
        unfilteredResults = cached.unfilteredResults
        currentPage = cached.currentPage
        hasMorePages = cached.hasMorePages
        displayedBrowseSignature = cached.signature
        displayedBrowseMediaType = mediaType
        isLoading = false
        errorMessage = nil
        failedBrowseLoad = nil
        interruptedBrowseLoad = nil
        return true
    }

    private var browseCatalogSettingsSignature: String {
        let defaults = ProfileSettingsStore.active
        let keys = defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix("catalog") }
            .sorted()
        let catalogValues = keys.map { key in
            "\(key)=\(String(describing: defaults.object(forKey: key) ?? "<unset>"))"
        }.joined(separator: "|")
        let dubLanguages = MyDubListDubFilter.shared.selectedLanguages.sorted().joined(separator: ",")
        // These profile content settings are read by currentPreferences but
        // live outside the catalog* key namespace. Include them so changing
        // them invalidates the saved Browse session and forces a new request.
        let filterHorror = TMDBContentFilter.shared.filterHorror
        let kidsMode = ProfileManager.shared.isKidsModeActive
        let profileID = ProfileManager.shared.activeProfileID
        let browsePreferences = BrowseFilterPreferences.load(profile: ProfileManager.shared.activeProfileID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let browseFilterData = (try? encoder.encode(browsePreferences))?.base64EncodedString() ?? ""
        return "\(profileID)|\(catalogValues)|filterHorror=\(filterHorror)|kidsMode=\(kidsMode)|myDubListSelectedLanguages=\(dubLanguages)|browseFilters=\(browseFilterData)"
    }

    private func handleBrowseCatalogSettingsChange(metadataOnly: Bool = false) {
        guard !settingsOnly else {
            lastBrowseCatalogSettingsSignature = browseCatalogSettingsSignature
            return
        }
        if metadataOnly {
            // A provider lookup completed after the initial metadata deadline.
            // Re-run the current page with warmed caches; this is not a user
            // preference change and must not be discarded by the signature guard.
            reloadResults()
            return
        }
        let signature = browseCatalogSettingsSignature
        guard signature != lastBrowseCatalogSettingsSignature else { return }
        lastBrowseCatalogSettingsSignature = signature

        // The Settings screen owns a separate BrowseMediaView instance. It
        // persists its TV/Anime genre selections and broadcasts a change, but
        // this already-open Browse view previously refreshed using its stale
        // in-memory filterConfigurations. Reload the profile snapshot before
        // issuing the live TMDB/AniList request so each media type sends its own latest
        // includeGenre/excludeGenre values to the provider.
        let restored = Self.restoredFilters(for: filterOwner)
        filterConfigurations = restored.configurations
        reloadResults()
    }

    private static func defaultConfiguration(for mediaType: BrowseMediaType) -> BrowseFilterConfiguration {
        let selectedGenres: [String]
        let excludedGenres: [String]
        switch mediaType {
        case .movie:
            selectedGenres = ["tmdb-14"] // Fantasy
            excludedGenres = ["tmdb-99", "tmdb-10402", "tmdb-37"] // Documentary, Music, Western
        case .tv:
            // Keep Browse broad by default. Genre constraints are user-selected
            // refinements, not mandatory defaults that hide most TMDB series.
            selectedGenres = []
            excludedGenres = []
        case .anime:
            // Harem is excluded by default to preserve the standing content
            // preference, but remains user-controllable through Include/Exclude.
            selectedGenres = []
            excludedGenres = ["keyword-harem"]
        }

        let defaultMinimumRating: Double
        switch mediaType {
        case .movie: defaultMinimumRating = 6
        case .tv, .anime: defaultMinimumRating = 0
        }

        return BrowseFilterConfiguration(
            selectedGenreKeys: selectedGenres,
            excludedGenreKeys: excludedGenres,
            selectedYears: [],
            excludedYears: [],
            selectedCountryCodes: [],
            sortRawValue: BrowseSort.newest.rawValue,
            minimumRating: defaultMinimumRating,
            ageRatingRawValue: BrowseAgeRating.all.rawValue
        )
    }

    private static func migratingPreviousDefault(
        _ configuration: BrowseFilterConfiguration,
        for mediaType: BrowseMediaType
    ) -> BrowseFilterConfiguration {
        let broadDefault = defaultConfiguration(for: mediaType)
        var previousDefault = broadDefault
        previousDefault.minimumRating = 6
        if mediaType == .tv {
            previousDefault.selectedGenreKeys = ["tmdb-10765"]
            previousDefault.excludedGenreKeys = [
                "tmdb-99", "tmdb-10762", "tmdb-10763",
                "tmdb-10764", "tmdb-10767", "tmdb-37"
            ]
        }
        if configuration == previousDefault { return broadDefault }

        // Migrate the restrictive defaults used by the previous Browse build.
        // They were automatically selected, not a user request to limit every
        // TV shelf to Fantasy+Sci-Fi or to hide Isekai/Slice-of-Life/Harem/Music.
        var migrated = configuration
        if mediaType == .tv,
           Set(configuration.selectedGenreKeys) == Set(["tmdb-14", "tmdb-878"]),
           Set(configuration.excludedGenreKeys) == Set(["tmdb-99", "tmdb-10762", "tmdb-10763"]) {
            // Preserve a user's year/country/rating/sort choices while removing
            // the old automatically-selected genre gates that hid most series.
            migrated.selectedGenreKeys = []
            migrated.excludedGenreKeys = []
        }
        if mediaType == .anime,
           configuration.selectedGenreKeys.isEmpty,
           Set(configuration.excludedGenreKeys) == Set([
               "tmdb-10762", "keyword-isekai", "keyword-slice of life",
               "keyword-harem", "keyword-music"
           ]) {
            // Remove the previous broad app-imposed exclusions while retaining
            // the user's standing Harem exclusion.
            migrated.excludedGenreKeys = ["keyword-harem"]
        }
        return migrated
    }

    private static func sanitizedConfiguration(
        _ configuration: BrowseFilterConfiguration,
        for mediaType: BrowseMediaType
    ) -> BrowseFilterConfiguration {
        return configuration.sanitized(
            validGenreKeys: Set(mediaType.genres.map(\.id)),
            validCountryCodes: Set(mediaType.countries.map(\.code)),
            validYearRange: AppCalendar.mediaYearRange()
        )
    }

    private static func restoredFilters(for profile: UUID) -> RestoredBrowseFilters {
        let preferences = BrowseFilterPreferences.load(profile: profile)
        let restoredMediaType = preferences
            .flatMap { BrowseMediaType.fromStorageKey($0.mediaTypeRawValue) }
            ?? .movie

        var configurations: [BrowseMediaType: BrowseFilterConfiguration] = [:]
        for mediaType in BrowseMediaType.allCases {
            let stored = preferences?.configurationsByMediaType[mediaType.storageKey]
                ?? preferences?.configurationsByMediaType[mediaType.rawValue]
                ?? defaultConfiguration(for: mediaType)
            let migrated = migratingPreviousDefault(stored, for: mediaType)
            configurations[mediaType] = sanitizedConfiguration(migrated, for: mediaType)
        }

        return RestoredBrowseFilters(
            mediaType: restoredMediaType,
            configurations: configurations
        )
    }

    init(settingsOnly: Bool = false, preloadMediaType: String? = nil, showsBackButton: Bool = true) {
        self.settingsOnly = settingsOnly
        self.showsBackButton = showsBackButton
        let owner = ProfileManager.shared.activeProfileID
        let restored = Self.restoredFilters(for: owner)
        let initialType = preloadMediaType.flatMap { BrowseMediaType.fromStorageKey($0) } ?? restored.mediaType

        _filterOwner = State(initialValue: owner)
        _mediaType = State(initialValue: initialType)
        _filterConfigurations = State(initialValue: restored.configurations)
    }

    private var currentFilters: BrowseFilterConfiguration {
        filterConfigurations[mediaType] ?? Self.defaultConfiguration(for: mediaType)
    }

    private var selectedGenreKeys: Set<String> { Set(currentFilters.selectedGenreKeys) }
    private var excludedGenreKeys: Set<String> { Set(currentFilters.excludedGenreKeys) }
    private var selectedYears: Set<Int> { Set(currentFilters.selectedYears) }
    private var excludedYears: Set<Int> { Set(currentFilters.excludedYears) }
    private var selectedCountryCodes: Set<String> { Set(currentFilters.selectedCountryCodes) }
    private var sort: BrowseSort { BrowseSort(rawValue: currentFilters.sortRawValue) ?? .popularity }

    /// Re-sort the complete set of pages already received by the client.
    /// A later page may contain a newer release than an earlier page, so the
    /// visible grid must not rely solely on provider page order.
    private var chronologicallyOrderedResults: [TMDBSearchResult] {
        guard sort == .newest || sort == .oldest else { return results }
        let ascending = (currentFilters.showsUpcomingOnly ?? false) || sort == .oldest
        // Decorate-sort: each date key is derived and validated once
        // per title, not once per comparison.
        let decorated = results.enumerated().map { offset, result -> (offset: Int, dateKey: String?, result: TMDBSearchResult) in
            let raw = mediaType.tmdbValue == "tv" || mediaType.isAnime
                ? (result.firstAirDate ?? result.releaseDate)
                : (result.releaseDate ?? result.firstAirDate)
            var dateKey: String?
            if let raw, raw.count >= 4 {
                let key = String(raw.prefix(10))
                let characters = Array(key)
                let isYear = characters.count == 4
                    && characters.allSatisfy(\.isNumber)
                let isFullDate = characters.count == 10
                    && characters[4] == "-" && characters[7] == "-"
                    && characters.enumerated().allSatisfy {
                        $0.offset == 4 || $0.offset == 7 || $0.element.isNumber
                    }
                if isYear || isFullDate {
                    dateKey = key
                }
            }
            return (offset, dateKey, result)
        }
        return decorated.sorted { left, right in
            switch (left.dateKey, right.dateKey) {
            case let (lhs?, rhs?) where lhs != rhs:
                return ascending ? lhs < rhs : lhs > rhs
            case (_?, nil): return true
            case (nil, _?): return false
            default: return left.offset < right.offset
            }
        }.map(\.result)
    }
    private var minimumRating: Double { currentFilters.minimumRating }
    private var ageRating: BrowseAgeRating {
        BrowseAgeRating(rawValue: currentFilters.ageRatingRawValue) ?? .all
    }

    private var columnsCount: Int {
#if os(tvOS)
        switch tvCardDensity {
        case "spacious": return 4
        case "compact": return 6
        default: return 5
        }
#elseif os(macOS)
        max(2, Int((LunaViewport.bounds.width - 280) / 190))
#else
        if UIDevice.current.userInterfaceIdiom == .pad {
            let screen = UIApplication.shared.connectedScenes
                .compactMap({ ($0 as? UIWindowScene)?.screen })
                .first
            let width = screen?.bounds.width ?? 1024
            let height = screen?.bounds.height ?? 768
            return width > height ? mediaColumnsLandscape : mediaColumnsPortrait
        } else {
            return verticalSizeClass == .compact ? mediaColumnsLandscape : mediaColumnsPortrait
        }
#endif
    }

    private var gridColumns: [GridItem] {
#if os(tvOS)
        Array(repeating: GridItem(.flexible(), spacing: 16), count: SearchGridLayoutPolicy.columnCount(columnsCount))
#else
        // Catalogue browsing posters use the downloaded-poster grid
        // geometry, so they are the same size as downloaded posters.
        return UnifiedPosterGridLayout.columns
#endif
    }

    private var availableYears: [Int] {
        Array(AppCalendar.mediaYearRange().reversed())
    }

    private var selectedGenreName: String {
        let selectedNames = mediaType.genres
            .filter { selectedGenreKeys.contains($0.id) }
            .map(\.name)
        return selectionSummary(values: selectedNames, emptyTitle: mediaType.isAnime ? "Any Anime Genre" : "Any Genre")
    }

    private var excludedGenreName: String {
        let excludedNames = mediaType.genres
            .filter { excludedGenreKeys.contains($0.id) }
            .map(\.name)
        return selectionSummary(values: excludedNames, emptyTitle: "None")
    }

    private var selectedYearName: String {
        let years = selectedYears
            .sorted(by: >)
            .map(String.init)
        let summary = selectionSummary(values: years, emptyTitle: "Any Year")
        return currentFilters.showsUpcomingOnly == true ? "Upcoming" : summary
    }

    private var excludedYearName: String {
        let years = excludedYears
            .sorted(by: >)
            .map(String.init)
        return selectionSummary(values: years, emptyTitle: "None")
    }

    private var selectedCountryName: String {
        let countryNames = mediaType.countries
            .filter { selectedCountryCodes.contains($0.code) }
            .map(\.name)
        return selectionSummary(values: countryNames, emptyTitle: "Any Country")
    }

    private var hasActiveFilters: Bool {
        !selectedGenreKeys.isEmpty
            || !excludedGenreKeys.isEmpty
            || !selectedYears.isEmpty
            || !excludedYears.isEmpty
            || !selectedCountryCodes.isEmpty
            || sort != .popularity
            || minimumRating > 0
            || ageRating != .all
            || currentFilters.showsUpcomingOnly == true
    }

    private var activeFilterCount: Int {
        var count = 0
        if !selectedGenreKeys.isEmpty { count += 1 }
        if !excludedGenreKeys.isEmpty { count += 1 }
        if !selectedYears.isEmpty { count += 1 }
        if !excludedYears.isEmpty { count += 1 }
        if !selectedCountryCodes.isEmpty { count += 1 }
        if sort != .popularity { count += 1 }
        if minimumRating > 0 { count += 1 }
        if ageRating != .all { count += 1 }
        if currentFilters.showsUpcomingOnly == true { count += 1 }
        return count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                LunaScrollingPageHeading(
                    settingsOnly ? "Browsing Filters" : "Browse",
                    large: !settingsOnly,
                    horizontalPadding: 0
                )
                if settingsOnly {
                    filterPanel
                } else {
                    mediaTypeSelector
                }

                if !settingsOnly {
                    // Content swaps instantly (no crossfade overlap of
                    // posters/text); only the selector pill animates.
                    Group {
                    if isLoading && results.isEmpty {
                        loadingState
                    } else if let errorMessage, results.isEmpty {
                        errorState(errorMessage)
                    } else if results.isEmpty {
                        emptyState
                    } else {
                        resultsGrid
                    }
                    }
                    // Instant swap only: no id/transition/animation, so
                    // old and new posters/text never crossfade or
                    // overlap. Only the selector pill moves.
                }
            }
#if os(tvOS)
            .padding()
#else
            // Explicit 16pt horizontal padding, not the unspecified system
            // default, so Browse (movies/TV/anime) posters are exactly the
            // downloaded-poster size.
            .padding(.horizontal, UnifiedPosterGridLayout.horizontalPadding)
            .padding(.vertical)
#endif
        }
        .lunaNoScrollEdgeBlur()
        // Browse: custom large Kitsune serif heading. Browsing
        // Filters (settings): inline serif heading, as before.
        .lunaLargePageTitle(settingsOnly ? "Browsing Filters" : "Browse", large: !settingsOnly, showsBackButton: showsBackButton)
#if !os(tvOS)
        .sheet(isPresented: $showingFilters) {
            filterSheet
        }
#endif
        .lunaBackground()
        .onAppear {
            let currentSignature = browseCatalogSettingsSignature
            let settingsChangedWhileAway = !lastBrowseCatalogSettingsSignature.isEmpty
                && lastBrowseCatalogSettingsSignature != currentSignature
            lastBrowseCatalogSettingsSignature = currentSignature
            if !settingsOnly, hideMoviesBrowsingSection, mediaType == .movie {
                mediaType = .tv
            }
            guard !settingsOnly else { return }
            // Content/production/age/runtime settings can be edited in another
            // Settings screen while Browse is off-screen. Some of those
            // profile-scoped UserDefaults writes do not emit the notification
            // observed below, so compare the saved signature on reappearance
            // before restoring the old Browse session.
            if settingsChangedWhileAway {
                // Reloading with this view's stale in-memory
                // filterConfigurations would send the old preferences
                // again (live request fields win over the saved snapshot
                // in the catalogue service), leaving the catalogue
                // unchanged. Refresh from the persisted preferences
                // first, exactly as the notification handler does.
                filterConfigurations = Self.restoredFilters(for: filterOwner).configurations
            }
            // The preference-change notification may already have been
            // consumed while this view was off-screen and its reload may
            // have failed or been superseded, leaving the retained page
            // from the old preferences on screen. Compare what is
            // actually displayed against the current preferences and
            // reload in place instead of waiting for an app relaunch.
            let displayedIsStale = !isLoading
                && displayedBrowseMediaType == mediaType
                && displayedBrowseSignature != nil
                && displayedBrowseSignature != browseSessionSignature(
                    for: mediaType, configuration: currentFilters
                )
            if settingsChangedWhileAway || displayedIsStale {
                reloadResults()
            } else if let interrupted = interruptedBrowseLoad {
                interruptedBrowseLoad = nil
                loadPage(interrupted.page, replacing: interrupted.replacing)
            } else if results.isEmpty && !isLoading {
                // A recreated Browse view may have lost its local @State while
                // the shared category snapshot is still valid. Restore it
                // before issuing another request; this avoids a blank grid
                // during tab/detail navigation and preserves the page cursor.
                if !restoreBrowseSession(for: mediaType) {
                    reloadResults()
                }
            }
        }
        .onDisappear {
            // Keep every category's complete loaded session in the shared
            // cache when leaving Browse for Details, Downloads, Settings or
            // another root section. Let the bounded in-flight server request
            // finish so navigation does not cancel it (HTTP 499) and discard
            // a page the user was already waiting for.
            saveBrowseSession(for: mediaType)
        }
        .onReceive(browseSessionCache.$sessions) { sessions in
            // A Browse view can be recreated while its previous instance is
            // still finishing a request. Publish that completed page into the
            // new view instead of leaving it stuck on the older cached batch.
            // A stale session snapshot must never cancel an active page request.
            // During pagination, another Browse instance can publish an older
            // snapshot with a larger count than the currently displayed batch.
            // Restoring it mid-request makes the newly loaded page disappear and
            // moves the visible catalogue back to its previous cursor.
            guard !isLoading, activeBrowseLoadPage == nil else { return }
            let configuration = filterConfigurations[mediaType]
                ?? Self.defaultConfiguration(for: mediaType)
            guard let cached = sessions[mediaType],
                  cached.signature == browseSessionSignature(for: mediaType, configuration: configuration)
            else { return }
            // Adopt a session fetched under the current preferences even
            // when it holds fewer titles than the stale page on screen;
            // the count comparison only guards same-preference snapshots
            // against rewinding pagination.
            let displayedIsStale = displayedBrowseMediaType != mediaType
                || displayedBrowseSignature != cached.signature
            guard displayedIsStale || cached.results.count > results.count else { return }
            loadTask?.cancel()
            requestSerial += 1
            loadTask = nil
            activeBrowseLoadPage = nil
            activeBrowseLoadReplacesResults = false
            activeBrowseLoadSignature = nil
            results = cached.results
            unfilteredResults = cached.unfilteredResults
            currentPage = cached.currentPage
            hasMorePages = cached.hasMorePages
            displayedBrowseSignature = cached.signature
            displayedBrowseMediaType = mediaType
            isLoading = false
            errorMessage = nil
            failedBrowseLoad = nil
            interruptedBrowseLoad = nil
        }
        .onChangeComp(of: mediaType) { oldMediaType, newMediaType in
            if settingsOnly {
                persistFilters(filterConfigurations)
                return
            }
            // Snapshot the category being left before changing the active
            // selection. Completed pages remain available in memory.
            if let oldMediaType {
                saveBrowseSession(for: oldMediaType)
            }

            loadTask?.cancel()
            loadTask = nil
            activeBrowseLoadPage = nil
            activeBrowseLoadSignature = nil
            requestSerial += 1
            browseQueryGeneration = UUID()
            isLoading = false
            errorMessage = nil
            failedBrowseLoad = nil
            interruptedBrowseLoad = nil

            if profileAppliedMediaType == newMediaType {
                profileAppliedMediaType = nil
                results.removeAll(keepingCapacity: true)
                unfilteredResults.removeAll(keepingCapacity: true)
                displayedBrowseSignature = nil
                displayedBrowseMediaType = nil
                currentPage = 1
                hasMorePages = true
                reloadResults()
                return
            }

            persistFilters(filterConfigurations)
            if !restoreBrowseSession(for: newMediaType) {
                results.removeAll(keepingCapacity: true)
                unfilteredResults.removeAll(keepingCapacity: true)
                displayedBrowseSignature = nil
                displayedBrowseMediaType = nil
                currentPage = 1
                hasMorePages = true
                reloadResults()
            }
        }
        .onChangeComp(of: selectedLanguage) { _, _ in
            reloadResults()
        }
        .onChangeComp(of: hideMoviesBrowsingSection) { _, hidden in
            guard !settingsOnly, hidden, mediaType == .movie else { return }
            mediaType = .tv
        }
        .onReceive(NotificationCenter.default.publisher(for: .activeProfileDidChange)) { _ in
            applyProfileChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: TMDBContentFilter.catalogFiltersDidChangeNotification)) { notification in
            handleBrowseCatalogSettingsChange(
                metadataOnly: notification.userInfo?["metadataOnly"] as? Bool == true
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            if !settingsOnly, hideMoviesBrowsingSection, mediaType == .movie {
                mediaType = .tv
            }
            handleBrowseCatalogSettingsChange()
        }
    }

    /// Movies / TV Shows / Anime toggle, modelled on the bottom
    /// liquid-glass tab bar. ONE pill view physically slides along
    /// the track (offset spring, response 0.45 / damping 0.8),
    /// stretching slightly while it travels and following the
    /// finger during a scrub drag, exactly like dragging along the
    /// tab bar. The previous design recreated a glass pill inside
    /// whichever segment was selected (GlassEffectContainer +
    /// glassEffectID in a background), which in practice faded/
    /// jumped between segments instead of morphing. A single
    /// offset pill cannot jump: it is the same view at every
    /// position, and its gold lining is inside the glass shape, so
    /// lining and glass travel together. Selection itself changes
    /// with NO animation transaction, so content below swaps
    /// instantly and never crossfades; only the pill offset and
    /// the label colours animate. Same $mediaType binding, so
    /// onChange/session-restore and Hide Movies (2 segments) are
    /// unchanged.
    ///
    /// During a scrub drag `mediaType` does not change at all:
    /// only the pill offset (1:1 with the finger) and the preview
    /// label highlight move. Committing selection mid-drag swapped
    /// the content below (results cleared/reloaded, grid and
    /// filter chips relaid out) under the active gesture, which
    /// fought the drag — the pill lagged, stopped following, or
    /// snapped back on its own. Selection commits once on
    /// release, together with the snap spring and content swap.
    private var mediaTypeSelector: some View {
        let types = settingsOnly
            ? BrowseMediaType.allCases
            : BrowseMediaType.available(hideMovies: hideMoviesBrowsingSection)
        let selectedIndex = types.firstIndex(of: mediaType) ?? 0
        let height: CGFloat = isTvOS ? 64 : 48
        let dragging = mediaTypeDragStartIndex != nil
        return GeometryReader { geo in
            let spacing: CGFloat = 4
            let innerWidth = max(geo.size.width - 8, 0)
            let segmentWidth = types.isEmpty ? innerWidth
                : (innerWidth - spacing * CGFloat(types.count - 1)) / CGFloat(types.count)
            let step = segmentWidth + spacing
            // While scrubbing the pill is anchored to the segment the
            // drag started on plus the finger translation, so it
            // follows the finger 1:1. `mediaType` stays on the
            // committed segment for the whole drag; otherwise the
            // pill rests on the selection.
            let pillX: CGFloat = {
                if let start = mediaTypeDragStartIndex {
                    let raw = CGFloat(start) * step + mediaTypeDragTranslation
                    return 4 + min(max(raw, 0), CGFloat(max(types.count - 1, 0)) * step)
                }
                return 4 + CGFloat(selectedIndex) * step
            }()
            // Label highlight follows the pill as a preview only.
            // This is purely visual: it does not write `mediaType`,
            // so no content swap or relayout happens mid-drag.
            let previewIndex: Int = {
                guard dragging, step > 0, !types.isEmpty else { return selectedIndex }
                let nearest = Int(((pillX - 4) / step).rounded())
                return min(types.count - 1, max(0, nearest))
            }()
            ZStack(alignment: .topLeading) {
                selectionPill()
                    .frame(width: segmentWidth, height: height - 8)
                    // Stretch/squash while travelling, tab-bar style:
                    // wider and slightly flatter, settling back with
                    // the same spring as the slide.
                    .scaleEffect(
                        x: (dragging || mediaTypePillStretching) ? 1.07 : 1.0,
                        y: (dragging || mediaTypePillStretching) ? 0.95 : 1.0
                    )
                    .offset(x: pillX, y: 4)
                    // The slide spring is scoped to the pill alone.
                    // While dragging the value is pinned so finger
                    // tracking is never lagged by the spring; on
                    // release it unpins and the pill springs to rest.
                    .animation(
                        .spring(response: 0.45, dampingFraction: 0.8),
                        value: dragging ? -1 : selectedIndex
                    )
                    .animation(
                        .spring(response: 0.45, dampingFraction: 0.8),
                        value: dragging || mediaTypePillStretching
                    )
                HStack(spacing: spacing) {
                    ForEach(Array(types.enumerated()), id: \.element.id) { index, type in
                        mediaTypeSegment(
                            type,
                            highlighted: index == previewIndex
                        )
                        .frame(width: segmentWidth)
                    }
                }
                .padding(4)
            }
#if !os(tvOS)
            .simultaneousGesture(mediaTypeScrubGesture(types: types, step: step))
            .onChangeComp(of: mediaTypeDragTouching) { _, touching in
                guard !touching else { return }
                // One runloop tick later: a normal release runs
                // onEnded (commit + clear) synchronously during
                // touch-up, so anything still set here means the
                // gesture was cancelled and onEnded never fired.
                // Snap back to the committed selection, no commit.
                DispatchQueue.main.async {
                    guard !mediaTypeDragTouching,
                          mediaTypeDragStartIndex != nil || mediaTypeDragRejected
                    else { return }
                    mediaTypeDragStartIndex = nil
                    mediaTypeDragTranslation = 0
                    mediaTypeDragRejected = false
                    mediaTypeSuppressTapUntil = Date().addingTimeInterval(0.2)
                }
            }
#endif
        }
        .frame(height: height)
        .background(selectorTrack())
        .overlay(selectorTrackLining())
        .shadow(color: KitsuneVisualTheme.kitsune.accent.opacity(0.18),
                radius: 10, x: 0, y: 5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Type")
    }

    /// Instant selection change (no withAnimation: that animated
    /// every dependent view and crossfaded the content below).
    /// The pill slide/stretch springs are scoped to the pill.
    private func selectMediaType(_ type: BrowseMediaType, stretch: Bool = true) {
        guard mediaType != type else { return }
        mediaType = type
        guard stretch else { return }
        mediaTypePillStretching = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            mediaTypePillStretching = false
        }
    }

    /// Scrub-drag across the bar, like dragging along the bottom
    /// liquid-glass tab bar: the pill follows the finger 1:1 and
    /// the label under it highlights as a preview, but `mediaType`
    /// is NOT written during the drag. Writing it mid-drag fired
    /// onChange (cancel load, clear results, restore/reload the
    /// session, swap filter chips) and relaid out the content
    /// under the active gesture, which fought the drag: the pill
    /// stopped following the finger or returned on its own.
    /// On release the pill snaps to the nearest segment (flicks
    /// use the predicted end position) and only then is selection
    /// committed, so the content swap happens exactly once.
    /// Horizontal-dominant only, so page scrolling is untouched;
    /// taps still go through the segment buttons.
    private func mediaTypeScrubGesture(types: [BrowseMediaType], step: CGFloat) -> some Gesture {
        // Global coordinates: translation is pure finger movement,
        // unaffected if the selector itself shifts under the finger
        // (scroll/relayout), so tracking stays 1:1. Small minimum
        // distance so the pill starts moving with the finger
        // instead of after a dead zone.
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($mediaTypeDragTouching) { _, touching, _ in
                touching = true
            }
            .onChanged { value in
                guard !types.isEmpty, step > 0, !mediaTypeDragRejected else { return }
                if mediaTypeDragStartIndex == nil {
                    if abs(value.translation.width) > abs(value.translation.height) {
                        mediaTypeDragStartIndex = types.firstIndex(of: mediaType) ?? 0
                        mediaTypeSuppressTapUntil = .distantFuture
                    } else {
                        // Clearly vertical: this touch is a scroll.
                        // Reject it for good so a later horizontal
                        // turn cannot grab the pill mid-scroll.
                        if abs(value.translation.height) > 12 {
                            mediaTypeDragRejected = true
                        }
                        return
                    }
                }
                guard let start = mediaTypeDragStartIndex else { return }
                let raw = CGFloat(start) * step + value.translation.width
                let clamped = min(max(raw, 0), CGFloat(types.count - 1) * step)
                // Pill offset only. No selection write, no content
                // swap, no relayout while the finger is down.
                mediaTypeDragTranslation = clamped - CGFloat(start) * step
            }
            .onEnded { value in
                mediaTypeDragRejected = false
                guard let start = mediaTypeDragStartIndex, !types.isEmpty, step > 0 else {
                    // Tap or rejected scroll touch: leave selection
                    // and the segment buttons alone.
                    mediaTypeDragStartIndex = nil
                    mediaTypeDragTranslation = 0
                    return
                }
                let raw = CGFloat(start) * step + value.predictedEndTranslation.width
                let clamped = min(max(raw, 0), CGFloat(types.count - 1) * step)
                let target = min(types.count - 1, max(0, Int((clamped / step).rounded())))
                // Commit selection + clear drag state in the same
                // transaction: clearing unpins the pill animation
                // value, so the pill springs from the finger to
                // the target segment (stretch settles with it),
                // and the content below swaps exactly once, now
                // that the gesture is over. If target == start,
                // mediaType is unchanged and no onChange fires.
                mediaType = types[target]
                mediaTypeDragStartIndex = nil
                mediaTypeDragTranslation = 0
                // Swallow the segment button's touch-up action if
                // it fires after this, so it cannot override the
                // snap target. Short window: it fires immediately
                // on touch-up or not at all.
                mediaTypeSuppressTapUntil = Date().addingTimeInterval(0.2)
            }
    }

    private func selectorTrack() -> some View {
        Capsule().fill(LinearGradient(
            colors: [Color(red: 0.10, green: 0.11, blue: 0.26).opacity(0.55),
                   Color(red: 0.06, green: 0.07, blue: 0.18).opacity(0.45)],
            startPoint: .top, endPoint: .bottom))
    }

    private func selectorTrackLining() -> some View {
        Capsule().strokeBorder(
            AnyShapeStyle(LinearGradient(
                colors: [KitsuneVisualTheme.kitsune.accent.opacity(0.85),
                         KitsuneVisualTheme.kitsune.border.opacity(0.40),
                         KitsuneVisualTheme.kitsune.accent.opacity(0.60)],
                startPoint: .topLeading, endPoint: .bottomTrailing)),
            lineWidth: 0.9
        )
    }

    /// The one sliding pill: real interactive liquid glass with its
    /// gold lining inside the glass shape (lunaLiquidGlass draws
    /// the lining before glassEffect), so glass and lining move as
    /// a single piece. No extra stroke overlay.
    private func selectionPill() -> some View {
        Capsule()
            .fill(LinearGradient(
                colors: [KitsuneVisualTheme.kitsune.toggleTint.opacity(0.38),
                       KitsuneVisualTheme.kitsune.accent.opacity(0.24)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
            .lunaLiquidGlass(
                in: Capsule(),
                tint: KitsuneVisualTheme.kitsune.toggleTint.opacity(0.45),
                interactive: true
            )
            .shadow(color: KitsuneVisualTheme.kitsune.accent.opacity(0.35),
                    radius: 6, x: 0, y: 3)
            .allowsHitTesting(false)
    }

    private func mediaTypeSegmentLabel(_ type: BrowseMediaType, selected: Bool) -> some View {
        HStack(spacing: isTvOS ? 10 : 6) {
            Image(systemName: type.systemImage)
                .font(.system(size: isTvOS ? 22 : 13, weight: .semibold))
            Text(type.rawValue)
                .font(KitsuneVisualTheme.kitsune.headingFont(size: isTvOS ? 24 : 15))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundColor(selected
            ? KitsuneVisualTheme.kitsune.primaryText
            : KitsuneVisualTheme.kitsune.secondaryText)
        // Labels crossfade colour only; nothing else animates.
        .animation(.easeInOut(duration: 0.2), value: selected)
        .frame(maxWidth: .infinity)
        .frame(height: isTvOS ? 56 : 40)
    }

    /// `highlighted` is the visual label state: the committed
    /// selection normally, the pill's preview segment while
    /// scrubbing. Accessibility selection always reflects the
    /// committed `mediaType`, which only changes on tap or on
    /// drag release. On tvOS there is no scrub gesture, so
    /// highlighted == selected and focus behaviour is unchanged.
    private func mediaTypeSegment(
        _ type: BrowseMediaType,
        highlighted: Bool
    ) -> some View {
        let selected = mediaType == type
        return Button {
            // A scrub drag ends with a touch-up over some segment;
            // that button action must not override the snap target
            // the drag committed (or is about to commit).
            if mediaTypeDragStartIndex != nil
                || mediaTypeSuppressTapUntil.map({ Date() < $0 }) == true {
                return
            }
            selectMediaType(type)
        } label: {
            mediaTypeSegmentLabel(type, selected: highlighted)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(type.rawValue)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    private var filterChipsGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: isTvOS ? 420 : 132), spacing: isTvOS ? 20 : 10, alignment: .leading)],
                alignment: .leading,
                spacing: isTvOS ? 20 : 10
            ) {
                genreMenu
                excludedGenreMenu
                yearMenu
                excludedYearMenu
                countryMenu
                sortMenu
                ratingMenu
                ageRatingMenu

                if hasActiveFilters {
                    resetFiltersButton
                }
            }

            if let expandedFilterMenu {
                filterOptionsPanel(for: expandedFilterMenu)
                    .transition(
                        .opacity
                            .combined(with: .move(edge: .top))
                            .combined(with: .scale(scale: 0.98, anchor: .top))
                    )
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: expandedFilterMenu)
    }

    private func filterMenuButton(
        _ key: String,
        title: String,
        value: String,
        systemImage: String
    ) -> some View {
        Button {
            expandedFilterMenu = expandedFilterMenu == key ? nil : key
        } label: {
            filterChip(title: title, value: value, systemImage: systemImage)
                .overlay(alignment: .topTrailing) {
                    if expandedFilterMenu == key {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundColor(true
                                ? KitsuneVisualTheme.kitsune.accent : .accentColor)
                            .padding(7)
                    }
                }
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityAddTraits(expandedFilterMenu == key ? .isSelected : [])
    }

    @ViewBuilder
    private func filterOptionsPanel(for key: String) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                switch key {
                case "genres":
                    filterOption("Any Genre", selected: selectedGenreKeys.isEmpty) {
                        updateCurrentFilters { $0.selectedGenreKeys = [] }
                    }
                    ForEach(mediaType.genres) { genre in
                        filterOption(genre.name, selected: selectedGenreKeys.contains(genre.id)) {
                            toggleGenre(genre)
                        }
                    }
                case "excludedGenres":
                    filterOption("Exclude None", selected: excludedGenreKeys.isEmpty) {
                        updateCurrentFilters { $0.excludedGenreKeys = [] }
                    }
                    ForEach(mediaType.genres) { genre in
                        filterOption(genre.name, selected: excludedGenreKeys.contains(genre.id)) {
                            toggleGenre(genre, excluded: true)
                        }
                    }
                case "years":
                    filterOption("Any Year", selected: selectedYears.isEmpty && currentFilters.showsUpcomingOnly != true) {
                        updateCurrentFilters {
                            $0.selectedYears = []
                            $0.showsUpcomingOnly = false
                        }
                    }
                    filterOption("Upcoming (announced date)", selected: currentFilters.showsUpcomingOnly == true) {
                        updateCurrentFilters {
                            $0.selectedYears = []
                            $0.showsUpcomingOnly = true
                        }
                    }
                    ForEach(availableYears, id: \.self) { year in
                        filterOption(String(year), selected: selectedYears.contains(year)) {
                            toggleYear(year)
                        }
                    }
                case "excludedYears":
                    filterOption("Exclude None", selected: excludedYears.isEmpty) {
                        updateCurrentFilters { $0.excludedYears = [] }
                    }
                    ForEach(availableYears, id: \.self) { year in
                        filterOption(String(year), selected: excludedYears.contains(year)) {
                            toggleYear(year, excluded: true)
                        }
                    }
                case "countries":
                    filterOption("Any Country", selected: selectedCountryCodes.isEmpty) {
                        updateCurrentFilters { $0.selectedCountryCodes = [] }
                    }
                    ForEach(mediaType.countries) { country in
                        filterOption(country.name, selected: selectedCountryCodes.contains(country.code)) {
                            toggleCountry(country)
                        }
                    }
                case "sort":
                    ForEach(BrowseSort.allCases) { option in
                        filterOption(option.title, selected: sort == option) {
                            updateCurrentFilters { $0.sortRawValue = option.rawValue }
                        }
                    }
                case "rating":
                    filterOption("Any Rating", selected: minimumRating == 0) {
                        updateCurrentFilters { $0.minimumRating = 0 }
                    }
                    ForEach([5, 6, 7, 8, 9], id: \.self) { star in
                        filterOption("\(star)+ Stars", selected: Int(minimumRating) == star) {
                            updateCurrentFilters { $0.minimumRating = Double(star) }
                        }
                    }
                case "ageRating":
                    ForEach(BrowseAgeRating.allCases) { option in
                        filterOption(option.title, selected: ageRating == option) {
                            updateCurrentFilters { $0.ageRatingRawValue = option.rawValue }
                        }
                    }
                default:
                    EmptyView()
                }
            }
            .padding(8)
        }
        .frame(maxHeight: 280)
        .applyLiquidGlassBackground(
            cornerRadius: 14,
            fallbackFill: KitsuneVisualTheme.kitsune.card.opacity(0.48),
            glassTint: KitsuneVisualTheme.kitsune.card.opacity(0.34)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    true
                        ? AnyShapeStyle(LinearGradient(
                            colors: [KitsuneVisualTheme.kitsune.accent.opacity(0.80),
                                     KitsuneVisualTheme.kitsune.border.opacity(0.40)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                        : AnyShapeStyle(Color.primary.opacity(0.10)),
                    lineWidth: 0.9
                )
        }
        .accessibilityIdentifier("browse.filterOptions.\(key)")
    }

    private func filterOption(
        _ title: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .foregroundColor(true
                        ? (selected ? KitsuneVisualTheme.kitsune.primaryText
                                    : KitsuneVisualTheme.kitsune.secondaryText)
                        : .primary)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(true
                            ? KitsuneVisualTheme.kitsune.accent : .accentColor)
                }
            }
            .font(true
                ? KitsuneVisualTheme.kitsune.headingFont(size: 16)
                : .subheadline)
            .background(
                selected
                    ? RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(KitsuneVisualTheme.kitsune.toggleTint.opacity(0.22))
                    : nil
            )
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var filterPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            mediaTypeSelector
            // Same grouped glass card as Settings: gold label inside,
            // hairline divider, then every filter chip unchanged.
            GlassSection(header: "\(mediaType.rawValue) Filters") {
                filterChipsGrid
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
            }
            .padding(.horizontal, -14)
            // Instant swap only: filter labels/values update in place
            // with no crossfade, so old/new text never overlaps.
        }
    }

    private var filterButton: some View {
        Button {
            showingFilters = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: hasActiveFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(theme.effectiveAccentColor)

                Text("Filters")
                    .font(.subheadline.weight(.semibold))

                if activeFilterCount > 0 {
                    Text("\(activeFilterCount)")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor))
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.secondary)
            }
            .foregroundColor(.primary)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(KitsuneVisualTheme.kitsune.card.opacity(0.46))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var filterSheet: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    LunaScrollingPageHeading("Filters", horizontalPadding: 0)
                    // One unified subject card, matching filterPanel
                    // and the Settings pages (user, 2026-12-31).
                    GlassSection(header: "\(mediaType.rawValue) Filters") {
                        filterChipsGrid
                            .padding(.horizontal, 14)
                            .padding(.vertical, 14)
                    }
                    .padding(.horizontal, -14)
                }
                .padding()
            }
            .lunaHideScrollIndicators()
            .lunaNoScrollEdgeBlur()
            .lunaPageTitle("Filters")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { showingFilters = false }
                        .buttonStyle(.lunaPandoraSilverGlassProminent)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .lunaHideSharedToolbarBackground()
            }
            .lunaBackground()
        }
#if os(iOS)
        .providerNavigationStyle()
#endif
    }

    private var genreMenu: some View {
        filterMenuButton("genres", title: mediaType.isAnime ? "Anime Genres" : "Genres", value: selectedGenreName, systemImage: "theatermasks.fill")
    }

    private var excludedGenreMenu: some View {
        filterMenuButton("excludedGenres", title: "Exclude Genres", value: excludedGenreName, systemImage: "theatermasks")
    }

    private var yearMenu: some View {
        filterMenuButton("years", title: "Year", value: selectedYearName, systemImage: "calendar")
    }

    private var excludedYearMenu: some View {
        filterMenuButton("excludedYears", title: "Exclude Years", value: excludedYearName, systemImage: "calendar.badge.minus")
    }

    private var countryMenu: some View {
        filterMenuButton("countries", title: "Countries", value: selectedCountryName, systemImage: "globe")
    }

    private var sortMenu: some View {
        filterMenuButton("sort", title: "Order", value: sort.title, systemImage: "arrow.up.arrow.down")
    }

    private var minimumRatingLabel: String {
        minimumRating > 0 ? "\(Int(minimumRating))+ Stars" : "Any Rating"
    }

    private var ratingMenu: some View {
        filterMenuButton("rating", title: "Rating", value: minimumRatingLabel, systemImage: "star.fill")
    }

    private var ageRatingMenu: some View {
        filterMenuButton("ageRating", title: "Age Rating", value: ageRating.title, systemImage: "18.circle")
    }

    private var resetFiltersButton: some View {
        Button(action: resetFilters) {
            Label("Reset", systemImage: "arrow.counterclockwise")
                .font(.subheadline.weight(.semibold))
#if !os(tvOS)
                .foregroundColor(.primary)
#endif
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
#if !os(tvOS)

                .background(true
                    ? KitsuneVisualTheme.kitsune.toggleTint.opacity(0.25)
                    : Color.primary.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(true
                            ? KitsuneVisualTheme.kitsune.accent.opacity(0.65)
                            : Color.clear, lineWidth: 0.9)
                )
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
#endif
        }
#if os(tvOS)
        .buttonStyle(.bordered)
#else
        .buttonStyle(PlainButtonStyle())
#endif
    }

    private var loadingState: some View {
        VStack(spacing: 10) {
            LunaLoadingIndicator()
                .scaleEffect(1.2)

            Text("Loading...")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .imageScale(.large)
                .font(.system(size: 52))
                .foregroundColor(.orange)

            Text("Unable to Load")
                .font(.title3.weight(.semibold))

            Text(message)
                .font(.body)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Button("Try Again") {
                retryBrowseLoad()
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 70)
        .padding(.horizontal)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.grid.2x2")
                .imageScale(.large)
                .font(.system(size: 52))
                .foregroundColor(.secondary)

            Text("No Results")
                .font(.title3.weight(.semibold))
                .foregroundColor(.secondary)

        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
    }

    private var resultsGrid: some View {
        // Prefetch from the final visible cards only. Avoid a separate eager
        // sentinel that can start pagination while the grid is still at the top.
        let orderedResults = chronologicallyOrderedResults
        let paginationTriggerIDs = Set(orderedResults.suffix(6).map(\.stableIdentity))
        return VStack(spacing: 0) {
            LazyVGrid(columns: gridColumns, spacing: isTvOS ? 16 : UnifiedPosterGridLayout.spacing) {
                ForEach(orderedResults, id: \.stableIdentity) { result in
                    SearchResultCard(result: result)
                        .onAppear {
                            // Start the next server batch before the user reaches the
                            // absolute end of a 50-title page. This avoids a dead pause
                            // while the final row is on screen and re-arms after each page.
                            if orderedResults.count >= 6,
                               paginationTriggerIDs.contains(result.stableIdentity) {
                                loadNextPage()
                            }
                        }
                }
            }
            // Appending a page or replacing a poster with provider artwork must
            // not animate the grid's layout. Stable card IDs plus fixed poster
            // geometry keep the visible rows anchored while images resolve.
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }

            // The final visible cards above automatically request the next
            // page while scrolling. Keep an explicit fallback as well: SwiftUI
            // can skip an onAppear callback when a lazy grid is restored from a
            // cached Browse session or its final cards were already visible
            // before the loading gate reopened.
            if hasMorePages && !isLoading && !results.isEmpty {
                Button {
                    loadNextPage()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle")
                        Text("Load more")
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .accessibilityIdentifier("browse.loadMore")
            }

            if isLoading && !results.isEmpty {
                HStack(spacing: 10) {
                    LunaLoadingIndicator()
                    Text("Loading more titles…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Loading more Browse titles")
            }

            if let errorMessage {
                HStack(spacing: 10) {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button("Retry") { retryBrowseLoad() }
                        .font(.caption.weight(.semibold))
                        .disabled(isLoading)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 12)
            }

        }
        .padding(.top, 4)
    }

    private func filterChip(title: String, value: String, systemImage: String) -> some View {
        return HStack(spacing: isTvOS ? 14 : 10) {
            if !isTvOS {
                KitsuneSettingsIcon(icon: systemImage, size: 36)
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: isTvOS ? 26 : 13, weight: .semibold))
                    .foregroundColor(KitsuneVisualTheme.kitsune.accent)
            }

            VStack(alignment: .leading, spacing: isTvOS ? 4 : 1) {
                Text(title)
                    .font(!isTvOS
                        ? KitsuneVisualTheme.kitsune.headingFont(size: 13)
                        : .system(size: 26))
                    .foregroundColor(KitsuneVisualTheme.kitsune.accent.opacity(0.90))

                Text(value)
                    .font(!isTvOS
                        ? KitsuneVisualTheme.kitsune.headingFont(size: 16)
                        : .system(size: 30, weight: .semibold))
                    .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }

            Spacer(minLength: 2)

            Image(systemName: "chevron.down")
                .font(.system(size: isTvOS ? 18 : 10, weight: .bold))
                .foregroundColor(KitsuneVisualTheme.kitsune.accent.opacity(0.80))
        }
        .padding(.horizontal, isTvOS ? 24 : 12)
        .padding(.vertical, !isTvOS ? 8 : 0)
        .frame(maxWidth: .infinity, minHeight: isTvOS ? 96 : 56, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.10, green: 0.11, blue: 0.24).opacity(0.55),
                                     Color(red: 0.05, green: 0.06, blue: 0.16).opacity(0.65)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(LinearGradient(
                            colors: [KitsuneVisualTheme.kitsune.accent.opacity(0.75),
                                     KitsuneVisualTheme.kitsune.border.opacity(0.35)],
                            startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 0.9)
                )
                .shadow(color: KitsuneVisualTheme.kitsune.accent.opacity(0.14),
                        radius: 8, x: 0, y: 4)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }


    private func updateCurrentFilters(_ update: (inout BrowseFilterConfiguration) -> Void) {
        var updated = currentFilters
        update(&updated)
        updated = Self.sanitizedConfiguration(updated, for: mediaType)

        var nextConfigurations = filterConfigurations
        nextConfigurations[mediaType] = updated
        filterConfigurations = nextConfigurations
        persistFilters(nextConfigurations, saving: mediaType)
        // This instance reloads explicitly below; recording the new
        // signature first stops its own notification handler from also
        // reloading (which cancelled the first request and restarted
        // the identical one). Other Browse surfaces still see a changed
        // signature and reload with the new preferences.
        lastBrowseCatalogSettingsSignature = browseCatalogSettingsSignature
        // Settings-only Browse filters must also notify the active Browse
        // surfaces so their next server request carries the new configuration.
        NotificationCenter.default.post(name: TMDBContentFilter.catalogFiltersDidChangeNotification, object: nil)
        if !settingsOnly { reloadResults() }
    }

    private func resetFilters() {
        var nextConfigurations = filterConfigurations
        nextConfigurations[mediaType] = Self.defaultConfiguration(for: mediaType)
        filterConfigurations = nextConfigurations
        persistFilters(nextConfigurations, saving: mediaType)
        lastBrowseCatalogSettingsSignature = browseCatalogSettingsSignature
        // Settings-only Browse filters must also notify the active Browse
        // surfaces so their next server request carries the new configuration.
        NotificationCenter.default.post(name: TMDBContentFilter.catalogFiltersDidChangeNotification, object: nil)
        if !settingsOnly { reloadResults() }
    }

    private func applyProfileChange() {
        let owner = ProfileManager.shared.activeProfileID
        guard owner != filterOwner else {
            if !settingsOnly { reloadResults() }
            return
        }
        filterOwner = owner
        let restored = Self.restoredFilters(for: owner)
        filterConfigurations = restored.configurations
        if mediaType != restored.mediaType {
            profileAppliedMediaType = restored.mediaType
            mediaType = restored.mediaType
        }
        if !settingsOnly { reloadResults() }
    }

    private func persistFilters(
        _ configurations: [BrowseMediaType: BrowseFilterConfiguration],
        saving changedCategory: BrowseMediaType? = nil
    ) {
        let owner = filterOwner
        let store = ProfileSettingsStore.shared.store(for: owner)
        // Merge with disk state rather than trusting a possibly stale SwiftUI
        // snapshot. An edit writes only its own category; all other categories
        // remain exactly as previously saved.
        var configurationsByMediaType = BrowseFilterPreferences.load(profile: owner)?.configurationsByMediaType ?? [:]
        for category in BrowseMediaType.allCases where configurationsByMediaType[category.storageKey] == nil {
            configurationsByMediaType[category.storageKey] =
                configurations[category] ?? Self.defaultConfiguration(for: category)
        }
        if let changedCategory, let changed = configurations[changedCategory] {
            configurationsByMediaType[changedCategory.storageKey] = changed
        }
        let preferences = BrowseFilterPreferences(
            mediaTypeRawValue: mediaType.storageKey,
            configurationsByMediaType: configurationsByMediaType
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(preferences) else { return }
        store.set(data, forKey: BrowseFilterPreferences.storageKey)
    }

    private func reloadResults() {
        // One preference edit can trigger this several times (explicit
        // reload, catalogue notification, UserDefaults change). If the
        // identical first page is already loading, join that request
        // instead of cancelling and restarting it.
        if isLoading, activeBrowseLoadSignature == browseLoadSignature(page: 1, replacing: true) {
            return
        }
        // A deliberate refresh/filter change invalidates only this category.
        // Other category sessions remain reusable if their signatures match.
        browseSessionCache.sessions.removeValue(forKey: mediaType)
        interruptedBrowseLoad = nil
        failedBrowseLoad = nil
        requestSerial += 1
        browseQueryGeneration = UUID()
        currentPage = 1
        hasMorePages = true
        // Retain the last successful page while the new category/filter query
        // loads. Clearing both arrays here made category switches flash an
        // empty state and could make the segmented control feel unresponsive.
        // loadPage(replacing: true) replaces the retained content atomically
        // when the new response and filters are ready.
        errorMessage = nil
        loadPage(1, replacing: true)
    }

    private func cancelBrowseLoad() {
        if let page = activeBrowseLoadPage {
            // Browse cancels in-flight requests when navigating to a detail
            // page or another tab. Remember the exact page and whether it was
            // replacing the query so returning to Browse can resume without
            // silently leaving a partial/stale result set behind.
            interruptedBrowseLoad = (page, activeBrowseLoadReplacesResults)
        }
        activeBrowseLoadPage = nil
        activeBrowseLoadSignature = nil
        requestSerial += 1
        browseQueryGeneration = UUID()
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
    }


    private func loadNextPage() {
        guard !isLoading, hasMorePages else { return }
        // A user-initiated retry/scroll gets a fresh bounded auto-fill budget.
        emptyAutoFillBatches = 0
        loadPage(currentPage + 1, replacing: false)
    }

    private func retryBrowseLoad() {
        guard !isLoading else { return }
        if let failedBrowseLoad {
            loadPage(failedBrowseLoad.page, replacing: failedBrowseLoad.replacing)
        } else {
            reloadResults()
        }
    }

    private func loadPage(_ page: Int, replacing: Bool) {
        let loadSignature = browseLoadSignature(page: page, replacing: replacing)
        if isLoading, activeBrowseLoadSignature == loadSignature {
            return
        }
        activeBrowseLoadSignature = loadSignature
        let sessionSignature = browseSessionSignature(
            for: mediaType, configuration: currentFilters
        )
        requestSerial += 1
        let serial = requestSerial
        loadTask?.cancel()
        let browseMediaType = self.mediaType
        let mediaType = browseMediaType.tmdbValue
        let isAnime = browseMediaType.isAnime
        let selectedGenres = browseMediaType.genres.filter { selectedGenreKeys.contains($0.id) }
        let excludedGenres = browseMediaType.genres.filter { excludedGenreKeys.contains($0.id) }
        let years = selectedYears.sorted(by: >)
        let excludedYears = self.excludedYears
        let countries = selectedCountryCodes.sorted()
        let sort = self.sort
        let minimumRating = self.minimumRating
        let ageRating = self.ageRating
        let upcomingOnly = currentFilters.showsUpcomingOnly == true
        let existingRawResults = replacing ? [] : unfilteredResults
        activeBrowseLoadPage = page
        activeBrowseLoadReplacesResults = replacing
        failedBrowseLoad = nil
        if replacing {
            browseQueryGeneration = UUID()
            emptyAutoFillBatches = 0
        }
        let queryGeneration = browseQueryGeneration
        isLoading = true
        errorMessage = nil

        let task = Task {
            do {
                var accumulatedPageResults: [TMDBSearchResult] = []
                var lastSuccessfulPage = page - 1
                var nextPage = page
                var hasMoreAfterBatch = true
                var pagesScanned = 0
                var failedPage: Int?

                // Scan a bounded TMDB window before publishing a batch. This
                // matters most for anime, where exact AniList identity and
                // MyDubList qualification can reject many rows on each page.
                let maximumPagesPerTrigger = 3

                while pagesScanned < maximumPagesPerTrigger && hasMoreAfterBatch {
                    try Task.checkCancellation()
                    let pageResult: BrowsePageResult
                    do {
                        pageResult = try await fetchDiscoverPage(
                            mediaType: mediaType,
                            isAnime: isAnime,
                            genres: selectedGenres,
                            excludedGenres: excludedGenres,
                            years: years,
                            upcomingOnly: upcomingOnly,
                            excludedYears: excludedYears,
                            originCountries: countries,
                            sort: sort,
                            minimumRating: minimumRating,
                            page: nextPage,
                            ageRating: ageRating,
                            onPartialResults: { partialResults in
                                // English/Spanish TMDB results have already passed
                                // provider-side filters and unsupported metadata checks.
                                // Publish these verified rows while Cuevana resolves
                                // foreign-language candidates in the background.
                                guard serial == requestSerial else { return }
                                results = deduplicatedServerResults(results + partialResults)
                            }
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        if pagesScanned == 0 { throw error }
                        failedPage = nextPage
                        break
                    }

                    pagesScanned += 1
                    lastSuccessfulPage = nextPage
                    accumulatedPageResults.append(contentsOf: pageResult.results)

                    // The website can return valid catalogue cards that
                    // fail TMDB identity matching. Trust its source-page
                    // continuation signal even when this mapped page is empty.
                    hasMoreAfterBatch = pageResult.hasMore

                    // TMDB returns 20 rows per page. Continue across a
                    // bounded three-page window so strict MyDubList title
                    // qualification does not make a Browse batch look empty
                    // or leave only one matching anime visible at a time.
                    if !hasMoreAfterBatch || accumulatedPageResults.count >= 30 {
                        break
                    }
                    nextPage += 1
                }

                try Task.checkCancellation()
                let serverResults = deduplicatedServerResults(existingRawResults + accumulatedPageResults)
                let existingBrowseKeys = Set(existingRawResults.map { "\($0.mediaType):\($0.id)" })
                let newlyFetchedServerResults = serverResults.filter {
                    !existingBrowseKeys.contains("\($0.mediaType):\($0.id)")
                }
                // The live TMDB browse pipeline has already applied the user's
                // production, runtime, age, rating, year, country and genre rules
                // before returning this page. Do not pass these live TMDB/AniList
                // rows through the retired server-catalogue pending-metadata gate.
                let eligibleServerResults = deduplicatedServerResults(existingRawResults + newlyFetchedServerResults)

                await MainActor.run {
                    guard serial == requestSerial else { return }
                    loadTask = nil
                    activeBrowseLoadPage = nil
                    activeBrowseLoadSignature = nil

                    unfilteredResults = eligibleServerResults
                    results = eligibleServerResults
                    displayedBrowseSignature = sessionSignature
                    displayedBrowseMediaType = browseMediaType

                    Task(priority: .utility) {
                        await SearchResultTitleLogoCache.shared.prefetch(results: accumulatedPageResults)
                    }

                    currentPage = lastSuccessfulPage
                    // Keep the server continuation cursor available for retry
                    // whenever another page exists.
                    hasMorePages = hasMoreAfterBatch
                    if let failedPage {
                        failedBrowseLoad = (page: failedPage, replacing: false)
                        errorMessage = "Couldn't load more results. Check your connection and try again."
                    } else {
                        failedBrowseLoad = nil
                        errorMessage = nil
                    }
                    saveBrowseSession(for: browseMediaType)
                    isLoading = false

                    if failedPage == nil,
                       BrowsePaginationPolicy.shouldAutoFill(
                         resultCount: results.count,
                         hasMore: hasMorePages,
                         completedBatches: emptyAutoFillBatches,
                         isAnime: browseMediaType.isAnime
                        ) {
                        // Fill the requested Browse page progressively.
                        // Publish every successful batch immediately, then fetch
                        // the next one in the background while results remain
                        // below the target. The server's hasMore flag is the
                        // authoritative end-of-catalogue signal.
                        emptyAutoFillBatches += 1
                        loadPage(currentPage + 1, replacing: false)
                    } else {
                        emptyAutoFillBatches = 0
                    }

                    // Canonical identity and artwork remain server-owned. The only local work
                    // above is the bounded completion of server-marked metadata fields.

                }
            } catch {
                await MainActor.run {
                    guard serial == requestSerial else { return }
                    loadTask = nil
                    activeBrowseLoadPage = nil
                    activeBrowseLoadSignature = nil
                    isLoading = false
                    // A superseded/cancelled request is not an error and
                    // must never be shown as one; the newer load owns
                    // the screen. Genuine failures get a short retryable
                    // message, never raw NSURLError text.
                    guard !(error is CancellationError),
                          (error as? URLError)?.code != .cancelled else { return }
                    failedBrowseLoad = (page: page, replacing: replacing)
                    errorMessage = Self.browseErrorMessage(for: error)
                }
            }
        }
        loadTask = task
    }

    private static func browseErrorMessage(for error: Error) -> String {
        if CataloguePasswordStore.isLockedError(error) {
            return CataloguePasswordStore.lockedMessage
        }
        if let browseError = error as? CatalogueBrowseError {
            return browseError.errorDescription
                ?? "Couldn't load the catalogue. Tap Try Again."
        }
        return "Couldn't load the catalogue. Check your connection and tap Try Again."
    }

    private func selectionSummary(values: [String], emptyTitle: String) -> String {
        guard let firstValue = values.first else {
            return emptyTitle
        }

        if values.count == 1 {
            return firstValue
        }

        if values.count == 2 {
            return "\(firstValue), \(values[1])"
        }

        return "\(firstValue) +\(values.count - 1)"
    }

    private func toggleGenre(_ genre: BrowseGenre) {
        toggleGenre(genre, excluded: false)
    }

    private func toggleGenre(_ genre: BrowseGenre, excluded: Bool) {
        let genreKey = genre.id
        updateCurrentFilters { filters in
            var selected = Set(filters.selectedGenreKeys)
            var excludedGenres = Set(filters.excludedGenreKeys)

            if excluded {
                if excludedGenres.contains(genreKey) {
                    excludedGenres.remove(genreKey)
                } else {
                    excludedGenres.insert(genreKey)
                    selected.remove(genreKey)
                }
            } else if selected.contains(genreKey) {
                selected.remove(genreKey)
            } else {
                selected.insert(genreKey)
                excludedGenres.remove(genreKey)
            }

            filters.selectedGenreKeys = selected.sorted()
            filters.excludedGenreKeys = excludedGenres.sorted()
        }
    }

    private func toggleYear(_ year: Int) {
        toggleYear(year, excluded: false)
    }

    private func toggleYear(_ year: Int, excluded: Bool) {
        updateCurrentFilters { filters in
            var selected = Set(filters.selectedYears)
            var excludedYearSet = Set(filters.excludedYears)

            if excluded {
                if excludedYearSet.contains(year) {
                    excludedYearSet.remove(year)
                } else {
                    excludedYearSet.insert(year)
                    selected.remove(year)
                }
            } else if selected.contains(year) {
                selected.remove(year)
            } else {
                selected.insert(year)
                excludedYearSet.remove(year)
            }

            filters.selectedYears = selected.sorted()
            filters.excludedYears = excludedYearSet.sorted()
            if !excluded {
                filters.showsUpcomingOnly = false
            }
        }
    }

    private func toggleCountry(_ country: BrowseCountry) {
        updateCurrentFilters { filters in
            var countries = Set(filters.selectedCountryCodes)
            if countries.contains(country.code) {
                countries.remove(country.code)
            } else {
                countries.insert(country.code)
            }
            filters.selectedCountryCodes = countries.sorted()
        }
    }

    private struct BrowsePageResult {
        let results: [TMDBSearchResult]
        let hasMore: Bool
    }

    private func fetchAnimeProviderBrowsePage(
        genres: [BrowseGenre],
        excludedGenres: [BrowseGenre],
        years: [Int],
        upcomingOnly: Bool,
        excludedYears: Set<Int>,
        originCountries: [String],
        sort: BrowseSort,
        minimumRating: Double,
        page: Int,
        ageRating: BrowseAgeRating,
        onPartialResults: (@MainActor ([TMDBSearchResult]) -> Void)? = nil
    ) async throws -> BrowsePageResult {
        // The MyDubList Luna Worker is the single authority for anime
        // catalogue eligibility. Do not fetch AniList/MAL pages or apply
        // genre, tag, dub, rating, year, runtime, age, or production filters
        // on-device. Browse preferences are serialized and sent on every
        // page request; the Worker returns canonical TMDB rows plus AniList
        // identity/AniMap season metadata for the existing detail pipeline.
        let selectedGenres = genres.filter { $0.keyword == nil }.map(\.name)
        let excludedGenreNames = excludedGenres.filter { $0.keyword == nil }.map(\.name)
        let selectedKeywords = genres.compactMap(\.keyword)
        let excludedKeywords = excludedGenres.compactMap(\.keyword)
        let countries = originCountries.isEmpty ? ["JP", "CN", "KR", "TW"] : originCountries

        let providerSort: String
        switch sort {
        case .popularity: providerSort = "POPULARITY_DESC"
        case .newest: providerSort = "START_DATE_DESC"
        case .oldest: providerSort = "START_DATE"
        case .rank: providerSort = "SCORE_DESC"
        case .title: providerSort = "TITLE_ROMAJI"
        }

        let filters: [String: Any] = [
            "animeGenres": selectedGenres,
            "excludedAnimeGenres": excludedGenreNames,
            "animeKeywords": selectedKeywords,
            "excludedAnimeKeywords": excludedKeywords,
            "selectedYears": years,
            "excludedYears": Array(excludedYears).sorted(),
            "originCountries": countries,
            "minimumReleaseYear": 1994,
            "minimumRating": max(6.0, minimumRating),
            "upcomingOnly": upcomingOnly,
            "animeSort": providerSort,
            "minimumAge": 13,
            "hideAllAges": true,
            "hideBelowPG13": true,
            "hideUnknownCertification": true,
            "hideHentai": true,
            "hideYuri": true,
            "hideYaoi": true,
            "hideUnwantedCategories": true,
            "hideUnofficialProduction": true
        ]

        // Cancellation, locked-catalogue and genuine failures all throw
        // from the service with their real meaning intact; converting
        // them here into synthetic URLErrors is what showed the user
        // raw "NSURLErrorDomain" text on a preference change.
        let response = try await LunaServerCatalogService.shared.browse(
            mediaType: "anime", page: page, filters: filters
        )
        if response.isPartial && response.results.isEmpty {
            throw CatalogueBrowseError.unavailable(
                "The anime catalogue is still loading these preferences. Tap Try Again to continue."
            )
        }
        return BrowsePageResult(results: response.results, hasMore: response.hasMore)
    }

    private func fetchDiscoverPage(
        mediaType: String,
        isAnime: Bool,
        genres: [BrowseGenre],
        excludedGenres: [BrowseGenre],
        years: [Int],
        upcomingOnly: Bool,
        excludedYears: Set<Int>,
        originCountries: [String],
        sort: BrowseSort,
        minimumRating: Double,
        page: Int,
        ageRating: BrowseAgeRating,
        onPartialResults: (([TMDBSearchResult]) async -> Void)? = nil
    ) async throws -> BrowsePageResult {
        if isAnime {
            return try await fetchAnimeProviderBrowsePage(
                genres: genres,
                excludedGenres: excludedGenres,
                years: years,
                upcomingOnly: upcomingOnly,
                excludedYears: excludedYears,
                originCountries: originCountries,
                sort: sort,
                minimumRating: minimumRating,
                page: page,
                ageRating: ageRating
            )
        }

        // Every TV/movie eligibility preference is sent to TMDB-S. Luna
        // does not run a second client-side filter or make parallel TMDB/Cuevana
        // discovery requests that could disagree with the server's result set.
        let filters: [String: Any] = [
            "includedGenreNames": genres.map(\.name),
            "excludedGenreNames": excludedGenres.map(\.name),
            "selectedYears": years,
            "excludedYears": excludedYears.sorted(),
            "originCountries": originCountries,
            "sortBy": sort.tmdbValue(for: mediaType == "tv" ? .tv : .movie),
            "minimumRating": minimumRating,
            "minimumReleaseYear": 1994,
            "minimumVoteCount": BrowseDiscoverRatingPolicy.minimumVoteCount(
                isRankSort: sort == .rank,
                minimumRating: minimumRating
            ),
            "browseAgeRating": ageRating.rawValue,
            "upcomingOnly": upcomingOnly
        ]
        let response = try await LunaServerCatalogService.shared.browse(
            mediaType: mediaType,
            page: page,
            filters: filters
        )
        // Partial TMDB-S pages with usable results are shown as-is;
        // hasMore lets paging continue instead of erroring after a long scan.
        if response.isPartial && response.results.isEmpty {
            throw CatalogueBrowseError.unavailable(
                "The catalogue is still loading these preferences. Tap Try Again to continue."
            )
        }
        return BrowsePageResult(results: response.results, hasMore: response.hasMore)
    }

    private func deduplicatedServerResults(_ fetched: [TMDBSearchResult]) -> [TMDBSearchResult] {
        var seen = Set<String>()
        var seenAnimeTitles = Set<String>()
        var seenTMDBIdentities = Set<String>()
        return fetched.filter { result in
            // AniList/TMDB mapping can change the mediaType label while
            // enrichment is in flight. TMDB IDs are still canonical within
            // their movie-vs-TV namespace, so collapse that representation too.
            let tmdbIdentity = "\(result.isMovie ? "movie" : "tv"):\(result.id)"
            guard seenTMDBIdentities.insert(tmdbIdentity).inserted else { return false }
            // AniList is the preferred anime identity, with MAL and a
            // normalized exact title as fallbacks for provider rows whose
            // crosswalk has not arrived yet. Also collapse aliases that map
            // to the same TMDB show across Browse pages.
            let canonicalAnimeID = result.animeIdentitySeed?.anilistId
            let canonicalMALID = result.animeIdentitySeed?.malId
            let key: String
            if result.isAnime, let canonicalAnimeID, canonicalAnimeID > 0 {
                key = "anime:anilist:\(canonicalAnimeID)"
            } else if result.isAnime, let canonicalMALID, canonicalMALID > 0 {
                key = "anime:mal:\(canonicalMALID)"
            } else {
                key = result.stableIdentity
            }
            guard seen.insert(key).inserted else { return false }

            if result.isAnime {
                let title = (result.title ?? result.name ?? result.displayTitle)
                    .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !title.isEmpty, !seenAnimeTitles.insert(title).inserted {
                    return false
                }
            }
            return true
        }
    }

}

struct SearchBarLuna: View {
    @Binding var text: String
    var onSearchButtonClicked: () -> Void
    @ObservedObject private var theme = LunaTheme.shared
#if os(macOS)
    @FocusState private var macSearchFocused: Bool
    @Environment(\.macSearchFocusRequest) private var macSearchFocusRequest
#endif

    var body: some View {
        HStack {
            TextField(LocalizedStringKey("Search Placeholder"), text: $text)
#if os(macOS)
                .focused($macSearchFocused)
                .accessibilityIdentifier("mac.media.search")
                .task(id: macSearchFocusRequest) {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    macSearchFocused = macSearchFocusRequest != 0
                }
                .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MacMediaFocusSearch"))) { _ in macSearchFocused = true }
#endif
                .submitLabel(.search)
                .onSubmit(onSearchButtonClicked)
                .padding(7)
                .padding(.horizontal, 25)
                .background(Color.clear)
                .contentShape(Rectangle())
                .overlay(
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 8)

                        if !text.isEmpty {
                            Button(action: {
                                self.text = ""
                            }) {
                                Image(systemName: "multiply.circle.fill")
                                    .foregroundColor(.secondary)
                                    .padding(.trailing, 8)
                            }
                        }
                    }
                )
        }
#if !os(tvOS)
        // Real interactive liquid glass on the pill itself (the old
        // applyLiquidGlassBackground default was the blur-free look,
        // which read as a flat dark bar). The single gold lining is
        // drawn inside the glass shape, so it morphs with the glass;
        // no clipShape, which would cut the morphing edge off.
        .lunaLiquidGlass(
            in: RoundedRectangle(cornerRadius: 12, style: .continuous),
            tint: KitsuneVisualTheme.kitsune.card.opacity(0.08),
            interactive: true
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
#endif
    }
}


/// Keeps the TV and Anime Browse catalog sessions warm while the app is open.
/// These views use BrowseMediaView's normal filters, pagination and shared
/// session cache; they are removed while the player covers the app interface.
struct BrowseCatalogPreloadHost: View {
    var body: some View {
        ZStack {
            BrowseMediaView(preloadMediaType: "TV Shows", showsBackButton: false)
                .id("browse-preload-tv")
            BrowseMediaView(preloadMediaType: "Anime", showsBackButton: false)
                .id("browse-preload-anime")
        }
        .frame(width: 1, height: 1)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
