import Foundation
import XCTest
@testable import Luna

final class CatalogContentFilterRegressionTests: XCTestCase {
    func testRuntimeFilterUsesShortestReportedEpisodeRuntime() {
        XCTAssertEqual(CatalogRuntimeFilterPolicy.shortestReportedRuntime([24, 12, 22]), 12)
        XCTAssertEqual(CatalogRuntimeFilterPolicy.shortestReportedRuntime([0, -1, 25]), 25)
        XCTAssertNil(CatalogRuntimeFilterPolicy.shortestReportedRuntime(nil))
    }

    func testRuntimeFilterFailsClosedForUnknownRuntime() {
        XCTAssertFalse(CatalogRuntimeFilterPolicy.shouldInclude(runtimeMinutes: nil))
        XCTAssertFalse(CatalogRuntimeFilterPolicy.shouldInclude(runtimeMinutes: 0))
        XCTAssertFalse(CatalogRuntimeFilterPolicy.shouldInclude(runtimeMinutes: 19))
        XCTAssertTrue(CatalogRuntimeFilterPolicy.shouldInclude(runtimeMinutes: 20))
        XCTAssertTrue(CatalogRuntimeFilterPolicy.shouldInclude(runtimeMinutes: 42))
    }

    func testUnofficialProductionFilterChecksProductionCompanyNames() {
        XCTAssertTrue(TMDBContentFilter.isUnofficialCreatorContent(
            title: "A New Web Series",
            overview: nil,
            productionCompanies: ["Example Creator Studio"]
        ))
        XCTAssertTrue(TMDBContentFilter.isUnofficialCreatorContent(
            title: "Fan Project",
            overview: nil,
            productionCompanies: ["Independent Fanmade Studios"]
        ))
        XCTAssertFalse(TMDBContentFilter.isUnofficialCreatorContent(
            title: "A Feature Film",
            overview: nil,
            productionCompanies: ["Studio Ghibli"]
        ))
    }
}

final class CatalogRuntimeAndProductionFilterPolicyTests: XCTestCase {
    func testServerPendingPolicySurvivesCatalogueArtworkCopies() {
        let item = TMDBSearchResult(
            id: 42,
            mediaType: "tv",
            title: "Pending Catalogue Item",
            name: nil,
            overview: nil,
            posterPath: nil,
            backdropPath: nil,
            releaseDate: nil,
            firstAirDate: "2026-01-01",
            voteAverage: nil,
            popularity: 10,
            adult: false,
            genreIds: nil,
            minimumVoteAverage: 6,
            serverCatalogueVerified: true,
            productionFilterExempt: true,
            metadataPending: ["production", "runtime"]
        )
        let copied = item.withAnimeArtworkURL("https://s4.anilist.co/file/anilist-cdn/media/anime/cover/large/42.jpg")
        XCTAssertEqual(copied.metadataPending, ["production", "runtime"])
        XCTAssertEqual(copied.minimumVoteAverage, 6)
        XCTAssertTrue(copied.bypassesUnofficialProducerFilter)
    }

    func testServerProductionExemptionDoesNotWaiveMetadataCompleteness() {
        let item = TMDBSearchResult(
            id: 42,
            mediaType: "tv",
            title: "Verified Dub Catalogue Item",
            name: nil,
            overview: nil,
            posterPath: nil,
            backdropPath: nil,
            releaseDate: nil,
            firstAirDate: "2026-01-01",
            voteAverage: 7,
            popularity: 10,
            adult: false,
            genreIds: nil,
            serverCatalogueVerified: true,
            productionFilterExempt: true,
            metadataPending: ["production"]
        )
        XCTAssertTrue(item.bypassesUnofficialProducerFilter)
        XCTAssertEqual(item.metadataPending, ["production"])
    }

    func testMinimumRuntimeRejectsUnknownAndShortEpisodes() {
        XCTAssertFalse(CatalogRuntimeFilterPolicy.shouldInclude(runtimeMinutes: nil))
        XCTAssertFalse(CatalogRuntimeFilterPolicy.shouldInclude(runtimeMinutes: 0))
        XCTAssertFalse(CatalogRuntimeFilterPolicy.shouldInclude(runtimeMinutes: 19))
        XCTAssertTrue(CatalogRuntimeFilterPolicy.shouldInclude(runtimeMinutes: 20))
        XCTAssertTrue(CatalogRuntimeFilterPolicy.shouldInclude(runtimeMinutes: 45))
    }

    func testSeriesRuntimeUsesShortestReportedEpisode() {
        XCTAssertEqual(CatalogRuntimeFilterPolicy.shortestReportedRuntime([42, 18, 45]), 18)
        XCTAssertEqual(CatalogRuntimeFilterPolicy.shortestReportedRuntime([20, 24, 42]), 20)
        XCTAssertNil(CatalogRuntimeFilterPolicy.shortestReportedRuntime([0, -1, nil].compactMap { $0 }))
        XCTAssertNil(CatalogRuntimeFilterPolicy.shortestReportedRuntime(nil))
    }

    func testUnofficialProductionDetectionIncludesProductionCompanyMetadata() {
        XCTAssertTrue(TMDBContentFilter.isUnofficialCreatorContent(
            title: "A New Series",
            overview: "An original scripted show",
            productionCompanies: ["YouTuber Studios"]
        ))
        XCTAssertTrue(TMDBContentFilter.isUnofficialCreatorContent(
            title: "A Fan Project",
            overview: nil,
            productionCompanies: ["Independent Web Animation"]
        ))
        XCTAssertFalse(TMDBContentFilter.isUnofficialCreatorContent(
            title: "A New Series",
            overview: "An original scripted show",
            productionCompanies: ["Warner Bros. Television"]
        ))
    }

    func testUnofficialProductionDetectionCatchesCreatorPlatformTerms() {
        XCTAssertTrue(TMDBContentFilter.isUnofficialCreatorContent(
            title: "Creator Original",
            overview: "A series made for YouTube by a digital creator",
            productionCompanies: []
        ))
        XCTAssertTrue(TMDBContentFilter.isUnofficialCreatorContent(
            title: "Fan Series",
            overview: "An independent web series",
            productionCompanies: []
        ))
    }

    func testServerCatalogueRowsRetainKnownRuntimeAgeAndProductionMetadata() throws {
        let payload = """
        {
          "id": 42,
          "media_type": "tv",
          "title": "Short Unofficial Series",
          "name": "Short Unofficial Series",
          "overview": "A test entry",
          "poster_path": null,
          "backdrop_path": null,
          "release_date": null,
          "first_air_date": "2026-01-01",
          "vote_average": 7.5,
          "popularity": 10,
          "adult": false,
          "genre_ids": [],
          "server_catalogue_verified": true,
          "age_rating": "TV-Y7",
          "runtime_minutes": 18,
          "runtime_min_minutes": 18,
          "runtime_max_minutes": 42,
          "production_companies": ["Fan Made Studio"],
          "production_networks": [],
          "production_creators": [],
          "production_studios": [],
          "production_metadata_checked": true,
          "metadata_pending": []
        }
        """.data(using: .utf8)!
        let item = try JSONDecoder().decode(TMDBSearchResult.self, from: payload)
        XCTAssertEqual(item.ageRating, "TV-Y7")
        XCTAssertEqual(item.runtimeMinutes, 18)
        XCTAssertEqual(item.runtimeMinMinutes, 18)
        XCTAssertEqual(item.runtimeMaxMinutes, 42)
        XCTAssertEqual(item.productionCompanies, ["Fan Made Studio"])
        XCTAssertTrue(item.productionMetadataChecked == true)

        let copied = item.withAnimeArtworkURL("https://s4.anilist.co/file/anilist-cdn/media/anime/cover/large/42.jpg")
        XCTAssertEqual(copied.ageRating, item.ageRating)
        XCTAssertEqual(copied.runtimeMinMinutes, item.runtimeMinMinutes)
        XCTAssertEqual(copied.productionCompanies, item.productionCompanies)
        XCTAssertEqual(copied.productionMetadataChecked, item.productionMetadataChecked)
    }

    func testMyDubListRowsWithNullFabricatedFieldsDecode() throws {
        // MyDubList-S no longer fabricates metadata: unknown release date,
        // adult flag and original language arrive as JSON null, unknown
        // origin country as [], and runtime as the real value or null.
        for runtime in ["24", "null"] {
            let payload = """
            {
              "id": 95479,
              "media_type": "tv",
              "name": "Example Anime",
              "original_name": "Example Anime",
              "overview": "A test entry",
              "poster_path": null,
              "backdrop_path": null,
              "first_air_date": null,
              "vote_average": 8.1,
              "popularity": 10,
              "adult": null,
              "genre_ids": [16],
              "original_language": null,
              "origin_country": [],
              "vote_count": 100,
              "is_anime_hint": true,
              "anime_identity_seed": {
                "anilistId": 101348,
                "malId": null,
                "format": null,
                "animeGenres": ["Action"],
                "animeTags": []
              },
              "age_rating": null,
              "runtime_minutes": \(runtime),
              "anime_runtime_minutes": \(runtime),
              "anime_year": 2019,
              "production_companies": ["Example Studio"],
              "production_metadata_checked": true
            }
            """.data(using: .utf8)!
            let item = try JSONDecoder().decode(TMDBSearchResult.self, from: payload)
            XCTAssertNil(item.releaseDate)
            XCTAssertNil(item.firstAirDate)
            XCTAssertNil(item.adult)
            XCTAssertNil(item.originalLanguage)
            XCTAssertEqual(item.originCountry, [])
            XCTAssertNil(item.ageRating)
            XCTAssertEqual(item.runtimeMinutes, runtime == "null" ? nil : 24)
            XCTAssertEqual(item.displayDate, "")
        }
    }
}



final class BrowseAnimeClassifierTests: XCTestCase {
    private func result(
        genreIDs: [Int]?,
        language: String?,
        countries: [String]?
    ) -> TMDBSearchResult {
        TMDBSearchResult(
            id: 42,
            mediaType: "tv",
            title: nil,
            name: "Fixture",
            overview: nil,
            posterPath: nil,
            backdropPath: nil,
            releaseDate: nil,
            firstAirDate: "2026-01-01",
            voteAverage: 7,
            popularity: 10,
            adult: false,
            genreIds: genreIDs,
            originalLanguage: language,
            originCountry: countries
        )
    }

    func testMetadataIncompleteAnimationIsNotDroppedFromTVBrowse() {
        let item = result(genreIDs: [16], language: nil, countries: nil)
        XCTAssertTrue(BrowseAnimeClassifier.shouldIncludeInTV(item))
        XCTAssertTrue(BrowseAnimeClassifier.isAnime(item))
    }

    func testConfirmedJapaneseAnimationIsKeptOutOfTVBrowse() {
        let item = result(genreIDs: [16], language: "ja", countries: ["JP"])
        XCTAssertFalse(BrowseAnimeClassifier.shouldIncludeInTV(item))
    }

    func testWesternAnimationRemainsInTVBrowse() {
        let item = result(genreIDs: [16], language: "en", countries: ["US"])
        XCTAssertTrue(BrowseAnimeClassifier.shouldIncludeInTV(item))
        XCTAssertFalse(BrowseAnimeClassifier.isAnime(item))
    }
}

final class AnimeTMDBAnimationPolicyTests: XCTestCase {
    func testLiveActionJapaneseAndKoreanDramaGenresCannotEnterAnimeCatalog() {
        XCTAssertFalse(AnimeTMDBAnimationPolicy.accepts(genreIDs: [18, 10765]))
        XCTAssertFalse(AnimeTMDBAnimationPolicy.accepts(genreIDs: [18, 35]))
    }

    func testTMDBAnimationGenreIsRequiredForAnimeIdentityMapping() {
        XCTAssertTrue(AnimeTMDBAnimationPolicy.accepts(genreIDs: [16, 10759]))
        XCTAssertFalse(AnimeTMDBAnimationPolicy.accepts(genreIDs: nil))
        XCTAssertFalse(AnimeTMDBAnimationPolicy.accepts(genreIDs: []))
    }
}

final class AniListCatalogPaginationTests: XCTestCase {
    func testAniListContinuationKeepsPagingWhenCurrentPageHasNoTMDBMatches() {
        let page = AniListCatalogPageResult(results: [], hasMore: true)

        XCTAssertTrue(page.results.isEmpty)
        XCTAssertTrue(page.hasMore)
        XCTAssertTrue(AniListCatalogPageResult.shouldContinue(
            aniListHasNextPage: page.hasMore,
            malHasNextPage: false
        ))
    }

    func testMALContinuationCanKeepPagingWhenAniListHasEnded() {
        XCTAssertTrue(AniListCatalogPageResult.shouldContinue(
            aniListHasNextPage: false,
            malHasNextPage: true
        ))
    }

    func testAnimePaginationStopsWhenBothProvidersHaveEnded() {
        XCTAssertFalse(AniListCatalogPageResult.shouldContinue(
            aniListHasNextPage: false,
            malHasNextPage: false
        ))
    }
}


final class AniListMultiGenrePreferenceTests: XCTestCase {
    func testSelectedAnimeGenresAreKeptAsSeparateORAlternatives() {
        let genres = AniListAnimeCatalogFilterBuilder.selectedGenres(filters: [
            "animeGenres": ["Action", "Fantasy", "Romance"]
        ])
        XCTAssertEqual(genres, ["Action", "Fantasy", "Romance"])
    }

    func testSelectedGenreKeysExcludeKeywordFiltersFromGenreAlternatives() {
        let genres = AniListAnimeCatalogFilterBuilder.selectedGenres(filters: [
            "selectedGenreKeys": ["Action", "keyword-Adventure", "Fantasy"]
        ])
        XCTAssertEqual(genres, ["Action", "Fantasy"])
    }

    func testProviderCommonFiltersCanOmitANDGenreClauseForORFanOut() {
        let arguments = AniListAnimeCatalogFilterBuilder.arguments(
            filters: ["animeGenres": ["Action", "Fantasy"]],
            includeSelectedGenres: false
        )
        XCTAssertFalse(arguments.contains("genre_in:"))
    }

    func testAniListAppliesTwentyMinuteMinimumOnlyWhenContentFilterIsEnabled() {
        let suiteName = "AniListRuntimeFilterTests"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(false, forKey: "catalogHideUnder20MinuteContent")
        let disabledArguments = AniListAnimeCatalogFilterBuilder.arguments(
            filters: ["minimumRuntimeMinutes": 20],
            defaults: defaults
        )
        XCTAssertFalse(disabledArguments.contains("duration_greater:"))

        defaults.set(true, forKey: "catalogHideUnder20MinuteContent")
        let enabledArguments = AniListAnimeCatalogFilterBuilder.arguments(
            filters: [:],
            defaults: defaults
        )
        XCTAssertTrue(enabledArguments.contains("duration_greater: 19"))
    }
}

final class DiscoverPaginationCursorTests: XCTestCase {
    func testSparseBrowseCanScanBeyondFourEmptyBatches() {
        var cursor = DiscoverPaginationCursor()
        for _ in 0..<99 {
            cursor.didLoadPage(hasUniqueItems: false)
            XCTAssertTrue(cursor.hasMorePages)
        }
        XCTAssertEqual(cursor.consecutiveEmptyPages, 99)
        cursor.didLoadPage(hasUniqueItems: false)
        XCTAssertFalse(cursor.hasMorePages)
        XCTAssertEqual(cursor.consecutiveEmptyPages, 100)
    }

    func testAFoundPageResetsTheEmptyBatchCounter() {
        var cursor = DiscoverPaginationCursor()
        for _ in 0..<49 {
            cursor.didLoadPage(hasUniqueItems: false)
        }
        cursor.didLoadPage(hasUniqueItems: true)
        XCTAssertTrue(cursor.hasMorePages)
        XCTAssertEqual(cursor.consecutiveEmptyPages, 0)
        cursor.didLoadPage(hasUniqueItems: false)
        XCTAssertTrue(cursor.hasMorePages)
        XCTAssertEqual(cursor.consecutiveEmptyPages, 1)
    }
}

final class BrowsePaginationPolicyTests: XCTestCase {
    func testPartiallyFilteredPageKeepsFillingToServerPageSize() {
        XCTAssertTrue(BrowsePaginationPolicy.shouldAutoFill(
            resultCount: 20, hasMore: true, completedBatches: 0
        ))
    }

    func testFullPageDoesNotStartAnotherAutomaticBatch() {
        XCTAssertFalse(BrowsePaginationPolicy.shouldAutoFill(
            resultCount: 50, hasMore: true, completedBatches: 0
        ))
    }

    func testExhaustedCatalogueDoesNotAutoFill() {
        XCTAssertFalse(BrowsePaginationPolicy.shouldAutoFill(
            resultCount: 20, hasMore: false, completedBatches: 0
        ))
    }

    func testAutoFillIsBoundedPerScrollTrigger() {
        XCTAssertTrue(BrowsePaginationPolicy.shouldAutoFill(
            resultCount: 20, hasMore: true, completedBatches: 29
        ))
        XCTAssertFalse(BrowsePaginationPolicy.shouldAutoFill(
            resultCount: 20, hasMore: true, completedBatches: 30
        ))
    }



    func testAnimeBrowseStopsAtTwelveResultsWhileOtherBrowseKeepsFifty() {
        XCTAssertFalse(BrowsePaginationPolicy.shouldAutoFill(
            resultCount: 12, hasMore: true, completedBatches: 0, isAnime: true
        ))
        XCTAssertTrue(BrowsePaginationPolicy.shouldAutoFill(
            resultCount: 11, hasMore: true, completedBatches: 0, isAnime: true
        ))
        XCTAssertFalse(BrowsePaginationPolicy.shouldAutoFill(
            resultCount: 50, hasMore: true, completedBatches: 0
        ))
        XCTAssertTrue(BrowsePaginationPolicy.shouldAutoFill(
            resultCount: 49, hasMore: true, completedBatches: 0
        ))
    }
}



final class TMDBAnimeAgeCertificationEndpointTests: XCTestCase {
    func testUSOnlyTVRatingDoesNotOverrideConfiguredRegionalPriority() throws {
        let data = Data(#"{"id":123,"results":[{"iso_3166_1":"US","rating":"TV-14"}]}"#.utf8)
        let ratings = try JSONDecoder().decode(TMDBContentRatings.self, from: data)
        XCTAssertEqual(ratings.filterRating, .unknown)
    }

    func testCanadaCertificationTakesPriorityOverSpanishCertification() throws {
        let data = Data(#"{"id":123,"results":[{"iso_3166_1":"ES","rating":"18"},{"iso_3166_1":"CA","rating":"14A"}]}"#.utf8)
        let ratings = try JSONDecoder().decode(TMDBContentRatings.self, from: data)
        XCTAssertEqual(ratings.filterRating, .age14)
        XCTAssertEqual(ratings.preferredCertification?.region, "CA")
    }

    func testSpanishCertificationIsUsedWhenCanadianRatingIsUnavailable() throws {
        let data = Data(#"{"id":123,"results":[{"iso_3166_1":"ES","rating":"16"}]}"#.utf8)
        let ratings = try JSONDecoder().decode(TMDBContentRatings.self, from: data)
        XCTAssertEqual(ratings.filterRating, .age16)
        XCTAssertEqual(ratings.preferredCertification?.region, "ES")
    }

    func testAsianCertificationIsUsedWhenCanadaAndSpainAreUnavailable() throws {
        let data = Data(#"{"id":123,"results":[{"iso_3166_1":"KR","rating":"15"}]}"#.utf8)
        let ratings = try JSONDecoder().decode(TMDBContentRatings.self, from: data)
        XCTAssertEqual(ratings.filterRating, .mature)
        XCTAssertEqual(ratings.preferredCertification?.region, "KR")
    }

    func testMovieReleaseDatesEndpointRecognizesExplicitAllAgesCertification() throws {
        let data = Data(#"{"id":456,"results":[{"iso_3166_1":"US","release_dates":[{"certification":"G","iso_639_1":"en","note":"","release_date":"2026-01-01T00:00:00.000Z","type":3}]}]}"#.utf8)
        let ratings = try JSONDecoder().decode(TMDBReleaseDates.self, from: data)
        XCTAssertEqual(ratings.filterRating, .general)
    }
}


final class VerifiedCatalogSourceDecodingTests: XCTestCase {
    func testAnikotoProviderLabelDecodesAsEnglishDubSource() throws {
        let data = Data("\"Anikoto\"".utf8)
        let source = try JSONDecoder().decode(VerifiedCatalogSource.self, from: data)
        XCTAssertEqual(source, .aniKoto)
        XCTAssertTrue(source.coversEnglishDub)
    }

    func testAnimeDBSProviderLabelDecodesAsSpanishOnlyDubSource() throws {
        let data = Data("\"Anime DBS\"".utf8)
        let source = try JSONDecoder().decode(VerifiedCatalogSource.self, from: data)
        XCTAssertEqual(source, .aniDubSpanish)
        XCTAssertTrue(source.coversSpanishDub)
        XCTAssertFalse(source.coversEnglishDub)
    }

    func testProviderOwnedAnimeUsesNonTMDBIdentityForBothDubbingSources() {
        for source in [VerifiedCatalogSource.aniKoto, .aniDubSpanish] {
            let result = TMDBSearchResult(
                id: 1_500_000_001,
                mediaType: "anime",
                title: "Provider Anime",
                name: nil,
                overview: nil,
                posterPath: nil,
                backdropPath: nil,
                releaseDate: nil,
                firstAirDate: nil,
                voteAverage: nil,
                popularity: 0,
                adult: false,
                genreIds: nil,
                isAnimeHint: true,
                catalogSource: source
            )
            XCTAssertTrue(result.isProviderOwnedAnime)
            // Dub-catalogue provenance verifies language eligibility, not
            // whether the production is official.
            XCTAssertFalse(result.bypassesUnofficialProducerFilter)
        }
    }

    func testOnlyExplicitServerProductionExemptionBypassesUnofficialProducerFilter() throws {
        let data = Data(#"{"id":1500000002,"media_type":"anime","is_anime_hint":true,"catalog_source":"Anikoto","server_catalogue_verified":true,"production_filter_exempt":true}"#.utf8)
        let result = try JSONDecoder().decode(TMDBSearchResult.self, from: data)

        XCTAssertTrue(result.isProviderOwnedAnime)
        XCTAssertTrue(result.bypassesUnofficialProducerFilter)
    }
}


final class BrowsePendingAgeRatingPolicyTests: XCTestCase {
    func testPendingAgeCheckMatchesTheSelectedBrowseAgeCeiling() {
        XCTAssertTrue(BrowsePendingAgeRatingPolicy.shouldInclude(
            rating: .mature, isAdult: false, selected: .mature
        ))
        XCTAssertFalse(BrowsePendingAgeRatingPolicy.shouldInclude(
            rating: .adult, isAdult: false, selected: .mature
        ))
        XCTAssertFalse(BrowsePendingAgeRatingPolicy.shouldInclude(
            rating: .mature, isAdult: false, selected: .teen
        ))
        XCTAssertTrue(BrowsePendingAgeRatingPolicy.shouldInclude(
            rating: .adult, isAdult: true, selected: .adult
        ))
        XCTAssertFalse(BrowsePendingAgeRatingPolicy.shouldInclude(
            rating: .adult, isAdult: true, selected: .mature
        ))
    }
}

final class ServerPendingMetadataContractTests: XCTestCase {
    func testOnlySupportedPendingMetadataFieldsAreRetained() throws {
        let data = Data("""
        {
          "id": 123,
          "media_type": "movie",
          "metadata_pending": ["production", "ageRating", "rating", "runtime", "language", "unknown"],
          "minimum_vote_average": 6.5
        }
        """.utf8)
        let result = try JSONDecoder().decode(TMDBSearchResult.self, from: data)
        XCTAssertEqual(result.metadataPending, ["ageRating", "production", "rating", "runtime"])
        XCTAssertEqual(result.minimumVoteAverage, 6.5)
    }

    func testEmptyPendingMetadataDoesNotCreateAClientSideGate() throws {
        let data = Data("""
        {
          "id": 456,
          "media_type": "tv",
          "metadata_pending": ["language", "dub"]
        }
        """.utf8)
        let result = try JSONDecoder().decode(TMDBSearchResult.self, from: data)
        XCTAssertNil(result.metadataPending)
    }
}


final class KitsuAnimeIdentityTests: XCTestCase {
    func testKitsuOnlyAnimeUsesKitsuStableIdentity() throws {
        let data = Data("""
        {
          "id": 987,
          "media_type": "tv",
          "is_anime_hint": true,
          "anime_identity_seed": {
            "anilistId": -98765,
            "kitsuId": 98765
          }
        }
        """.utf8)
        let result = try JSONDecoder().decode(TMDBSearchResult.self, from: data)
        XCTAssertEqual(result.animeIdentitySeed?.kitsuId, 98765)
        XCTAssertEqual(result.stableIdentity, "anime-kitsu-98765")
    }
}


final class BrowseHybridEligibilityRegressionTests: XCTestCase {
    private func withProfileSettings(_ changes: [String: Any], run: () -> Void) {
        let defaults = ProfileSettingsStore.active
        let previous = Dictionary(uniqueKeysWithValues: changes.keys.map { ($0, defaults.object(forKey: $0) as Any?) })
        for (key, value) in changes { defaults.set(value, forKey: key) }
        defer {
            for (key, value) in previous {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
        }
        run()
    }

    private func serverRow(
        id: Int,
        ageRating: String,
        runtime: Int,
        producer: String = "Studio Ghibli",
        metadataPending: [String] = []
    ) -> TMDBSearchResult {
        TMDBSearchResult(
            id: id,
            mediaType: "tv",
            title: "Server Catalogue Fixture \(id)",
            name: nil,
            overview: nil,
            posterPath: nil,
            backdropPath: nil,
            releaseDate: nil,
            firstAirDate: "2026-01-01",
            voteAverage: 7,
            popularity: 10,
            adult: false,
            genreIds: [],
            serverCatalogueVerified: true,
            metadataPending: metadataPending,
            ageRating: ageRating,
            runtimeMinutes: runtime,
            runtimeMinMinutes: runtime,
            runtimeMaxMinutes: runtime,
            productionCompanies: [producer],
            productionMetadataChecked: true
        )
    }

    func testBrowseRechecksKnownRuntimeAndAgeMismatchesEvenWhenServerPendingIsEmpty() {
        withProfileSettings([
            "catalogHideUnder20MinuteContent": true,
            "catalogHideBelowTV14Shows": true,
            "catalogHideAllAgesSeries": false,
            "catalogHideUnofficialContent": false
        ]) {
            let tooShort = serverRow(id: 9101, ageRating: "TV-14", runtime: 18, metadataPending: ["runtime"])
            let tooYoung = serverRow(id: 9102, ageRating: "TV-Y7", runtime: 25, metadataPending: ["ageRating"])
            let result = TMDBContentFilter.shared.filterSearchResults(
                [tooShort, tooYoung],
                resolveMetadataInBackground: false,
                allowUnresolvedOptionalMetadata: false
            )
            XCTAssertTrue(result.isEmpty, "The app must enforce mismatches only for fields explicitly marked by the server")
        }
    }

    func testLiveTMDBRowsWithoutServerVerificationAreAcceptedWhenFullyResolved() {
        let tmdbRow = TMDBSearchResult(
            id: 9201,
            mediaType: "tv",
            title: "Live TMDB Fixture",
            name: nil,
            overview: nil,
            posterPath: nil,
            backdropPath: nil,
            releaseDate: nil,
            firstAirDate: "2020-01-01",
            voteAverage: 7.5,
            popularity: 10,
            adult: false,
            genreIds: []
        )
        let result = TMDBContentFilter.shared.filterSearchResults(
            [tmdbRow],
            resolveMetadataInBackground: false,
            allowUnresolvedOptionalMetadata: false
        )
        XCTAssertEqual(result.map(\.id), [9201],
                       "Native TMDB results have no server verification flag after direct live browsing")
    }

    func testBrowseTrustsServerForFieldsThatHaveNoPendingMarker() {
        withProfileSettings([
            "catalogHideUnder20MinuteContent": true,
            "catalogHideBelowTV14Shows": true,
            "catalogHideAllAgesSeries": false,
            "catalogHideUnofficialContent": true
        ]) {
            let serverApproved = serverRow(
                id: 9104,
                ageRating: "TV-Y7",
                runtime: 18,
                producer: "Fan Made Studio"
            )
            let result = TMDBContentFilter.shared.filterSearchResults(
                [serverApproved],
                resolveMetadataInBackground: false,
                allowUnresolvedOptionalMetadata: false
            )
            XCTAssertEqual(result.count, 1, "Unmarked fields are server-owned and must not trigger speculative local checks")
        }
    }

    func testPendingRatingMismatchIsFilteredLocally() {
        let lowRated = TMDBSearchResult(
            id: 9105,
            mediaType: "tv",
            title: "Server Catalogue Fixture 9105",
            name: nil,
            overview: nil,
            posterPath: nil,
            backdropPath: nil,
            releaseDate: nil,
            firstAirDate: "2026-01-01",
            voteAverage: 7,
            popularity: 10,
            adult: false,
            genreIds: [],
            minimumVoteAverage: 8,
            serverCatalogueVerified: true,
            metadataPending: ["rating"],
            ageRating: "TV-14",
            runtimeMinutes: 25,
            runtimeMinMinutes: 25,
            runtimeMaxMinutes: 25,
            productionCompanies: ["Studio Ghibli"],
            productionMetadataChecked: true
        )
        let result = TMDBContentFilter.shared.filterSearchResults(
            [lowRated],
            resolveMetadataInBackground: false,
            allowUnresolvedOptionalMetadata: false
        )
        XCTAssertTrue(result.isEmpty, "A server-marked rating below the required floor must be excluded")
    }

    func testBrowseRechecksKnownUnofficialProductionCompanyNames() {
        withProfileSettings([
            "catalogHideUnder20MinuteContent": false,
            "catalogHideBelowTV14Shows": false,
            "catalogHideAllAgesSeries": false,
            "catalogHideUnofficialContent": true
        ]) {
            let unofficial = serverRow(id: 9103, ageRating: "TV-14", runtime: 25, producer: "Fan Made Studio", metadataPending: ["production"])
            let result = TMDBContentFilter.shared.filterSearchResults(
                [unofficial],
                resolveMetadataInBackground: false,
                allowUnresolvedOptionalMetadata: false
            )
            XCTAssertTrue(result.isEmpty, "Known unofficial producer metadata must be filtered locally")
        }
    }
}

final class CatalogServerPendingMetadataPolicyTests: XCTestCase {
    func testLocalMetadataChecksRequireExplicitServerMarkers() {
        XCTAssertFalse(CatalogServerPendingMetadataPolicy.shouldResolve(nil))
        XCTAssertFalse(CatalogServerPendingMetadataPolicy.shouldResolve([]))
        XCTAssertFalse(CatalogServerPendingMetadataPolicy.shouldResolve(["audioLanguage"]))
        XCTAssertTrue(CatalogServerPendingMetadataPolicy.shouldResolve(["runtime"]))
        XCTAssertTrue(CatalogServerPendingMetadataPolicy.shouldResolve(["production", "ageRating"]))
    }

    func testOnlySupportedServerMetadataFieldsCanTriggerLocalChecks() {
        XCTAssertEqual(
            CatalogServerPendingMetadataPolicy.fields(["production", "runtime", "ageRating", "rating", "audioLanguage", "genres"]),
            ["production", "runtime", "ageRating", "rating"]
        )
    }

    func testPendingMetadataAllowlistMatchesTheFourClientCheckableFields() {
        XCTAssertEqual(
            CatalogServerPendingMetadataPolicy.allowedFields,
            Set(["production", "runtime", "ageRating", "rating"])
        )
    }

    func testUnknownServerPendingFieldsFailClosed() {
        XCTAssertTrue(CatalogServerPendingMetadataPolicy.containsUnsupportedFields(["runtime", "audioLanguage"]))
        XCTAssertFalse(CatalogServerPendingMetadataPolicy.containsUnsupportedFields(["production", "runtime", "ageRating", "rating"]))
        XCTAssertFalse(CatalogServerPendingMetadataPolicy.containsUnsupportedFields(nil))
    }

    func testExpiredPendingRowsStayExcludedUntilTheServerClearsTheirMarkers() {
        let pending: Set<String> = ["runtime"]
        XCTAssertFalse(CatalogServerPendingMetadataPolicy.shouldInclude(
            fields: pending,
            deadlineExpired: true
        ))
        XCTAssertTrue(CatalogServerPendingMetadataPolicy.shouldInclude(
            fields: pending,
            deadlineExpired: false
        ))
        XCTAssertTrue(CatalogServerPendingMetadataPolicy.shouldInclude(
            fields: [],
            deadlineExpired: true
        ))
    }
}

final class SearchFilterCategoryRoutingTests: XCTestCase {
    func testAllSearchIncludesAnimeMoviesAndSeries() {
        XCTAssertEqual(SearchView.SearchFilter.all.mediaTypes, ["anime", "movie", "series"])
    }

    func testMovieSearchUsesMovieCatalogueOnly() {
        XCTAssertEqual(SearchView.SearchFilter.movies.mediaTypes, ["movie"])
    }

    func testSeriesSearchUsesSeriesCatalogueOnly() {
        XCTAssertEqual(SearchView.SearchFilter.tvShows.mediaTypes, ["series"])
    }

    func testAnimeSearchUsesAnimeCatalogueOnly() {
        XCTAssertEqual(SearchView.SearchFilter.anime.mediaTypes, ["anime"])
    }
}


final class SeasonDetailsInitialLoadPolicyTests: XCTestCase {
    func testDefaultSeasonLoadsWhenPublishedAfterSectionAppears() {
        XCTAssertTrue(SeasonDetailsInitialLoadPolicy.shouldLoad(
            selectedSeasonID: 101,
            loadedSeasonID: nil,
            loadingSeasonID: nil,
            isDeferred: false
        ))
    }

    func testAlreadyLoadedSeasonCanResolveWithoutStartingAnotherRequest() {
        XCTAssertTrue(SeasonDetailsInitialLoadPolicy.shouldLoad(
            selectedSeasonID: 101,
            loadedSeasonID: 101,
            loadingSeasonID: nil,
            isDeferred: false
        ))
    }

    func testInFlightSeasonDoesNotStartDuplicateRequest() {
        XCTAssertFalse(SeasonDetailsInitialLoadPolicy.shouldLoad(
            selectedSeasonID: 101,
            loadedSeasonID: nil,
            loadingSeasonID: 101,
            isDeferred: false
        ))
    }

    func testNotificationDeferredSeasonDoesNotLoadBeforeRoutingCompletes() {
        XCTAssertFalse(SeasonDetailsInitialLoadPolicy.shouldLoad(
            selectedSeasonID: 101,
            loadedSeasonID: nil,
            loadingSeasonID: nil,
            isDeferred: true
        ))
    }

    func testMissingSelectionDoesNotLoad() {
        XCTAssertFalse(SeasonDetailsInitialLoadPolicy.shouldLoad(
            selectedSeasonID: nil,
            loadedSeasonID: nil,
            loadingSeasonID: nil,
            isDeferred: false
        ))
    }
}
