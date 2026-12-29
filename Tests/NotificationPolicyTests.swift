import Foundation
import XCTest
@testable import Luna

final class AnimeDubEpisodeVisibilityTests: XCTestCase {
    func testSelectedLanguagesUseORLogicWithExactServerVerifiedEpisodeNumbers() {
        let selected: Set<String> = [
            MyDubListLanguage.english.rawValue,
            MyDubListLanguage.spanish.rawValue
        ]
        let verified = ["en": Set([1, 2, 3]), "es": Set([1, 4, 7])]
        let spanishChecked = Set([1, 4, 7, 8])
        let checked = [
            "en": Set([1, 2, 3, 8]),
            "es": spanishChecked,
            "es-419": spanishChecked,
            "es-es": spanishChecked
        ]
        let complete: Set<String> = ["en", "es", "es-419", "es-es"]

        XCTAssertTrue(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 7,
            selectedLanguages: selected,
            verifiedEpisodesByLanguage: verified,
            checkedEpisodesByLanguage: checked,
            completeLanguages: complete
        ))
        XCTAssertFalse(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 8,
            selectedLanguages: selected,
            verifiedEpisodesByLanguage: verified,
            checkedEpisodesByLanguage: checked,
            completeLanguages: complete
        ))
    }

    func testMissingEpisodeEvidenceDoesNotTreatProviderCountsAsProof() {
        let selected: Set<String> = [MyDubListLanguage.english.rawValue]
        XCTAssertFalse(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 1,
            selectedLanguages: selected,
            verifiedEpisodesByLanguage: [:]
        ))
    }

    func testNoSelectedLanguagesLeavesEpisodeVisibilityUnfiltered() {
        XCTAssertTrue(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 1,
            selectedLanguages: [],
            verifiedEpisodesByLanguage: [:]
        ))
    }

    func testSpanishUsesServerNormalizedLanguageCode() {
        XCTAssertEqual(MyDubListLanguage.spanish.episodeMetadataLanguageCodes, ["es-419", "es-es", "es"])
        XCTAssertTrue(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 5,
            selectedLanguages: [MyDubListLanguage.spanish.rawValue],
            verifiedEpisodesByLanguage: ["es": [5]]
        ))
    }

    func testDetailLoaderLanguageKeysUseTheSameNormalizedCodesAsVisibilityPolicy() {
        let codes = AnimeDubEpisodeVisibilityPolicy.languageCodes(for: MyDubListLanguage.spanish.rawValue)
        XCTAssertEqual(codes, Set(["es-419", "es-es", "es"]))

        var verified: [String: Set<Int>] = [:]
        for code in codes {
            verified[code, default: []].formUnion([5, 8])
        }

        XCTAssertTrue(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 8,
            selectedLanguages: [MyDubListLanguage.spanish.rawValue],
            verifiedEpisodesByLanguage: verified,
            checkedEpisodesByLanguage: ["es-419": [5, 8, 9], "es-es": [5, 8, 9], "es": [5, 8, 9]],
            completeLanguages: codes
        ))
        XCTAssertFalse(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 9,
            selectedLanguages: [MyDubListLanguage.spanish.rawValue],
            verifiedEpisodesByLanguage: verified,
            checkedEpisodesByLanguage: ["es-419": [5, 8, 9], "es-es": [5, 8, 9], "es": [5, 8, 9]],
            completeLanguages: codes
        ))
    }


    func testEmptyPendingAuditDoesNotHideEpisodesAsConfirmedNoDub() {
        let selected: Set<String> = [MyDubListLanguage.english.rawValue]
        XCTAssertTrue(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 4,
            selectedLanguages: selected,
            verifiedEpisodesByLanguage: [:],
            checkedEpisodesByLanguage: [:],
            evidenceLanguages: ["en"]
        ))
    }

    func testPartialAiringSeasonKeepsUncheckedEpisodesVisibleButHidesExplicitNegatives() {
        let selected: Set<String> = [MyDubListLanguage.english.rawValue]
        let verified = ["en": Set([1, 3])]
        let checked = ["en": Set([1, 2, 3])]
        let evidence: Set<String> = ["en"]

        XCTAssertTrue(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 1, selectedLanguages: selected,
            verifiedEpisodesByLanguage: verified,
            checkedEpisodesByLanguage: checked,
            evidenceLanguages: evidence
        ))
        XCTAssertFalse(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 2, selectedLanguages: selected,
            verifiedEpisodesByLanguage: verified,
            checkedEpisodesByLanguage: checked,
            evidenceLanguages: evidence
        ))
        XCTAssertTrue(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 4, selectedLanguages: selected,
            verifiedEpisodesByLanguage: verified,
            checkedEpisodesByLanguage: checked,
            evidenceLanguages: evidence
        ))
    }

    func testCompleteAuditHidesCheckedNegativeEpisodesButKeepsFutureEpisodesVisible() {
        let selected: Set<String> = [MyDubListLanguage.english.rawValue]
        let verified = ["en": Set([1, 3])]
        let checked = ["en": Set([1, 2, 3])]
        let complete: Set<String> = ["en"]
        let evidence: Set<String> = ["en"]

        XCTAssertFalse(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 2, selectedLanguages: selected,
            verifiedEpisodesByLanguage: verified,
            checkedEpisodesByLanguage: checked,
            completeLanguages: complete,
            evidenceLanguages: evidence
        ))
        XCTAssertTrue(AnimeDubEpisodeVisibilityPolicy.includes(
            episodeNumber: 4, selectedLanguages: selected,
            verifiedEpisodesByLanguage: verified,
            checkedEpisodesByLanguage: checked,
            completeLanguages: complete,
            evidenceLanguages: evidence
        ))
    }

    func testPartialSelectedLanguageEvidenceDoesNotResolveToAnEmptyEpisodeList() {
        let selected: Set<String> = [
            MyDubListLanguage.english.rawValue,
            MyDubListLanguage.spanish.rawValue
        ]
        var verified: [String: Set<Int>] = [:]
        for code in AnimeDubEpisodeVisibilityPolicy.languageCodes(for: MyDubListLanguage.english.rawValue) {
            verified[code] = []
        }

        var completeLanguages = Set<String>()
        XCTAssertFalse(AnimeDubEpisodeVisibilityPolicy.hasCompleteLanguageEvidence(
            selectedLanguages: selected,
            completeLanguages: completeLanguages
        ))

        for code in AnimeDubEpisodeVisibilityPolicy.languageCodes(for: MyDubListLanguage.english.rawValue) {
            completeLanguages.insert(code)
        }
        XCTAssertFalse(AnimeDubEpisodeVisibilityPolicy.hasCompleteLanguageEvidence(
            selectedLanguages: selected,
            completeLanguages: completeLanguages
        ))
        for code in AnimeDubEpisodeVisibilityPolicy.languageCodes(for: MyDubListLanguage.spanish.rawValue) {
            completeLanguages.insert(code)
        }
        XCTAssertTrue(AnimeDubEpisodeVisibilityPolicy.hasCompleteLanguageEvidence(
            selectedLanguages: selected,
            completeLanguages: completeLanguages
        ))
    }
}


final class StremioDownloadRefreshPolicyTests: XCTestCase {
    func testEmptyAddonResponseIsRetriedDuringDownloadRefresh() {
        XCTAssertTrue(
            StremioClient.shouldRetryNoPlayableResponse(
                allStreams: [],
                safeStreams: []
            )
        )
    }
}


final class AnimeSpecialDubFilterPolicyTests: XCTestCase {
    func testNoSelectedLanguagesLeavesSpecialsAndOVAsVisible() {
        XCTAssertTrue(AnimeSpecialDubFilterPolicy.shouldInclude(
            selectedLanguages: [],
            isVerifiedForSelection: false
        ))
    }

    func testSelectedLanguageHidesUnverifiedSpecialsAndOVAs() {
        XCTAssertFalse(AnimeSpecialDubFilterPolicy.shouldInclude(
            selectedLanguages: ["english"],
            isVerifiedForSelection: false
        ))
    }

    func testSelectedLanguageIncludesVerifiedSpecialsAndOVAs() {
        XCTAssertTrue(AnimeSpecialDubFilterPolicy.shouldInclude(
            selectedLanguages: ["english", "spanish"],
            isVerifiedForSelection: true
        ))
    }
}



final class AnimeLanguageLookupPolicyTests: XCTestCase {
    func testAniListOriginCountryMapsOnlyEnglishAndSpanishNativeLanguages() {
        XCTAssertEqual(AnimeOriginalLanguagePolicy.languageCode(forCountry: "US"), "en")
        XCTAssertEqual(AnimeOriginalLanguagePolicy.languageCode(forCountry: "ES"), "es")
        XCTAssertNil(AnimeOriginalLanguagePolicy.languageCode(forCountry: "JP"))
        XCTAssertNil(AnimeOriginalLanguagePolicy.languageCode(forCountry: "CA"))
        XCTAssertNil(AnimeOriginalLanguagePolicy.languageCode(forCountry: nil))
    }

    func testNativeLanguageScheduleOnlyIncludesMatchingLanguages() {
        XCTAssertTrue(AudioLanguagePolicy.matches(originalLanguage: "en", selectedLanguages: ["english"]))
        XCTAssertTrue(AudioLanguagePolicy.matches(originalLanguage: "es-MX", selectedLanguages: ["spanish"]))
        XCTAssertFalse(AudioLanguagePolicy.matches(originalLanguage: "ja", selectedLanguages: ["english"]))
        XCTAssertFalse(AudioLanguagePolicy.matches(originalLanguage: nil, selectedLanguages: ["spanish"]))
    }

    func testNoSelectedLanguageLeavesScheduleUnfiltered() {
        let defaults = UserDefaults.standard
        let key = "catalogRequireEnglishSpanishAudio"
        let original = defaults.object(forKey: key)
        defer {
            if let original {
                defaults.set(original, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        defaults.set(false, forKey: key)
        XCTAssertTrue(AudioLanguagePolicy.matches(originalLanguage: "ja", selectedLanguages: []))
    }
}

final class NotificationReleaseDatePolicyTests: XCTestCase {
    func testEarlierNativeReleaseWinsOverLaterDub() {
        let native = Date(timeIntervalSince1970: 100)
        let dubbed = Date(timeIntervalSince1970: 200)
        XCTAssertEqual(NotificationReleaseDatePolicy.earliest(native: native, dubbed: dubbed), native)
        XCTAssertFalse(NotificationReleaseDatePolicy.usesDubbedDate(native: native, dubbed: dubbed))
    }

    func testEarlierDubReleaseWinsOverLaterNative() {
        let native = Date(timeIntervalSince1970: 200)
        let dubbed = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(NotificationReleaseDatePolicy.earliest(native: native, dubbed: dubbed), dubbed)
        XCTAssertTrue(NotificationReleaseDatePolicy.usesDubbedDate(native: native, dubbed: dubbed))
    }

    func testSingleAvailableLanguageDateIsKept() {
        let native = Date(timeIntervalSince1970: 100)
        let dubbed = Date(timeIntervalSince1970: 200)
        XCTAssertEqual(NotificationReleaseDatePolicy.earliest(native: native, dubbed: nil), native)
        XCTAssertEqual(NotificationReleaseDatePolicy.earliest(native: nil, dubbed: dubbed), dubbed)
    }

    func testConfirmedDateBeatsEarlierWithdrawnOrEstimatedDate() {
        XCTAssertTrue(NotificationReleaseDatePolicy.shouldPrefer(
            candidateDate: Date(timeIntervalSince1970: 200),
            candidateIsConfirmed: true,
            over: Date(timeIntervalSince1970: 100),
            existingIsConfirmed: false
        ))
        XCTAssertFalse(NotificationReleaseDatePolicy.shouldPrefer(
            candidateDate: Date(timeIntervalSince1970: 100),
            candidateIsConfirmed: false,
            over: Date(timeIntervalSince1970: 200),
            existingIsConfirmed: true
        ))
    }

    func testEarlierDateWinsWhenBothScheduleDatesAreConfirmed() {
        XCTAssertTrue(NotificationReleaseDatePolicy.shouldPrefer(
            candidateDate: Date(timeIntervalSince1970: 100),
            candidateIsConfirmed: true,
            over: Date(timeIntervalSince1970: 200),
            existingIsConfirmed: true
        ))
        XCTAssertFalse(NotificationReleaseDatePolicy.shouldPrefer(
            candidateDate: Date(timeIntervalSince1970: 200),
            candidateIsConfirmed: true,
            over: Date(timeIntervalSince1970: 100),
            existingIsConfirmed: true
        ))
    }

    func testSpanishDubResearchConfirmsDateWithoutClaimingClockTime() {
        XCTAssertTrue(NotificationReleaseDatePolicy.isConfirmedReleaseDate(
            provider: .aiSpanishDub,
            hasKnownAiringTime: false,
            airingTimeWithdrawn: false
        ))
        XCTAssertFalse(NotificationReleaseDatePolicy.isConfirmedReleaseDate(
            provider: .aiSpanishDub,
            hasKnownAiringTime: false,
            airingTimeWithdrawn: true
        ))
        XCTAssertFalse(NotificationReleaseDatePolicy.isConfirmedReleaseDate(
            provider: .dubOnly,
            hasKnownAiringTime: false,
            airingTimeWithdrawn: false
        ))
        XCTAssertTrue(NotificationReleaseDatePolicy.isConfirmedReleaseDate(
            provider: .dubOnly,
            hasKnownAiringTime: true,
            airingTimeWithdrawn: false
        ))
    }

    func testNoQualifyingLanguageDateIsExcluded() {
        XCTAssertNil(NotificationReleaseDatePolicy.earliest(native: nil, dubbed: nil))
        XCTAssertFalse(NotificationReleaseDatePolicy.usesDubbedDate(native: nil, dubbed: nil))
    }

}



final class CatalogNativeAudioPolicyTests: XCTestCase {
    func testNativeEnglishDoesNotNeedDubLookup() {
        XCTAssertTrue(CatalogNativeAudioPolicy.hasEnglishOrSpanishAudio("en"))
        XCTAssertTrue(CatalogNativeAudioPolicy.hasEnglishOrSpanishAudio("EN-US"))
    }

    func testNativeSpanishDoesNotNeedDubLookup() {
        XCTAssertTrue(CatalogNativeAudioPolicy.hasEnglishOrSpanishAudio("es"))
        XCTAssertTrue(CatalogNativeAudioPolicy.hasEnglishOrSpanishAudio("es-MX"))
    }

    func testJapaneseStillRequiresVerifiedDubEvidence() {
        XCTAssertFalse(CatalogNativeAudioPolicy.hasEnglishOrSpanishAudio("ja"))
    }

    func testUnknownAudioDoesNotQualifyAsNativeEnglishOrSpanish() {
        XCTAssertFalse(CatalogNativeAudioPolicy.hasEnglishOrSpanishAudio(nil))
        XCTAssertFalse(CatalogNativeAudioPolicy.hasEnglishOrSpanishAudio(""))
    }
}


final class CatalogAllAgesFilterPolicyTests: XCTestCase {



}



final class AnimeDubAudioSelectionPolicyTests: XCTestCase {
    func testSpanishOnlySelectionDoesNotAcceptEnglishOnlyDub() {
        XCTAssertFalse(AnimeDubAudioSelectionPolicy.hasSelectedAudio(
            selectedLanguages: ["spanish"],
            dubCountsByLanguage: ["en": 12]
        ))
    }

    func testEnglishOnlySelectionDoesNotAcceptSpanishOnlyDub() {
        XCTAssertFalse(AnimeDubAudioSelectionPolicy.hasSelectedAudio(
            selectedLanguages: ["english"],
            dubCountsByLanguage: ["es": 12]
        ))
    }

    func testCombinedSelectionUsesOrLogic() {
        XCTAssertTrue(AnimeDubAudioSelectionPolicy.hasSelectedAudio(
            selectedLanguages: ["english", "spanish"],
            dubCountsByLanguage: ["en": 1]
        ))
        XCTAssertTrue(AnimeDubAudioSelectionPolicy.hasSelectedAudio(
            selectedLanguages: ["english", "spanish"],
            dubCountsByLanguage: ["es-419": 1]
        ))
    }

    func testSpanishRegionalVariantsAreEquivalent() {
        XCTAssertTrue(AnimeDubAudioSelectionPolicy.hasSelectedAudio(
            selectedLanguages: ["spanish"],
            dubCountsByLanguage: ["es-es": 4]
        ))
    }
}

final class CatalogNativeAudioDubVerificationTests: XCTestCase {
    func testSpanishOriginalStillChecksForEnglishDubWhenEnglishIsSelected() {
        XCTAssertTrue(CatalogNativeAudioPolicy.requiresDubVerification(
            originalLanguage: "es-ES",
            selectedLanguages: ["english"]
        ))
    }

    func testEnglishOriginalStillChecksForSpanishDubWhenSpanishIsSelected() {
        XCTAssertTrue(CatalogNativeAudioPolicy.requiresDubVerification(
            originalLanguage: "en-US",
            selectedLanguages: ["spanish"]
        ))
    }

    func testNativeAudioSkipsDubLookupWhenItMatchesSelection() {
        XCTAssertFalse(CatalogNativeAudioPolicy.requiresDubVerification(
            originalLanguage: "en-GB",
            selectedLanguages: ["english"]
        ))
        XCTAssertFalse(CatalogNativeAudioPolicy.requiresDubVerification(
            originalLanguage: "es-MX",
            selectedLanguages: ["spanish"]
        ))
    }

    func testForeignOriginalAlwaysRequiresSelectedDubVerification() {
        XCTAssertTrue(CatalogNativeAudioPolicy.requiresDubVerification(
            originalLanguage: "ja",
            selectedLanguages: ["english", "spanish"]
        ))
    }
}

final class CatalogNativeAudioSelectionTests: XCTestCase {
    func testEnglishNativeAudioDoesNotSatisfySpanishOnlySelection() {
        XCTAssertFalse(AudioLanguagePolicy.matches(
            originalLanguage: "en-US",
            selectedLanguages: ["spanish"]
        ))
    }

    func testSpanishNativeAudioDoesNotSatisfyEnglishOnlySelection() {
        XCTAssertFalse(AudioLanguagePolicy.matches(
            originalLanguage: "es-ES",
            selectedLanguages: ["english"]
        ))
    }

    func testSpanishRegionalVariantsMatchCombinedSpanishSelection() {
        XCTAssertTrue(AudioLanguagePolicy.matches(
            originalLanguage: "es-MX",
            selectedLanguages: ["spanish"]
        ))
    }

    func testEnglishNativeAudioMatchesEnglishSelection() {
        XCTAssertTrue(AudioLanguagePolicy.matches(
            originalLanguage: "en-GB",
            selectedLanguages: ["english"]
        ))
    }
}



final class EpisodeDubVerificationTests: XCTestCase {
    func testDubVerificationUsesExplicitEpisodeNumbersAndNeverTheProviderCount() {
        let verified: Set<Int> = [1, 3, 5]
        XCTAssertTrue(EpisodeDubVerificationPolicy.shouldInclude(episode: 1, verifiedEpisodes: verified))
        XCTAssertFalse(EpisodeDubVerificationPolicy.shouldInclude(episode: 2, verifiedEpisodes: verified))
        XCTAssertFalse(EpisodeDubVerificationPolicy.shouldInclude(episode: 4, verifiedEpisodes: verified))
        XCTAssertTrue(EpisodeDubVerificationPolicy.shouldInclude(episode: 2, verifiedEpisodes: nil),
                      "A count or missing list must not be interpreted as proof that an episode is dubbed")
    }

    func testNotificationEntryMapsVerifiedEpisodeListSeparatelyFromDubbedCount() {
        let row: [String: Any] = [
            "mediaType": "anime",
            "key": "anime:anilist:123#ep2",
            "ids": ["anilist": 123],
            "title": "Example Anime",
            "episode": 2,
            "displayDate": ["date": "2026-12-05"],
            "originalRelease": ["date": "2026-12-05"],
            "audio": [[
                "language": "es",
                "kind": "dub",
                "variant": "es-419",
                "releaseDate": "2026-12-05",
                "releaseDateKnown": true,
                "dubbedEpisodes": 12,
                "verifiedEpisodes": [1, 3, 5],
                "source": "Anime DBS verified episode labels"
            ]],
            "sources": [["id": "animedbs", "url": "https://animedbs.com/"]]
        ]
        let entry = NotificationEntry(serverRow: row, dateKind: "dub")
        XCTAssertEqual(entry.dubbedEpisodes, 12)
        XCTAssertEqual(entry.verifiedDubbedEpisodes, Set([1, 3, 5]))
        XCTAssertFalse(EpisodeDubVerificationPolicy.shouldInclude(
            episode: entry.episode,
            verifiedEpisodes: entry.verifiedDubbedEpisodes
        ))
    }
}

