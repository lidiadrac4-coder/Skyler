//
//  ShowsDetails.swift
//  Sora
//
//  Created by Francesco on 07/08/25.
//

import SwiftUI
import Kingfisher
import AVKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct TVShowDetailsSection: View {
    let tvShow: TMDBTVShowWithSeasons?
    let ratingOverride: String?
    let fallbackGenres: [String]
    let fallbackAgeRating: String?
    var compactHeroMetadata: Bool
    @AppStorage(MediaDetailAgeRatingSettings.enabledKey) private var showsAgeRating = MediaDetailAgeRatingSettings.defaultEnabled
    @ObservedObject private var theme = LunaTheme.shared

    init(
        tvShow: TMDBTVShowWithSeasons?,
        ratingOverride: String? = nil,
        fallbackGenres: [String] = [],
        fallbackAgeRating: String? = nil,
        compactHeroMetadata: Bool = false
    ) {
        self.tvShow = tvShow
        self.ratingOverride = ratingOverride
        self.fallbackGenres = fallbackGenres
        self.fallbackAgeRating = fallbackAgeRating
        self.compactHeroMetadata = compactHeroMetadata
    }

    var body: some View {
        // One Anime Filters glass section (GlassCardGroup:
        // indigo tint, radius 24, real liquid glass, continuous
        // gold lining surrounding it), gold serif heading and
        // the exact GlassSection divider. No surface at all
        // when there is no show to describe.
        if tvShow != nil {
        GlassCardGroup {
        VStack(alignment: .leading, spacing: 0) {
            if let tvShow {
                HStack(spacing: 10) {
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 7))
                        .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                        .accessibilityHidden(true)
                    Text("DETAILS")
                        .font(KitsuneVisualTheme.kitsune.headingFont(size: 20))
                        .fontWeight(.bold)
                        .tracking(3.2)
                        .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 10)

                Rectangle()
                    .fill(LunaGlassLining.gold.gradient.opacity(0.55))
                    .frame(height: 0.6)
                    .padding(.horizontal, 18)

                VStack(spacing: 12) {
                    if let numberOfSeasons = tvShow.numberOfSeasons, numberOfSeasons > 0 {
                        DetailRow(title: "Seasons", value: "\(numberOfSeasons)")
                    }

                    if let numberOfEpisodes = tvShow.numberOfEpisodes, numberOfEpisodes > 0 {
                        DetailRow(title: "Episodes", value: "\(numberOfEpisodes)")
                    }

                    let genreNames = tvShow.genres.isEmpty ? fallbackGenres : tvShow.genres.map { $0.name }
                    if !compactHeroMetadata && !genreNames.isEmpty {
                        DetailRow(title: "Genres", value: genreNames.joined(separator: ", "))
                    }

                    if !compactHeroMetadata, let ratingOverride {
                        DetailRow(title: "Rating", value: ratingOverride)
                    } else if !compactHeroMetadata && tvShow.voteAverage > 0 {
                        DetailRow(title: "Rating", value: String(format: "%.1f/10", tvShow.voteAverage))
                    }

                    if showsAgeRating,
                       let ageRating = getAgeRating(from: tvShow.contentRatings)
                        ?? fallbackAgeRating?.trimmingCharacters(in: .whitespacesAndNewlines) {
                        DetailRow(title: "Age Rating", value: ageRating)
                    }

                    if !compactHeroMetadata, let firstAirDate = tvShow.firstAirDate, !firstAirDate.isEmpty {
                        DetailRow(title: "First aired", value: "\(firstAirDate)")
                    }

                    if !compactHeroMetadata, let lastAirDate = tvShow.lastAirDate, !lastAirDate.isEmpty {
                        DetailRow(title: "Last aired", value: "\(lastAirDate)")
                    }

                    if let status = tvShow.status {
                        DetailRow(title: "Status", value: status)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
            }
        }
        }
        .pandoraReliquaryLining()
        .padding(.horizontal, 14)
        .environment(\.lunaGlassLining, .gold)
        }
    }

    private func getAgeRating(from contentRatings: TMDBContentRatings?) -> String? {
        contentRatings?.preferredCertification?.displayValue
    }
}

#if os(iOS)
private struct ShowDetailsWindowSceneReader: UIViewRepresentable {
    let onResolve: (UIWindowScene) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onResolve = onResolve
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onResolve = onResolve
        uiView.resolveIfAttached()
    }

    final class ProbeView: UIView {
        var onResolve: ((UIWindowScene) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            resolveIfAttached()
        }

        func resolveIfAttached() {
            guard let scene = window?.windowScene else { return }
            DispatchQueue.main.async { [weak self] in
                self?.onResolve?(scene)
            }
        }
    }
}
#endif

struct AnimeEpisodeContextIndex {
    struct Key: Hashable {
        let seasonNumber: Int
        let episodeNumber: Int
    }

    private let episodeByKey: [Key: AniListEpisode]
    private let absoluteNumberByKey: [Key: Int]
    private let episodesBySeason: [Int: [AniListEpisode]]

    init(episodes: [AniListEpisode]) {
        let ordered = episodes.sorted { lhs, rhs in
            if lhs.seasonNumber == rhs.seasonNumber {
                return lhs.number < rhs.number
            }
            return lhs.seasonNumber < rhs.seasonNumber
        }

        var episodeByKey: [Key: AniListEpisode] = [:]
        var absoluteNumberByKey: [Key: Int] = [:]
        var episodesBySeason: [Int: [AniListEpisode]] = [:]
        episodeByKey.reserveCapacity(ordered.count)
        absoluteNumberByKey.reserveCapacity(ordered.count)

        for (index, episode) in ordered.enumerated() {
            let key = Key(seasonNumber: episode.seasonNumber, episodeNumber: episode.number)

            if episodeByKey[key] == nil {
                episodeByKey[key] = episode
                absoluteNumberByKey[key] = index + 1
            }
            episodesBySeason[episode.seasonNumber, default: []].append(episode)
        }

        self.episodeByKey = episodeByKey
        self.absoluteNumberByKey = absoluteNumberByKey
        self.episodesBySeason = episodesBySeason
    }

    func episode(seasonNumber: Int, episodeNumber: Int) -> AniListEpisode? {
        episodeByKey[Key(seasonNumber: seasonNumber, episodeNumber: episodeNumber)]
    }

    func absoluteNumber(seasonNumber: Int, episodeNumber: Int) -> Int? {
        absoluteNumberByKey[Key(seasonNumber: seasonNumber, episodeNumber: episodeNumber)]
    }

    func episodes(seasonNumber: Int) -> [AniListEpisode] {
        episodesBySeason[seasonNumber] ?? []
    }

    func episodeCount(seasonNumber: Int) -> Int? {
        guard let count = episodesBySeason[seasonNumber]?.count, count > 0 else { return nil }
        return count
    }
}

enum AnimeDubEpisodeMetadataLoadingPolicy {
    static func shouldLoadMetadata(
        isAnime: Bool,
        hasSelectedLanguages: Bool,
        hasProviderIdentity: Bool
    ) -> Bool {
        isAnime && hasSelectedLanguages && hasProviderIdentity
    }

    static func shouldShowLoading(
        isAnime: Bool,
        hasSelectedLanguages: Bool,
        hasResolvedCounts: Bool,
        hasFailure: Bool = false
    ) -> Bool {
        isAnime && hasSelectedLanguages && !hasResolvedCounts && !hasFailure
    }

    static func shouldShowFailure(
        isAnime: Bool,
        hasSelectedLanguages: Bool,
        hasFailure: Bool
    ) -> Bool {
        isAnime && hasSelectedLanguages && hasFailure
    }

    static func hasUsableProviderResponse(
        taizenSucceeded: Bool,
        anidubSucceeded: Bool,
        selectedLanguages: Set<String>
    ) -> Bool {
        guard !selectedLanguages.isEmpty else { return true }
        if selectedLanguages.contains(MyDubListLanguage.english.rawValue) {
            return taizenSucceeded
        }
        return taizenSucceeded
            || (selectedLanguages.contains(MyDubListLanguage.spanish.rawValue) && anidubSucceeded)
    }
}

enum SeasonDetailsInitialLoadPolicy {
    static func shouldLoad(
        selectedSeasonID: Int?,
        loadedSeasonID: Int?,
        loadingSeasonID: Int?,
        isDeferred: Bool
    ) -> Bool {
        guard !isDeferred, let selectedSeasonID else { return false }
        return loadedSeasonID == selectedSeasonID || loadingSeasonID != selectedSeasonID
    }
}

struct TVShowSeasonsSection<InsertedContent: View>: View {
    let tvShow: TMDBTVShowWithSeasons?
    let isAnime: Bool
    @Binding var selectedSeason: TMDBSeason?
    @Binding var seasonDetail: TMDBSeasonDetail?
    @Binding var selectedEpisodeForSearch: TMDBEpisode?
    @Binding var specialEpisodeContext: SpecialEpisodeListContext?
    let seasonSelectorInsertedContent: AnyView
    let hasSpecialEpisodeChoices: Bool
    var animeEpisodes: [AniListEpisode]? = nil
    let animeEpisodeContextIndex: AnimeEpisodeContextIndex
    var animeSeasonTitles: [Int: String]? = nil
    var animeSeasonRomajiTitles: [Int: String] = [:]
    var animeSeasonAniListIds: [Int: Int] = [:]
    var animeSeasonKitsuIds: [Int: Int] = [:]
    var animeProviderAliases: [Int: Int] = [:]
    let nextEpisodeNotificationRoute: UUID
    var showsMetadataDetails: Bool = true
    var showsInsertedContent: Bool = true
    var defersInitialSeasonLoad = false
    let tmdbService: TMDBService
    @ViewBuilder let insertedContent: () -> InsertedContent

    @State private var isLoadingSeason = false
    @State private var loadingSeasonID: Int?
    @State private var showingSearchResults = false
    @State private var selectedEpisodePlaybackContext: EpisodePlaybackContext?
    @StateObject private var autoModeRetrySession = AutoModeRetrySession()
#if !os(tvOS)
    @State private var showingDownloadSheet = false
    @State private var presentationSceneIdentifier: String?
    @State private var downloadEpisode: TMDBEpisode? = nil
    @State private var downloadEpisodePlaybackContext: EpisodePlaybackContext?
    @State private var downloadAllQueue: [TMDBEpisode] = []
    @State private var downloadAllSpecialContext: SpecialEpisodeListContext?
    @State private var isDownloadingAll = false
    @State private var downloadPreparationError: String?
    @State private var downloadAllGeneration = UUID()
    @State private var downloadAllOwner: UUID?
    @State private var downloadAllScopeGeneration: Int?
    @State private var downloadWasEnqueued = false
    @State private var downloadWasSkipped = false
    @State private var downloadFillerPreparationTask: Task<Void, Never>?
    @State private var downloadAllSkipFiller = false
#endif
    @State private var animeDubEpisodeCountsBySeason: [Int: [String: Set<Int>]] = [:]
    @State private var animeDubCheckedEpisodesBySeason: [Int: [String: Set<Int>]] = [:]
    @State private var animeDubCompleteLanguagesBySeason: [Int: Set<String>] = [:]
    @State private var animeDubEvidenceLanguagesBySeason: [Int: Set<String>] = [:]
    @State private var animeDubEpisodeMetadataFailuresBySeason: [Int: String] = [:]
    @State private var animeDubPremiereDatesBySeason: [Int: Date] = [:]
    @State private var animeDubFilterRevision = 0
    @State private var animeDubLanguagesBySeason: [Int: [Int: Set<String>]] = [:]
    @State private var dubEvidenceRevision = 0
    @State private var animeDubProviderStatusBySeason: [Int: (englishSucceeded: Bool, spanishSucceeded: Bool)] = [:]
    @State private var animeDubLoadGenerationBySeason: [Int: Int] = [:]
    @State private var cuevanaDubLanguagesBySeason: [Int: [Int: Set<String>]] = [:]
    @State private var cuevanaDubProviderStatusBySeason: [Int: Bool] = [:]
    @State private var cuevanaDubLoadGenerationBySeason: [Int: Int] = [:]

    @AppStorage("animeEnglishDubMarkerColorData") private var englishDubMarkerColorData = Data()
    @AppStorage("animeSpanishDubMarkerColorData") private var spanishDubMarkerColorData = Data()
    @AppStorage(MediaDetailEpisodeVisibilitySettings.hideEpisodesWithUnknownAirDatesKey) private var hideEpisodesWithUnknownAirDates = MediaDetailEpisodeVisibilitySettings.defaultHideEpisodesWithUnknownAirDates
    @AppStorage("tvSpanishDubMarkerColorData") private var tvSpanishDubMarkerColorData = Data()

    @State private var showingNoServicesAlert = false
    @State private var romajiTitle: String?
    @State private var currentSeasonTitle: String?
    @State private var seasonLoadTask: Task<Void, Never>?
    @State private var seasonLoadGeneration = 0
    @State private var selectedEpisodePageStartByKey: [String: Int] = [:]
    // Season carousel (2027-01-01 model video): fractional index while
    // swiping/snapping, nil when resting on the selected season. The
    // preview index drives the centred subtitle mid-drag, before the
    // snap settles; direction drives the episode-list transition.
    @State private var seasonCarouselOffsetIndex: CGFloat?
    @State private var seasonCarouselStartIndex: CGFloat = 0
    @State private var seasonCarouselPreviewIndex: Int?
    @State private var seasonCarouselDragStartTranslation: CGFloat?
    @State private var seasonCarouselLastDragEnd: Date?
    @State private var episodeTransitionDirection = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hydratedAnimeEpisodePageKeys = Set<String>()
    @State private var episodeClassificationsBySeason: [Int: AnimeEpisodeClassifications] = [:]
    @State private var episodeClassificationProviderIDs: [Int: Int] = [:]

    @ObservedObject private var theme = LunaTheme.shared
    /// Detail section titles (Seasons / Episodes / specials) in the
    /// Kitsune serif, matching Stills/Trailers/Similar headings.
    private var sectionTitleFont: Font {
        KitsuneVisualTheme.kitsune.headingFont(size: 20)
    }
    private var sectionTitleColor: Color {
        // Gold serif section headings, as in GlassSection.
        KitsuneVisualTheme.kitsune.accent
    }

    /// Exact GlassSection divider: 0.6pt lining gradient at
    /// 0.55 opacity, inset 18.
    private var pandoraSectionDivider: some View {
        Rectangle()
            .fill(LunaGlassLining.gold.gradient.opacity(0.55))
            .frame(height: 0.6)
            .padding(.horizontal, 18)
    }

    @StateObject private var serviceManager = ServiceManager.shared
    @StateObject private var stremioManager = StremioAddonManager.shared
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(tvOS) || os(macOS)
    @StateObject private var skyStreamPluginManager = SkyStreamPluginManager.shared
    @StateObject private var nuvioPluginManager = NuvioPluginManager.shared
#endif
#if !os(tvOS)
    private let downloadManager = DownloadManager.shared
#endif
    @AppStorage(MediaDetailPlatformDefaults.horizontalEpisodeListKey) private var horizontalEpisodeList = MediaDetailPlatformDefaults.prefersHorizontalEpisodes
    @AppStorage(MediaDetailEpisodeVisibilitySettings.showUnairedEpisodesKey, store: ProfileSettingsStore.active) private var showUnairedEpisodes = MediaDetailEpisodeVisibilitySettings.defaultShowUnairedEpisodes
#if !os(tvOS)
    @AppStorage("preferDownloadedMedia") private var preferDownloadedMedia: Bool = false
#endif
    private var isGroupedBySeasons: Bool {
        return tvShow?.seasons.filter { $0.seasonNumber > 0 }.count ?? 0 > 1
    }

    private var useSeasonMenu: Bool {
        MediaDetailPlatformDefaults.usesCompactSeasonMenu()
    }

    private func shouldShowSeasonSwitcher(for seasons: [TMDBSeason]) -> Bool {
        seasons.count > 1 || (isAnime && !seasons.isEmpty && (hasSpecialEpisodeChoices || specialEpisodeContext != nil))
    }

    private var hasActiveSources: Bool {
        !serviceManager.activeServices.isEmpty ||
        !stremioManager.activeAddons.isEmpty ||
        hasActiveSkyStreamSources ||
        hasActiveNuvioSources
    }

    private var hasActiveSkyStreamSources: Bool {
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(tvOS) || os(macOS)
        PlatformCapabilities.current.supportsSkyStreamPlugins
            && skyStreamPluginManager.providers.contains(where: \.isEnabled)
#else
        false
#endif
    }

    private var hasActiveNuvioSources: Bool {
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(tvOS) || os(macOS)
        PlatformCapabilities.current.supportsNuvioPlugins
            && !nuvioPluginManager.enabledRepositories.isEmpty
#else
        false
#endif
    }

    private var sourceMatchingYear: Int? {
        guard let firstAirDate = tvShow?.firstAirDate else { return nil }
        return Int(firstAirDate.prefix(4))
    }

    private var activeSeasonDetail: TMDBSeasonDetail? {
        specialEpisodeContext?.seasonDetail ?? seasonDetail
    }

    private var activeSeasonTitle: String? {
        specialEpisodeContext?.title ?? currentSeasonTitle
    }

    private var autoModeTargetToken: String {
        AutoModeMediaTargetToken.make(
            tmdbID: tvShow?.id ?? 0,
            isMovie: false,
            episode: selectedEpisodeForSearch,
            playbackContext: selectedEpisodePlaybackContext
        )
    }

    private struct EpisodeRenderItem: Identifiable {
        let id: String
        let index: Int
        let episode: TMDBEpisode
    }

    private struct EpisodePage: Identifiable {
        let startIndex: Int
        let endIndex: Int

        var id: Int { startIndex }
        var title: String { "\(startIndex + 1)-\(endIndex)" }
    }

    private let episodePageSize = 100

    private var englishDubMarkerColor: Binding<Color> {
        Binding(
            get: { Self.color(from: englishDubMarkerColorData) ?? .blue },
            set: { englishDubMarkerColorData = Self.archivedColorData($0) ?? englishDubMarkerColorData }
        )
    }

    private var spanishDubMarkerColor: Binding<Color> {
        Binding(
            get: { Self.color(from: spanishDubMarkerColorData) ?? .orange },
            set: { spanishDubMarkerColorData = Self.archivedColorData($0) ?? spanishDubMarkerColorData }
        )
    }

    private var tvSpanishDubMarkerColor: Binding<Color> {
        Binding(
            get: { Self.color(from: tvSpanishDubMarkerColorData) ?? .orange },
            set: { tvSpanishDubMarkerColorData = Self.archivedColorData($0) ?? tvSpanishDubMarkerColorData }
        )
    }

    private var episodeDubEvidenceLookupKey: String {
        guard let selectedSeason,
              let seasonDetail,
              selectedSeason.seasonNumber == seasonDetail.seasonNumber else { return "" }
        let episodeKey: String = seasonDetail.episodes
            .map(\.episodeNumber)
            .sorted()
            .map { String($0) }
            .joined(separator: ",")
        let components: [String] = [ String(tvShow?.id ?? 0),
            String(isAnime),
            String(selectedSeason.id),
            String(selectedSeason.seasonNumber),
            String(animeSeasonAniListIds[selectedSeason.seasonNumber] ?? 0),
            animeSeasonTitles?[selectedSeason.seasonNumber] ?? "",
            animeSeasonRomajiTitles[selectedSeason.seasonNumber] ?? "",
            romajiTitle ?? "",
            tvShow?.name ?? "",
            episodeKey
        ]; return components.joined(separator: "|")
    }

    private var requiresCuevanaTVDubMarking: Bool {
        guard !isAnime else { return false }
        return CuevanaTVOriginCountryPolicy.requiresCuevana(originCountries: tvShow?.originCountry)
    }

    private static func color(from data: Data) -> Color? {
        guard !data.isEmpty, let color = try? PortableColorArchive.color(from: data) else { return nil }
#if os(macOS)
        return Color(nsColor: color)
#else
        return Color(uiColor: color)
#endif
    }

    private static func archivedColorData(_ color: Color) -> Data? {
#if os(macOS)
        let platformColor = NSColor(color)
#else
        let platformColor = UIColor(color)
#endif
        return try? PortableColorArchive.data(for: platformColor)
    }

    // The active TMDB or AniList season payload is the canonical episode list.
    // For mapped anime, resolve missing TMDB dates from AniList before applying
    // either the unknown-date or unreleased-episode visibility preferences.
    private func visibleEpisodes(for detail: TMDBSeasonDetail) -> [TMDBEpisode] {
        let mapped = detail.episodes.map { episode -> TMDBEpisode in
            guard isAnime,
                  Self.validatedAirDateString(episode.airDate) == nil,
                  let mappedDate = animeEpisodeContextIndex
                    .episode(seasonNumber: detail.seasonNumber, episodeNumber: episode.episodeNumber)?
                    .airDate else { return episode }
            return TMDBEpisode(
                id: episode.id,
                name: episode.name,
                overview: episode.overview,
                stillPath: episode.stillPath,
                episodeNumber: episode.episodeNumber,
                seasonNumber: episode.seasonNumber,
                airDate: mappedDate,
                runtime: episode.runtime,
                voteAverage: episode.voteAverage,
                voteCount: episode.voteCount
            )
        }
        let datedEpisodes = hideEpisodesWithUnknownAirDates
            ? mapped.filter { Self.validatedAirDateString($0.airDate) != nil }
            : mapped
        return Self.visibleEpisodes(
            datedEpisodes,
            showUnairedEpisodes: showUnairedEpisodes,
            today: currentAirDateString()
        )
    }

    // Hide episodes with a known future date. Keep genuinely unknown dates
    // visible: absence of metadata alone is not proof that an episode is
    // unreleased. The instance method above first fills mapped-anime gaps.
    nonisolated static func visibleEpisodes(_ episodes: [TMDBEpisode], showUnairedEpisodes: Bool, today: String) -> [TMDBEpisode] {
        guard !showUnairedEpisodes else { return episodes }
        return episodes.filter { episode in
            guard let airDate = validatedAirDateString(episode.airDate) else { return true }
            return airDate <= today
        }
    }

    private nonisolated static func validatedAirDateString(_ airDate: String?) -> String? {
        guard let airDate = airDate?.prefix(10), airDate.count == 10 else {
            return nil
        }

        let dateString = String(airDate)
        let parts = dateString.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[2].count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components) else { return nil }
        let normalized = calendar.dateComponents([.year, .month, .day], from: date)
        guard normalized.year == year, normalized.month == month, normalized.day == day else {
            return nil
        }

        return dateString
    }

    private func currentAirDateString() -> String {
        let formatter = AppCalendar.dateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private func episodeRenderItems(for detail: TMDBSeasonDetail) -> [EpisodeRenderItem] {
        visibleEpisodes(for: detail).enumerated().map { index, episode in
            EpisodeRenderItem(
                id: "\(detail.seasonNumber)-\(episode.seasonNumber)-\(episode.episodeNumber)-\(episode.id)-\(index)",
                index: index,
                episode: episode
            )
        }
    }

    private func seasonDebugSummary(_ seasons: [TMDBSeason], limit: Int = 8) -> String {
        seasons.prefix(limit).map { season in
            "s\(season.seasonNumber):id\(season.id):eps\(season.episodeCount)"
        }.joined(separator: "|")
    }

    private func getSearchTitle() -> String {
        if let specialEpisodeContext {
            return specialEpisodeContext.title
        }
        if isAnime, let currentSeasonTitle, !currentSeasonTitle.isEmpty {
            return currentSeasonTitle
        }
        if isAnime, let seasonName = selectedSeason?.name, !seasonName.isEmpty {
            return seasonName
        }
        return tvShow?.name ?? "Unknown Show"
    }

    private func getOriginalTitle(for episode: TMDBEpisode?) -> String? {
        if let specialEpisodeContext {
            return specialEpisodeContext.alternateTitle ?? romajiTitle
        }
        if isAnime,
           let seasonNumber = episode?.seasonNumber ?? selectedSeason?.seasonNumber,
           let seasonRomaji = animeSeasonRomajiTitles[seasonNumber],
           !seasonRomaji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return seasonRomaji
        }
        return romajiTitle
    }

    private func playbackContext(for episode: TMDBEpisode) -> EpisodePlaybackContext? {
        if let specialEpisodeContext {
            return specialEpisodeContext.playbackContext(for: episode)
        }

        guard isAnime else { return nil }

        if PerformanceModeSettings.skipsAniListTraversalForAnimeDetails {
            return EpisodePlaybackContext(
                localSeasonNumber: episode.seasonNumber,
                localEpisodeNumber: episode.episodeNumber,
                anilistMediaId: nil,
                kitsuMediaId: nil,
                tmdbSeasonNumber: episode.seasonNumber,
                tmdbEpisodeNumber: episode.episodeNumber,
                tmdbEpisodeOffset: nil,
                animeAbsoluteEpisodeNumber: nil,
                animeSeasonEpisodeCount: nil,
                isSpecial: false,
                titleOnlySearch: false
            )
        }

        let aniEpisode = animeEpisodeContextIndex.episode(
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber
        )
        let absoluteEpisodeNumber = animeEpisodeContextIndex.absoluteNumber(
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber
        )

        guard aniEpisode != nil ||
              absoluteEpisodeNumber != nil ||
              animeSeasonAniListIds[episode.seasonNumber] != nil ||
              animeSeasonKitsuIds[episode.seasonNumber] != nil else {
            return nil
        }

        return EpisodePlaybackContext(
            localSeasonNumber: episode.seasonNumber,
            localEpisodeNumber: episode.episodeNumber,
            anilistMediaId: animeSeasonAniListIds[episode.seasonNumber],
            canonicalAniListMediaId: animeSeasonAniListIds[episode.seasonNumber].flatMap {
                let canonical = animeProviderAliases[$0] ?? $0
                return canonical > 0 ? canonical : nil
            },
            malMediaId: animeSeasonAniListIds[episode.seasonNumber].flatMap { providerID in
                if providerID < 0 {
                    return RemoteMediaNumericBoundary.positiveMagnitude(providerID)
                }
                let canonical = animeProviderAliases[providerID] ?? providerID
                return animeProviderAliases.first(where: {
                    $0.key < 0 && $0.value == canonical
                }).flatMap { RemoteMediaNumericBoundary.positiveMagnitude($0.key) }
            },
            kitsuMediaId: animeSeasonKitsuIds[episode.seasonNumber],
            tmdbSeasonNumber: aniEpisode?.tmdbSeasonNumber,
            tmdbEpisodeNumber: aniEpisode?.tmdbEpisodeNumber,
            tmdbEpisodeOffset: nil,
            animeAbsoluteEpisodeNumber: absoluteEpisodeNumber,
            animeSeasonEpisodeCount: animeEpisodeContextIndex.episodeCount(seasonNumber: episode.seasonNumber),
            isSpecial: false,
            titleOnlySearch: aniEpisode?.unitProjection?.edition == .feature,
            unitProjection: aniEpisode?.unitProjection
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let tvShow = tvShow {
                if showsMetadataDetails {
                    TVShowDetailsSection(tvShow: tvShow)
                }

                if showsInsertedContent {
                    insertedContent()
                }

                if !tvShow.seasons.isEmpty {
#if os(macOS)
                    macEpisodesContent(tvShow: tvShow)
#else
                    let regularSeasons = tvShow.seasons.filter { $0.seasonNumber > 0 }
                    let showSeasonSwitcher = shouldShowSeasonSwitcher(for: regularSeasons)
                    // Episodes as ONE Anime Filters glass section:
                    // GlassCardGroup (indigo tint, radius 24, real
                    // liquid glass, single continuous gold lining
                    // surrounding heading, season carousel,
                    // subtitle and every episode card). Model
                    // order inside: EPISODES heading, divider,
                    // season capsule, italic season subtitle,
                    // episode cards. The compact season-menu
                    // setting no longer replaces the capsule on
                    // iOS/tvOS (macOS keeps its menu).
                    GlassCardGroup {
                    VStack(alignment: .leading, spacing: 0) {
                    if showSeasonSwitcher {
                        HStack(spacing: 10) {
                            Image(systemName: "diamond.fill")
                                .font(.system(size: 7))
                                .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                                .accessibilityHidden(true)
                            Text("EPISODES")
                                .font(sectionTitleFont)
                                .fontWeight(.bold)
                                .tracking(3.2)
                            Spacer()
                        }
                        .foregroundColor(sectionTitleColor)
                        .padding(.horizontal, 18)
                        .padding(.top, 16)
                        .padding(.bottom, 10)

                        pandoraSectionDivider

                        seasonSelectorStyled
                        seasonSelectorInsertedContent

                        // Centred italic serif subtitle under the
                        // capsule, as in the model video ("Season 1
                        // of 2 — Vampire Reign • 12 episodes"); it
                        // crossfades to the incoming season mid-swipe.
                        // Page menu / download-all keep their place
                        // at the trailing edge.
                        ZStack {
                            if let subtitle = seasonCarouselSubtitle(seasons: regularSeasons) {
                                Text(subtitle)
                                    .font(KitsuneVisualTheme.kitsune.headingFont(size: 16))
                                    .italic()
                                    .foregroundColor(KitsuneVisualTheme.kitsune.accent.opacity(0.92))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.72)
                                    .id(subtitle)
                                    .transition(.opacity)
                            }

                            HStack {
                                Spacer()

                                if let activeSeasonDetail {
                                    episodePageMenu(for: activeSeasonDetail)
                                }


                            }
                        }
                        .animation(
                            reduceMotion ? nil : .easeInOut(duration: 0.25),
                            value: seasonCarouselSubtitle(seasons: regularSeasons)
                        )
                        .foregroundColor(sectionTitleColor)
                        .padding(.horizontal, 18)
                        .padding(.top, 2)
                    } else {
                        episodesSectionHeader
                        pandoraSectionDivider
                            .padding(.top, 10)
                        seasonSelectorInsertedContent
                    }

                    episodeListSection
                    }
                    .padding(.bottom, 14)
                    }
                    .pandoraReliquaryLining()
                    .padding(.horizontal, 14)
                    .environment(\.lunaGlassLining, .gold)
#endif
                } else {
                    EmptyView()
                }
            } else {
                EmptyView()
            }
        }
#if os(iOS)
        .background(
            ShowDetailsWindowSceneReader { scene in
                let identifier = scene.session.persistentIdentifier
                if presentationSceneIdentifier != identifier {
                    presentationSceneIdentifier = identifier
                }
            }
            .frame(width: 0, height: 0)
        )
#endif
        .onAppear {
            if let tvShow = tvShow, let selectedSeason = selectedSeason {
                if !defersInitialSeasonLoad {
                    ensureSeasonDetailsLoaded(tvShowId: tvShow.id, season: selectedSeason, reason: "appear")
                }
                Task {
                    let romaji = await tmdbService.getRomajiTitle(for: "tv", id: tvShow.id)
                    await MainActor.run {
                        self.romajiTitle = romaji
                    }
                }
            }
        }
        // The parent can publish the TMDB show and its default season after this
        // section has already appeared. onAppear alone misses that transition,
        // leaving an empty episode surface until another navigation/render event.
        .onChangeComp(of: selectedSeason?.id) { oldID, newID in
            guard oldID != newID,
                  let tvShow,
                  let selectedSeason,
                  !defersInitialSeasonLoad else { return }
            ensureSeasonDetailsLoaded(
                tvShowId: tvShow.id,
                season: selectedSeason,
                reason: "initial-season-published"
            )
        }
        .onChangeComp(of: defersInitialSeasonLoad) { _, isDeferred in
            guard !isDeferred,
                  let tvShow,
                  let selectedSeason else { return }
            ensureSeasonDetailsLoaded(
                tvShowId: tvShow.id,
                season: selectedSeason,
                reason: "notification-route-finished"
            )
        }
        .onChangeComp(of: autoModeTargetToken) { _, newToken in
            if autoModeRetrySession.targetToken != newToken {
                autoModeRetrySession.reset(targetToken: newToken)
            }
        }
        .onChangeComp(of: selectedEpisodeForSearch?.id) { _, _ in
            revealSelectedEpisodePageIfNeeded()
        }
        .onChangeComp(of: activeSeasonDetail?.id) { _, _ in
            revealSelectedEpisodePageIfNeeded()
        }
        .onChangeComp(of: tvShow?.id) { _, _ in
            cuevanaDubLanguagesBySeason.removeAll()
            cuevanaDubProviderStatusBySeason.removeAll()
            cuevanaDubLoadGenerationBySeason.removeAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: MyDubListDubFilter.didRefreshNotification)) { _ in
            // Invalidate stale counts synchronously with the language change so
            // the previous filter can never briefly render the wrong episode list.
            animeDubEpisodeCountsBySeason.removeAll()
            animeDubCheckedEpisodesBySeason.removeAll()
            animeDubCompleteLanguagesBySeason.removeAll()
            animeDubEvidenceLanguagesBySeason.removeAll()
            animeDubEpisodeMetadataFailuresBySeason.removeAll()
            animeDubPremiereDatesBySeason.removeAll()
            animeDubFilterRevision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .activeProfileDidChange)) { _ in
            animeDubEpisodeCountsBySeason.removeAll()
            animeDubCheckedEpisodesBySeason.removeAll()
            animeDubCompleteLanguagesBySeason.removeAll()
            animeDubEvidenceLanguagesBySeason.removeAll()
            animeDubEpisodeMetadataFailuresBySeason.removeAll()
            animeDubPremiereDatesBySeason.removeAll()
            animeDubLanguagesBySeason.removeAll()
            animeDubProviderStatusBySeason.removeAll()
            animeDubLoadGenerationBySeason.removeAll()
            cuevanaDubLanguagesBySeason.removeAll()
            cuevanaDubProviderStatusBySeason.removeAll()
            cuevanaDubLoadGenerationBySeason.removeAll()
            animeDubFilterRevision += 1
            seasonLoadGeneration += 1
            seasonLoadTask?.cancel()
            seasonLoadTask = nil
            isLoadingSeason = false
#if !os(tvOS)
            cancelDownloadAll()
            showingDownloadSheet = false
#endif
        }
        .onDisappear {
#if !os(tvOS)
            if !showingDownloadSheet { cancelDownloadAll() }
#endif
            seasonLoadGeneration += 1
            seasonLoadTask?.cancel()
            seasonLoadTask = nil
        }
        .task(id: animeFillerRequestKey) {
            await loadFillerMarkersForSelectedSeason()
        }
        .sheet(isPresented: $showingSearchResults) {
            let featureMovieID = selectedEpisodePlaybackContext?.hasTrustedUnitProjection(showID: tvShow?.id ?? 0) == true
                ? selectedEpisodePlaybackContext?.unitProjection?.tmdbMovieID : nil
            let recoveryTargetToken = AutoModeMediaTargetToken.make(
                tmdbID: featureMovieID ?? tvShow?.id ?? 0,
                isMovie: featureMovieID != nil,
                episode: featureMovieID == nil ? selectedEpisodeForSearch : nil,
                playbackContext: selectedEpisodePlaybackContext
            )
            let recoveryIdentity = autoModeRetrySession.recoveryIdentity(for: recoveryTargetToken)
            let recoveryEpisode = selectedEpisodeForSearch
            let recoveryPlaybackContext = selectedEpisodePlaybackContext
            ModulesSearchResultsSheet(
                mediaTitle: featureMovieID == nil ? getSearchTitle() : selectedEpisodeForSearch?.name ?? getSearchTitle(),
                seasonTitleOverride: activeSeasonTitle,
                originalTitle: getOriginalTitle(for: selectedEpisodeForSearch),
                isMovie: featureMovieID != nil,
                isAnimeContent: false,
                selectedEpisode: featureMovieID == nil ? selectedEpisodeForSearch : nil,
                tmdbId: featureMovieID ?? tvShow?.id ?? 0,
                mediaYear: featureMovieID == nil ? sourceMatchingYear : selectedEpisodeForSearch?.airDate.flatMap { Int($0.prefix(4)) },
                animeSeasonTitle: isAnime ? activeSeasonTitle : nil,
                posterPath: featureMovieID == nil ? specialEpisodeContext?.posterUrl ?? tvShow?.posterPath : selectedSeason?.posterPath,
                originalAudioLanguage: tvShow?.originalLanguage,
                imdbId: featureMovieID == nil ? specialEpisodeContext?.imdbId ?? tvShow?.externalIds?.imdbId : selectedEpisodePlaybackContext?.unitProjection?.featureIMDbID,
                originalTMDBSeasonNumber: selectedEpisodePlaybackContext?.resolvedTMDBSeasonNumber ?? originalTMDBNumbers?.season,
                originalTMDBEpisodeNumber: selectedEpisodePlaybackContext?.resolvedTMDBEpisodeNumber ?? originalTMDBNumbers?.episode,
                specialTitleOnlySearch: selectedEpisodePlaybackContext?.titleOnlySearch ?? false,
                episodePlaybackContext: selectedEpisodePlaybackContext,
                autoModeOnly: AutoModeSettings.isEnabled(),
                autoModeRetrySession: autoModeRetrySession,
                autoModeRecoveryIdentity: recoveryIdentity,
                onAutoModePlaybackFailure: { report, identity in
                    Task { @MainActor in
                        handleAutoModePlaybackFailure(
                            report,
                            identity: identity,
                            episode: recoveryEpisode,
                            playbackContext: recoveryPlaybackContext
                        )
                    }
                },
                nextEpisodeNotificationRoute: nextEpisodeNotificationRoute,
                isAnimationGenre16: tvShow?.genres.contains { $0.id == 16 } ?? false
            )
        }
#if !os(tvOS)
        .alert("Episode details unavailable", isPresented: Binding(
            get: { downloadPreparationError != nil },
            set: { if !$0 { downloadPreparationError = nil } }
        )) {
            Button("OK", role: .cancel) { downloadPreparationError = nil }
        } message: {
            Text(downloadPreparationError ?? "")
        }
        .sheet(isPresented: $showingDownloadSheet, onDismiss: {
            if isDownloadingAll {
                if downloadWasEnqueued || downloadWasSkipped {

                    downloadWasEnqueued = false
                    downloadWasSkipped = false
                    if !downloadAllQueue.isEmpty {
                        let generation = downloadAllGeneration
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            guard generation == downloadAllGeneration, isDownloadAllCurrent else { return }
                            showNextDownloadSheet()
                        }
                    } else {
                        isDownloadingAll = false
                        downloadAllSpecialContext = nil
                        downloadEpisodePlaybackContext = nil
                    }
                } else {

                    downloadAllQueue.removeAll()
                    isDownloadingAll = false
                    downloadAllSpecialContext = nil
                    downloadEpisodePlaybackContext = nil
                }
            }
        }) {
            let featureContext = downloadEpisodePlaybackContext ?? selectedEpisodePlaybackContext
            let featureMovieID = featureContext?.hasTrustedUnitProjection(showID: tvShow?.id ?? 0) == true
                ? featureContext?.unitProjection?.tmdbMovieID : nil
            let featureEpisode = downloadEpisode ?? selectedEpisodeForSearch
            ModulesSearchResultsSheet(
                mediaTitle: featureMovieID == nil ? getSearchTitle() : featureEpisode?.name ?? getSearchTitle(),
                seasonTitleOverride: activeSeasonTitle,
                originalTitle: getOriginalTitle(for: downloadEpisode ?? selectedEpisodeForSearch),
                isMovie: featureMovieID != nil,
                isAnimeContent: isAnime,
                selectedEpisode: featureMovieID == nil ? featureEpisode : nil,
                tmdbId: featureMovieID ?? tvShow?.id ?? 0,
                mediaYear: featureMovieID == nil ? sourceMatchingYear : featureEpisode?.airDate.flatMap { Int($0.prefix(4)) },
                animeSeasonTitle: isAnime ? activeSeasonTitle : nil,
                posterPath: featureMovieID == nil ? downloadAllSpecialContext?.posterUrl ?? specialEpisodeContext?.posterUrl ?? tvShow?.posterPath : selectedSeason?.posterPath,
                originalAudioLanguage: tvShow?.originalLanguage,
                imdbId: featureMovieID == nil ? (downloadAllSpecialContext ?? specialEpisodeContext)?.imdbId
                    ?? tvShow?.externalIds?.imdbId : featureContext?.unitProjection?.featureIMDbID,
                originalTMDBSeasonNumber: downloadEpisodePlaybackContext?.resolvedTMDBSeasonNumber ?? selectedEpisodePlaybackContext?.resolvedTMDBSeasonNumber ?? originalTMDBNumbers?.season,
                originalTMDBEpisodeNumber: downloadEpisodePlaybackContext?.resolvedTMDBEpisodeNumber ?? selectedEpisodePlaybackContext?.resolvedTMDBEpisodeNumber ?? originalTMDBNumbers?.episode,
                specialTitleOnlySearch: (downloadEpisodePlaybackContext ?? selectedEpisodePlaybackContext)?.titleOnlySearch ?? false,
                episodePlaybackContext: downloadEpisodePlaybackContext ?? selectedEpisodePlaybackContext,
                downloadMode: true,
                autoModeOnly: AutoModeSettings.isEnabled(),
                onDownloadEnqueued: isDownloadingAll ? {
                    downloadWasEnqueued = true
                } : nil,
                onSkipRequested: isDownloadingAll ? {
                    downloadWasSkipped = true
                } : nil,
                isAnimationGenre16: tvShow?.genres.contains { $0.id == 16 } ?? false
            )
        }
#endif
        .alert("No Active Sources", isPresented: $showingNoServicesAlert) {
            Button("OK") { }
        } message: {
            Text("You don't have any active sources. Open Services settings to add or enable one.")
        }
    }

#if os(macOS)
    private func macEpisodesContent(tvShow: TMDBTVShowWithSeasons) -> some View {
        // Same one-section Anime Filters glass surface as
        // iOS/tvOS: GlassCardGroup with continuous gold lining.
        GlassCardGroup {
        VStack(alignment: .leading, spacing: 18) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 24) {
                    macEpisodesTitle
                    Spacer(minLength: 16)
                    macEpisodeControls(tvShow: tvShow)
                }
                VStack(alignment: .leading, spacing: 14) {
                    macEpisodesTitle
                    macEpisodeControls(tvShow: tvShow)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)

            pandoraSectionDivider

            if !useSeasonMenu {
                seasonSelectorStyled
            }
            seasonSelectorInsertedContent
            episodeListSection
        }
        .padding(.bottom, 14)
        }
        .pandoraReliquaryLining()
        .padding(.horizontal, 14)
        .environment(\.lunaGlassLining, .gold)
        .accessibilityIdentifier("mac.media.detail.episodes")
    }

    private var macEpisodesTitle: some View {
        Text((specialEpisodeContext?.title ?? String(localized: "Episodes")).uppercased())
            .font(KitsuneVisualTheme.kitsune.headingFont(size: 24))
            .fontWeight(.bold)
            .tracking(2.6)
            .foregroundStyle(sectionTitleColor)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func macEpisodeControls(tvShow: TMDBTVShowWithSeasons) -> some View {
        HStack(spacing: 14) {
            if useSeasonMenu {
                seasonMenu(for: tvShow)
                    .lineLimit(1)
                    .frame(maxWidth: 200)
            }
            if let activeSeasonDetail {
                episodePageMenu(for: activeSeasonDetail)
                    .lineLimit(1)
            }
            if activeSeasonDetail != nil && hasActiveSources {
                Button(action: startDownloadAllSeason) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 17))
                }
                .disabled(isDownloadingAll)
                .help("Download Season")
                .accessibilityLabel("Download Season")
            }
            Picker("Episode Layout", selection: $horizontalEpisodeList) {
                Image(systemName: "rectangle.grid.1x2")
                    .help("Horizontal Episodes")
                    .accessibilityLabel("Horizontal Episodes")
                    .tag(true)
                Image(systemName: "square.grid.2x2")
                    .help("Episode Grid")
                    .accessibilityLabel("Episode Grid")
                    .tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 72)
            .accessibilityIdentifier("mac.media.detail.episodeLayout")
        }
        .controlSize(.regular)
        .font(.system(size: 13, weight: .medium))
    }
#endif

    @ViewBuilder
    private var episodesSectionHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
        HStack {
            HStack(spacing: 10) {
                Image(systemName: "diamond.fill")
                    .font(.system(size: 7))
                    .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                    .accessibilityHidden(true)
                Text((specialEpisodeContext?.title ?? "Episodes").uppercased())
                    .font(sectionTitleFont)
                    .fontWeight(.bold)
                    .tracking(3.2)
            }
            .foregroundColor(sectionTitleColor)

            Spacer()

            if let activeSeasonDetail {
                episodePageMenu(for: activeSeasonDetail)
            }

#if !os(tvOS)
            if activeSeasonDetail != nil && hasActiveSources {
                Button(action: startDownloadAllSeason) {
                    Image(systemName: "arrow.down.circle")
                        .font(.title3)
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .background {
                            LunaLiquidGlassSurface(
                                shape: Circle(),
                                tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                                interactive: true
                            )
                        }
                        .overlay {
                            Circle()
                                .strokeBorder(KitsuneVisualTheme.kitsune.border.opacity(0.35), lineWidth: 0.7)
                                .padding(3)
                                .allowsHitTesting(false)
                        }
                }
                .buttonStyle(.plain)
                .disabled(isDownloadingAll)
                .accessibilityLabel("Download Season")
            }
#endif

        }
        // Italic serif season subtitle when the single season has
        // a real distinct name (specials already title the heading).
        if specialEpisodeContext == nil, let subtitle = pandoraSeasonSubtitle {
            Text(subtitle)
                .font(KitsuneVisualTheme.kitsune.headingFont(size: 16))
                .italic()
                .foregroundColor(KitsuneVisualTheme.kitsune.accent.opacity(0.92))
        }
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
    }

    @ViewBuilder
    private func seasonMenu(for tvShow: TMDBTVShowWithSeasons) -> some View {
        let seasons = tvShow.seasons.filter { $0.seasonNumber > 0 }

        if shouldShowSeasonSwitcher(for: seasons) {
            Menu {
                ForEach(seasons) { season in
                    Button(action: {
                        selectSeason(season, tvShowId: tvShow.id)
                    }) {
                        HStack {
                            Text(season.name)
                            if specialEpisodeContext == nil && selectedSeason?.id == season.id {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    .accessibilityIdentifier("mediaDetail.season.\(season.seasonNumber)")
                }
            } label: {
                HStack(spacing: 6) {
                    Text(currentSeasonTitle ?? selectedSeason?.name ?? "Season 1")
                        .font(KitsuneVisualTheme.kitsune.headingFont(size: 15))
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                }
                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background {
                    LunaLiquidGlassSurface(shape: Capsule(style: .continuous), tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38), interactive: true)
                }
            }
            .accessibilityIdentifier("mediaDetail.seasonPicker")
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private func episodePageMenu(for detail: TMDBSeasonDetail) -> some View {
        let pages = episodePages(for: detail)
        if pages.count > 1, let selectedPage = selectedEpisodePage(for: detail) {
            Menu {
                ForEach(pages) { page in
                    Button(action: {
                        selectEpisodePage(page, in: detail)
                    }) {
                        HStack {
                            Text(page.title)
                            if page.id == selectedPage.id {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(selectedPage.title)
                    Image(systemName: "chevron.down")
                        .font(.caption)
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background {
                    LunaLiquidGlassSurface(shape: Capsule(style: .continuous), tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38), interactive: true)
                }
            }
        }
    }

    /// Distinct season name for the italic subtitle; generic
    /// "Season N" names are already on the selector pill.
    private var pandoraSeasonSubtitle: String? {
        guard let name = selectedSeason?.name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty,
              name.lowercased() != "season \(selectedSeason?.seasonNumber ?? -1)"
        else { return nil }
        return name
    }

    /// Season carousel matching the 2027-01-01 model video: one dark
    /// glass capsule, the selected season centred in gold serif with a
    /// line–diamond–line rule under it, neighbours peeking dimmed at
    /// the capsule edges. Swiping/dragging moves the track with the
    /// finger (gold and diamond crossfade by proximity to centre),
    /// the subtitle swaps to the incoming season once it passes
    /// halfway, and release snaps to the nearest season with a short
    /// spring settle. Tapping a peeking neighbour slides it to centre
    /// the same way. Selection logic and accessibility identifiers
    /// are unchanged; tvOS keeps focusable buttons with no drag.
    @ViewBuilder
    private var seasonSelectorStyled: some View {
        if let tvShow = tvShow {
            let seasons = tvShow.seasons.filter { $0.seasonNumber > 0 }
            if shouldShowSeasonSwitcher(for: seasons) {
                GeometryReader { geometry in
                    seasonCarousel(
                        seasons: seasons,
                        tvShow: tvShow,
                        width: geometry.size.width
                    )
                }
                .frame(height: isTvOS ? 96 : 68)
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
            } else {
                EmptyView()
            }
        } else {
            EmptyView()
        }
    }

    private func seasonCarousel(
        seasons: [TMDBSeason],
        tvShow: TMDBTVShowWithSeasons,
        width: CGFloat
    ) -> some View {
        // Neighbour centres sit ~0.48 capsule widths from centre in
        // the video, so half their label peeks inside the capsule.
        let itemWidth = min(max(width * 0.48, 150), 340)
        let selectedIndex = seasons.firstIndex { $0.id == selectedSeason?.id } ?? 0
        let displayedIndex = seasonCarouselOffsetIndex ?? CGFloat(selectedIndex)

        return HStack(spacing: 0) {
            ForEach(Array(seasons.enumerated()), id: \.element.id) { index, season in
                seasonCarouselItem(
                    season: season,
                    tvShow: tvShow,
                    itemWidth: itemWidth,
                    proximity: max(0, 1 - abs(displayedIndex - CGFloat(index)))
                )
            }
        }
        .offset(x: width / 2 - itemWidth / 2 - displayedIndex * itemWidth)
        .frame(width: width, height: isTvOS ? 96 : 68, alignment: .leading)
        .clipShape(Capsule(style: .continuous))
        .lunaLiquidGlass(
            in: Capsule(style: .continuous),
            tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
            interactive: false,
            realGlass: true
        )
        .contentShape(Capsule(style: .continuous))
        // Tap / focus selection slides the track; mid-drag commits
        // are driven by the drag offset itself, not this animation.
        .animation(
            reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86),
            value: selectedSeason?.id
        )
#if !os(tvOS)
        .simultaneousGesture(
            DragGesture(minimumDistance: 10)
                .onChanged { value in
                    if seasonCarouselDragStartTranslation == nil {
                        // Horizontal intent only: a vertical page
                        // scroll starting on the capsule must not
                        // move the season track.
                        guard abs(value.translation.width)
                            >= abs(value.translation.height) else { return }
                        seasonCarouselDragStartTranslation = value.translation.width
                        seasonCarouselStartIndex = displayedIndex
                    }
                    let rawIndex = seasonCarouselStartIndex
                        - (value.translation.width
                            - (seasonCarouselDragStartTranslation ?? 0)) / itemWidth
                    seasonCarouselOffsetIndex = rubberBandedCarouselIndex(
                        rawIndex,
                        count: seasons.count
                    )
                    // Commit (and swap the subtitle) as soon as the
                    // incoming season passes halfway, as in the
                    // video; dragging back commits back.
                    let preview = min(
                        max(Int(rawIndex.rounded()), 0),
                        seasons.count - 1
                    )
                    seasonCarouselPreviewIndex = preview
                    if seasons[preview].id != selectedSeason?.id
                        || specialEpisodeContext != nil {
                        commitCarouselSeason(seasons[preview], tvShow: tvShow)
                    }
                }
                .onEnded { value in
                    guard seasonCarouselDragStartTranslation != nil else { return }
                    seasonCarouselDragStartTranslation = nil
                    seasonCarouselLastDragEnd = Date()
                    let dragTarget = Int(
                        (seasonCarouselOffsetIndex ?? CGFloat(selectedIndex)).rounded()
                    )
                    // Flick velocity may carry one season past the
                    // drag position, never more.
                    let predictedAdditionalTravel = value.predictedEndTranslation.width
                        - value.translation.width
                    let velocityTarget = Int(
                        ((seasonCarouselOffsetIndex ?? CGFloat(selectedIndex))
                            - predictedAdditionalTravel / itemWidth).rounded()
                    )
                    let target = min(
                        max(min(max(velocityTarget, dragTarget - 1), dragTarget + 1), 0),
                        seasons.count - 1
                    )
                    seasonCarouselPreviewIndex = nil
                    if reduceMotion {
                        seasonCarouselOffsetIndex = nil
                    } else {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                            seasonCarouselOffsetIndex = CGFloat(target)
                        }
                        // Hand control back to the selected season
                        // once the snap settles, so external season
                        // changes (specials, notification routes)
                        // move the track again.
                        let targetID = seasons[target].id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            if selectedSeason?.id == targetID {
                                seasonCarouselOffsetIndex = nil
                            }
                        }
                    }
                    if seasons[target].id != selectedSeason?.id
                        || specialEpisodeContext != nil {
                        commitCarouselSeason(seasons[target], tvShow: tvShow)
                    }
                }
        )
#endif
        .accessibilityIdentifier("mediaDetail.seasonPicker")
    }

    private func seasonCarouselItem(
        season: TMDBSeason,
        tvShow: TMDBTVShowWithSeasons,
        itemWidth: CGFloat,
        proximity: CGFloat
    ) -> some View {
        let isSelected = specialEpisodeContext == nil && selectedSeason?.id == season.id
        // Gold at centre, dim grey-lavender at the edges, crossfaded
        // continuously while swiping (video frames show both labels
        // half-lit mid-drag).
        let labelColor = Color(
            red: 0.62 + (0.93 - 0.62) * Double(proximity),
            green: 0.60 + (0.79 - 0.60) * Double(proximity),
            blue: 0.58 + (0.46 - 0.58) * Double(proximity)
        )
        return Button {
            if let lastDragEnd = seasonCarouselLastDragEnd,
               Date().timeIntervalSince(lastDragEnd) < 0.35 {
                return
            }
            if reduceMotion {
                commitCarouselSeason(season, tvShow: tvShow)
            } else {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    commitCarouselSeason(season, tvShow: tvShow)
                }
            }
        } label: {
            VStack(spacing: 5) {
                Text("SEASON \(season.seasonNumber)")
                    .font(KitsuneVisualTheme.kitsune.headingFont(size: isTvOS ? 26 : 17))
                    .tracking(2.2)
                    .foregroundColor(labelColor)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    carouselRule(flipped: true)
                    Image(systemName: "diamond.fill")
                        .font(.system(size: isTvOS ? 8 : 5))
                        .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                    carouselRule(flipped: false)
                }
                .opacity(0.12 + 0.88 * Double(proximity))
                .accessibilityHidden(true)
            }
            .frame(width: itemWidth, height: isTvOS ? 96 : 68)
            .contentShape(Rectangle())
        }
#if os(tvOS)
        .buttonStyle(TVMediaCardButtonStyle())
#else
        .buttonStyle(PlainButtonStyle())
#endif
        .accessibilityIdentifier("mediaDetail.season.\(season.seasonNumber)")
        .accessibilityLabel("Season \(season.seasonNumber)")
        .accessibilityValue(isSelected ? "Selected" : "")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func carouselRule(flipped: Bool) -> some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [
                        KitsuneVisualTheme.kitsune.accent.opacity(0),
                        KitsuneVisualTheme.kitsune.accent.opacity(0.85)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(width: isTvOS ? 52 : 34, height: 1)
            .scaleEffect(x: flipped ? -1 : 1, y: 1)
    }

    private func rubberBandedCarouselIndex(_ raw: CGFloat, count: Int) -> CGFloat {
        let upper = CGFloat(max(count - 1, 0))
        if raw < 0 { return raw * 0.35 }
        if raw > upper { return upper + (raw - upper) * 0.35 }
        return raw
    }

    private func commitCarouselSeason(_ season: TMDBSeason, tvShow: TMDBTVShowWithSeasons) {
        guard season.id != selectedSeason?.id || specialEpisodeContext != nil else { return }
#if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
#endif
        selectSeason(season, tvShowId: tvShow.id)
    }

    /// "Season 1 of 2 — Vampire Reign • 12 episodes" (model video),
    /// using the mid-drag preview season when swiping. The distinct
    /// season name is included only when it is not generic
    /// "Season N"; specials keep their own title.
    private func seasonCarouselSubtitle(seasons: [TMDBSeason]) -> String? {
        if let specialTitle = specialEpisodeContext?.title {
            return specialTitle
        }
        let index = seasonCarouselPreviewIndex
            ?? seasons.firstIndex { $0.id == selectedSeason?.id }
        guard let index, seasons.indices.contains(index) else {
            return pandoraSeasonSubtitle
        }
        let season = seasons[index]
        var parts = ["Season \(index + 1) of \(seasons.count)"]
        let name = season.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, name.lowercased() != "season \(season.seasonNumber)" {
            parts[0] += " — \(name)"
        }
        if season.episodeCount > 0 {
            parts.append(
                season.episodeCount == 1
                    ? "1 episode"
                    : "\(season.episodeCount) episodes"
            )
        }
        return parts.joined(separator: " • ")
    }

    @ViewBuilder
    private func seasonCard(_ season: TMDBSeason, tvShow: TMDBTVShowWithSeasons) -> some View {
        let isSelected = specialEpisodeContext == nil && selectedSeason?.id == season.id
        let accent = KitsuneVisualTheme.kitsune.accent
        let cardWidth: CGFloat = isTvOS ? 190 : 96
        let posterHeight: CGFloat = isTvOS ? 285 : 144

        Button {
            selectSeason(season, tvShowId: tvShow.id)
        } label: {
            VStack(spacing: 8) {
                ZStack(alignment: .bottom) {
                    KFImage(URL(string: season.fullPosterURL ?? tvShow.fullPosterURL ?? ""))
                        .placeholder {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color(red: 0.05, green: 0.06, blue: 0.14).opacity(0.55), Color.black.opacity(0.35)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: cardWidth, height: posterHeight)
                                .overlay(
                                    VStack(spacing: 4) {
                                        Image(systemName: "tv")
                                            .font(.title3)
                                        Text("S\(season.seasonNumber)")
                                            .font(.caption)
                                            .fontWeight(.bold)
                                    }
                                    .foregroundColor(.white.opacity(0.8))
                                )
                        }
                        .resizable()
                        .aspectRatio(2/3, contentMode: .fill)
                        .frame(width: cardWidth, height: posterHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.55)],
                        startPoint: .center,
                        endPoint: .bottom
                    )
                    .frame(width: cardWidth, height: posterHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .allowsHitTesting(false)

                    if season.episodeCount > 0 {
                        Text("\(season.episodeCount) EP")
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: isTvOS ? 20 : 10))
                            .fontWeight(.bold)
                            .tracking(0.8)
                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .lunaLiquidGlass(
                                in: Capsule(),
                                tint: Color(red: 0.07, green: 0.08, blue: 0.20).opacity(0.38),
                                interactive: false,
                                realGlass: true
                            )
                            .padding(.bottom, 7)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(
                            isSelected
                                ? AnyShapeStyle(accent)
                                : AnyShapeStyle(LunaGlassLining.gold.gradient),
                            lineWidth: isSelected ? 2.5 : 0.9
                        )
                )
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundColor(Color(red: 0.10, green: 0.07, blue: 0.02))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(accent))
                            .overlay(Circle().strokeBorder(LunaGlassLining.gold.gradient, lineWidth: 0.9))
                            .padding(6)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .shadow(
                    color: isSelected ? accent.opacity(0.55) : Color.black.opacity(0.25),
                    radius: isSelected ? 12 : 5,
                    x: 0,
                    y: isSelected ? 6 : 3
                )
                .scaleEffect(isSelected ? 1.0 : 0.96)
                .animation(.spring(response: 0.35, dampingFraction: 0.82), value: isSelected)

                Text(season.name)
                    .font(KitsuneVisualTheme.kitsune.headingFont(size: isTvOS ? 24 : 13))
                    .fontWeight(isSelected ? .semibold : .medium)
                    .lineLimit(1)
                    .multilineTextAlignment(.center)
                    .frame(width: cardWidth)
                    .foregroundColor(isSelected ? KitsuneVisualTheme.kitsune.accent : KitsuneVisualTheme.kitsune.primaryText.opacity(0.85))
            }
#if os(tvOS)
            .padding(.vertical, 16)
#endif
        }
#if os(tvOS)
        .buttonStyle(TVMediaCardButtonStyle())
#else
        .buttonStyle(PlainButtonStyle())
#endif
        .accessibilityIdentifier("mediaDetail.season.\(season.seasonNumber)")
    }

    private var usesEpisodeGrid: Bool {
#if os(macOS)
        true
#else
        isIPad
#endif
    }

    private var selectedSeasonPremiereLabel: String? {
        let originalLanguage = tvShow?.originalLanguage?.lowercased() ?? ""
        let requiresDubPremiere = !originalLanguage.hasPrefix("en") && !originalLanguage.hasPrefix("es")
        let premiereDate = requiresDubPremiere
            ? animeDubPremiereDatesBySeason[selectedSeason?.seasonNumber ?? -1]
            : nil
        if let premiereDate {
            let formatter = DateFormatter()
            formatter.locale = Locale.current
            formatter.timeZone = TimeZone.current
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            return formatter.string(from: premiereDate)
        }
        guard !requiresDubPremiere,
              let raw = selectedSeason?.airDate ?? activeSeasonDetail?.airDate,
              raw.count >= 10 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: String(raw.prefix(10))) else { return nil }
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    /// Episode list with the season-change transition: the incoming
    /// season's episodes slide in from the swipe direction with a
    /// fade once their payload lands (the previous season stays
    /// mounted while loading, so there is exactly one transition).
    /// Episodes are below the fold in the model video, so the exact
    /// list motion is not visible there; this keeps the same
    /// direction/spring language as the capsule. Reduce Motion
    /// gets a plain crossfade.
    private var episodeListSection: some View {
        episodeListContent
            .id(episodeListIdentity)
            .transition(
                reduceMotion
                    ? .opacity
                    : .asymmetric(
                        insertion: .offset(x: CGFloat(episodeTransitionDirection) * 48)
                            .combined(with: .opacity),
                        removal: .offset(x: CGFloat(-episodeTransitionDirection) * 48)
                            .combined(with: .opacity)
                    )
            )
            .animation(
                reduceMotion
                    ? .easeInOut(duration: 0.15)
                    : .spring(response: 0.42, dampingFraction: 0.88),
                value: episodeListIdentity
            )
            // No second panel: the surrounding GlassCardGroup
            // section is the one glass surface with the
            // continuous gold lining; episode cards are clear
            // glass inside it.
            .padding(.top, 12)
    }

    private var episodeListIdentity: String {
        "\(activeSeasonDetail?.id ?? -1)|\(specialEpisodeContext?.title ?? "")"
    }

    @ViewBuilder
    private var episodeListContent: some View {
        Group {
            if selectedSeasonIsUpcoming {
                HStack(spacing: 8) {
                    Image(systemName: "calendar")
                    Text("Season premieres")
                    Spacer()
                    Text(selectedSeasonPremiereLabel ?? "TBA")
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
                .font(KitsuneVisualTheme.kitsune.headingFont(size: 15))
                .foregroundColor(KitsuneVisualTheme.kitsune.primaryText.opacity(0.92))
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lunaPandoraGlass(
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                    tint: Color.clear,
                    interactive: false,
                    realGlass: true,
                    lining: .gold
                )
                .padding(.horizontal, 14)
                .accessibilityIdentifier("mediaDetail.seasonPremiereDate")
            }
            if let detail = activeSeasonDetail {
                let episodeItems = visibleEpisodeRenderItems(for: detail)
                if episodeItems.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "calendar.badge.clock")
                            .font(.title2)
                            .foregroundColor(KitsuneVisualTheme.kitsune.accent)
                        Text("No episodes available")
                            .font(KitsuneVisualTheme.kitsune.headingFont(size: 15))
                            .italic()
                            .foregroundColor(KitsuneVisualTheme.kitsune.primaryText.opacity(0.88))
                            .accessibilityIdentifier("mediaDetail.noAiredEpisodes")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .padding(.horizontal)
                } else if horizontalEpisodeList && isTvOS {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 15) {
                                ForEach(episodeItems) { item in
                                    createEpisodeCell(episode: item.episode, index: item.index, playbackContext: playbackContext(for: item.episode))
                                        .id(episodeAnchor(item.episode))
                                }
                            }
                        }
                        .onChangeComp(of: selectedEpisodeForSearch?.id) { _, _ in
                            revealSelectedEpisodePageIfNeeded()
                            guard let selectedEpisodeForSearch else { return }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                withAnimation(.easeInOut(duration: 0.32)) {
                                    proxy.scrollTo(episodeAnchor(selectedEpisodeForSearch), anchor: .center)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                } else if usesEpisodeGrid {
                    LazyVGrid(
                        columns: [
                            GridItem(
                                .adaptive(minimum: 300, maximum: 420),
                                spacing: 22,
                                alignment: .top
                            )
                        ],
                        alignment: .leading,
                        spacing: 28
                    ) {
                        ForEach(episodeItems) { item in
                            createEpisodeCell(
                                episode: item.episode,
                                index: item.index,
                                playbackContext: playbackContext(for: item.episode)
                            )
                            .id(episodeAnchor(item.episode))
                        }
                    }
                    .padding(.horizontal, 14)
                } else {
                    LazyVStack(spacing: 15) {
                        ForEach(episodeItems) { item in
                            createEpisodeCell(episode: item.episode, index: item.index, playbackContext: playbackContext(for: item.episode))
                                .id(episodeAnchor(item.episode))
                        }
                    }
                    .padding(.horizontal, 14)
                }
            } else if isLoadingSeason {
                LunaLoadingIndicator()
                    .scaleEffect(1.2)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            } else {
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func createEpisodeCell(episode: TMDBEpisode, index: Int, playbackContext: EpisodePlaybackContext? = nil) -> some View {
        if let tvShow = tvShow {
            let progress = playbackContext?.unitProjection?.tmdbMovieID.map {
                ProgressManager.shared.getMovieProgress(movieId: $0, title: episode.name)
            } ?? ProgressManager.shared.getEpisodeProgress(
                showId: tvShow.id,
                seasonNumber: episode.seasonNumber,
                episodeNumber: episode.episodeNumber,
                playbackContext: playbackContext
            )
            let isSelected = selectedEpisodeForSearch?.id == episode.id
            let showTitle = specialEpisodeContext?.title ?? tvShow.name
            let posterURL = specialEpisodeContext?.posterUrl ?? tvShow.fullPosterURL

            EpisodeCell(
                episode: episode,
                showId: tvShow.id,
                showTitle: showTitle,
                showPosterURL: posterURL,
                progress: progress,
                isSelected: isSelected,
                onTap: { episodeTapAction(episode: episode, playbackContext: playbackContext) },
                onMarkWatched: { markAsWatched(episode: episode, playbackContext: playbackContext) },
                onResetProgress: { resetProgress(episode: episode, playbackContext: playbackContext) },
                onDownload: episodeDownloadAction(for: episode, playbackContext: playbackContext),
                playbackContext: playbackContext,
                isAnimeContent: isAnime,
                showsSpanishDubBadge: false,
                episodeClassification: classification(for: episode),
                showsWatchProgress: false,
                dubLanguages: [],
                englishDubColor: KitsuneVisualTheme.kitsune.accent,
                spanishDubColor: KitsuneVisualTheme.kitsune.primaryText
            )
            .accessibilityIdentifier("mediaDetail.episode.s\(episode.seasonNumber).e\(episode.episodeNumber)")
        } else {
            EmptyView()
        }
    }

    private func classification(for episode: TMDBEpisode) -> AnimeEpisodeClassification {
        guard isAnime, specialEpisodeContext == nil,
              playbackContext(for: episode)?.supportsCanonicalEpisodeLookup != false,
              episodeClassificationProviderIDs[episode.seasonNumber] == animeSeasonAniListIds[episode.seasonNumber] else {
            return .unknown
        }
        return episodeClassificationsBySeason[episode.seasonNumber]?
            .classification(for: episode.episodeNumber) ?? .unknown
    }

    private var selectedSeasonIsUpcoming: Bool {
        let firstAirDate = Self.validatedAirDateString(selectedSeason?.airDate ?? activeSeasonDetail?.airDate)
        if let firstAirDate { return firstAirDate > currentAirDateString() }
        // TMDB commonly creates a season record before announcing its first
        // episode. A zero-episode season with no date is still unaired: show
        // TBA and do not start per-episode dub verification.
        return selectedSeason?.episodeCount == 0
    }

    private var animeFillerRequestKey: String {
        guard isAnime,
              specialEpisodeContext == nil,
              let seasonNumber = selectedSeason?.seasonNumber,
              animeEpisodeContextIndex.episodes(seasonNumber: seasonNumber).allSatisfy({ $0.unitProjection == nil }),
              let providerId = animeSeasonAniListIds[seasonNumber] else {
            return "none"
        }
        return "\(seasonNumber):\(providerId)"
    }

    @MainActor
    private func loadFillerMarkersForSelectedSeason() async {
        guard isAnime,
              specialEpisodeContext == nil,
              let seasonNumber = selectedSeason?.seasonNumber,
              animeEpisodeContextIndex.episodes(seasonNumber: seasonNumber).allSatisfy({ $0.unitProjection == nil }),
              let providerId = animeSeasonAniListIds[seasonNumber] else {
            return
        }

        if episodeClassificationsBySeason[seasonNumber] != nil,
           episodeClassificationProviderIDs[seasonNumber] == providerId { return }
        let owner = ProfileManager.shared.activeProfileID
        let scopeGeneration = ServiceStoreScope.generation
        let malId: Int?
        if providerId < 0 {
            malId = RemoteMediaNumericBoundary.positiveMagnitude(providerId)
        } else {
            malId = await AniMapMappingService.shared.mappings(forAniListId: providerId)
                .first(where: { $0.anilistId == providerId })?.malId
        }

        guard !Task.isCancelled, let malId, malId > 0,
              owner == ProfileManager.shared.activeProfileID,
              scopeGeneration == ServiceStoreScope.generation else { return }

        do {
            let classifications = try await AnimeFillerService.shared.episodeClassifications(malId: malId)
            guard !Task.isCancelled,
                  owner == ProfileManager.shared.activeProfileID,
                  scopeGeneration == ServiceStoreScope.generation,
                  selectedSeason?.seasonNumber == seasonNumber,
                  animeSeasonAniListIds[seasonNumber] == providerId else { return }
            episodeClassificationsBySeason[seasonNumber] = classifications
            episodeClassificationProviderIDs[seasonNumber] = providerId
            Logger.shared.log(
                "AnimeFiller: loaded season=\(seasonNumber) malId=\(malId) fillerEpisodes=\(classifications.explicitFillerCount)",
                type: "AniList"
            )
        } catch is CancellationError {
            return
        } catch {
            Logger.shared.log(
                "AnimeFiller: failed season=\(seasonNumber) malId=\(malId) error=\(error.localizedDescription)",
                type: "Error"
            )
        }
    }

    private func episodeDownloadAction(
        for episode: TMDBEpisode,
        playbackContext: EpisodePlaybackContext?
    ) -> (() -> Void)? {
#if os(tvOS)
        nil
#else
        return {
            if hasActiveSources {
                downloadEpisode = episode
                selectedEpisodeForSearch = episode
                selectedEpisodePlaybackContext = playbackContext
                downloadEpisodePlaybackContext = playbackContext
                showingDownloadSheet = true
            } else {
                showingNoServicesAlert = true
            }
        }
#endif
    }

    private func episodeTapAction(episode: TMDBEpisode, playbackContext: EpisodePlaybackContext? = nil) {
        selectedEpisodeForSearch = episode
        selectedEpisodePlaybackContext = playbackContext
#if !os(tvOS)
        if preferDownloadedMedia,
           let item = downloadedItem(for: episode) {
            playDownloadedItem(
                item,
                canonicalPlaybackContext: playbackContext ?? self.playbackContext(for: episode)
            )
            return
        }
#endif
        searchInServicesForEpisode(episode: episode, playbackContext: playbackContext)
    }

#if !os(tvOS)
    private func downloadedItem(for episode: TMDBEpisode) -> DownloadItem? {
        guard let tvShow else { return nil }
        return downloadManager.completedEpisodeDownloadItem(
            tmdbId: tvShow.id,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            playbackContext: playbackContext(for: episode)
        )
    }

    private func playDownloadedItem(
        _ item: DownloadItem,
        from presenter: LunaPresentationController? = nil,
        canonicalPlaybackContext: EpisodePlaybackContext? = nil
    ) {
        guard let fileURL = downloadManager.localFileURL(for: item) else {
            Logger.shared.log("Downloaded file not found for: \(item.id)", type: "Download")
            return
        }
        guard let originatingPresenter = presenter ?? downloadedPlaybackPresenter() else {
            Logger.shared.log("Downloaded playback has no presenter in its originating scene", type: "Player")
            return
        }

        let subtitles = downloadManager.localSubtitleURL(for: item).map { [$0.absoluteString] } ?? []
        let effectiveContext = canonicalPlaybackContext ?? item.episodePlaybackContext
        guard let effectiveMediaInfo = DownloadedAnimeUnitPlaybackPolicy.mediaInfo(for: item, context: effectiveContext) else { return }
        let nextEpisodeRequest: ((_ seasonNumber: Int, _ episodeNumber: Int) -> Void)? = item.isMovie ? nil : { [weak originatingPresenter] seasonNumber, episodeNumber in
            guard let originatingPresenter else { return }
            let nextContext = downloadedPlaybackContext(
                currentContext: effectiveContext,
                isAnimeRequest: isAnime || item.isAnime || effectiveContext?.hasAnimeMediaId == true,
                requestedSeasonNumber: seasonNumber,
                requestedEpisodeNumber: episodeNumber
            )
            guard let nextItem = nextDownloadedEpisode(
                for: item.tmdbId,
                requestedSeasonNumber: seasonNumber,
                requestedEpisodeNumber: episodeNumber,
                currentItemId: item.id,
                currentPlaybackContext: effectiveContext,
                allowNextAvailableFallback: false
            ) else {
                Logger.shared.log("NextEpisode: No downloaded next episode found for tmdbId=\(item.tmdbId) after \(item.id)", type: "Player")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self.playDownloadedItem(
                    nextItem,
                    from: originatingPresenter,
                    canonicalPlaybackContext: nextContext
                )
            }
        }
        let nextSeasonNumber = effectiveContext?.localSeasonNumber ?? item.seasonNumber ?? 0
        let nextEpisodeNumber = RemoteMediaNumericBoundary.adding(
            effectiveContext?.localEpisodeNumber ?? item.episodeNumber ?? 0,
            1
        ) ?? 0
        let localNextEpisode: DownloadItem? = item.isMovie ? nil : nextDownloadedEpisode(
            for: item.tmdbId,
            requestedSeasonNumber: nextSeasonNumber,
            requestedEpisodeNumber: nextEpisodeNumber,
            currentItemId: item.id,
            currentPlaybackContext: effectiveContext
        )
        let request = PlaybackRequest(
            url: fileURL,
            subtitles: subtitles,
            mediaInfo: effectiveMediaInfo,
            mediaYear: sourceMatchingYear,
            episodePlaybackContext: effectiveContext,
            title: item.playerTitleBase,
            subtitle: item.displayTitle,
            artworkURL: item.posterURL.flatMap(URL.init(string:)),
            isAnime: item.isAnime || effectiveContext?.hasAnimeMediaId == true,
            isAnimation: tvShow?.genres.contains { $0.id == 16 } ?? false,
            originalTMDBSeasonNumber: effectiveContext?.resolvedTMDBSeasonNumber,
            originalTMDBEpisodeNumber: effectiveContext?.resolvedTMDBEpisodeNumber,
            onRequestNextEpisode: nextEpisodeRequest,
            localNextEpisodeFallback: PlaybackEpisodeCoordinate(
                seasonNumber: localNextEpisode?.seasonNumber,
                episodeNumber: localNextEpisode?.episodeNumber
            )
        )
        PlaybackCoordinator.shared.present(request, from: originatingPresenter)
    }

    @MainActor
    private func downloadedPlaybackPresenter() -> LunaPresentationController? {
#if os(macOS)
        return LunaPresentation.current()
#else
        let activeScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let scene: UIWindowScene?
        if let presentationSceneIdentifier {
            scene = activeScenes.first(where: {
                $0.session.persistentIdentifier == presentationSceneIdentifier
            })
        } else {
            scene = activeScenes.count == 1 ? activeScenes.first : nil
        }
        let window = scene?.windows.first(where: { $0.isKeyWindow && $0.rootViewController != nil })
            ?? scene?.windows.first(where: {
                !$0.isHidden && $0.alpha > 0 && $0.windowLevel == .normal && $0.rootViewController != nil
            })
        return window?.rootViewController?.topmostViewController()
#endif
    }
#endif

    private func pageSourceEpisodes(for detail: TMDBSeasonDetail) -> [TMDBEpisode] {
        return visibleEpisodes(for: detail)
    }

    private func episodePages(for detail: TMDBSeasonDetail) -> [EpisodePage] {
        let episodes = pageSourceEpisodes(for: detail)
        return stride(from: 0, to: episodes.count, by: episodePageSize).map { startIndex in
            EpisodePage(
                startIndex: startIndex,
                endIndex: min(startIndex + episodePageSize, episodes.count)
            )
        }
    }

    private func episodePageKey(for detail: TMDBSeasonDetail) -> String {
        if let specialEpisodeContext {
            return "special-\(specialEpisodeContext.id)"
        }
        return "season-\(detail.id)-\(detail.seasonNumber)"
    }

    private func selectedEpisodePage(for detail: TMDBSeasonDetail) -> EpisodePage? {
        let pages = episodePages(for: detail)
        let selectedStart = selectedEpisodePageStartByKey[episodePageKey(for: detail)] ?? 0
        return pages.first(where: { $0.startIndex == selectedStart }) ?? pages.first
    }

    private func selectEpisodePage(_ page: EpisodePage, in detail: TMDBSeasonDetail) {
#if !os(tvOS)
        if isDownloadingAll && !showingDownloadSheet {
            seasonLoadTask?.cancel()
            seasonLoadGeneration += 1
            seasonLoadTask = nil
            cancelDownloadAll()
            isLoadingSeason = false
        }
#endif
        let detailKey = episodePageKey(for: detail)
        let hydrationKey = "\(detailKey)-\(page.startIndex)"
        guard isAnime,
              specialEpisodeContext == nil,
              !hydratedAnimeEpisodePageKeys.contains(hydrationKey),
              let tvShow,
              let selectedSeason,
              page.startIndex < page.endIndex else {
            selectedEpisodePageStartByKey[detailKey] = page.startIndex
            return
        }

        let displayedEpisodes = pageSourceEpisodes(for: detail)
        guard page.endIndex <= displayedEpisodes.count else {
            selectedEpisodePageStartByKey[detailKey] = page.startIndex
            return
        }
        let pageEpisodeNumbers = Set(displayedEpisodes[page.startIndex..<page.endIndex].map(\.episodeNumber))
        let sourceEpisodes = animeEpisodeContextIndex
            .episodes(seasonNumber: selectedSeason.seasonNumber)
            .filter { pageEpisodeNumbers.contains($0.number) }
        guard !sourceEpisodes.isEmpty else {
            selectedEpisodePageStartByKey[detailKey] = page.startIndex
            return
        }

        seasonLoadTask?.cancel()
        seasonLoadGeneration += 1
        let generation = seasonLoadGeneration
        isLoadingSeason = true
        seasonLoadTask = Task {
            do {
                let hydrated = try await AniListService.shared.hydrateAnimeSeasonDetail(
                    tmdbShowId: tvShow.id,
                    season: selectedSeason,
                    episodes: sourceEpisodes,
                    tmdbService: tmdbService
                )
                let replacements = Dictionary(
                    hydrated.episodes.map { ($0.episodeNumber, $0) },
                    uniquingKeysWith: { existing, _ in existing }
                )
                let merged = TMDBSeasonDetail(
                    id: detail.id,
                    name: detail.name,
                    overview: detail.overview,
                    posterPath: detail.posterPath,
                    seasonNumber: detail.seasonNumber,
                    airDate: detail.airDate,
                    episodes: detail.episodes.map { replacements[$0.episodeNumber] ?? $0 }
                )
                await MainActor.run {
                    guard !Task.isCancelled,
                          generation == self.seasonLoadGeneration,
                          self.selectedSeason?.id == selectedSeason.id else { return }
                    self.seasonDetail = merged
                    self.hydratedAnimeEpisodePageKeys.insert(hydrationKey)
                    self.selectedEpisodePageStartByKey[detailKey] = page.startIndex
                    self.isLoadingSeason = false
                    self.seasonLoadTask = nil
                }
            } catch {
                await MainActor.run {
                    guard generation == self.seasonLoadGeneration else { return }
                    self.selectedEpisodePageStartByKey[detailKey] = page.startIndex
                    self.isLoadingSeason = false
                    self.seasonLoadTask = nil
                }
            }
        }
    }

    private func visibleEpisodeRenderItems(for detail: TMDBSeasonDetail) -> [EpisodeRenderItem] {
        let items = episodeRenderItems(for: detail)
        let pagedItems: [EpisodeRenderItem]
        if let page = selectedEpisodePage(for: detail), page.startIndex < page.endIndex {
            let source = pageSourceEpisodes(for: detail)
            guard page.endIndex <= source.count else { return [] }
            let identifiers = Set(source[page.startIndex..<page.endIndex].map { "\($0.seasonNumber):\($0.episodeNumber):\($0.id)" })
            pagedItems = items.filter { identifiers.contains("\($0.episode.seasonNumber):\($0.episode.episodeNumber):\($0.episode.id)") }
        } else {
            pagedItems = items
        }
        return pagedItems
    }

    private func revealSelectedEpisodePageIfNeeded() {
        guard let detail = activeSeasonDetail,
              let selectedEpisodeForSearch,
              let index = pageSourceEpisodes(for: detail).firstIndex(where: {
                  $0.seasonNumber == selectedEpisodeForSearch.seasonNumber
                      && $0.episodeNumber == selectedEpisodeForSearch.episodeNumber
              }) else { return }
        let pageStart = (index / episodePageSize) * episodePageSize
        let key = episodePageKey(for: detail)
        if selectedEpisodePageStartByKey[key] != pageStart {
            selectedEpisodePageStartByKey[key] = pageStart
        }
    }

    private func episodeAnchor(_ episode: TMDBEpisode) -> String {
        MediaDetailEpisodeAnchor.id(for: episode)
    }

#if !os(tvOS)
    private func nextDownloadedEpisode(
        for tmdbId: Int,
        requestedSeasonNumber: Int,
        requestedEpisodeNumber: Int,
        currentItemId: String,
        currentPlaybackContext: EpisodePlaybackContext? = nil,
        allowNextAvailableFallback: Bool = true
    ) -> DownloadItem? {
        let currentItem = downloadManager.completedDownloads.first { $0.id == currentItemId }
        let currentContext = currentPlaybackContext ?? currentItem?.episodePlaybackContext
        let isAnimeRequest = isAnime
            || currentItem?.isAnime == true
            || currentContext?.hasAnimeMediaId == true
        let requestedContext = downloadedPlaybackContext(
            currentContext: currentContext,
            isAnimeRequest: isAnimeRequest,
            requestedSeasonNumber: requestedSeasonNumber,
            requestedEpisodeNumber: requestedEpisodeNumber
        )

        if !isAnimeRequest || requestedContext != nil,
           let requested = downloadManager.completedEpisodeDownloadItem(
               tmdbId: tmdbId,
               seasonNumber: requestedSeasonNumber,
               episodeNumber: requestedEpisodeNumber,
               playbackContext: requestedContext
           ),
           requested.id != currentItemId {
            return requested
        }

        guard !isAnimeRequest else { return nil }
        let episodes = downloadManager.completedDownloads
            .filter {
                !$0.isMovie &&
                $0.tmdbId == tmdbId &&
                $0.seasonNumber != nil &&
                $0.episodeNumber != nil &&
                downloadManager.localFileURL(for: $0) != nil
            }
            .sorted {
                if $0.seasonNumber == $1.seasonNumber {
                    return ($0.episodeNumber ?? 0) < ($1.episodeNumber ?? 0)
                }
                return ($0.seasonNumber ?? 0) < ($1.seasonNumber ?? 0)
            }

        guard allowNextAvailableFallback else { return nil }

        guard let currentIndex = episodes.firstIndex(where: { $0.id == currentItemId }) else { return nil }
        let nextIndex = episodes.index(after: currentIndex)
        guard nextIndex < episodes.endIndex else { return nil }
        return episodes[nextIndex]
    }

    private func downloadedPlaybackContext(
        currentContext: EpisodePlaybackContext?,
        isAnimeRequest: Bool,
        requestedSeasonNumber: Int,
        requestedEpisodeNumber: Int
    ) -> EpisodePlaybackContext? {
        if let currentContext,
           currentContext.localSeasonNumber == requestedSeasonNumber {
            return currentContext.forEpisodeNumber(requestedEpisodeNumber)
        }
        guard isAnimeRequest,
              currentContext?.isSpecial != true else { return nil }
        let placeholder = TMDBEpisode(
            id: RemoteMediaNumericBoundary.syntheticIdentifier([
                (tvShow?.id ?? 0, 1_000_000),
                (requestedSeasonNumber, 10_000),
                (requestedEpisodeNumber, 1)
            ]),
            name: "Episode \(requestedEpisodeNumber)",
            overview: nil,
            stillPath: nil,
            episodeNumber: requestedEpisodeNumber,
            seasonNumber: requestedSeasonNumber,
            airDate: nil,
            runtime: nil,
            voteAverage: 0,
            voteCount: 0
        )
        return playbackContext(for: placeholder)
    }
#endif

    private var originalTMDBNumbers: (season: Int, episode: Int)? {
        guard isAnime,
              let ep = selectedEpisodeForSearch,
              let match = animeEpisodeContextIndex.episode(
                seasonNumber: ep.seasonNumber,
                episodeNumber: ep.episodeNumber
              ),
              let s = match.tmdbSeasonNumber,
              let e = match.tmdbEpisodeNumber
        else { return nil }
        return (s, e)
    }

    private func searchInServicesForEpisode(episode: TMDBEpisode, playbackContext: EpisodePlaybackContext? = nil) {
        guard (tvShow?.name) != nil else {
            return
        }

        if !hasActiveSources {
            showingNoServicesAlert = true
            return
        }

        selectedEpisodePlaybackContext = playbackContext
        let targetToken = AutoModeMediaTargetToken.make(
            tmdbID: tvShow?.id ?? 0,
            isMovie: false,
            episode: episode,
            playbackContext: playbackContext
        )
        autoModeRetrySession.reset(targetToken: targetToken)
        showingSearchResults = true
    }

    @MainActor
    private func handleAutoModePlaybackFailure(
        _ report: PlaybackFailureReport,
        identity: AutoModePlaybackRecoveryIdentity,
        episode: TMDBEpisode?,
        playbackContext: EpisodePlaybackContext?
    ) {
        guard report.context.autoMode,
              autoModeRetrySession.matches(identity),
              selectedEpisodeForSearch?.seasonNumber == episode?.seasonNumber,
              selectedEpisodeForSearch?.episodeNumber == episode?.episodeNumber else {
            return
        }
        autoModeRetrySession.recordPlaybackFailure(report)
        selectedEpisodePlaybackContext = playbackContext
        showingSearchResults = true
        Logger.shared.log(
            "TVShowSeasonsSection: Auto Mode playback failed source=\(report.context.sourceName) retry=\(autoModeRetrySession.retryCount); reopening remaining sources",
            type: "Player"
        )
    }

    private func markAsWatched(episode: TMDBEpisode, playbackContext: EpisodePlaybackContext? = nil) {
        guard let tvShow = tvShow else {
            return
        }
        guard playbackContext?.hasTrustedUnitProjection(showID: tvShow.id) != false else { return }
        if let movieID = playbackContext?.unitProjection?.tmdbMovieID {
            ProgressManager.shared.markMovieAsWatched(movieId: movieID, title: episode.name,
                posterURL: selectedSeason?.fullPosterURL ?? tvShow.fullPosterURL, playbackContext: playbackContext)
            return
        }
        ProgressManager.shared.markEpisodeAsWatched(
            showId: tvShow.id,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            playbackContext: playbackContext,
            isAnime: isAnime
        )
    }

    private func resetProgress(episode: TMDBEpisode, playbackContext: EpisodePlaybackContext? = nil) {
        guard let tvShow = tvShow else {
            return
        }
        guard playbackContext?.hasTrustedUnitProjection(showID: tvShow.id) != false else { return }
        if let movieID = playbackContext?.unitProjection?.tmdbMovieID {
            ProgressManager.shared.markMovieAsUnwatched(movieId: movieID, title: episode.name, posterURL: tvShow.fullPosterURL)
            return
        }
        ProgressManager.shared.resetEpisodeProgress(
            showId: tvShow.id,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            playbackContext: playbackContext
        )
    }

    private func selectSeason(_ season: TMDBSeason, tvShowId: Int) {
#if !os(tvOS)
        if !showingDownloadSheet { cancelDownloadAll() }
#endif
        let wasShowingSpecial = specialEpisodeContext != nil
        if let previousSeasonNumber = selectedSeason?.seasonNumber,
           season.seasonNumber != previousSeasonNumber {
            episodeTransitionDirection = season.seasonNumber > previousSeasonNumber ? 1 : -1
        }
        specialEpisodeContext = nil
        selectedEpisodePlaybackContext = nil
#if !os(tvOS)
        downloadEpisodePlaybackContext = nil
        downloadAllSpecialContext = nil
#endif
        selectedSeason = season
        if wasShowingSpecial {
            selectedEpisodeForSearch = seasonDetail.flatMap { visibleEpisodes(for: $0).first }
        }
        currentSeasonTitle = isAnime ? (animeSeasonTitles?[season.seasonNumber] ?? season.name) : nil
        loadSeasonDetails(tvShowId: tvShowId, season: season)
    }

    private func loadSeasonDetails(tvShowId: Int, season: TMDBSeason) {
        guard seasonDetail?.seasonNumber != season.seasonNumber || seasonDetail?.id != season.id else {
            currentSeasonTitle = isAnime ? (animeSeasonTitles?[season.seasonNumber] ?? season.name) : nil
            isLoadingSeason = false
            if specialEpisodeContext == nil, let detail = seasonDetail {
                selectedEpisodeForSearch = preferredEpisodeAfterSeasonLoad(detail)
            }
            return
        }
        guard loadingSeasonID != season.id else { return }
        seasonLoadTask?.cancel()
        seasonLoadGeneration += 1
        let generation = seasonLoadGeneration
        loadingSeasonID = season.id
        // Keep the previous season payload mounted while the next season hydrates.
        // Clearing it here replaces the entire episode list with the loading view and
        // produces a visible flash on every rapid season change.
        currentSeasonTitle = isAnime ? (animeSeasonTitles?[season.seasonNumber] ?? season.name) : nil
        isLoadingSeason = true
        selectedEpisodeForSearch = nil
        selectedEpisodePlaybackContext = nil
#if !os(tvOS)
        downloadEpisodePlaybackContext = nil
#endif

        seasonLoadTask = Task {
            do {

                if isAnime, animeEpisodes != nil {
                    let seasonEpisodes = animeEpisodeContextIndex.episodes(seasonNumber: season.seasonNumber)
                    let detail = try await AniListService.shared.hydrateAnimeSeasonDetail(
                        tmdbShowId: tvShowId,
                        season: season,
                        episodes: seasonEpisodes,
                        tmdbService: tmdbService
                    )

                    await MainActor.run {
                        guard !Task.isCancelled,
                              generation == self.seasonLoadGeneration,
                              self.selectedSeason?.id == season.id else { return }
                        self.seasonDetail = detail
                        self.loadingSeasonID = nil
                        self.isLoadingSeason = false
                        self.seasonLoadTask = nil
                        if self.specialEpisodeContext == nil {
                            self.selectedEpisodeForSearch = self.preferredEpisodeAfterSeasonLoad(detail)
                        }
                    }
                } else {

                    let detail = try await tmdbService.getSeasonDetails(tvShowId: tvShowId, seasonNumber: season.seasonNumber)
                    await MainActor.run {
                        guard !Task.isCancelled,
                              generation == self.seasonLoadGeneration,
                              self.selectedSeason?.id == season.id else { return }
                        self.seasonDetail = detail
                        self.loadingSeasonID = nil
                        self.isLoadingSeason = false
                        self.seasonLoadTask = nil
                        if self.specialEpisodeContext == nil {
                            self.selectedEpisodeForSearch = self.preferredEpisodeAfterSeasonLoad(detail)
                        }
                    }
                }
            } catch is CancellationError {
                await MainActor.run {
                    guard generation == self.seasonLoadGeneration else { return }
                    self.seasonLoadTask = nil
                    self.loadingSeasonID = nil
                    self.isLoadingSeason = false
                }
            } catch {
                await MainActor.run {
                    guard generation == self.seasonLoadGeneration else { return }
                    self.seasonLoadTask = nil
                    self.loadingSeasonID = nil
                    self.isLoadingSeason = false
                }
            }
        }
    }

    private func preferredEpisodeAfterSeasonLoad(_ detail: TMDBSeasonDetail) -> TMDBEpisode? {
        if let selectedEpisodeForSearch,
           selectedEpisodeForSearch.seasonNumber == detail.seasonNumber,
           let matching = visibleEpisodes(for: detail).first(where: {
               $0.episodeNumber == selectedEpisodeForSearch.episodeNumber
           }) {
            return matching
        }
        return visibleEpisodes(for: detail).first
    }

    private func ensureSeasonDetailsLoaded(tvShowId: Int, season: TMDBSeason, reason: String) {
        guard SeasonDetailsInitialLoadPolicy.shouldLoad(
            selectedSeasonID: season.id,
            loadedSeasonID: seasonDetail?.id,
            loadingSeasonID: loadingSeasonID,
            isDeferred: defersInitialSeasonLoad
        ) else {
            return
        }
        if let cachedDetail = seasonDetail,
           cachedDetail.seasonNumber == season.seasonNumber,
           cachedDetail.id == season.id {
            currentSeasonTitle = isAnime ? (animeSeasonTitles?[season.seasonNumber] ?? season.name) : nil
            isLoadingSeason = false
            return
        }

        loadSeasonDetails(tvShowId: tvShowId, season: season)
    }

#if !os(tvOS)
    private func startDownloadAllSeason() {
        guard !isDownloadingAll, let detail = activeSeasonDetail else { return }
        downloadFillerPreparationTask?.cancel()
        downloadFillerPreparationTask = nil
        downloadAllSkipFiller = ProfileSettingsStore.active.bool(forKey: DownloadAllFillerPolicy.enabledKey)
        downloadAllGeneration = UUID()
        downloadAllOwner = ProfileManager.shared.activeProfileID
        downloadAllScopeGeneration = ServiceStoreScope.generation
        let downloadGeneration = downloadAllGeneration
        if isAnime,
           specialEpisodeContext == nil, !showUnairedEpisodes,
           detail.episodes.contains(where: { Self.validatedAirDateString($0.airDate) == nil }),
           let tvShow, let selectedSeason {
            let sourceEpisodes = animeEpisodeContextIndex.episodes(seasonNumber: selectedSeason.seasonNumber)
            guard !sourceEpisodes.isEmpty else {
                downloadPreparationError = "Pandora could not load the episode air dates. Try again when episode details are available."
                return
            }
            seasonLoadTask?.cancel()
            seasonLoadGeneration += 1
            let generation = seasonLoadGeneration
            isLoadingSeason = true
            isDownloadingAll = true
            seasonLoadTask = Task {
                do {
                    var replacements: [Int: TMDBEpisode] = [:]
                    for start in stride(from: 0, to: sourceEpisodes.count, by: episodePageSize) {
                        try Task.checkCancellation()
                        let end = min(start + episodePageSize, sourceEpisodes.count)
                        let hydrated = try await AniListService.shared.hydrateAnimeSeasonDetail(
                            tmdbShowId: tvShow.id,
                            season: selectedSeason,
                            episodes: Array(sourceEpisodes[start..<end]),
                            tmdbService: tmdbService
                        )
                        for episode in hydrated.episodes { replacements[episode.episodeNumber] = episode }
                    }
                    let merged = TMDBSeasonDetail(
                        id: detail.id,
                        name: detail.name,
                        overview: detail.overview,
                        posterPath: detail.posterPath,
                        seasonNumber: detail.seasonNumber,
                        airDate: detail.airDate,
                        episodes: detail.episodes.map { replacements[$0.episodeNumber] ?? $0 }
                    )
                    await MainActor.run {
                        guard !Task.isCancelled, generation == self.seasonLoadGeneration,
                              downloadGeneration == self.downloadAllGeneration, self.isDownloadAllCurrent,
                              self.selectedSeason?.id == selectedSeason.id else { return }
                        self.seasonDetail = merged
                        self.isLoadingSeason = false
                        self.isDownloadingAll = false
                        self.seasonLoadTask = nil
                        self.prepareDownloadAllSeason(merged)
                    }
                } catch {
                    await MainActor.run {
                        guard generation == self.seasonLoadGeneration,
                              downloadGeneration == self.downloadAllGeneration, self.isDownloadAllCurrent else { return }
                        self.isLoadingSeason = false
                        self.isDownloadingAll = false
                        self.seasonLoadTask = nil
                        if !(error is CancellationError) {
                            self.downloadPreparationError = "Pandora could not load the episode air dates. Nothing was queued. Please try again."
                        }
                    }
                }
            }
            return
        }
        prepareDownloadAllSeason(detail)
    }

    private func prepareDownloadAllSeason(_ detail: TMDBSeasonDetail) {
        guard isDownloadAllCurrent else { return }
        guard downloadAllSkipFiller, isAnime, specialEpisodeContext == nil else {
            beginDownloadAllSeason(detail)
            return
        }
        let generation = downloadAllGeneration
        let seasonID = selectedSeason?.id
        let providerID = animeSeasonAniListIds[detail.seasonNumber]
        isDownloadingAll = true
        downloadFillerPreparationTask = Task { @MainActor in
            await loadFillerMarkersForSelectedSeason()
            guard !Task.isCancelled, generation == downloadAllGeneration, isDownloadAllCurrent else { return }
            downloadFillerPreparationTask = nil
            guard selectedSeason?.id == seasonID,
                  animeSeasonAniListIds[detail.seasonNumber] == providerID,
                  specialEpisodeContext == nil else {
                cancelDownloadAll()
                return
            }
            beginDownloadAllSeason(detail)
        }
    }

    private func beginDownloadAllSeason(_ detail: TMDBSeasonDetail) {
        guard isDownloadAllCurrent else { return }
        let episodes = visibleEpisodes(for: detail)
        guard !episodes.isEmpty else {
            cancelDownloadAll()
            return
        }
        let episodesToDownload = episodes.filter { !shouldSkipDownloadAllEpisode($0) }
        guard let first = episodesToDownload.first else {
            isDownloadingAll = false
            downloadAllQueue.removeAll()
            downloadAllSpecialContext = nil
            downloadEpisodePlaybackContext = nil
            Logger.shared.log("Download All skipped: every episode is already downloaded, queued, or excluded as filler for \(activeSeasonTitle ?? "season")", type: "Download")
            return
        }

        isDownloadingAll = true
        downloadAllQueue = Array(episodesToDownload.dropFirst())
        downloadAllSpecialContext = specialEpisodeContext
        downloadEpisode = first
        selectedEpisodeForSearch = first
        let context = playbackContext(for: first)
        selectedEpisodePlaybackContext = context
        downloadEpisodePlaybackContext = context
        showingDownloadSheet = true
    }

    private func showNextDownloadSheet() {
        guard isDownloadingAll, isDownloadAllCurrent else { return }
        while !downloadAllQueue.isEmpty {
            let next = downloadAllQueue.removeFirst()
            guard !shouldSkipDownloadAllEpisode(next) else {
                continue
            }

            downloadEpisode = next
            selectedEpisodeForSearch = next
            let context = downloadAllSpecialContext?.playbackContext(for: next) ?? playbackContext(for: next)
            selectedEpisodePlaybackContext = context
            downloadEpisodePlaybackContext = context
            showingDownloadSheet = true
            return
        }

        isDownloadingAll = false
        downloadAllSpecialContext = nil
        downloadEpisodePlaybackContext = nil
    }

    private var isDownloadAllCurrent: Bool {
        downloadAllOwner == ProfileManager.shared.activeProfileID
            && downloadAllScopeGeneration == ServiceStoreScope.generation
    }

    private func cancelDownloadAll() {
        downloadFillerPreparationTask?.cancel()
        downloadFillerPreparationTask = nil
        downloadAllSkipFiller = false
        downloadAllGeneration = UUID()
        downloadAllOwner = nil
        downloadAllScopeGeneration = nil
        downloadAllQueue.removeAll()
        downloadAllSpecialContext = nil
        downloadEpisodePlaybackContext = nil
        downloadPreparationError = nil
        downloadWasEnqueued = false
        downloadWasSkipped = false
        isDownloadingAll = false
    }

    private func shouldSkipDownloadAllEpisode(_ episode: TMDBEpisode) -> Bool {
        if DownloadAllFillerPolicy.shouldSkip(classification(for: episode), enabled: downloadAllSkipFiller) {
            return true
        }
        guard let tvShow else { return false }
        let context = downloadAllSpecialContext?.playbackContext(for: episode)
            ?? playbackContext(for: episode)
        if downloadManager.completedEpisodeDownloadItem(
            tmdbId: tvShow.id,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            playbackContext: context
        ) != nil {
            return true
        }

        guard let item = downloadManager.activeEpisodeDownloadItem(
            tmdbId: tvShow.id,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
            playbackContext: context
        ) else {
            return false
        }
        return item.status == .queued || item.status == .downloading || item.status == .paused
    }
#endif
}
