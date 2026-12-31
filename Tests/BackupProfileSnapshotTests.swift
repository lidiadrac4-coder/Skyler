import XCTest
@testable import Luna

final class BackupProfileSnapshotTests: XCTestCase {

    func testDolbySettingsBackupDefaultsAndExplicitDisabledRoundTrip() throws {
        var object = minimalBackupObject()
        let legacy = try decodeBackupObject(object)
        XCTAssertTrue(legacy.mpvDolbyVisionEnabled)
        XCTAssertTrue(legacy.mpvDolbyAtmosEnabled)
        object["mpvDolbyVisionEnabled"] = false
        object["mpvDolbyAtmosEnabled"] = false
        object["mpvSurroundSoundEnabled"] = true
        let disabled = try decodeBackupObject(object)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let encoded = try encoder.encode(disabled)
        let roundTripObject = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let roundTrip = try decodeBackupObject(roundTripObject)
        XCTAssertFalse(roundTrip.mpvDolbyVisionEnabled)
        XCTAssertFalse(roundTrip.mpvDolbyAtmosEnabled)
        XCTAssertTrue(roundTrip.mpvSurroundSoundEnabled)
    }

    private func mangayomiInventoryFixture() throws -> (sourceID: String, data: Data) {
        let repository = "https://sources.example/anime_index.json"
        let row: [String: Any] = [
            "itemType": 1, "id": 42, "name": "Fixture",
            "baseUrl": "https://provider.example/",
            "sourceCodeUrl": "https://sources.example/fixture.js",
            "sourceCodeLanguage": 1
        ]
        let source = try XCTUnwrap(MangayomiMediaRepositoryParser.parse(
            JSONSerialization.data(withJSONObject: [row]), repositoryURL: repository
        ).first)
        return (source.sourceID, try JSONEncoder().encode(MangayomiMediaState(installed: [source])))
    }

    private func profileSnapshot(id: UUID, name: String) -> BackupProfileSnapshot {
        BackupProfileSnapshot(
            id: id,
            name: name,
            avatarSymbol: ProfileAvatar.defaultSymbol,
            avatarColorHex: ProfileAvatar.defaultColorHex,
            avatarPhotoData: nil,
            isKidsProfile: false,
            createdAt: Date(timeIntervalSince1970: 1)
        )
    }

    private func nuvioState(
        manifestURL: String,
        providerKeys: [String],
        enabledProviderKeys: Set<String>? = nil,
        pluginsEnabled: Bool = true,
        sortIndex: Int64 = 0,
        codeFileNameForProvider: ((String, String) -> String)? = nil
    ) -> NuvioStoredPluginsState {
        let repositoryID = NuvioPluginSupport.repositoryID(forManifestURL: manifestURL)
        let enabledKeys = enabledProviderKeys ?? Set(providerKeys)
        let scrapers = providerKeys.map { providerKey in
            let scraperID = NuvioPluginSupport.scraperSourceID(
                manifestURL: manifestURL,
                providerKey: providerKey
            )
            return NuvioPluginScraper(
                id: scraperID,
                providerKey: providerKey,
                repositoryId: repositoryID,
                repositoryUrl: manifestURL,
                name: providerKey,
                description: "Fixture provider",
                author: nil,
                version: "1.0.0",
                filename: "\(providerKey).js",
                codeFileName: codeFileNameForProvider?(providerKey, scraperID)
                    ?? "\(providerKey)-fixture.js",
                supportedTypes: ["movie", "tv"],
                enabled: enabledKeys.contains(providerKey),
                manifestEnabled: true,
                declaresSettings: true,
                logo: nil,
                contentLanguage: ["en"],
                formats: ["hls"]
            )
        }
        return NuvioStoredPluginsState(
            pluginsEnabled: pluginsEnabled,
            repositories: [
                NuvioPluginRepository(
                    id: repositoryID,
                    manifestUrl: manifestURL,
                    name: "Fixture repository",
                    description: nil,
                    version: "1.0.0",
                    scraperCount: scrapers.count,
                    lastUpdated: 1,
                    sortIndex: sortIndex
                )
            ],
            scrapers: scrapers
        )
    }

    private func minimalBackupObject() -> [String: Any] {
        [
            "version": "2.0",
            "createdDate": 0,
            "tmdbLanguage": "en-US",
            "selectedAppearance": "system",
            "enableSubtitlesByDefault": false,
            "defaultSubtitleLanguage": "eng",
            "playerSubtitleAppearanceEnabled": true,
            "preferredAutoAudioLanguage": "eng",
            "preferredAnimeAudioLanguage": "jpn",
            "inAppPlayer": "none",
            "preferDownloadedMedia": true,
        ]
    }

    private func decodeBackupObject(_ object: [String: Any]) throws -> BackupData {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(
            BackupData.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
    }

    private func completePrivateCloudSkyState() -> SkyStreamBackupSnapshot {
        SkyStreamBackupSnapshot(
            repositories: [],
            plugins: [],
            createdAt: Date(timeIntervalSince1970: 0),
            isSafeCloudSnapshot: true,
            privateCloudConfigurationIsComplete: true
        )
    }

    private func completePrivateCloudBackup() throws -> BackupData {
        let profileID = UUID()
        var profile = profileSnapshot(id: profileID, name: "Cloud")
        profile.services = []
        profile.stremioAddons = []
        profile.skyStream = completePrivateCloudSkyState()
        profile.nuvioPlugins = NuvioStoredPluginsState()
        profile.servicesSettings = [:]
        profile.servicesSettingsWereCaptured = true

        var backup = BackupData(
            createdDate: Date(timeIntervalSince1970: 1),
            tmdbLanguage: "en-US",
            enableSubtitlesByDefault: false,
            defaultSubtitleLanguage: "eng",
            playerSubtitleAppearanceEnabled: true,
            preferredAutoAudioLanguage: "eng",
            preferredAnimeAudioLanguage: "jpn",
            inAppPlayer: "none",
            preferDownloadedMedia: true,
            services: [],
            stremioAddons: [],
            skyStream: completePrivateCloudSkyState(),
            nuvioPlugins: NuvioStoredPluginsState(),
            servicesPresent: true
        )
        backup.servicesSettings = [:]
        backup.servicesSettingsWereCaptured = true
        backup.sharesServices = false
        backup.profiles = [profile]
        backup.activeProfileID = profileID
        return backup
    }

    private func changingFirstProfile(
        in backup: BackupData,
        _ change: (inout BackupProfileSnapshot) -> Void
    ) -> BackupData {
        var changed = backup
        guard var profiles = changed.profiles, !profiles.isEmpty else { return changed }
        change(&profiles[0])
        changed.profiles = profiles
        return changed
    }

    func testLegacyBackupWithoutProfilesDecodesWithNilRoster() throws {
        let legacy = """
        {"version":"1.0","createdDate":0,"tmdbLanguage":"en-US","selectedAppearance":"system",
         "enableSubtitlesByDefault":false,"defaultSubtitleLanguage":"eng",
         "playerSubtitleAppearanceEnabled":true,"preferredAutoAudioLanguage":"eng",
         "preferredAnimeAudioLanguage":"jpn","inAppPlayer":"none","preferDownloadedMedia":true,
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(BackupData.self, from: Data(legacy.utf8))

        XCTAssertNil(
            decoded.profiles,
            "A pre-profiles backup must decode with a nil roster so restore keeps applying the top-level fields to the active profile"
        )
        XCTAssertNil(decoded.activeProfileID)
    }

    func testOldBackupWithRemovedFeatureKeysDecodesIgnoresAndDoesNotReExport() throws {
        // Classic/Interface/Animation/Startup, stream list/appearance and
        // the experimental master gate keys from an old backup (including a
        // malformed value) must decode, claim no authority, and never be
        // re-exported.
        let legacy = """
        {"version":"1.0","createdDate":0,"tmdbLanguage":"en-US","selectedAppearance":"dark",
         "enableSubtitlesByDefault":false,"defaultSubtitleLanguage":"eng",
         "playerSubtitleAppearanceEnabled":true,"preferredAutoAudioLanguage":"eng",
         "preferredAnimeAudioLanguage":"jpn","inAppPlayer":"none","preferDownloadedMedia":true,
         "experimentalFeaturesEnabled":false,"experimentalFeaturesLastChangedAt":123,
         "hideSplashScreen":true,"modeSwitchAnimationEnabled":false,
         "homeAnimatedBackgroundEnabled":true,"homeAnimatedBackgroundQuality":"ultra",
         "atmosphereStyle":"solid","atmosphereSolidColorSource":"custom",
         "servicesStremioStyleSheetEnabled":false,
         "topLevelSettingKeys":["tmdbLanguage","selectedAppearance","hideSplashScreen","servicesStremioStyleSheetEnabled"]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(BackupData.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.tmdbLanguage, "en-US")
        for key in [
            "selectedAppearance", "experimentalFeaturesEnabled",
            "experimentalFeaturesLastChangedAt", "hideSplashScreen",
            "servicesStremioStyleSheetEnabled"
        ] {
            XCTAssertFalse(
                decoded.topLevelSettingIsAuthoritative(storageKey: key),
                "\(key) is removed and must claim no restore authority"
            )
        }
        let encoded = try JSONEncoder().encode(decoded)
        let reencoded = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        for key in [
            "selectedAppearance", "experimentalFeaturesEnabled",
            "experimentalFeaturesLastChangedAt", "hideSplashScreen",
            "modeSwitchAnimationEnabled", "homeAnimatedBackgroundEnabled",
            "homeAnimatedBackgroundQuality", "atmosphereStyle",
            "atmosphereSolidColorSource", "servicesStremioStyleSheetEnabled",
            "accentColor", "settingsGradientColor"
        ] {
            XCTAssertNil(reencoded[key], "\(key) must not be re-exported")
        }
        if let declared = reencoded["topLevelSettingKeys"] as? [String] {
            XCTAssertTrue(
                Set(declared).isDisjoint(with: [
                    "selectedAppearance", "hideSplashScreen",
                    "servicesStremioStyleSheetEnabled"
                ]),
                "Removed keys must not be re-declared as authoritative"
            )
        }
    }

    func testProfileSnapshotRoundTripsEveryPerProfileDomain() throws {
        let id = UUID()
        var snapshot = BackupProfileSnapshot(
            id: id,
            name: "Kid",
            avatarSymbol: "star",
            avatarColorHex: "#FF0000",
            avatarPhotoData: nil,
            isKidsProfile: true,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        snapshot.userRatings = ["603": 9.5]
        snapshot.userRatingNotes = ["603": "private"]
        snapshot.settings = [
            "tmdbLanguage": try PropertyListSerialization.data(
                fromPropertyList: "fr-FR",
                format: .binary,
                options: 0
            )
        ]

        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(BackupProfileSnapshot.self, from: encoded)

        XCTAssertEqual(decoded.id, id)
        XCTAssertTrue(decoded.isKidsProfile, "The kids flag has to survive a backup round trip")
        XCTAssertEqual(decoded.userRatings["603"], 9.5)
        XCTAssertEqual(decoded.userRatingNotes["603"], "private")

        let restoredLanguage = try PropertyListSerialization.propertyList(
            from: XCTUnwrap(decoded.settings["tmdbLanguage"]),
            options: [],
            format: nil
        ) as? String
        XCTAssertEqual(
            restoredLanguage,
            "fr-FR",
            "Profile-scoped settings are property-list encoded so new preferences need no model change"
        )
    }

    func testManualMediaStateSettingsUseTypedWireValidation() throws {
        let suiteName = "BackupProfileSnapshotTests.media-state.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let wrongType = try PropertyListSerialization.data(
            fromPropertyList: "true",
            format: .binary,
            options: 0
        )
        BackupData.restoreMediaStateSettings(
            ["enableSubtitlesByDefault": wrongType],
            to: defaults
        )
        XCTAssertNil(defaults.object(forKey: "enableSubtitlesByDefault"))

        let valid = try PropertyListSerialization.data(
            fromPropertyList: true,
            format: .binary,
            options: 0
        )
        BackupData.restoreMediaStateSettings(
            ["enableSubtitlesByDefault": valid],
            to: defaults
        )
        XCTAssertEqual(defaults.object(forKey: "enableSubtitlesByDefault") as? Bool, true)
    }

    func testGenericBackupSettingsValidateRegisteredTypesAndSize() throws {
        let wrongType = try PropertyListSerialization.data(
            fromPropertyList: "true",
            format: .binary,
            options: 0
        )
        XCTAssertNil(BackupManager.validatedBackupSettingValue(
            from: wrongType,
            forKey: "servicesAutoModeEnabled"
        ))

        let valid = try PropertyListSerialization.data(
            fromPropertyList: true,
            format: .binary,
            options: 0
        )
        XCTAssertNotNil(BackupManager.validatedBackupSettingValue(
            from: valid,
            forKey: "servicesAutoModeEnabled"
        ))
        XCTAssertNil(BackupManager.validatedBackupSettingValue(
            from: Data(repeating: 0, count: 512 * 1_024 + 1),
            forKey: "nuvio.provider.setting"
        ))
    }


    func testProfileRestoreSanitizesMetadataAndImplausibleClocks() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var snapshot = profileSnapshot(
            id: UUID(),
            name: "  \u{0000}\(String(repeating: "é", count: 300))\n  "
        )
        snapshot.avatarSymbol = "not a symbol 🚫"
        snapshot.avatarColorHex = "not-a-color"
        snapshot.avatarPhotoData = Data(repeating: 1, count: ProfileAvatar.maximumPhotoBytes + 1)
        snapshot.pinHash = "invalid"
        snapshot.createdAt = Date(
            timeIntervalSince1970: now.timeIntervalSince1970
                + TimeInterval(10 * 365 * 24 * 60 * 60)
        )
        snapshot.pinChangedAt = snapshot.createdAt
        snapshot.kidsFlagChangedAt = Date(timeIntervalSince1970: -1)

        let sanitized = try XCTUnwrap(
            BackupManager.sanitizedProfileSnapshotForRestore(snapshot, now: now)
        )
        XCTAssertLessThanOrEqual(
            sanitized.name.utf8.count,
            BackupManager.maximumProfileNameUTF8Bytes
        )
        XCTAssertFalse(sanitized.name.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0)
        }))
        XCTAssertEqual(sanitized.avatarSymbol, ProfileAvatar.defaultSymbol)
        XCTAssertEqual(sanitized.avatarColorHex, ProfileAvatar.defaultColorHex)
        XCTAssertNil(sanitized.avatarPhotoData)
        XCTAssertNil(sanitized.pinHash)
        XCTAssertEqual(sanitized.createdAt, now)
        XCTAssertNil(sanitized.pinChangedAt, "An invalid PIN cannot carry a winning restriction clock")
        XCTAssertNil(sanitized.kidsFlagChangedAt)
    }

    func testBackupRatingsRejectNoncanonicalTMDBKeysAndNormalizeValues() {
        let ratings = BackupData.sanitizedUserRatings([
            "42": 9.74,
            "43": .infinity,
            "0": 8,
            "-42": 8,
            "042": 8,
            "+44": 8,
            " 45": 8
        ])
        let notes = BackupData.sanitizedUserRatingNotes([
            "42": "  private note \n",
            "43": "   ",
            "0": "invalid",
            "042": "alias",
            "+44": "alias"
        ])

        XCTAssertEqual(ratings, ["42": 9.5, "43": 0.5])
        XCTAssertEqual(notes, ["42": "private note"])
        XCTAssertEqual(BackupData.canonicalPositiveTMDBIdentifier("42"), "42")
        XCTAssertNil(BackupData.canonicalPositiveTMDBIdentifier("042"))
    }

    func testBackupProgressSanitizerProducesValidatorCompatibleCanonicalEntries() throws {
        var olderMovie = MovieProgressEntry(id: 603, title: "Older")
        olderMovie.currentTime = 95
        olderMovie.totalDuration = 100
        olderMovie.lastUpdated = Date(timeIntervalSinceReferenceDate: 10)

        var newerMovie = MovieProgressEntry(id: 603, title: "Newer")
        newerMovie.currentTime = 105
        newerMovie.totalDuration = 100
        newerMovie.lastUpdated = Date(timeIntervalSinceReferenceDate: 20)
        newerMovie.lastHref = "https://example.invalid/signed"
        newerMovie.lastContentReference = .service(
            sourceID: "service:test",
            href: "https://example.invalid/item"
        )

        var resetMovie = MovieProgressEntry(id: 604, title: "Reset")
        resetMovie.currentTime = 0
        resetMovie.totalDuration = 100
        resetMovie.isWatched = false
        resetMovie.lastUpdated = Date(timeIntervalSinceReferenceDate: 30)

        var invalidIDMovie = MovieProgressEntry(id: 0, title: "Invalid")
        invalidIDMovie.totalDuration = 100
        var impossibleZeroDuration = MovieProgressEntry(id: 605, title: "Impossible")
        impossibleZeroDuration.currentTime = 1
        impossibleZeroDuration.totalDuration = 0
        var implausiblyFutureMovie = MovieProgressEntry(id: 606, title: "Future")
        implausiblyFutureMovie.totalDuration = 100
        implausiblyFutureMovie.lastUpdated = Date(
            timeIntervalSinceNow: MediaStateEnvelopeValidator.maximumFutureClockSkew + 60
        )

        var episode = EpisodeProgressEntry(showId: 1399, seasonNumber: 1, episodeNumber: 2)
        episode.currentTime = 101
        episode.totalDuration = 100
        episode.lastUpdated = Date(timeIntervalSinceReferenceDate: 40)
        episode.lastHref = "https://example.invalid/episode"
        var syntheticSpecialEpisode = EpisodeProgressEntry(showId: 1399, seasonNumber: -1, episodeNumber: 2)
        syntheticSpecialEpisode.totalDuration = 100
        syntheticSpecialEpisode.lastUpdated = Date(timeIntervalSinceReferenceDate: 50)
        var intMinSeasonEpisode = EpisodeProgressEntry(showId: 1399, seasonNumber: Int.min, episodeNumber: 2)
        intMinSeasonEpisode.totalDuration = 100
        intMinSeasonEpisode.lastUpdated = Date(timeIntervalSinceReferenceDate: 50)
        var overflowingSeasonEpisode = EpisodeProgressEntry(
            showId: 1399,
            seasonNumber: -(ProgressPersistencePolicy.maximumIdentifier + 1),
            episodeNumber: 2
        )
        overflowingSeasonEpisode.totalDuration = 100
        overflowingSeasonEpisode.lastUpdated = Date(timeIntervalSinceReferenceDate: 50)
        var implausiblyFutureEpisode = EpisodeProgressEntry(showId: 1399, seasonNumber: 1, episodeNumber: 3)
        implausiblyFutureEpisode.totalDuration = 100
        implausiblyFutureEpisode.lastUpdated = Date(
            timeIntervalSinceNow: MediaStateEnvelopeValidator.maximumFutureClockSkew + 60
        )

        var source = ProgressData()
        source.movieProgress = [
            olderMovie,
            invalidIDMovie,
            newerMovie,
            impossibleZeroDuration,
            implausiblyFutureMovie,
            resetMovie
        ]
        source.episodeProgress = [
            syntheticSpecialEpisode,
            intMinSeasonEpisode,
            overflowingSeasonEpisode,
            episode,
            implausiblyFutureEpisode
        ]
        source.showMetadata = [
            1399: ShowMetadata(showId: 1399, title: "Show", posterURL: nil),
            7: ShowMetadata(showId: 8, title: "Mismatched", posterURL: nil),
            -1: ShowMetadata(showId: -1, title: "Negative", posterURL: nil)
        ]
        source.hiddenUpNextShowIds = [-1, 0, 1399]

        let sanitized = BackupData.sanitizedProgressData(source)

        XCTAssertEqual(sanitized.movieProgress.map(\.id), [603, 604])
        let movie = try XCTUnwrap(sanitized.movieProgress.first { $0.id == 603 })
        XCTAssertEqual(movie.title, "Newer", "The newest duplicate wins deterministically")
        XCTAssertEqual(movie.currentTime, 105)
        XCTAssertEqual(movie.totalDuration, 105, "Positive duration drift expands rather than losing progress")
        XCTAssertNil(movie.lastHref)
        XCTAssertNil(movie.lastContentReference)
        let preservingLocalReferences = BackupData.sanitizedProgressData(
            source,
            preservingDeviceLocalReferences: true
        )
        let locallyMergedMovie = try XCTUnwrap(
            preservingLocalReferences.movieProgress.first { $0.id == 603 }
        )
        XCTAssertEqual(locallyMergedMovie.lastHref, newerMovie.lastHref)
        XCTAssertEqual(locallyMergedMovie.lastContentReference, newerMovie.lastContentReference)
        XCTAssertEqual(
            sanitized.episodeProgress.map(\.id),
            ["ep_1399_s-1_e2", "ep_1399_s1_e2"]
        )
        let canonicalEpisode = try XCTUnwrap(
            sanitized.episodeProgress.first { $0.id == "ep_1399_s1_e2" }
        )
        XCTAssertEqual(canonicalEpisode.totalDuration, 101)
        XCTAssertNil(canonicalEpisode.lastHref)
        let retainedSpecial = try XCTUnwrap(
            sanitized.episodeProgress.first { $0.id == "ep_1399_s-1_e2" }
        )
        XCTAssertEqual(retainedSpecial.seasonNumber, -1)
        XCTAssertEqual(retainedSpecial.totalDuration, 100)
        XCTAssertEqual(Set(sanitized.showMetadata.keys), [1399])
        XCTAssertEqual(sanitized.hiddenUpNextShowIds, [1399])

        let profileID = try XCTUnwrap(
            UUID(uuidString: "00000000-0000-4000-A000-000000000001")
        )
        for movie in sanitized.movieProgress {
            let recordName = MediaStateRecordName.make(
                kind: .movieProgress,
                identifier: String(movie.id),
                profileID: profileID
            )
            let envelope = MediaStateEnvelope(
                recordName: recordName,
                kind: .movieProgress,
                payload: try JSONEncoder().encode(movie),
                modifiedAt: movie.lastUpdated,
                isCompleted: movie.isWatched || movie.progress >= 0.85
            )
            XCTAssertNil(
                MediaStateEnvelopeValidator.rejectionReason(
                    for: envelope,
                    dictionaryKey: recordName,
                    isLocalArchive: false
                )
            )
        }
        for episode in sanitized.episodeProgress {
            let recordName = MediaStateRecordName.make(
                kind: .episodeProgress,
                identifier: episode.id,
                profileID: profileID
            )
            let envelope = MediaStateEnvelope(
                recordName: recordName,
                kind: .episodeProgress,
                payload: try JSONEncoder().encode(episode),
                modifiedAt: episode.lastUpdated,
                isCompleted: episode.isWatched || episode.progress >= 0.85
            )
            XCTAssertNil(
                MediaStateEnvelopeValidator.rejectionReason(
                    for: envelope,
                    dictionaryKey: recordName,
                    isLocalArchive: false
                )
            )
        }
        for rejected in [intMinSeasonEpisode, overflowingSeasonEpisode] {
            let recordName = MediaStateRecordName.make(
                kind: .episodeProgress,
                identifier: rejected.id,
                profileID: profileID
            )
            let envelope = MediaStateEnvelope(
                recordName: recordName,
                kind: .episodeProgress,
                payload: try JSONEncoder().encode(rejected),
                modifiedAt: rejected.lastUpdated,
                isCompleted: rejected.isWatched || rejected.progress >= 0.85
            )
            XCTAssertNotNil(
                MediaStateEnvelopeValidator.rejectionReason(
                    for: envelope,
                    dictionaryKey: recordName,
                    isLocalArchive: false
                )
            )
        }
    }

    func testProgressPolicyRejectsExtremeDurationButRetainsProgressAfterStrippingInvalidContext() throws {
        var extreme = MovieProgressEntry(id: 700, title: "Extreme")
        extreme.currentTime = 1
        extreme.totalDuration = .greatestFiniteMagnitude
        extreme.lastUpdated = Date(timeIntervalSince1970: 100)

        var episode = EpisodeProgressEntry(showId: 701, seasonNumber: 1, episodeNumber: 2)
        episode.currentTime = 30
        episode.totalDuration = 100
        episode.lastUpdated = Date(timeIntervalSince1970: 101)
        episode.playbackContext = EpisodePlaybackContext(
            localSeasonNumber: 1,
            localEpisodeNumber: 2,
            anilistMediaId: Int.min,
            tmdbSeasonNumber: nil,
            tmdbEpisodeNumber: nil,
            tmdbEpisodeOffset: Int.max,
            animeAbsoluteEpisodeNumber: nil,
            animeSeasonEpisodeCount: nil,
            isSpecial: false,
            titleOnlySearch: false
        )

        var source = ProgressData()
        source.movieProgress = [extreme]
        source.episodeProgress = [episode]
        let sanitized = BackupData.sanitizedProgressData(source)

        XCTAssertTrue(sanitized.movieProgress.isEmpty)
        let retained = try XCTUnwrap(sanitized.episodeProgress.first)
        XCTAssertEqual(retained.currentTime, 30)
        XCTAssertEqual(retained.totalDuration, 100)
        XCTAssertNil(retained.playbackContext)
    }

    func testProgressNumericAccessorsAndRemainingTimeCannotTrapOnHostileFiniteValues() {
        let context = EpisodePlaybackContext(
            localSeasonNumber: 1,
            localEpisodeNumber: Int.max,
            anilistMediaId: Int.min,
            tmdbSeasonNumber: 1,
            tmdbEpisodeNumber: nil,
            tmdbEpisodeOffset: Int.max,
            animeAbsoluteEpisodeNumber: Int.max,
            animeSeasonEpisodeCount: nil,
            isSpecial: false,
            titleOnlySearch: false
        )
        XCTAssertNil(context.exactMALMediaId)
        XCTAssertNil(context.resolvedTMDBEpisodeNumber)
        _ = context.forEpisodeNumber(Int.max)

        let item = ContinueWatchingItem(
            id: "hostile",
            tmdbId: 1,
            isMovie: true,
            title: "Hostile",
            posterURL: nil,
            progress: 0,
            lastUpdated: Date(),
            seasonNumber: nil,
            episodeNumber: nil,
            currentTime: 0,
            totalDuration: .greatestFiniteMagnitude,
            playbackContext: nil,
            isAnime: false,
            statusText: nil,
            isWatchNext: false
        )
        XCTAssertEqual(item.remainingTime, "720h left")
    }

    func testPersistedAnimeIdentitySeedDropsIntMinMALWithoutDroppingSearchResult() throws {
        let json = Data(
            """
            {
              "id": 42,
              "media_type": "tv",
              "popularity": 1,
              "anime_identity_seed": {
                "anilistId": 123,
                "malId": -9223372036854775808,
                "kitsuId": 456,
                "format": "TV"
              }
            }
            """.utf8
        )
        let result = try JSONDecoder().decode(TMDBSearchResult.self, from: json)
        XCTAssertEqual(result.id, 42)
        XCTAssertEqual(result.animeIdentitySeed?.anilistId, 123)
        XCTAssertNil(result.animeIdentitySeed?.malId)
        XCTAssertEqual(result.animeIdentitySeed?.kitsuId, 456)
    }

    func testBackupDropsUnboundedCatalogIdentitiesButRetainsValidNeighbors() throws {
        var object = minimalBackupObject()
        let validResult: [String: Any] = [
            "id": 42,
            "media_type": "movie",
            "title": "Valid",
            "popularity": 1
        ]
        let invalidResult: [String: Any] = [
            "id": Int.max,
            "media_type": "tv",
            "name": "Hostile",
            "popularity": 1
        ]
        object["collections"] = [[
            "id": UUID().uuidString,
            "name": "Bookmarks",
            "items": [
                ["searchResult": validResult, "dateAdded": 0],
                ["searchResult": invalidResult, "dateAdded": 0]
            ]
        ]]
        object["recommendationCache"] = [invalidResult, validResult]

        let decoded = try decodeBackupObject(object)
        XCTAssertEqual(decoded.collections.count, 1)
        XCTAssertEqual(decoded.collections[0].items.map(\.searchResult.id), [42])
        // Legacy recommendationCache keys decode but are dropped.
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self).contains("recommendationCache"))

        let encoded = try JSONEncoder().encode(decoded)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(String(Int.max)))
    }

    func testProfileSnapshotRoundTripsUnreadableDomainAuthority() throws {
        var snapshot = BackupProfileSnapshot(
            id: UUID(),
            name: "Partial",
            avatarSymbol: "person",
            avatarColorHex: "#123456",
            avatarPhotoData: nil,
            isKidsProfile: false,
            createdAt: Date(timeIntervalSince1970: 1)
        )
        snapshot.progressWasCaptured = false
        snapshot.ratingsWereCaptured = false
        snapshot.collectionsWereCaptured = false

        let decoded = try JSONDecoder().decode(
            BackupProfileSnapshot.self,
            from: JSONEncoder().encode(snapshot)
        )

        XCTAssertFalse(decoded.progressWasCaptured)
        XCTAssertFalse(decoded.ratingsWereCaptured)
        XCTAssertFalse(decoded.collectionsWereCaptured)
    }

    func testLegacyProfileSnapshotDefaultsMissingAuthorityFlagsToCaptured() throws {
        let snapshot = BackupProfileSnapshot(
            id: UUID(),
            name: "Legacy",
            avatarSymbol: "person",
            avatarColorHex: "#123456",
            avatarPhotoData: nil,
            isKidsProfile: false,
            createdAt: Date(timeIntervalSince1970: 1)
        )
        let encoded = try JSONEncoder().encode(snapshot)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        for key in [
            "progressWasCaptured", "ratingsWereCaptured", "collectionsWereCaptured"
        ] {
            object.removeValue(forKey: key)
        }

        // Old backups may carry a tracker domain; it must decode and be dropped.
        object["trackerState"] = ["accounts": [["accessToken": "LEGACY-SECRET"]]]
        // Legacy catalog domain likewise decodes and is dropped.
        object["catalogs"] = []
        object["catalogsWereCaptured"] = true
        object["trackerStateWasCaptured"] = true
        object["trackerCredentialsAndRosterWereCaptured"] = true
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(BackupProfileSnapshot.self, from: legacy)

        XCTAssertTrue(decoded.progressWasCaptured)
        XCTAssertTrue(decoded.ratingsWereCaptured)
        XCTAssertTrue(decoded.collectionsWereCaptured)
        let reencoded = String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self)
        XCTAssertFalse(reencoded.contains("trackerState"))
        XCTAssertFalse(reencoded.contains("\"catalogs\""))
        XCTAssertFalse(reencoded.contains("LEGACY-SECRET"))
    }

    func testProfileSnapshotCannotClaimAuthorityOverOmittedPayloads() throws {
        let snapshot = BackupProfileSnapshot(
            id: UUID(),
            name: "Partial transfer",
            avatarSymbol: "person",
            avatarColorHex: "#123456",
            avatarPhotoData: nil,
            isKidsProfile: false,
            createdAt: Date(timeIntervalSince1970: 1)
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any]
        )
        for key in [
            "collections", "progressData",
            "userRatings", "userRatingNotes"
        ] {
            object.removeValue(forKey: key)
        }

        let decoded = try JSONDecoder().decode(
            BackupProfileSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object)
        )

        XCTAssertFalse(decoded.progressWasCaptured)
        XCTAssertFalse(decoded.ratingsWereCaptured)
        XCTAssertFalse(decoded.collectionsWereCaptured)
        XCTAssertTrue(decoded.progressData.movieProgress.isEmpty)
        XCTAssertTrue(decoded.userRatings.isEmpty)
        XCTAssertTrue(decoded.userRatingNotes.isEmpty)
    }

    func testProfileSnapshotTreatsNullPayloadAsAbsentEvenWhenCaptureFlagIsTrue() throws {
        let snapshot = BackupProfileSnapshot(
            id: UUID(),
            name: "Interrupted transfer",
            avatarSymbol: "person",
            avatarColorHex: "#123456",
            avatarPhotoData: nil,
            isKidsProfile: false,
            createdAt: Date(timeIntervalSince1970: 1)
        )
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any]
        )
        object["progressData"] = NSNull()
        object["progressWasCaptured"] = true

        let decoded = try JSONDecoder().decode(
            BackupProfileSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object)
        )

        XCTAssertFalse(decoded.progressWasCaptured)
        XCTAssertTrue(decoded.progressData.movieProgress.isEmpty)
        XCTAssertTrue(decoded.progressData.episodeProgress.isEmpty)

        var nullFlagObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any]
        )
        nullFlagObject["progressWasCaptured"] = NSNull()
        let nullFlagDecoded = try JSONDecoder().decode(
            BackupProfileSnapshot.self,
            from: JSONSerialization.data(withJSONObject: nullFlagObject)
        )
        XCTAssertFalse(
            nullFlagDecoded.progressWasCaptured,
            "An explicit null flag is an interrupted field, not a flagless legacy payload"
        )
    }

    func testProfileSnapshotRatingsAuthorityRequiresRatingsAndNotesPair() throws {
        let snapshot = BackupProfileSnapshot(
            id: UUID(),
            name: "Ratings pair",
            avatarSymbol: "person",
            avatarColorHex: "#123456",
            avatarPhotoData: nil,
            isKidsProfile: false,
            createdAt: Date(timeIntervalSince1970: 1)
        )
        let encoded = try JSONEncoder().encode(snapshot)
        let original = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )

        for missingKey in ["userRatings", "userRatingNotes"] {
            var partial = original
            partial.removeValue(forKey: missingKey)
            partial["ratingsWereCaptured"] = true
            let decoded = try JSONDecoder().decode(
                BackupProfileSnapshot.self,
                from: JSONSerialization.data(withJSONObject: partial)
            )
            XCTAssertFalse(
                decoded.ratingsWereCaptured,
                "A missing \(missingKey) half must preserve both destination ratings and notes"
            )
        }

        var legacy = original
        legacy.removeValue(forKey: "ratingsWereCaptured")
        let legacyDecoded = try JSONDecoder().decode(
            BackupProfileSnapshot.self,
            from: JSONSerialization.data(withJSONObject: legacy)
        )
        XCTAssertTrue(
            legacyDecoded.ratingsWereCaptured,
            "Flagless legacy snapshots remain authoritative when both payload halves are present"
        )
    }

    func testTopLevelDestructiveDomainsRequireDecodedNonNullPayloads() throws {
        let omitted = try decodeBackupObject(minimalBackupObject())
        XCTAssertFalse(omitted.hasCollections)
        XCTAssertFalse(omitted.hasProgressData)
        XCTAssertFalse(omitted.hasServices)

        let omittedRoundTrip = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(omitted))
                as? [String: Any]
        )
        for key in ["collections", "progressData", "services"] {
            XCTAssertNil(
                omittedRoundTrip[key],
                "Re-encoding must not promote an omitted \(key) payload into authoritative empty state"
            )
        }

        var explicitEmpty = minimalBackupObject()
        explicitEmpty["collections"] = []
        explicitEmpty["progressData"] = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(ProgressData())
        )
        // A legacy tracker domain decodes but is never re-encoded.
        explicitEmpty["trackerState"] = ["accounts": [["accessToken": "LEGACY-SECRET"]]]
        // Legacy catalog domain decodes but is never re-encoded.
        explicitEmpty["catalogs"] = []
        explicitEmpty["recommendationCache"] = []
        explicitEmpty["experimentalICloudSyncEnabled"] = true
        explicitEmpty["services"] = []
        let capturedEmpty = try decodeBackupObject(explicitEmpty)
        XCTAssertTrue(capturedEmpty.hasCollections)
        XCTAssertTrue(capturedEmpty.hasProgressData)
        let capturedEmptyText = String(
            decoding: try JSONEncoder().encode(capturedEmpty), as: UTF8.self
        )
        XCTAssertFalse(capturedEmptyText.contains("trackerState"))
        XCTAssertFalse(capturedEmptyText.contains("\"catalogs\""))
        XCTAssertFalse(capturedEmptyText.contains("recommendationCache"))
        XCTAssertFalse(capturedEmptyText.contains("experimentalICloudSyncEnabled"))
        XCTAssertFalse(capturedEmptyText.contains("LEGACY-SECRET"))
        XCTAssertTrue(capturedEmpty.hasServices)

        var explicitNull = minimalBackupObject()
        for key in ["collections", "progressData", "services"] {
            explicitNull[key] = NSNull()
        }
        let interrupted = try decodeBackupObject(explicitNull)
        XCTAssertFalse(interrupted.hasCollections)
        XCTAssertFalse(interrupted.hasProgressData)
        XCTAssertFalse(interrupted.hasServices)
    }

    func testPartialTopLevelSettingsApplyOnlySuccessfullyDecodedKeys() throws {
        var partial = minimalBackupObject()
        partial["preferDownloadedMedia"] = false
        partial["servicesAutoModeEnabled"] = false
        partial["defaultPlaybackSpeed"] = NSNull()
        let decoded = try decodeBackupObject(partial)

        XCTAssertTrue(decoded.topLevelSettingIsAuthoritative(storageKey: "preferDownloadedMedia"))
        XCTAssertTrue(decoded.topLevelSettingIsAuthoritative(storageKey: "servicesAutoModeEnabled"))
        XCTAssertFalse(
            decoded.topLevelSettingIsAuthoritative(storageKey: "defaultPlaybackSpeed"),
            "A null setting must preserve the destination rather than applying the decoder default"
        )
        XCTAssertFalse(
            decoded.topLevelSettingIsAuthoritative(storageKey: "holdSpeedPlayer"),
            "An omitted setting must preserve the destination"
        )
        let roundTripped = try JSONDecoder().decode(
            BackupData.self,
            from: JSONEncoder().encode(decoded)
        )
        XCTAssertTrue(roundTripped.topLevelSettingIsAuthoritative(storageKey: "preferDownloadedMedia"))
        XCTAssertFalse(
            roundTripped.topLevelSettingIsAuthoritative(storageKey: "holdSpeedPlayer"),
            "Decode/re-encode must not promote an omitted setting's serialized default into restore authority"
        )

        let lenientKeys = BackupData.decodedTopLevelSettingKeys(fromJSONObject: [
            "preferDownloadedMedia": false,
            "defaultPlaybackSpeed": 1.25,
            "holdSpeedPlayer": "not-a-number",
            "playerChoice": "mpv",
            "servicesAutoModeEnabled": NSNull()
        ])
        XCTAssertTrue(lenientKeys.contains("preferDownloadedMedia"))
        XCTAssertTrue(lenientKeys.contains("defaultPlaybackSpeed"))
        XCTAssertFalse(lenientKeys.contains("holdSpeedPlayer"))
        XCTAssertFalse(lenientKeys.contains("servicesAutoModeEnabled"))
        XCTAssertTrue(
            BackupData.topLevelSettingIsAuthoritative(
                storageKey: PlaybackEngine.defaultsKey,
                decodedWireKeys: lenientKeys
            ),
            "The legacy playerChoice key must still authorize the modern playbackEngine setting"
        )
        XCTAssertFalse(BackupData.topLevelSettingIsAuthoritative(
            storageKey: "servicesAutoModeEnabled",
            decodedWireKeys: lenientKeys
        ))
    }

    func testTopLevelRatingsAuthorityRequiresRatingsAndNotesPair() throws {
        var ratingsOnly = minimalBackupObject()
        ratingsOnly["userRatings"] = ["603": 9.5]
        XCTAssertFalse(try decodeBackupObject(ratingsOnly).hasUserRatings)

        var notesOnly = minimalBackupObject()
        notesOnly["userRatingNotes"] = ["603": "private"]
        XCTAssertFalse(try decodeBackupObject(notesOnly).hasUserRatings)

        var pairedEmpty = minimalBackupObject()
        pairedEmpty["userRatings"] = [String: Double]()
        pairedEmpty["userRatingNotes"] = [String: String]()
        XCTAssertTrue(
            try decodeBackupObject(pairedEmpty).hasUserRatings,
            "An explicitly captured empty pair remains authoritative"
        )

        var interruptedPair = pairedEmpty
        interruptedPair["userRatingNotes"] = NSNull()
        XCTAssertFalse(try decodeBackupObject(interruptedPair).hasUserRatings)
    }

    func testTopLevelDomainHonorsProfileCaptureFlag() {
        XCTAssertTrue(BackupManager.topLevelDomainIsAuthoritative(
            payloadWasDecoded: true,
            profileCaptureFlag: nil
        ), "A present flagless legacy payload remains authoritative")
        XCTAssertTrue(BackupManager.topLevelDomainIsAuthoritative(
            payloadWasDecoded: true,
            profileCaptureFlag: true
        ))
        XCTAssertFalse(BackupManager.topLevelDomainIsAuthoritative(
            payloadWasDecoded: true,
            profileCaptureFlag: false
        ), "An unreadable profile snapshot must veto its top-level compatibility copy")
        XCTAssertFalse(BackupManager.topLevelDomainIsAuthoritative(
            payloadWasDecoded: false,
            profileCaptureFlag: true
        ), "A capture flag cannot authorize an omitted/null payload")
    }

    func testSearchHistoryCaptureRequiresDecodedQueries() throws {
        for object: [String: Any] in [
            ["wasCaptured": true],
            ["queries": NSNull(), "wasCaptured": true],
            ["queries": "not-an-array", "wasCaptured": true]
        ] {
            let decoded = try JSONDecoder().decode(
                BackupSearchHistory.self,
                from: JSONSerialization.data(withJSONObject: object)
            )
            XCTAssertFalse(decoded.wasCaptured)
            XCTAssertTrue(decoded.queries.isEmpty)
        }

        let explicitEmpty = try JSONDecoder().decode(
            BackupSearchHistory.self,
            from: Data(#"{"queries":[],"wasCaptured":true}"#.utf8)
        )
        XCTAssertTrue(explicitEmpty.wasCaptured)
        XCTAssertTrue(explicitEmpty.queries.isEmpty)

        let legacyEmptyArray = try JSONDecoder().decode(
            BackupSearchHistory.self,
            from: Data("[]".utf8)
        )
        XCTAssertTrue(
            legacyEmptyArray.wasCaptured,
            "A directly decoded legacy array exists even when it is empty"
        )

        let lenientEmptyArray = BackupSearchHistory(jsonValue: [String]())
        XCTAssertTrue(
            lenientEmptyArray.wasCaptured,
            "Lenient decoding must preserve explicit-empty array authority"
        )
    }

    func testSearchHistoryRejectsOversizedStorageAndBoundsQueriesUTF8Safely() throws {
        let longASCII = String(repeating: "a", count: 4_096)
        let longUnicode = String(repeating: "👨‍👩‍👧‍👦", count: 100)
        let sanitized = BackupSearchHistory.sanitizedQueries(
            [longASCII, longUnicode] + (0..<20).map { "query-\($0)" }
        )

        XCTAssertEqual(sanitized.count, BackupSearchHistory.maximumQueryCount)
        XCTAssertEqual(sanitized[0].utf8.count, BackupSearchHistory.maximumQueryUTF8Bytes)
        XCTAssertLessThanOrEqual(
            sanitized[1].utf8.count,
            BackupSearchHistory.maximumQueryUTF8Bytes
        )
        XCTAssertTrue(
            String(data: Data(sanitized[1].utf8), encoding: .utf8) != nil,
            "Bounding must stop on a Character boundary rather than split UTF-8"
        )

        let validData = try JSONEncoder().encode(["  First query  ", "SECOND"])
        XCTAssertEqual(
            BackupSearchHistory.decodedQueries(from: validData),
            ["First query", "SECOND"]
        )
        XCTAssertNil(BackupSearchHistory.decodedQueries(from: Data("not json".utf8)))
        XCTAssertNil(BackupSearchHistory.decodedQueries(
            from: Data(repeating: 0x20, count: BackupSearchHistory.maximumEncodedBytes + 1)
        ))
    }

    func testUntrustedDoubleToIntConversionRequiresFiniteExactValue() {
        XCTAssertEqual(BackupData.optionalInt(from: 30.0, defaultValue: 7), 30)
        XCTAssertEqual(BackupData.optionalInt(from: 30.5, defaultValue: 7), 7)
        XCTAssertEqual(BackupData.optionalInt(from: Double.infinity, defaultValue: 7), 7)
        XCTAssertEqual(BackupData.optionalInt(from: Double.nan, defaultValue: 7), 7)
        XCTAssertEqual(BackupData.optionalInt(from: Double.greatestFiniteMagnitude, defaultValue: 7), 7)
    }

    func testBackupNumericSettingsStayFiniteAndBoundedAcrossConstructionAndEncoding() throws {
        var untrustedWire = minimalBackupObject()
        untrustedWire["defaultPlaybackSpeed"] = 999.0
        untrustedWire["holdSpeedPlayer"] = 999.0
        untrustedWire["nextEpisodeThreshold"] = 0.01
        untrustedWire["playerDoubleTapSeekSeconds"] = 999.0
        untrustedWire["subtitleFontSize"] = 999.0
        untrustedWire["subtitleVerticalOffset"] = -999.0
        untrustedWire["autoClearCacheThresholdMB"] = Double.greatestFiniteMagnitude
        untrustedWire["highQualityThreshold"] = -100.0
        let boundedWire = try decodeBackupObject(untrustedWire)
        XCTAssertEqual(boundedWire.defaultPlaybackSpeed, 3)
        XCTAssertEqual(boundedWire.holdSpeedPlayer, 3)
        XCTAssertEqual(boundedWire.nextEpisodeThreshold, 0.5)
        XCTAssertEqual(boundedWire.playerDoubleTapSeekSeconds, 60)
        XCTAssertEqual(boundedWire.subtitleFontSize, 96)
        XCTAssertEqual(boundedWire.subtitleVerticalOffset, -24)
        XCTAssertEqual(boundedWire.autoClearCacheThresholdMB, 5_000)
        XCTAssertEqual(boundedWire.highQualityThreshold, 0)

        var backup = BackupData(
            createdDate: Date(timeIntervalSince1970: 1),
            tmdbLanguage: "en",
            enableSubtitlesByDefault: false,
            defaultSubtitleLanguage: "eng",
            playerSubtitleAppearanceEnabled: true,
            preferredAutoAudioLanguage: "eng",
            preferredAnimeAudioLanguage: "jpn",
            inAppPlayer: "mpv",
            preferDownloadedMedia: true,
            defaultPlaybackSpeed: .infinity,
            holdSpeedPlayer: .nan,
            nextEpisodeThreshold: -.infinity,
            playerDoubleTapSeekSeconds: Double.greatestFiniteMagnitude,
            subtitleStrokeWidth: .nan,
            subtitleFontSize: .infinity,
            subtitleVerticalOffset: -.infinity,
            autoClearCacheThresholdMB: .infinity,
            highQualityThreshold: .nan
        )

        XCTAssertEqual(backup.defaultPlaybackSpeed, 1)
        XCTAssertEqual(backup.holdSpeedPlayer, 2)
        XCTAssertEqual(backup.nextEpisodeThreshold, 0.9)
        XCTAssertEqual(backup.playerDoubleTapSeekSeconds, 60)
        XCTAssertEqual(backup.subtitleStrokeWidth, 1)
        XCTAssertEqual(backup.subtitleFontSize, 30)
        XCTAssertEqual(backup.subtitleVerticalOffset, -6)
        XCTAssertEqual(backup.autoClearCacheThresholdMB, 500)
        XCTAssertEqual(backup.highQualityThreshold, 0.9)

        // Public mutable fields can still be polluted after construction.
        // Encoding is the final safety boundary and must not let one setting
        // make the entire backup fail.
        backup.defaultPlaybackSpeed = .infinity
        backup.holdSpeedPlayer = .nan
        backup.nextEpisodeThreshold = -.infinity
        backup.playerDoubleTapSeekSeconds = .infinity
        backup.subtitleStrokeWidth = .infinity
        backup.subtitleFontSize = .nan
        backup.subtitleVerticalOffset = .infinity
        backup.experimentalHeroHeightScale = .infinity
        backup.autoClearCacheThresholdMB = .infinity
        backup.highQualityThreshold = .nan
        backup.servicesResultMinimumSimilarity = .infinity

        let data = try JSONEncoder().encode(backup)
        let decoded = try JSONDecoder().decode(BackupData.self, from: data)
        let finiteValues = [
            decoded.defaultPlaybackSpeed,
            decoded.holdSpeedPlayer,
            decoded.nextEpisodeThreshold,
            decoded.playerDoubleTapSeekSeconds,
            decoded.subtitleStrokeWidth,
            decoded.subtitleFontSize,
            decoded.subtitleVerticalOffset,
            decoded.experimentalHeroHeightScale,
            decoded.autoClearCacheThresholdMB,
            decoded.highQualityThreshold,
            decoded.servicesResultMinimumSimilarity
        ]
        XCTAssertTrue(finiteValues.allSatisfy(\.isFinite))
        XCTAssertEqual(decoded.defaultPlaybackSpeed, 1)
        XCTAssertEqual(decoded.autoClearCacheThresholdMB, 500)
        XCTAssertEqual(decoded.servicesResultMinimumSimilarity, 0.85)
    }

    func testLocalNotificationBackupPayloadsAreBoundedBeforeRestore() throws {
        let now = Date()
        let validReminder = LocalEpisodeNotificationReminder(
            id: "anime-1-episode-1",
            source: .anime,
            sourceMediaID: 1,
            tmdbID: 2,
            tmdbMediaType: .tv,
            title: "Episode",
            season: 1,
            episode: 1,
            airingAt: now.addingTimeInterval(86_400),
            hasKnownAiringTime: true,
            isStreamingRelease: false,
            isAnimeSpecial: false
        )
        let hostileReminder = LocalEpisodeNotificationReminder(
            id: "hostile",
            source: .anime,
            sourceMediaID: 2,
            tmdbID: nil,
            tmdbMediaType: nil,
            title: "Far future",
            season: nil,
            episode: 2,
            airingAt: Date(timeIntervalSince1970: Double.greatestFiniteMagnitude),
            hasKnownAiringTime: true,
            isStreamingRelease: false,
            isAnimeSpecial: false
        )
        let remindersData = try JSONEncoder().encode([validReminder, hostileReminder])
        let remindersJSON = try XCTUnwrap(String(data: remindersData, encoding: .utf8))

        let mutedKeys = Set((0..<600).map { "episode-\($0)" })
        let subscription = LocalMediaNotificationSubscription(
            id: "anime-2",
            source: .anime,
            tmdbID: 2,
            title: String(repeating: "T", count: 2_000),
            titleAliases: (0..<40).map {
                "Alias \($0) " + String(repeating: "A", count: 2_000)
            },
            animeMediaIDs: Set(1...600),
            animeSpecialMediaIDs: Set(601...1_200),
            knownWesternSeasonIDs: Set(1...600),
            episodeNotifications: true,
            futureSeasonNotifications: true,
            mutedEpisodeKeys: mutedKeys,
            mutedEpisodeExpirations: Dictionary(
                uniqueKeysWithValues: mutedKeys.map { ($0, now.addingTimeInterval(86_400)) }
            ),
            seasonPremieres: [
                LocalSeasonPremiere(
                    id: "future-season",
                    title: "Future",
                    seasonLabel: "Season 2",
                    premiereDate: Date(timeIntervalSince1970: Double.greatestFiniteMagnitude),
                    hasExactTime: false,
                    seasonNumber: 2,
                    sourceMediaID: 3
                )
            ],
            dateAdded: Date(timeIntervalSince1970: Double.greatestFiniteMagnitude)
        )
        let subscriptionsData = try JSONEncoder().encode([subscription])
        let subscriptionsJSON = try XCTUnwrap(String(data: subscriptionsData, encoding: .utf8))

        var object = minimalBackupObject()
        object["localNotificationEpisodeReminders"] = remindersJSON
        object["localNotificationSubscriptions"] = subscriptionsJSON
        object["localNotificationEpisodeLeadTime"] = Int.max
        object["localNotificationSeasonLeadTime"] = -1
        let decoded = try decodeBackupObject(object)

        let sanitizedRemindersJSON = try XCTUnwrap(decoded.localNotificationEpisodeReminders)
        let sanitizedReminders = try JSONDecoder().decode(
            [LocalEpisodeNotificationReminder].self,
            from: Data(sanitizedRemindersJSON.utf8)
        )
        XCTAssertEqual(sanitizedReminders.map(\.id), [validReminder.id])
        XCTAssertNil(decoded.localNotificationEpisodeLeadTime)
        XCTAssertNil(decoded.localNotificationSeasonLeadTime)

        let sanitizedSubscriptionsJSON = try XCTUnwrap(decoded.localNotificationSubscriptions)
        let sanitizedSubscriptions = try JSONDecoder().decode(
            [LocalMediaNotificationSubscription].self,
            from: Data(sanitizedSubscriptionsJSON.utf8)
        )
        let sanitizedSubscription = try XCTUnwrap(sanitizedSubscriptions.first)
        XCTAssertEqual(sanitizedSubscriptions.count, 1)
        XCTAssertLessThanOrEqual(sanitizedSubscription.title.count, 1_024)
        XCTAssertLessThanOrEqual(sanitizedSubscription.titleAliases.count, 32)
        XCTAssertLessThanOrEqual(sanitizedSubscription.animeMediaIDs.count, 512)
        XCTAssertLessThanOrEqual(sanitizedSubscription.animeSpecialMediaIDs.count, 512)
        XCTAssertLessThanOrEqual(sanitizedSubscription.knownWesternSeasonIDs.count, 512)
        XCTAssertLessThanOrEqual(sanitizedSubscription.mutedEpisodeKeys.count, 512)
        XCTAssertLessThanOrEqual(sanitizedSubscription.mutedEpisodeExpirations.count, 512)
        XCTAssertNil(sanitizedSubscription.seasonPremieres.first?.premiereDate)
        XCTAssertEqual(sanitizedSubscription.dateAdded, Date(timeIntervalSince1970: 0))

        XCTAssertEqual(BackupData.sanitizedLocalNotificationEpisodeReminders("[]"), "[]")
        XCTAssertNil(BackupData.sanitizedLocalNotificationEpisodeReminders("not-json"))
        XCTAssertNil(
            BackupData.sanitizedLocalNotificationEpisodeReminders(
                String(repeating: "x", count: 262_145)
            )
        )
        XCTAssertNil(
            BackupData.sanitizedLocalNotificationEpisodeReminders(
                try XCTUnwrap(
                    String(
                        data: JSONEncoder().encode([hostileReminder]),
                        encoding: .utf8
                    )
                )
            ),
            "A nonempty but wholly malformed reminder domain must preserve the destination, not clear it"
        )
    }

    func testNotificationTimeBucketsRejectNonFiniteAndImplausibleDates() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let valid = now.addingTimeInterval(300)
        XCTAssertEqual(
            LocalNotificationManager.notificationTimeBucket(for: valid, now: now),
            Int(valid.timeIntervalSince1970 / 300)
        )
        XCTAssertNil(
            LocalNotificationManager.notificationTimeBucket(
                for: Date(timeIntervalSince1970: .infinity),
                now: now
            )
        )
        XCTAssertNil(
            LocalNotificationManager.notificationTimeBucket(
                for: Date(timeIntervalSince1970: Double.greatestFiniteMagnitude),
                now: now
            )
        )
        XCTAssertNil(
            LocalNotificationManager.notificationTimeBucket(
                for: now.addingTimeInterval(11 * 366 * 24 * 60 * 60),
                now: now
            )
        )
    }
    func testExperimentalCloudNuvioMergeUsesIncomingSettingsForSurvivingProviders() throws {
        let manifestURL = "https://plugins.example/public/manifest.json"
        var current = nuvioState(
            manifestURL: manifestURL,
            providerKeys: ["survives", "removed"]
        )
        let survivingID = NuvioPluginSupport.scraperSourceID(
            manifestURL: manifestURL,
            providerKey: "survives"
        )
        let removedID = NuvioPluginSupport.scraperSourceID(
            manifestURL: manifestURL,
            providerKey: "removed"
        )
        current.scraperSettings = [
            survivingID: ["apiOption": .string("receiver-only")],
            removedID: ["removedOption": .bool(true)]
        ]

        var incoming = nuvioState(
            manifestURL: manifestURL,
            providerKeys: ["survives", "new-provider"],
            enabledProviderKeys: ["new-provider"],
            pluginsEnabled: false
        )
        incoming.scraperSettings = [
            survivingID: ["mustNotTravel": .string("cloud-value")]
        ]

        let plan = BackupData.nuvioRestorePlanForExperimentalCloudSync(
            incoming: incoming,
            current: current
        )

        XCTAssertFalse(plan.state.pluginsEnabled, "Cloud-safe enablement remains authoritative")
        XCTAssertFalse(try XCTUnwrap(plan.state.scrapers.first { $0.id == survivingID }).enabled)
        XCTAssertNil(plan.state.scrapers.first { $0.id == removedID })
        XCTAssertEqual(
            plan.state.scraperSettings,
            [survivingID: ["mustNotTravel": .string("cloud-value")]],
            "Bounded private-cloud settings are authoritative, and a removed provider must lose its orphaned receiver settings"
        )
        XCTAssertTrue(plan.deviceLocalSourceIDs.isEmpty)
    }

    func testExperimentalCloudNuvioMergeRoundTripsCredentialURLAndHonorsDeletion() throws {
        let concurrentlyAddedSafeURL = "https://plugins.example/concurrent/manifest.json"
        let privateURL = "https://plugins.example/private/manifest.json?token=device-secret"
        let incomingURL = "https://plugins.example/incoming/manifest.json"
        let safeLocal = nuvioState(
            manifestURL: concurrentlyAddedSafeURL,
            providerKeys: ["safe-local"]
        )
        let privateLocal = nuvioState(
            manifestURL: privateURL,
            providerKeys: ["private-local"]
        )
        var current = NuvioStoredPluginsState(
            repositories: safeLocal.repositories + privateLocal.repositories,
            scrapers: safeLocal.scrapers + privateLocal.scrapers
        )
        let safeLocalScraperID = try XCTUnwrap(safeLocal.scrapers.first?.id)
        let privateScraperID = try XCTUnwrap(privateLocal.scrapers.first?.id)
        current.scraperSettings = [
            safeLocalScraperID: ["safeConcurrent": .bool(true)],
            privateScraperID: ["token": .string("kept-only-on-this-device")]
        ]
        let incoming = nuvioState(
            manifestURL: incomingURL,
            providerKeys: ["incoming"]
        )

        let plan = BackupData.nuvioRestorePlanForExperimentalCloudSync(
            incoming: incoming,
            current: current
        )
        let resultingRepositoryIDs = Set(plan.state.repositories.map(\.id))

        XCTAssertEqual(
            resultingRepositoryIDs,
            Set([try XCTUnwrap(incoming.repositories.first?.id)])
        )
        XCTAssertNil(plan.state.scraperSettings[safeLocalScraperID])
        XCTAssertNil(plan.state.scraperSettings[privateScraperID])
        XCTAssertTrue(
            plan.deviceLocalSourceIDs.isEmpty,
            "A bounded credential-bearing repository is representable in private cloud, so an authoritative omission deletes it"
        )
    }

    func testExperimentalCloudNuvioMergeTreatsExplicitEmptyLocalStateAsEmpty() {
        var incoming = nuvioState(
            manifestURL: "https://plugins.example/new/manifest.json",
            providerKeys: ["new-provider"]
        )
        let incomingID = incoming.scrapers[0].id
        incoming.scraperSettings = [incomingID: ["secret": .string("must-redact")]]

        let plan = BackupData.nuvioRestorePlanForExperimentalCloudSync(
            incoming: incoming,
            current: NuvioStoredPluginsState()
        )

        XCTAssertEqual(
            plan.state,
            BackupData.nuvioStateForExperimentalCloudSync(incoming)
        )
        XCTAssertEqual(
            plan.state.scraperSettings,
            [incomingID: ["secret": .string("must-redact")]]
        )
        XCTAssertTrue(plan.deviceLocalSourceIDs.isEmpty)
    }

    func testExperimentalCloudLocalSourceSelectionKeepsReceiverOnlySlots() {
        let localRepositoryID = "nuvio:local-repository"
        let localProviderID = "nuvio:local-provider"
        let preserved = Set([localRepositoryID, localProviderID])

        XCTAssertEqual(
            ExperimentalCloudLocalSourceSelectionPolicy.membership(
                current: ["nuvio:old-shared", localProviderID],
                incoming: ["nuvio:new-shared"],
                preserving: preserved
            ),
            ["nuvio:new-shared", localProviderID]
        )
        XCTAssertEqual(
            ExperimentalCloudLocalSourceSelectionPolicy.order(
                current: ["nuvio:old-a", localRepositoryID, "nuvio:old-b", localProviderID],
                incoming: ["nuvio:new-a", "nuvio:new-b", "nuvio:new-c"],
                preserving: preserved
            ),
            ["nuvio:new-a", localRepositoryID, "nuvio:new-b", localProviderID, "nuvio:new-c"]
        )
    }

    func testPrivateCloudServiceAndStremioConfigurationRoundTripsExactly() throws {
        let service = BackupService(
            id: UUID(),
            url: "https://services.example/anime.json?install_token=fixture-token",
            jsonMetadata: #"{"sourceName":"Fixture","authorization":"metadata-value"}"#,
            jsScript: "const session = 'fixture-session'; const api_key = 'fixture-key';",
            isActive: true,
            sortIndex: 4
        )
        XCTAssertEqual(
            BackupData.serviceForExperimentalCloudSync(service),
            service,
            "Executable Service settings belong in the bounded private-cloud payload"
        )

        let configuredURL = "https://torrentio.example/realdebrid=fixture-token,qualityfilter=all"
        let addon = BackupStremioAddon(
            id: UUID(),
            configuredURL: configuredURL,
            manifestJSON: #"{"id":"fixture","name":"Fixture","authorization":"fixture"}"#,
            isActive: true,
            sortIndex: 7
        )
        XCTAssertEqual(
            BackupData.stremioAddonForExperimentalCloudSync(addon),
            addon,
            "The configured capability path must not be projected to a public origin"
        )

        let opaqueAIOConfiguration = String(repeating: "a", count: 122)
        let aio = BackupStremioAddon(
            id: UUID(),
            configuredURL: "https://aio.example/stremio/fixture1/00000000-0000-4000-a000-000000000001/\(opaqueAIOConfiguration)",
            manifestJSON: #"{"id":"aio","name":"AIO"}"#,
            isActive: false,
            sortIndex: 8
        )
        XCTAssertEqual(BackupData.stremioAddonForExperimentalCloudSync(aio), aio)
    }

    func testPrivateCloudSourceMergePreservesOnlyUnrepresentableLocalRows() {
        let deletedByCloud = BackupService(
            id: UUID(),
            url: "https://services.example/old.json",
            jsonMetadata: "{}",
            jsScript: "old",
            isActive: true,
            sortIndex: 0
        )
        let deviceLocal = BackupService(
            id: UUID(),
            url: "file:///private/provider.json",
            jsonMetadata: "{}",
            jsScript: "local",
            isActive: true,
            sortIndex: 1
        )
        let incoming = BackupService(
            id: UUID(),
            url: "https://services.example/new.json",
            jsonMetadata: "{}",
            jsScript: "new",
            isActive: false,
            sortIndex: 2
        )

        let services = ExperimentalCloudSourceRestorePolicy.services(
            current: [deletedByCloud, deviceLocal],
            incoming: [incoming]
        )
        XCTAssertEqual(Set(services.map(\.id)), Set([deviceLocal.id, incoming.id]))

        let deletedConfiguredAddon = BackupStremioAddon(
            id: UUID(),
            configuredURL: "https://stremio.example/config=private-fixture",
            manifestJSON: "{}",
            isActive: true,
            sortIndex: 0
        )
        let localInvalidAddon = BackupStremioAddon(
            id: UUID(),
            configuredURL: "stremio-local://unrepresentable",
            manifestJSON: "{}",
            isActive: true,
            sortIndex: 1
        )
        let addons = ExperimentalCloudSourceRestorePolicy.stremioAddons(
            current: [deletedConfiguredAddon, localInvalidAddon],
            incoming: []
        )
        XCTAssertEqual(addons, [localInvalidAddon])
    }

    func testPrivateCloudSourceProjectionRejectsUnboundedPayloads() {
        let valid = BackupService(
            id: UUID(),
            url: "https://services.example/valid.json",
            jsonMetadata: "{}",
            jsScript: "valid",
            isActive: true,
            sortIndex: 0
        )
        let oversized = BackupService(
            id: UUID(),
            url: "https://services.example/large.json",
            jsonMetadata: "{}",
            jsScript: String(repeating: "x", count: 512 * 1_024 + 1),
            isActive: true,
            sortIndex: 0
        )
        XCTAssertNil(BackupData.serviceForExperimentalCloudSync(oversized))
        XCTAssertNil(
            BackupData.servicesForExperimentalCloudSync([valid, oversized]),
            "One rejected present row must omit the complete source family"
        )

        let validAddon = BackupStremioAddon(
            id: UUID(),
            configuredURL: "https://addons.example/configured/valid",
            manifestJSON: "{}",
            isActive: true,
            sortIndex: 0
        )
        let rejectedAddon = BackupStremioAddon(
            id: UUID(),
            configuredURL: "device-local://unrepresentable",
            manifestJSON: "{}",
            isActive: true,
            sortIndex: 1
        )
        XCTAssertNil(
            BackupData.stremioAddonsForExperimentalCloudSync([
                validAddon,
                rejectedAddon
            ])
        )
    }

    func testMangayomiBackupAbsenceAndMissingAuthorityPreserveExistingData() throws {
        let suite = "MangayomiBackupTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previousState = Data("retained-unreadable-state".utf8)
        let previousPreferences = Data("retained-unreadable-preferences".utf8)
        defaults.set(previousState, forKey: BackupMangayomiMediaState.stateKey)
        defaults.set(previousPreferences, forKey: BackupMangayomiMediaState.preferencesKey)

        XCTAssertNil(try decodeBackupObject(minimalBackupObject()).mangayomiMediaState)
        let object: [String: Any] = [
            "stateData": try JSONEncoder().encode(MangayomiMediaState()).base64EncodedString(),
            "preferencesData": Data("{}".utf8).base64EncodedString()
        ]
        let payload = try JSONDecoder().decode(
            BackupMangayomiMediaState.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        XCTAssertFalse(payload.stateWasCaptured)
        XCTAssertFalse(payload.preferencesWereCaptured)
        try payload.restore(metadataStore: defaults, preferenceStore: defaults)
        XCTAssertEqual(defaults.data(forKey: BackupMangayomiMediaState.stateKey), previousState)
        XCTAssertEqual(defaults.data(forKey: BackupMangayomiMediaState.preferencesKey), previousPreferences)
    }

    func testMangayomiInventoryValidatesRepositoryOwnershipAndPreservesDigest() throws {
        let repository = "https://sources.example/anime_index.json"
        let row: [String: Any] = [
            "itemType": 1, "id": 42, "name": "Fixture",
            "baseUrl": "https://provider.example/",
            "sourceCodeUrl": "https://sources.example/fixture.js",
            "sourceCodeLanguage": 1, "version": 12
        ]
        var source = try XCTUnwrap(MangayomiMediaRepositoryParser.parse(
            JSONSerialization.data(withJSONObject: [row]), repositoryURL: repository
        ).first)
        XCTAssertEqual(source.version, "12")
        source.scriptDigest = String(repeating: "a", count: 64)
        let state = MangayomiMediaState(
            repositories: [.init(url: repository, sources: [source])], installed: [source]
        )
        let data = try JSONEncoder().encode(state)
        XCTAssertEqual(try MangayomiMediaState.decode(data).installed.first?.scriptDigest, source.scriptDigest)
        var wrongOwner = state
        wrongOwner.repositories = [.init(url: "https://other.example/anime_index.json", sources: [source])]
        XCTAssertThrowsError(try MangayomiMediaState.decode(JSONEncoder().encode(wrongOwner)))
        var duplicate = state
        duplicate.repositories = [.init(url: repository, sources: [source, source])]
        XCTAssertThrowsError(try MangayomiMediaState.decode(JSONEncoder().encode(duplicate)))
        for (key, value): (String, Any) in [
            ("itemType", 1.5), ("itemType", true), ("id", 42.5),
            ("id", true), ("sourceCodeLanguage", 1.5), ("sourceCodeLanguage", false)
        ] {
            var invalid = row
            invalid[key] = value
            XCTAssertThrowsError(try MangayomiMediaRepositoryParser.parse(
                JSONSerialization.data(withJSONObject: [invalid]), repositoryURL: repository
            ))
        }
    }

    func testMangayomiRepositoryURLsRejectPrivateAndCredentialTargetsBeforeDispatch() {
        for url in [
            "https://localhost/index.json", "https://127.0.0.1/index.json",
            "http://[::1]/index.json", "http://192.168.1.1/index.json",
            "https://user:password@sources.example/index.json", "file:///tmp/index.json"
        ] {
            XCTAssertNil(MangayomiMediaRepositoryParser.validURL(url), url)
        }
        XCTAssertNotNil(MangayomiMediaRepositoryParser.validURL("https://sources.example/index.json"))
    }

    func testMangayomiBackupUnreadableCaptureHasNoDeletionAuthority() throws {
        let suite = "MangayomiBackupTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not-json".utf8), forKey: BackupMangayomiMediaState.stateKey)
        defaults.set("wrong-type", forKey: BackupMangayomiMediaState.preferencesKey)

        let payload = BackupMangayomiMediaState.capture(metadataStore: defaults, preferenceStore: defaults)
        XCTAssertFalse(payload.stateWasCaptured)
        XCTAssertFalse(payload.preferencesWereCaptured)
        XCTAssertNil(payload.stateData)
        XCTAssertNil(payload.preferencesData)
        try payload.restore(metadataStore: defaults, preferenceStore: defaults)
        XCTAssertEqual(defaults.data(forKey: BackupMangayomiMediaState.stateKey), Data("not-json".utf8))
        XCTAssertEqual(defaults.string(forKey: BackupMangayomiMediaState.preferencesKey), "wrong-type")
    }

    func testMangayomiBackupCompleteEmptyRestoresOnlyExplicitDestination() throws {
        let sourceSuite = "MangayomiBackupTests.\(UUID().uuidString)"
        let destinationSuite = "MangayomiBackupTests.\(UUID().uuidString)"
        let otherSuite = "MangayomiBackupTests.\(UUID().uuidString)"
        let source = try XCTUnwrap(UserDefaults(suiteName: sourceSuite))
        let destination = try XCTUnwrap(UserDefaults(suiteName: destinationSuite))
        let other = try XCTUnwrap(UserDefaults(suiteName: otherSuite))
        defer {
            source.removePersistentDomain(forName: sourceSuite)
            destination.removePersistentDomain(forName: destinationSuite)
            other.removePersistentDomain(forName: otherSuite)
        }
        let previous = Data("preserve-other-owner".utf8)
        destination.set(previous, forKey: BackupMangayomiMediaState.stateKey)
        destination.set(previous, forKey: BackupMangayomiMediaState.preferencesKey)
        other.set(previous, forKey: BackupMangayomiMediaState.stateKey)
        other.set(previous, forKey: BackupMangayomiMediaState.preferencesKey)
        let payload = BackupMangayomiMediaState.capture(metadataStore: source, preferenceStore: source)
        XCTAssertTrue(payload.stateWasCaptured)
        XCTAssertTrue(payload.preferencesWereCaptured)
        try payload.restore(metadataStore: destination, preferenceStore: destination)
        let restored = try MangayomiMediaState.decode(XCTUnwrap(destination.data(forKey: BackupMangayomiMediaState.stateKey)))
        XCTAssertTrue(restored.installed.isEmpty)
        XCTAssertTrue(restored.repositories.isEmpty)
        XCTAssertEqual(destination.data(forKey: BackupMangayomiMediaState.preferencesKey), Data("{}".utf8))
        XCTAssertEqual(other.data(forKey: BackupMangayomiMediaState.stateKey), previous)
        XCTAssertEqual(other.data(forKey: BackupMangayomiMediaState.preferencesKey), previous)
    }

    func testMangayomiBackupValidatesAllCapturedDomainsBeforeMutation() throws {
        let suite = "MangayomiBackupTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let previous = Data("retained-local-configuration".utf8)
        defaults.set(previous, forKey: BackupMangayomiMediaState.stateKey)
        defaults.set(previous, forKey: BackupMangayomiMediaState.preferencesKey)
        let payload = BackupMangayomiMediaState(
            stateData: try JSONEncoder().encode(MangayomiMediaState()),
            stateWasCaptured: true,
            preferencesData: Data("invalid".utf8),
            preferencesWereCaptured: true
        )
        XCTAssertThrowsError(try payload.restore(metadataStore: defaults, preferenceStore: defaults))
        XCTAssertEqual(defaults.data(forKey: BackupMangayomiMediaState.stateKey), previous)
        XCTAssertEqual(defaults.data(forKey: BackupMangayomiMediaState.preferencesKey), previous)
    }

    func testMangayomiPreferencesBoundAndNormalizeWithoutDroppingSecrets() throws {
        let id = try XCTUnwrap(UUID(uuidString: "AABBCCDD-1122-3344-5566-778899001122"))
        let object: [String: [String: Any]] = [id.uuidString.lowercased(): [
            "token": "private-preference-fixture",
            "enabled": true,
            "index": 2,
            "choices": ["one", "two"]
        ]]
        let data = try MangayomiMediaPreferencePolicy.validatedData(JSONSerialization.data(withJSONObject: object))
        let restored = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: [String: Any]])
        XCTAssertEqual(restored[id.uuidString]?["token"] as? String, "private-preference-fixture")
        XCTAssertEqual(restored[id.uuidString]?["choices"] as? [String], ["one", "two"])
        for invalid: [String: Any] in [
            ["value": NSNull()],
            ["value": ["nested": "dictionary"]],
            ["value": Array(repeating: "item", count: 129)],
            ["value": String(repeating: "x", count: 8_193)],
            [String(repeating: "k", count: 257): true]
        ] {
            XCTAssertThrowsError(try MangayomiMediaPreferencePolicy.validatedData(
                JSONSerialization.data(withJSONObject: [id.uuidString: invalid])
            ))
        }
        XCTAssertThrowsError(try MangayomiMediaPreferencePolicy.validatedData(
            JSONSerialization.data(withJSONObject: [id.uuidString: [:], id.uuidString.lowercased(): [:]])
        ))
        XCTAssertThrowsError(try MangayomiMediaPreferencePolicy.validatedData(
            Data(repeating: 32, count: MangayomiMediaPreferencePolicy.maximumBytes + 1)
        ))
    }

    func testMangayomiManualBackupRoundTripAndCloudExclusion() throws {
        var backup = try decodeBackupObject(minimalBackupObject())
        let payload = BackupMangayomiMediaState(
            stateData: try JSONEncoder().encode(MangayomiMediaState()),
            stateWasCaptured: true,
            preferencesData: Data("{}".utf8),
            preferencesWereCaptured: true
        )
        backup.mangayomiMediaState = payload
        var profile = profileSnapshot(id: UUID(), name: "Fixture")
        profile.mangayomiMediaState = payload
        let raw = try PropertyListSerialization.data(fromPropertyList: Data("private-config".utf8), format: .binary, options: 0)
        profile.settings[BackupMangayomiMediaState.preferencesKey] = raw
        profile.servicesSettings[BackupMangayomiMediaState.stateKey] = raw
        backup.profiles = [profile]
        backup.servicesSettings = [BackupMangayomiMediaState.stateKey: raw]

        let decoded = try JSONDecoder().decode(BackupData.self, from: JSONEncoder().encode(backup))
        XCTAssertEqual(decoded.mangayomiMediaState, payload)
        XCTAssertEqual(decoded.profiles?.first?.mangayomiMediaState, payload)
        let cloud = decoded.redactedForExperimentalCloudSync()
        XCTAssertNil(cloud.mangayomiMediaState)
        XCTAssertNil(cloud.profiles?.first?.mangayomiMediaState)
        XCTAssertNil(cloud.servicesSettings?[BackupMangayomiMediaState.stateKey])
        XCTAssertNil(cloud.profiles?.first?.servicesSettings[BackupMangayomiMediaState.stateKey])
        XCTAssertNil(cloud.profiles?.first?.settings[BackupMangayomiMediaState.preferencesKey])
        XCTAssertFalse(BackupManager.carriesProfileScopedSetting(BackupMangayomiMediaState.preferencesKey))
        XCTAssertTrue(BackupManager.missingAuthoritativeServicesSettingKeys(
            current: [BackupMangayomiMediaState.stateKey], incoming: [], capturedCompletely: true
        ).isEmpty)
    }

    func testMangayomiAccountBoundaryRetainsDeviceLocalConfigurationAcrossProfileABA() throws {
        let profileA = UUID()
        let profileB = UUID()
        let storeA = ProfileSettingsStore.shared.store(for: profileA)
        let storeB = ProfileSettingsStore.shared.store(for: profileB)
        defer {
            ProfileSettingsStore.shared.discardStore(forProfile: profileA)
            ProfileSettingsStore.shared.discardStore(forProfile: profileB)
        }
        let unreadableA = Data("unreadable-preserved-owner-A".utf8)
        let preferencesA = Data("preferences-owner-A".utf8)
        storeA.set(unreadableA, forKey: BackupMangayomiMediaState.stateKey)
        storeA.set(preferencesA, forKey: BackupMangayomiMediaState.preferencesKey)
        storeA.set("account-A", forKey: "preferredAnimeAudioLanguage")
        storeA.set("account-A", forKey: "nuvioPluginsState.v2")
        ProfileSettingsStore.shared.discardStore(
            forProfile: profileA,
            preservingKeys: ProfileSettingsStore.deviceLocalSourceConfigurationKeys
        )
        XCTAssertNil(storeB.object(forKey: BackupMangayomiMediaState.stateKey))
        storeB.set(Data("owner-B".utf8), forKey: BackupMangayomiMediaState.stateKey)
        ProfileSettingsStore.shared.discardStore(
            forProfile: profileB,
            preservingKeys: ProfileSettingsStore.deviceLocalSourceConfigurationKeys
        )
        let restoredA = ProfileSettingsStore.shared.store(for: profileA)
        XCTAssertEqual(restoredA.data(forKey: BackupMangayomiMediaState.stateKey), unreadableA)
        XCTAssertEqual(restoredA.data(forKey: BackupMangayomiMediaState.preferencesKey), preferencesA)
        XCTAssertNil(restoredA.object(forKey: "preferredAnimeAudioLanguage"))
        XCTAssertNil(restoredA.object(forKey: "nuvioPluginsState.v2"))
        ProfileSettingsStore.shared.discardStore(forProfile: profileA)
        XCTAssertNil(ProfileSettingsStore.shared.store(for: profileA).object(forKey: BackupMangayomiMediaState.stateKey))
    }

    func testMangayomiLocalSelectionOverlayRetainsExclusionPriorityAndRules() throws {
        let suite = "MangayomiBackupTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = try mangayomiInventoryFixture()
        defaults.set(fixture.data, forKey: BackupMangayomiMediaState.stateKey)
        defaults.set(["service:old"], forKey: "servicesAutoModeSourceIds")
        defaults.set(["service:old", fixture.sourceID, "service:other"], forKey: "servicesAutoModeSourceOrderIds")
        defaults.set([fixture.sourceID], forKey: "servicesExtraRulesSourceIds")
        let snapshot = MangayomiMediaLocalSelectionSnapshot(store: defaults)
        defaults.set(["service:new", fixture.sourceID], forKey: "servicesAutoModeSourceIds")
        defaults.set(["service:new", "service:newer"], forKey: "servicesAutoModeSourceOrderIds")
        defaults.set(["service:new"], forKey: "servicesExtraRulesSourceIds")
        snapshot.restore()
        XCTAssertEqual(defaults.stringArray(forKey: "servicesAutoModeSourceIds"), ["service:new"])
        XCTAssertEqual(defaults.stringArray(forKey: "servicesAutoModeSourceOrderIds"), ["service:new", fixture.sourceID, "service:newer"])
        XCTAssertEqual(defaults.stringArray(forKey: "servicesExtraRulesSourceIds"), ["service:new", fixture.sourceID])
        XCTAssertEqual(snapshot.cloudValue(["service:new", fixture.sourceID], forKey: "servicesAutoModeSourceIds") as? [String], ["service:new"])
        defaults.removeObject(forKey: "servicesExtraRulesSourceIds")
        snapshot.restore()
        XCTAssertNil(defaults.object(forKey: "servicesExtraRulesSourceIds"))
        XCTAssertNil(snapshot.cloudValue(
            [fixture.sourceID], forKey: "servicesAutoModeSourceIds", preservesAbsentSelection: true
        ))
        XCTAssertNil(snapshot.cloudValue(
            [fixture.sourceID], forKey: "servicesAutoModeSourceOrderIds", preservesAbsentSelection: true
        ))
        XCTAssertEqual(snapshot.cloudValue(
            [fixture.sourceID], forKey: "servicesExtraRulesSourceIds", preservesAbsentSelection: true
        ) as? [String], [])
    }

    func testMangayomiUnknownInventoryPreservesSelectionWithoutCloudDeletionAuthority() throws {
        let suite = "MangayomiBackupTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("wrong-type", forKey: BackupMangayomiMediaState.stateKey)
        defaults.set(["service:retained"], forKey: "servicesAutoModeSourceIds")
        let snapshot = MangayomiMediaLocalSelectionSnapshot(store: defaults)
        XCTAssertNil(snapshot.sourceIDs)
        XCTAssertNil(snapshot.cloudValue(["service:retained"], forKey: "servicesAutoModeSourceIds"))
        defaults.removeObject(forKey: "servicesAutoModeSourceIds")
        defaults.set(["service:incoming"], forKey: "servicesExtraRulesSourceIds")
        snapshot.restore()
        XCTAssertEqual(defaults.stringArray(forKey: "servicesAutoModeSourceIds"), ["service:retained"])
        XCTAssertNil(defaults.object(forKey: "servicesExtraRulesSourceIds"))
    }

    func testMangayomiCloudSnapshotProjectionExcludesLocalIDsFromEverySettingsCopy() throws {
        let suite = "MangayomiBackupTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = try mangayomiInventoryFixture()
        defaults.set(fixture.data, forKey: BackupMangayomiMediaState.stateKey)
        var backup = try decodeBackupObject(minimalBackupObject())
        let identifiers = ["service:shared", fixture.sourceID]
        backup.servicesAutoModeSourceIds = identifiers
        backup.servicesAutoModeSourceOrderIds = identifiers
        backup.servicesExtraRulesSourceIds = identifiers
        let encoded = try PropertyListSerialization.data(fromPropertyList: identifiers, format: .binary, options: 0)
        backup.servicesSettings = Dictionary(uniqueKeysWithValues: MangayomiMediaLocalSelectionSnapshot.keys.map { ($0, encoded) })
        backup.mediaStateSettings = backup.servicesSettings
        let original = backup
        backup.excludeDeviceLocalMangayomiSelections(using: .init(store: defaults))
        XCTAssertEqual(original.servicesAutoModeSourceIds, identifiers)
        XCTAssertEqual(backup.servicesAutoModeSourceIds, ["service:shared"])
        XCTAssertEqual(backup.servicesAutoModeSourceOrderIds, ["service:shared"])
        XCTAssertEqual(backup.servicesExtraRulesSourceIds, ["service:shared"])
        for settings in [backup.servicesSettings, backup.mediaStateSettings] {
            for key in MangayomiMediaLocalSelectionSnapshot.keys {
                let data = try XCTUnwrap(settings?[key])
                XCTAssertEqual(try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String], ["service:shared"])
            }
        }
    }

    func testMangayomiReadableAccountDiscardPreservesOnlyItsOwnSelectionIDs() throws {
        let owner = UUID()
        let defaults = ProfileSettingsStore.shared.store(for: owner)
        defer { ProfileSettingsStore.shared.discardStore(forProfile: owner) }
        let fixture = try mangayomiInventoryFixture()
        defaults.set(fixture.data, forKey: BackupMangayomiMediaState.stateKey)
        defaults.set([fixture.sourceID, "service:account-only"], forKey: "servicesAutoModeSourceIds")
        defaults.set(["service:account-only", fixture.sourceID], forKey: "servicesAutoModeSourceOrderIds")
        ProfileSettingsStore.shared.discardStore(
            forProfile: owner,
            preservingKeys: ProfileSettingsStore.deviceLocalSourceConfigurationKeys
        )
        let restored = ProfileSettingsStore.shared.store(for: owner)
        XCTAssertEqual(restored.stringArray(forKey: "servicesAutoModeSourceIds"), [fixture.sourceID])
        XCTAssertEqual(restored.stringArray(forKey: "servicesAutoModeSourceOrderIds"), [fixture.sourceID])
        XCTAssertNil(restored.object(forKey: "servicesExtraRulesSourceIds"))
    }

    func testNuvioMediaStateCaptureDistinguishesAbsentFromUnreadable() throws {
        let absent = try XCTUnwrap(
            BackupData.nuvioMetadataForMediaState(persistedValue: nil)
        )
        let empty = try JSONDecoder().decode(NuvioStoredPluginsState.self, from: absent)
        XCTAssertTrue(empty.repositories.isEmpty)
        XCTAssertTrue(empty.scrapers.isEmpty)
        XCTAssertNil(
            BackupData.nuvioMetadataForMediaState(
                persistedValue: Data("not-json".utf8)
            )
        )
        XCTAssertNil(
            BackupData.nuvioMetadataForMediaState(
                persistedValue: Data(
                    repeating: 0,
                    count: NuvioPluginStore.Bounds.persistedStateBytes + 1
                )
            )
        )
        XCTAssertNil(
            BackupData.nuvioMetadataForMediaState(persistedValue: "wrong-type")
        )
    }

    func testServicesSettingsCompletenessCreatesOnlyEligibleTombstones() {
        let current: Set<String> = [
            "autoUpdateServicesEnabled",
            "nuvioPluginsState.v2",
            "tmdbLanguage"
        ]
        XCTAssertEqual(
            BackupManager.missingAuthoritativeServicesSettingKeys(
                current: current,
                incoming: [],
                capturedCompletely: true
            ),
            ["autoUpdateServicesEnabled"]
        )
        XCTAssertTrue(
            BackupManager.missingAuthoritativeServicesSettingKeys(
                current: current,
                incoming: [],
                capturedCompletely: false
            ).isEmpty
        )
    }

    func testNuvioRestoreAutoModeCandidatesAreRunnableProvidersNeverRepositoryIDs() throws {
        let manifestURL = "https://plugins.example/auto-mode/manifest.json"
        let state = nuvioState(
            manifestURL: manifestURL,
            providerKeys: ["enabled", "disabled"],
            enabledProviderKeys: ["enabled"]
        )
        let enabledID = NuvioPluginSupport.scraperSourceID(
            manifestURL: manifestURL,
            providerKey: "enabled"
        )

        XCTAssertEqual(state.runnableScraperSourceIDs, [enabledID])
        XCTAssertFalse(
            state.runnableScraperSourceIDs.contains(try XCTUnwrap(state.repositories.first?.id))
        )
    }

    func testNuvioCodeReadinessReportsPartialAndEmptyRepositoryRepairs() throws {
        let first = nuvioState(
            manifestURL: "https://plugins.example/partial/manifest.json",
            providerKeys: ["ready", "pending"]
        )
        let empty = nuvioState(
            manifestURL: "https://plugins.example/empty/manifest.json",
            providerKeys: []
        )
        let state = NuvioStoredPluginsState(
            repositories: first.repositories + empty.repositories,
            scrapers: first.scrapers
        )
        let readyID = try XCTUnwrap(first.scrapers.first { $0.providerKey == "ready" }?.id)
        let pendingID = try XCTUnwrap(first.scrapers.first { $0.providerKey == "pending" }?.id)
        let firstRepositoryID = try XCTUnwrap(first.repositories.first?.id)
        let emptyRepositoryID = try XCTUnwrap(empty.repositories.first?.id)

        let readiness = state.codeReadiness { _, codeFileName in
            codeFileName == "ready-fixture.js"
        }

        XCTAssertEqual(readiness.readyProviderCount, 1)
        XCTAssertEqual(readiness.pendingProviderIDs, [pendingID])
        XCTAssertEqual(readiness.pendingProviderCountByRepository, [firstRepositoryID: 1])
        XCTAssertEqual(
            readiness.pendingRepositoryIDs,
            [firstRepositoryID, emptyRepositoryID]
        )
        XCTAssertTrue(readiness.retryPending)
        XCTAssertFalse(readiness.isComplete)
        XCTAssertNotEqual(readyID, pendingID)
    }

    func testLegacyNuvioSharedPayloadMigratesMetadataToContentAddressedCodeBeforeRestore() throws {
        let manifestURL = "https://plugins.example/legacy/manifest.json"
        let code = "function getStreams() { return []; }"
        let state = nuvioState(
            manifestURL: manifestURL,
            providerKeys: ["legacy"],
            codeFileNameForProvider: { _, scraperID in
                NuvioPluginSupport.codeFileName(forScraperID: scraperID)
            }
        )
        let repositoryID = try XCTUnwrap(state.repositories.first?.id)
        let scraperID = try XCTUnwrap(state.scrapers.first?.id)
        let legacyFileName = try XCTUnwrap(state.scrapers.first?.codeFileName)
        let contentAddressedFileName = NuvioPluginStore.codeFileName(
            forScraperID: scraperID,
            code: code
        )
        var backup = try decodeBackupObject(minimalBackupObject())
        backup.nuvioPlugins = state
        var profile = profileSnapshot(id: UUID(), name: "Legacy Nuvio")
        profile.nuvioPlugins = state
        backup.profiles = [profile]
        backup.nuvioSharedPayloads = [
            BackupNuvioSharedPayload(
                repositoryID: repositoryID,
                scraperID: scraperID,
                codeFileName: legacyFileName,
                code: code
            )
        ]
        var writes: [(String, String, String)] = []

        let migration = BackupManager.migratingNuvioSharedPayloadsForRestore(backup) {
            writtenCode, writtenRepositoryID, writtenScraperID in
            writes.append((writtenCode, writtenRepositoryID, writtenScraperID))
            return contentAddressedFileName
        }

        XCTAssertNotEqual(legacyFileName, contentAddressedFileName)
        XCTAssertEqual(migration.migratedPayloadCount, 1)
        XCTAssertEqual(migration.refusedPayloadCount, 0)
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.0, code)
        XCTAssertEqual(writes.first?.1, repositoryID)
        XCTAssertEqual(writes.first?.2, scraperID)
        XCTAssertEqual(
            migration.backup.nuvioPlugins?.scrapers.first?.codeFileName,
            contentAddressedFileName
        )
        XCTAssertEqual(
            migration.backup.profiles?.first?.nuvioPlugins?.scrapers.first?.codeFileName,
            contentAddressedFileName
        )
        XCTAssertEqual(
            migration.backup.nuvioSharedPayloads?.first?.codeFileName,
            contentAddressedFileName
        )
        let topLevelReadiness = try XCTUnwrap(migration.backup.nuvioPlugins).codeReadiness {
            restoredRepositoryID, restoredCodeFileName in
            restoredRepositoryID == repositoryID
                && restoredCodeFileName == contentAddressedFileName
        }
        XCTAssertEqual(topLevelReadiness.readyProviderCount, 1)
        XCTAssertTrue(topLevelReadiness.pendingProviderIDs.isEmpty)
    }
    func testBackupDataRoundTripsProfilesAndServicesSettings() throws {

        let seed = """
        {"version":"2.0","createdDate":0,"tmdbLanguage":"en-US","selectedAppearance":"system",
         "enableSubtitlesByDefault":false,"defaultSubtitleLanguage":"eng",
         "playerSubtitleAppearanceEnabled":true,"preferredAutoAudioLanguage":"eng",
         "preferredAnimeAudioLanguage":"jpn","inAppPlayer":"none","preferDownloadedMedia":true,
        """
        let seedDecoder = JSONDecoder()
        seedDecoder.dateDecodingStrategy = .secondsSince1970
        var backup = try seedDecoder.decode(BackupData.self, from: Data(seed.utf8))
        let profileID = UUID()
        var snapshot = BackupProfileSnapshot(
            id: profileID,
            name: "Second",
            avatarSymbol: "person",
            avatarColorHex: "#123456",
            avatarPhotoData: nil,
            isKidsProfile: false,
            createdAt: Date(timeIntervalSince1970: 1)
        )
        snapshot.userRatings = ["550": 8.0]
        snapshot.searchHistory = BackupSearchHistory(queries: ["fight club"])
        snapshot.servicesSettings = [
            "servicesAutoModeEnabled": try PropertyListSerialization.data(
                fromPropertyList: true, format: .binary, options: 0
            )
        ]
        backup.profiles = [snapshot]
        backup.activeProfileID = profileID
        backup.servicesSettings = [
            "contentBlockingBlockAddonCatalogs": try PropertyListSerialization.data(
                fromPropertyList: true, format: .binary, options: 0
            )
        ]
        backup.sharesServices = false

        let encoded = try JSONEncoder().encode(backup)
        let decoded = try JSONDecoder().decode(BackupData.self, from: encoded)

        XCTAssertEqual(decoded.profiles?.count, 1, "The profile roster must survive encoding")
        XCTAssertEqual(decoded.activeProfileID, profileID)
        XCTAssertEqual(decoded.profiles?.first?.userRatings["550"], 8.0)
        XCTAssertEqual(
            decoded.profiles?.first?.searchHistory.queries,
            ["fight club"],
            "Search history is captured per profile; restoring an empty one would erase it"
        )
        XCTAssertNotNil(
            decoded.profiles?.first?.servicesSettings["servicesAutoModeEnabled"],
            "A profile's own services settings must survive when Share Services is off"
        )
        XCTAssertNotNil(
            decoded.servicesSettings?["contentBlockingBlockAddonCatalogs"],
            "Content Blocking is services-scoped and was previously in no backup field at all"
        )
        XCTAssertEqual(
            decoded.sharesServices,
            false,
            "The Share Services mode decides which store every source write resolves to, so it has to travel with the sources"
        )
    }

    func testBackupWithoutSharesServicesDecodesAsNilRatherThanFalse() throws {
        let legacy = """
        {"version":"1.0","createdDate":0,"tmdbLanguage":"en-US","selectedAppearance":"system",
         "enableSubtitlesByDefault":false,"defaultSubtitleLanguage":"eng",
         "playerSubtitleAppearanceEnabled":true,"preferredAutoAudioLanguage":"eng",
         "preferredAnimeAudioLanguage":"jpn","inAppPlayer":"none","preferDownloadedMedia":true,
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(BackupData.self, from: Data(legacy.utf8))

        XCTAssertNil(decoded.sharesServices)
    }

    func testLegacyTrackerCredentialsAreIgnoredAndNeverReEncoded() throws {
        var object = minimalBackupObject()
        object["trackerState"] = [
            "accounts": [[
                "service": "anilist",
                "username": "fixture-user",
                "accessToken": "PRIVATE-CLOUD-ACCESS-FIXTURE",
                "refreshToken": "PRIVATE-CLOUD-REFRESH-FIXTURE",
                "userId": "fixture-id",
                "isConnected": true
            ]],
            "syncEnabled": true
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(BackupData.self, from: data)
        let cloudData = try JSONEncoder().encode(decoded.redactedForExperimentalCloudSync())
        let text = String(decoding: cloudData, as: UTF8.self)

        XCTAssertFalse(text.contains("PRIVATE-CLOUD-ACCESS-FIXTURE"))
        XCTAssertFalse(text.contains("PRIVATE-CLOUD-REFRESH-FIXTURE"))
        XCTAssertFalse(text.contains("trackerState"))
    }

    func testCompleteEmptyPrivateCloudConfigurationCarriesDeletionAuthority() throws {
        let snapshot = try completePrivateCloudBackup()
            .redactedForExperimentalCloudSync(stripSkyStreamArchives: true)

        XCTAssertTrue(snapshot.privateCloudConfigurationWasCapturedCompletely)
        XCTAssertEqual(snapshot.nuvioPlugins?.repositories, [])
        XCTAssertEqual(snapshot.skyStream?.repositories, [])
    }

    func testIncompletePrivateCloudDomainsCannotAuthorizeWholeSnapshotReplacement() throws {
        let complete = try completePrivateCloudBackup()
            .redactedForExperimentalCloudSync(stripSkyStreamArchives: true)
        XCTAssertTrue(complete.privateCloudConfigurationWasCapturedCompletely)

        var missingNuvio = complete
        missingNuvio.nuvioPlugins = nil
        XCTAssertFalse(missingNuvio.privateCloudConfigurationWasCapturedCompletely)

        let missingProfileNuvio = changingFirstProfile(in: complete) {
            $0.nuvioPlugins = nil
        }
        XCTAssertFalse(missingProfileNuvio.privateCloudConfigurationWasCapturedCompletely)

        var missingSky = complete
        missingSky.skyStream = nil
        XCTAssertFalse(missingSky.privateCloudConfigurationWasCapturedCompletely)

        let missingProfileSky = changingFirstProfile(in: complete) {
            $0.skyStream = nil
        }
        XCTAssertFalse(missingProfileSky.privateCloudConfigurationWasCapturedCompletely)

        var missingStremio = complete
        missingStremio.stremioAddons = nil
        XCTAssertFalse(missingStremio.privateCloudConfigurationWasCapturedCompletely)

        let missingProfileServices = changingFirstProfile(in: complete) {
            $0.services = nil
        }
        XCTAssertFalse(missingProfileServices.privateCloudConfigurationWasCapturedCompletely)

        var incompleteSettings = complete
        incompleteSettings.servicesSettingsWereCaptured = false
        XCTAssertFalse(incompleteSettings.privateCloudConfigurationWasCapturedCompletely)

        let incompleteProfileSettings = changingFirstProfile(in: complete) {
            $0.servicesSettingsWereCaptured = false
        }
        XCTAssertFalse(incompleteProfileSettings.privateCloudConfigurationWasCapturedCompletely)
    }

    func testLegacyAccountBoundaryContextIgnoresRemovedTrackerProfiles() throws {
        let outgoing = UUID()
        let data = try JSONSerialization.data(withJSONObject: [
            "providerRawValue": "fixture",
            "generation": 3,
            "pendingIdentity": "incoming-account",
            "outgoingProfileIDs": [outgoing.uuidString],
            "restoredTrackerProfileIDs": [ProfileManager.defaultProfileID.uuidString]
        ])

        let decoded = try JSONDecoder().decode(
            ExperimentalCloudRestoreBoundaryContext.self,
            from: data
        )

        XCTAssertEqual(decoded.outgoingProfileIDs, [outgoing])

        let enriched = ExperimentalCloudRestoreBoundaryContext(
            providerRawValue: "fixture",
            generation: 4,
            pendingIdentity: "incoming-account",
            outgoingProfileIDs: [outgoing]
        )
        let enrichedData = try JSONEncoder().encode(enriched)
        XCTAssertFalse(
            String(decoding: enrichedData, as: UTF8.self)
                .contains("restoredTrackerProfileIDs")
        )
        XCTAssertEqual(
            try JSONDecoder().decode(
                ExperimentalCloudRestoreBoundaryContext.self,
                from: enrichedData
            ),
            enriched
        )
    }

    func testAuthoritativeRosterInvariantRejectsUnsafeDecodedRosters() {
        let adult = Profile(name: "Adult")
        XCTAssertTrue(ProfileManager.isValidAuthoritativeRoster([adult]))

        XCTAssertFalse(ProfileManager.isValidAuthoritativeRoster([]))
        XCTAssertFalse(ProfileManager.isValidAuthoritativeRoster([adult, adult]))
        XCTAssertFalse(ProfileManager.isValidAuthoritativeRoster([
            Profile(id: UUID(), name: "   ")
        ]))
        XCTAssertFalse(ProfileManager.isValidAuthoritativeRoster([
            Profile(id: UUID(), name: "Kid", isKidsProfile: true)
        ]))
        XCTAssertFalse(ProfileManager.isValidAuthoritativeRoster([
            Profile(
                id: UUID(),
                name: "Oversized Photo",
                avatarPhotoData: Data(repeating: 0, count: ProfileAvatar.maximumPhotoBytes + 1)
            )
        ]))
        XCTAssertFalse(ProfileManager.isValidAuthoritativeRoster([
            Profile(id: UUID(), name: "Invalid PIN", pinHash: "not-a-pin-hash")
        ]))
    }

    func testProfileRosterSanitizerKeepsLocalProfilesSyncable() throws {
        let raw = Profile(
            id: UUID(),
            name: " \u{0000} Alice\n ",
            avatarSymbol: "invalid 🚫",
            avatarColorHex: "#abcdef",
            avatarPhotoData: Data(repeating: 1, count: ProfileAvatar.maximumPhotoBytes + 1),
            isKidsProfile: false,
            createdAt: Date(
                timeIntervalSinceNow: MediaStateEnvelopeValidator.maximumFutureClockSkew + 60
            ),
            pinChangedAt: Date(timeIntervalSince1970: -1),
            kidsFlagChangedAt: Date(
                timeIntervalSinceNow: MediaStateEnvelopeValidator.maximumFutureClockSkew + 60
            )
        )

        let sanitized = try XCTUnwrap(ProfileManager.sanitizedProfileForRoster(raw))
        XCTAssertEqual(sanitized.name, "Alice")
        XCTAssertEqual(sanitized.avatarSymbol, ProfileAvatar.defaultSymbol)
        XCTAssertEqual(sanitized.avatarColorHex, "#ABCDEF")
        XCTAssertNil(sanitized.avatarPhotoData)
        XCTAssertGreaterThanOrEqual(sanitized.createdAt.timeIntervalSince1970, 0)
        XCTAssertNil(sanitized.pinChangedAt)
        XCTAssertNotNil(sanitized.kidsFlagChangedAt)
        XCTAssertTrue(ProfileManager.isValidAuthoritativeRoster([sanitized]))
    }

    func testRestoreAdmissionDoesNotChargeTheUnreadableFallbackAsAProfile() {
        let snapshots = (0..<ProfileManager.maximumProfiles).map { index in
            profileSnapshot(id: UUID(), name: "Restored \(index)")
        }
        let admitted = BackupManager.profileSnapshotsAdmittedForRestore(
            snapshots,
            existingProfileIDs: []
        )

        XCTAssertEqual(admitted.map(\.id), snapshots.map(\.id))
    }

    func testRestoreAdmissionPrioritizesExistingProfilesBeyondNewcomerCap() {
        let existingID = UUID()
        let newcomers = (0..<ProfileManager.maximumProfiles).map { index in
            profileSnapshot(id: UUID(), name: "New \(index)")
        }
        let admitted = BackupManager.profileSnapshotsAdmittedForRestore(
            newcomers + [profileSnapshot(id: existingID, name: "Existing")],
            existingProfileIDs: [existingID]
        )

        XCTAssertEqual(admitted.count, ProfileManager.maximumProfiles)
        XCTAssertTrue(
            admitted.contains { $0.id == existingID },
            "An existing profile must survive even when it appears after enough newcomers to fill the raw prefix"
        )
        XCTAssertEqual(
            admitted.filter { $0.id != existingID }.count,
            ProfileManager.maximumProfiles - 1
        )
    }

    func testPrivateConfigurationAdmissionAllowsCanonicalProfilesBeyondTheLocalRoster() {
        let localProfileIDs = Set(
            (0..<ProfileManager.maximumProfiles).map { _ in UUID() }
        )
        let canonicalSnapshots = (0..<(ProfileManager.maximumProfiles + 2)).map { index in
            profileSnapshot(id: UUID(), name: "Canonical \(index)")
        }

        let ordinaryAdmission = BackupManager.profileSnapshotsAdmittedForRestore(
            canonicalSnapshots,
            existingProfileIDs: localProfileIDs
        )
        let privateConfigurationAdmission = BackupManager.profileSnapshotsAdmittedForRestore(
            canonicalSnapshots,
            existingProfileIDs: localProfileIDs,
            admittingUnrosteredPrivateConfiguration: true
        )

        XCTAssertTrue(ordinaryAdmission.isEmpty)
        XCTAssertEqual(
            privateConfigurationAdmission.map(\.id),
            canonicalSnapshots.prefix(ProfileManager.maximumProfiles).map(\.id)
        )
    }

    func testRestoreAdmissionDeduplicatesAndRejectsBlankNames() {
        let duplicateID = UUID()
        let blankExistingID = UUID()
        let admitted = BackupManager.profileSnapshotsAdmittedForRestore(
            [
                profileSnapshot(id: duplicateID, name: "First"),
                profileSnapshot(id: duplicateID, name: "Second"),
                profileSnapshot(id: blankExistingID, name: "   ")
            ],
            existingProfileIDs: [blankExistingID]
        )

        XCTAssertEqual(admitted.map(\.id), [duplicateID])
        XCTAssertEqual(admitted.first?.name, "First")
    }

    func testMergeReturnsOnlyProfilesItActuallyAccepted() throws {
        let manager = ProfileManager.shared
        let existing = try XCTUnwrap(manager.profiles.first)
        let rejected = Profile(
            id: existing.id,
            name: "\n\t",
            avatarSymbol: existing.avatarSymbol,
            avatarColorHex: existing.avatarColorHex,
            avatarPhotoData: nil,
            isKidsProfile: existing.isKidsProfile,
            createdAt: existing.createdAt
        )

        let generation = manager.rosterGeneration
        let accepted = manager.mergeProfilesFromBackup([rejected])
        XCTAssertFalse(accepted.contains(existing.id))
        XCTAssertEqual(manager.rosterGeneration, generation)
    }

    func testMergeAddsMissingProfilesAndNeverDeletes() {
        let manager = ProfileManager.shared
        let before = Set(manager.profiles.map(\.id))
        let newcomer = Profile(
            id: UUID(),
            name: "Restored",
            avatarSymbol: "person",
            avatarColorHex: "#00FF00",
            avatarPhotoData: nil,
            isKidsProfile: false,
            createdAt: Date(timeIntervalSince1970: 1)
        )

        let accepted = manager.mergeProfilesFromBackup([newcomer])
        defer { _ = manager.deleteProfile(newcomer.id) }

        XCTAssertTrue(accepted.contains(newcomer.id))
        let after = Set(manager.profiles.map(\.id))
        XCTAssertTrue(after.contains(newcomer.id), "A profile present only in the backup must be restored")
        XCTAssertTrue(
            before.isSubset(of: after),
            "Restoring a backup must never remove a profile that exists on this device"
        )
    }

    func testMergeRefusesToResurrectALocallyDeletedProfile() {
        let manager = ProfileManager.shared
        let doomed = Profile(
            id: UUID(),
            name: "Deleted Elsewhere",
            avatarSymbol: "person",
            avatarColorHex: "#0000FF",
            avatarPhotoData: nil,
            isKidsProfile: false,
            createdAt: Date(timeIntervalSince1970: 2)
        )

        XCTAssertTrue(manager.mergeProfilesFromBackup([doomed]).contains(doomed.id))
        _ = manager.deleteProfile(doomed.id)
        XCTAssertTrue(manager.wasDeletedLocally(doomed.id))

        let accepted = manager.mergeProfilesFromBackup([doomed])

        XCTAssertFalse(
            accepted.contains(doomed.id),
            "A profile deleted on this device must not be resurrected by a peer snapshot that still contains it"
        )
        XCTAssertFalse(
            manager.profiles.contains { $0.id == doomed.id },
            "Resurrecting a deleted profile also replays its progress, ratings and collections"
        )
        XCTAssertTrue(
            manager.wasDeletedLocally(doomed.id),
            "The deletion tombstone must survive the merge that tried to undo it"
        )
    }

    func testMergeNeverClearsALocalKidsFlag() {
        let manager = ProfileManager.shared
        let id = UUID()
        manager.mergeProfilesFromBackup([
            Profile(
                id: id,
                name: "Kid",
                avatarSymbol: "person",
                avatarColorHex: "#00FF00",
                avatarPhotoData: nil,
                isKidsProfile: true,
                createdAt: Date(timeIntervalSince1970: 2)
            )
        ])
        defer { _ = manager.deleteProfile(id) }
        XCTAssertEqual(manager.profile(with: id)?.isKidsProfile, true)

        manager.mergeProfilesFromBackup([
            Profile(
                id: id,
                name: "Kid",
                avatarSymbol: "person",
                avatarColorHex: "#00FF00",
                avatarPhotoData: nil,
                isKidsProfile: false,
                createdAt: Date(timeIntervalSince1970: 2)
            )
        ])
        XCTAssertEqual(
            manager.profile(with: id)?.isKidsProfile,
            true,
            "An older backup must not be able to lift a kids restriction set on this device"
        )
    }

    func testMergeCannotMakeEveryProfileAKidsProfile() {
        let manager = ProfileManager.shared
        let adults = manager.profiles.filter { !$0.isKidsProfile }
        XCTAssertFalse(adults.isEmpty, "The fixture roster must start with at least one grown-up profile")

        manager.mergeProfilesFromBackup(
            adults.map {
                Profile(
                    id: $0.id,
                    name: $0.name,
                    avatarSymbol: $0.avatarSymbol,
                    avatarColorHex: $0.avatarColorHex,
                    avatarPhotoData: nil,
                    isKidsProfile: true,
                    createdAt: $0.createdAt
                )
            }
        )

        XCTAssertTrue(
            manager.profiles.contains { !$0.isKidsProfile },
            "A backup must never be able to leave the roster with no profile able to administer it"
        )
    }

    func testMergeStopsAtTheProfileMaximum() {
        let manager = ProfileManager.shared
        let overflow = (0..<(ProfileManager.maximumProfiles + 3)).map { index in
            Profile(
                id: UUID(),
                name: "Imported \(index)",
                avatarSymbol: "person",
                avatarColorHex: "#00FF00",
                avatarPhotoData: nil,
                isKidsProfile: false,
                createdAt: Date(timeIntervalSince1970: TimeInterval(1000 + index))
            )
        }

        manager.mergeProfilesFromBackup(overflow)
        defer { overflow.forEach { _ = manager.deleteProfile($0.id) } }

        XCTAssertLessThanOrEqual(
            manager.profiles.count,
            ProfileManager.maximumProfiles,
            "Backup roster ingestion must respect the same cap every other creation path does"
        )
    }

    func testDefaultProfileCannotBeDeleted() {
        let manager = ProfileManager.shared
        let placeholder = Profile(
            id: UUID(),
            name: "Second",
            avatarSymbol: "person",
            avatarColorHex: "#00FF00",
            avatarPhotoData: nil,
            isKidsProfile: false,
            createdAt: Date(timeIntervalSince1970: 5)
        )
        manager.mergeProfilesFromBackup([placeholder])
        defer { _ = manager.deleteProfile(placeholder.id) }

        XCTAssertFalse(
            manager.deleteProfile(ProfileManager.defaultProfileID),
            "Deleting the default profile would strand its settings and its tvOS credentials with nothing able to address them"
        )
        XCTAssertNotNil(manager.profile(with: ProfileManager.defaultProfileID))
    }

}

final class RatingAuditRegressionTests: XCTestCase {
    private func store() throws -> (UUID, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (UUID(), root.appendingPathComponent("ratings.json"))
    }

    private func backup(
        ratings: [String: Double],
        notes: [String: String],
        legacyAttachments: [String: UserRatingManager.LegacyAttachmentReceipt]? = nil
    ) -> BackupData {
        BackupData(
            createdDate: Date(), tmdbLanguage: "en-US",
            enableSubtitlesByDefault: false, defaultSubtitleLanguage: "eng", playerSubtitleAppearanceEnabled: true,
            preferredAutoAudioLanguage: "eng", preferredAnimeAudioLanguage: "jpn", inAppPlayer: "none",
            userRatings: ratings, userRatingNotes: notes, userRatingLegacyAttachments: legacyAttachments
        )
    }

    private func profileSnapshot(
        owner: UUID,
        ratings: [String: Double],
        notes: [String: String],
        legacyAttachments: [String: UserRatingManager.LegacyAttachmentReceipt]? = nil
    ) -> BackupProfileSnapshot {
        var snapshot = BackupProfileSnapshot(
            id: owner, name: "Fixture", avatarSymbol: "star", avatarColorHex: "#FFFFFF",
            avatarPhotoData: nil, isKidsProfile: false, createdAt: Date()
        )
        snapshot.userRatings = ratings
        snapshot.userRatingNotes = notes
        snapshot.userRatingLegacyAttachments = legacyAttachments
        return snapshot
    }

    func testMovieAndSeriesRatingsAndNotesRemainIndependentAcrossRelaunch() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ["42": 6], notes: ["42": "Ambiguous legacy note"]))
        manager.setRating(8, for: 42, isMovie: true)
        manager.setRating(3.5, for: 42, isMovie: false)
        manager.setNote("Movie note", for: 42, isMovie: true)
        manager.setNote("Series note", for: 42, isMovie: false)
        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: true), 8)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false), 3.5)
        XCTAssertEqual(reopened.note(for: 42, isMovie: true), "Movie note")
        XCTAssertEqual(reopened.note(for: 42, isMovie: false), "Series note")
        XCTAssertEqual(reopened.rating(for: 42), 6)
        XCTAssertEqual(reopened.note(for: 42), "Ambiguous legacy note")
        reopened.removeRating(for: 42, isMovie: true)
        reopened.setNote("", for: 42, isMovie: true)
        XCTAssertNil(reopened.rating(for: 42, isMovie: true))
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false), 3.5)
        XCTAssertEqual(reopened.note(for: 42, isMovie: false), "Series note")
        XCTAssertEqual(reopened.rating(for: 42), 6)
    }

    func testLegacyAttachmentConsumesBothFieldsDurablyAndNotifiesOnce() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(
            ratings: ["42": 6, "movie:42": 9],
            notes: ["42": "Whole-show review", "movie:42": "Different movie"]
        ))
        let entry = try XCTUnwrap(manager.allEntries().first { $0.id == "42" })
        let notificationExpectation = expectation(description: "Attached legacy review notification")
        notificationExpectation.assertForOverFulfill = true
        let token = NotificationCenter.default.addObserver(forName: .userRatingDataDidChange, object: nil, queue: nil) { notification in
            guard notification.object as? UserRatingManager === manager else { return }
            XCTAssertEqual(notification.userInfo?[UserRatingManager.notificationProfileIDKey] as? UUID, owner)
            notificationExpectation.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        XCTAssertTrue(manager.attachLegacyEntry(entry, isMovie: false, expectedProfileID: owner))
        wait(for: [notificationExpectation], timeout: 1)
        XCTAssertNil(manager.rating(for: 42))
        XCTAssertEqual(manager.note(for: 42), "")
        XCTAssertFalse(manager.attachLegacyEntry(entry, isMovie: false, expectedProfileID: owner))

        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false), 6)
        XCTAssertEqual(reopened.note(for: 42, isMovie: false), "Whole-show review")
        XCTAssertEqual(reopened.rating(for: 42, isMovie: true), 9)
        XCTAssertEqual(reopened.note(for: 42, isMovie: true), "Different movie")
        XCTAssertNil(reopened.rating(for: 42))
        XCTAssertEqual(reopened.note(for: 42), "")
        XCTAssertEqual(Set(reopened.allEntries().map(\.id)), ["movie:42", "tv:42"])
    }

    func testLegacyRatingOnlyAndNoteOnlyAttachmentsKeepChosenScope() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ["42": 6], notes: ["43": "Exact anime entry"]))
        let ratingEntry = try XCTUnwrap(manager.allEntries().first { $0.id == "42" })
        let noteEntry = try XCTUnwrap(manager.allEntries().first { $0.id == "43" })

        XCTAssertTrue(manager.attachLegacyEntry(ratingEntry, isMovie: false, seasonNumber: 2, expectedProfileID: owner))
        XCTAssertTrue(manager.attachLegacyEntry(noteEntry, isMovie: false, seasonNumber: 3, aniListID: 200, malID: 100, expectedProfileID: owner))

        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false, seasonNumber: 2), 6)
        XCTAssertEqual(reopened.note(for: 42, isMovie: false, seasonNumber: 2), "")
        XCTAssertNil(reopened.rating(for: 43, isMovie: false, aniListID: 200))
        XCTAssertEqual(reopened.note(for: 43, isMovie: false, seasonNumber: 8, aniListID: 200), "Exact anime entry")
        XCTAssertEqual(Set(reopened.allEntries().map(\.id)), ["tv:42:season:2", "tv:43:anilist:200"])
    }

    func testLegacyAttachmentConsumesCompatibleDuplicatesAndFillsMissingFields() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(
            ratings: ["42": 6, "tv:42": 6, "43": 8, "movie:44": 9],
            notes: ["42": "Same review", "tv:42": "Same review", "movie:43": "Existing note", "44": "Legacy note"]
        ))
        for entry in manager.allEntries().filter({ $0.isMovie == nil }) {
            XCTAssertTrue(manager.attachLegacyEntry(entry, isMovie: entry.tmdbID != 42, expectedProfileID: owner))
        }

        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false), 6)
        XCTAssertEqual(reopened.note(for: 42, isMovie: false), "Same review")
        XCTAssertEqual(reopened.rating(for: 43, isMovie: true), 8)
        XCTAssertEqual(reopened.note(for: 43, isMovie: true), "Existing note")
        XCTAssertEqual(reopened.rating(for: 44, isMovie: true), 9)
        XCTAssertEqual(reopened.note(for: 44, isMovie: true), "Legacy note")
        XCTAssertEqual(Set(reopened.allEntries().map(\.id)), ["tv:42", "movie:43", "movie:44"])
    }

    func testLegacyAttachmentRefusesRatingOrNoteConflictWithoutChangingSavedData() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        for (destinationRating, destinationNote) in [(9.0, "Legacy note"), (6.0, "Different note")] {
            let ratings = ["42": 6.0, "tv:42": destinationRating]
            let notes = ["42": "Legacy note", "tv:42": destinationNote]
            XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ratings, notes: notes))
            let entry = try XCTUnwrap(manager.allEntries().first { $0.id == "42" })
            let bytes = try Data(contentsOf: file)
            let revision = manager.mediaStateRevision

            XCTAssertFalse(manager.attachLegacyEntry(entry, isMovie: false, expectedProfileID: owner))

            XCTAssertEqual(manager.getRatingsForBackup(), ratings)
            XCTAssertEqual(manager.getNotesForBackup(), notes)
            XCTAssertEqual(manager.mediaStateRevision, revision)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testLegacyAttachmentRefusesStaleSourceSnapshotAndWrongProfile() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ["42": 6], notes: ["42": "Old note"]))
        let entry = try XCTUnwrap(manager.allEntries().first { $0.id == "42" })

        XCTAssertFalse(manager.attachLegacyEntry(entry, isMovie: false, expectedProfileID: UUID()))
        manager.setNote("New note", for: 42)
        XCTAssertFalse(manager.attachLegacyEntry(entry, isMovie: false, expectedProfileID: owner))
        let updatedEntry = try XCTUnwrap(manager.allEntries().first { $0.id == "42" })
        manager.setRating(8, for: 42)
        XCTAssertFalse(manager.attachLegacyEntry(updatedEntry, isMovie: false, expectedProfileID: owner))

        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42), 8)
        XCTAssertEqual(reopened.note(for: 42), "New note")
        XCTAssertNil(reopened.rating(for: 42, isMovie: false))
        XCTAssertEqual(reopened.note(for: 42, isMovie: false), "")
    }

    func testLegacyAttachmentRefusesOldEntryAfterIdenticalAuthoritativeRestore() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        let ratings = ["42": 6.0]
        let notes = ["42": "Unchanged review"]
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ratings, notes: notes))
        let entry = try XCTUnwrap(manager.allEntries().first { $0.id == "42" })
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ratings, notes: notes))

        XCTAssertFalse(manager.attachLegacyEntry(entry, isMovie: false, expectedProfileID: owner))
        XCTAssertEqual(manager.rating(for: 42), 6)
        XCTAssertEqual(manager.note(for: 42), "Unchanged review")
        let currentEntry = try XCTUnwrap(manager.legacyEntry(for: 42))
        XCTAssertTrue(manager.attachLegacyEntry(currentEntry, isMovie: false, expectedProfileID: owner))

        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertNil(reopened.legacyEntry(for: 42))
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false), 6)
        XCTAssertEqual(reopened.note(for: 42, isMovie: false), "Unchanged review")
    }

    func testFailedLegacyAttachmentKeepsSourceAndDestinationUntouched() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ["42": 6, "55": 8], notes: ["42": "Preserve this review", "55": "Existing receipt"]))
        let existingEntry = try XCTUnwrap(manager.legacyEntry(for: 55))
        XCTAssertTrue(manager.attachLegacyEntry(existingEntry, isMovie: false, expectedProfileID: owner))
        let receipts = manager.getLegacyAttachmentsForBackup()
        XCTAssertEqual(receipts.count, 1)
        let entry = try XCTUnwrap(manager.allEntries().first { $0.id == "42" })
        let revision = manager.mediaStateRevision
        let retainedFile = file.appendingPathExtension("retained")
        try FileManager.default.moveItem(at: file, to: retainedFile)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        XCTAssertFalse(manager.attachLegacyEntry(entry, isMovie: false, expectedProfileID: owner))

        XCTAssertEqual(manager.rating(for: 42), 6)
        XCTAssertEqual(manager.note(for: 42), "Preserve this review")
        XCTAssertNil(manager.rating(for: 42, isMovie: false))
        XCTAssertEqual(manager.note(for: 42, isMovie: false), "")
        XCTAssertEqual(manager.mediaStateRevision, revision)
        XCTAssertEqual(manager.getLegacyAttachmentsForBackup(), receipts)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: retainedFile, to: file)
        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42), 6)
        XCTAssertEqual(reopened.note(for: 42), "Preserve this review")
        XCTAssertNil(reopened.rating(for: 42, isMovie: false))
        XCTAssertEqual(reopened.getLegacyAttachmentsForBackup(), receipts)
    }

    func testBulkLegacyAttachmentCommitsEligibleReviewsAndPreservesConflictingAndStaleEntries() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(
            ratings: ["42": 6, "43": 7, "tv:43": 9, "44": 8, "movie:45": 9, "46": 4, "tv:46": 4],
            notes: ["42": "Whole-show review", "43": "Conflicting review", "tv:43": "Existing review",
                    "44": "Old note", "45": "Movie note", "46": "Same review", "tv:46": "Same review"]
        ))
        let captured = manager.allEntries()
        let attachments = try [42, 43, 44, 45, 46].map { id in
            UserRatingManager.LegacyAttachment(
                entry: try XCTUnwrap(captured.first { $0.id == String(id) }), isMovie: id == 45
            )
        }
        manager.setNote("Changed note", for: 44)
        let notificationExpectation = expectation(description: "Bulk review attachment notification")
        notificationExpectation.assertForOverFulfill = true
        let token = NotificationCenter.default.addObserver(forName: .userRatingDataDidChange, object: nil, queue: nil) { notification in
            guard notification.object as? UserRatingManager === manager else { return }
            XCTAssertEqual(notification.userInfo?[UserRatingManager.notificationProfileIDKey] as? UUID, owner)
            notificationExpectation.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }
        let duplicate = UserRatingManager.LegacyAttachment(entry: attachments[0].entry, isMovie: true)

        XCTAssertEqual(manager.attachLegacyEntries(attachments + [duplicate], expectedProfileID: owner), 3)
        wait(for: [notificationExpectation], timeout: 1)

        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false), 6)
        XCTAssertEqual(reopened.note(for: 42, isMovie: false), "Whole-show review")
        XCTAssertNil(reopened.rating(for: 42, isMovie: true))
        XCTAssertEqual(reopened.rating(for: 43), 7)
        XCTAssertEqual(reopened.note(for: 43), "Conflicting review")
        XCTAssertEqual(reopened.rating(for: 43, isMovie: false), 9)
        XCTAssertEqual(reopened.note(for: 43, isMovie: false), "Existing review")
        XCTAssertEqual(reopened.rating(for: 44), 8)
        XCTAssertEqual(reopened.note(for: 44), "Changed note")
        XCTAssertNil(reopened.rating(for: 44, isMovie: false))
        XCTAssertEqual(reopened.rating(for: 45, isMovie: true), 9)
        XCTAssertEqual(reopened.note(for: 45, isMovie: true), "Movie note")
        XCTAssertEqual(reopened.rating(for: 46, isMovie: false), 4)
        XCTAssertEqual(reopened.note(for: 46, isMovie: false), "Same review")
        XCTAssertEqual(Set(reopened.allEntries().map(\.id)), ["tv:42", "43", "tv:43", "44", "movie:45", "tv:46"])
    }

    func testFailedBulkLegacyAttachmentLeavesEveryReviewAndRevisionUntouched() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        let ratings = ["42": 6.0, "43": 8.0, "movie:44": 9.0]
        let notes = ["42": "Preserve show", "44": "Preserve movie"]
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ratings, notes: notes))
        let attachments = manager.allEntries().filter { $0.isMovie == nil }.map {
            UserRatingManager.LegacyAttachment(entry: $0, isMovie: $0.tmdbID != 42)
        }
        let revision = manager.mediaStateRevision
        let bytes = try Data(contentsOf: file)
        let retainedFile = file.appendingPathExtension("retained")
        try FileManager.default.moveItem(at: file, to: retainedFile)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let notificationExpectation = expectation(description: "Failed batch does not publish")
        notificationExpectation.isInverted = true
        let token = NotificationCenter.default.addObserver(forName: .userRatingDataDidChange, object: nil, queue: nil) { notification in
            guard notification.object as? UserRatingManager === manager else { return }
            notificationExpectation.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        XCTAssertEqual(manager.attachLegacyEntries(attachments, expectedProfileID: owner), 0)

        XCTAssertEqual(manager.getRatingsForBackup(), ratings)
        XCTAssertEqual(manager.getNotesForBackup(), notes)
        XCTAssertEqual(manager.mediaStateRevision, revision)
        XCTAssertEqual(try Data(contentsOf: retainedFile), bytes)
        wait(for: [notificationExpectation], timeout: 0.05)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: retainedFile, to: file)
        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.getRatingsForBackup(), ratings)
        XCTAssertEqual(reopened.getNotesForBackup(), notes)
    }

    func testBulkLegacyAttachmentsPreserveMovieShowSeasonAndAnimeDestinationFields() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(
            ratings: ["42": 6, "tv:42": 9, "43": 7, "movie:43": 8, "44": 8, "tv:44:season:2": 8, "45": 9],
            notes: ["42": "Movie review", "movie:42": "Movie review", "43": "Show review", "tv:43": "Show review",
                    "44": "Season review", "45": "Anime review", "tv:45:anilist:200": "Anime review", "46": "MAL review"]
        ))
        let captured = manager.allEntries()
        let entries = try [42, 43, 44, 45, 46].map { id in
            try XCTUnwrap(captured.first { $0.id == String(id) })
        }
        let attachments = [
            UserRatingManager.LegacyAttachment(entry: entries[0], isMovie: true),
            UserRatingManager.LegacyAttachment(entry: entries[1], isMovie: false),
            UserRatingManager.LegacyAttachment(entry: entries[2], isMovie: false, seasonNumber: 2),
            UserRatingManager.LegacyAttachment(entry: entries[3], isMovie: false, seasonNumber: 3, aniListID: 200, malID: 100),
            UserRatingManager.LegacyAttachment(entry: entries[4], isMovie: false, seasonNumber: 3, malID: 201)
        ]

        XCTAssertEqual(manager.attachLegacyEntries(attachments, expectedProfileID: owner), 5)

        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: true), 6)
        XCTAssertEqual(reopened.note(for: 42, isMovie: true), "Movie review")
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false), 9)
        XCTAssertEqual(reopened.rating(for: 43, isMovie: true), 8)
        XCTAssertEqual(reopened.rating(for: 43, isMovie: false), 7)
        XCTAssertEqual(reopened.note(for: 43, isMovie: false), "Show review")
        XCTAssertEqual(reopened.rating(for: 44, isMovie: false, seasonNumber: 2), 8)
        XCTAssertEqual(reopened.note(for: 44, isMovie: false, seasonNumber: 2), "Season review")
        XCTAssertEqual(reopened.rating(for: 45, isMovie: false, aniListID: 200), 9)
        XCTAssertEqual(reopened.note(for: 45, isMovie: false, aniListID: 200), "Anime review")
        XCTAssertEqual(reopened.note(for: 46, isMovie: false, malID: 201), "MAL review")
        XCTAssertEqual(Set(reopened.allEntries().map(\.id)), ["movie:42", "tv:42", "movie:43", "tv:43", "tv:44:season:2", "tv:45:anilist:200", "tv:46:mal:201"])
    }

    func testBulkLegacyAttachmentSkipsInvalidTargetsAndOldStoreGenerations() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        let ratings = ["42": 6.0, "43": 7.0]
        let notes = ["42": "Current review", "43": "Restored review"]
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ratings, notes: notes))
        let oldEntry = try XCTUnwrap(manager.legacyEntry(for: 43))
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ratings, notes: notes))
        let entry = try XCTUnwrap(manager.legacyEntry(for: 42))
        let attachments = [
            UserRatingManager.LegacyAttachment(entry: entry, isMovie: true, seasonNumber: 1),
            UserRatingManager.LegacyAttachment(entry: entry, isMovie: true, aniListID: 200),
            UserRatingManager.LegacyAttachment(entry: oldEntry, isMovie: false),
            UserRatingManager.LegacyAttachment(entry: entry, isMovie: false)
        ]
        let revision = manager.mediaStateRevision
        let bytes = try Data(contentsOf: file)
        XCTAssertEqual(manager.attachLegacyEntries(attachments, expectedProfileID: UUID()), 0)
        XCTAssertEqual(manager.mediaStateRevision, revision)
        XCTAssertEqual(try Data(contentsOf: file), bytes)

        XCTAssertEqual(manager.attachLegacyEntries(attachments, expectedProfileID: owner), 1)

        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false), 6)
        XCTAssertEqual(reopened.note(for: 42, isMovie: false), "Current review")
        XCTAssertNil(reopened.rating(for: 42, isMovie: true))
        XCTAssertEqual(reopened.rating(for: 43), 7)
        XCTAssertEqual(reopened.note(for: 43), "Restored review")
        XCTAssertNil(reopened.rating(for: 43, isMovie: false))
    }

    func testAutomaticLegacyMatchingRequiresUniqueKnownMediaIdentity() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(
            ratings: ["42": 6, "43": 7, "44": 8, "45": 9, "46": 5, "47": 4, "tv:48": 3],
            notes: ["42": "Movie review", "43": "Show review", "45": "Legacy review"]
        ))
        let attachments = UserRatingManager.automaticLegacyAttachments(
            entries: manager.allEntries(),
            knownMediaTypes: [42: [true], 43: [false], 44: [true, false], 47: [], 48: [false]]
        )

        XCTAssertEqual(attachments.map { $0.entry.id }, ["42", "43"])
        XCTAssertEqual(attachments.map(\.isMovie), [true, false])
        XCTAssertTrue(attachments.allSatisfy { $0.seasonNumber == nil && $0.aniListID == nil && $0.malID == nil })
        XCTAssertEqual(manager.attachLegacyEntries(attachments, expectedProfileID: owner), 2)

        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: true), 6)
        XCTAssertEqual(reopened.rating(for: 43, isMovie: false), 7)
        XCTAssertEqual(reopened.rating(for: 44), 8)
        XCTAssertEqual(reopened.rating(for: 45), 9)
        XCTAssertEqual(reopened.note(for: 45), "Legacy review")
        XCTAssertEqual(reopened.rating(for: 46), 5)
        XCTAssertEqual(reopened.rating(for: 47), 4)
        XCTAssertEqual(reopened.rating(for: 48, isMovie: false), 3)
    }
    func testRatingTitleLookupAcceptsOnlyExactTerminalMissingEndpointsWithinWrapperLimit() {
        for isMovie in [true, false] {
            let path = "/3/\(isMovie ? "movie" : "tv")/42"
            for status in [404, 410] {
                var error: Error = TMDBError.httpError(statusCode: status, path: path, message: nil)
                XCTAssertTrue(RatingTitleLookupPolicy.missingTitle(error: error, tmdbID: 42, isMovie: isMovie))
                for _ in 0..<4 {
                    error = TMDBError.networkError(error)
                    XCTAssertTrue(RatingTitleLookupPolicy.missingTitle(error: error, tmdbID: 42, isMovie: isMovie))
                }
                error = TMDBError.networkError(error)
                XCTAssertFalse(RatingTitleLookupPolicy.missingTitle(error: error, tmdbID: 42, isMovie: isMovie))
            }
            for id in [0, -42, ProgressPersistencePolicy.maximumIdentifier + 1] {
                let error = TMDBError.httpError(statusCode: 404, path: "/3/\(isMovie ? "movie" : "tv")/\(id)", message: nil)
                XCTAssertFalse(RatingTitleLookupPolicy.missingTitle(error: error, tmdbID: id, isMovie: isMovie))
            }
        }
    }

    func testRatingTitleLookupNeverTreatsTransientOrAuthenticationFailuresAsMissing() {
        let failures: [Error] = [
            URLError(.timedOut), URLError(.notConnectedToInternet), URLError(.cancelled), CancellationError(),
            TMDBError.invalidURL, TMDBError.decodingError, TMDBError.missingAPIKey,
            TMDBError.networkError(URLError(.cannotConnectToHost)),
            TMDBError.httpError(statusCode: 429, path: "/3/movie/42", message: nil),
            TMDBError.httpError(statusCode: 500, path: "/3/movie/42", message: nil),
            TMDBError.httpError(statusCode: 503, path: "/3/movie/42", message: nil),
            TMDBError.httpError(statusCode: 401, path: "/3/movie/42", message: nil),
            TMDBError.httpError(statusCode: 403, path: "/3/movie/42", message: nil)
        ]
        for error in failures {
            XCTAssertFalse(RatingTitleLookupPolicy.missingTitle(error: error, tmdbID: 42, isMovie: true))
            XCTAssertFalse(RatingTitleLookupPolicy.missingTitle(error: TMDBError.networkError(error), tmdbID: 42, isMovie: true))
        }
    }

    func testRatingTitleLookupRejectsMissingErrorsForAnotherIdentityOrEndpoint() {
        let paths = ["/3/tv/42", "/3/movie/43", "/movie/42", "/3/movie/042", "/3/movie/42/recommendations", "/3/movie/42?language=en", ""]
        for path in paths {
            let error = TMDBError.httpError(statusCode: 404, path: path, message: nil)
            XCTAssertFalse(RatingTitleLookupPolicy.missingTitle(error: error, tmdbID: 42, isMovie: true))
            XCTAssertFalse(RatingTitleLookupPolicy.missingTitle(error: TMDBError.networkError(error), tmdbID: 42, isMovie: true))
        }
        let movieError = TMDBError.httpError(statusCode: 410, path: "/3/movie/42", message: nil)
        XCTAssertFalse(RatingTitleLookupPolicy.missingTitle(error: movieError, tmdbID: 43, isMovie: true))
        XCTAssertFalse(RatingTitleLookupPolicy.missingTitle(error: movieError, tmdbID: 42, isMovie: false))
    }

    func testRatingTitleLookupChoosesOnlyOneValidTypeWithAConfirmedMissingCounterpart() {
        let movie = TMDBSearchResult(id: 42, mediaType: "movie", title: "Movie", name: nil, overview: nil,
            posterPath: nil, backdropPath: nil, releaseDate: nil, firstAirDate: nil, voteAverage: nil,
            popularity: 0, adult: nil, genreIds: nil)
        let show = TMDBSearchResult(id: 42, mediaType: "tv", title: nil, name: "Show", overview: nil,
            posterPath: nil, backdropPath: nil, releaseDate: nil, firstAirDate: nil, voteAverage: nil,
            popularity: 0, adult: nil, genreIds: nil)
        let person = TMDBSearchResult(id: 42, mediaType: "person", title: nil, name: "Person", overview: nil,
            posterPath: nil, backdropPath: nil, releaseDate: nil, firstAirDate: nil, voteAverage: nil,
            popularity: 0, adult: nil, genreIds: nil)

        XCTAssertEqual(RatingTitleLookupPolicy.uniqueMatch(movie: .found(movie), show: .missing)?.stableIdentity, movie.stableIdentity)
        XCTAssertEqual(RatingTitleLookupPolicy.uniqueMatch(movie: .missing, show: .found(show))?.stableIdentity, show.stableIdentity)
        XCTAssertNil(RatingTitleLookupPolicy.uniqueMatch(movie: .found(movie), show: .found(show)))
        XCTAssertNil(RatingTitleLookupPolicy.uniqueMatch(movie: .found(movie), show: .unavailable))
        XCTAssertNil(RatingTitleLookupPolicy.uniqueMatch(movie: .unavailable, show: .found(show)))
        XCTAssertNil(RatingTitleLookupPolicy.uniqueMatch(movie: .found(show), show: .missing))
        XCTAssertNil(RatingTitleLookupPolicy.uniqueMatch(movie: .missing, show: .found(movie)))
        XCTAssertNil(RatingTitleLookupPolicy.uniqueMatch(movie: .found(person), show: .missing))
        XCTAssertNil(RatingTitleLookupPolicy.uniqueMatch(movie: .missing, show: .found(person)))
        XCTAssertNil(RatingTitleLookupPolicy.uniqueMatch(movie: .missing, show: .missing))
        XCTAssertNil(RatingTitleLookupPolicy.uniqueMatch(movie: .unavailable, show: .unavailable))
        for id in [0, -42, ProgressPersistencePolicy.maximumIdentifier + 1] {
            for isMovie in [true, false] {
                let invalidResult = TMDBSearchResult(id: id, mediaType: isMovie ? "movie" : "tv", title: "Invalid", name: "Invalid", overview: nil,
                    posterPath: nil, backdropPath: nil, releaseDate: nil, firstAirDate: nil, voteAverage: nil,
                    popularity: 0, adult: nil, genreIds: nil)
                XCTAssertNil(RatingTitleLookupPolicy.uniqueMatch(movie: isMovie ? .found(invalidResult) : .missing,
                                                               show: isMovie ? .missing : .found(invalidResult)))
            }
        }
    }

    func testSeasonRatingsNotesAndNoteOnlyEntriesSurviveRelaunchAndBackup() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        manager.setRating(6, for: 42, isMovie: false)
        manager.setRating(8, for: 42, isMovie: false, seasonNumber: 1)
        manager.setNote("First season", for: 42, isMovie: false, seasonNumber: 1)
        manager.setRating(9, for: 42, isMovie: false, seasonNumber: 2)
        manager.setNote("Second season", for: 42, isMovie: false, seasonNumber: 2)
        manager.setNote("Specials only", for: 42, isMovie: false, seasonNumber: 0)
        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false), 6)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false, seasonNumber: 1), 8)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false, seasonNumber: 2), 9)
        XCTAssertEqual(reopened.note(for: 42, isMovie: false, seasonNumber: 1), "First season")
        XCTAssertEqual(reopened.note(for: 42, isMovie: false, seasonNumber: 2), "Second season")
        XCTAssertEqual(reopened.allEntries().count, 4)
        XCTAssertNil(reopened.allEntries().first { $0.seasonNumber == 0 }?.rating)
        let pair = try XCTUnwrap(reopened.ratingsAndNotes(forProfile: owner))
        XCTAssertEqual(BackupData.sanitizedUserRatings(pair.ratings), pair.ratings)
        XCTAssertEqual(BackupData.sanitizedUserRatingNotes(pair.notes), pair.notes)
        reopened.removeRating(for: 42, isMovie: false, seasonNumber: 1)
        reopened.setNote("", for: 42, isMovie: false, seasonNumber: 1)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false, seasonNumber: 2), 9)
        XCTAssertEqual(reopened.note(for: 42, isMovie: false, seasonNumber: 2), "Second season")
        XCTAssertEqual(reopened.allRatings().first?.stars, 6)
    }

    func testAnimeRatingsFollowExactEntryAcrossSeasonRenumberingAndMALHydration() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        manager.setRating(8, for: 42, isMovie: false, seasonNumber: 1, malID: 100)
        manager.setNote("Cour one", for: 42, isMovie: false, seasonNumber: 1, malID: 100)
        manager.reconcileAnimeIdentity(tmdbID: 42, aniListID: 200, malID: 100)
        manager.setRating(9, for: 42, isMovie: false, seasonNumber: 2, aniListID: 201)
        manager.setNote("Cour two", for: 42, isMovie: false, seasonNumber: 2, aniListID: 201)
        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false, seasonNumber: 5, aniListID: 200), 8)
        XCTAssertEqual(reopened.note(for: 42, isMovie: false, seasonNumber: 5, aniListID: 200), "Cour one")
        XCTAssertEqual(reopened.rating(for: 42, isMovie: false, seasonNumber: 1, aniListID: 201), 9)
        XCTAssertNil(reopened.rating(for: 42, isMovie: false, malID: 100))
        XCTAssertEqual(reopened.allRatings().count, 1)
        XCTAssertEqual(reopened.allRatings().first?.stars, 8.5)
        XCTAssertEqual(BackupData.sanitizedUserRatings(reopened.getRatingsForBackup()), reopened.getRatingsForBackup())
        XCTAssertEqual(BackupData.sanitizedUserRatingNotes(reopened.getNotesForBackup()), reopened.getNotesForBackup())
    }

    func testAnimeAliasConflictIsPreservedWithoutRepeatedMutationOrClearResurrection() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        manager.setRating(6, for: 42, isMovie: false, malID: 100)
        manager.setRating(9, for: 42, isMovie: false, aniListID: 200)
        manager.reconcileAnimeIdentity(tmdbID: 42, aniListID: 200, malID: 100)
        let revision = manager.mediaStateRevision
        manager.reconcileAnimeIdentity(tmdbID: 42, aniListID: 200, malID: 100)
        XCTAssertEqual(manager.mediaStateRevision, revision)
        XCTAssertEqual(manager.allEntries().count, 2)
        manager.removeRating(for: 42, isMovie: false, aniListID: 200, malID: 100)
        manager.reconcileAnimeIdentity(tmdbID: 42, aniListID: 200, malID: 100)
        XCTAssertTrue(manager.allEntries().isEmpty)
    }

    func testSeasonAndAnimeScopeBoundariesRejectMovieLegacyAndMalformedKeys() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        manager.setRating(8, for: 42, isMovie: true, seasonNumber: 1)
        manager.setNote("invalid", for: 42, seasonNumber: 1)
        manager.setRating(8, for: 42, isMovie: true, aniListID: 200)
        XCTAssertTrue(manager.allEntries().isEmpty)
        for key in ["movie:42:season:1", "tv:42:season:1000001", "tv:42:season:x", "tv:42:anilist:0", "tv:42:mal:-1", "tv:0:season:1"] {
            XCTAssertNil(UserRatingManager.identity(for: key), key)
        }
    }

    func testSeasonAndAnimeRatingEnvelopesValidateExactScopeAndRejectConflicts() throws {
        let cases: [(String, [String: Any])] = [
            ("tv:42:season:1", ["seasonNumber": 1]),
            ("tv:42:season:2", ["seasonNumber": 2]),
            ("tv:42:season:0", ["seasonNumber": 0]),
            ("tv:42:anilist:200", ["aniListID": 200]),
            ("tv:42:mal:100", ["malID": 100])
        ]
        for (key, scope) in cases {
            var fields: [String: Any] = ["tmdbID": 42, "isMovie": false, "rating": 8.5, "note": "Review"]
            fields.merge(scope, uniquingKeysWith: { _, new in new })
            let name = MediaStateRecordName.make(kind: .rating, identifier: key, profileID: UUID())
            var envelope = MediaStateEnvelope(recordName: name, kind: .rating,
                payload: try JSONSerialization.data(withJSONObject: fields), modifiedAt: Date())
            XCTAssertNil(MediaStateEnvelopeValidator.rejectionReason(for: envelope, dictionaryKey: name, isLocalArchive: true))
            fields["isMovie"] = true
            envelope.payload = try JSONSerialization.data(withJSONObject: fields)
            XCTAssertNotNil(MediaStateEnvelopeValidator.rejectionReason(for: envelope, dictionaryKey: name, isLocalArchive: true))
        }
        XCTAssertFalse(UserRatingManager.validIdentity(tmdbID: 42, isMovie: false, seasonNumber: 1, aniListID: 200))
        XCTAssertFalse(UserRatingManager.validIdentity(tmdbID: 42, isMovie: false, seasonNumber: nil, aniListID: 200, malID: 100))
    }

    func testQuarantineRemainsUnknownAcrossRelaunchUntilAuthoritativeRestore() throws {
        let (owner, file) = try store()
        let original = Data("broken ratings".utf8)
        try original.write(to: file)
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.hasUnreadableStore)
        XCTAssertNil(manager.ratingsAndNotes(forProfile: owner))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let retained = try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        let quarantine = try XCTUnwrap(retained.first { $0.lastPathComponent.hasPrefix("UserRatings-unreadable-") })
        XCTAssertEqual(try Data(contentsOf: quarantine), original)
        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(reopened.hasUnreadableStore)
        XCTAssertNil(reopened.ratingsAndNotes(forProfile: owner))
        reopened.setRating(8, for: 42, isMovie: true)
        XCTAssertNil(reopened.ratingsAndNotes(forProfile: owner))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(reopened.restoreRatingsAndNotes(ratings: ["movie:42": 7], notes: [:]))
        XCTAssertTrue(reopened.restoreRatingsAndNotes(ratings: ["movie:42": 7], notes: [:], legacyAttachments: [:]))
        let restored = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertFalse(restored.hasUnreadableStore)
        XCTAssertEqual(restored.rating(for: 42, isMovie: true), 7)
        XCTAssertEqual(try Data(contentsOf: quarantine), original)
    }

    func testFailedIncomingRatingSaveKeepsPriorManagerValue() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ["tv:42": 9], notes: [:]))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertFalse(manager.restoreRatingsAndNotes(ratings: ["tv:42": 2], notes: [:]))
        XCTAssertEqual(manager.rating(for: 42, isMovie: false), 9)
    }

    func testMalformedPersistedReceiptMetadataCannotFallBackToLegacyRatingsOrDeleteBareReviews() throws {
        let receipt = UserRatingManager.LegacyAttachmentReceipt(destinationKey: "tv:42", attachedAt: Date(), rating: 6, note: "Review")
        let invalidReceipt = UserRatingManager.LegacyAttachmentReceipt(destinationKey: "tv:43", attachedAt: Date(), rating: 6, note: "Review")
        let receiptJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt))
        let invalidReceiptJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(invalidReceipt))
        let objects: [[String: Any]] = [
            ["ratings": ["42": 6], "notes": ["42": "Review"], "legacyAttachments": "unreadable metadata"],
            ["ratings": ["42": 6], "notes": ["42": "Review"], "legacyAttachments": NSNull()],
            ["ratings": ["tv:42": 6], "notes": ["tv:42": "Review"], "legacyAttachments": ["42": invalidReceiptJSON]],
            ["ratings": ["42": 6], "notes": ["42": "Review"], "legacyAttachments": ["42": receiptJSON]]
        ]
        for object in objects {
            let (owner, file) = try store()
            let bytes = try JSONSerialization.data(withJSONObject: object)
            try bytes.write(to: file)
            XCTAssertFalse(UserRatingManager.persistedStoreSchemaIsValid(bytes))
            let manager = UserRatingManager(profileID: owner, fileURL: file)
            XCTAssertTrue(manager.hasUnreadableStore)
            XCTAssertNil(manager.ratingsAndNotes(forProfile: owner))
            let retained = try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            let quarantine = try XCTUnwrap(retained.first { $0.lastPathComponent.hasPrefix("UserRatings-unreadable-") })
            XCTAssertEqual(try Data(contentsOf: quarantine), bytes)
            let reopened = UserRatingManager(profileID: owner, fileURL: file)
            XCTAssertTrue(reopened.hasUnreadableStore)
            XCTAssertFalse(reopened.restoreRatingsAndNotes(ratings: ["tv:42": 6], notes: ["tv:42": "Review"]))
            XCTAssertTrue(reopened.restoreRatingsAndNotes(
                ratings: ["tv:42": 6], notes: ["tv:42": "Review"], legacyAttachments: ["42": receipt]
            ))
            let restored = UserRatingManager(profileID: owner, fileURL: file)
            XCTAssertFalse(restored.hasUnreadableStore)
            XCTAssertEqual(restored.getLegacyAttachmentsForBackup(), ["42": receipt])
            XCTAssertEqual(restored.rating(for: 42, isMovie: false), 6)
            XCTAssertEqual(try Data(contentsOf: quarantine), bytes)
        }
    }

    func testAttachedReviewReceiptsSurviveTopLevelAndProfileBackupRoundTripsAndFreshRestore() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(
            ratings: ["42": 6, "44": 8, "45": 9, "46": 9.5],
            notes: ["43": "Note only", "44": "Season review", "45": "AniList review", "46": "MAL review"]
        ))
        let entries = try [42, 43, 44, 45, 46].map { try XCTUnwrap(manager.legacyEntry(for: $0)) }
        XCTAssertEqual(manager.attachLegacyEntries([
            .init(entry: entries[0], isMovie: true),
            .init(entry: entries[1], isMovie: false),
            .init(entry: entries[2], isMovie: false, seasonNumber: 2),
            .init(entry: entries[3], isMovie: false, aniListID: 200),
            .init(entry: entries[4], isMovie: false, malID: 201)
        ], expectedProfileID: owner), 5)
        let captured = try XCTUnwrap(manager.ratingsAndNotes(forProfile: owner))
        XCTAssertEqual(captured.legacyAttachments["42"]?.destinationKey, "movie:42")
        XCTAssertEqual(captured.legacyAttachments["42"]?.rating, 6)
        XCTAssertEqual(captured.legacyAttachments["42"]?.note, "")
        XCTAssertEqual(captured.legacyAttachments["43"]?.destinationKey, "tv:43")
        XCTAssertNil(captured.legacyAttachments["43"]?.rating)
        XCTAssertEqual(captured.legacyAttachments["43"]?.note, "Note only")
        let snapshot = profileSnapshot(owner: owner, ratings: captured.ratings, notes: captured.notes,
                                       legacyAttachments: captured.legacyAttachments)
        var exported = backup(ratings: captured.ratings, notes: captured.notes,
                              legacyAttachments: captured.legacyAttachments)
        exported.profiles = [snapshot]
        exported.activeProfileID = owner
        let decoded = try JSONDecoder().decode(BackupData.self, from: JSONEncoder().encode(exported))
        let decodedProfile = try JSONDecoder().decode(BackupProfileSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertTrue(decoded.hasUserRatings)
        XCTAssertTrue(decodedProfile.ratingsWereCaptured)
        XCTAssertEqual(decoded.userRatingLegacyAttachments, captured.legacyAttachments)
        XCTAssertEqual(decoded.profiles?.first?.userRatingLegacyAttachments, captured.legacyAttachments)
        XCTAssertEqual(decodedProfile.userRatingLegacyAttachments, captured.legacyAttachments)
        XCTAssertEqual(decoded.userRatings, captured.ratings)
        XCTAssertEqual(decodedProfile.userRatingNotes, captured.notes)

        let (_, topLevelFile) = try store()
        let topLevelManager = UserRatingManager(profileID: owner, fileURL: topLevelFile)
        XCTAssertTrue(topLevelManager.restoreRatingsAndNotes(
            ratings: decoded.userRatings, notes: decoded.userRatingNotes,
            legacyAttachments: decoded.userRatingLegacyAttachments
        ))
        let (_, profileFile) = try store()
        let profileManager = UserRatingManager(profileID: owner, fileURL: profileFile)
        XCTAssertTrue(profileManager.restoreRatingsAndNotes(
            ratings: decodedProfile.userRatings, notes: decodedProfile.userRatingNotes,
            legacyAttachments: decodedProfile.userRatingLegacyAttachments, forProfile: owner
        ))
        for restoredFile in [topLevelFile, profileFile] {
            let reopened = UserRatingManager(profileID: owner, fileURL: restoredFile)
            XCTAssertEqual(reopened.getRatingsForBackup(), captured.ratings)
            XCTAssertEqual(reopened.getNotesForBackup(), captured.notes)
            XCTAssertEqual(reopened.getLegacyAttachmentsForBackup(), captured.legacyAttachments)
            XCTAssertEqual(Set(reopened.allEntries().map(\.id)), ["movie:42", "tv:43", "tv:44:season:2", "tv:45:anilist:200", "tv:46:mal:201"])
            for id in 42...46 { XCTAssertNil(reopened.legacyEntry(for: id)) }
        }
    }

    func testMissingMalformedAndPartiallyInvalidBackupReceiptMetadataPreservesExistingLineage() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ["42": 6, "43": 8], notes: ["42": "Movie", "43": "Show"]))
        let attachments = try [42, 43].map {
            UserRatingManager.LegacyAttachment(entry: try XCTUnwrap(manager.legacyEntry(for: $0)), isMovie: $0 == 42)
        }
        XCTAssertEqual(manager.attachLegacyEntries(attachments, expectedProfileID: owner), 2)
        let captured = try XCTUnwrap(manager.ratingsAndNotes(forProfile: owner))
        let exported = backup(ratings: captured.ratings, notes: captured.notes, legacyAttachments: captured.legacyAttachments)
        let snapshot = profileSnapshot(owner: owner, ratings: captured.ratings, notes: captured.notes,
                                       legacyAttachments: captured.legacyAttachments)
        let invalidReceipt = UserRatingManager.LegacyAttachmentReceipt(destinationKey: "movie:44", attachedAt: Date(), rating: 8, note: "Show")
        let partialMetadata = ["42": try XCTUnwrap(captured.legacyAttachments["42"]), "43": invalidReceipt]
        let partialJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(partialMetadata))
        let receiptValues: [Any?] = [nil, NSNull(), "unreadable metadata", partialJSON]
        for receiptValue in receiptValues {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(exported)) as? [String: Any])
            object["userRatingLegacyAttachments"] = receiptValue
            let decoded = try JSONDecoder().decode(BackupData.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertNil(decoded.userRatingLegacyAttachments)
            XCTAssertTrue(decoded.hasUserRatings)
            XCTAssertTrue(manager.restoreRatingsAndNotes(
                ratings: decoded.userRatings, notes: decoded.userRatingNotes, legacyAttachments: decoded.userRatingLegacyAttachments
            ))
            var profileObject = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
            profileObject["userRatingLegacyAttachments"] = receiptValue
            let decodedProfile = try JSONDecoder().decode(BackupProfileSnapshot.self, from: JSONSerialization.data(withJSONObject: profileObject))
            XCTAssertNil(decodedProfile.userRatingLegacyAttachments)
            XCTAssertTrue(decodedProfile.ratingsWereCaptured)
            XCTAssertTrue(manager.restoreRatingsAndNotes(
                ratings: decodedProfile.userRatings, notes: decodedProfile.userRatingNotes,
                legacyAttachments: decodedProfile.userRatingLegacyAttachments, forProfile: owner
            ))
            let reopened = UserRatingManager(profileID: owner, fileURL: file)
            XCTAssertEqual(reopened.getLegacyAttachmentsForBackup(), captured.legacyAttachments)
            XCTAssertEqual(reopened.getRatingsForBackup(), captured.ratings)
            XCTAssertEqual(reopened.getNotesForBackup(), captured.notes)
        }
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: captured.ratings, notes: captured.notes, legacyAttachments: [:]))
        XCTAssertTrue(UserRatingManager(profileID: owner, fileURL: file).getLegacyAttachmentsForBackup().isEmpty)
    }

    func testOldBackupWithLiveBareReviewRevokesOnlyThatReviewReceipt() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ["42": 6, "43": 8], notes: ["42": "Movie", "43": "Show"]))
        let attachments = try [42, 43].map {
            UserRatingManager.LegacyAttachment(entry: try XCTUnwrap(manager.legacyEntry(for: $0)), isMovie: $0 == 42)
        }
        XCTAssertEqual(manager.attachLegacyEntries(attachments, expectedProfileID: owner), 2)
        let receipts = manager.getLegacyAttachmentsForBackup()
        let exported = backup(ratings: ["42": 6, "tv:43": 8], notes: ["42": "Movie", "tv:43": "Show"])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(exported)) as? [String: Any])
        XCTAssertNil(object["userRatingLegacyAttachments"])
        let decoded = try JSONDecoder().decode(BackupData.self, from: JSONEncoder().encode(exported))
        XCTAssertNil(decoded.userRatingLegacyAttachments)

        XCTAssertTrue(manager.restoreRatingsAndNotes(
            ratings: decoded.userRatings, notes: decoded.userRatingNotes, legacyAttachments: decoded.userRatingLegacyAttachments
        ))

        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.rating(for: 42), 6)
        XCTAssertEqual(reopened.note(for: 42), "Movie")
        XCTAssertNil(reopened.getLegacyAttachmentsForBackup()["42"])
        XCTAssertEqual(reopened.getLegacyAttachmentsForBackup()["43"], receipts["43"])
        reopened.removeRating(for: 43, isMovie: false)
        reopened.setNote("", for: 43, isMovie: false)
        XCTAssertEqual(reopened.getLegacyAttachmentsForBackup()["43"], receipts["43"])
        reopened.setNote("", for: 43)
        XCTAssertEqual(reopened.getLegacyAttachmentsForBackup()["43"], receipts["43"])
        reopened.setNote("New legacy note", for: 43)
        XCTAssertNil(reopened.getLegacyAttachmentsForBackup()["43"])
        let authored = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(authored.note(for: 43), "New legacy note")
        XCTAssertNil(authored.getLegacyAttachmentsForBackup()["43"])
    }

    func testReceiptMetadataDoesNotAuthorizeAnIncompleteRatingBackup() throws {
        let receipt = UserRatingManager.LegacyAttachmentReceipt(destinationKey: "tv:42", attachedAt: Date(), rating: 6, note: "Review")
        let exported = backup(ratings: ["tv:42": 6], notes: ["tv:42": "Review"], legacyAttachments: ["42": receipt])
        let snapshot = profileSnapshot(owner: UUID(), ratings: exported.userRatings, notes: exported.userRatingNotes,
                                       legacyAttachments: ["42": receipt])
        for missingKey in ["userRatings", "userRatingNotes"] {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(exported)) as? [String: Any])
            object.removeValue(forKey: missingKey)
            let decoded = try JSONDecoder().decode(BackupData.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertFalse(decoded.hasUserRatings)
            let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
            XCTAssertNil(encoded["userRatingLegacyAttachments"])
            var profileObject = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
            profileObject.removeValue(forKey: missingKey)
            let decodedProfile = try JSONDecoder().decode(BackupProfileSnapshot.self, from: JSONSerialization.data(withJSONObject: profileObject))
            XCTAssertFalse(decodedProfile.ratingsWereCaptured)
            let encodedProfile = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decodedProfile)) as? [String: Any])
            XCTAssertNil(encodedProfile["userRatingLegacyAttachments"])
        }
    }

    func testMetadataOnlyDeletedLegacyReceiptSurvivesBackupAndFreshRestore() throws {
        let (owner, file) = try store()
        let receipt = UserRatingManager.LegacyAttachmentReceipt(destinationKey: nil, attachedAt: Date(), rating: nil, note: "")
        let exported = backup(ratings: [:], notes: [:], legacyAttachments: ["42": receipt])
        let decoded = try JSONDecoder().decode(BackupData.self, from: JSONEncoder().encode(exported))
        let snapshot = profileSnapshot(owner: owner, ratings: [:], notes: [:], legacyAttachments: ["42": receipt])
        let decodedProfile = try JSONDecoder().decode(BackupProfileSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(decoded.userRatingLegacyAttachments, ["42": receipt])
        XCTAssertEqual(decodedProfile.userRatingLegacyAttachments, ["42": receipt])
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(
            ratings: decoded.userRatings, notes: decoded.userRatingNotes, legacyAttachments: decoded.userRatingLegacyAttachments
        ))
        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(reopened.allEntries().isEmpty)
        XCTAssertEqual(reopened.getLegacyAttachmentsForBackup(), ["42": receipt])
    }

    func testTrustedFutureReceiptIsPreservedLocallyAndRefusesLossyBackupExport() throws {
        let (owner, file) = try store()
        let receipt = UserRatingManager.LegacyAttachmentReceipt(
            destinationKey: "tv:42", attachedAt: Date(timeIntervalSinceNow: 60 * 24 * 60 * 60), rating: 6, note: "Review"
        )
        let receiptJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(["42": receipt]))
        let localStore: [String: Any] = ["ratings": ["tv:42": 6], "notes": ["tv:42": "Review"], "legacyAttachments": receiptJSON]
        try JSONSerialization.data(withJSONObject: localStore).write(to: file)
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertFalse(manager.hasUnreadableStore)
        let captured = try XCTUnwrap(manager.ratingsAndNotes(forProfile: owner))
        XCTAssertEqual(captured.legacyAttachments, ["42": receipt])
        let exported = backup(ratings: captured.ratings, notes: captured.notes, legacyAttachments: captured.legacyAttachments)
        let snapshot = profileSnapshot(owner: owner, ratings: captured.ratings, notes: captured.notes,
                                       legacyAttachments: captured.legacyAttachments)
        XCTAssertEqual(exported.userRatingLegacyAttachments, captured.legacyAttachments)
        XCTAssertThrowsError(try JSONEncoder().encode(exported)) { error in
            guard case EncodingError.invalidValue(_, let context) = error else {
                XCTFail("Expected receipt export validation failure")
                return
            }
            XCTAssertEqual(context.codingPath.last?.stringValue, "userRatingLegacyAttachments")
        }
        XCTAssertThrowsError(try JSONEncoder().encode(snapshot)) { error in
            guard case EncodingError.invalidValue(_, let context) = error else {
                XCTFail("Expected profile receipt export validation failure")
                return
            }
            XCTAssertEqual(context.codingPath.last?.stringValue, "userRatingLegacyAttachments")
        }
        XCTAssertEqual(manager.getLegacyAttachmentsForBackup(), captured.legacyAttachments)
        XCTAssertNil(BackupData.sanitizedUserRatingLegacyAttachments(captured.legacyAttachments))
        XCTAssertEqual(BackupData.sanitizedUserRatingLegacyAttachments(captured.legacyAttachments, trustedLocal: true), captured.legacyAttachments)
    }

    func testFailedBackupReceiptRestorePreservesPreviouslyDurableReviewsAndReceipts() throws {
        let (owner, file) = try store()
        let manager = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertTrue(manager.restoreRatingsAndNotes(ratings: ["42": 6], notes: ["42": "Retain movie"]))
        let entry = try XCTUnwrap(manager.legacyEntry(for: 42))
        XCTAssertTrue(manager.attachLegacyEntry(entry, isMovie: true, expectedProfileID: owner))
        let captured = try XCTUnwrap(manager.ratingsAndNotes(forProfile: owner))
        let revision = manager.mediaStateRevision
        let bytes = try Data(contentsOf: file)
        let retainedFile = file.appendingPathExtension("retained")
        try FileManager.default.moveItem(at: file, to: retainedFile)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let receipt = UserRatingManager.LegacyAttachmentReceipt(destinationKey: "tv:43", attachedAt: Date(), rating: 8, note: "Incoming show")
        let decoded = try JSONDecoder().decode(BackupData.self, from: JSONEncoder().encode(
            backup(ratings: ["tv:43": 8], notes: ["tv:43": "Incoming show"], legacyAttachments: ["43": receipt])
        ))

        XCTAssertFalse(manager.restoreRatingsAndNotes(
            ratings: decoded.userRatings, notes: decoded.userRatingNotes, legacyAttachments: decoded.userRatingLegacyAttachments
        ))

        XCTAssertEqual(manager.getRatingsForBackup(), captured.ratings)
        XCTAssertEqual(manager.getNotesForBackup(), captured.notes)
        XCTAssertEqual(manager.getLegacyAttachmentsForBackup(), captured.legacyAttachments)
        XCTAssertEqual(manager.mediaStateRevision, revision)
        XCTAssertEqual(try Data(contentsOf: retainedFile), bytes)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: retainedFile, to: file)
        let reopened = UserRatingManager(profileID: owner, fileURL: file)
        XCTAssertEqual(reopened.getRatingsForBackup(), captured.ratings)
        XCTAssertEqual(reopened.getNotesForBackup(), captured.notes)
        XCTAssertEqual(reopened.getLegacyAttachmentsForBackup(), captured.legacyAttachments)
    }

    func testTypedRatingBackupPreservesLegacyKeysAndCanonicalizesDuplicates() {
        let ratings = BackupData.sanitizedUserRatings(["42": 6, "movie:42": 8, "tv:42": 3.5, "tv:042": 5])
        XCTAssertEqual(ratings["42"], 6)
        XCTAssertEqual(ratings["movie:42"], 8)
        XCTAssertNotNil(ratings["tv:42"])
        XCTAssertEqual(ratings.count, 3)
        let notes = BackupData.sanitizedUserRatingNotes(["42": "legacy", "movie:42": "movie", "tv:42": "series"])
        XCTAssertEqual(notes, ["42": "legacy", "movie:42": "movie", "tv:42": "series"])
    }

    func testTypedRatingEnvelopeRoundTripsWithoutAdditionalCloudFields() throws {
        for isMovie in [nil, true, false] as [Bool?] {
            let key = UserRatingManager.storageKey(tmdbID: 42, isMovie: isMovie)
            var fields: [String: Any] = ["tmdbID": 42, "rating": 8.5, "note": "Fixture"]
            if let isMovie { fields["isMovie"] = isMovie }
            let name = MediaStateRecordName.make(kind: .rating, identifier: key, profileID: UUID())
            let envelope = MediaStateEnvelope(recordName: name, kind: .rating, payload: try JSONSerialization.data(withJSONObject: fields, options: .sortedKeys), modifiedAt: Date())
            XCTAssertNil(MediaStateEnvelopeValidator.rejectionReason(for: envelope, dictionaryKey: name, isLocalArchive: true))
            XCTAssertEqual(try JSONDecoder().decode(MediaStateEnvelope.self, from: JSONEncoder().encode(envelope)), envelope)
        }
    }
}
