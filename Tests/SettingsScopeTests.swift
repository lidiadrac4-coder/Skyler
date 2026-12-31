import XCTest
#if os(iOS)
import UIKit
#endif
@testable import Luna

#if os(iOS)

final class SettingsScopeTests: XCTestCase {
    func testDetailAgeRatingIsEnabledByDefault() {
        XCTAssertTrue(MediaDetailAgeRatingSettings.defaultEnabled)
    }

    func testAuroraAndEmberAreAvailableThemePalettes() {
        XCTAssertTrue(AtmospherePaletteID.allCases.contains(.aurora))
        XCTAssertTrue(AtmospherePaletteID.allCases.contains(.ember))
        XCTAssertEqual(AppearancePalettes.base(for: .aurora).displayName, "Aurora")
        XCTAssertEqual(AppearancePalettes.base(for: .ember).displayName, "Ember")
    }

    func testUnofficialYouTubeFilteringUsesProducerMetadataNotSynopsisMentions() {
        XCTAssertTrue(
            TMDBContentFilter.isUnofficialCreatorContent(
                title: "Creator Web Series",
                overview: "An independent comedy",
                productionCompanies: ["YouTube"]
            )
        )
        XCTAssertFalse(
            TMDBContentFilter.isUnofficialCreatorContent(
                title: "Official Drama",
                overview: "A story about a video that went viral on YouTube",
                productionCompanies: ["HBO"]
            )
        )
    }

    func testBackgroundStylePickerContainsOnlyThreeRenderingModes() {
        XCTAssertEqual(AtmosphereStyle.selectableCases, [.gradient, .multiGradient, .solid])
        XCTAssertEqual(AtmosphereStyle.allCases, [.gradient, .multiGradient, .solid])
        XCTAssertEqual(AtmosphereStyle.sanitized("aurora"), .multiGradient)
        XCTAssertEqual(AtmosphereStyle.sanitized("ember"), .multiGradient)
        XCTAssertEqual(AtmosphereStyle.sanitized("gradient"), .gradient)
        XCTAssertEqual(AtmosphereStyle.sanitized("multiGradient"), .multiGradient)
        XCTAssertEqual(AtmosphereStyle.sanitized("solid"), .solid)
    }


    func testPlaybackAndLibraryPreferencesKeepTheirDeclaredScopeAndTransportBounds() {
        let booleanKeys = ["autoplayNextEpisodeEnabled", "rememberPlaybackSelectionEnabled",
                           "ratingsFollowSeasonSelection", "downloadSkipFillerEnabled"]
        for key in booleanKeys {
            XCTAssertEqual(LunaSettingsRegistry.explicitScope(for: key), .profile)
            XCTAssertTrue(MediaStateSettingRegistry.allKeys.contains(key))
            XCTAssertEqual(admittedValue(true, forKey: key) as? Bool, true)
            XCTAssertEqual(admittedValue(false, forKey: key) as? Bool, false)
            XCTAssertNil(admittedValue("true", forKey: key))
            XCTAssertNil(admittedValue(2, forKey: key))
        }
        let delayKey = "playerSubtitleDelaySeconds"
        XCTAssertEqual(LunaSettingsRegistry.explicitScope(for: delayKey), .profile)
        XCTAssertTrue(MediaStateSettingRegistry.allKeys.contains(delayKey))
        for delay in [-60.0, -0.25, 0, 0.25, 60] {
            XCTAssertEqual(admittedValue(delay, forKey: delayKey) as? Double, delay)
        }
        for delay in [-60.25, 60.25, Double.nan, .infinity, -.infinity] {
            XCTAssertNil(admittedValue(delay, forKey: delayKey))
        }
        XCTAssertNil(admittedValue("0.25", forKey: delayKey))
        XCTAssertEqual(LunaSettingsRegistry.explicitScope(for: "rememberedPlaybackSelectionsV1"), .profile)
        XCTAssertFalse(MediaStateSettingRegistry.allKeys.contains("rememberedPlaybackSelectionsV1"))
        for key in [
            "imageDataSaverEnabled",
            "maximumConcurrentVideoDownloads",
            "maximumConcurrentHLSDownloads",
            "splashScreenMinimumDuration",
            "openAppInLibrary"
        ] {
            XCTAssertEqual(LunaSettingsRegistry.explicitScope(for: key), .device)
            XCTAssertFalse(MediaStateSettingRegistry.allKeys.contains(key))
        }
    }

    func testFixedAnimeBehaviorAndRemovedWatchTogetherPreferencesAreNotSynced() {
        XCTAssertTrue(PerformanceModeSettings.isEnabled)
        XCTAssertFalse(PerformanceModeSettings.skipsAniListTraversalForAnimeDetails)
        XCTAssertEqual(PerformanceModeSettings.detailCacheKey(for: "tv:123"), "tv:123:performanceMode")
        for key in ["performanceModeEnabled", "performanceModeSkipAniListTraversalForAnimeDetails", "watchTogetherEnabled", "trackerDeepLibraryEnabled"] {
            XCTAssertNil(LunaSettingsRegistry.explicitScope(for: key))
            XCTAssertFalse(MediaStateSettingRegistry.allKeys.contains(key))
            XCTAssertNil(admittedValue(true, forKey: key))
            XCTAssertNil(admittedValue(false, forKey: key))
        }
    }

    func testExplicitKeySetsAreDisjoint() {
        let device = LunaSettingsRegistry.deviceKeys
        let services = LunaSettingsRegistry.servicesKeys
        let profile = LunaSettingsRegistry.profileKeys

        XCTAssertTrue(
            device.isDisjoint(with: services),
            "claimed by both device and services: \(device.intersection(services).sorted())"
        )
        XCTAssertTrue(
            device.isDisjoint(with: profile),
            "claimed by both device and profile: \(device.intersection(profile).sorted())"
        )
        XCTAssertTrue(
            services.isDisjoint(with: profile),
            "claimed by both services and profile: \(services.intersection(profile).sorted())"
        )
    }

    func testEverySyncedSettingIsExplicitlyScoped() {
        let unclassified = MediaStateSettingRegistry.allKeys
            .filter { LunaSettingsRegistry.explicitScope(for: $0) == nil }
            .sorted()

        XCTAssertTrue(
            unclassified.isEmpty,
            "MediaStateSettingRegistry keys with no explicit scope: \(unclassified)"
        )
    }

    func testLegacyReaderKeysAreNotSyncedOrBackedUp() {
        XCTAssertEqual(MediaStateSettingRegistry.legacyReaderKeys.count, 38)
        for key in MediaStateSettingRegistry.legacyReaderKeys {
            XCTAssertFalse(
                MediaStateSettingRegistry.allKeys.contains(key),
                "\(key) is a removed reader setting and must not sync"
            )
            XCTAssertNil(MediaStateSettingRegistry.scope(for: key))
            XCTAssertFalse(
                BackupManager.carriesProfileScopedSetting(key),
                "\(key) is a removed reader setting and must not be captured into profile backups"
            )
        }
    }

    func testExperimentalFamilyIsSplitByExactKeyNotPrefix() {
        XCTAssertEqual(LunaSettingsRegistry.scope(for: "experimentalFeaturesEnabled"), .device)
        XCTAssertEqual(LunaSettingsRegistry.scope(for: "experimentalOneDriveSyncEnabled"), .device)
        XCTAssertEqual(LunaSettingsRegistry.scope(for: "experimentalMediaDesignPreset"), .profile)
        XCTAssertEqual(LunaSettingsRegistry.scope(for: "experimentalHeroHeightScale"), .profile)
    }

    func testRemovedFeatureKeysAreLegacyDroppableAndNeverCaptured() {
        // Classic/Interface/Animation/Startup, stream list/appearance, the
        // experimental master gate, and the older schedule/tracker keys.
        for key in MediaStateSettingRegistry.legacyDroppableKeys {
            XCTAssertFalse(
                MediaStateSettingRegistry.allKeys.contains(key),
                "\(key) is a removed-feature setting and must not sync"
            )
            XCTAssertNil(MediaStateSettingRegistry.scope(for: key))
            XCTAssertEqual(
                LunaSettingsRegistry.scope(for: key), .device,
                "\(key) must not be captured into profile/services stores"
            )
            XCTAssertFalse(
                BackupManager.carriesProfileScopedSetting(key),
                "\(key) must not be captured into profile backups"
            )
            XCTAssertFalse(
                BackupManager.servicesSettingParticipatesInPrivateCloud(key),
                "\(key) must not participate in services cloud sync"
            )
            XCTAssertNil(
                BackupManager.validatedBackupSettingValue(
                    from: Data([0x01]), forKey: key
                ),
                "\(key) must not be admitted from an old backup"
            )
        }
        for key in [
            "servicesStremioStyleSheetEnabled", "servicesStreamCardColor",
            "servicesStreamIconColor", "servicesShowStreamFrame",
            "servicesHideAddonMessages", "hideSplashScreen",
            "homeAnimatedBackgroundEnabled", "selectedAppearance",
            "defaultScheduleMode", "trackerDeepLibraryEnabled"
        ] {
            XCTAssertTrue(
                MediaStateSettingRegistry.isLegacyDroppableKey(key),
                "\(key) should be legacy-droppable"
            )
        }
    }

    func testEveryProviderSyncBookkeepingKeyStaysDeviceLocal() {
        for provider in CloudSyncProvider.allCases {
            XCTAssertEqual(
                LunaSettingsRegistry.scope(for: provider.lastSeenRemoteModificationKey),
                .device,
                "A captured last-seen marker re-triggers a snapshot push after every sync and ships one device's sync state to every other device"
            )
            XCTAssertEqual(LunaSettingsRegistry.scope(for: provider.lastSyncedFootprintKey), .device)
            XCTAssertEqual(LunaSettingsRegistry.scope(for: provider.lastAutomaticAttemptKey), .device)
            XCTAssertEqual(LunaSettingsRegistry.scope(for: provider.retryNotBeforeKey), .device)
            XCTAssertEqual(LunaSettingsRegistry.scope(for: provider.lastSeenRemoteRevisionKey), .device)
            XCTAssertEqual(LunaSettingsRegistry.scope(for: provider.lastSuccessfulSyncKey), .device)
        }
    }

    func testServiceAutoModeIsDisabledForFreshInstallButRespectsSavedChoice() throws {
        let suiteName = "SettingsScopeTests.AutoMode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertFalse(AutoModeSettings.isEnabled(defaults: defaults))
        defaults.set(true, forKey: AutoModeSettings.enabledKey)
        XCTAssertTrue(AutoModeSettings.isEnabled(defaults: defaults))
        defaults.set(false, forKey: AutoModeSettings.enabledKey)
        XCTAssertFalse(AutoModeSettings.isEnabled(defaults: defaults))
    }

    func testServicesPrefixesCoverThePluginFamilies() {
        for key in [
            "servicesAutoModeSourceIds",
            "servicesAutoModeSourceOrderIds",
            "servicesAutoModeErrorIntelligenceEnabled",
            "servicesExtraRulesSourceIds",
            "skyStreamUntestedWarningSeen.v2.example",
            "nuvioPluginsState.v2",
            "stremioAddons",
            "tvServicesActiveSourceIds",
            "tvOSServiceSourceActivationOverrides"
        ] {
            XCTAssertEqual(
                LunaSettingsRegistry.scope(for: key), .services,
                "\(key) should resolve to the services store"
            )
        }
    }

    func testProfileRosterAndUpdaterStayOnTheDevice() {
        for key in [
            "eclipseProfilesV1",
            "eclipseActiveProfileIDV1",
            "eclipseSharesServicesAcrossProfilesV1",
            "githubReleaseAutoCheckEnabled",
            "autoClearCacheEnabled",
            "eclipseOnboardingCompletedV1"
        ] {
            XCTAssertEqual(
                LunaSettingsRegistry.scope(for: key), .device,
                "\(key) should resolve to the device store"
            )
        }
    }

    func testOnboardingCompletionFlagStaysOnTheDevice() {
        XCTAssertTrue(
            LunaSettingsRegistry.deviceKeys.contains(OnboardingState.completedKey),
            "\(OnboardingState.completedKey) is not listed in deviceKeys"
        )
        XCTAssertEqual(LunaSettingsRegistry.scope(for: OnboardingState.completedKey), .device)
    }

    static let extraSourceSettingsKeys: [String] = [
        ServicesResultRankingSettings.minimumSimilarityKey,
        ServicesResultRankingSettings.dropMismatchedResultsKey,
        StreamLanguageFilter.includedLanguagesKey,
        StreamLanguageFilter.storageKey,
        StreamLanguageFilter.hideUnknownLanguageStreamsKey,
        StreamLanguageFilter.assumeOriginalAudioKey,
        StreamLanguageFilter.treatDubbedAnimeAsEnglishKey,
        StreamLanguageFilter.hiddenStreamQualitiesKey,
        StreamLanguageFilter.hideUnknownQualityStreamsKey,
        StreamLanguageFilter.extraRulesSourceIdsKey
    ]

    func testEveryExtraSourceSettingIsClassifiedInBothRegistries() {
        for key in Self.extraSourceSettingsKeys {
            XCTAssertEqual(
                LunaSettingsRegistry.scope(for: key), .services,
                "\(key) should resolve to the services store"
            )
        }

        let unsynced = Self.extraSourceSettingsKeys
            .filter { !MediaStateSettingRegistry.allKeys.contains($0) }
            .sorted()
        XCTAssertTrue(
            unsynced.isEmpty,
            "Extra Source Settings keys missing from MediaStateSettingRegistry: \(unsynced)"
        )
    }

    func testAddonSubtitleBlockingCombinesGlobalAndPerSourceSettings() throws {
        let suiteName = "SettingsScopeTests.SubtitleBlocking.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let firstSource = "stremio:first"
        let secondSource = "stremio:second"
        XCTAssertTrue(StremioAddonComponentSettings.allowsSubtitles(sourceID: firstSource, defaults: defaults))
        for globallyBlocked in [false, true] {
            ContentBlockingSettings.setBlocksAddonSubtitles(globallyBlocked, defaults: defaults)
            for componentEnabled in [false, true] {
                StremioAddonComponentSettings.setEnabled(
                    componentEnabled, sourceID: firstSource, component: .subtitles, defaults: defaults
                )
                XCTAssertEqual(
                    StremioAddonComponentSettings.allowsSubtitles(sourceID: firstSource, defaults: defaults),
                    !globallyBlocked && componentEnabled
                )
                XCTAssertEqual(
                    StremioAddonComponentSettings.allowsSubtitles(sourceID: secondSource, defaults: defaults),
                    !globallyBlocked
                )
            }
        }
        ContentBlockingSettings.setBlocksAddonSubtitles(false, defaults: defaults)
        ContentBlockingSettings.setBlocksAddonCatalogs(true, defaults: defaults)
        StremioAddonComponentSettings.setEnabled(false, sourceID: firstSource, component: .catalogs, defaults: defaults)
        XCTAssertTrue(StremioAddonComponentSettings.allowsSubtitles(sourceID: firstSource, defaults: defaults))
        XCTAssertTrue(ContentBlockingSettings.blocksAddonCatalogs(defaults: defaults))
        for key in [ContentBlockingSettings.blockAddonSubtitlesKey, ContentBlockingSettings.blockAddonCatalogsKey] {
            XCTAssertEqual(LunaSettingsRegistry.scope(for: key), .services)
        }
    }

    func testTrustedCataloguesAreAlwaysAllowedAndTrusted() throws {
        XCTAssertTrue(TrustedCataloguePolicy.isTrusted(name: "TMDB-S"))
        XCTAssertTrue(TrustedCataloguePolicy.isTrusted(name: "MyDubList-S"))
        XCTAssertTrue(TrustedCataloguePolicy.isTrusted(
            urlString: "https://tmdb-filter-s.lidiadrac4.workers.dev/search-title"))
        XCTAssertTrue(TrustedCataloguePolicy.isTrusted(
            urlString: "https://tmdb-proxy-s.lidiadrac4.workers.dev/api/luna/movies"))
        XCTAssertTrue(TrustedCataloguePolicy.isTrusted(
            urlString: "https://mydublist-eclipse.lidiadrac4.workers.dev/api/luna/anime"))
        XCTAssertFalse(TrustedCataloguePolicy.isTrusted(name: "Some Addon"))
        XCTAssertFalse(TrustedCataloguePolicy.isTrusted(urlString: "https://example.com/catalog"))

        let suiteName = "SettingsScopeTests.TrustedCatalogues.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        ContentBlockingSettings.setBlocksAddonCatalogs(true, defaults: defaults)
        StremioAddonComponentSettings.setEnabled(
            false, sourceID: "stremio:trusted", component: .catalogs, defaults: defaults)
        // Master block + per-source toggle cannot disable TMDB-S/MyDubList-S.
        XCTAssertTrue(StremioAddonComponentSettings.allowsCatalogs(
            sourceID: "stremio:trusted", sourceName: "TMDB-S", defaults: defaults))
        XCTAssertTrue(StremioAddonComponentSettings.allowsCatalogs(
            sourceID: "stremio:trusted",
            sourceURL: "https://mydublist-eclipse.lidiadrac4.workers.dev/api/luna/anime",
            defaults: defaults))
        // Other sources keep existing protections.
        XCTAssertFalse(StremioAddonComponentSettings.allowsCatalogs(
            sourceID: "stremio:trusted", sourceName: "Some Addon",
            sourceURL: "https://example.com/catalog", defaults: defaults))
    }

    func testExtraSourceSettingValuesAreAdmittedWithTheirRealTypes() {
        for key in [
                ServicesResultRankingSettings.dropMismatchedResultsKey,
            StreamLanguageFilter.hideUnknownLanguageStreamsKey,
            StreamLanguageFilter.assumeOriginalAudioKey,
            StreamLanguageFilter.treatDubbedAnimeAsEnglishKey,
            StreamLanguageFilter.hideUnknownQualityStreamsKey
        ] {
            XCTAssertNotNil(admittedValue(true, forKey: key), "\(key) should admit a Bool")
            XCTAssertNil(admittedValue("true", forKey: key), "\(key) should reject a String")
        }

        let similarityKey = ServicesResultRankingSettings.minimumSimilarityKey
        let range = ServicesResultRankingSettings.minimumSimilarityRange
        XCTAssertNotNil(admittedValue(range.lowerBound, forKey: similarityKey))
        XCTAssertNotNil(admittedValue(range.upperBound, forKey: similarityKey))
        XCTAssertNotNil(
            admittedValue(ServicesResultRankingSettings.defaultMinimumSimilarity, forKey: similarityKey)
        )
        XCTAssertNil(admittedValue(range.lowerBound - 0.01, forKey: similarityKey))
        XCTAssertNil(admittedValue(range.upperBound + 0.01, forKey: similarityKey))
        XCTAssertNil(admittedValue("0.85", forKey: similarityKey))
    }


    func testLegacyDisplayLabelKeysRestoreAllThreeBrowseCategories() throws {
        let json = """
        {
          "mediaTypeRawValue": "Anime",
          "configurationsByMediaType": {
            "Movies": {"selectedGenreKeys":["movie-genre"],"excludedGenreKeys":[],"selectedYears":[2024],"excludedYears":[],"selectedCountryCodes":["US"],"sortRawValue":"newest","minimumRating":6,"ageRatingRawValue":"all"},
            "TV Shows": {"selectedGenreKeys":["tv-genre"],"excludedGenreKeys":[],"selectedYears":[2023],"excludedYears":[],"selectedCountryCodes":["KR"],"sortRawValue":"popularity.desc","minimumRating":0,"ageRatingRawValue":"all"},
            "Anime": {"selectedGenreKeys":["anime-genre"],"excludedGenreKeys":["anime-keyword"],"selectedYears":[2022],"excludedYears":[2021],"selectedCountryCodes":["JP"],"sortRawValue":"vote_average.desc","minimumRating":7,"ageRatingRawValue":"teen"}
          }
        }
        """.data(using: .utf8)!

        let restored = try JSONDecoder().decode(BrowseFilterPreferences.self, from: json)

        XCTAssertEqual(restored.mediaTypeRawValue, "anime")
        XCTAssertEqual(Set(restored.configurationsByMediaType.keys), Set(["movie", "tv", "anime"]))
        XCTAssertEqual(restored.configurationsByMediaType["movie"]?.selectedGenreKeys, ["movie-genre"])
        XCTAssertEqual(restored.configurationsByMediaType["tv"]?.selectedGenreKeys, ["tv-genre"])
        XCTAssertEqual(restored.configurationsByMediaType["anime"]?.selectedGenreKeys, ["anime-genre"])
        XCTAssertEqual(restored.configurationsByMediaType["anime"]?.selectedCountryCodes, ["JP"])
        XCTAssertEqual(restored.configurationsByMediaType["anime"]?.minimumRating, 7)
    }

    func testStableBrowsePreferenceKeysSurviveEncodeAndDecode() throws {
        let json = """
        {
          "mediaTypeRawValue": "anime",
          "configurationsByMediaType": {
            "movie": {"selectedGenreKeys":[],"excludedGenreKeys":[],"selectedYears":[],"excludedYears":[],"selectedCountryCodes":[],"sortRawValue":"newest","minimumRating":0,"ageRatingRawValue":"all"},
            "tv": {"selectedGenreKeys":[],"excludedGenreKeys":[],"selectedYears":[],"excludedYears":[],"selectedCountryCodes":[],"sortRawValue":"newest","minimumRating":0,"ageRatingRawValue":"all"},
            "anime": {"selectedGenreKeys":["genre-action"],"excludedGenreKeys":[],"selectedYears":[],"excludedYears":[],"selectedCountryCodes":["JP"],"sortRawValue":"newest","minimumRating":0,"ageRatingRawValue":"all"}
          }
        }
        """.data(using: .utf8)!

        let first = try JSONDecoder().decode(BrowseFilterPreferences.self, from: json)
        let encoded = try JSONEncoder().encode(first)
        let restored = try JSONDecoder().decode(BrowseFilterPreferences.self, from: encoded)

        XCTAssertEqual(restored.mediaTypeRawValue, "anime")
        XCTAssertEqual(restored.configurationsByMediaType["anime"]?.selectedGenreKeys, ["genre-action"])
        XCTAssertEqual(restored.configurationsByMediaType["anime"]?.selectedCountryCodes, ["JP"])
    }

    private func admittedValue(_ value: Any, forKey key: String) -> Any? {
        guard PropertyListSerialization.propertyList(value, isValidFor: .binary),
              let data = try? PropertyListSerialization.data(
                fromPropertyList: value,
                format: .binary,
                options: 0
              ) else {
            XCTFail("could not encode a property list value for \(key)")
            return nil
        }
        return MediaStateSettingValueValidator.validatedValue(from: data, forKey: key)
    }

    func testUnknownKeysDefaultToProfile() {
        XCTAssertNil(LunaSettingsRegistry.explicitScope(for: "someKeyNobodyClassifiedYet"))
        XCTAssertEqual(LunaSettingsRegistry.scope(for: "someKeyNobodyClassifiedYet"), .profile)
    }

    func testPlayerNumericSettingsRejectNonFiniteAndBoundLegacyValues() {
        let range = 5.0...60.0
        XCTAssertEqual(
            PlayerSettingsStore.sanitizedNumericSetting(.nan, default: 10, range: range),
            10
        )
        XCTAssertEqual(
            PlayerSettingsStore.sanitizedNumericSetting(.infinity, default: 10, range: range),
            10
        )
        XCTAssertEqual(
            PlayerSettingsStore.sanitizedNumericSetting(-.infinity, default: 10, range: range),
            10
        )
        XCTAssertEqual(
            PlayerSettingsStore.sanitizedNumericSetting(1, default: 10, range: range),
            5
        )
        XCTAssertEqual(
            PlayerSettingsStore.sanitizedNumericSetting(500, default: 10, range: range),
            60
        )
        XCTAssertEqual(
            PlayerSettingsStore.sanitizedNumericSetting(25, default: 10, range: range),
            25
        )
    }

    func testServiceSimilarityAndCacheThresholdRejectNonFiniteLegacyValues() {
        XCTAssertEqual(
            ServicesResultRankingSettings.clampedMinimumSimilarity(.nan),
            ServicesResultRankingSettings.defaultMinimumSimilarity
        )
        XCTAssertEqual(
            ServicesResultRankingSettings.clampedMinimumSimilarity(.infinity),
            ServicesResultRankingSettings.defaultMinimumSimilarity
        )

        XCTAssertEqual(
            CacheManager.sanitizedAutoClearThresholdMB(.nan),
            CacheManager.defaultAutoClearThresholdMB
        )
        XCTAssertEqual(
            CacheManager.sanitizedAutoClearThresholdMB(.infinity),
            CacheManager.defaultAutoClearThresholdMB
        )
        XCTAssertEqual(CacheManager.sanitizedAutoClearThresholdMB(1), 100)
        XCTAssertEqual(CacheManager.sanitizedAutoClearThresholdMB(50_000), 5_000)
        XCTAssertEqual(CacheManager.autoClearThresholdBytes(for: .nan), 500_000_000)
    }

    func testLevenshteinRollingRowsPreserveDistanceForLongProviderTitles() {
        XCTAssertEqual(LevenshteinDistance.levenshteinDistance("kitten", "sitting"), 3)
        XCTAssertEqual(LevenshteinDistance.levenshteinDistance("", "title"), 5)
        XCTAssertEqual(LevenshteinDistance.levenshteinDistance("same", "same"), 0)

        let longTitle = String(repeating: "a", count: 2_048)
        let oneCharacterDifferent = String(repeating: "a", count: 2_047) + "b"
        XCTAssertEqual(
            LevenshteinDistance.levenshteinDistance(longTitle, oneCharacterDifferent),
            1
        )
        XCTAssertEqual(
            LevenshteinDistance.levenshteinDistance(oneCharacterDifferent, longTitle),
            1
        )
    }

    func testServicesSearchTargetsRouteToTheirDedicatedSettingsPages() {
        let autoModeTargets: [ServicesSettingsSearchTarget] = [
            .autoMode,
            .autoSelectEpisodes,
            .autoQuality,
            .autoQualityPreference,
            .autoModeErrorIntelligence
        ]
        for target in autoModeTargets {
            XCTAssertTrue(target.opensAutoModeSettings, "\(target) should open Auto Mode settings")
            XCTAssertFalse(target.opensExtraServiceSettings)
        }

        let extraSettingsTargets: [ServicesSettingsSearchTarget] = [
            .blockAddonSubtitles,
            .blockAddonCatalogs,
            .stremioStyleSheet,
            .rankingSimilarity,
            .languagesToInclude,
            .qualitiesToHide,
            .applyExtraRulesTo
        ]
        for target in extraSettingsTargets {
            XCTAssertTrue(target.opensExtraServiceSettings, "\(target) should open Extra Source Settings")
            XCTAssertFalse(target.opensAutoModeSettings)
        }

        XCTAssertFalse(ServicesSettingsSearchTarget.autoUpdateServices.opensAutoModeSettings)
        XCTAssertFalse(ServicesSettingsSearchTarget.autoUpdateServices.opensExtraServiceSettings)
        XCTAssertFalse(ServicesSettingsSearchTarget.installedSource("test").opensAutoModeSettings)
        XCTAssertFalse(ServicesSettingsSearchTarget.installedSource("test").opensExtraServiceSettings)
    }
}
#endif

#if os(iOS)
final class CoreAuditRegressionTests: XCTestCase {
    func testAppHubOnboardingFlagsRemainDeviceScopedAcrossProfileChoices() {
        for key in ["eclipseOnboardingCompletedV1", "eclipseAppHubNoticeSeenV1", "eclipseAppHubHintPendingV1"] {
            XCTAssertEqual(LunaSettingsRegistry.explicitScope(for: key), .device)
            XCTAssertFalse(MediaStateSettingRegistry.allKeys.contains(key))
        }
        for key in ["experimentalMediaDesignPreset", "experimentalHeroHeightScale", "defaultPlaybackSpeed"] {
            XCTAssertEqual(LunaSettingsRegistry.scope(for: key), .profile)
        }
    }

    func testNotificationLaneDrainsCanceledCallbackBurstWithoutOverlappingWrites() async {
        actor Probe {
            var active = 0
            var maximum = 0
            var completed = Set<Int>()
            func enter() { active += 1; maximum = max(maximum, active) }
            func leave(_ id: Int) { active -= 1; completed.insert(id) }
            func snapshot() -> (Int, Int, Set<Int>) { (active, maximum, completed) }
        }
        let lane = LocalNotificationWriteCoordinator()
        let probe = Probe()
        await lane.acquire()
        let tasks = (0..<256).map { id in
            Task {
                await lane.acquire()
                if !Task.isCancelled {
                    await probe.enter()
                    await Task.yield()
                    await probe.leave(id)
                }
                await lane.release()
            }
        }
        for id in stride(from: 0, to: tasks.count, by: 2) { tasks[id].cancel() }
        await lane.release()
        for task in tasks { await task.value }
        await lane.acquire()
        await probe.enter()
        await probe.leave(256)
        await lane.release()
        let result = await probe.snapshot()
        XCTAssertEqual(result.0, 0)
        XCTAssertEqual(result.1, 1)
        XCTAssertEqual(result.2, Set(stride(from: 1, to: 256, by: 2)).union([256]))
    }


    func testNotificationSelectionEpochRejectsRoundTripProfileSwitch() {
        let epoch = LocalNotificationSelectionEpoch()
        let original = epoch.capture()
        epoch.advance()
        epoch.advance()
        XCTAssertFalse(epoch.isCurrent(original))
        XCTAssertTrue(epoch.isCurrent(epoch.capture()))
    }

    func testNotificationWriteLanePreservesNewerRequestAfterStaleCleanup() async {
        let lane = LocalNotificationWriteCoordinator()
        actor Requests {
            var pending: String?
            func write(_ value: String) { pending = value }
            func remove() { pending = nil }
            func current() -> String? { pending }
        }
        let requests = Requests()
        await lane.acquire()
        let newer = Task {
            await lane.acquire()
            await requests.write("newer revision")
            await lane.release()
        }
        await requests.write("stale revision")
        await requests.remove()
        await lane.release()
        await newer.value
        let retained = await requests.current()
        XCTAssertEqual(retained, "newer revision")
    }

    func testNotificationDecisionWaitsForVisibleStaleRequestCleanup() async {
        let lane = LocalNotificationWriteCoordinator()
        actor Requests {
            var pending: String?
            var decisions = 0
            func makeStaleVisible() { pending = "stale" }
            func cleanup() { pending = nil }
            func decide() { decisions += 1; if pending == nil { pending = "newer" } }
            func result() -> (String?, Int) { (pending, decisions) }
        }
        let requests = Requests()
        await lane.acquire()
        await requests.makeStaleVisible()
        let newer = Task {
            await lane.acquire()
            await requests.decide()
            await lane.release()
        }
        await requests.cleanup()
        await lane.release()
        await newer.value
        let result = await requests.result()
        XCTAssertEqual(result.0, "newer")
        XCTAssertEqual(result.1, 1)
    }

    func testClearAllCleanupRemovesOldRequestsAndPreservesLaterReenable() {
        let generation = UUID()
        XCTAssertTrue(LocalNotificationRequestRevision.canRemove(storedGeneration: nil, storedRevision: nil, generation: generation, revision: 3))
        XCTAssertTrue(LocalNotificationRequestRevision.canRemove(storedGeneration: UUID().uuidString, storedRevision: 100, generation: generation, revision: 3))
        XCTAssertTrue(LocalNotificationRequestRevision.canRemove(storedGeneration: generation.uuidString, storedRevision: 2, generation: generation, revision: 3))
        XCTAssertFalse(LocalNotificationRequestRevision.canRemove(storedGeneration: generation.uuidString, storedRevision: 4, generation: generation, revision: 3))
    }

    func testUnreadableNotificationSelectionsDifferFromMissingAndEmpty() throws {
        let suite = "core-audit-notifications-\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let decoder = JSONDecoder()
        let key = LocalNotificationManager.subscriptionsStorageKey
        XCTAssertTrue(LocalNotificationSelectionStorage.read([Int].self, key: key, store: store, decoder: decoder).isReadable)
        store.set("[", forKey: key)
        XCTAssertFalse(LocalNotificationSelectionStorage.read([Int].self, key: key, store: store, decoder: decoder).isReadable)
        XCTAssertEqual(store.string(forKey: key), "[")
        store.set(42, forKey: key)
        XCTAssertFalse(LocalNotificationSelectionStorage.read([Int].self, key: key, store: store, decoder: decoder).isReadable)
        store.set("[]", forKey: key)
        let empty = LocalNotificationSelectionStorage.read([Int].self, key: key, store: store, decoder: decoder)
        XCTAssertTrue(empty.isReadable)
        XCTAssertEqual(empty.value, [])
    }




    func testDeliveredLeadReminderSurvivesRelaunchWithoutAirtimeDuplicate() throws {
        let event = Date(timeIntervalSince1970: 2_000_000_000)
        let occurrence = LocalNotificationScheduledOccurrence(fireDate: event.addingTimeInterval(-3600), eventDate: event)
        let restored = try JSONDecoder().decode(LocalNotificationScheduledOccurrence.self, from: JSONEncoder().encode(occurrence))
        XCTAssertFalse(restored.suppresses(eventDate: event, now: event.addingTimeInterval(-3601)))
        XCTAssertTrue(restored.suppresses(eventDate: event, now: event.addingTimeInterval(-1800)))
        XCTAssertFalse(restored.suppresses(eventDate: event.addingTimeInterval(86400), now: event.addingTimeInterval(-1800)))
    }

    func testNotificationProviderIdentitiesDoNotCollide() {
        let aniList = NotificationProvider.aniList.metadataCacheKey(mediaID: 42, tmdbID: nil, entryID: "episode")
        let tmdb = NotificationProvider.tmdb.metadataCacheKey(mediaID: 42, tmdbID: nil, entryID: "episode")
        XCTAssertNotEqual(aniList, tmdb)
        XCTAssertEqual(NotificationProvider.aniList.metadataCacheKey(mediaID: 42, tmdbID: 100, entryID: "episode"), "tmdb-tv-100")
        XCTAssertNotEqual(NotificationProvider.aniList.metadataCacheKey(mediaID: 0, tmdbID: nil, entryID: "a"), NotificationProvider.aniList.metadataCacheKey(mediaID: 0, tmdbID: nil, entryID: "b"))
    }

    func testFeaturedGenresUseTVIdentifiersAndKeepMovieCategories() {
        let supportedTV = Set([10759, 16, 35, 80, 99, 18, 10751, 10762, 9648, 10763, 10764, 10765, 10766, 10767, 10768, 37])
        XCTAssertTrue(Set(WidgetGenre.tvCurated.map(\.id)).isSubset(of: supportedTV))
        XCTAssertTrue(Set(WidgetGenre.kidsTVCurated.map(\.id)).isSubset(of: supportedTV))
        XCTAssertTrue(WidgetGenre.curated.contains { $0.id == 28 })
        XCTAssertTrue(WidgetGenre.curated.contains { $0.id == 878 })
        XCTAssertTrue(WidgetGenre.tvCurated.contains { $0.id == 10759 })
        XCTAssertTrue(WidgetGenre.tvCurated.contains { $0.id == 10765 })
    }


}
#endif
