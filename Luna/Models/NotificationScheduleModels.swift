//
//  NotificationScheduleModels.swift
//  Luna
//
//  Notification entry types. Notifications are built from TMDB air/release
//  dates, with anime mapped through AniMap; there is no schedule section.
//

import Foundation


enum AnimeOriginalLanguagePolicy {
    // AniList exposes countryOfOrigin rather than an audio-language field.
    // Only map countries with a strong English/Spanish production-language signal.
    static func languageCode(forCountry country: String?) -> String? {
        switch country?.uppercased() {
        case "US", "GB", "AU", "NZ", "IE":
            return "en"
        case "ES", "MX", "AR", "CL", "CO", "PE", "VE", "UY", "BO", "PY",
             "CR", "PA", "GT", "HN", "SV", "NI", "DO", "CU", "EC", "PR":
            return "es"
        default:
            return nil
        }
    }
}


enum NotificationReleaseDatePolicy {
    static func earliest(native: Date?, dubbed: Date?) -> Date? {
        [native, dubbed].compactMap { $0 }.min()
    }

    static func isConfirmedReleaseDate(
        provider: NotificationProvider?,
        hasKnownAiringTime: Bool,
        airingTimeWithdrawn: Bool
    ) -> Bool {
        guard !airingTimeWithdrawn else { return false }
        // AI research confirms a calendar date from a cited announcement, but
        // intentionally has no clock time. Do not mistake that for an unknown date.
        switch provider {
        case .tmdb:
            // These sources publish a confirmed calendar date even when the
            // precise clock time is not available.
            return true
        default:
            return hasKnownAiringTime
        }
    }

    static func shouldPrefer(
        candidateDate: Date,
        candidateIsConfirmed: Bool,
        over existingDate: Date,
        existingIsConfirmed: Bool
    ) -> Bool {
        if candidateIsConfirmed != existingIsConfirmed {
            return candidateIsConfirmed
        }
        return candidateDate < existingDate
    }

    static func usesDubbedDate(native: Date?, dubbed: Date?) -> Bool {
        guard let dubbed else { return false }
        guard let native else { return true }
        return dubbed < native
    }
}

/// Matches the server's normalized language + regional variant pair.
/// The server reports Spanish as language "es" and puts the regional track
/// ("es-419" or "es-ES") in "variant". Comparing only the language field
/// drops every regional Spanish result when the selected preference is Spanish.

enum NotificationProvider: String, Codable, Sendable {
    case aniList
    case tmdb

    func metadataCacheKey(mediaID: Int, tmdbID: Int?, entryID: String, isMovie: Bool = false) -> String {
        if let tmdbID, tmdbID > 0 {
            return isMovie ? "tmdb-movie-\(tmdbID)" : "tmdb-tv-\(tmdbID)"
        }
        return mediaID > 0 ? "\(rawValue)-\(mediaID)" : "\(rawValue)-entry-\(entryID)"
    }
}

/// Exact per-episode dub visibility policy reserved for the detail page.
/// Notification entries are built on-device from TMDB/AniMap data.
enum EpisodeDubVerificationPolicy {
    static func shouldInclude(episode: Int, verifiedEpisodes: Set<Int>?) -> Bool {
        guard episode > 0 else { return false }
        guard let verifiedEpisodes else { return true }
        return verifiedEpisodes.contains(episode)
    }
}

enum NotificationSource: Hashable, Sendable {
    case anime
    case western
    case movies

    var displayName: String {
        switch self {
        case .anime:
            return "Anime"
        case .western:
            return "Series"
        case .movies:
            return "Movies"
        }
    }
}

struct NotificationScheduleSnapshot {
    let entries: [NotificationEntry]
    let dayCount: Int
    let successfulSources: Set<NotificationSource>
    let authoritativeSources: Set<NotificationSource>
}

struct NotificationEntry: Identifiable, Sendable {
    var id: String
    let source: NotificationSource
    var provider: NotificationProvider
    let sourceMediaId: Int
    let title: String
    var airingAt: Date
    let episode: Int
    let season: Int?
    var coverImage: String?
    let englishTitle: String?
    let romajiTitle: String?
    let nativeTitle: String?
    let format: String?
    var isDubbedRelease = false
    var dubLanguage: String? = nil
    var dubReleaseStatus: String? = nil
    /// Requested audio languages confirmed to air at this exact schedule date/time.
    var airingLanguages: Set<String> = []
    /// Provider-confirmed number of dubbed episodes, when the schedule source reports it.
    var dubbedEpisodes: Int? = nil
    /// Exact episode numbers verified for the selected schedule audio option.
    var verifiedDubbedEpisodes: Set<Int>? = nil
    /// Exact episode-level evidence for every dubbed language included in a server row.
    /// Dictionary presence distinguishes an explicit empty list from missing evidence.
    var verifiedDubbedEpisodesByLanguage: [String: Set<Int>] = [:]
    let overview: String?
    var metadataTags: [String]
    var hasKnownAiringTime: Bool
    var isStreamingRelease: Bool
    var tmdbId: Int?
    var originalLanguage: String?
    var originCountryCodes: [String] = []
    var sourceURL: String? = nil
    let releaseYear: Int?
    var runtimeMinutes: Int?
    var productionCompanyNames: [String] = []
    var productionMetadataChecked = false
    var rating: Double? = nil
    var isAdultContent: Bool? = nil
    // Raw MaturityRating value resolved from the database for anime
    // schedule eligibility; nil means the rating is still unknown.
    var verifiedMaturityRatingValue: Int? = nil
    let animeMALID: Int?
    let airingTimeWithdrawn: Bool
    let isMovie: Bool

    var animeMediaIDs: Set<Int> {
        guard source == .anime else { return [] }
        var ids: Set<Int> = sourceMediaId == 0 ? [] : [sourceMediaId]
        if let animeMALID, animeMALID > 0 { ids.insert(-animeMALID) }
        return ids
    }

    func isSameEpisode(as other: NotificationEntry) -> Bool {
        guard source == other.source, episode == other.episode else { return false }
        if source == .anime {
            guard season == nil || other.season == nil || season == other.season else { return false }
            return !animeMediaIDs.isDisjoint(with: other.animeMediaIDs)
        }
        return id == other.id
    }

    init(
        tmdbNotificationID id: String,
        source: NotificationSource,
        sourceMediaId: Int,
        title: String,
        airingAt: Date,
        episode: Int,
        season: Int,
        coverImage: String?,
        originalName: String?,
        overview: String?,
        tmdbId: Int,
        originalLanguage: String?,
        originCountryCodes: [String],
        releaseYear: Int?
    ) {
        self.id = id
        self.source = source
        self.provider = .tmdb
        self.sourceMediaId = sourceMediaId
        self.title = title
        self.airingAt = airingAt
        self.episode = episode
        self.season = season
        self.coverImage = coverImage
        self.englishTitle = title
        self.romajiTitle = originalName
        self.nativeTitle = nil
        self.format = nil
        self.overview = overview
        self.metadataTags = []
        self.hasKnownAiringTime = false
        self.isStreamingRelease = false
        self.tmdbId = tmdbId
        self.originalLanguage = originalLanguage
        self.originCountryCodes = originCountryCodes
        self.releaseYear = releaseYear
        self.animeMALID = nil
        self.airingTimeWithdrawn = false
        self.isMovie = false
    }

    init(animeEntry: AniListAiringNotificationEntry) {
        id = "anime-media-\(animeEntry.mediaId)-episode-\(animeEntry.episode)"
        source = .anime
        provider = animeEntry.notificationProvider ?? .aniList
        sourceMediaId = animeEntry.mediaId
        title = animeEntry.title
        airingAt = animeEntry.airingAt
        episode = animeEntry.episode
        season = animeEntry.mappedSeasonNumber
        coverImage = animeEntry.coverImage
        englishTitle = animeEntry.englishTitle
        romajiTitle = animeEntry.romajiTitle
        nativeTitle = animeEntry.nativeTitle
        format = animeEntry.format
        overview = nil
        metadataTags = animeEntry.tags ?? []
        hasKnownAiringTime = animeEntry.hasKnownAiringTime
        isStreamingRelease = false
        tmdbId = nil
        animeMALID = animeEntry.malID
        airingTimeWithdrawn = animeEntry.airingTimeWithdrawn == true
        originalLanguage = animeEntry.originalLanguage
        releaseYear = animeEntry.releaseYear
        runtimeMinutes = animeEntry.runtimeMinutes
        sourceURL = animeEntry.sourceURL
        isMovie = false
    }

}

enum NotificationEntryMergePolicy {
    static func earliestByEpisode(_ entries: [NotificationEntry]) -> [NotificationEntry] {
        var merged: [NotificationEntry] = []
        var animeAliasIndices: [String: Int] = [:]
        var nonAnimeIndices: [String: Int] = [:]

        for entry in entries {
            if entry.source == .anime {
                let aliases = entry.animeMediaIDs.map { "anime|\($0)|\(entry.episode)" }
                let matchingIndices = Set(aliases.compactMap { animeAliasIndices[$0] })
                guard let targetIndex = matchingIndices.min() else {
                    let index = merged.count
                    merged.append(entry)
                    for alias in aliases { animeAliasIndices[alias] = index }
                    continue
                }

                var preferred = merged[targetIndex]
                if shouldPrefer(entry, over: preferred) { preferred = entry }

                // An entry carrying both AniList and MAL IDs can bridge two
                // earlier rows that were initially known under only one ID.
                // Collapse those rows too, preserving the best confirmed date.
                for removedIndex in matchingIndices.sorted(by: >) where removedIndex != targetIndex {
                    let existing = merged[removedIndex]
                    if shouldPrefer(existing, over: preferred) { preferred = existing }
                    merged.remove(at: removedIndex)

                    for key in Array(animeAliasIndices.keys) {
                        guard let index = animeAliasIndices[key] else { continue }
                        if index == removedIndex {
                            animeAliasIndices[key] = targetIndex
                        } else if index > removedIndex {
                            animeAliasIndices[key] = index - 1
                        }
                    }
                    for key in Array(nonAnimeIndices.keys) {
                        guard let index = nonAnimeIndices[key], index > removedIndex else { continue }
                        nonAnimeIndices[key] = index - 1
                    }
                }

                merged[targetIndex] = preferred
                for alias in aliases { animeAliasIndices[alias] = targetIndex }
            } else {
                let key = [
                    entry.isMovie ? "movie" : "series",
                    entry.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current),
                    String(entry.season ?? 0),
                    String(entry.episode)
                ].joined(separator: "|")
                if let index = nonAnimeIndices[key] {
                    if shouldPrefer(entry, over: merged[index]) { merged[index] = entry }
                } else {
                    let index = merged.count
                    merged.append(entry)
                    nonAnimeIndices[key] = index
                }
            }
        }

        return merged.sorted { $0.airingAt < $1.airingAt }
    }

    private static func shouldPrefer(_ candidate: NotificationEntry, over existing: NotificationEntry) -> Bool {
        NotificationReleaseDatePolicy.shouldPrefer(
            candidateDate: candidate.airingAt,
            candidateIsConfirmed: NotificationReleaseDatePolicy.isConfirmedReleaseDate(
                provider: candidate.provider,
                hasKnownAiringTime: candidate.hasKnownAiringTime,
                airingTimeWithdrawn: candidate.airingTimeWithdrawn
            ),
            over: existing.airingAt,
            existingIsConfirmed: NotificationReleaseDatePolicy.isConfirmedReleaseDate(
                provider: existing.provider,
                hasKnownAiringTime: existing.hasKnownAiringTime,
                airingTimeWithdrawn: existing.airingTimeWithdrawn
            )
        )
    }
}


enum AudioLanguagePolicy {
    static func effectiveLanguageCodes(_ selectedLanguages: Set<String>) -> Set<String>? {
        let enabled = !selectedLanguages.isEmpty
            || UserDefaults.standard.bool(forKey: "catalogRequireEnglishSpanishAudio")
        guard enabled else { return nil }
        let effective = DubLanguageSelectionPolicy.effectiveLanguages(
            selectedLanguages: selectedLanguages,
            requiresEnglishSpanishAudio: UserDefaults.standard.bool(forKey: "catalogRequireEnglishSpanishAudio")
        )
        let codes = Set(effective.flatMap { raw in
            MyDubListLanguage(rawValue: raw)?.episodeMetadataLanguageCodes.map { $0.lowercased() } ?? []
        })
        return codes.isEmpty ? ["en", "es"] : codes
    }

    static func matches(originalLanguage: String?, selectedLanguages: Set<String>) -> Bool {
        guard let codes = effectiveLanguageCodes(selectedLanguages) else { return true }
        guard let raw = originalLanguage?.lowercased(), !raw.isEmpty else { return false }
        let code = raw.replacingOccurrences(of: "_", with: "-")
        return codes.contains(code)
            || codes.contains(where: { code.hasPrefix($0 + "-") })
            || ((code == "es" || code.hasPrefix("es-"))
                && codes.contains(where: { $0 == "es" || $0.hasPrefix("es-") }))
    }

    // No external audio-offer API is called. Unknown/non-native audio is
    // deliberately false so a missing provider never becomes a false positive.
    static func hasNativeLanguageMatch(
        originalLanguage: String?,
        selectedLanguages: Set<String>
    ) -> Bool? {
        matches(originalLanguage: originalLanguage, selectedLanguages: selectedLanguages)
    }

    static func filter(entries: [NotificationEntry], selectedLanguages: Set<String>) -> [NotificationEntry] {
        // Language eligibility is server-owned; retain response order.
        entries
    }
}
