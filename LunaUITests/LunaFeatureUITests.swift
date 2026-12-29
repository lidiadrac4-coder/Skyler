import XCTest

final class LunaFeatureUITests: XCTestCase {
    private let app = XCUIApplication()
    private var restorations: [() throws -> Void] = []
    private var activeSettingsPage: String?
    private var suppressScreenshots = false

    private enum UIInteractionError: Error {
        case unavailable(String)
        case unexpectedValue(String)
        case timedOut(String)
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        suppressScreenshots = false
        app.launchArguments = [
            "-experimentalOneDriveSyncEnabled", "NO",
            "-eclipseSyncSettingsAcrossDevicesV1", "NO",
            "-eclipseProfileAsksOnLaunchV1", "NO",
            "-eclipseOnboardingCompletedV1", "YES",
            "-eclipseAppHubNoticeSeenV1", "YES"
        ]
    }

    override func tearDownWithError() throws {
        continueAfterFailure = true
        capture(name)
        var failures: [String] = []
        for restore in restorations.reversed() {
            do {
                try restore()
            } catch {
                failures.append(String(describing: error))
            }
        }
        restorations = []
        XCTAssertTrue(failures.isEmpty, "Could not restore the original settings through the UI: \(failures.joined(separator: "; "))")
    }

    func testQuickActionsOpensSettingsAndFindsAutoplay() throws {
        try openSettingFromLaunch("Autoplay Next Episode")
        try verifyToggleRoundTrip(label: "Autoplay Next Episode", search: "Autoplay Next Episode")
    }

    func testAlternatePosterResumesAfterPendingDetailCacheRevisit() throws {
        guard ProcessInfo.processInfo.environment["LUNA_UI_POSTER_AUDIT"] == "1" else {
            throw XCTSkip("Set LUNA_UI_POSTER_AUDIT=1 to verify read-only poster cache navigation.")
        }
        app.launchArguments += [
            "-experimentalFeaturesEnabled", "YES",
            "-mediaDetailTitleArtworkEnabled", "YES",
            "-mediaDetailAlternatePosterEnabled", "YES",
            "-eclipseProfileAsksOnLaunchV1", "NO",
            "-eclipseOnboardingCompletedV1", "YES",
            "-eclipseAppHubNoticeSeenV1", "YES"
        ]
        app.launchEnvironment["LUNA_UI_POSTER_AUDIT"] = "1"
        app.launch()
        let standard = app.tabBars.buttons["Search"].firstMatch
        let modern = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", "Search", "magnifyingglass")).firstMatch
        XCTAssertTrue(waitUntil(timeout: 30) { standard.exists || modern.exists }, app.debugDescription)
        (standard.exists ? standard : modern).tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText("Jurassic Park\n")
        let result = app.buttons["media.search.result.movie-329"]
        XCTAssertTrue(result.waitForExistence(timeout: 45), app.debugDescription)
        result.tap()
        let receipt = app.descendants(matching: .any)["mediaDetail.posterAudit"].firstMatch
        let back = app.buttons["Back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(waitUntil(timeout: 60) { receipt.exists && (receipt.value as? String)?.hasPrefix("pending;movie:329;fresh;") == true }, app.debugDescription)
        back.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        result.tap()
        XCTAssertTrue(waitUntil(timeout: 90) { receipt.exists && (receipt.value as? String)?.hasPrefix("resolved;movie:329;cache;/") == true }, app.debugDescription)
        let selected = try XCTUnwrap(receipt.value as? String)
        let evidence = XCTAttachment(string: selected)
        evidence.name = "Jurassic Park poster resumed from detail cache"
        evidence.lifetime = .keepAlways
        add(evidence)
        capture("Jurassic Park alternate poster after cancelled cold navigation")
        back.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        result.tap()
        XCTAssertTrue(waitUntil(timeout: 15) { receipt.exists && (receipt.value as? String) == selected }, app.debugDescription)
        capture("Jurassic Park alternate poster retained on second cache revisit")
    }

    func testMPVDoubleTapSeekPreservesControlVisibility() throws {
        guard let fixture = ProcessInfo.processInfo.environment["LUNA_UI_FIXTURE_URL"],
              let url = URL(string: fixture), url.isFileURL else {
            throw XCTSkip("Set LUNA_UI_FIXTURE_URL to a simulator-accessible audio/video fixture.")
        }
        app.launchArguments += [
            "-playerDoubleTapSeekEnabled", "YES",
            "-playerCenterTapPlayPauseEnabled", "NO"
        ]
        app.launchEnvironment["LUNA_DEBUG_AUTOPLAY_URL"] = fixture
        app.launchEnvironment["LUNA_DEBUG_HWDEC"] = "no"
        app.launch()
        let playback = app.buttons["player.playPause"]
        XCTAssertTrue(playback.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(waitUntil(timeout: 10) { playback.label == "Pause" })
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.35))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.35))
        if playback.isHittable { left.tap() }
        XCTAssertTrue(waitUntil(timeout: 5) { !playback.isHittable })
        for surface in [left, right] {
            surface.doubleTap()
            XCTAssertFalse(playback.isHittable, "Double-tap seeking must leave hidden controls hidden.")
            Thread.sleep(forTimeInterval: 0.5)
            XCTAssertFalse(playback.isHittable, "A pending single tap must not reveal controls after seeking.")
        }
        left.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { playback.isHittable }, "Single taps must still reveal controls.")
        right.doubleTap()
        XCTAssertTrue(playback.isHittable, "Double-tap seeking must preserve visible controls.")
        left.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { !playback.isHittable }, "Single taps must still hide controls.")
        capture("MPV controls hidden after double-tap seeking")
        left.tap()
        let close = app.buttons["player.close"]
        XCTAssertTrue(waitUntil(timeout: 5) { close.isHittable })
        close.tap()
    }

    func testMPVReturnsFromBackgroundWithoutPictureInPicture() throws {
        guard let fixture = ProcessInfo.processInfo.environment["LUNA_UI_FIXTURE_URL"],
              let url = URL(string: fixture), url.isFileURL else {
            throw XCTSkip("Set LUNA_UI_FIXTURE_URL to a simulator-accessible audio/video fixture.")
        }
        app.launchArguments += [
            "-mpvAppExitPictureInPictureEnabled", "NO",
            "-defaultPlaybackSpeed", "1"
        ]
        app.launchEnvironment["LUNA_DEBUG_AUTOPLAY_URL"] = fixture
        app.launchEnvironment["LUNA_DEBUG_HWDEC"] = "no"
        if let logPath = ProcessInfo.processInfo.environment["LUNA_UI_MPV_LOG_PATH"] {
            app.launchEnvironment["LUNA_DEBUG_MPV_LOG_FILE"] = logPath
        }
        app.launch()
        let playback = app.buttons["player.playPause"]
        XCTAssertTrue(playback.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(waitUntil(timeout: 10) { playback.label == "Pause" })

        for cycle in 1...2 {
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
            Thread.sleep(forTimeInterval: 2)
            app.activate()
            if !playback.waitForExistence(timeout: 2) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
            }
            XCTAssertTrue(playback.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(waitUntil(timeout: 10) { playback.label == "Pause" }, app.debugDescription)
            capture("MPV inline after background cycle \(cycle)")
        }

        if !playback.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        }
        XCTAssertTrue(playback.isHittable)
        playback.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { playback.label == "Play" })
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        if !playback.waitForExistence(timeout: 2) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        }
        XCTAssertTrue(playback.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(playback.label, "Play", "Foreground recovery must preserve the user's pause intent.")
        Thread.sleep(forTimeInterval: 2)
        if !playback.waitForExistence(timeout: 1) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        }
        XCTAssertTrue(playback.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(playback.label, "Play", "Foreground recovery must preserve the user's pause intent.")
        capture("MPV paused after background cycle")
        let close = app.buttons["player.close"]
        if close.exists, close.isHittable { close.tap() }
    }

    func testImageDataSaverChangesAndPersists() throws {
        try openSettingFromLaunch("Image Data Saver")
        try verifyToggleRoundTrip(label: "Image Data Saver", search: "Image Data Saver", checkPersistence: true)
    }

    func testRememberedPlaybackChoiceChangesAndPersists() throws {
        try openSettingFromLaunch("Remember Last Choice per Show")
        try verifyToggleRoundTrip(label: "Remember Last Choice per Show", search: "Remember Last Choice per Show", checkPersistence: true)
        XCTAssertTrue(app.buttons["Clear Remembered Choices"].exists)
    }

    func testExtraSourceLanguageFilterSavesAndRestoresThroughSettings() throws {
        try openSettingFromLaunch("Languages to Include")
        try openStreamLanguagePicker("Languages to Include")
        var includedOriginals: [(id: String, query: String, selected: Bool)] = []
        restorations.append { [self] in
            try openSettingFromLaunch("Languages to Include")
            try openStreamLanguagePicker("Languages to Include")
            for original in includedOriginals {
                try setStreamLanguageSelection(id: original.id, query: original.query, selected: original.selected)
            }
            try closeStreamLanguagePicker()
        }
        for (id, query) in [("en", "ENG"), ("yo", "Yoruba"), ("pt-BR", "Brazil")] {
            let original = try streamLanguageSelection(id: id, query: query)
            includedOriginals.append((id: id, query: query, selected: original))
            if !original { try setStreamLanguageSelection(id: id, query: query, selected: true) }
        }
        capture("Searchable Brazilian Portuguese included")
        try closeStreamLanguagePicker()

        try openSettingFromLaunch("Languages to Include")
        try openStreamLanguagePicker("Languages to Include")
        for (id, query) in [("en", "ENG"), ("yo", "Yoruba"), ("pt-BR", "Brazil")] {
            XCTAssertTrue(try streamLanguageSelection(id: id, query: query))
        }
        try closeStreamLanguagePicker()
        try openStreamLanguagePicker("Languages to Exclude")
        let originalExcludedEnglish = try streamLanguageSelection(id: "en", query: "English")
        if !originalExcludedEnglish {
            restorations.append { [self] in
                try restoreStreamLanguageSelection(title: "Languages to Exclude", id: "en", query: "English", selected: originalExcludedEnglish)
            }
            try setStreamLanguageSelection(id: "en", query: "English", selected: true)
        }
        XCTAssertTrue(app.staticTexts["Excluded languages take priority"].firstMatch.exists)
        capture("English exclusion conflict explained")
        try closeStreamLanguagePicker()
        try openSettingFromLaunch("Languages to Exclude")
        try openStreamLanguagePicker("Languages to Exclude")
        XCTAssertTrue(try streamLanguageSelection(id: "en", query: "English"))
        try closeStreamLanguagePicker()
    }

    func testPlayerLanguagePickerSearchesBroadCatalog() throws {
        try openSettingFromLaunch("Auto Audio Language")
        let preference = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Auto Audio Language")).firstMatch
        try reveal(preference)
        preference.tap()
        try waitForSettingsPage(["Auto Audio Language"])
        for (id, query) in [("yo", "Yoruba"), ("bo", "tib"), ("pt-BR", "Brazil")] {
            try searchLanguagePicker(query)
            XCTAssertTrue(app.buttons["player-language-option-\(id)"].waitForExistence(timeout: 5))
        }
        capture("Player language catalog searches regional variants")
    }

    private func openStreamLanguagePicker(_ title: String) throws {
        let identifier = title == "Languages to Include" ? "settings.services.includedLanguages" : "settings.services.excludedLanguages"
        let button = app.buttons[identifier].firstMatch
        try reveal(button)
        button.tap()
        try waitForSettingsPage([title])
    }

    private func closeStreamLanguagePicker() throws {
        let cancelSearch = app.buttons["Cancel"].firstMatch
        if cancelSearch.exists, cancelSearch.isHittable {
            cancelSearch.tap()
        } else {
            let closeSearch = app.toolbars.buttons["close"].firstMatch
            if closeSearch.exists, closeSearch.isHittable { closeSearch.tap() }
        }
        let done = app.buttons["stream-language-done"].firstMatch
        guard done.waitForExistence(timeout: 5), done.isHittable else {
            throw UIInteractionError.unavailable("The language picker cannot close: \(app.debugDescription)")
        }
        done.tap()
        try waitForSettingsPage(["Extra Source Settings"])
    }

    private func searchLanguagePicker(_ query: String) throws {
        let field = app.searchFields["Search languages or codes"].firstMatch
        guard field.waitForExistence(timeout: 5) else {
            throw UIInteractionError.unavailable("Language search is unavailable.")
        }
        if field.value as? String == query {
            activeSettingsPage = nil
            return
        }
        field.tap()
        if let value = field.value as? String, value != field.placeholderValue, !value.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        field.typeText(query)
        activeSettingsPage = nil
    }

    private func streamLanguageSelection(id: String, query: String) throws -> Bool {
        try searchLanguagePicker(query)
        let row = app.buttons["stream-language-option-\(id)"].firstMatch
        guard row.waitForExistence(timeout: 5) else {
            throw UIInteractionError.unavailable("The language catalog did not find \(id).")
        }
        try reveal(row)
        return row.isSelected
    }

    private func setStreamLanguageSelection(id: String, query: String, selected: Bool) throws {
        let actual = try streamLanguageSelection(id: id, query: query)
        if actual == selected { return }
        let row = app.buttons["stream-language-option-\(id)"].firstMatch
        guard row.isEnabled else { throw UIInteractionError.unavailable("The language selection limit has been reached.") }
        row.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { row.isSelected == selected })
    }

    private func restoreStreamLanguageSelection(title: String, id: String, query: String, selected: Bool) throws {
        try openSettingFromLaunch(title)
        try openStreamLanguagePicker(title)
        try setStreamLanguageSelection(id: id, query: query, selected: selected)
        try closeStreamLanguagePicker()
    }

    func testAnimationOffers60And120FramesPerSecond() throws {
        try openSettingFromLaunch("Animation Frame Rate")
        let identifier = "settings.appearance.animationFrameRate"
        let original = try menuValue(identifier, options: ["20 FPS", "30 FPS", "60 FPS", "120 FPS"])
        restorations.append { [self] in
            try openSettingFromLaunch("Animation Frame Rate")
            try selectMenu(identifier, value: original)
        }
        try selectMenu(identifier, value: "60 FPS")
        capture("Background animation at 60 FPS")
        try selectMenu(identifier, value: "120 FPS")
        capture("Background animation at 120 FPS")
        try openSettingFromLaunch("Animation Frame Rate")
        XCTAssertEqual(try menuValue(identifier, options: ["20 FPS", "30 FPS", "60 FPS", "120 FPS"]), "120 FPS")
        try selectMenu(identifier, value: original)
        restorations.removeLast()
    }

    func testDownloadConcurrencyAndFillerControls() throws {
        try openSettingFromLaunch("Concurrent Downloads")
        let overallID = "settings.storage.concurrentDownloads"
        let hlsID = "settings.storage.concurrentHLSDownloads"
        let options = ["1", "2", "3", "4"]
        let originalOverall = try menuValue(overallID, options: options)
        let originalHLS = try menuValue(hlsID, options: options)
        restorations.append { [self] in
            try openSettingFromLaunch("Concurrent Downloads")
            try selectMenu(overallID, value: originalOverall)
            try selectMenu(hlsID, value: originalHLS)
        }
        let expectedOverall = originalOverall == "4" ? "1" : "4"
        let expectedHLS = originalHLS == "4" ? "1" : "4"
        try selectMenu(overallID, value: expectedOverall == "4" ? "1" : "4")
        try selectMenu(hlsID, value: expectedHLS == "4" ? "1" : "4")
        try selectMenu(overallID, value: expectedOverall)
        try selectMenu(hlsID, value: expectedHLS)
        capture("Overall and HLS download limits")
        try openSettingFromLaunch("Concurrent Downloads")
        XCTAssertEqual(try menuValue(overallID, options: options), expectedOverall)
        XCTAssertEqual(try menuValue(hlsID, options: options), expectedHLS)
        try verifyToggleRoundTrip(label: "Skip Filler in Download All", search: "Concurrent Downloads")
        try selectMenu(overallID, value: originalOverall)
        try selectMenu(hlsID, value: originalHLS)
        restorations.removeLast()
    }

    func testHLSBackgroundDownloadToggleAvailabilityAndPersistence() throws {
        try openSettingFromLaunch("Concurrent Downloads")
        let identifier = "settings.storage.hlsBackgroundDownloads"
        let control = app.switches[identifier].firstMatch
        if #available(iOS 26.0, *) {
            XCTAssertTrue(control.waitForExistence(timeout: 5), app.debugDescription)
            let label = "HLS Background Downloads"
            let original = try switchValue(label)
            restorations.append { [self] in
                try openSettingFromLaunch("Concurrent Downloads")
                try setSwitch(label, to: original)
            }
            try setSwitch(label, to: true)
            try openSettingFromLaunch("Concurrent Downloads")
            XCTAssertTrue(try switchValue(label))
            try setSwitch(label, to: false)
            try openSettingFromLaunch("Concurrent Downloads")
            XCTAssertFalse(try switchValue(label))
            try setSwitch(label, to: original)
            restorations.removeLast()
        } else {
            XCTAssertFalse(control.exists)
        }
    }

    func testBeerusEpisodeMetadataKeepsTheNewSeriesIdentity() throws {
        try openAnimeMetadataDetail(title: "Dragon Ball Super: Beerus", tmdbID: 312359)
        try verifyAnimeSeasonMetadata(seasonNumber: 1, firstEpisodeTitle: "The God Who Destroys")
        let first = app.buttons["mediaDetail.episode.s1.e1"]
        XCTAssertTrue(first.label.contains("24m"), first.debugDescription)
        XCTAssertTrue(first.label.localizedCaseInsensitiveContains("Goku"), first.debugDescription)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mediaDetail.episode.s1."))
        XCTAssertEqual(rows.count, 1, app.debugDescription)
        let picker = app.buttons["mediaDetail.seasonPicker"]
        try revealAnimeDetailElement(picker)
        picker.tap()
        XCTAssertFalse(app.buttons["mediaDetail.season.2"].exists, app.debugDescription)
        XCTAssertFalse(app.buttons["mediaDetail.season.3"].exists, app.debugDescription)
        app.buttons["mediaDetail.season.1"].tap()
        capture("Beerus has its own first episode and no older Dragon Ball seasons")
    }

    func testApothecaryEpisodeMetadataAndHiddenUpcomingSeason() throws {
        try openAnimeMetadataDetail(title: "The Apothecary Diaries", tmdbID: 220542)
        try verifyAnimeSeasonMetadata(seasonNumber: 1, firstEpisodeTitle: "Maomao")
        try verifyAnimeSeasonMetadata(seasonNumber: 2, firstEpisodeTitle: "Maomao and Maomao")
        try verifyAnimeSeasonMetadata(seasonNumber: 3, firstEpisodeTitle: "Locusts")
        try selectAnimeSeason(4)
        let empty = app.staticTexts["mediaDetail.noAiredEpisodes"]
        XCTAssertTrue(empty.waitForExistence(timeout: 60), app.debugDescription)
        try revealAnimeDetailElement(empty)
        let episodeRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mediaDetail.episode.s4."))
        XCTAssertEqual(episodeRows.count, 0, app.debugDescription)
        XCTAssertFalse(app.buttons["mediaDetail.episode.s4.e1"].exists, app.debugDescription)
        capture("Apothecary upcoming season has no aired episodes")
        try verifyAnimeSeasonMetadata(seasonNumber: 2, firstEpisodeTitle: "Maomao and Maomao")
    }

    func testLinkClickEpisodeMetadataDoesNotRegress() throws {
        try openAnimeMetadataDetail(title: "Link Click", tmdbID: 123542)
        try verifyAnimeSeasonMetadata(seasonNumber: 1, firstEpisodeTitle: "EMMA")
        try verifyAnimeSeasonMetadata(seasonNumber: 3, firstEpisodeTitle: "So Time Begins to Flow Again")
        try verifyAnimeSeasonMetadata(seasonNumber: 1, firstEpisodeTitle: "EMMA")
    }

    func testSaikiCompiledEpisodesHaveMetadataWithoutDuplicatedShortRows() throws {
        try openAnimeMetadataDetail(title: "The Disastrous Life of Saiki K.", tmdbID: 67676)
        try verifyAnimeSeasonMetadata(seasonNumber: 1, firstEpisodeTitle: "The Disastrous Life of a Psychic")
        let finalEpisode = app.buttons["mediaDetail.episode.s1.e24"]
        let followingSection = app.staticTexts["Stills"].firstMatch
        try revealAnimeDetailElement(finalEpisode, episodePosition: (season: 1, episode: 24),
            followingEpisodeSection: followingSection)
        XCTAssertTrue(finalEpisode.label.localizedCaseInsensitiveContains("Talent Blossoms"), finalEpisode.debugDescription)
        try revealAnimeDetailElement(followingSection, lastEpisodePosition: (season: 1, episode: 24))
        XCTAssertFalse(app.buttons["mediaDetail.episode.s1.e25"].exists, app.debugDescription)
        capture("Saiki details follow the twenty-fourth compilation without extra episode rows")
        try revealAnimeDetailElement(finalEpisode, episodePosition: (season: 1, episode: 24),
            followingEpisodeSection: followingSection)
        capture("Saiki season one ends at the verified twenty-fourth compilation")
        try revealAnimeDetailElement(app.buttons["mediaDetail.episode.s1.e1"], episodePosition: (season: 1, episode: 1),
            followingEpisodeSection: followingSection)
        try verifyAnimeSeasonMetadata(seasonNumber: 2, firstEpisodeTitle: "Restarting! Everyday Life")
    }

    func testRazbliutoFeatureMetadataUsesTheFullMovie() throws {
        try openAnimeMetadataDetail(title: "Great Pretender", tmdbID: 93816)
        try verifyAnimeSeasonMetadata(seasonNumber: 2, firstEpisodeTitle: "GREAT PRETENDER razbliuto")
        XCTAssertFalse(app.buttons["mediaDetail.episode.s2.e2"].exists, app.debugDescription)
        capture("Razbliuto displays one full feature with movie metadata")
    }

    private func openAnimeMetadataDetail(title: String, tmdbID: Int) throws {
        guard ProcessInfo.processInfo.environment["LUNA_UI_ANIME_METADATA"] == "1" else {
            throw XCTSkip("Set LUNA_UI_ANIME_METADATA=1 to verify current anime metadata.")
        }
        app.launchArguments += [
            "-showUnairedEpisodes", "NO",
            "-seasonMenu", "YES",
            "-horizontalEpisodeList", "NO",
            "-mediaDetailHiddenElements", "",
            "-mediaDetailElementOrder", "episodes,overview,actions,details,cast,ratingNotes,stills,trailers,similarTitles"
        ]
        restartApp()
        let standard = app.tabBars.buttons["Search"].firstMatch
        let modern = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", "Search", "magnifyingglass")).firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in standard.exists || modern.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed, app.debugDescription)
        (standard.exists ? standard : modern).tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText(title + "\n")
        let result = app.buttons["media.search.result.tv-\(tmdbID)"]
        XCTAssertTrue(result.waitForExistence(timeout: 45), app.debugDescription)
        result.tap()
        let seasons = app.buttons["mediaDetail.seasonPicker"]
        XCTAssertTrue(seasons.waitForExistence(timeout: 90), app.debugDescription)
        try revealAnimeDetailElement(seasons)
    }

    private func selectAnimeSeason(_ number: Int) throws {
        let picker = app.buttons["mediaDetail.seasonPicker"]
        try revealAnimeDetailElement(picker)
        picker.tap()
        let season = app.buttons["mediaDetail.season.\(number)"]
        XCTAssertTrue(season.waitForExistence(timeout: 10), app.debugDescription)
        season.tap()
    }

    private func verifyAnimeSeasonMetadata(seasonNumber: Int, firstEpisodeTitle: String) throws {
        try selectAnimeSeason(seasonNumber)
        let episode = app.buttons["mediaDetail.episode.s\(seasonNumber).e1"]
        XCTAssertTrue(episode.waitForExistence(timeout: 60), app.debugDescription)
        try revealAnimeDetailElement(episode)
        XCTAssertTrue(episode.label.localizedCaseInsensitiveContains(firstEpisodeTitle), episode.debugDescription)
        XCTAssertFalse(app.staticTexts["mediaDetail.noAiredEpisodes"].exists, app.debugDescription)
        capture("Anime season \(seasonNumber) episode metadata")
    }

    private func revealAnimeDetailElement(
        _ element: XCUIElement,
        episodePosition: (season: Int, episode: Int)? = nil,
        lastEpisodePosition: (season: Int, episode: Int)? = nil,
        followingEpisodeSection: XCUIElement? = nil
    ) throws {
        let window = app.windows.firstMatch.frame
        let tabs = app.buttons.matching(NSPredicate(format: "label IN %@ AND identifier IN %@",
            ["Home", "Library", "Search", "History", "Settings", "Schedule", "Downloads"],
            ["house", "house.fill", "books.vertical", "books.vertical.fill", "magnifyingglass", "clock", "gear", "calendar", "arrow.down.circle.fill"]))
            .allElementsBoundByIndex.filter { $0.isHittable }.map(\.frame)
        let tabFrames = (app.tabBars.allElementsBoundByIndex.filter { $0.isHittable }.map(\.frame) + tabs)
            .filter {
                $0.origin.x.isFinite && $0.origin.y.isFinite && $0.width.isFinite && $0.height.isFinite
                    && $0.width > 0 && $0.height > 0 && $0.height <= 120 && window.intersects($0)
            }
        let top = tabFrames.filter { $0.maxY <= window.minY + window.height * 0.2 }.map(\.maxY).max() ?? window.minY
        let bottom = tabFrames.filter { $0.minY >= window.maxY - window.height * 0.2 }.map(\.minY).min() ?? window.maxY
        let viewport = CGRect(x: window.minX + 12, y: top + 12, width: window.width - 24, height: bottom - top - 24)
        guard viewport.width > 0, viewport.height > 0 else {
            throw UIInteractionError.unavailable("The anime detail page has no visible viewport.")
        }
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let maximumAttempts = episodePosition == nil && lastEpisodePosition == nil ? 16 : 64
        var missingEpisodeDirection: CGFloat = 1
        for _ in 0..<maximumAttempts {
            let visibleEpisodeRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mediaDetail.episode.s"))
                .allElementsBoundByIndex.filter {
                    let row = $0.frame
                    return row.width > 0 && row.height > 0 && viewport.intersection(row).height >= 24
                }
            if let lastEpisodePosition {
                let prefix = "mediaDetail.episode.s\(lastEpisodePosition.season).e"
                let episodeNumbers = visibleEpisodeRows.compactMap { row -> Int? in
                    guard row.identifier.hasPrefix(prefix) else { return nil }
                    return Int(row.identifier.dropFirst(prefix.count))
                }
                guard episodeNumbers.allSatisfy({ $0 <= lastEpisodePosition.episode }) else {
                    throw UIInteractionError.unavailable("The anime season displays episodes beyond its final compilation: \(episodeNumbers)")
                }
            }
            let frame = element.exists ? element.frame : .zero
            let hasFrame = frame.origin.x.isFinite && frame.origin.y.isFinite
                && frame.width.isFinite && frame.height.isFinite && frame.width > 0 && frame.height > 0
            if hasFrame, viewport.contains(CGPoint(x: frame.midX, y: frame.midY)), element.isHittable {
                return
            }
            let distance: CGFloat
            if hasFrame {
                distance = frame.midY - viewport.midY
            } else if let episodePosition {
                let prefix = "mediaDetail.episode.s\(episodePosition.season).e"
                let episodeNumbers = visibleEpisodeRows.compactMap { row -> Int? in
                    guard row.identifier.hasPrefix(prefix) else { return nil }
                    return Int(row.identifier.dropFirst(prefix.count))
                }
                if let maximumVisible = episodeNumbers.max(), maximumVisible < episodePosition.episode {
                    missingEpisodeDirection = 1
                } else if let minimumVisible = episodeNumbers.min(), minimumVisible > episodePosition.episode {
                    missingEpisodeDirection = -1
                } else if episodeNumbers.isEmpty, let followingEpisodeSection {
                    let followingFrame = followingEpisodeSection.exists ? followingEpisodeSection.frame : .zero
                    if followingFrame.width > 0, followingFrame.height > 0,
                       viewport.intersection(followingFrame).height >= 24 {
                        missingEpisodeDirection = -1
                    }
                }
                distance = viewport.height * 0.55 * missingEpisodeDirection
            } else if lastEpisodePosition != nil {
                distance = viewport.height * 0.55
            } else {
                distance = viewport.height * (visibleEpisodeRows.isEmpty ? 0.18 : -0.18)
            }
            let maximumMovement = viewport.height * (episodePosition == nil && lastEpisodePosition == nil ? 0.22 : 0.55)
            let movement = min(max(distance, -maximumMovement), maximumMovement)
            let startY = movement >= 0
                ? viewport.maxY - min(32, viewport.height * 0.1)
                : viewport.minY + viewport.height * 0.18
            origin.withOffset(CGVector(dx: viewport.midX, dy: startY))
                .press(forDuration: 0.1,
                       thenDragTo: origin.withOffset(CGVector(dx: viewport.midX, dy: startY - movement)),
                       withVelocity: .slow,
                       thenHoldForDuration: 0.2)
        }
        throw UIInteractionError.unavailable("The anime detail control is not visible: \(element.debugDescription)")
    }

    func testRetiredReaderNavigationIsNotExposed() throws {
        restartApp()
        let quickActions = app.buttons["Quick Actions"].firstMatch
        XCTAssertTrue(quickActions.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Switch to Media Mode"].exists, app.debugDescription)
        quickActions.tap()
        XCTAssertFalse(app.buttons["Switch to Reader Mode"].exists, app.debugDescription)
        XCTAssertFalse(app.tabBars.containing(.button, identifier: "History").firstMatch.exists, app.debugDescription)
        capture("Manga Reader navigation remains retired")
    }

    private func verifyToggleRoundTrip(label: String, search: String, checkPersistence: Bool = false) throws {
        let original = try switchValue(label)
        restorations.append { [self] in
            try openSettingFromLaunch(search)
            try setSwitch(label, to: original)
        }
        try setSwitch(label, to: !original)
        capture("\(label) changed")
        if checkPersistence {
            try openSettingFromLaunch(search)
            XCTAssertEqual(try switchValue(label), !original)
        }
        try setSwitch(label, to: original)
        restorations.removeLast()
    }

    private func switchValue(_ label: String) throws -> Bool {
        let control = app.switches[label].firstMatch
        try reveal(control)
        guard let value = control.value as? String, ["0", "1"].contains(value) else {
            throw UIInteractionError.unexpectedValue("Could not read the \(label) toggle.")
        }
        return value == "1"
    }

    private func setSwitch(_ label: String, to enabled: Bool) throws {
        let control = app.switches[label].firstMatch
        try reveal(control)
        if try switchValue(label) != enabled {
            let target = try switchTapTarget(control)
            target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let expected = enabled ? "1" : "0"
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: control)
        guard XCTWaiter.wait(for: [changed], timeout: 5) == .completed else {
            throw UIInteractionError.timedOut("The control did not reach its requested value.")
        }
    }

    private func switchTapTarget(_ control: XCUIElement) throws -> XCUIElement {
        let rowFrame = control.frame
        guard rowFrame.width > 100 else { return control }
        let nativeSwitches = app.switches.allElementsBoundByIndex.filter { candidate in
            let frame = candidate.frame
            return frame.width > 0 && frame.width <= 100 && frame.height > 0
                && rowFrame.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        guard nativeSwitches.count == 1, let target = nativeSwitches.first else {
            throw UIInteractionError.unavailable("Could not identify the native switch inside \(control.label).")
        }
        return target
    }

    private func menuValue(_ identifier: String, options: [String]) throws -> String {
        let control = app.buttons[identifier].firstMatch
        try reveal(control)
        guard let value = currentMenuValue(control, options: options) else {
            throw UIInteractionError.unexpectedValue("Could not read menu \(identifier): \(control.debugDescription)")
        }
        return value
    }

    private func currentMenuValue(_ control: XCUIElement, options: [String]) -> String? {
        if let value = control.value as? String, options.contains(value) { return value }
        if let label = options.first(where: { control.label == $0 || control.label.hasSuffix(", \($0)") }) { return label }
        let texts = control.staticTexts.allElementsBoundByIndex.map(\.label)
        return options.first(where: texts.contains)
    }

    private func selectMenu(_ identifier: String, value: String) throws {
        let control = app.buttons[identifier].firstMatch
        try reveal(control)
        control.tap()
        let option = app.buttons[value].firstMatch
        guard option.waitForExistence(timeout: 5) else {
            throw UIInteractionError.unavailable("Menu option \(value) is unavailable.")
        }
        option.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            currentMenuValue(app.buttons[identifier].firstMatch, options: [value]) == value
        }, object: nil)
        guard XCTWaiter.wait(for: [changed], timeout: 5) == .completed else {
            throw UIInteractionError.timedOut("The control did not reach its requested value.")
        }
    }

    private func openSettingFromLaunch(_ title: String) throws {
        restartApp()
        try openSettings()
        let searchTitle = title == "Assume Original Language for Untagged Streams" ? "Assume Original Language" : title
        try searchSettings(searchTitle)
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", searchTitle)).firstMatch
        guard result.waitForExistence(timeout: 10) else {
            throw UIInteractionError.unavailable("Settings search did not find \(title).")
        }
        result.tap()
        switch title {
        case "Animation Frame Rate":
            try waitForSettingsPage(["Appearance"])
            try openSettingsCategory("Motion & Startup")
        case "Image Data Saver":
            try waitForSettingsPage(["Appearance"])
            try openSettingsCategory("Detail Pages")
        case "Remember Last Choice per Show":
            try waitForSettingsPage(["Auto Mode"])
        case "Languages to Include", "Languages to Exclude", "Hide Streams Without Language Data",
             "Assume Original Language for Untagged Streams", "Treat Dubbed Anime Streams as English",
             "Hide Streams Without Detected Quality":
            try waitForSettingsPage(["Extra Source Settings"])
        case "Autoplay Next Episode", "Auto Audio Language":
            try waitForSettingsPage(["MPV Player", "Media Player"])
        case "Concurrent Downloads":
            try waitForSettingsPage(["Storage"])
        default:
            throw UIInteractionError.unavailable("No test navigation route exists for \(title).")
        }
    }

    private func waitForSettingsPage(_ titles: [String]) throws {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            titles.contains { app.navigationBars[$0].exists }
        }, object: nil)
        guard XCTWaiter.wait(for: [ready], timeout: 10) == .completed,
              let title = titles.first(where: { app.navigationBars[$0].exists }) else {
            throw UIInteractionError.unavailable("Settings did not open \(titles.joined(separator: " or ")).")
        }
        activeSettingsPage = title
    }

    private func openSettingsCategory(_ title: String) throws {
        let category = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, title + ",")).firstMatch
        try reveal(category)
        category.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        try waitForSettingsPage([title])
    }

    private func restartApp() {
        activeSettingsPage = nil
        if app.state != .notRunning { app.terminate() }
        app.launch()
    }

    private func openSettings() throws {
        let mediaMode = app.buttons["Switch to Media Mode"]
        if mediaMode.waitForExistence(timeout: 2) { mediaMode.tap() }
        let quickActions = app.buttons["Quick Actions"]
        guard quickActions.waitForExistence(timeout: 30) else {
            throw UIInteractionError.unavailable("Quick Actions is unavailable.")
        }
        let settings = app.buttons["Settings"].firstMatch
        let gear = app.buttons["gear"].firstMatch
        for _ in 0..<3 {
            if app.navigationBars["Settings"].exists {
                activeSettingsPage = "Settings"
                return
            }

            // The compact Quick Actions presentation can expose Settings
            // through its gear accessibility identifier. Do not toggle the
            // menu closed while its destination is animating into place.
            let settingsFrame = settings.exists ? settings.frame : .zero
            let gearFrame = gear.exists ? gear.frame : .zero
            let settingsVisible = settingsFrame.width > 0 && settingsFrame.height > 0
                && app.frame.intersects(settingsFrame)
            let gearVisible = gearFrame.width > 0 && gearFrame.height > 0
                && app.frame.intersects(gearFrame)
            let destination = settingsVisible ? settings : gearVisible ? gear
                : settings.exists ? settings : gear
            let destinationFrame = destination.exists ? destination.frame : .zero
            let destinationIsVisible = destinationFrame.width > 0
                && destinationFrame.height > 0
                && app.frame.intersects(destinationFrame)
            if destinationIsVisible {
                // Use the visible frame directly. XCTest's isHittable query
                // can throw for compact icon-only actions with stale frames.
                destination.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                if app.navigationBars["Settings"].waitForExistence(timeout: 8) {
                    activeSettingsPage = "Settings"
                    return
                }
                continue
            }

            let quickFrame = quickActions.frame
            if quickActions.exists && quickFrame.width > 0 && quickFrame.height > 0
                && app.frame.intersects(quickFrame) {
                // A collapsed Quick Actions menu can leave its gear action in
                // the accessibility tree with an invalid or off-screen frame.
                quickActions.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            _ = waitUntil(timeout: 3, {
                let settingsFrame = settings.exists ? settings.frame : .zero
                let gearFrame = gear.exists ? gear.frame : .zero
                return (settingsFrame.width > 0 && self.app.frame.intersects(settingsFrame))
                    || (gearFrame.width > 0 && self.app.frame.intersects(gearFrame))
            })
        }
        throw UIInteractionError.unavailable("Quick Actions did not open Settings.")
    }

    private func searchSettings(_ text: String) throws {
        let field = app.searchFields.firstMatch
        guard field.waitForExistence(timeout: 10) else {
            throw UIInteractionError.unavailable("Settings search is unavailable.")
        }
        field.tap()
        if let value = field.value as? String, value != field.placeholderValue, !value.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        field.typeText(text)
    }

    private func reveal(_ element: XCUIElement) throws {
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            hasVisibleFrame(element)
        }, object: nil)
        if XCTWaiter.wait(for: [settled], timeout: 2) == .completed { return }
        for _ in 0..<8 {
            let viewport = visibleViewport()
            guard !viewport.isEmpty, !viewport.isNull else {
                throw UIInteractionError.unavailable("The current Settings page has no visible viewport.")
            }
            let frame = element.exists ? element.frame : .zero
            let needsEarlierContent = frame.height > 0 && frame.midY < viewport.minY
            let upper = CGPoint(x: viewport.midX, y: viewport.minY + viewport.height * 0.25)
            let lower = CGPoint(x: viewport.midX, y: viewport.minY + viewport.height * 0.75)
            let from = needsEarlierContent ? upper : lower
            let to = needsEarlierContent ? lower : upper
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: from.x, dy: from.y))
                .press(forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: to.x, dy: to.y)))
            if hasVisibleFrame(element) { return }
        }
        guard hasVisibleFrame(element) else {
            throw UIInteractionError.unavailable("The requested control is not visible: \(element.debugDescription)")
        }
    }

    private func visibleViewport() -> CGRect {
        var viewport = app.windows.firstMatch.frame
        if let activeSettingsPage {
            let bar = app.navigationBars[activeSettingsPage]
            guard bar.exists else { return .zero }
            let frame = bar.frame
            guard frame.width > 0, frame.height > 0 else { return .zero }
            let top = max(viewport.minY, frame.maxY)
            viewport = CGRect(x: max(viewport.minX, frame.minX), y: top,
                              width: min(viewport.width, frame.width), height: max(0, viewport.maxY - top))
        } else if !app.searchFields["Search languages or codes"].firstMatch.exists {
            let tabBars = app.tabBars.allElementsBoundByIndex.filter { $0.isHittable && $0.frame.minY > viewport.midY }
            if let top = tabBars.map({ $0.frame.minY }).min() {
                viewport.size.height = max(0, top - viewport.minY)
            } else {
                let tabs = app.buttons.matching(NSPredicate(format: "label IN %@ AND identifier IN %@",
                    ["Home", "Library", "Search", "History", "Settings", "Schedule", "Downloads"],
                    ["house", "house.fill", "books.vertical", "books.vertical.fill", "magnifyingglass", "clock", "gear", "calendar", "arrow.down.circle.fill"]))
                    .allElementsBoundByIndex.filter {
                        $0.isHittable && $0.frame.minY > viewport.maxY - 150 && $0.frame.height <= 80
                    }
                if tabs.count >= 3, let top = tabs.map({ $0.frame.minY }).min(),
                   tabs.allSatisfy({ abs($0.frame.minY - top) <= 4 }) {
                    viewport.size.height = max(0, top - viewport.minY)
                }
            }
        }
        if app.keyboards.firstMatch.exists {
            let keyboard = app.keyboards.firstMatch.frame
            if keyboard.intersects(viewport) {
                viewport.size.height = max(0, keyboard.minY - viewport.minY)
            }
        }
        return viewport.insetBy(dx: 4, dy: 8)
    }

    private func hasVisibleFrame(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        guard frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.width.isFinite, frame.height.isFinite,
              frame.width > 0, frame.height > 0 else { return false }
        let viewport = visibleViewport()
        guard !viewport.isNull, !viewport.isEmpty else { return false }
        return viewport.contains(CGPoint(x: frame.midX, y: frame.midY))
            && viewport.intersection(frame).height >= min(frame.height, 24)
    }

    private func waitUntil(timeout: TimeInterval, _ condition: @escaping () -> Bool) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            condition()
        }, object: nil)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func capture(_ title: String) {
        guard !suppressScreenshots else { return }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
