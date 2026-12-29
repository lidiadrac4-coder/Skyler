import Foundation

enum LunaSettingScope: Sendable {

    case profile

    case services

    case device
}

enum LunaSettingsSyncPreference {

    static let enabledKey = "eclipseSyncSettingsAcrossDevicesV1"

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }
}

enum LunaSettingsRegistry {

    static let deviceKeys: Set<String> = [
        "imageDataSaverEnabled",
        "maximumConcurrentVideoDownloads",
        "maximumConcurrentHLSDownloads",
        "autoClearCacheEnabled",
        "autoClearCacheThresholdMB",
        "backgroundHLSPipelineEnabled",
        "hlsBackgroundDownloadsEnabled",
        "downloadAnimeProviderAliasesV1",
        "anime.metadata.details.cache.v2",
        "tmdbFastAnimeAdultKeywordIDs.v1",
        "serviceCloudflareBypassCache",
        "serviceCloudflareInteractiveHosts",
        ServiceJavaScriptQuarantineStore.storageKey,
        "experimentalCloudRestorePendingV1",
        "experimentalCloudSyncPrimaryProviderV1",
        // Legacy keys for removed sync providers: kept device-scoped so
        // stale values on upgraded installs are never synced or backed up.
        "experimentalICloudSyncEnabled",
        "experimentalICloudSyncLastSeenRemoteModificationAt",

        "experimentalGoogleDriveSyncEnabled",
        "experimentalGoogleDriveSyncLastSeenRemoteModificationAt",
        "experimentalOneDriveSyncEnabled",
        "experimentalOneDriveSyncLastSeenRemoteModificationAt",

        "mediaStateCloudKitSuspendedAfterDeletionV1",
        "mediaStateCloudKitOptInUpgradeNoticeHandledV1",

        "experimentalFeaturesEnabled",

        "eclipseProfilesV1",
        "eclipseActiveProfileIDV1",
        "eclipseDeletedProfileIDsV1",
        "eclipseProfileAsksOnLaunchV1",
        "eclipseSharesServicesAcrossProfilesV1",
        "eclipseSyncSettingsAcrossDevicesV1",

        "hideSplashScreen",
        "splashScreenEnabled",
        "splashScreenMinimumDuration",
        "openAppInLibrary",
        "macExternalPlayerBundleIdentifier",
        "lastMacNuvioAutoUpdateTimestamp",
        "lastSkyStreamAutoUpdateTimestamp",

        "eclipseOnboardingCompletedV1",
        "eclipseAppHubNoticeSeenV1",
        "eclipseAppHubHintPendingV1"
    ]

    private static let devicePrefixes = [
        "githubRelease",
        "logger",
        "eclipseProfileStoreMigrationV1.",
        "experimentalCloudSync",
        "provider."
    ]

    static let servicesKeys: Set<String> = [
        "autoUpdateServicesEnabled",
        "lastServiceAutoUpdateTimestamp"
    ]

    private static let servicesPrefixes = [
        "services",
        "skyStream",
        "nuvio",
        "stremio",
        "tvServices",
        "tvOSService",
        "mangayomiMedia.",

        "contentBlocking"
    ]

    static let profileKeys: Set<String> = [
        MediaStateServiceSourcesPayload.settingKey,
        "tmdbLanguage",
        "enableSubtitlesByDefault",
        "defaultSubtitleLanguage",
        "preferredAutoAudioLanguage",
        "preferredAnimeAudioLanguage",
        "mangayomiMediaPreferencesV1",
        "defaultPlaybackSpeed",
        "playerOpenSubtitlesEnabled",
        "playerOpenSubtitlesAutoFallbackEnabled",
        "playerSubtitleAppearanceEnabled",
        "audioComfortMode",
        "audioComfortScopeCategories",
        "mpvSurroundSoundEnabled",
        "mpvDolbyVisionEnabled",
        "mpvDolbyAtmosEnabled",
        "mpvPictureInPictureEnabled",
        "introDBEnabled",
        "introDBAppEnabled",
        "aniSkipAutoSkip",
        "showNextEpisodeButton",
        "showPlayerServicesButton",
        "nextEpisodeThreshold",
        "autoplayNextEpisodeEnabled",
        "rememberPlaybackSelectionEnabled",
        "rememberedPlaybackSelectionsV1",
        "ratingsFollowSeasonSelection",
        "downloadSkipFillerEnabled",
        "playerSubtitleDelaySeconds",
        "mediaDetailElementOrder",
        "mediaDetailHiddenElements",
        "mediaDetailSimilarTitlesEnabled",
        "mediaDetailTitleArtworkEnabled",
        "mediaDetailAlternatePosterEnabled",
        "appearancePalette",
        "appearanceBleedStrength",
        "appearanceBackgroundIntensity",
        "appearanceMotion",
        "atmosphereStyle",
        "homeAnimatedBackgroundEnabled",
        "homeAnimatedBackgroundQuality",
        "homeAnimatedBackgroundFrameRate",
        "homeAnimatedBackgroundParticleColor",
        AmbientBackgroundParticleColor.customColorDataKey,
        "mpvPlayerSkinTintControlsOnly",
        "experimentalMediaDesignPreset",
        "experimentalHeroHeightScale",
        "experimentalSectionSpacingScale",
        "experimentalCardRadiusScale",
        "experimentalMediaCardScale",
        "subtitles_fontSize",
        "subtitles_strokeWidth",
        "subtitles_foregroundColor",
        "subtitles_strokeColor",
        "subtitles_closedCaptionBackground",
        "playerSubtitleOverlayBottomConstant",
        "tvCardDensity",
        "playbackEngine",
        "playerDoubleTapSeekSeconds",

        "localNotificationSubscriptions",
        "localNotificationEpisodeReminders",
        "localNotificationEpisodeLeadTime",
        "localNotificationSeasonLeadTime",
        "localNotificationIncludeAnimeSpecials",

        "atmosphereSolidColorSource",
        "atmosphereSolidColor",
        "appearanceCustomColors",
        "accentColor",
        "eclipseThemeGradientColor",
        "selectedAppearance",

        "libraryShowBookmarksSection",
        "showUnairedEpisodes",
        "mediaDetailAgeRatingEnabled",
        "browseFilterPreferences",
        "selectedSimilarityAlgorithm",
        "highQualityThreshold",

        "mpvPlayerSkin",
        "mpvPlayerSkinCustomPrimaryColor",
        "mpvPlayerSkinCustomSecondaryColor",
        "mpvPlayerSkinAnimationsEnabled",
        "mpvPlayerSkinAnimationStyle.default",
        "mpvPlayerSkinAnimationStyle.blackAndGold",
        "mpvPlayerSkinAnimationStyle.prismatic",
        "mpvPlayerSkinAnimationStyle.cyberpunk",
        "mpvPlayerSkinAnimationStyle.custom",

        "playerDoubleTapSeekEnabled",
        "playerBrightnessGestureEnabled",
        "playerVolumeGestureEnabled",
        "playerTwoFingerTapPlayPauseEnabled",
        "playerCenterTapPlayPauseEnabled",
        "playerPlaybackLockEnabled",
        "holdSpeedPlayer",
        "aniSkipEnabled",
        "skip85sEnabled",
        "skip85sAlwaysVisible",
        "showEpisodeBrowserButton",
        "showNextEpisodePosterButton",
        "nextEpisodeSkipFillerEnabled",
        "mpvAppExitPictureInPictureEnabled",
        "preferDownloadedMedia"
    ]

    static func explicitScope(for key: String) -> LunaSettingScope? {
        if deviceKeys.contains(key) { return .device }
        if devicePrefixes.contains(where: key.hasPrefix) { return .device }
        if servicesKeys.contains(key) { return .services }
        if servicesPrefixes.contains(where: key.hasPrefix) { return .services }
        if profileKeys.contains(key) { return .profile }
        return nil
    }

    static func scope(for key: String) -> LunaSettingScope {
        explicitScope(for: key) ?? .profile
    }

    static func settingsSyncStore(for key: String) -> UserDefaults {
        switch scope(for: key) {
        case .profile:
            return ProfileSettingsStore.active
        case .services, .device:
            return ProfileSettingsStore.device
        }
    }
}

extension ProfileSettingsStore {

    static func store(for key: String) -> UserDefaults {
        switch LunaSettingsRegistry.scope(for: key) {
        case .profile: return active
        case .services: return services
        case .device: return device
        }
    }
}
