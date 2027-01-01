//
//  SearchResultCard.swift
//  Sora
//
//  Created by Francesco on 07/08/25.
//

import SwiftUI
import Kingfisher

enum PosterArtworkURLResolver {
    /// Prefer provider artwork at its source resolution. TMDB's original-size
    /// path avoids smaller w342/w500 derivatives used by many catalog APIs.
    static func candidates(for result: TMDBSearchResult) -> [String] {
        var candidates: [String] = []

        // Anime cover services often provide sharper, cleaner source artwork
        // than TMDB's catalogue-sized poster. Prefer that artwork for anime,
        // while keeping Fanart.tv first for movies and TVMaze for live-action TV.
        let language = result.originalLanguage?.lowercased() ?? ""
        let asianAnimationCountries: Set<String> = ["JP", "CN", "KR", "TW"]
        let isAnime = result.animeIdentitySeed != nil
            || result.isAnimeHint == true
            || (result.genreIds?.contains(16) == true
                && (["ja", "zh", "ko"].contains(language)
                    || result.originCountry?.contains(where: { asianAnimationCountries.contains($0) }) == true))

        if isAnime, let fanart = result.fanartTVPosterURL, !fanart.isEmpty {
            candidates.append(fanart)
        }
        if isAnime, let anime = result.animeArtworkURL, !anime.isEmpty,
           let host = URL(string: anime)?.host?.lowercased(),
           (host == "taizen.moe" || host.hasSuffix(".taizen.moe")
                || host == "fanart.tv" || host.hasSuffix(".fanart.tv")) {
            // Do not use AniList/TMDB cover scans as a fallback here: many
            // have the series title baked into the image. Keep only the clean
            // Taizen/Fanart artwork so the transparent logo remains the sole
            // title treatment on Home and Browse poster cards.
            candidates.append(anime)
        }
        if !isAnime, result.isMovie, let fanart = result.fanartTVPosterURL, !fanart.isEmpty {
            candidates.append(fanart)
        }
        // TMDB poster artwork is deliberately excluded: it frequently
        // contains embedded title treatments. Keep only clean source artwork
        // from Fanart.tv, TVMaze and anime cover providers. The transparent
        // title-logo overlay is rendered separately by the card.
        if !isAnime, result.isTVShow, result.isServerCatalogueVerified {
            // Server catalogue TV results carry only artwork that passed the
            // titleless-image selection. Do not fall back to TMDB's localized
            // poster_path or unverified provider posters.
            if let databasePoster = result.posterURL,
               let url = URL(string: databasePoster),
               url.scheme?.lowercased() == "https", url.host != nil {
                candidates.append(url.absoluteString)
            } else if let cleanPoster = result.titlelessPosterURL, !cleanPoster.isEmpty {
                candidates.append(TMDBImageRequestPolicy.urlString(for: cleanPoster, kind: .poster))
            }
        } else {
            if !isAnime, let fanart = result.fanartTVPosterURL, !fanart.isEmpty {
                candidates.append(fanart)
            }
            if !isAnime, let tvMaze = result.tvMazePosterURL, !tvMaze.isEmpty {
                candidates.append(tvMaze)
            }
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    static func hasCleanPoster(for result: TMDBSearchResult) -> Bool {
        !candidates(for: result).isEmpty
    }

    static func fallbackTMDBPosterURL(for result: TMDBSearchResult) -> String? {
        if result.isTVShow, result.isServerCatalogueVerified {
            // A server TV poster is usable only when the server explicitly
            // returned the selected language-neutral artwork URL.
            if let poster = result.posterURL,
               let url = URL(string: poster),
               url.scheme?.lowercased() == "https", url.host != nil {
                return url.absoluteString
            }
            guard let cleanPoster = result.titlelessPosterURL else { return nil }
            return TMDBImageRequestPolicy.urlString(for: cleanPoster, kind: .poster)
        }
        guard let path = result.posterPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else { return nil }
        return TMDBImageRequestPolicy.urlString(for: path, kind: .poster)
    }

    static func libraryCandidates(for result: TMDBSearchResult) -> [String] {
        // Anime thumbnails are always ordinary English-title posters. Resolve
        // this before the legacy verified-catalogue branch, whose poster URL
        // may be a titleless hero asset.
        if result.isAnimeHint == true || result.animeIdentitySeed != nil {
            if let path = result.posterPath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !path.isEmpty {
                return [TMDBImageRequestPolicy.urlString(for: path, kind: .poster)]
            }
            if let poster = result.posterURL,
               let url = URL(string: poster),
               url.scheme?.lowercased() == "https", url.host != nil,
               poster != result.titlelessPosterURL {
                return [url.absoluteString]
            }
            if let artwork = result.animeArtworkURL,
               !artwork.isEmpty,
               artwork != result.titlelessPosterURL {
                return [artwork]
            }
        }

        // Verified Browse results must use the server's ordinary title-bearing
        // catalogue poster (or its explicit backdrop fallback). Never promote
        // AniList's title-free cover image into a Browse thumbnail.
        if result.isServerCatalogueVerified {
            if let cataloguePoster = result.cataloguePosterURL, !cataloguePoster.isEmpty {
                return [cataloguePoster]
            }
            return []
        }
        // Prefer the OCR-verified English-title poster attached during
        // live TMDB browsing, including for AniMap-mapped anime.
        if let englishPoster = result.fanartTVPosterURL,
           !englishPoster.isEmpty {
            return [englishPoster]
        }
        if result.isAnimeHint == true {
            if let poster = result.posterURL,
               let url = URL(string: poster),
               url.scheme?.lowercased() == "https", url.host != nil {
                return [url.absoluteString]
            }
            if let path = result.posterPath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !path.isEmpty {
                return [TMDBImageRequestPolicy.urlString(for: path, kind: .poster)]
            }
            if let animeArtwork = result.animeArtworkURL, !animeArtwork.isEmpty {
                return [animeArtwork]
            }
        }
        var values = candidates(for: result)
        if let fallback = fallbackTMDBPosterURL(for: result) {
            values.append(fallback)
        }
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }

    static func libraryPosterURL(for result: TMDBSearchResult) -> String? {
        libraryCandidates(for: result).first
    }

    static func bestPosterURL(for result: TMDBSearchResult) -> String? {
        // Detail/Home hero logos are transparent overlays; keep their backdrop
        // free of TMDB artwork that may already contain a title treatment.
        candidates(for: result).first ?? result.fullPosterURL
    }
}



/// Persistent cache of OCR-verified poster URLs, keyed by media identity.
///
/// Collection covers must never flash a titled poster while the titleless
/// lookup runs, so views read `cachedTitlelessURL` synchronously on first
/// render and show a placeholder until `resolveTitlelessURL` returns.
/// Verified URLs survive relaunch in UserDefaults; in-flight lookups are
/// de-duplicated and misses cool down briefly (never for the whole
/// session) so a transient failure cannot leave a placeholder forever.
/// v2: v1 entries could be poisoned — a catalogue-supplied
/// `titlelessPosterURL` was trusted on language metadata alone and then
/// persisted as "verified", so titled posters stuck as collection
/// covers. Supplied URLs are now OCR-verified before use or storage.
enum VerifiedPosterURLCache {
    private static let defaultsKey = "luna.verifiedPosterURLs.v2"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var missCooldowns: [String: Date] = [:]
nonisolated(unsafe) private static var inFlight: [String: Task<String?, Never>] = [:]

    /// TMDB identity usable for artwork lookups. Provider-owned anime
    /// rows carry a provider ID in `id`; only their mapped
    /// `catalogueTMDBID` may be sent to TMDB/Fanart.
    private static func artworkTMDBID(for result: TMDBSearchResult) -> Int? {
        if let mapped = result.catalogueTMDBID, mapped > 0 { return mapped }
        if result.isProviderOwnedAnime { return nil }
        return result.id > 0 ? result.id : nil
    }

    private static func key(kind: String, for result: TMDBSearchResult) -> String {
        // stableIdentity prevents a provider-owned anime ID colliding
        // with an unrelated TMDB movie/TV ID in the persisted cache.
        "\(kind):\(result.stableIdentity):\(artworkTMDBID(for: result) ?? 0)"
    }

    private static func validatedArtworkURL(_ raw: String?) -> String? {
        guard let raw, let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              ["image.tmdb.org", "assets.fanart.tv"].contains(url.host?.lowercased() ?? "")
        else { return nil }
        return url.absoluteString
    }

    // In-memory copy of the persisted dictionary: cards read this
    // synchronously while scrolling, so it must not re-read (and
    // re-bridge) the whole UserDefaults dictionary on every render.
    nonisolated(unsafe) private static var storedCache: [String: String]?

    private static func stored() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        if let storedCache { return storedCache }
        let values = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
        storedCache = values
        return values
    }

    private static func store(_ url: String, forKey key: String) {
        lock.lock()
        var values = storedCache
            ?? (UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:])
        values[key] = url
        storedCache = values
        lock.unlock()
        UserDefaults.standard.set(values, forKey: defaultsKey)
    }

    /// Synchronous, render-safe lookup: only a previously OCR/Fanart-
    /// verified URL. A catalogue-supplied `titlelessPosterURL` is NOT
    /// trusted here — it is selected by language metadata alone and
    /// null-language TMDB posters frequently carry a baked-in title;
    /// `resolveTitlelessURL` OCR-verifies it before it may paint.
    static func cachedTitlelessURL(for result: TMDBSearchResult) -> String? {
        validatedArtworkURL(stored()[key(kind: "titleless", for: result)])
    }

    static func cachedEnglishTitleURL(for result: TMDBSearchResult) -> String? {
        if let fanart = result.fanartTVPosterURL, !fanart.isEmpty { return fanart }
        return stored()[key(kind: "english", for: result)]
    }

    /// Collection-thumbnail artwork: TMDB's OCR-verified titleless poster
    /// first (Full HD, Ultra HD preferred). Fanart.tv textless artwork is
    /// used only when TMDB has no qualifying titleless poster, or when
    /// Fanart's effective 2:3 crop is higher resolution than TMDB's.
    /// A previously cached/supplied titleless URL is shown synchronously
    /// by the view and kept as the fallback, so upgrading resolution can
    /// swap titleless-for-titleless but never flashes a titled poster.
    static func resolveTitlelessURL(for result: TMDBSearchResult) async -> String? {
        let cacheKey = key(kind: "titleless", for: result)
        let resolved = await resolve(cacheKey: cacheKey) {
            let fallback = cachedTitlelessURL(for: result)
            // The supplied URL may paint only after OCR confirms it is
            // genuinely text-free; otherwise it is ignored entirely.
            var suppliedVerified: String?
            if let supplied = result.titlelessPosterURL,
               await TMDBService.shared.verifyTitlelessArtworkURL(supplied) {
                suppliedVerified = validatedArtworkURL(supplied)
            }
            guard let tmdbID = artworkTMDBID(for: result) else {
                return suppliedVerified ?? fallback
            }
            let tmdb = await TMDBService.shared.getTitlelessFullHDPoster(
                id: tmdbID,
                mediaType: result.isMovie ? "movie" : "tv",
                isAnime: result.isAnime
            )
            // TMDB Ultra-HD portrait already satisfies the requirement.
            if let tmdb, tmdb.width >= 2_160, tmdb.height >= 3_240 {
                return tmdb.url
            }
            let fanart = await FanartTVLogoService.shared.titlelessPosterCandidate(
                imdbID: nil,
                tvdbID: nil,
                tmdbID: tmdbID,
                isMovie: result.isMovie
            )
            func effectivePosterPixels(width: Int, height: Int) -> Double {
                // Compare what survives the 2:3 collection-cell crop, so a
                // landscape Fanart background is judged fairly against a
                // portrait TMDB poster.
                let cropWidth = min(Double(width), Double(height) * 2.0 / 3.0)
                return cropWidth * cropWidth * 1.5
            }
            if let fanart {
                let fanartPixels = effectivePosterPixels(width: fanart.width, height: fanart.height)
                let tmdbPixels = tmdb.map {
                    effectivePosterPixels(width: $0.width, height: $0.height)
                } ?? 0
                if tmdb == nil || fanartPixels > tmdbPixels {
                    return fanart.url
                }
            }
            // Fallback chain ends with the OCR-verified supplied poster,
            // then any previously verified cover — never a titled one,
            // and never a permanent placeholder when art exists.
            return tmdb?.url ?? suppliedVerified ?? fallback
        }
        return resolved ?? cachedTitlelessURL(for: result)
    }

    static func resolveEnglishTitleURL(for result: TMDBSearchResult) async -> String? {
        if let cached = cachedEnglishTitleURL(for: result) { return cached }
        let cacheKey = key(kind: "english", for: result)
        return await resolve(cacheKey: cacheKey) {
            await TMDBService.shared.getEnglishFullHDTitlePoster(
                id: result.id,
                mediaType: result.isMovie ? "movie" : "tv"
            )?.url
        }
    }

    private static func resolve(
        cacheKey: String,
        lookup: @escaping @Sendable () async -> String?
    ) async -> String? {
        lock.lock()
        if let cooledUntil = missCooldowns[cacheKey], cooledUntil > Date() {
            lock.unlock()
            return nil
        }
        if let existing = inFlight[cacheKey] {
            lock.unlock()
            return await existing.value
        }
        let task = Task<String?, Never> {
            let url = await lookup()
            if let url, !url.isEmpty {
                store(url, forKey: cacheKey)
                lock.lock()
                missCooldowns.removeValue(forKey: cacheKey)
                lock.unlock()
                KingfisherImageCacheConfigurator.prefetch(urlStrings: [url])
            } else {
                // Transient failures (network, Fanart TVDB resolution,
                // OCR thumbnail fetch) must retry: cool down 30s instead
                // of remembering the miss for the whole session.
                lock.lock()
                missCooldowns[cacheKey] = Date().addingTimeInterval(30)
                lock.unlock()
            }
            lock.lock()
            inFlight.removeValue(forKey: cacheKey)
            lock.unlock()
            return url
        }
        inFlight[cacheKey] = task
        lock.unlock()
        return await task.value
    }
}

actor SearchResultTitleLogoCache {
    static let shared = SearchResultTitleLogoCache()

    private struct LookupResult {
        let url: String?
        let succeeded: Bool
    }

    private var resolved: [String: String] = [:]
    private var attempted = Set<String>()
    private var pending: [String: Task<LookupResult, Never>] = [:]

    func prefetch(results: [TMDBSearchResult], limit: Int = 48) async {
        var seen = Set<String>()
        let candidates = Array(results.filter { seen.insert($0.stableIdentity).inserted }.prefix(max(0, limit)))
        await withTaskGroup(of: Void.self) { group in
            var iterator = candidates.makeIterator()
            for _ in 0..<min(4, candidates.count) {
                guard let result = iterator.next() else { continue }
                group.addTask { await Self.shared.prefetchOne(result) }
            }
            while await group.next() != nil {
                if let result = iterator.next() {
                    group.addTask { await Self.shared.prefetchOne(result) }
                }
            }
        }
    }

    private func prefetchOne(_ result: TMDBSearchResult) async {
        // Anikoto/Anime DBS IDs are not TMDB IDs. Do not query TMDB images
        // or Fanart fallbacks using a provider-owned anime identifier.
        guard !result.isProviderOwnedAnime else { return }
        let candidate = await logoURL(
            mediaType: result.isMovie ? "movie" : "tv",
            id: result.id
        )
        guard let candidate, let url = URL(string: candidate), url.scheme == "https" else { return }
        KingfisherManager.shared.retrieveImage(with: url, options: [.backgroundDecode]) { _ in }
    }

    /// TMDB English title logo first; when TMDB provides none for the
    /// selected movie/TV/anime, Fanart.tv's English title logo is used.
    /// External IDs, when the detail payload already has them, let Fanart
    /// skip its TMDB external-ID resolution for TV/anime.
    func logoURL(
        mediaType: String,
        id: Int,
        imdbID: String? = nil,
        tvdbID: Int? = nil
    ) async -> String? {
        guard id > 0, mediaType == "movie" || mediaType == "tv" else { return nil }
        let key = "\(mediaType):\(id):en"
        if attempted.contains(key) { return resolved[key] }
        if let task = pending[key] { return await task.value.url }

        let task = Task<LookupResult, Never> {
            func performLookup() async -> LookupResult {
                let images: TMDBImagesResponse?
                do {
                    images = mediaType == "movie"
                        ? try await TMDBService.shared.getMovieImages(id: id, preferredLanguage: "en")
                        : try await TMDBService.shared.getTVShowImages(id: id, preferredLanguage: "en")
                } catch {
                    images = nil
                }

                // Only English-language transparent logos are eligible.
                let selected = (images?.logos ?? [])
                    .filter { $0.iso6391?.lowercased() == "en" }
                    .sorted {
                        if ($0.voteCount ?? 0) != ($1.voteCount ?? 0) {
                            return ($0.voteCount ?? 0) > ($1.voteCount ?? 0)
                        }
                        return ($0.voteAverage ?? 0) > ($1.voteAverage ?? 0)
                    }
                    .first
                if let tmdbLogo = selected?.fullURL {
                    return LookupResult(url: tmdbLogo, succeeded: true)
                }
                // TMDB has no English logo for this title: use Fanart.tv's
                // English title logo (HD preferred, cached by the service).
                let fanartLogo = await FanartTVLogoService.shared.logoURL(
                    imdbID: imdbID,
                    tvdbID: tvdbID,
                    tmdbID: id,
                    isMovie: mediaType == "movie"
                )
                return LookupResult(
                    url: fanartLogo,
                    succeeded: images != nil || fanartLogo != nil
                )
            }

            var result = await performLookup()
            if !result.succeeded {
                try? await Task.sleep(nanoseconds: 600_000_000)
                if !Task.isCancelled {
                    result = await performLookup()
                }
            }
            return result
        }
        pending[key] = task
        let lookup = await task.value
        pending[key] = nil
        // Cache successful no-logo responses, but allow a failed network lookup
        // to retry on a later appearance instead of hiding a logo permanently.
        if lookup.succeeded {
            attempted.insert(key)
            if let url = lookup.url, !url.isEmpty { resolved[key] = url }
        }
        return lookup.url
    }
}

struct SearchResultCard: View {
    let result: TMDBSearchResult
    @Environment(\.heroNamespace) private var heroNamespace
    private var heroID: String { "search-\(result.stableIdentity)" }

    var body: some View {
        NavigationLink(destination: MediaDetailView(searchResult: result)
            .heroDestination(id: heroID, namespace: heroNamespace)
        ) {
            VStack(spacing: 8) {
                posterArtwork
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    // Silver lining, identical to bookmark posters /
                    // collection posters / collection-content
                    // thumbnails (LibraryView BookmarkItemCard /
                    // CollectionCard): same gradient, 1.2pt width and
                    // 14pt corner radius. This card is shared by the
                    // Browse grids (Movies/TV/Anime) and Search
                    // results, so both get the lining; poster size
                    // and layout are unchanged.
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(LinearGradient(
                        colors: [Color.white.opacity(0.95), Color(red: 0.72, green: 0.76, blue: 0.82).opacity(0.75), Color.white.opacity(0.55)],
                        startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2))
                    .shadow(color: .black.opacity(0.25), radius: 8, x: 0, y: 4)
                    .heroSource(id: heroID, namespace: heroNamespace)
                    .accessibilityLabel(result.displayTitle)
            }
            .frame(maxWidth: .infinity)
        }
#if os(tvOS)
        .buttonStyle(TVMediaCardButtonStyle())
#else
        .buttonStyle(PlainButtonStyle())
        .accessibilityIdentifier("media.search.result.\(result.stableIdentity)")
#endif
    }

    private var posterArtwork: some View {
        // Use the same width-derived 2:3 poster cell on every platform.
        // A fixed 180pt height on iPhone made the card geometry depend on the
        // current column count; when Browse changed orientation or appended a
        // page, SwiftUI had to reflow rows while remote artwork was still loading.
        GeometryReader { geometry in
            posterImage
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
        }
        .aspectRatio(UnifiedPosterGridLayout.aspectRatio, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipped()
    }

    private var posterDecodeWidth: CGFloat {
        isTvOS ? 640 : (isIPad ? 480 : 320)
    }

    private var posterImage: some View {
        let posterURLs = PosterArtworkURLResolver.libraryCandidates(for: result)
        return ZStack {
            ResilientArtworkImage(
                urls: posterURLs,
                decodeSize: CGSize(width: posterDecodeWidth, height: posterDecodeWidth * 1.5),
                contentMode: .fill
            ) {
                FallbackImageView(
                    isMovie: result.isMovie,
                    size: CGSize(width: posterDecodeWidth, height: posterDecodeWidth * 1.5),
                    expandsToFillContainer: true
                )
            }

            // Catalogue provider posters already include their title. Do not add a
            // second logo or text layer over the artwork; use the neutral fallback tile
            // when the provider did not supply a poster.

        }
    }
}
