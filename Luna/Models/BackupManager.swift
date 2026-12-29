//
//  BackupManager.swift
//  Luna
//
//  Created by Soupy-dev on 05/01/2026.
//

import CoreData
import Darwin
import Foundation
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif
#if canImport(CryptoKit)
import CryptoKit

private extension KeyedDecodingContainer {
    /// `contains` also returns true for explicit `null`. Restore authority must
    /// require a payload that actually decoded, while still accepting an
    /// explicit empty collection as authoritative.
    func decodePresence<Value: Decodable>(
        of type: Value.Type,
        forKey key: Key
    ) -> Bool {
        (try? decodeIfPresent(type, forKey: key)) != nil
    }
}

private func decodeBackupJSONValue<Value: Decodable>(
    _ type: Value.Type,
    from value: Any?,
    using decoder: JSONDecoder
) -> Value? {
    guard let value,
          !(value is NSNull),
          JSONSerialization.isValidJSONObject(value),
          let data = try? JSONSerialization.data(withJSONObject: value) else {
        return nil
    }
    return try? decoder.decode(type, from: data)
}
#endif

struct BackupMangayomiMediaState: Codable, Equatable {
    static let stateKey = "mangayomiMedia.state.v1"
    static let preferencesKey = "mangayomiMediaPreferencesV1"

    var schemaVersion = 1
    var stateData: Data?
    var stateWasCaptured = false
    var preferencesData: Data?
    var preferencesWereCaptured = false

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, stateData, stateWasCaptured, preferencesData, preferencesWereCaptured
    }

    init(
        stateData: Data? = nil,
        stateWasCaptured: Bool = false,
        preferencesData: Data? = nil,
        preferencesWereCaptured: Bool = false
    ) {
        self.stateData = stateData
        self.stateWasCaptured = stateWasCaptured && stateData != nil
        self.preferencesData = preferencesData
        self.preferencesWereCaptured = preferencesWereCaptured && preferencesData != nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        stateData = try container.decodeIfPresent(Data.self, forKey: .stateData)
        preferencesData = try container.decodeIfPresent(Data.self, forKey: .preferencesData)
        let capturedState = try container.decodeIfPresent(Bool.self, forKey: .stateWasCaptured) ?? false
        let capturedPreferences = try container.decodeIfPresent(Bool.self, forKey: .preferencesWereCaptured) ?? false
        stateWasCaptured = stateData != nil && capturedState
        preferencesWereCaptured = preferencesData != nil && capturedPreferences
    }

    static func capture(metadataStore: UserDefaults?, preferenceStore: UserDefaults?) -> Self {
        var result = Self()
        if let metadataStore {
            do {
                let data: Data
                if let raw = metadataStore.object(forKey: stateKey) {
                    guard let value = raw as? Data else { throw MangayomiMediaError.invalidData }
                    data = value
                } else {
                    data = try JSONEncoder().encode(MangayomiMediaState())
                }
                _ = try MangayomiMediaState.decode(data)
                result.stateData = data
                result.stateWasCaptured = true
            } catch {
                Logger.shared.log("BackupManager: unreadable Mangayomi inventory omitted without deletion authority", type: "Storage")
            }
        }
        if let preferenceStore {
            do {
                let data: Data
                if let raw = preferenceStore.object(forKey: preferencesKey) {
                    guard let value = raw as? Data else { throw MangayomiMediaError.invalidData }
                    data = value
                } else {
                    data = Data("{}".utf8)
                }
                result.preferencesData = try MangayomiMediaPreferencePolicy.validatedData(data)
                result.preferencesWereCaptured = true
            } catch {
                Logger.shared.log("BackupManager: unreadable Mangayomi preferences omitted without deletion authority", type: "Storage")
            }
        }
        return result
    }

    func restore(metadataStore: UserDefaults?, preferenceStore: UserDefaults?) throws {
        guard schemaVersion == 1 else { throw MangayomiMediaError.invalidData }
        var writes: [(store: UserDefaults, key: String, data: Data, previous: Any?)] = []
        if stateWasCaptured, let metadataStore {
            guard let stateData else { throw MangayomiMediaError.invalidData }
            _ = try MangayomiMediaState.decode(stateData)
            writes.append((metadataStore, Self.stateKey, stateData, metadataStore.object(forKey: Self.stateKey)))
        }
        if preferencesWereCaptured, let preferenceStore {
            guard let preferencesData else { throw MangayomiMediaError.invalidData }
            let validated = try MangayomiMediaPreferencePolicy.validatedData(preferencesData)
            writes.append((preferenceStore, Self.preferencesKey, validated, preferenceStore.object(forKey: Self.preferencesKey)))
        }
        do {
            for write in writes {
                write.store.set(write.data, forKey: write.key)
                guard write.store.synchronize(), write.store.data(forKey: write.key) == write.data else {
                    throw MangayomiMediaError.invalidData
                }
            }
        } catch {
            for write in writes {
                if let previous = write.previous { write.store.set(previous, forKey: write.key) }
                else { write.store.removeObject(forKey: write.key) }
                _ = write.store.synchronize()
            }
            throw error
        }
    }
}

struct BackupProfileSnapshot: Codable {
    var id: UUID
    var name: String
    var avatarSymbol: String
    var avatarColorHex: String
    var avatarPhotoData: Data?
    var isKidsProfile: Bool
    var createdAt: Date

    var pinHash: String? = nil

    var pinChangedAt: Date? = nil
    var kidsFlagChangedAt: Date? = nil

    var collections: [BackupCollection] = []
    var progressData: ProgressData = ProgressData()
    var userRatings: [String: Double] = [:]
    var userRatingNotes: [String: String] = [:]
    var userRatingLegacyAttachments: [String: UserRatingManager.LegacyAttachmentReceipt]? = nil
    var searchHistory: BackupSearchHistory = BackupSearchHistory()

    var progressWasCaptured: Bool = true
    var ratingsWereCaptured: Bool = true
    var collectionsWereCaptured: Bool = true

    var settings: [String: Data] = [:]

    var services: [BackupService]? = nil
    var stremioAddons: [BackupStremioAddon]? = nil
    var skyStream: SkyStreamBackupSnapshot? = nil
    var nuvioPlugins: NuvioStoredPluginsState? = nil

    var mangayomiMediaState: BackupMangayomiMediaState? = nil

    var skyStreamStateData: Data? = nil

    var servicesSettings: [String: Data] = [:]
    var servicesSettingsWereCaptured: Bool = false
}

extension BackupProfileSnapshot {
    enum CodingKeys: String, CodingKey {
        case id, name, avatarSymbol, avatarColorHex, avatarPhotoData, isKidsProfile, createdAt, pinHash
        case pinChangedAt, kidsFlagChangedAt
        case collections, progressData, userRatings, userRatingNotes, userRatingLegacyAttachments, searchHistory
        case progressWasCaptured, ratingsWereCaptured, collectionsWereCaptured
        case settings
        case services, stremioAddons, skyStream, nuvioPlugins
        case mangayomiMediaState
        case skyStreamStateData, servicesSettings
        case servicesSettingsWereCaptured
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),

            avatarSymbol: try container.decodeIfPresent(String.self, forKey: .avatarSymbol)
                ?? ProfileAvatar.defaultSymbol,
            avatarColorHex: try container.decodeIfPresent(String.self, forKey: .avatarColorHex)
                ?? ProfileAvatar.defaultColorHex,
            avatarPhotoData: try container.decodeIfPresent(Data.self, forKey: .avatarPhotoData),
            isKidsProfile: try container.decodeIfPresent(Bool.self, forKey: .isKidsProfile) ?? false,
            createdAt: try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0),
            pinHash: try container.decodeIfPresent(String.self, forKey: .pinHash),
            pinChangedAt: try container.decodeIfPresent(Date.self, forKey: .pinChangedAt),
            kidsFlagChangedAt: try container.decodeIfPresent(Date.self, forKey: .kidsFlagChangedAt)
        )
        let decodedCollections = try container.decodeIfPresent(
            [BackupCollection].self,
            forKey: .collections
        )
        let decodedProgress = try container.decodeIfPresent(
            ProgressData.self,
            forKey: .progressData
        )
        let decodedRatings = try container.decodeIfPresent(
            [String: Double].self,
            forKey: .userRatings
        )
        let decodedRatingNotes = try container.decodeIfPresent(
            [String: String].self,
            forKey: .userRatingNotes
        )

        collections = BackupData.sanitizedCollections(decodedCollections ?? [])
        progressData = BackupData.sanitizedProgressData(decodedProgress ?? ProgressData())
        userRatings = BackupData.sanitizedUserRatings(decodedRatings ?? [:])
        userRatingNotes = BackupData.sanitizedUserRatingNotes(decodedRatingNotes ?? [:])
        userRatingLegacyAttachments = BackupData.sanitizedUserRatingLegacyAttachments(
            try? container.decodeIfPresent([String: UserRatingManager.LegacyAttachmentReceipt].self, forKey: .userRatingLegacyAttachments)
        )
        searchHistory = try container.decodeIfPresent(BackupSearchHistory.self, forKey: .searchHistory)
            ?? BackupSearchHistory()

        // A capture flag cannot turn an omitted (or explicit null) payload into
        // authoritative empty state. Older profile snapshots did not write the
        // flags, so a present payload remains the backwards-compatible signal
        // that the domain was captured. Ratings and notes are restored as one
        // transaction and therefore require both halves of the pair.
        progressWasCaptured = Self.domainWasCaptured(
            explicitFlag: try container.decodeIfPresent(Bool.self, forKey: .progressWasCaptured),
            flagIsPresent: container.contains(.progressWasCaptured),
            payloadIsPresent: decodedProgress != nil
        )
        ratingsWereCaptured = Self.domainWasCaptured(
            explicitFlag: try container.decodeIfPresent(Bool.self, forKey: .ratingsWereCaptured),
            flagIsPresent: container.contains(.ratingsWereCaptured),
            payloadIsPresent: decodedRatings != nil && decodedRatingNotes != nil
        )
        collectionsWereCaptured = Self.domainWasCaptured(
            explicitFlag: try container.decodeIfPresent(Bool.self, forKey: .collectionsWereCaptured),
            flagIsPresent: container.contains(.collectionsWereCaptured),
            payloadIsPresent: decodedCollections != nil
        )
        settings = (try container.decodeIfPresent([String: Data].self, forKey: .settings) ?? [:])
            .filter { !MediaStateSettingRegistry.isLegacyReaderKey($0.key) }
        services = try container.decodeIfPresent([BackupService].self, forKey: .services)
        stremioAddons = try container.decodeIfPresent([BackupStremioAddon].self, forKey: .stremioAddons)
        skyStream = try container.decodeIfPresent(SkyStreamBackupSnapshot.self, forKey: .skyStream)
        nuvioPlugins = try container.decodeIfPresent(NuvioStoredPluginsState.self, forKey: .nuvioPlugins)
        mangayomiMediaState = try container.decodeIfPresent(BackupMangayomiMediaState.self, forKey: .mangayomiMediaState)
        skyStreamStateData = try container.decodeIfPresent(Data.self, forKey: .skyStreamStateData)
        let decodedServicesSettings = try container.decodeIfPresent(
            [String: Data].self,
            forKey: .servicesSettings
        ) ?? [:]
        let safeServicesSettings = BackupData.servicesSettingsForExperimentalCloudSync(
            decodedServicesSettings
        )
        servicesSettings = safeServicesSettings ?? [:]
        servicesSettingsWereCaptured = (
            try container.decodeIfPresent(Bool.self, forKey: .servicesSettingsWereCaptured)
                ?? false
        ) && safeServicesSettings != nil
    }

    private static func domainWasCaptured(
        explicitFlag: Bool?,
        flagIsPresent: Bool,
        payloadIsPresent: Bool
    ) -> Bool {
        payloadIsPresent && (!flagIsPresent || explicitFlag == true)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(avatarSymbol, forKey: .avatarSymbol)
        try container.encode(avatarColorHex, forKey: .avatarColorHex)
        try container.encodeIfPresent(avatarPhotoData, forKey: .avatarPhotoData)
        try container.encode(isKidsProfile, forKey: .isKidsProfile)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(pinHash, forKey: .pinHash)
        try container.encodeIfPresent(pinChangedAt, forKey: .pinChangedAt)
        try container.encodeIfPresent(kidsFlagChangedAt, forKey: .kidsFlagChangedAt)
        try container.encode(BackupData.sanitizedCollections(collections), forKey: .collections)
        try container.encode(BackupData.sanitizedProgressData(progressData), forKey: .progressData)
        try container.encode(BackupData.sanitizedUserRatings(userRatings), forKey: .userRatings)
        try container.encode(BackupData.sanitizedUserRatingNotes(userRatingNotes), forKey: .userRatingNotes)
        let encodedLegacyAttachments = try BackupData.userRatingLegacyAttachmentsForEncoding(
            userRatingLegacyAttachments, codingPath: container.codingPath + [CodingKeys.userRatingLegacyAttachments]
        )
        if ratingsWereCaptured {
            try container.encodeIfPresent(encodedLegacyAttachments, forKey: .userRatingLegacyAttachments)
        }
        try container.encode(searchHistory, forKey: .searchHistory)
        try container.encode(progressWasCaptured, forKey: .progressWasCaptured)
        try container.encode(ratingsWereCaptured, forKey: .ratingsWereCaptured)
        try container.encode(collectionsWereCaptured, forKey: .collectionsWereCaptured)
        try container.encode(
            settings.filter { !MediaStateSettingRegistry.isLegacyReaderKey($0.key) },
            forKey: .settings
        )
        try container.encodeIfPresent(services, forKey: .services)
        try container.encodeIfPresent(stremioAddons, forKey: .stremioAddons)
        try container.encodeIfPresent(skyStream, forKey: .skyStream)
        try container.encodeIfPresent(nuvioPlugins, forKey: .nuvioPlugins)
        try container.encodeIfPresent(mangayomiMediaState, forKey: .mangayomiMediaState)
        try container.encodeIfPresent(skyStreamStateData, forKey: .skyStreamStateData)
        let safeServicesSettings = BackupData.servicesSettingsForExperimentalCloudSync(
            servicesSettings
        )
        try container.encode(safeServicesSettings ?? [:], forKey: .servicesSettings)
        try container.encode(
            servicesSettingsWereCaptured && safeServicesSettings != nil,
            forKey: .servicesSettingsWereCaptured
        )
    }

}

struct BackupData: Codable {
    static let currentCloudSchemaVersion = "2.0"

    let version: String
    let createdDate: Date

    var servicesSettings: [String: Data]? = nil
    var servicesSettingsWereCaptured: Bool = false

    var mangayomiMediaState: BackupMangayomiMediaState? = nil

    var sharesServices: Bool? = nil

    var profiles: [BackupProfileSnapshot]? = nil

    var skyStreamSharedPayloads: [BackupSkyStreamSharedPayload]? = nil
    var nuvioSharedPayloads: [BackupNuvioSharedPayload]? = nil

    var activeProfileID: UUID? = nil

    var accentColor: Data?
    var settingsGradientColor: Data?
    var tmdbLanguage: String
    var selectedAppearance: String
    var enableSubtitlesByDefault: Bool
    var defaultSubtitleLanguage: String
    var playerSubtitleAppearanceEnabled: Bool

    var preferredAutoAudioLanguage: String
    var preferredAnimeAudioLanguage: String
    var inAppPlayer: String

    var localNotificationSubscriptions: String?
    var localNotificationEpisodeReminders: String?
    var localNotificationEpisodeLeadTime: Int?
    var localNotificationSeasonLeadTime: Int?
    var localNotificationIncludeAnimeSpecials: Bool?

    var defaultPlaybackSpeed: Double = 1.0
    var holdSpeedPlayer: Double = 2.0
    var externalPlayer: String = "none"
    var preferDownloadedMedia: Bool = false
    var alwaysLandscape: Bool = false
    var playerPlaybackLockEnabled: Bool = PlayerPlaybackLockSettings.defaultEnabled
    var aniSkipEnabled: Bool = true
    var introDBEnabled: Bool = true
    var introDBAppEnabled: Bool = true
    var aniSkipAutoSkip: Bool = false
    var skip85sEnabled: Bool = false
    var skip85sAlwaysVisible: Bool = false
    var showNextEpisodeButton: Bool = true
    var showEpisodeBrowserButton: Bool = true
    var showPlayerServicesButton: Bool = false
    var showNextEpisodePosterButton: Bool = false
    var nextEpisodeThreshold: Double = 0.90
    var nextEpisodeSkipFillerEnabled: Bool = NextEpisodeFillerSettings.defaultEnabled
    var playerBrightnessGestureEnabled: Bool = false
    var playerVolumeGestureEnabled: Bool = false
    var playerTwoFingerTapPlayPauseEnabled: Bool = true
    var playerCenterTapPlayPauseEnabled: Bool = true
    var playerDoubleTapSeekEnabled: Bool = true
    var playerDoubleTapSeekSeconds: Double = 10.0
    var playerOpenSubtitlesEnabled: Bool = false
    var playerOpenSubtitlesAutoFallbackEnabled: Bool = true
    var playerPerformanceOverlayEnabled: Bool = false
    var mpvForegroundFPS: Int = 30
    var mpvRenderBackend: String = MPVRenderBackend.defaultBackend.rawValue
    var mpvMetalQualityProfile: String = MPVMetalQualityProfile.defaultProfile.rawValue
    var mpvUpscalingMode: String = MPVUpscalingMode.defaultMode.rawValue
    var mpvNeuralUpscaler: String = MPVNeuralUpscaler.defaultUpscaler.rawValue
    var mpvNeuralUpscalerTV: String = MPVNeuralUpscaler.defaultUpscaler.rawValue
    var mpvPlayerSkin: String = MPVPlayerSkin.defaultSkin.rawValue
    var mpvPlayerSkinCustomPrimaryColor: Data?
    var mpvPlayerSkinCustomSecondaryColor: Data?
    var mpvPlayerSkinAnimationsEnabled: Bool = MPVPlayerSkinSettings.defaultAnimationsEnabled
    var mpvPlayerSkinTintControlsOnly: Bool = MPVPlayerSkinSettings.defaultTintControlsOnly
    var mpvPictureInPictureEnabled: Bool = true
    var mpvAppExitPictureInPictureEnabled: Bool = false
    var mpvHDRMode: String = MPVHDRMode.defaultMode.rawValue
    var mpvSurroundSoundEnabled: Bool = true
    var mpvDolbyAtmosEnabled: Bool = true
    var mpvDolbyVisionEnabled: Bool = true
    var smartInAppPlayerChoosingEnabled: Bool = false
    var experimentalFeaturesEnabled: Bool?
    var experimentalFeaturesLastChangedAt: Double?
    var experimentalMPVPreloadEnabled: Bool = true
    var experimentalMPVSmoothTransitionEnabled: Bool = true
    var experimentalMPVPreloadCellularEnabled: Bool = false
    var experimentalMPVPreloadWifiLimitMB: Int = ExperimentalFeatureState.mpvPreloadWifiDefaultLimitMB
    var experimentalMPVPreloadCellularLimitMB: Int = ExperimentalFeatureState.mpvPreloadCellularDefaultLimitMB
    var experimentalMPVShowRemainingTime: Bool = true
    var experimentalMPVPreciseProgress: Bool = true
    var experimentalMPVIgnoreSpecialSubtitleStyles: Bool = false
    var experimentalMPVPreloadAutoClear: Bool = true

    var subtitleForegroundColor: Data?
    var subtitleStrokeColor: Data?
    var subtitleStrokeWidth: Double = 1.0
    var subtitleFontSize: Double = 30.0
    var subtitleVerticalOffset: Double = -6.0
    var subtitlesVisible: Bool = false

    var hideSplashScreen: Bool?
    var modeSwitchAnimationEnabled: Bool = ModeSwitchAnimationSettings.defaultEnabled
    var seasonMenu: Bool = false
    var horizontalEpisodeList: Bool = false
    var mediaDetailTitleArtworkEnabled: Bool = MediaDetailTitleArtworkSettings.defaultEnabled
    var mediaDetailAlternatePosterEnabled: Bool = MediaDetailAlternatePosterSettings.defaultEnabled
    var mediaDetailSimilarTitlesEnabled: Bool = MediaDetailSimilarTitlesSettings.defaultEnabled

    var homeAnimatedBackgroundEnabled: Bool?
    var homeAnimatedBackgroundQuality: String = AmbientBackgroundQuality.defaultValue.rawValue
    var homeAnimatedBackgroundFrameRate: String = AmbientBackgroundFrameRate.defaultValue.rawValue
    var appPerformanceOverlayEnabled: Bool = AppPerformanceOverlaySettings.defaultEnabled
    var experimentalMediaDesignPreset: String = ExperimentalMediaDesignPreset.defaultValue.rawValue
    var experimentalHeroBleedLevel: String = ExperimentalHeroBleedLevel.defaultValue.rawValue
    var experimentalMultiGradientPalette: String = ExperimentalMultiGradientPalette.defaultValue.rawValue
    var experimentalHeroHeightScale: Double = ExperimentalVisualTuning.defaultHeroHeightScale
    var experimentalHeroBleedStrength: Double = ExperimentalVisualTuning.defaultHeroBleedStrength
    var experimentalHeroFadeDistanceScale: Double = ExperimentalVisualTuning.defaultHeroFadeDistanceScale
    var experimentalSectionSpacingScale: Double = ExperimentalVisualTuning.defaultSectionSpacingScale
    var experimentalCardRadiusScale: Double = ExperimentalVisualTuning.defaultCardRadiusScale
    var experimentalMediaCardScale: Double = ExperimentalVisualTuning.defaultMediaCardScale
    var experimentalGlassStrength: Double = ExperimentalVisualTuning.defaultGlassStrength
    var experimentalGradientBaseDarkness: Double = ExperimentalVisualTuning.defaultGradientBaseDarkness
    var experimentalGradientAccentIntensity: Double = ExperimentalVisualTuning.defaultGradientAccentIntensity
    var experimentalGradientScrollMotion: Double = ExperimentalVisualTuning.defaultGradientScrollMotion
    var experimentalGradientUseCustomColors: Bool = false
    var experimentalGradientColorA: Data?
    var experimentalGradientColorB: Data?
    var experimentalGradientColorC: Data?
    var atmosphereStyle: String = AtmosphereStyle.gradient.rawValue
    var atmosphereSolidColorSource: String = AtmosphereSolidColorSource.dominant.rawValue
    var atmosphereSolidColor: Data?
    var mediaDetailElementOrder: String = MediaDetailElement.defaultOrderRawValue
    var mediaDetailHiddenElements: String = ""
    var mediaColumnsPortrait: Int = 3
    var mediaColumnsLandscape: Int = 5

    var autoClearCacheEnabled: Bool = false
    var autoClearCacheThresholdMB: Double = 500
    var highQualityThreshold: Double = 0.9
    var backgroundHLSPipelineEnabled: Bool = false
    var autoUpdateServicesEnabled: Bool = true
    var servicesAutoModeEnabled: Bool = AutoModeSettings.defaultEnabled
    var servicesAutoSelectEpisodesEnabled: Bool = false
    var servicesAutoModeErrorIntelligenceEnabled: Bool = AutoModeErrorIntelligenceSettings.defaultEnabled
    var servicesAutoModeSourceIds: [String] = []
    var servicesAutoModeSourceOrderIds: [String] = []
    var servicesAutoModeQualityPreference: String = AutoModeQualityPreference.defaultPreference.rawValue
    var servicesResultMinimumSimilarity: Double = ServicesResultRankingSettings.defaultMinimumSimilarity
    var servicesDropMismatchedResults: Bool = ServicesResultRankingSettings.defaultDropMismatchedResults
    var servicesStremioStyleSheetEnabled: Bool = ServicesSheetPresentationSettings.defaultStremioStyleEnabled
    var servicesIncludedStreamLanguages: [String] = []
    var servicesHiddenStreamLanguages: [String] = []
    var servicesHideStreamsWithoutLanguageData: Bool = false
    var servicesAssumeOriginalAudio: Bool = false
    var servicesTreatDubbedAnimeAsEnglish: Bool = false
    var servicesHiddenStreamQualities: [Int] = []
    var servicesHideStreamsWithoutDetectedQuality: Bool = false

    var servicesExtraRulesSourceIds: [String]? = nil
    var githubReleaseAutoCheckEnabled: Bool = true
    var githubReleaseUpdateAvailable: Bool = false
    var githubReleaseLatestVersion: String = ""
    var githubReleaseURL: String = ""
    var githubReleaseShowAlertPending: Bool = false
    var githubReleaseLastPromptedVersion: String = ""
    var filterHorrorContent: Bool = false
    var selectedSimilarityAlgorithm: String = SimilarityAlgorithm.hybrid.rawValue

    var collections: [BackupCollection] = []

    var progressData: ProgressData = ProgressData()



    var services: [BackupService] = []

    var stremioAddons: [BackupStremioAddon]? = nil

    var skyStream: SkyStreamBackupSnapshot? = nil

    var nuvioPlugins: NuvioStoredPluginsState? = nil

    var searchHistory: BackupSearchHistory = BackupSearchHistory()

    var userRatings: [String: Double] = [:]
    var userRatingNotes: [String: String] = [:]
    var userRatingLegacyAttachments: [String: UserRatingManager.LegacyAttachmentReceipt]? = nil

    var mediaStateSettings: [String: Data]? = nil

    private(set) var hasUserRatings = true
    private(set) var hasCollections = true
    private(set) var hasProgressData = true
    private(set) var hasServices = true

    // Top-level scalar settings predate profile snapshots and are still read
    // for legacy backups. Keep per-key decode authority so a syntactically
    // valid but incomplete backup cannot turn omitted/null settings into the
    // decoder defaults and overwrite the destination with them.
    fileprivate(set) var decodedTopLevelSettingKeys: Set<String> = []
    fileprivate(set) var allTopLevelSettingsWereCaptured = true

    func redactedForExperimentalCloudSync(
        stripSkyStreamArchives: Bool = false
    ) -> BackupData {
        var snapshot = self

        snapshot.progressData.movieProgress = progressData.movieProgress.map { entry in
            var redacted = entry
            redacted.lastHref = nil
            redacted.lastContentReference = nil
            return redacted
        }
        snapshot.progressData.episodeProgress = progressData.episodeProgress.map { entry in
            var redacted = entry
            redacted.lastHref = nil
            redacted.lastContentReference = nil
            return redacted
        }

        let safeServices = Self.servicesForExperimentalCloudSync(services)
        let safeStremioAddons = stremioAddons.flatMap(
            Self.stremioAddonsForExperimentalCloudSync
        )
        if let safeServices, let safeStremioAddons {
            snapshot.services = safeServices
            snapshot.stremioAddons = safeStremioAddons
        } else {
            snapshot.services = []
            snapshot.hasServices = false
            snapshot.stremioAddons = nil
        }
        snapshot.skyStream = skyStream.flatMap {
            Self.skyStreamSnapshotForExperimentalCloudSync(
                $0,
                stripArchives: stripSkyStreamArchives
            )
        }

        snapshot.nuvioPlugins = nuvioPlugins.flatMap(Self.nuvioStateForExperimentalCloudSync)

        snapshot.profiles = profiles?.map { profileSnapshot in
            var redacted = profileSnapshot

            let safeServices = profileSnapshot.services.flatMap(
                Self.servicesForExperimentalCloudSync
            )
            let safeAddons = profileSnapshot.stremioAddons.flatMap(
                Self.stremioAddonsForExperimentalCloudSync
            )
            if let safeServices, let safeAddons {
                redacted.services = safeServices
                redacted.stremioAddons = safeAddons
            } else {
                redacted.services = nil
                redacted.stremioAddons = nil
            }
            redacted.nuvioPlugins = profileSnapshot.nuvioPlugins.flatMap(
                Self.nuvioStateForExperimentalCloudSync
            )
            redacted.mangayomiMediaState = nil
            redacted.settings = redacted.settings.filter {
                !Self.isTypedMangayomiMediaSetting($0.key)
            }
            redacted.skyStream = profileSnapshot.skyStream.flatMap {
                Self.skyStreamSnapshotForExperimentalCloudSync($0, stripArchives: true)
            }
            redacted.skyStreamStateData = nil
            redacted.progressData.movieProgress = profileSnapshot.progressData.movieProgress.map { entry in
                var entryCopy = entry
                entryCopy.lastHref = nil
                entryCopy.lastContentReference = nil
                return entryCopy
            }
            redacted.progressData.episodeProgress = profileSnapshot.progressData.episodeProgress.map { entry in
                var entryCopy = entry
                entryCopy.lastHref = nil
                entryCopy.lastContentReference = nil
                return entryCopy
            }
            return redacted
        }

        snapshot.mangayomiMediaState = nil

        snapshot.servicesSettings = Self.servicesSettingsForExperimentalCloudSync(servicesSettings)
        snapshot.servicesSettingsWereCaptured = servicesSettingsWereCaptured
            && snapshot.servicesSettings != nil
        snapshot.profiles = snapshot.profiles?.map { profileSnapshot in
            var redacted = profileSnapshot
            let settings = Self.servicesSettingsForExperimentalCloudSync(
                profileSnapshot.servicesSettings
            )
            redacted.servicesSettings = settings ?? [:]
            redacted.servicesSettingsWereCaptured = profileSnapshot.servicesSettingsWereCaptured
                && settings != nil
            return redacted
        }

        snapshot.skyStreamSharedPayloads = nil
        snapshot.nuvioSharedPayloads = nil
        return snapshot
    }

    var privateCloudConfigurationWasCapturedCompletely: Bool {
        guard let sharesServices,
              let profiles,
              !profiles.isEmpty,
              let activeProfileID,
              profiles.contains(where: { $0.id == activeProfileID }),
              hasServices,
              stremioAddons != nil,
              servicesSettingsWereCaptured else {
            return false
        }

        if PlatformCapabilities.current.supportsSkyStreamPlugins {
            guard let skyStream,
                  SkyStreamPrivateCloudConfigurationPolicy
                    .snapshotHasCompleteConfiguration(skyStream) else {
                return false
            }
        }
        if PlatformCapabilities.current.supportsNuvioPlugins,
           nuvioPlugins == nil {
            return false
        }

        for profile in profiles {
            guard profile.progressWasCaptured,
                  profile.ratingsWereCaptured,
                  profile.collectionsWereCaptured else {
                return false
            }
            if !sharesServices {
                guard profile.services != nil,
                      profile.stremioAddons != nil,
                      profile.servicesSettingsWereCaptured else {
                    return false
                }
                if PlatformCapabilities.current.supportsSkyStreamPlugins {
                    guard let skyStream = profile.skyStream,
                          SkyStreamPrivateCloudConfigurationPolicy
                            .snapshotHasCompleteConfiguration(skyStream) else {
                        return false
                    }
                }
                if PlatformCapabilities.current.supportsNuvioPlugins,
                   profile.nuvioPlugins == nil {
                    return false
                }
            }
        }
        return true
    }

    // Legacy reader-source keys from pre-removal installs stay denylisted so
    // stale defaults can never re-enter cloud sync; nothing reads them back.
    fileprivate static let cloudUnsafeServicesSettingsKeys: Set<String> = [
        "nuvioPluginsState.v1",
        "nuvioPluginsState.v2",
        "nuvioMissingCodeRepairCursor.v1",
        "skyStreamPendingSafeCloudSnapshot.v1",
        "lastServiceAutoUpdateTimestamp",
        "kanzenLastModuleAutoUpdate",
        "kanzenAidokuInstalledSources",
        "kanzenAidokuSourceLists",
        "readerExtensions.repositories.v1",
        "readerExtensions.installedSources.v1",
        "readerExtensions.approvedDomains.v1"
    ]

    fileprivate static func isLegacySourceSetting(_ key: String) -> Bool {
        key.hasPrefix("kanzenAidoku") || key.hasPrefix("readerExtensions.")
    }

    fileprivate static func isTypedMangayomiMediaSetting(_ key: String) -> Bool {
        key.hasPrefix("mangayomiMedia.") || key == "mangayomiMediaPreferencesV1"
    }

    fileprivate static func servicesSettingsForExperimentalCloudSync(
        _ settings: [String: Data]?
    ) -> [String: Data]? {
        guard let settings else { return nil }
        guard settings.count <= BackupManager.maximumProfileSettingKeys else { return nil }
        var safe: [String: Data] = [:]
        for (key, data) in settings {
            if cloudUnsafeServicesSettingsKeys.contains(key)
                || isLegacySourceSetting(key)
                || isTypedMangayomiMediaSetting(key) {
                continue
            }
            guard key.utf8.count <= 512,
                  LunaSettingsRegistry.scope(for: key) == .services,
                  data.count <= BackupManager.maximumProfileSettingValueBytes,
                  BackupManager.validatedBackupSettingValue(
                    from: data,
                    forKey: key
                  ) != nil else {
                return nil
            }
            safe[key] = data
        }
        return safe
    }

    static func servicesForExperimentalCloudSync(
        _ services: [BackupService]
    ) -> [BackupService]? {
        guard services.count <= MediaStateServiceSourcesPayload.maximumServices,
              Set(services.map(\.id)).count == services.count else {
            return nil
        }
        let safe = services.compactMap(serviceForExperimentalCloudSync)
        return safe.count == services.count ? safe : nil
    }

    static func stremioAddonsForExperimentalCloudSync(
        _ addons: [BackupStremioAddon]
    ) -> [BackupStremioAddon]? {
        guard addons.count <= MediaStateServiceSourcesPayload.maximumStremioAddons,
              Set(addons.map(\.id)).count == addons.count else {
            return nil
        }
        let safe = addons.compactMap(stremioAddonForExperimentalCloudSync)
        return safe.count == addons.count ? safe : nil
    }

    static func nuvioStateForExperimentalCloudSync(
        _ state: NuvioStoredPluginsState
    ) -> NuvioStoredPluginsState? {
        PluginCloudConfiguration.nuvioStateForExperimentalCloudSync(state)
    }

    static func nuvioMetadataForMediaState(
        persistedValue: Any?
    ) -> Data? {
        PluginCloudConfiguration.nuvioMetadataForMediaState(persistedValue: persistedValue)
    }

    static func nuvioRestorePlanForExperimentalCloudSync(
        incoming: NuvioStoredPluginsState,
        current: NuvioStoredPluginsState
    ) -> ExperimentalCloudNuvioRestorePlan {
        PluginCloudConfiguration.nuvioRestorePlanForExperimentalCloudSync(incoming: incoming, current: current)
    }

    private static func cloudSafeManifestURL(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cloudSafeURLString(value) != nil,
              let components = URLComponents(string: trimmed),
              components.fragment == nil else {
            return nil
        }
        return value
    }

    private static func cloudSafeURLString(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !containsCloudUnsafeSecretInURL(trimmed),
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",

              components.user == nil,
              components.password == nil,
              let host = components.host,
              !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,

              (components.percentEncodedQuery ?? "").isEmpty,
              !containsCredentialShapedPathSegment(components.percentEncodedPath) else {
            return nil
        }

        components.fragment = nil
        return components.url?.absoluteString
    }

    private static func containsCredentialShapedPathSegment(_ path: String) -> Bool {
        let lowercased = path.lowercased()
        if lowercased.contains("x-amz-") || lowercased.contains("x-goog-") { return true }
        return path.split(separator: "/").contains { $0.hasPrefix("eyJ") }
    }

    private static func containsCloudUnsafeSecretInURL(_ value: String) -> Bool {
        guard let components = URLComponents(string: value) else {
            return containsCloudUnsafeSecret(value)
        }
        if let user = components.user, containsCloudUnsafeSecret(user) { return true }
        if let password = components.password, !password.isEmpty { return true }
        if let query = components.percentEncodedQuery, containsCloudUnsafeSecret(query) { return true }
        if let fragment = components.percentEncodedFragment,
           containsCloudUnsafeSecret(fragment) { return true }
        return components.percentEncodedPath
            .split(separator: "/")
            .contains { $0.contains("=") && containsCloudUnsafeSecret(String($0)) }
    }

    private static func containsCloudUnsafeSecret(_ value: String) -> Bool {
        let lowercased = value.lowercased()
        let secretMarkers = [
            "access_token",
            "refresh_token",
            "authorization",
            "bearer ",
            "api_key",
            "apikey",
            "password",
            "passwd",
            "session",
            "secret",
            "token="
        ]
        return secretMarkers.contains { lowercased.contains($0) }
    }

    static func serviceForExperimentalCloudSync(_ service: BackupService) -> BackupService? {
        guard service.jsonMetadata.utf8.count <= 128 * 1_024,
              service.jsScript.utf8.count <= 512 * 1_024,
              let safeURL = PrivateCloudSourceURLPolicy.validatedHTTPURLString(
                service.url
              ) else {
            return nil
        }
        return BackupService(
            id: service.id,
            url: safeURL,
            jsonMetadata: service.jsonMetadata,
            jsScript: service.jsScript,
            isActive: service.isActive,
            sortIndex: service.sortIndex
        )
    }

    static func stremioAddonForExperimentalCloudSync(
        _ addon: BackupStremioAddon
    ) -> BackupStremioAddon? {
        guard addon.manifestJSON.utf8.count <= 256 * 1_024,
              let safeURL = PrivateCloudSourceURLPolicy.validatedHTTPURLString(
                addon.configuredURL
              ) else {
            return nil
        }
        return BackupStremioAddon(
            id: addon.id,
            configuredURL: safeURL,
            manifestJSON: addon.manifestJSON,
            isActive: addon.isActive,
            sortIndex: addon.sortIndex
        )
    }

    static func skyStreamSnapshotForExperimentalCloudSync(
        _ incoming: SkyStreamBackupSnapshot,
        stripArchives: Bool = false
    ) -> SkyStreamBackupSnapshot? {
        PluginCloudConfiguration.skyStreamSnapshotForExperimentalCloudSync(incoming, stripArchives: stripArchives)
    }

    static func captureMediaStateSettings(from defaults: UserDefaults? = nil) -> [String: Data] {
        var result: [String: Data] = [:]
        for key in MediaStateSettingRegistry.allKeys {
            let defaults = defaults ?? ProfileSettingsStore.store(for: key)
            guard MediaStateSettingRegistry.scope(for: key)?.appliesToCurrentPlatform == true,
                  let value = defaults.object(forKey: key),
                  PropertyListSerialization.propertyList(value, isValidFor: .binary),
                  let data = try? PropertyListSerialization.data(
                    fromPropertyList: value,
                    format: .binary,
                    options: 0
                  ) else {
                continue
            }
            result[key] = data
        }
        return result
    }

    mutating func excludeDeviceLocalMangayomiSelections(using local: MangayomiMediaLocalSelectionSnapshot) {
        servicesAutoModeSourceIds = local.cloudValue(servicesAutoModeSourceIds, forKey: "servicesAutoModeSourceIds") as? [String] ?? servicesAutoModeSourceIds
        servicesAutoModeSourceOrderIds = local.cloudValue(servicesAutoModeSourceOrderIds, forKey: "servicesAutoModeSourceOrderIds") as? [String] ?? servicesAutoModeSourceOrderIds
        if let current = servicesExtraRulesSourceIds {
            servicesExtraRulesSourceIds = local.cloudValue(current, forKey: "servicesExtraRulesSourceIds") as? [String] ?? current
        }
        servicesSettings = servicesSettings.map(local.cloudSettings)
        mediaStateSettings = mediaStateSettings.map(local.cloudSettings)
    }

    static func restoreMediaStateSettings(
        _ settings: [String: Data]?,
        to defaults: UserDefaults? = nil,
        appliesProfileScopedWrites: Bool = true,
        appliesServicesScopedWrites: Bool = true
    ) {
        guard let settings else { return }
        for (key, data) in settings {
            switch LunaSettingsRegistry.scope(for: key) {
            case .profile where !appliesProfileScopedWrites:
                continue
            case .services where !appliesServicesScopedWrites:
                continue
            case .profile, .services, .device:
                break
            }
            let defaults = defaults ?? ProfileSettingsStore.store(for: key)
            guard MediaStateSettingRegistry.scope(for: key)?.appliesToCurrentPlatform == true,
                  let value = MediaStateSettingValueValidator.validatedValue(
                      from: data,
                      forKey: key
                  ) else {
                continue
            }
            defaults.set(value, forKey: key)
        }
    }

    static func mediaStateSettings(fromJSONValue value: Any?) -> [String: Data]? {
        guard let values = value as? [String: Any] else { return nil }
        let decoded = values.reduce(into: [String: Data]()) { result, item in
            guard !MediaStateSettingRegistry.isLegacyReaderKey(item.key),
                  let base64 = item.value as? String,
                  let data = Data(base64Encoded: base64) else { return }
            result[item.key] = data
        }
        return decoded
    }

    enum CodingKeys: String, CodingKey {
        case version, createdDate
        case accentColor, settingsGradientColor, tmdbLanguage, selectedAppearance, enableSubtitlesByDefault, defaultSubtitleLanguage, playerSubtitleAppearanceEnabled, enableVLCSubtitleEditMenu, preferredAutoAudioLanguage, preferredAnimeAudioLanguage, inAppPlayer, playerChoice
        case localNotificationSubscriptions, localNotificationEpisodeReminders, localNotificationEpisodeLeadTime, localNotificationSeasonLeadTime, localNotificationIncludeAnimeSpecials
        case defaultPlaybackSpeed, holdSpeedPlayer, externalPlayer, preferDownloadedMedia, alwaysLandscape, playerPlaybackLockEnabled, aniSkipEnabled, introDBEnabled, introDBAppEnabled, aniSkipAutoSkip, skip85sEnabled, skip85sAlwaysVisible, showNextEpisodeButton, showEpisodeBrowserButton, showVLCEpisodeBrowserButton, showPlayerServicesButton, showNextEpisodePosterButton, nextEpisodeThreshold, nextEpisodeSkipFillerEnabled, vlcHeaderProxyEnabled
        case playerBrightnessGestureEnabled, playerVolumeGestureEnabled, vlcBrightnessGestureEnabled, vlcVolumeGestureEnabled, playerTwoFingerTapPlayPauseEnabled, playerCenterTapPlayPauseEnabled, playerDoubleTapSeekEnabled, vlcDoubleTapSeekEnabled, playerDoubleTapSeekSeconds, vlcDoubleTapSeekSeconds, playerOpenSubtitlesEnabled, vlcOpenSubtitlesEnabled, playerOpenSubtitlesAutoFallbackEnabled, vlcOpenSubtitlesAutoFallbackEnabled, playerPerformanceOverlayEnabled, mpvForegroundFPS, mpvRenderBackend, mpvMetalQualityProfile, mpvUpscalingMode, mpvNeuralUpscaler, mpvNeuralUpscalerTV, mpvPlayerSkin, mpvPlayerSkinCustomPrimaryColor, mpvPlayerSkinCustomSecondaryColor, mpvPlayerSkinAnimationsEnabled, mpvPlayerSkinTintControlsOnly, mpvPictureInPictureEnabled, mpvAppExitPictureInPictureEnabled, mpvHDRMode, mpvSurroundSoundEnabled, mpvDolbyAtmosEnabled, mpvDolbyVisionEnabled, smartInAppPlayerChoosingEnabled, experimentalFeaturesEnabled, experimentalFeaturesLastChangedAt, experimentalMPVPreloadEnabled, experimentalMPVSmoothTransitionEnabled, experimentalMPVPreloadCellularEnabled, experimentalMPVPreloadWifiLimitMB, experimentalMPVPreloadCellularLimitMB, experimentalMPVShowRemainingTime, experimentalMPVPreciseProgress, experimentalMPVIgnoreSpecialSubtitleStyles, experimentalMPVPreloadAutoClear
        case subtitleForegroundColor, subtitleStrokeColor, subtitleStrokeWidth, subtitleFontSize, subtitleVerticalOffset, subtitlesVisible
        case hideSplashScreen, modeSwitchAnimationEnabled, seasonMenu, horizontalEpisodeList, mediaDetailTitleArtworkEnabled, mediaDetailAlternatePosterEnabled, mediaDetailSimilarTitlesEnabled, homeAnimatedBackgroundEnabled, homeAnimatedBackgroundQuality, homeAnimatedBackgroundFrameRate, appPerformanceOverlayEnabled, experimentalMediaDesignPreset, experimentalHeroBleedLevel, experimentalMultiGradientPalette, experimentalHeroHeightScale, experimentalHeroBleedStrength, experimentalHeroFadeDistanceScale, experimentalSectionSpacingScale, experimentalCardRadiusScale, experimentalMediaCardScale, experimentalGlassStrength, experimentalGradientBaseDarkness, experimentalGradientAccentIntensity, experimentalGradientScrollMotion, experimentalGradientUseCustomColors, experimentalGradientColorA, experimentalGradientColorB, experimentalGradientColorC, atmosphereStyle, atmosphereSolidColorSource, atmosphereSolidColor, mediaDetailElementOrder, mediaDetailHiddenElements, mediaColumnsPortrait, mediaColumnsLandscape
        case autoClearCacheEnabled, autoClearCacheThresholdMB, highQualityThreshold, backgroundHLSPipelineEnabled, autoUpdateServicesEnabled, servicesAutoModeEnabled, servicesAutoSelectEpisodesEnabled, servicesAutoModeErrorIntelligenceEnabled, servicesAutoModeSourceIds, servicesAutoModeSourceOrderIds, servicesAutoModeQualityPreference, servicesResultMinimumSimilarity, servicesDropMismatchedResults, servicesStremioStyleSheetEnabled, servicesIncludedStreamLanguages, servicesHiddenStreamLanguages, servicesHideStreamsWithoutLanguageData, servicesAssumeOriginalAudio, servicesTreatDubbedAnimeAsEnglish, servicesHiddenStreamQualities, servicesHideStreamsWithoutDetectedQuality, servicesExtraRulesSourceIds, githubReleaseAutoCheckEnabled, githubReleaseUpdateAvailable, githubReleaseLatestVersion, githubReleaseURL, githubReleaseShowAlertPending, githubReleaseLastPromptedVersion, filterHorrorContent = "filterHorror", selectedSimilarityAlgorithm
        case collections, progressData, services, stremioAddons, skyStream, nuvioPlugins
        case mangayomiMediaState
        case searchHistory
        case userRatings, userRatingNotes, userRatingLegacyAttachments
        case mediaStateSettings

        case profiles, activeProfileID
        case topLevelSettingKeys
        case servicesSettings, servicesSettingsWereCaptured
        case sharesServices
        case skyStreamSharedPayloads, nuvioSharedPayloads
    }

    // "trackerState", "catalogs", "recommendationCache", and
    // "experimentalICloudSyncEnabled" are legacy backup domains/flags: old
    // backups may carry them, but they are ignored on decode and must never
    // be treated as settings.
    private static let nonSettingCodingKeyRawValues: Set<String> = [
        "version", "createdDate",
        "collections", "progressData", "trackerState", "catalogs", "services",
        "stremioAddons", "skyStream", "nuvioPlugins",
        "mangayomiMediaState",
        "searchHistory", "recommendationCache", "experimentalICloudSyncEnabled", "userRatings", "userRatingNotes", "userRatingLegacyAttachments",
        "mediaStateSettings", "profiles", "activeProfileID", "topLevelSettingKeys", "servicesSettings",
        "servicesSettingsWereCaptured",
        "sharesServices", "skyStreamSharedPayloads", "nuvioSharedPayloads"
    ]

    private static func decodedSettingKeyRawValues(
        in container: KeyedDecodingContainer<CodingKeys>
    ) -> Set<String> {
        Set(container.allKeys.compactMap { key in
            guard !nonSettingCodingKeyRawValues.contains(key.rawValue),
                  (try? container.decodeNil(forKey: key)) == false else {
                return nil
            }
            return key.rawValue
        })
    }



    fileprivate static func sanitizedDeclaredTopLevelSettingKeys(
        _ values: [String]?
    ) -> Set<String> {
        guard let values else { return [] }
        return Set(values.prefix(512).compactMap { rawKey in
            guard let key = CodingKeys(rawValue: rawKey),
                  !nonSettingCodingKeyRawValues.contains(key.rawValue) else {
                return nil
            }
            return key.rawValue
        })
    }

    static func decodedTopLevelSettingKeys(fromJSONObject json: [String: Any]) -> Set<String> {
        let candidates = Set(json.compactMap { rawKey, value -> String? in
            guard !(value is NSNull),
                  let key = CodingKeys(rawValue: rawKey),
                  !nonSettingCodingKeyRawValues.contains(key.rawValue) else {
                return nil
            }
            return key.rawValue
        })
        guard !candidates.isEmpty else { return [] }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func strictlyDecodes(_ keys: Set<String>) -> Bool {
            var probe: [String: Any] = [
                "version": currentCloudSchemaVersion,
                "createdDate": "1970-01-01T00:00:00Z"
            ]
            for key in keys {
                probe[key] = json[key]
            }
            guard JSONSerialization.isValidJSONObject(probe),
                  let data = try? JSONSerialization.data(withJSONObject: probe) else {
                return false
            }
            return (try? decoder.decode(BackupData.self, from: data)) != nil
        }

        // The common lenient path is a malformed independent domain, not a
        // malformed setting. Validate the whole setting aggregate once, then
        // fall back to isolated probes only when one member is bad.
        if strictlyDecodes(candidates) { return candidates }
        return Set(candidates.filter { strictlyDecodes([$0]) })
    }

    static func topLevelSettingIsAuthoritative(
        storageKey: String,
        decodedWireKeys: Set<String>,
        allSettingsWereCaptured: Bool = false
    ) -> Bool {
        if allSettingsWereCaptured { return true }
        return settingWireKeys(forStorageKey: storageKey).contains {
            decodedWireKeys.contains($0)
        }
    }

    private static func settingWireKeys(forStorageKey storageKey: String) -> [String] {
        switch storageKey {
        case "eclipseThemeGradientColor":
            return ["settingsGradientColor"]
        case "playbackEngine", "inAppPlayer":
            return ["inAppPlayer", "playerChoice"]
        case "playerSubtitleAppearanceEnabled":
            return ["playerSubtitleAppearanceEnabled", "enableVLCSubtitleEditMenu"]
        case "showEpisodeBrowserButton":
            return ["showEpisodeBrowserButton", "showVLCEpisodeBrowserButton"]
        case "playerBrightnessGestureEnabled":
            return ["playerBrightnessGestureEnabled", "vlcBrightnessGestureEnabled"]
        case "playerVolumeGestureEnabled":
            return ["playerVolumeGestureEnabled", "vlcVolumeGestureEnabled"]
        case "playerDoubleTapSeekEnabled":
            return ["playerDoubleTapSeekEnabled", "vlcDoubleTapSeekEnabled"]
        case "playerDoubleTapSeekSeconds":
            return ["playerDoubleTapSeekSeconds", "vlcDoubleTapSeekSeconds"]
        case "playerOpenSubtitlesEnabled":
            return ["playerOpenSubtitlesEnabled", "vlcOpenSubtitlesEnabled"]
        case "playerOpenSubtitlesAutoFallbackEnabled":
            return ["playerOpenSubtitlesAutoFallbackEnabled", "vlcOpenSubtitlesAutoFallbackEnabled"]
        case "subtitles_foregroundColor":
            return ["subtitleForegroundColor"]
        case "subtitles_strokeColor":
            return ["subtitleStrokeColor"]
        case "subtitles_strokeWidth":
            return ["subtitleStrokeWidth"]
        case "subtitles_fontSize":
            return ["subtitleFontSize"]
        case "playerSubtitleOverlayBottomConstant":
            return ["subtitleVerticalOffset"]
        case "subtitles_isVisible":
            return ["subtitlesVisible"]
        case "showCastSection":
            return ["mediaDetailHiddenElements"]
        default:
            return [storageKey]
        }
    }

    func topLevelSettingIsAuthoritative(storageKey: String) -> Bool {
        Self.topLevelSettingIsAuthoritative(
            storageKey: storageKey,
            decodedWireKeys: decodedTopLevelSettingKeys,
            allSettingsWereCaptured: allTopLevelSettingsWereCaptured
        )
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        version = try container.decodeIfPresent(String.self, forKey: .version) ?? "1.0"
        createdDate = try container.decode(Date.self, forKey: .createdDate)
        accentColor = try Self.decodeColorData(from: container, forKey: .accentColor)
        settingsGradientColor = try Self.decodeColorData(from: container, forKey: .settingsGradientColor)
        tmdbLanguage = try container.decodeIfPresent(String.self, forKey: .tmdbLanguage) ?? "en-US"
        selectedAppearance = Self.sanitizedAppearance(try container.decodeIfPresent(String.self, forKey: .selectedAppearance))
        enableSubtitlesByDefault = try container.decodeIfPresent(Bool.self, forKey: .enableSubtitlesByDefault) ?? false
        defaultSubtitleLanguage = try container.decodeIfPresent(String.self, forKey: .defaultSubtitleLanguage) ?? "en"
        playerSubtitleAppearanceEnabled = try container.decodeIfPresent(Bool.self, forKey: .playerSubtitleAppearanceEnabled)
            ?? container.decodeIfPresent(Bool.self, forKey: .enableVLCSubtitleEditMenu)
            ?? true

        preferredAutoAudioLanguage = try container.decodeIfPresent(String.self, forKey: .preferredAutoAudioLanguage) ?? "en"
        preferredAnimeAudioLanguage = try container.decodeIfPresent(String.self, forKey: .preferredAnimeAudioLanguage) ?? "en"

        inAppPlayer = Settings.normalizedInAppPlayer(
            try container.decodeIfPresent(String.self, forKey: .inAppPlayer)
                ?? container.decodeIfPresent(String.self, forKey: .playerChoice)
        )
        localNotificationSubscriptions = Self.sanitizedLocalNotificationSubscriptions(
            try container.decodeIfPresent(String.self, forKey: .localNotificationSubscriptions)
        )
        localNotificationEpisodeReminders = Self.sanitizedLocalNotificationEpisodeReminders(
            try container.decodeIfPresent(String.self, forKey: .localNotificationEpisodeReminders)
        )
        localNotificationEpisodeLeadTime = Self.sanitizedLocalNotificationEpisodeLeadTime(
            try container.decodeIfPresent(Int.self, forKey: .localNotificationEpisodeLeadTime)
        )
        localNotificationSeasonLeadTime = Self.sanitizedLocalNotificationSeasonLeadTime(
            try container.decodeIfPresent(Int.self, forKey: .localNotificationSeasonLeadTime)
        )
        localNotificationIncludeAnimeSpecials = try container.decodeIfPresent(Bool.self, forKey: .localNotificationIncludeAnimeSpecials)

        defaultPlaybackSpeed = Self.sanitizedDefaultPlaybackSpeed(
            try container.decodeIfPresent(Double.self, forKey: .defaultPlaybackSpeed)
        )
        holdSpeedPlayer = Self.sanitizedHoldSpeedPlayer(
            try container.decodeIfPresent(Double.self, forKey: .holdSpeedPlayer)
        )
        externalPlayer = try container.decodeIfPresent(String.self, forKey: .externalPlayer) ?? "none"
        preferDownloadedMedia = try container.decodeIfPresent(Bool.self, forKey: .preferDownloadedMedia) ?? false
        alwaysLandscape = try container.decodeIfPresent(Bool.self, forKey: .alwaysLandscape) ?? false
        playerPlaybackLockEnabled = try container.decodeIfPresent(Bool.self, forKey: .playerPlaybackLockEnabled) ?? PlayerPlaybackLockSettings.defaultEnabled
        aniSkipEnabled = try container.decodeIfPresent(Bool.self, forKey: .aniSkipEnabled) ?? true
        introDBEnabled = try container.decodeIfPresent(Bool.self, forKey: .introDBEnabled) ?? true
        introDBAppEnabled = try container.decodeIfPresent(Bool.self, forKey: .introDBAppEnabled) ?? true
        aniSkipAutoSkip = try container.decodeIfPresent(Bool.self, forKey: .aniSkipAutoSkip) ?? false
        skip85sEnabled = try container.decodeIfPresent(Bool.self, forKey: .skip85sEnabled) ?? false
        skip85sAlwaysVisible = try container.decodeIfPresent(Bool.self, forKey: .skip85sAlwaysVisible) ?? false
        showNextEpisodeButton = try container.decodeIfPresent(Bool.self, forKey: .showNextEpisodeButton) ?? true
        showEpisodeBrowserButton = try container.decodeIfPresent(Bool.self, forKey: .showEpisodeBrowserButton)
            ?? container.decodeIfPresent(Bool.self, forKey: .showVLCEpisodeBrowserButton)
            ?? true
        showPlayerServicesButton = try container.decodeIfPresent(Bool.self, forKey: .showPlayerServicesButton) ?? false
        showNextEpisodePosterButton = try container.decodeIfPresent(Bool.self, forKey: .showNextEpisodePosterButton) ?? false
        nextEpisodeThreshold = Self.sanitizedNextEpisodeThreshold(
            try container.decodeIfPresent(Double.self, forKey: .nextEpisodeThreshold)
        )
        nextEpisodeSkipFillerEnabled = try container.decodeIfPresent(Bool.self, forKey: .nextEpisodeSkipFillerEnabled) ?? NextEpisodeFillerSettings.defaultEnabled
        playerBrightnessGestureEnabled = try container.decodeIfPresent(Bool.self, forKey: .playerBrightnessGestureEnabled)
            ?? container.decodeIfPresent(Bool.self, forKey: .vlcBrightnessGestureEnabled)
            ?? false
        playerVolumeGestureEnabled = try container.decodeIfPresent(Bool.self, forKey: .playerVolumeGestureEnabled)
            ?? container.decodeIfPresent(Bool.self, forKey: .vlcVolumeGestureEnabled)
            ?? false
        playerTwoFingerTapPlayPauseEnabled = try container.decodeIfPresent(Bool.self, forKey: .playerTwoFingerTapPlayPauseEnabled) ?? true
        playerCenterTapPlayPauseEnabled = try container.decodeIfPresent(Bool.self, forKey: .playerCenterTapPlayPauseEnabled) ?? true
        playerDoubleTapSeekEnabled = try container.decodeIfPresent(Bool.self, forKey: .playerDoubleTapSeekEnabled)
            ?? container.decodeIfPresent(Bool.self, forKey: .vlcDoubleTapSeekEnabled)
            ?? true
        playerDoubleTapSeekSeconds = Self.sanitizedPlayerDoubleTapSeekSeconds(
            try container.decodeIfPresent(Double.self, forKey: .playerDoubleTapSeekSeconds)
                ?? container.decodeIfPresent(Double.self, forKey: .vlcDoubleTapSeekSeconds)
        )
        playerOpenSubtitlesEnabled = try container.decodeIfPresent(Bool.self, forKey: .playerOpenSubtitlesEnabled)
            ?? container.decodeIfPresent(Bool.self, forKey: .vlcOpenSubtitlesEnabled)
            ?? false
        playerOpenSubtitlesAutoFallbackEnabled = try container.decodeIfPresent(Bool.self, forKey: .playerOpenSubtitlesAutoFallbackEnabled)
            ?? container.decodeIfPresent(Bool.self, forKey: .vlcOpenSubtitlesAutoFallbackEnabled)
            ?? true
        playerPerformanceOverlayEnabled = try container.decodeIfPresent(Bool.self, forKey: .playerPerformanceOverlayEnabled) ?? false
        mpvForegroundFPS = Self.sanitizedMPVForegroundFPS(try container.decodeIfPresent(Int.self, forKey: .mpvForegroundFPS) ?? 30)
        mpvRenderBackend = Self.sanitizedMPVRenderBackend(try container.decodeIfPresent(String.self, forKey: .mpvRenderBackend))
        mpvMetalQualityProfile = Self.sanitizedMPVMetalQualityProfile(try container.decodeIfPresent(String.self, forKey: .mpvMetalQualityProfile))
        mpvUpscalingMode = Self.sanitizedMPVUpscalingMode(try container.decodeIfPresent(String.self, forKey: .mpvUpscalingMode))
        mpvNeuralUpscaler = Self.sanitizedMPVNeuralUpscaler(try container.decodeIfPresent(String.self, forKey: .mpvNeuralUpscaler))
        mpvNeuralUpscalerTV = Self.sanitizedMPVNeuralUpscaler(try container.decodeIfPresent(String.self, forKey: .mpvNeuralUpscalerTV))
        mpvPlayerSkin = Self.sanitizedMPVPlayerSkin(try container.decodeIfPresent(String.self, forKey: .mpvPlayerSkin))
        mpvPlayerSkinCustomPrimaryColor = try Self.decodeColorData(from: container, forKey: .mpvPlayerSkinCustomPrimaryColor)
        mpvPlayerSkinCustomSecondaryColor = try Self.decodeColorData(from: container, forKey: .mpvPlayerSkinCustomSecondaryColor)
        mpvPlayerSkinAnimationsEnabled = try container.decodeIfPresent(Bool.self, forKey: .mpvPlayerSkinAnimationsEnabled) ?? MPVPlayerSkinSettings.defaultAnimationsEnabled
        mpvPlayerSkinTintControlsOnly = try container.decodeIfPresent(Bool.self, forKey: .mpvPlayerSkinTintControlsOnly) ?? MPVPlayerSkinSettings.defaultTintControlsOnly
        mpvPictureInPictureEnabled = try container.decodeIfPresent(Bool.self, forKey: .mpvPictureInPictureEnabled) ?? true
        mpvAppExitPictureInPictureEnabled = try container.decodeIfPresent(Bool.self, forKey: .mpvAppExitPictureInPictureEnabled) ?? false
        mpvHDRMode = MPVHDRMode(rawValue: try container.decodeIfPresent(String.self, forKey: .mpvHDRMode) ?? MPVHDRMode.defaultMode.rawValue)?.rawValue ?? MPVHDRMode.defaultMode.rawValue
        mpvSurroundSoundEnabled = try container.decodeIfPresent(Bool.self, forKey: .mpvSurroundSoundEnabled) ?? true
        mpvDolbyAtmosEnabled = try container.decodeIfPresent(Bool.self, forKey: .mpvDolbyAtmosEnabled) ?? true
        mpvDolbyVisionEnabled = try container.decodeIfPresent(Bool.self, forKey: .mpvDolbyVisionEnabled) ?? true
        smartInAppPlayerChoosingEnabled = try container.decodeIfPresent(Bool.self, forKey: .smartInAppPlayerChoosingEnabled) ?? false
        experimentalFeaturesEnabled = try container.decodeIfPresent(Bool.self, forKey: .experimentalFeaturesEnabled)
        experimentalFeaturesLastChangedAt = Self.sanitizedExperimentalFeaturesLastChangedAt(
            try container.decodeIfPresent(Double.self, forKey: .experimentalFeaturesLastChangedAt)
        )
        experimentalMPVPreloadEnabled = try container.decodeIfPresent(Bool.self, forKey: .experimentalMPVPreloadEnabled) ?? true
        experimentalMPVSmoothTransitionEnabled = try container.decodeIfPresent(Bool.self, forKey: .experimentalMPVSmoothTransitionEnabled) ?? true
        experimentalMPVPreloadCellularEnabled = try container.decodeIfPresent(Bool.self, forKey: .experimentalMPVPreloadCellularEnabled) ?? false
        experimentalMPVPreloadWifiLimitMB = ExperimentalFeatureState.resolvedMPVPreloadWifiLimitMB(try container.decodeIfPresent(Int.self, forKey: .experimentalMPVPreloadWifiLimitMB) ?? ExperimentalFeatureState.mpvPreloadWifiDefaultLimitMB)
        experimentalMPVPreloadCellularLimitMB = ExperimentalFeatureState.resolvedMPVPreloadCellularLimitMB(try container.decodeIfPresent(Int.self, forKey: .experimentalMPVPreloadCellularLimitMB) ?? ExperimentalFeatureState.mpvPreloadCellularDefaultLimitMB)
        experimentalMPVShowRemainingTime = try container.decodeIfPresent(Bool.self, forKey: .experimentalMPVShowRemainingTime) ?? true
        experimentalMPVPreciseProgress = try container.decodeIfPresent(Bool.self, forKey: .experimentalMPVPreciseProgress) ?? true
        experimentalMPVIgnoreSpecialSubtitleStyles = try container.decodeIfPresent(Bool.self, forKey: .experimentalMPVIgnoreSpecialSubtitleStyles) ?? false
        experimentalMPVPreloadAutoClear = try container.decodeIfPresent(Bool.self, forKey: .experimentalMPVPreloadAutoClear) ?? true

        subtitleForegroundColor = try Self.decodeColorData(from: container, forKey: .subtitleForegroundColor)
        subtitleStrokeColor = try Self.decodeColorData(from: container, forKey: .subtitleStrokeColor)
        subtitleStrokeWidth = Self.sanitizedSubtitleStrokeWidth(
            try container.decodeIfPresent(Double.self, forKey: .subtitleStrokeWidth)
        )
        subtitleFontSize = Self.sanitizedSubtitleFontSize(
            try container.decodeIfPresent(Double.self, forKey: .subtitleFontSize)
        )
        subtitleVerticalOffset = Self.sanitizedSubtitleVerticalOffset(
            try container.decodeIfPresent(Double.self, forKey: .subtitleVerticalOffset)
        )
        subtitlesVisible = try container.decodeIfPresent(Bool.self, forKey: .subtitlesVisible) ?? false

        hideSplashScreen = try container.decodeIfPresent(Bool.self, forKey: .hideSplashScreen)
        modeSwitchAnimationEnabled = try container.decodeIfPresent(Bool.self, forKey: .modeSwitchAnimationEnabled) ?? ModeSwitchAnimationSettings.defaultEnabled
        seasonMenu = try container.decodeIfPresent(Bool.self, forKey: .seasonMenu) ?? false
        horizontalEpisodeList = try container.decodeIfPresent(Bool.self, forKey: .horizontalEpisodeList) ?? false
        mediaDetailTitleArtworkEnabled = try container.decodeIfPresent(Bool.self, forKey: .mediaDetailTitleArtworkEnabled) ?? MediaDetailTitleArtworkSettings.defaultEnabled
        mediaDetailAlternatePosterEnabled = try container.decodeIfPresent(Bool.self, forKey: .mediaDetailAlternatePosterEnabled) ?? MediaDetailAlternatePosterSettings.defaultEnabled
        mediaDetailSimilarTitlesEnabled = try container.decodeIfPresent(Bool.self, forKey: .mediaDetailSimilarTitlesEnabled) ?? MediaDetailSimilarTitlesSettings.defaultEnabled
        homeAnimatedBackgroundEnabled = try container.decodeIfPresent(Bool.self, forKey: .homeAnimatedBackgroundEnabled)
        homeAnimatedBackgroundQuality = Self.sanitizedAmbientBackgroundQuality(try container.decodeIfPresent(String.self, forKey: .homeAnimatedBackgroundQuality))
        homeAnimatedBackgroundFrameRate = Self.sanitizedAmbientBackgroundFrameRate(try container.decodeIfPresent(String.self, forKey: .homeAnimatedBackgroundFrameRate))
        appPerformanceOverlayEnabled = try container.decodeIfPresent(Bool.self, forKey: .appPerformanceOverlayEnabled) ?? AppPerformanceOverlaySettings.defaultEnabled
        experimentalMediaDesignPreset = Self.sanitizedExperimentalMediaDesignPreset(try container.decodeIfPresent(String.self, forKey: .experimentalMediaDesignPreset))
        experimentalHeroBleedLevel = Self.sanitizedExperimentalHeroBleedLevel(try container.decodeIfPresent(String.self, forKey: .experimentalHeroBleedLevel))
        experimentalMultiGradientPalette = Self.sanitizedExperimentalMultiGradientPalette(try container.decodeIfPresent(String.self, forKey: .experimentalMultiGradientPalette))
        experimentalHeroHeightScale = Self.sanitizedExperimentalHeroHeightScale(try container.decodeIfPresent(Double.self, forKey: .experimentalHeroHeightScale))
        experimentalHeroBleedStrength = Self.sanitizedExperimentalHeroBleedStrength(try container.decodeIfPresent(Double.self, forKey: .experimentalHeroBleedStrength))
        experimentalHeroFadeDistanceScale = Self.sanitizedExperimentalHeroFadeDistanceScale(try container.decodeIfPresent(Double.self, forKey: .experimentalHeroFadeDistanceScale))
        experimentalSectionSpacingScale = Self.sanitizedExperimentalSectionSpacingScale(try container.decodeIfPresent(Double.self, forKey: .experimentalSectionSpacingScale))
        experimentalCardRadiusScale = Self.sanitizedExperimentalCardRadiusScale(try container.decodeIfPresent(Double.self, forKey: .experimentalCardRadiusScale))
        experimentalMediaCardScale = Self.sanitizedExperimentalMediaCardScale(try container.decodeIfPresent(Double.self, forKey: .experimentalMediaCardScale))
        experimentalGlassStrength = Self.sanitizedExperimentalGlassStrength(try container.decodeIfPresent(Double.self, forKey: .experimentalGlassStrength))
        experimentalGradientBaseDarkness = Self.sanitizedExperimentalGradientBaseDarkness(try container.decodeIfPresent(Double.self, forKey: .experimentalGradientBaseDarkness))
        experimentalGradientAccentIntensity = Self.sanitizedExperimentalGradientAccentIntensity(try container.decodeIfPresent(Double.self, forKey: .experimentalGradientAccentIntensity))
        experimentalGradientScrollMotion = Self.sanitizedExperimentalGradientScrollMotion(try container.decodeIfPresent(Double.self, forKey: .experimentalGradientScrollMotion))
        experimentalGradientUseCustomColors = try container.decodeIfPresent(Bool.self, forKey: .experimentalGradientUseCustomColors) ?? false
        experimentalGradientColorA = try Self.decodeColorData(from: container, forKey: .experimentalGradientColorA)
        experimentalGradientColorB = try Self.decodeColorData(from: container, forKey: .experimentalGradientColorB)
        experimentalGradientColorC = try Self.decodeColorData(from: container, forKey: .experimentalGradientColorC)
        atmosphereStyle = Self.sanitizedAtmosphereStyle(try container.decodeIfPresent(String.self, forKey: .atmosphereStyle))
        atmosphereSolidColorSource = Self.sanitizedAtmosphereSolidColorSource(try container.decodeIfPresent(String.self, forKey: .atmosphereSolidColorSource))
        atmosphereSolidColor = try Self.decodeColorData(from: container, forKey: .atmosphereSolidColor)
        mediaDetailElementOrder = Self.sanitizedMediaDetailElementOrder(try container.decodeIfPresent(String.self, forKey: .mediaDetailElementOrder))
        mediaDetailHiddenElements = Self.sanitizedMediaDetailHiddenElements(try container.decodeIfPresent(String.self, forKey: .mediaDetailHiddenElements))
        mediaColumnsPortrait = try container.decodeIfPresent(Int.self, forKey: .mediaColumnsPortrait) ?? 3
        mediaColumnsLandscape = try container.decodeIfPresent(Int.self, forKey: .mediaColumnsLandscape) ?? 5

        autoClearCacheEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoClearCacheEnabled) ?? false
        autoClearCacheThresholdMB = Self.sanitizedAutoClearCacheThresholdMB(
            try container.decodeIfPresent(Double.self, forKey: .autoClearCacheThresholdMB)
        )
        highQualityThreshold = Self.sanitizedHighQualityThreshold(
            try container.decodeIfPresent(Double.self, forKey: .highQualityThreshold)
        )
        backgroundHLSPipelineEnabled = try container.decodeIfPresent(Bool.self, forKey: .backgroundHLSPipelineEnabled) ?? false
        autoUpdateServicesEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoUpdateServicesEnabled) ?? true
        servicesAutoModeEnabled = try container.decodeIfPresent(Bool.self, forKey: .servicesAutoModeEnabled) ?? AutoModeSettings.defaultEnabled
        servicesAutoSelectEpisodesEnabled = try container.decodeIfPresent(Bool.self, forKey: .servicesAutoSelectEpisodesEnabled) ?? false
        servicesAutoModeErrorIntelligenceEnabled = try container.decodeIfPresent(Bool.self, forKey: .servicesAutoModeErrorIntelligenceEnabled) ?? AutoModeErrorIntelligenceSettings.defaultEnabled
        servicesAutoModeSourceIds = Self.sanitizedStringList(try container.decodeIfPresent([String].self, forKey: .servicesAutoModeSourceIds))
        servicesAutoModeSourceOrderIds = Self.sanitizedStringList(try container.decodeIfPresent([String].self, forKey: .servicesAutoModeSourceOrderIds))
        servicesAutoModeQualityPreference = AutoModeQualityPreference.sanitizedRawValue(try container.decodeIfPresent(String.self, forKey: .servicesAutoModeQualityPreference))
        servicesResultMinimumSimilarity = Self.sanitizedServicesResultMinimumSimilarity(try container.decodeIfPresent(Double.self, forKey: .servicesResultMinimumSimilarity))
        servicesDropMismatchedResults = try container.decodeIfPresent(Bool.self, forKey: .servicesDropMismatchedResults) ?? ServicesResultRankingSettings.defaultDropMismatchedResults
        servicesStremioStyleSheetEnabled = try container.decodeIfPresent(Bool.self, forKey: .servicesStremioStyleSheetEnabled) ?? ServicesSheetPresentationSettings.defaultStremioStyleEnabled
        servicesIncludedStreamLanguages = StreamLanguageFilter.sanitizedLanguageList(try container.decodeIfPresent([String].self, forKey: .servicesIncludedStreamLanguages) ?? [])
        servicesHiddenStreamLanguages = StreamLanguageFilter.sanitizedLanguageList(try container.decodeIfPresent([String].self, forKey: .servicesHiddenStreamLanguages) ?? [])
        servicesHideStreamsWithoutLanguageData = try container.decodeIfPresent(Bool.self, forKey: .servicesHideStreamsWithoutLanguageData) ?? false
        servicesAssumeOriginalAudio = try container.decodeIfPresent(Bool.self, forKey: .servicesAssumeOriginalAudio) ?? false
        servicesTreatDubbedAnimeAsEnglish = try container.decodeIfPresent(Bool.self, forKey: .servicesTreatDubbedAnimeAsEnglish) ?? false
        servicesHiddenStreamQualities = StreamLanguageFilter.sanitizedQualityHeights(try container.decodeIfPresent([Int].self, forKey: .servicesHiddenStreamQualities) ?? [])
        servicesHideStreamsWithoutDetectedQuality = try container.decodeIfPresent(Bool.self, forKey: .servicesHideStreamsWithoutDetectedQuality) ?? false
        if let decodedSourceIds = try container.decodeIfPresent([String].self, forKey: .servicesExtraRulesSourceIds) {
            servicesExtraRulesSourceIds = StreamLanguageFilter.sanitizedExtraRulesSourceIds(decodedSourceIds)
        } else {
            servicesExtraRulesSourceIds = nil
        }
        githubReleaseAutoCheckEnabled = try container.decodeIfPresent(Bool.self, forKey: .githubReleaseAutoCheckEnabled) ?? true
        githubReleaseUpdateAvailable = try container.decodeIfPresent(Bool.self, forKey: .githubReleaseUpdateAvailable) ?? false
        githubReleaseLatestVersion = try container.decodeIfPresent(String.self, forKey: .githubReleaseLatestVersion) ?? ""
        githubReleaseURL = try container.decodeIfPresent(String.self, forKey: .githubReleaseURL) ?? ""
        githubReleaseShowAlertPending = try container.decodeIfPresent(Bool.self, forKey: .githubReleaseShowAlertPending) ?? false
        githubReleaseLastPromptedVersion = try container.decodeIfPresent(String.self, forKey: .githubReleaseLastPromptedVersion) ?? ""
        filterHorrorContent = try container.decodeIfPresent(Bool.self, forKey: .filterHorrorContent) ?? false
        selectedSimilarityAlgorithm = Self.sanitizedSimilarityAlgorithm(try container.decodeIfPresent(String.self, forKey: .selectedSimilarityAlgorithm))

        let decodedCollections = try container.decodeIfPresent(
            [BackupCollection].self,
            forKey: .collections
        )
        let decodedProgress = try container.decodeIfPresent(
            ProgressData.self,
            forKey: .progressData
        )
        let decodedServices = try container.decodeIfPresent(
            [BackupService].self,
            forKey: .services
        )
        collections = Self.sanitizedCollections(decodedCollections ?? [])
        progressData = Self.sanitizedProgressData(decodedProgress ?? ProgressData())
        services = decodedServices ?? []
        stremioAddons = try container.decodeIfPresent([BackupStremioAddon].self, forKey: .stremioAddons)
        skyStream = try container.decodeIfPresent(SkyStreamBackupSnapshot.self, forKey: .skyStream)
        nuvioPlugins = try container.decodeIfPresent(NuvioStoredPluginsState.self, forKey: .nuvioPlugins)
        searchHistory = try container.decodeIfPresent(BackupSearchHistory.self, forKey: .searchHistory) ?? BackupSearchHistory()
        mangayomiMediaState = try container.decodeIfPresent(BackupMangayomiMediaState.self, forKey: .mangayomiMediaState)
        let decodedUserRatings = Self.decodeUserRatingsIfPresent(from: container)
        let decodedUserRatingNotes = try container.decodeIfPresent(
            [String: String].self,
            forKey: .userRatingNotes
        )
        userRatings = decodedUserRatings ?? [:]
        userRatingNotes = Self.sanitizedUserRatingNotes(decodedUserRatingNotes ?? [:])
        userRatingLegacyAttachments = Self.sanitizedUserRatingLegacyAttachments(
            try? container.decodeIfPresent([String: UserRatingManager.LegacyAttachmentReceipt].self, forKey: .userRatingLegacyAttachments)
        )
        mediaStateSettings = try container.decodeIfPresent([String: Data].self, forKey: .mediaStateSettings)?
            .filter { !MediaStateSettingRegistry.isLegacyReaderKey($0.key) }

        let decodedServicesSettings = try container.decodeIfPresent(
            [String: Data].self,
            forKey: .servicesSettings
        )
        servicesSettings = Self.servicesSettingsForExperimentalCloudSync(
            decodedServicesSettings
        )
        servicesSettingsWereCaptured = (
            try container.decodeIfPresent(Bool.self, forKey: .servicesSettingsWereCaptured)
                ?? false
        ) && servicesSettings != nil
        sharesServices = try container.decodeIfPresent(Bool.self, forKey: .sharesServices)
        profiles = try container.decodeIfPresent([BackupProfileSnapshot].self, forKey: .profiles)
        activeProfileID = try container.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        skyStreamSharedPayloads = try container.decodeIfPresent(
            [BackupSkyStreamSharedPayload].self,
            forKey: .skyStreamSharedPayloads
        )
        nuvioSharedPayloads = try container.decodeIfPresent(
            [BackupNuvioSharedPayload].self,
            forKey: .nuvioSharedPayloads
        )
        hasCollections = decodedCollections != nil
        hasProgressData = decodedProgress != nil
        hasServices = decodedServices != nil
        hasUserRatings = decodedUserRatings != nil && decodedUserRatingNotes != nil
        allTopLevelSettingsWereCaptured = false
        let decodedSettingKeys = Self.decodedSettingKeyRawValues(in: container)
        if container.contains(.topLevelSettingKeys) {
            let declaredKeys = try? container.decode(
                [String].self,
                forKey: .topLevelSettingKeys
            )
            decodedTopLevelSettingKeys = decodedSettingKeys.intersection(
                Self.sanitizedDeclaredTopLevelSettingKeys(declaredKeys)
            )
        } else {
            // Backward compatibility: legacy backups predate the authority
            // list, so each successfully decoded scalar key authorizes itself.
            decodedTopLevelSettingKeys = decodedSettingKeys
        }
        let decodedOptionalColorSettings: [(String, Data?)] = [
            (CodingKeys.accentColor.rawValue, accentColor),
            (CodingKeys.settingsGradientColor.rawValue, settingsGradientColor),
            (CodingKeys.mpvPlayerSkinCustomPrimaryColor.rawValue, mpvPlayerSkinCustomPrimaryColor),
            (CodingKeys.mpvPlayerSkinCustomSecondaryColor.rawValue, mpvPlayerSkinCustomSecondaryColor),
            (CodingKeys.subtitleForegroundColor.rawValue, subtitleForegroundColor),
            (CodingKeys.subtitleStrokeColor.rawValue, subtitleStrokeColor),
            (CodingKeys.experimentalGradientColorA.rawValue, experimentalGradientColorA),
            (CodingKeys.experimentalGradientColorB.rawValue, experimentalGradientColorB),
            (CodingKeys.experimentalGradientColorC.rawValue, experimentalGradientColorC),
            (CodingKeys.atmosphereSolidColor.rawValue, atmosphereSolidColor),
        ]
        for (key, value) in decodedOptionalColorSettings where value == nil {
            decodedTopLevelSettingKeys.remove(key)
        }
    }

    static func decodeColorData(from container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) throws -> Data? {
        if let data = try? container.decodeIfPresent(Data.self, forKey: key) {
            return data
        }
        if let string = try? container.decodeIfPresent(String.self, forKey: key) {
            return backupColorData(from: string)
        }
        return nil
    }

    static func backupColorData(from value: Any?) -> Data? {
        if let data = value as? Data {
            return data
        }
        guard let string = value as? String else {
            return nil
        }
        if let colorData = archivedColorData(fromHexString: string) {
            return colorData
        }
        return Data(base64Encoded: string)
    }

    private static func archivedColorData(fromHexString rawValue: String) -> Data? {
        let raw = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
            .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
        guard raw.count == 6 || raw.count == 8, raw.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        let scanner = Scanner(string: raw)
        var value: UInt64 = 0
        guard scanner.scanHexInt64(&value) else {
            return nil
        }
        let alpha: CGFloat
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat
        if raw.count == 8 {
            alpha = CGFloat((value >> 24) & 0xFF) / 255.0
            red = CGFloat((value >> 16) & 0xFF) / 255.0
            green = CGFloat((value >> 8) & 0xFF) / 255.0
            blue = CGFloat(value & 0xFF) / 255.0
        } else {
            alpha = 1.0
            red = CGFloat((value >> 16) & 0xFF) / 255.0
            green = CGFloat((value >> 8) & 0xFF) / 255.0
            blue = CGFloat(value & 0xFF) / 255.0
        }
        let color = UIColor(red: red, green: green, blue: blue, alpha: alpha)
        return try? PortableColorArchive.data(for: color, requiringSecureCoding: true)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(createdDate, forKey: .createdDate)
        if !allTopLevelSettingsWereCaptured {
            try container.encode(
                decodedTopLevelSettingKeys.sorted(),
                forKey: .topLevelSettingKeys
            )
        }
        try container.encodeIfPresent(accentColor, forKey: .accentColor)
        try container.encodeIfPresent(settingsGradientColor, forKey: .settingsGradientColor)
        try container.encode(tmdbLanguage, forKey: .tmdbLanguage)
        try container.encode(Self.sanitizedAppearance(selectedAppearance), forKey: .selectedAppearance)
        try container.encode(enableSubtitlesByDefault, forKey: .enableSubtitlesByDefault)
        try container.encode(defaultSubtitleLanguage, forKey: .defaultSubtitleLanguage)
        try container.encode(playerSubtitleAppearanceEnabled, forKey: .playerSubtitleAppearanceEnabled)

        try container.encode(preferredAutoAudioLanguage, forKey: .preferredAutoAudioLanguage)
        try container.encode(preferredAnimeAudioLanguage, forKey: .preferredAnimeAudioLanguage)
        try container.encode(inAppPlayer, forKey: .inAppPlayer)
        try container.encodeIfPresent(
            Self.sanitizedLocalNotificationSubscriptions(localNotificationSubscriptions),
            forKey: .localNotificationSubscriptions
        )
        try container.encodeIfPresent(
            Self.sanitizedLocalNotificationEpisodeReminders(localNotificationEpisodeReminders),
            forKey: .localNotificationEpisodeReminders
        )
        try container.encodeIfPresent(
            Self.sanitizedLocalNotificationEpisodeLeadTime(localNotificationEpisodeLeadTime),
            forKey: .localNotificationEpisodeLeadTime
        )
        try container.encodeIfPresent(
            Self.sanitizedLocalNotificationSeasonLeadTime(localNotificationSeasonLeadTime),
            forKey: .localNotificationSeasonLeadTime
        )
        try container.encodeIfPresent(localNotificationIncludeAnimeSpecials, forKey: .localNotificationIncludeAnimeSpecials)

        try container.encode(Self.sanitizedDefaultPlaybackSpeed(defaultPlaybackSpeed), forKey: .defaultPlaybackSpeed)
        try container.encode(Self.sanitizedHoldSpeedPlayer(holdSpeedPlayer), forKey: .holdSpeedPlayer)
        try container.encode(externalPlayer, forKey: .externalPlayer)
        try container.encode(preferDownloadedMedia, forKey: .preferDownloadedMedia)
        try container.encode(alwaysLandscape, forKey: .alwaysLandscape)
        try container.encode(playerPlaybackLockEnabled, forKey: .playerPlaybackLockEnabled)
        try container.encode(aniSkipEnabled, forKey: .aniSkipEnabled)
        try container.encode(introDBEnabled, forKey: .introDBEnabled)
        try container.encode(introDBAppEnabled, forKey: .introDBAppEnabled)
        try container.encode(aniSkipAutoSkip, forKey: .aniSkipAutoSkip)
        try container.encode(skip85sEnabled, forKey: .skip85sEnabled)
        try container.encode(skip85sAlwaysVisible, forKey: .skip85sAlwaysVisible)
        try container.encode(showNextEpisodeButton, forKey: .showNextEpisodeButton)
        try container.encode(showEpisodeBrowserButton, forKey: .showEpisodeBrowserButton)
        try container.encode(showPlayerServicesButton, forKey: .showPlayerServicesButton)
        try container.encode(showNextEpisodePosterButton, forKey: .showNextEpisodePosterButton)
        try container.encode(Self.sanitizedNextEpisodeThreshold(nextEpisodeThreshold), forKey: .nextEpisodeThreshold)
        try container.encode(nextEpisodeSkipFillerEnabled, forKey: .nextEpisodeSkipFillerEnabled)
        try container.encode(playerBrightnessGestureEnabled, forKey: .playerBrightnessGestureEnabled)
        try container.encode(playerVolumeGestureEnabled, forKey: .playerVolumeGestureEnabled)
        try container.encode(playerTwoFingerTapPlayPauseEnabled, forKey: .playerTwoFingerTapPlayPauseEnabled)
        try container.encode(playerCenterTapPlayPauseEnabled, forKey: .playerCenterTapPlayPauseEnabled)
        try container.encode(playerDoubleTapSeekEnabled, forKey: .playerDoubleTapSeekEnabled)
        try container.encode(Self.sanitizedPlayerDoubleTapSeekSeconds(playerDoubleTapSeekSeconds), forKey: .playerDoubleTapSeekSeconds)
        try container.encode(playerOpenSubtitlesEnabled, forKey: .playerOpenSubtitlesEnabled)
        try container.encode(playerOpenSubtitlesAutoFallbackEnabled, forKey: .playerOpenSubtitlesAutoFallbackEnabled)
        try container.encode(playerPerformanceOverlayEnabled, forKey: .playerPerformanceOverlayEnabled)
        try container.encode(mpvForegroundFPS, forKey: .mpvForegroundFPS)
        try container.encode(mpvRenderBackend, forKey: .mpvRenderBackend)
        try container.encode(mpvMetalQualityProfile, forKey: .mpvMetalQualityProfile)
        try container.encode(mpvUpscalingMode, forKey: .mpvUpscalingMode)
        try container.encode(mpvNeuralUpscaler, forKey: .mpvNeuralUpscaler)
        try container.encode(mpvNeuralUpscalerTV, forKey: .mpvNeuralUpscalerTV)
        try container.encode(Self.sanitizedMPVPlayerSkin(mpvPlayerSkin), forKey: .mpvPlayerSkin)
        try container.encodeIfPresent(mpvPlayerSkinCustomPrimaryColor, forKey: .mpvPlayerSkinCustomPrimaryColor)
        try container.encodeIfPresent(mpvPlayerSkinCustomSecondaryColor, forKey: .mpvPlayerSkinCustomSecondaryColor)
        try container.encode(mpvPlayerSkinAnimationsEnabled, forKey: .mpvPlayerSkinAnimationsEnabled)
        try container.encode(mpvPlayerSkinTintControlsOnly, forKey: .mpvPlayerSkinTintControlsOnly)
        try container.encode(mpvPictureInPictureEnabled, forKey: .mpvPictureInPictureEnabled)
        try container.encode(mpvAppExitPictureInPictureEnabled, forKey: .mpvAppExitPictureInPictureEnabled)
        try container.encode(mpvHDRMode, forKey: .mpvHDRMode)
        try container.encode(mpvSurroundSoundEnabled, forKey: .mpvSurroundSoundEnabled)
        try container.encode(mpvDolbyAtmosEnabled, forKey: .mpvDolbyAtmosEnabled)
        try container.encode(mpvDolbyVisionEnabled, forKey: .mpvDolbyVisionEnabled)
        try container.encode(smartInAppPlayerChoosingEnabled, forKey: .smartInAppPlayerChoosingEnabled)
        try container.encodeIfPresent(experimentalFeaturesEnabled, forKey: .experimentalFeaturesEnabled)
        try container.encodeIfPresent(
            Self.sanitizedExperimentalFeaturesLastChangedAt(experimentalFeaturesLastChangedAt),
            forKey: .experimentalFeaturesLastChangedAt
        )
        try container.encode(experimentalMPVPreloadEnabled, forKey: .experimentalMPVPreloadEnabled)
        try container.encode(experimentalMPVSmoothTransitionEnabled, forKey: .experimentalMPVSmoothTransitionEnabled)
        try container.encode(experimentalMPVPreloadCellularEnabled, forKey: .experimentalMPVPreloadCellularEnabled)
        try container.encode(ExperimentalFeatureState.clampedMPVPreloadWifiLimitMB(experimentalMPVPreloadWifiLimitMB), forKey: .experimentalMPVPreloadWifiLimitMB)
        try container.encode(ExperimentalFeatureState.clampedMPVPreloadCellularLimitMB(experimentalMPVPreloadCellularLimitMB), forKey: .experimentalMPVPreloadCellularLimitMB)
        try container.encode(experimentalMPVShowRemainingTime, forKey: .experimentalMPVShowRemainingTime)
        try container.encode(experimentalMPVPreciseProgress, forKey: .experimentalMPVPreciseProgress)
        try container.encode(experimentalMPVIgnoreSpecialSubtitleStyles, forKey: .experimentalMPVIgnoreSpecialSubtitleStyles)
        try container.encode(experimentalMPVPreloadAutoClear, forKey: .experimentalMPVPreloadAutoClear)

        try container.encodeIfPresent(subtitleForegroundColor, forKey: .subtitleForegroundColor)
        try container.encodeIfPresent(subtitleStrokeColor, forKey: .subtitleStrokeColor)
        try container.encode(Self.sanitizedSubtitleStrokeWidth(subtitleStrokeWidth), forKey: .subtitleStrokeWidth)
        try container.encode(Self.sanitizedSubtitleFontSize(subtitleFontSize), forKey: .subtitleFontSize)
        try container.encode(Self.sanitizedSubtitleVerticalOffset(subtitleVerticalOffset), forKey: .subtitleVerticalOffset)
        try container.encode(subtitlesVisible, forKey: .subtitlesVisible)

        try container.encodeIfPresent(hideSplashScreen, forKey: .hideSplashScreen)
        try container.encode(modeSwitchAnimationEnabled, forKey: .modeSwitchAnimationEnabled)
        try container.encode(seasonMenu, forKey: .seasonMenu)
        try container.encode(horizontalEpisodeList, forKey: .horizontalEpisodeList)
        try container.encode(mediaDetailTitleArtworkEnabled, forKey: .mediaDetailTitleArtworkEnabled)
        try container.encode(mediaDetailAlternatePosterEnabled, forKey: .mediaDetailAlternatePosterEnabled)
        try container.encode(mediaDetailSimilarTitlesEnabled, forKey: .mediaDetailSimilarTitlesEnabled)
        try container.encodeIfPresent(homeAnimatedBackgroundEnabled, forKey: .homeAnimatedBackgroundEnabled)
        try container.encode(Self.sanitizedAmbientBackgroundQuality(homeAnimatedBackgroundQuality), forKey: .homeAnimatedBackgroundQuality)
        try container.encode(Self.sanitizedAmbientBackgroundFrameRate(homeAnimatedBackgroundFrameRate), forKey: .homeAnimatedBackgroundFrameRate)
        try container.encode(appPerformanceOverlayEnabled, forKey: .appPerformanceOverlayEnabled)
        try container.encode(Self.sanitizedExperimentalMediaDesignPreset(experimentalMediaDesignPreset), forKey: .experimentalMediaDesignPreset)
        try container.encode(Self.sanitizedExperimentalHeroBleedLevel(experimentalHeroBleedLevel), forKey: .experimentalHeroBleedLevel)
        try container.encode(Self.sanitizedExperimentalMultiGradientPalette(experimentalMultiGradientPalette), forKey: .experimentalMultiGradientPalette)
        try container.encode(Self.sanitizedExperimentalHeroHeightScale(experimentalHeroHeightScale), forKey: .experimentalHeroHeightScale)
        try container.encode(Self.sanitizedExperimentalHeroBleedStrength(experimentalHeroBleedStrength), forKey: .experimentalHeroBleedStrength)
        try container.encode(Self.sanitizedExperimentalHeroFadeDistanceScale(experimentalHeroFadeDistanceScale), forKey: .experimentalHeroFadeDistanceScale)
        try container.encode(Self.sanitizedExperimentalSectionSpacingScale(experimentalSectionSpacingScale), forKey: .experimentalSectionSpacingScale)
        try container.encode(Self.sanitizedExperimentalCardRadiusScale(experimentalCardRadiusScale), forKey: .experimentalCardRadiusScale)
        try container.encode(Self.sanitizedExperimentalMediaCardScale(experimentalMediaCardScale), forKey: .experimentalMediaCardScale)
        try container.encode(Self.sanitizedExperimentalGlassStrength(experimentalGlassStrength), forKey: .experimentalGlassStrength)
        try container.encode(Self.sanitizedExperimentalGradientBaseDarkness(experimentalGradientBaseDarkness), forKey: .experimentalGradientBaseDarkness)
        try container.encode(Self.sanitizedExperimentalGradientAccentIntensity(experimentalGradientAccentIntensity), forKey: .experimentalGradientAccentIntensity)
        try container.encode(Self.sanitizedExperimentalGradientScrollMotion(experimentalGradientScrollMotion), forKey: .experimentalGradientScrollMotion)
        try container.encode(experimentalGradientUseCustomColors, forKey: .experimentalGradientUseCustomColors)
        try container.encodeIfPresent(experimentalGradientColorA, forKey: .experimentalGradientColorA)
        try container.encodeIfPresent(experimentalGradientColorB, forKey: .experimentalGradientColorB)
        try container.encodeIfPresent(experimentalGradientColorC, forKey: .experimentalGradientColorC)
        try container.encode(Self.sanitizedAtmosphereStyle(atmosphereStyle), forKey: .atmosphereStyle)
        try container.encode(Self.sanitizedAtmosphereSolidColorSource(atmosphereSolidColorSource), forKey: .atmosphereSolidColorSource)
        try container.encodeIfPresent(atmosphereSolidColor, forKey: .atmosphereSolidColor)
        try container.encode(Self.sanitizedMediaDetailElementOrder(mediaDetailElementOrder), forKey: .mediaDetailElementOrder)
        try container.encode(Self.sanitizedMediaDetailHiddenElements(mediaDetailHiddenElements), forKey: .mediaDetailHiddenElements)
        try container.encode(mediaColumnsPortrait, forKey: .mediaColumnsPortrait)
        try container.encode(mediaColumnsLandscape, forKey: .mediaColumnsLandscape)

        try container.encode(autoClearCacheEnabled, forKey: .autoClearCacheEnabled)
        try container.encode(Self.sanitizedAutoClearCacheThresholdMB(autoClearCacheThresholdMB), forKey: .autoClearCacheThresholdMB)
        try container.encode(Self.sanitizedHighQualityThreshold(highQualityThreshold), forKey: .highQualityThreshold)
        try container.encode(backgroundHLSPipelineEnabled, forKey: .backgroundHLSPipelineEnabled)
        try container.encode(autoUpdateServicesEnabled, forKey: .autoUpdateServicesEnabled)
        try container.encode(servicesAutoModeEnabled, forKey: .servicesAutoModeEnabled)
        try container.encode(servicesAutoSelectEpisodesEnabled, forKey: .servicesAutoSelectEpisodesEnabled)
        try container.encode(servicesAutoModeErrorIntelligenceEnabled, forKey: .servicesAutoModeErrorIntelligenceEnabled)
        try container.encode(Self.sanitizedStringList(servicesAutoModeSourceIds), forKey: .servicesAutoModeSourceIds)
        try container.encode(Self.sanitizedStringList(servicesAutoModeSourceOrderIds), forKey: .servicesAutoModeSourceOrderIds)
        try container.encode(AutoModeQualityPreference.sanitizedRawValue(servicesAutoModeQualityPreference), forKey: .servicesAutoModeQualityPreference)
        try container.encode(Self.sanitizedServicesResultMinimumSimilarity(servicesResultMinimumSimilarity), forKey: .servicesResultMinimumSimilarity)
        try container.encode(servicesDropMismatchedResults, forKey: .servicesDropMismatchedResults)
        try container.encode(servicesStremioStyleSheetEnabled, forKey: .servicesStremioStyleSheetEnabled)
        try container.encode(StreamLanguageFilter.sanitizedLanguageList(servicesIncludedStreamLanguages), forKey: .servicesIncludedStreamLanguages)
        try container.encode(StreamLanguageFilter.sanitizedLanguageList(servicesHiddenStreamLanguages), forKey: .servicesHiddenStreamLanguages)
        try container.encode(servicesHideStreamsWithoutLanguageData, forKey: .servicesHideStreamsWithoutLanguageData)
        try container.encode(servicesAssumeOriginalAudio, forKey: .servicesAssumeOriginalAudio)
        try container.encode(servicesTreatDubbedAnimeAsEnglish, forKey: .servicesTreatDubbedAnimeAsEnglish)
        try container.encode(StreamLanguageFilter.sanitizedQualityHeights(servicesHiddenStreamQualities), forKey: .servicesHiddenStreamQualities)
        try container.encode(servicesHideStreamsWithoutDetectedQuality, forKey: .servicesHideStreamsWithoutDetectedQuality)
        if let servicesExtraRulesSourceIds {
            try container.encode(
                StreamLanguageFilter.sanitizedExtraRulesSourceIds(servicesExtraRulesSourceIds),
                forKey: .servicesExtraRulesSourceIds
            )
        }
        try container.encode(githubReleaseAutoCheckEnabled, forKey: .githubReleaseAutoCheckEnabled)
        try container.encode(githubReleaseUpdateAvailable, forKey: .githubReleaseUpdateAvailable)
        try container.encode(githubReleaseLatestVersion, forKey: .githubReleaseLatestVersion)
        try container.encode(githubReleaseURL, forKey: .githubReleaseURL)
        try container.encode(githubReleaseShowAlertPending, forKey: .githubReleaseShowAlertPending)
        try container.encode(githubReleaseLastPromptedVersion, forKey: .githubReleaseLastPromptedVersion)
        try container.encode(filterHorrorContent, forKey: .filterHorrorContent)
        try container.encode(Self.sanitizedSimilarityAlgorithm(selectedSimilarityAlgorithm), forKey: .selectedSimilarityAlgorithm)

        if hasCollections {
            try container.encode(Self.sanitizedCollections(collections), forKey: .collections)
        }
        if hasProgressData {
            try container.encode(Self.sanitizedProgressData(progressData), forKey: .progressData)
        }
        if hasServices {
            try container.encode(services, forKey: .services)
        }
        try container.encodeIfPresent(stremioAddons, forKey: .stremioAddons)
        try container.encodeIfPresent(skyStream, forKey: .skyStream)
        try container.encodeIfPresent(nuvioPlugins, forKey: .nuvioPlugins)
        try container.encode(searchHistory, forKey: .searchHistory)
        try container.encodeIfPresent(mangayomiMediaState, forKey: .mangayomiMediaState)
        let encodedLegacyAttachments = try Self.userRatingLegacyAttachmentsForEncoding(
            userRatingLegacyAttachments, codingPath: container.codingPath + [CodingKeys.userRatingLegacyAttachments]
        )
        if hasUserRatings {
            try container.encode(Self.sanitizedUserRatings(userRatings), forKey: .userRatings)
            try container.encode(Self.sanitizedUserRatingNotes(userRatingNotes), forKey: .userRatingNotes)
            try container.encodeIfPresent(encodedLegacyAttachments, forKey: .userRatingLegacyAttachments)
        }
        try container.encodeIfPresent(
            mediaStateSettings?.filter { !MediaStateSettingRegistry.isLegacyReaderKey($0.key) },
            forKey: .mediaStateSettings
        )
        let safeServicesSettings = Self.servicesSettingsForExperimentalCloudSync(
            servicesSettings
        )
        try container.encodeIfPresent(safeServicesSettings, forKey: .servicesSettings)
        try container.encode(
            servicesSettingsWereCaptured && safeServicesSettings != nil,
            forKey: .servicesSettingsWereCaptured
        )
        try container.encodeIfPresent(sharesServices, forKey: .sharesServices)
        try container.encodeIfPresent(profiles, forKey: .profiles)
        try container.encodeIfPresent(activeProfileID, forKey: .activeProfileID)
        try container.encodeIfPresent(skyStreamSharedPayloads, forKey: .skyStreamSharedPayloads)
        try container.encodeIfPresent(nuvioSharedPayloads, forKey: .nuvioSharedPayloads)
    }

    init(
        version: String = BackupData.currentCloudSchemaVersion,
        createdDate: Date,
        accentColor: Data? = nil,
        settingsGradientColor: Data? = nil,
        tmdbLanguage: String,
        selectedAppearance: String,
        enableSubtitlesByDefault: Bool,
        defaultSubtitleLanguage: String,
        playerSubtitleAppearanceEnabled: Bool,

        preferredAutoAudioLanguage: String,
        preferredAnimeAudioLanguage: String,
        inAppPlayer: String,
        localNotificationSubscriptions: String? = nil,
        localNotificationEpisodeReminders: String? = nil,
        localNotificationEpisodeLeadTime: Int? = nil,
        localNotificationSeasonLeadTime: Int? = nil,
        localNotificationIncludeAnimeSpecials: Bool? = nil,

        defaultPlaybackSpeed: Double = 1.0,
        holdSpeedPlayer: Double = 2.0,
        externalPlayer: String = "none",
        preferDownloadedMedia: Bool = false,
        alwaysLandscape: Bool = false,
        playerPlaybackLockEnabled: Bool = PlayerPlaybackLockSettings.defaultEnabled,
        aniSkipEnabled: Bool = true,
        introDBEnabled: Bool = true,
        introDBAppEnabled: Bool = true,
        aniSkipAutoSkip: Bool = false,
        skip85sEnabled: Bool = false,
        skip85sAlwaysVisible: Bool = false,
        showNextEpisodeButton: Bool = true,
        showEpisodeBrowserButton: Bool = true,
        showPlayerServicesButton: Bool = false,
        showNextEpisodePosterButton: Bool = false,
        nextEpisodeThreshold: Double = 0.90,
        nextEpisodeSkipFillerEnabled: Bool = NextEpisodeFillerSettings.defaultEnabled,
        playerBrightnessGestureEnabled: Bool = false,
        playerVolumeGestureEnabled: Bool = false,
        playerTwoFingerTapPlayPauseEnabled: Bool = true,
        playerCenterTapPlayPauseEnabled: Bool = true,
        playerDoubleTapSeekEnabled: Bool = true,
        playerDoubleTapSeekSeconds: Double = 10.0,
        playerOpenSubtitlesEnabled: Bool = false,
        playerOpenSubtitlesAutoFallbackEnabled: Bool = true,
        playerPerformanceOverlayEnabled: Bool = false,
        mpvForegroundFPS: Int = 30,
        mpvRenderBackend: String = MPVRenderBackend.defaultBackend.rawValue,
        mpvMetalQualityProfile: String = MPVMetalQualityProfile.defaultProfile.rawValue,
        mpvUpscalingMode: String = MPVUpscalingMode.defaultMode.rawValue,
        mpvNeuralUpscaler: String = MPVNeuralUpscaler.defaultUpscaler.rawValue,
        mpvNeuralUpscalerTV: String = MPVNeuralUpscaler.defaultUpscaler.rawValue,
        mpvPlayerSkin: String = MPVPlayerSkin.defaultSkin.rawValue,
        mpvPlayerSkinCustomPrimaryColor: Data? = nil,
        mpvPlayerSkinCustomSecondaryColor: Data? = nil,
        mpvPlayerSkinAnimationsEnabled: Bool = MPVPlayerSkinSettings.defaultAnimationsEnabled,
        mpvPlayerSkinTintControlsOnly: Bool = MPVPlayerSkinSettings.defaultTintControlsOnly,
        mpvPictureInPictureEnabled: Bool = true,
        mpvAppExitPictureInPictureEnabled: Bool = false,
        mpvHDRMode: String = MPVHDRMode.defaultMode.rawValue,
        mpvSurroundSoundEnabled: Bool = true,
        mpvDolbyAtmosEnabled: Bool = true,
        mpvDolbyVisionEnabled: Bool = true,
        smartInAppPlayerChoosingEnabled: Bool = false,
        experimentalFeaturesEnabled: Bool? = nil,
        experimentalFeaturesLastChangedAt: Double? = nil,
        experimentalMPVPreloadEnabled: Bool = true,
        experimentalMPVSmoothTransitionEnabled: Bool = true,
        experimentalMPVPreloadCellularEnabled: Bool = false,
        experimentalMPVPreloadWifiLimitMB: Int = ExperimentalFeatureState.mpvPreloadWifiDefaultLimitMB,
        experimentalMPVPreloadCellularLimitMB: Int = ExperimentalFeatureState.mpvPreloadCellularDefaultLimitMB,
        experimentalMPVShowRemainingTime: Bool = true,
        experimentalMPVPreciseProgress: Bool = true,
        experimentalMPVIgnoreSpecialSubtitleStyles: Bool = false,
        experimentalMPVPreloadAutoClear: Bool = true,

        subtitleForegroundColor: Data? = nil,
        subtitleStrokeColor: Data? = nil,
        subtitleStrokeWidth: Double = 1.0,
        subtitleFontSize: Double = 30.0,
        subtitleVerticalOffset: Double = -6.0,
        subtitlesVisible: Bool = false,

        hideSplashScreen: Bool? = nil,
        modeSwitchAnimationEnabled: Bool = ModeSwitchAnimationSettings.defaultEnabled,
        seasonMenu: Bool = false,
        horizontalEpisodeList: Bool = false,
        mediaDetailTitleArtworkEnabled: Bool = MediaDetailTitleArtworkSettings.defaultEnabled,
        mediaDetailAlternatePosterEnabled: Bool = MediaDetailAlternatePosterSettings.defaultEnabled,
        mediaDetailSimilarTitlesEnabled: Bool = MediaDetailSimilarTitlesSettings.defaultEnabled,
        homeAnimatedBackgroundEnabled: Bool? = nil,
        homeAnimatedBackgroundQuality: String = AmbientBackgroundQuality.defaultValue.rawValue,
        homeAnimatedBackgroundFrameRate: String = AmbientBackgroundFrameRate.defaultValue.rawValue,
        appPerformanceOverlayEnabled: Bool = AppPerformanceOverlaySettings.defaultEnabled,
        experimentalMediaDesignPreset: String = ExperimentalMediaDesignPreset.defaultValue.rawValue,
        experimentalHeroBleedLevel: String = ExperimentalHeroBleedLevel.defaultValue.rawValue,
        experimentalMultiGradientPalette: String = ExperimentalMultiGradientPalette.defaultValue.rawValue,
        experimentalHeroHeightScale: Double = ExperimentalVisualTuning.defaultHeroHeightScale,
        experimentalHeroBleedStrength: Double = ExperimentalVisualTuning.defaultHeroBleedStrength,
        experimentalHeroFadeDistanceScale: Double = ExperimentalVisualTuning.defaultHeroFadeDistanceScale,
        experimentalSectionSpacingScale: Double = ExperimentalVisualTuning.defaultSectionSpacingScale,
        experimentalCardRadiusScale: Double = ExperimentalVisualTuning.defaultCardRadiusScale,
        experimentalMediaCardScale: Double = ExperimentalVisualTuning.defaultMediaCardScale,
        experimentalGlassStrength: Double = ExperimentalVisualTuning.defaultGlassStrength,
        experimentalGradientBaseDarkness: Double = ExperimentalVisualTuning.defaultGradientBaseDarkness,
        experimentalGradientAccentIntensity: Double = ExperimentalVisualTuning.defaultGradientAccentIntensity,
        experimentalGradientScrollMotion: Double = ExperimentalVisualTuning.defaultGradientScrollMotion,
        experimentalGradientUseCustomColors: Bool = false,
        experimentalGradientColorA: Data? = nil,
        experimentalGradientColorB: Data? = nil,
        experimentalGradientColorC: Data? = nil,
        atmosphereStyle: String = AtmosphereStyle.gradient.rawValue,
        atmosphereSolidColorSource: String = AtmosphereSolidColorSource.dominant.rawValue,
        atmosphereSolidColor: Data? = nil,
        mediaDetailElementOrder: String = MediaDetailElement.defaultOrderRawValue,
        mediaDetailHiddenElements: String = "",
        mediaColumnsPortrait: Int = 3,
        mediaColumnsLandscape: Int = 5,

        autoClearCacheEnabled: Bool = false,
        autoClearCacheThresholdMB: Double = 500,
        highQualityThreshold: Double = 0.9,
        backgroundHLSPipelineEnabled: Bool = false,
        autoUpdateServicesEnabled: Bool = true,
        servicesAutoModeEnabled: Bool = AutoModeSettings.defaultEnabled,
        servicesAutoSelectEpisodesEnabled: Bool = false,
        servicesAutoModeErrorIntelligenceEnabled: Bool = AutoModeErrorIntelligenceSettings.defaultEnabled,
        servicesAutoModeSourceIds: [String] = [],
        servicesAutoModeSourceOrderIds: [String] = [],
        servicesAutoModeQualityPreference: String = AutoModeQualityPreference.defaultPreference.rawValue,
        servicesResultMinimumSimilarity: Double = ServicesResultRankingSettings.defaultMinimumSimilarity,
        servicesDropMismatchedResults: Bool = ServicesResultRankingSettings.defaultDropMismatchedResults,
        servicesStremioStyleSheetEnabled: Bool = ServicesSheetPresentationSettings.defaultStremioStyleEnabled,
        servicesIncludedStreamLanguages: [String] = [],
        servicesHiddenStreamLanguages: [String] = [],
        servicesHideStreamsWithoutLanguageData: Bool = false,
        servicesAssumeOriginalAudio: Bool = false,
        servicesTreatDubbedAnimeAsEnglish: Bool = false,
        servicesHiddenStreamQualities: [Int] = [],
        servicesHideStreamsWithoutDetectedQuality: Bool = false,
        servicesExtraRulesSourceIds: [String]? = nil,
        githubReleaseAutoCheckEnabled: Bool = true,
        githubReleaseUpdateAvailable: Bool = false,
        githubReleaseLatestVersion: String = "",
        githubReleaseURL: String = "",
        githubReleaseShowAlertPending: Bool = false,
        githubReleaseLastPromptedVersion: String = "",
        filterHorrorContent: Bool = false,
        selectedSimilarityAlgorithm: String = SimilarityAlgorithm.hybrid.rawValue,

        collections: [BackupCollection] = [],
        progressData: ProgressData = ProgressData(),
        services: [BackupService] = [],
        stremioAddons: [BackupStremioAddon]? = nil,
        skyStream: SkyStreamBackupSnapshot? = nil,
        nuvioPlugins: NuvioStoredPluginsState? = nil,
        searchHistory: BackupSearchHistory = BackupSearchHistory(),
        userRatings: [String: Double] = [:],
        userRatingNotes: [String: String] = [:],
        userRatingLegacyAttachments: [String: UserRatingManager.LegacyAttachmentReceipt]? = nil,
        mediaStateSettings: [String: Data]? = nil,
        collectionsPresent: Bool = true,
        progressDataPresent: Bool = true,
        servicesPresent: Bool = true,
        userRatingsPresent: Bool = true
    ) {
        self.version = version
        self.createdDate = createdDate
        self.accentColor = accentColor
        self.settingsGradientColor = settingsGradientColor
        self.tmdbLanguage = tmdbLanguage
        self.selectedAppearance = Self.sanitizedAppearance(selectedAppearance)
        self.enableSubtitlesByDefault = enableSubtitlesByDefault
        self.defaultSubtitleLanguage = defaultSubtitleLanguage
        self.playerSubtitleAppearanceEnabled = playerSubtitleAppearanceEnabled

        self.preferredAutoAudioLanguage = preferredAutoAudioLanguage
        self.preferredAnimeAudioLanguage = preferredAnimeAudioLanguage
        self.inAppPlayer = Settings.normalizedInAppPlayer(inAppPlayer)
        self.localNotificationSubscriptions = Self.sanitizedLocalNotificationSubscriptions(
            localNotificationSubscriptions
        )
        self.localNotificationEpisodeReminders = Self.sanitizedLocalNotificationEpisodeReminders(
            localNotificationEpisodeReminders
        )
        self.localNotificationEpisodeLeadTime = Self.sanitizedLocalNotificationEpisodeLeadTime(
            localNotificationEpisodeLeadTime
        )
        self.localNotificationSeasonLeadTime = Self.sanitizedLocalNotificationSeasonLeadTime(
            localNotificationSeasonLeadTime
        )
        self.localNotificationIncludeAnimeSpecials = localNotificationIncludeAnimeSpecials

        self.defaultPlaybackSpeed = Self.sanitizedDefaultPlaybackSpeed(defaultPlaybackSpeed)
        self.holdSpeedPlayer = Self.sanitizedHoldSpeedPlayer(holdSpeedPlayer)
        self.externalPlayer = externalPlayer
        self.preferDownloadedMedia = preferDownloadedMedia
        self.alwaysLandscape = alwaysLandscape
        self.playerPlaybackLockEnabled = playerPlaybackLockEnabled
        self.aniSkipEnabled = aniSkipEnabled
        self.introDBEnabled = introDBEnabled
        self.introDBAppEnabled = introDBAppEnabled
        self.aniSkipAutoSkip = aniSkipAutoSkip
        self.skip85sEnabled = skip85sEnabled
        self.skip85sAlwaysVisible = skip85sAlwaysVisible
        self.showNextEpisodeButton = showNextEpisodeButton
        self.showEpisodeBrowserButton = showEpisodeBrowserButton
        self.showPlayerServicesButton = showPlayerServicesButton
        self.showNextEpisodePosterButton = showNextEpisodePosterButton
        self.nextEpisodeThreshold = Self.sanitizedNextEpisodeThreshold(nextEpisodeThreshold)
        self.nextEpisodeSkipFillerEnabled = nextEpisodeSkipFillerEnabled
        self.playerBrightnessGestureEnabled = playerBrightnessGestureEnabled
        self.playerVolumeGestureEnabled = playerVolumeGestureEnabled
        self.playerTwoFingerTapPlayPauseEnabled = playerTwoFingerTapPlayPauseEnabled
        self.playerCenterTapPlayPauseEnabled = playerCenterTapPlayPauseEnabled
        self.playerDoubleTapSeekEnabled = playerDoubleTapSeekEnabled
        self.playerDoubleTapSeekSeconds = Self.sanitizedPlayerDoubleTapSeekSeconds(playerDoubleTapSeekSeconds)
        self.playerOpenSubtitlesEnabled = playerOpenSubtitlesEnabled
        self.playerOpenSubtitlesAutoFallbackEnabled = playerOpenSubtitlesAutoFallbackEnabled
        self.playerPerformanceOverlayEnabled = playerPerformanceOverlayEnabled
        self.mpvForegroundFPS = Self.sanitizedMPVForegroundFPS(mpvForegroundFPS)
        self.mpvRenderBackend = Self.sanitizedMPVRenderBackend(mpvRenderBackend)
        self.mpvMetalQualityProfile = Self.sanitizedMPVMetalQualityProfile(mpvMetalQualityProfile)
        self.mpvUpscalingMode = Self.sanitizedMPVUpscalingMode(mpvUpscalingMode)
        self.mpvNeuralUpscaler = Self.sanitizedMPVNeuralUpscaler(mpvNeuralUpscaler)
        self.mpvNeuralUpscalerTV = Self.sanitizedMPVNeuralUpscaler(mpvNeuralUpscalerTV)
        self.mpvPlayerSkin = Self.sanitizedMPVPlayerSkin(mpvPlayerSkin)
        self.mpvPlayerSkinCustomPrimaryColor = mpvPlayerSkinCustomPrimaryColor
        self.mpvPlayerSkinCustomSecondaryColor = mpvPlayerSkinCustomSecondaryColor
        self.mpvPlayerSkinAnimationsEnabled = mpvPlayerSkinAnimationsEnabled
        self.mpvPlayerSkinTintControlsOnly = mpvPlayerSkinTintControlsOnly
        self.mpvPictureInPictureEnabled = mpvPictureInPictureEnabled
        self.mpvAppExitPictureInPictureEnabled = mpvAppExitPictureInPictureEnabled
        self.mpvHDRMode = MPVHDRMode(rawValue: mpvHDRMode)?.rawValue ?? MPVHDRMode.defaultMode.rawValue
        self.mpvSurroundSoundEnabled = mpvSurroundSoundEnabled
        self.mpvDolbyAtmosEnabled = mpvDolbyAtmosEnabled
        self.mpvDolbyVisionEnabled = mpvDolbyVisionEnabled
        self.smartInAppPlayerChoosingEnabled = smartInAppPlayerChoosingEnabled
        self.experimentalFeaturesEnabled = experimentalFeaturesEnabled
        self.experimentalFeaturesLastChangedAt = Self.sanitizedExperimentalFeaturesLastChangedAt(
            experimentalFeaturesLastChangedAt
        )
        self.experimentalMPVPreloadEnabled = experimentalMPVPreloadEnabled
        self.experimentalMPVSmoothTransitionEnabled = experimentalMPVSmoothTransitionEnabled
        self.experimentalMPVPreloadCellularEnabled = experimentalMPVPreloadCellularEnabled
        self.experimentalMPVPreloadWifiLimitMB = ExperimentalFeatureState.clampedMPVPreloadWifiLimitMB(experimentalMPVPreloadWifiLimitMB)
        self.experimentalMPVPreloadCellularLimitMB = ExperimentalFeatureState.clampedMPVPreloadCellularLimitMB(experimentalMPVPreloadCellularLimitMB)
        self.experimentalMPVShowRemainingTime = experimentalMPVShowRemainingTime
        self.experimentalMPVPreciseProgress = experimentalMPVPreciseProgress
        self.experimentalMPVIgnoreSpecialSubtitleStyles = experimentalMPVIgnoreSpecialSubtitleStyles
        self.experimentalMPVPreloadAutoClear = experimentalMPVPreloadAutoClear

        self.subtitleForegroundColor = subtitleForegroundColor
        self.subtitleStrokeColor = subtitleStrokeColor
        self.subtitleStrokeWidth = Self.sanitizedSubtitleStrokeWidth(subtitleStrokeWidth)
        self.subtitleFontSize = Self.sanitizedSubtitleFontSize(subtitleFontSize)
        self.subtitleVerticalOffset = Self.sanitizedSubtitleVerticalOffset(subtitleVerticalOffset)
        self.subtitlesVisible = subtitlesVisible

        self.hideSplashScreen = hideSplashScreen
        self.modeSwitchAnimationEnabled = modeSwitchAnimationEnabled
        self.seasonMenu = seasonMenu
        self.horizontalEpisodeList = horizontalEpisodeList
        self.mediaDetailTitleArtworkEnabled = mediaDetailTitleArtworkEnabled
        self.mediaDetailAlternatePosterEnabled = mediaDetailAlternatePosterEnabled
        self.mediaDetailSimilarTitlesEnabled = mediaDetailSimilarTitlesEnabled
        self.homeAnimatedBackgroundEnabled = homeAnimatedBackgroundEnabled
        self.homeAnimatedBackgroundQuality = Self.sanitizedAmbientBackgroundQuality(homeAnimatedBackgroundQuality)
        self.homeAnimatedBackgroundFrameRate = Self.sanitizedAmbientBackgroundFrameRate(homeAnimatedBackgroundFrameRate)
        self.appPerformanceOverlayEnabled = appPerformanceOverlayEnabled
        self.experimentalMediaDesignPreset = Self.sanitizedExperimentalMediaDesignPreset(experimentalMediaDesignPreset)
        self.experimentalHeroBleedLevel = Self.sanitizedExperimentalHeroBleedLevel(experimentalHeroBleedLevel)
        self.experimentalMultiGradientPalette = Self.sanitizedExperimentalMultiGradientPalette(experimentalMultiGradientPalette)
        self.experimentalHeroHeightScale = Self.sanitizedExperimentalHeroHeightScale(experimentalHeroHeightScale)
        self.experimentalHeroBleedStrength = Self.sanitizedExperimentalHeroBleedStrength(experimentalHeroBleedStrength)
        self.experimentalHeroFadeDistanceScale = Self.sanitizedExperimentalHeroFadeDistanceScale(experimentalHeroFadeDistanceScale)
        self.experimentalSectionSpacingScale = Self.sanitizedExperimentalSectionSpacingScale(experimentalSectionSpacingScale)
        self.experimentalCardRadiusScale = Self.sanitizedExperimentalCardRadiusScale(experimentalCardRadiusScale)
        self.experimentalMediaCardScale = Self.sanitizedExperimentalMediaCardScale(experimentalMediaCardScale)
        self.experimentalGlassStrength = Self.sanitizedExperimentalGlassStrength(experimentalGlassStrength)
        self.experimentalGradientBaseDarkness = Self.sanitizedExperimentalGradientBaseDarkness(experimentalGradientBaseDarkness)
        self.experimentalGradientAccentIntensity = Self.sanitizedExperimentalGradientAccentIntensity(experimentalGradientAccentIntensity)
        self.experimentalGradientScrollMotion = Self.sanitizedExperimentalGradientScrollMotion(experimentalGradientScrollMotion)
        self.experimentalGradientUseCustomColors = experimentalGradientUseCustomColors
        self.experimentalGradientColorA = experimentalGradientColorA
        self.experimentalGradientColorB = experimentalGradientColorB
        self.experimentalGradientColorC = experimentalGradientColorC
        self.atmosphereStyle = Self.sanitizedAtmosphereStyle(atmosphereStyle)
        self.atmosphereSolidColorSource = Self.sanitizedAtmosphereSolidColorSource(atmosphereSolidColorSource)
        self.atmosphereSolidColor = atmosphereSolidColor
        self.mediaDetailElementOrder = Self.sanitizedMediaDetailElementOrder(mediaDetailElementOrder)
        self.mediaDetailHiddenElements = Self.sanitizedMediaDetailHiddenElements(mediaDetailHiddenElements)
        self.mediaColumnsPortrait = mediaColumnsPortrait
        self.mediaColumnsLandscape = mediaColumnsLandscape

        self.autoClearCacheEnabled = autoClearCacheEnabled
        self.autoClearCacheThresholdMB = Self.sanitizedAutoClearCacheThresholdMB(autoClearCacheThresholdMB)
        self.highQualityThreshold = Self.sanitizedHighQualityThreshold(highQualityThreshold)
        self.backgroundHLSPipelineEnabled = backgroundHLSPipelineEnabled
        self.autoUpdateServicesEnabled = autoUpdateServicesEnabled
        self.servicesAutoModeEnabled = servicesAutoModeEnabled
        self.servicesAutoSelectEpisodesEnabled = servicesAutoSelectEpisodesEnabled
        self.servicesAutoModeErrorIntelligenceEnabled = servicesAutoModeErrorIntelligenceEnabled
        self.servicesAutoModeSourceIds = Self.sanitizedStringList(servicesAutoModeSourceIds)
        self.servicesAutoModeSourceOrderIds = Self.sanitizedStringList(servicesAutoModeSourceOrderIds)
        self.servicesAutoModeQualityPreference = AutoModeQualityPreference.sanitizedRawValue(servicesAutoModeQualityPreference)
        self.servicesResultMinimumSimilarity = Self.sanitizedServicesResultMinimumSimilarity(servicesResultMinimumSimilarity)
        self.servicesDropMismatchedResults = servicesDropMismatchedResults
        self.servicesStremioStyleSheetEnabled = servicesStremioStyleSheetEnabled
        self.servicesIncludedStreamLanguages = StreamLanguageFilter.sanitizedLanguageList(servicesIncludedStreamLanguages)
        self.servicesHiddenStreamLanguages = StreamLanguageFilter.sanitizedLanguageList(servicesHiddenStreamLanguages)
        self.servicesHideStreamsWithoutLanguageData = servicesHideStreamsWithoutLanguageData
        self.servicesAssumeOriginalAudio = servicesAssumeOriginalAudio
        self.servicesTreatDubbedAnimeAsEnglish = servicesTreatDubbedAnimeAsEnglish
        self.servicesHiddenStreamQualities = StreamLanguageFilter.sanitizedQualityHeights(servicesHiddenStreamQualities)
        self.servicesHideStreamsWithoutDetectedQuality = servicesHideStreamsWithoutDetectedQuality
        self.servicesExtraRulesSourceIds = servicesExtraRulesSourceIds.map(StreamLanguageFilter.sanitizedExtraRulesSourceIds)
        self.githubReleaseAutoCheckEnabled = githubReleaseAutoCheckEnabled
        self.githubReleaseUpdateAvailable = githubReleaseUpdateAvailable
        self.githubReleaseLatestVersion = githubReleaseLatestVersion
        self.githubReleaseURL = githubReleaseURL
        self.githubReleaseShowAlertPending = githubReleaseShowAlertPending
        self.githubReleaseLastPromptedVersion = githubReleaseLastPromptedVersion
        self.filterHorrorContent = filterHorrorContent
        self.selectedSimilarityAlgorithm = Self.sanitizedSimilarityAlgorithm(selectedSimilarityAlgorithm)

        self.collections = Self.sanitizedCollections(collections)
        self.progressData = Self.sanitizedProgressData(progressData)
        self.services = services
        self.stremioAddons = stremioAddons
        self.skyStream = skyStream
        self.nuvioPlugins = nuvioPlugins
        self.searchHistory = searchHistory
        self.userRatings = Self.sanitizedUserRatings(userRatings)
        self.userRatingNotes = Self.sanitizedUserRatingNotes(userRatingNotes)
        self.userRatingLegacyAttachments = Self.sanitizedUserRatingLegacyAttachments(userRatingLegacyAttachments, trustedLocal: true)
        self.mediaStateSettings = mediaStateSettings
        self.hasCollections = collectionsPresent
        self.hasProgressData = progressDataPresent
        self.hasServices = servicesPresent
        self.hasUserRatings = userRatingsPresent
    }

    private static func decodeUserRatingsIfPresent(
        from container: KeyedDecodingContainer<CodingKeys>
    ) -> [String: Double]? {
        if let ratings = try? container.decodeIfPresent([String: Double].self, forKey: .userRatings) {
            return sanitizedUserRatings(ratings)
        }

        if let ratings = try? container.decodeIfPresent([String: Int].self, forKey: .userRatings) {
            return sanitizedUserRatings(ratings.mapValues(Double.init))
        }

        return nil
    }

    static func canonicalPositiveTMDBIdentifier(_ rawValue: String) -> String? {
        guard let value = Int(rawValue),
              ProgressPersistencePolicy.validPositiveIdentifier(value),
              rawValue == String(value) else {
            return nil
        }
        return rawValue
    }

    static func sanitizedCollections(_ collections: [BackupCollection]) -> [BackupCollection] {
        collections.map(\.sanitizedForPersistence)
    }


    static func sanitizedUserRatings(_ ratings: [String: Double]) -> [String: Double] {
        Dictionary(ratings.sorted { $0.key < $1.key }.compactMap { key, value -> (String, Double)? in
            guard let identity = UserRatingManager.identity(for: key) else { return nil }
            guard identity.isMovie != nil || canonicalPositiveTMDBIdentifier(key) != nil else { return nil }
            let identifier = UserRatingManager.storageKey(tmdbID: identity.tmdbID, isMovie: identity.isMovie, seasonNumber: identity.seasonNumber, aniListID: identity.aniListID, malID: identity.malID)
            let finiteValue = value.isFinite ? value : 0.5
            let halfStepValue = (finiteValue * 2).rounded() / 2
            return (identifier, max(0.5, min(10, halfStepValue)))
        }, uniquingKeysWith: { _, incoming in incoming })
    }

    static func sanitizedUserRatingNotes(_ notes: [String: String]) -> [String: String] {
        Dictionary(notes.sorted { $0.key < $1.key }.compactMap { key, value -> (String, String)? in
            guard let identity = UserRatingManager.identity(for: key) else { return nil }
            guard identity.isMovie != nil || canonicalPositiveTMDBIdentifier(key) != nil else { return nil }
            let identifier = UserRatingManager.storageKey(tmdbID: identity.tmdbID, isMovie: identity.isMovie, seasonNumber: identity.seasonNumber, aniListID: identity.aniListID, malID: identity.malID)
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return (identifier, trimmed)
        }, uniquingKeysWith: { _, incoming in incoming })
    }

    static func sanitizedUserRatingLegacyAttachments(
        _ receipts: [String: UserRatingManager.LegacyAttachmentReceipt]?,
        trustedLocal: Bool = false
    ) -> [String: UserRatingManager.LegacyAttachmentReceipt]? {
        guard let receipts else { return nil }
        let sanitized = UserRatingManager.sanitizedLegacyAttachments(receipts, trustedLocal: trustedLocal)
        return sanitized == receipts ? sanitized : nil
    }

    static func userRatingLegacyAttachmentsForEncoding(
        _ receipts: [String: UserRatingManager.LegacyAttachmentReceipt]?,
        codingPath: [CodingKey]
    ) throws -> [String: UserRatingManager.LegacyAttachmentReceipt]? {
        guard let receipts else { return nil }
        guard let sanitized = sanitizedUserRatingLegacyAttachments(receipts) else {
            throw EncodingError.invalidValue(receipts, .init(
                codingPath: codingPath,
                debugDescription: "Legacy review attachment metadata could not be validated for export"
            ))
        }
        return sanitized
    }

    static func sanitizedProgressData(
        _ source: ProgressData,
        preservingDeviceLocalReferences: Bool = false
    ) -> ProgressData {
        ProgressPersistencePolicy.sanitized(
            source,
            preservingDeviceLocalReferences: preservingDeviceLocalReferences
        )
    }

    private static func isPlausibleProgressClock(_ value: Date, now: Date) -> Bool {
        let seconds = value.timeIntervalSince1970
        return seconds.isFinite
            && seconds >= 0
            && seconds <= now.timeIntervalSince1970
                + MediaStateEnvelopeValidator.maximumFutureClockSkew
    }

    private static func sanitizedProgressTimes(
        currentTime: Double,
        totalDuration: Double
    ) -> (currentTime: Double, totalDuration: Double)? {
        guard currentTime.isFinite,
              totalDuration.isFinite,
              currentTime >= 0,
              totalDuration >= 0 else {
            return nil
        }
        guard totalDuration > 0 else {
            return currentTime == 0 ? (0, 0) : nil
        }
        return (currentTime, max(totalDuration, currentTime))
    }

    private static func progressEntry<Entry: Encodable>(
        _ candidate: Entry,
        isPreferredOver existing: Entry
    ) -> Bool {
        let candidateDate: Date
        let existingDate: Date
        if let candidate = candidate as? MovieProgressEntry,
           let existing = existing as? MovieProgressEntry {
            candidateDate = candidate.lastUpdated
            existingDate = existing.lastUpdated
        } else if let candidate = candidate as? EpisodeProgressEntry,
                  let existing = existing as? EpisodeProgressEntry {
            candidateDate = candidate.lastUpdated
            existingDate = existing.lastUpdated
        } else {
            return false
        }
        if candidateDate != existingDate { return candidateDate > existingDate }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let candidateData = try? encoder.encode(candidate),
              let existingData = try? encoder.encode(existing) else {
            return false
        }
        return existingData.lexicographicallyPrecedes(candidateData)
    }

    static func sanitizedMPVForegroundFPS(_ value: Int) -> Int {
        value == 60 ? 60 : 30
    }

    static func sanitizedMPVRenderBackend(_: String?) -> String {
        MPVRenderBackend.defaultBackend.rawValue
    }

    static func sanitizedMPVMetalQualityProfile(_ value: String?) -> String {
        guard let value,
              let profile = MPVMetalQualityProfile(rawValue: value) else {
            return MPVMetalQualityProfile.defaultProfile.rawValue
        }
        return profile.rawValue
    }

    static func sanitizedMPVUpscalingMode(_ value: String?) -> String {
        guard let value,
              let mode = MPVUpscalingMode(rawValue: value) else {
            return MPVUpscalingMode.defaultMode.rawValue
        }
        return mode.rawValue
    }

    static func sanitizedMPVNeuralUpscaler(_ value: String?) -> String {
        guard let value,
              let upscaler = MPVNeuralUpscaler(rawValue: value) else {
            return MPVNeuralUpscaler.defaultUpscaler.rawValue
        }
        return upscaler.rawValue
    }

    static func sanitizedMPVPlayerSkin(_ value: String?) -> String {
        if value == "cypberpunk" { return MPVPlayerSkin.cyberpunk.rawValue }
        return MPVPlayerSkin(rawValue: value ?? "")?.rawValue ?? MPVPlayerSkin.defaultSkin.rawValue
    }

    static func sanitizedMediaDetailElementOrder(_ value: String?) -> String {
        MediaDetailElement.rawValue(for: MediaDetailElement.orderedElements(from: value))
    }

    static func sanitizedMediaDetailHiddenElements(_ value: String?) -> String {
        MediaDetailElement.rawValue(for: MediaDetailElement.hiddenElements(from: value, legacyShowCastSection: true))
    }

    /// Backup data crosses JSON, property-list, and legacy dictionary
    /// boundaries. Keep every persisted floating-point setting finite before
    /// it can poison an entire JSONEncoder operation, and constrain it to the
    /// same range the live settings UI accepts.
    static func sanitizedFiniteNumericSetting(
        _ value: Double?,
        defaultValue: Double,
        range: ClosedRange<Double>,
        defaultsWhenNonPositive: Bool = false
    ) -> Double {
        guard let value,
              value.isFinite,
              !defaultsWhenNonPositive || value > 0 else {
            return defaultValue
        }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    static func sanitizedDefaultPlaybackSpeed(_ value: Double?) -> Double {
        sanitizedFiniteNumericSetting(
            value,
            defaultValue: 1,
            range: 0.25...3,
            defaultsWhenNonPositive: true
        )
    }

    static func sanitizedHoldSpeedPlayer(_ value: Double?) -> Double {
        sanitizedFiniteNumericSetting(
            value,
            defaultValue: 2,
            range: 0.1...3,
            defaultsWhenNonPositive: true
        )
    }

    static func sanitizedNextEpisodeThreshold(_ value: Double?) -> Double {
        sanitizedFiniteNumericSetting(
            value,
            defaultValue: 0.9,
            range: 0.5...0.99,
            defaultsWhenNonPositive: true
        )
    }

    static func sanitizedPlayerDoubleTapSeekSeconds(_ value: Double?) -> Double {
        sanitizedFiniteNumericSetting(
            value,
            defaultValue: 10,
            range: 5...60,
            defaultsWhenNonPositive: true
        )
    }

    static func sanitizedExperimentalFeaturesLastChangedAt(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return min(value, Date.distantFuture.timeIntervalSince1970)
    }

    static func sanitizedSubtitleStrokeWidth(_ value: Double?) -> Double {
        sanitizedFiniteNumericSetting(value, defaultValue: 1, range: 0...10)
    }

    static func sanitizedSubtitleFontSize(_ value: Double?) -> Double {
        sanitizedFiniteNumericSetting(
            value,
            defaultValue: 30,
            range: 8...96,
            defaultsWhenNonPositive: true
        )
    }

    static func sanitizedSubtitleVerticalOffset(_ value: Double?) -> Double {
        sanitizedFiniteNumericSetting(value, defaultValue: -6, range: -24...24)
    }

    static func sanitizedAutoClearCacheThresholdMB(_ value: Double?) -> Double {
        sanitizedFiniteNumericSetting(
            value,
            defaultValue: 500,
            range: 100...5_000,
            defaultsWhenNonPositive: true
        )
    }

    static func sanitizedHighQualityThreshold(_ value: Double?) -> Double {
        sanitizedFiniteNumericSetting(value, defaultValue: 0.9, range: 0...1)
    }

    private static let maximumLocalNotificationJSONBytes = 262_144
    private static let maximumLocalNotificationSubscriptions = 256
    private static let maximumLocalNotificationReminders = 512
    private static let maximumLocalNotificationNestedValues = 512
    private static let maximumLocalNotificationStringLength = 512
    private static let maximumLocalNotificationTitleLength = 1_024
    private static let maximumLocalNotificationFutureInterval: TimeInterval = 10 * 366 * 24 * 60 * 60

    static func sanitizedLocalNotificationSubscriptions(_ value: String?) -> String? {
        guard let data = boundedLocalNotificationJSONData(value),
              let decoded = try? JSONDecoder().decode(
                [LocalMediaNotificationSubscription].self,
                from: data
              ) else {
            return nil
        }

        let maximumDate = Date().addingTimeInterval(maximumLocalNotificationFutureInterval)
        var seenIDs = Set<String>()
        let sanitized = decoded.compactMap { subscription -> LocalMediaNotificationSubscription? in
            guard seenIDs.count < maximumLocalNotificationSubscriptions,
                  let id = boundedLocalNotificationString(subscription.id),
                  seenIDs.insert(id).inserted,
                  subscription.tmdbID > 0,
                  subscription.tmdbID <= Int(Int32.max),
                  let title = boundedLocalNotificationString(
                    subscription.title,
                    maximumLength: maximumLocalNotificationTitleLength
                  ) else {
                return nil
            }

            let aliases = boundedLocalNotificationStrings(
                subscription.titleAliases + [title],
                maximumCount: 32,
                maximumLength: maximumLocalNotificationTitleLength
            )
            let animeMediaIDs = boundedPositiveLocalNotificationIDs(subscription.animeMediaIDs)
            let animeSpecialMediaIDs = boundedPositiveLocalNotificationIDs(
                subscription.animeSpecialMediaIDs
            ).subtracting(animeMediaIDs)
            let knownWesternSeasonIDs = boundedPositiveLocalNotificationIDs(
                subscription.knownWesternSeasonIDs
            )
            let mutedEpisodeKeys = Set(
                boundedLocalNotificationStrings(
                    Array(subscription.mutedEpisodeKeys),
                    maximumCount: maximumLocalNotificationNestedValues
                )
            )
            var mutedEpisodeExpirations: [String: Date] = [:]
            for (rawKey, expiration) in subscription.mutedEpisodeExpirations
                .sorted(by: { $0.key < $1.key }) {
                guard mutedEpisodeExpirations.count < maximumLocalNotificationNestedValues,
                      let key = boundedLocalNotificationString(rawKey),
                      mutedEpisodeKeys.contains(key),
                      let date = boundedLocalNotificationDate(
                        expiration,
                        maximumDate: maximumDate
                      ) else {
                    continue
                }
                mutedEpisodeExpirations[key] = date
            }

            let seasonPremieres = subscription.seasonPremieres
                .prefix(128)
                .compactMap { premiere -> LocalSeasonPremiere? in
                    guard let premiereID = boundedLocalNotificationString(premiere.id),
                          let premiereTitle = boundedLocalNotificationString(
                            premiere.title,
                            maximumLength: maximumLocalNotificationTitleLength
                          ),
                          let seasonLabel = boundedLocalNotificationString(premiere.seasonLabel) else {
                        return nil
                    }
                    let seasonNumber = premiere.seasonNumber.flatMap {
                        (0...10_000).contains($0) ? $0 : nil
                    }
                    let sourceMediaID = premiere.sourceMediaID.flatMap {
                        $0 > 0 && $0 <= Int(Int32.max) ? $0 : nil
                    }
                    return LocalSeasonPremiere(
                        id: premiereID,
                        title: premiereTitle,
                        seasonLabel: seasonLabel,
                        premiereDate: premiere.premiereDate.flatMap {
                            boundedLocalNotificationDate($0, maximumDate: maximumDate)
                        },
                        hasExactTime: premiere.hasExactTime,
                        seasonNumber: seasonNumber,
                        sourceMediaID: sourceMediaID
                    )
                }

            return LocalMediaNotificationSubscription(
                id: id,
                source: subscription.source,
                tmdbID: subscription.tmdbID,
                title: title,
                titleAliases: aliases.isEmpty ? [title] : aliases,
                animeMediaIDs: animeMediaIDs,
                animeSpecialMediaIDs: animeSpecialMediaIDs,
                knownWesternSeasonIDs: knownWesternSeasonIDs,
                episodeNotifications: subscription.episodeNotifications,
                futureSeasonNotifications: subscription.futureSeasonNotifications,
                mutedEpisodeKeys: mutedEpisodeKeys,
                mutedEpisodeExpirations: mutedEpisodeExpirations,
                seasonPremieres: seasonPremieres,
                hasCompleteAnimeSeasonBaseline: subscription.hasCompleteAnimeSeasonBaseline,
                hasCompleteWesternSeasonBaseline: subscription.hasCompleteWesternSeasonBaseline,
                dateAdded: boundedLocalNotificationDate(
                    subscription.dateAdded,
                    maximumDate: maximumDate
                ) ?? Date(timeIntervalSince1970: 0)
            )
        }
        guard decoded.isEmpty || !sanitized.isEmpty else { return nil }
        return encodedBoundedLocalNotificationJSONString(sanitized)
    }

    static func sanitizedLocalNotificationEpisodeReminders(_ value: String?) -> String? {
        guard let data = boundedLocalNotificationJSONData(value),
              let decoded = try? JSONDecoder().decode(
                [LocalEpisodeNotificationReminder].self,
                from: data
              ) else {
            return nil
        }

        let maximumDate = Date().addingTimeInterval(maximumLocalNotificationFutureInterval)
        var seenIDs = Set<String>()
        let sanitized = decoded.compactMap { reminder -> LocalEpisodeNotificationReminder? in
            guard seenIDs.count < maximumLocalNotificationReminders,
                  let id = boundedLocalNotificationString(reminder.id),
                  seenIDs.insert(id).inserted,
                  reminder.sourceMediaID > 0,
                  reminder.sourceMediaID <= Int(Int32.max),
                  reminder.episode > 0,
                  reminder.episode <= 1_000_000,
                  let title = boundedLocalNotificationString(
                    reminder.title,
                    maximumLength: maximumLocalNotificationTitleLength
                  ),
                  let airingAt = boundedLocalNotificationDate(
                    reminder.airingAt,
                    maximumDate: maximumDate
                  ) else {
                return nil
            }
            let tmdbID = reminder.tmdbID.flatMap {
                $0 > 0 && $0 <= Int(Int32.max) ? $0 : nil
            }
            let season = reminder.season.flatMap {
                (0...10_000).contains($0) ? $0 : nil
            }
            return LocalEpisodeNotificationReminder(
                id: id,
                source: reminder.source,
                sourceMediaID: reminder.sourceMediaID,
                tmdbID: tmdbID,
                tmdbMediaType: tmdbID == nil ? nil : reminder.tmdbMediaType,
                title: title,
                season: season,
                episode: reminder.episode,
                airingAt: airingAt,
                hasKnownAiringTime: reminder.hasKnownAiringTime,
                isStreamingRelease: reminder.isStreamingRelease,
                isAnimeSpecial: reminder.isAnimeSpecial
            )
        }
        guard decoded.isEmpty || !sanitized.isEmpty else { return nil }
        return encodedBoundedLocalNotificationJSONString(sanitized)
    }

    static func sanitizedLocalNotificationEpisodeLeadTime(_ value: Int?) -> Int? {
        value.flatMap(EpisodeNotificationLeadTime.init(rawValue:))?.rawValue
    }

    static func sanitizedLocalNotificationSeasonLeadTime(_ value: Int?) -> Int? {
        value.flatMap(SeasonNotificationLeadTime.init(rawValue:))?.rawValue
    }

    private static func boundedLocalNotificationJSONData(_ value: String?) -> Data? {
        guard let value,
              let data = value.data(using: .utf8),
              data.count <= maximumLocalNotificationJSONBytes else {
            return nil
        }
        return data
    }

    private static func encodedBoundedLocalNotificationJSONString<T: Encodable>(
        _ value: T
    ) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              data.count <= maximumLocalNotificationJSONBytes else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func boundedLocalNotificationString(
        _ value: String,
        maximumLength: Int = maximumLocalNotificationStringLength
    ) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maximumLength))
    }

    private static func boundedLocalNotificationStrings(
        _ values: [String],
        maximumCount: Int,
        maximumLength: Int = maximumLocalNotificationStringLength
    ) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values {
            guard result.count < maximumCount,
                  let bounded = boundedLocalNotificationString(
                    value,
                    maximumLength: maximumLength
                  ),
                  seen.insert(bounded).inserted else {
                continue
            }
            result.append(bounded)
        }
        return result
    }

    private static func boundedPositiveLocalNotificationIDs(_ values: Set<Int>) -> Set<Int> {
        Set(
            values
                .filter { $0 > 0 && $0 <= Int(Int32.max) }
                .sorted()
                .prefix(maximumLocalNotificationNestedValues)
        )
    }

    private static func boundedLocalNotificationDate(
        _ value: Date,
        maximumDate: Date
    ) -> Date? {
        let seconds = value.timeIntervalSince1970
        guard seconds.isFinite,
              seconds >= 0,
              seconds <= maximumDate.timeIntervalSince1970 else {
            return nil
        }
        return value
    }

    static func sanitizedNonEmptyString(_ value: String?, defaultValue: String) -> String {
        guard let value else { return defaultValue }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultValue : trimmed
    }

    static func sanitizedAppearance(_ value: String?) -> String {
        guard let value,
              let appearance = Appearance(rawValue: value) else {
            return Appearance.system.rawValue
        }
        return appearance.rawValue
    }

    static func sanitizedAmbientBackgroundQuality(_ value: String?) -> String {
        AmbientBackgroundQuality.resolved(value).rawValue
    }

    static func sanitizedAmbientBackgroundFrameRate(_ value: String?) -> String {
        AmbientBackgroundFrameRate.resolved(value).rawValue
    }

    static func sanitizedExperimentalMediaDesignPreset(_ value: String?) -> String {
        guard let value,
              let preset = ExperimentalMediaDesignPreset(rawValue: value) else {
            return ExperimentalMediaDesignPreset.defaultValue.rawValue
        }
        return preset.rawValue
    }

    static func sanitizedExperimentalHeroBleedLevel(_ value: String?) -> String {
        guard let value,
              let level = ExperimentalHeroBleedLevel(rawValue: value) else {
            return ExperimentalHeroBleedLevel.defaultValue.rawValue
        }
        return level.rawValue
    }

    static func sanitizedExperimentalMultiGradientPalette(_ value: String?) -> String {
        guard let value,
              let palette = ExperimentalMultiGradientPalette(rawValue: value) else {
            return ExperimentalMultiGradientPalette.defaultValue.rawValue
        }
        return palette.rawValue
    }

    static func sanitizedExperimentalHeroHeightScale(_ value: Double?) -> Double {
        ExperimentalVisualTuning.sanitizedHeroHeightScale(value)
    }

    static func sanitizedExperimentalHeroBleedStrength(_ value: Double?) -> Double {
        ExperimentalVisualTuning.sanitizedHeroBleedStrength(value)
    }

    static func sanitizedExperimentalHeroFadeDistanceScale(_ value: Double?) -> Double {
        ExperimentalVisualTuning.sanitizedHeroFadeDistanceScale(value)
    }

    static func sanitizedExperimentalSectionSpacingScale(_ value: Double?) -> Double {
        ExperimentalVisualTuning.sanitizedSectionSpacingScale(value)
    }

    static func sanitizedExperimentalCardRadiusScale(_ value: Double?) -> Double {
        ExperimentalVisualTuning.sanitizedCardRadiusScale(value)
    }

    static func sanitizedExperimentalMediaCardScale(_ value: Double?) -> Double {
        ExperimentalVisualTuning.sanitizedMediaCardScale(value)
    }

    static func sanitizedExperimentalGlassStrength(_ value: Double?) -> Double {
        ExperimentalVisualTuning.sanitizedGlassStrength(value)
    }

    static func sanitizedExperimentalGradientBaseDarkness(_ value: Double?) -> Double {
        ExperimentalVisualTuning.sanitizedGradientBaseDarkness(value)
    }

    static func sanitizedExperimentalGradientAccentIntensity(_ value: Double?) -> Double {
        ExperimentalVisualTuning.sanitizedGradientAccentIntensity(value)
    }

    static func sanitizedExperimentalGradientScrollMotion(_ value: Double?) -> Double {
        ExperimentalVisualTuning.sanitizedGradientScrollMotion(value)
    }

    static func sanitizedAtmosphereStyle(_ value: String?) -> String {
        guard let value,
              let style = AtmosphereStyle(rawValue: value) else {
            return AtmosphereStyle.gradient.rawValue
        }
        return style.rawValue
    }

    static func sanitizedAtmosphereSolidColorSource(_ value: String?) -> String {
        guard let value,
              let source = AtmosphereSolidColorSource(rawValue: value) else {
            return AtmosphereSolidColorSource.dominant.rawValue
        }
        return source.rawValue
    }

    static func sanitizedStringList(_ values: [String]?) -> [String] {
        var result: [String] = []
        for value in values ?? [] {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !result.contains(trimmed) else { continue }
            result.append(trimmed)
        }
        return result
    }

    static func sanitizedSimilarityAlgorithm(_ value: String?) -> String {
        guard let value,
              let algorithm = SimilarityAlgorithm(rawValue: value) else {
            return SimilarityAlgorithm.hybrid.rawValue
        }
        return algorithm.rawValue
    }

    static func sanitizedServicesResultMinimumSimilarity(_ value: Double?) -> Double {
        ServicesResultRankingSettings.clampedMinimumSimilarity(
            value ?? ServicesResultRankingSettings.defaultMinimumSimilarity
        )
    }

    static func optionalInt(from value: Any?, defaultValue: Int) -> Int {
        if let int = value as? Int { return int }
        if let double = value as? Double,
           double.isFinite,
           let exact = Int(exactly: double) {
            return exact
        }
        return defaultValue
    }

    static func optionalDouble(from value: Any?, defaultValue: Double) -> Double {
        if let double = value as? Double, double.isFinite { return double }
        if let int = value as? Int { return Double(int) }
        return defaultValue.isFinite ? defaultValue : 0
    }

    static func stringList(from value: Any?) -> [String] {
        value as? [String] ?? []
    }

    static func intList(from value: Any?) -> [Int] {
        guard let values = value as? [Any] else { return [] }
        return values.compactMap { value in
            if let intValue = value as? Int { return intValue }
            if let number = value as? NSNumber { return number.intValue }
            if let string = value as? String { return Int(string) }
            return nil
        }
    }

}

extension BackupData: @unchecked Sendable {}

struct BackupService: Codable, Equatable {
    let id: UUID
    let url: String
    let jsonMetadata: String
    let jsScript: String
    let isActive: Bool
    let sortIndex: Int64
}

struct BackupStremioAddon: Codable, Equatable {
    let id: UUID
    let configuredURL: String
    let manifestJSON: String
    let isActive: Bool
    let sortIndex: Int64

    init(id: UUID, configuredURL: String, manifestJSON: String, isActive: Bool, sortIndex: Int64) {
        self.id = id
        self.configuredURL = configuredURL
        self.manifestJSON = manifestJSON
        self.isActive = isActive
        self.sortIndex = sortIndex
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        configuredURL = try container.decodeIfPresent(String.self, forKey: .configuredURL) ?? ""
        manifestJSON = try container.decodeIfPresent(String.self, forKey: .manifestJSON) ?? ""
        isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? true
        sortIndex = try container.decodeIfPresent(Int64.self, forKey: .sortIndex) ?? 0
    }
}

enum ExperimentalCloudLocalSourceSelectionPolicy {
    static func membership(
        current: [String],
        incoming: [String],
        preserving deviceLocalSourceIDs: Set<String>
    ) -> [String] {
        let sanitizedCurrent = BackupData.sanitizedStringList(current)
        var seen = Set<String>()
        var result = BackupData.sanitizedStringList(incoming).filter {
            !deviceLocalSourceIDs.contains($0) && seen.insert($0).inserted
        }
        result.append(contentsOf: sanitizedCurrent.filter {
            deviceLocalSourceIDs.contains($0) && seen.insert($0).inserted
        })
        return BackupData.sanitizedStringList(result)
    }

    static func order(
        current: [String],
        incoming: [String],
        preserving deviceLocalSourceIDs: Set<String>
    ) -> [String] {
        let sanitizedCurrent = BackupData.sanitizedStringList(current)
        let restoredShared = BackupData.sanitizedStringList(incoming).filter {
            !deviceLocalSourceIDs.contains($0)
        }
        var sharedIterator = restoredShared.makeIterator()
        var result: [String] = []
        var seen = Set<String>()

        // Preserve the receiver-only entries in their existing slots while
        // allowing the accepted cloud order to replace every shared slot.
        for currentID in sanitizedCurrent {
            let next = deviceLocalSourceIDs.contains(currentID)
                ? currentID
                : sharedIterator.next()
            if let next, seen.insert(next).inserted { result.append(next) }
        }
        while let next = sharedIterator.next() {
            if seen.insert(next).inserted { result.append(next) }
        }
        for localID in sanitizedCurrent where deviceLocalSourceIDs.contains(localID) {
            if seen.insert(localID).inserted { result.append(localID) }
        }
        return BackupData.sanitizedStringList(result)
    }

    static func restoredValue(
        _ incoming: Any,
        forKey key: String,
        currentStore: UserDefaults,
        preserving deviceLocalSourceIDs: Set<String>
    ) -> Any {
        guard !deviceLocalSourceIDs.isEmpty,
              let incomingValues = incoming as? [String] else { return incoming }
        let currentValues = currentStore.stringArray(forKey: key) ?? []
        switch key {
        case "servicesAutoModeSourceIds", "servicesExtraRulesSourceIds":
            return membership(
                current: currentValues,
                incoming: incomingValues,
                preserving: deviceLocalSourceIDs
            )
        case "servicesAutoModeSourceOrderIds":
            return order(
                current: currentValues,
                incoming: incomingValues,
                preserving: deviceLocalSourceIDs
            )
        default:
            return incoming
        }
    }
}

enum ExperimentalCloudSourceRestorePolicy {
    static func services(
        current: [BackupService],
        incoming: [BackupService]
    ) -> [BackupService] {
        let deviceLocal = current.filter {
            BackupData.serviceForExperimentalCloudSync($0) == nil
        }
        let deviceLocalIDs = Set(deviceLocal.map(\.id))
        return (incoming.filter { !deviceLocalIDs.contains($0.id) } + deviceLocal).sorted {
            $0.sortIndex == $1.sortIndex
                ? $0.id.uuidString < $1.id.uuidString
                : $0.sortIndex < $1.sortIndex
        }
    }

    static func stremioAddons(
        current: [BackupStremioAddon],
        incoming: [BackupStremioAddon]
    ) -> [BackupStremioAddon] {
        let deviceLocal = current.filter {
            BackupData.stremioAddonForExperimentalCloudSync($0) == nil
        }
        let deviceLocalIDs = Set(deviceLocal.map(\.id))
        return (incoming.filter { !deviceLocalIDs.contains($0.id) } + deviceLocal).sorted {
            $0.sortIndex == $1.sortIndex
                ? $0.id.uuidString < $1.id.uuidString
                : $0.sortIndex < $1.sortIndex
        }
    }
}

struct BackupSkyStreamSharedPayload: Codable {
    let packageID: String

    let payloadRelativePath: String
    let scriptSHA256: String
    let archiveSHA256: String
    let script: Data
    let archive: Data?
}

struct BackupNuvioSharedPayload: Codable {
    let repositoryID: String

    let scraperID: String
    let codeFileName: String
    let code: String
}

struct NuvioSharedPayloadMigrationResult {
    var backup: BackupData
    var migratedPayloadCount: Int
    var refusedPayloadCount: Int
}

struct ExperimentalCloudSnapshotFootprint: Codable, Equatable {
    static let maximumDomainRecordCount = 10_000_000

    let libraryItems: Int
    let movieProgress: Int
    let episodeProgress: Int
    let userRatings: Int
    let services: Int
    let stremioAddons: Int
    let skyStreamSources: Int
    let contentDigest: String?
    let contentDigestExcludingMediaState: String?

    init(snapshot: BackupData, encodedData: Data) {
        libraryItems = Self.boundedSum(snapshot.collections.map { $0.items.count })
        movieProgress = Self.boundedCount(snapshot.progressData.movieProgress.count)
        episodeProgress = Self.boundedCount(snapshot.progressData.episodeProgress.count)
        userRatings = Self.boundedCount(snapshot.userRatings.count)
        services = Self.boundedCount(snapshot.services.count)
        stremioAddons = Self.boundedCount(snapshot.stremioAddons?.count ?? 0)
        skyStreamSources = Self.boundedSum([
            snapshot.skyStream?.repositories.count ?? 0,
            snapshot.skyStream?.plugins.count ?? 0
        ])
        let digests = Self.stableContentDigests(for: encodedData)
        contentDigest = digests.full
        contentDigestExcludingMediaState = digests.excludingMediaState
    }

    var meaningfulRecordCount: Int {
        Self.safeSum(counts)
    }

    func isSuspiciousReduction(from previous: Self) -> Bool {
        zip(previous.counts, counts).contains { oldCount, newCount in
            guard newCount < oldCount else { return false }
            if newCount == 0 { return true }
            let removed = oldCount - newCount
            let majorityThreshold = oldCount / 2 + oldCount % 2
            return removed >= 3 && removed >= majorityThreshold
        }
    }

    func hasMeaningfullyMoreData(than other: Self) -> Bool {
        other.isSuspiciousReduction(from: self)
    }

    func hasAnyMoreData(than other: Self) -> Bool {
        zip(counts, other.counts).contains { currentCount, otherCount in
            currentCount > otherCount
        }
    }

    func hasDifferentContent(than other: Self) -> Bool {
        if let contentDigest, let otherDigest = other.contentDigest {
            return contentDigest != otherDigest
        }
        return counts != other.counts
    }

    func excludingMediaState() -> Self {
        Self(
            libraryItems: 0,
            movieProgress: 0,
            episodeProgress: 0,
            userRatings: 0,
            services: services,
            stremioAddons: stremioAddons,
            skyStreamSources: skyStreamSources,
            contentDigest: contentDigestExcludingMediaState,
            contentDigestExcludingMediaState: contentDigestExcludingMediaState
        )
    }

    init(
        libraryItems: Int,
        movieProgress: Int,
        episodeProgress: Int,
        userRatings: Int,
        services: Int,
        stremioAddons: Int,
        skyStreamSources: Int,
        contentDigest: String?,
        contentDigestExcludingMediaState: String?
    ) {
        self.libraryItems = Self.boundedCount(libraryItems)
        self.movieProgress = Self.boundedCount(movieProgress)
        self.episodeProgress = Self.boundedCount(episodeProgress)
        self.userRatings = Self.boundedCount(userRatings)
        self.services = Self.boundedCount(services)
        self.stremioAddons = Self.boundedCount(stremioAddons)
        self.skyStreamSources = Self.boundedCount(skyStreamSources)
        self.contentDigest = contentDigest
        self.contentDigestExcludingMediaState = contentDigestExcludingMediaState
    }

    private enum CodingKeys: String, CodingKey {
        case libraryItems, movieProgress, episodeProgress
        case userRatings, services, stremioAddons
        case skyStreamSources, contentDigest
        // Raw value kept from earlier builds so persisted footprints decode.
        case contentDigestExcludingMediaState = "contentDigestExcludingCloudKitMediaState"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        libraryItems = try Self.decodeCount(from: container, forKey: .libraryItems)
        movieProgress = try Self.decodeCount(from: container, forKey: .movieProgress)
        episodeProgress = try Self.decodeCount(from: container, forKey: .episodeProgress)
        userRatings = try Self.decodeCount(from: container, forKey: .userRatings)
        services = try Self.decodeCount(from: container, forKey: .services)
        stremioAddons = try Self.decodeCount(from: container, forKey: .stremioAddons)
        skyStreamSources = try Self.decodeCount(from: container, forKey: .skyStreamSources)
        contentDigest = try container.decodeIfPresent(String.self, forKey: .contentDigest)
        contentDigestExcludingMediaState = try container.decodeIfPresent(
            String.self,
            forKey: .contentDigestExcludingMediaState
        )
    }

    private var counts: [Int] {
        [
            libraryItems,
            movieProgress,
            episodeProgress,
            userRatings,
            services,
            stremioAddons,
            skyStreamSources
        ]
    }

    private static func decodeCount(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) throws -> Int {
        let value = try container.decodeIfPresent(Int.self, forKey: key) ?? 0
        guard (0...maximumDomainRecordCount).contains(value) else {
            throw DecodingError.dataCorruptedError(
                forKey: key,
                in: container,
                debugDescription: "Snapshot footprint count is negative or exceeds its bound."
            )
        }
        return value
    }

    private static func boundedCount(_ value: Int) -> Int {
        min(max(0, value), maximumDomainRecordCount)
    }

    private static func boundedSum(_ values: [Int]) -> Int {
        min(safeSum(values), maximumDomainRecordCount)
    }

    private static func safeSum(_ values: [Int]) -> Int {
        values.reduce(into: 0) { total, value in
            let nonnegative = max(0, value)
            let (sum, overflow) = total.addingReportingOverflow(nonnegative)
            total = overflow ? Int.max : sum
        }
    }

    private static func stableContentDigests(
        for data: Data
    ) -> (full: String?, excludingMediaState: String?) {
#if canImport(CryptoKit)
        guard var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil)
        }

        object.removeValue(forKey: "createdDate")
        object.removeValue(forKey: "version")
        [
            "githubReleaseUpdateAvailable",
            "githubReleaseLatestVersion",
            "githubReleaseURL",
            "githubReleaseShowAlertPending",
            "githubReleaseLastPromptedVersion",
            "localNotificationSubscriptions",
            "localNotificationEpisodeReminders"
        ].forEach { object.removeValue(forKey: $0) }
        if var skyStream = object["skyStream"] as? [String: Any] {
            skyStream.removeValue(forKey: "createdAt")
            object["skyStream"] = skyStream
        }
        object = scrubTransientCloudMetadata(object) as? [String: Any] ?? object
        guard let normalizedData = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return (nil, nil)
        }
        let full = SHA256.hash(data: normalizedData)
            .map { String(format: "%02x", $0) }
            .joined()
#if DEBUG
        if ProcessInfo.processInfo.environment["LUNA_DEBUG_DIGEST_DUMP"] == "1",
           let documents = FileManager.default.lunaDocumentsDirectories.first {
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            try? normalizedData.write(
                to: documents.appendingPathComponent("digest-dump-\(stamp)-\(String(full.prefix(8))).json")
            )
        }
#endif
        var excludingMediaState = object
        // "catalogs" is a legacy key in older snapshots; stripping it keeps
        // digests comparable across the catalog-domain removal.
        [
            "collections",
            "progressData",
            "userRatings",
            "userRatingNotes",
            "userRatingLegacyAttachments",
            "catalogs",
            "mediaStateSettings"
        ].forEach { excludingMediaState.removeValue(forKey: $0) }
        if let profiles = excludingMediaState["profiles"] as? [[String: Any]] {
            let canonicalProfileKeys: Set<String> = [

                "name", "avatarSymbol", "avatarColorHex", "avatarPhotoData",
                "isKidsProfile", "createdAt", "pinHash", "pinChangedAt",
                "kidsFlagChangedAt",

                "collections", "progressData", "catalogs", "userRatings",
                "userRatingNotes", "userRatingLegacyAttachments", "progressWasCaptured",
                "ratingsWereCaptured", "collectionsWereCaptured",
                "catalogsWereCaptured"
            ]
            excludingMediaState["profiles"] = profiles.map { profile in
                var sourceOnly = profile.filter {
                    !canonicalProfileKeys.contains($0.key)
                }
                if var settings = sourceOnly["settings"] as? [String: Any] {
                    for key in Array(settings.keys)
                    where MediaStateSettingRegistry.scope(for: key) != nil {
                        settings.removeValue(forKey: key)
                    }
                    sourceOnly["settings"] = settings
                }
                return sourceOnly
            }
        }
        guard let mediaIndependentData = try? JSONSerialization.data(
            withJSONObject: excludingMediaState,
            options: [.sortedKeys]
        ) else {
            return (full, nil)
        }
        let excluding = SHA256.hash(data: mediaIndependentData)
            .map { String(format: "%02x", $0) }
            .joined()
        return (full, excluding)
#else
        return (nil, nil)
#endif
    }

    private static func scrubTransientCloudMetadata(_ value: Any) -> Any {
        let transientKeys: Set<String> = [
            "createdAt", "lastRefresh", "lastRefreshedAt", "lastError", "lastUpdated",
            "installedAt", "updatedAt", "pinnedAt", "evaluatedAt",
            "lastAutoUpdate", "detectedAt", "lastSourceRefresh", "sourceRefreshError"
        ]
        let embeddedJSONBlobKeys: Set<String> = ["metadataJSON"]
        let unorderedStringSetKeys: Set<String> = [
            "runtimeCapabilities", "secretPreferenceKeys", "declaredDomains", "userApprovedDomains"
        ]
        if let dictionary = value as? [String: Any] {
            return dictionary.reduce(into: [String: Any]()) { result, entry in
                guard !transientKeys.contains(entry.key) else { return }
                if embeddedJSONBlobKeys.contains(entry.key),
                   let normalized = normalizedEmbeddedJSONBlobForDigest(entry.value) {
                    result[entry.key] = normalized
                    return
                }
                if unorderedStringSetKeys.contains(entry.key),
                   let strings = entry.value as? [String] {
                    result[entry.key] = strings.sorted()
                    return
                }
                result[entry.key] = scrubTransientCloudMetadata(entry.value)
            }
        }
        if let array = value as? [Any] {
            return array.map(scrubTransientCloudMetadata)
        }
        return value
    }

    private static func normalizedEmbeddedJSONBlobForDigest(_ value: Any) -> String? {
        guard let base64 = value as? String,
              let data = Data(base64Encoded: base64),
              let decoded = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        let scrubbed = scrubTransientCloudMetadata(decoded)
        guard JSONSerialization.isValidJSONObject(scrubbed),
              let canonical = try? JSONSerialization.data(
                  withJSONObject: scrubbed,
                  options: [.sortedKeys]
              ) else {
            return nil
        }
        return String(decoding: canonical, as: UTF8.self)
    }
}

struct ExperimentalCloudSnapshot: @unchecked Sendable {
    let data: Data
    let footprint: ExperimentalCloudSnapshotFootprint
}

enum ExperimentalCloudBackupDomainReadiness {
    case ready
    case loading
    case unavailable
}

enum ManualBackupRestoreScope: Sendable {
    case thisDeviceOnly
    case replaceEverywhere

    var keepsChangesOnThisDevice: Bool {
        switch self {
        case .thisDeviceOnly:
            return true
        case .replaceEverywhere:
            return false
        }
    }
}

enum ExperimentalCloudSnapshotPreparation: @unchecked Sendable {
    case ready(ExperimentalCloudSnapshot)
    case deferredWhileSourcesLoad
    case sourcesUnavailable
    case failed

    var snapshot: ExperimentalCloudSnapshot? {
        guard case let .ready(snapshot) = self else { return nil }
        return snapshot
    }
}

struct ExperimentalCloudRestoreBoundaryContext: Codable, Equatable, Sendable {
    let providerRawValue: String
    let generation: Int
    let pendingIdentity: String?
    let outgoingProfileIDs: [UUID]

    init(
        providerRawValue: String,
        generation: Int,
        pendingIdentity: String?,
        outgoingProfileIDs: [UUID]
    ) {
        self.providerRawValue = providerRawValue
        self.generation = generation
        self.pendingIdentity = pendingIdentity
        self.outgoingProfileIDs = outgoingProfileIDs
    }

    private enum CodingKeys: String, CodingKey {
        case providerRawValue
        case generation
        case pendingIdentity
        case outgoingProfileIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        providerRawValue = try container.decode(String.self, forKey: .providerRawValue)
        generation = try container.decode(Int.self, forKey: .generation)
        pendingIdentity = try container.decodeIfPresent(String.self, forKey: .pendingIdentity)
        outgoingProfileIDs = try container.decode([UUID].self, forKey: .outgoingProfileIDs)
    }
}

enum ExperimentalCloudRestoreRecoveryKind: String, Codable, Sendable {
    case ordinaryCloudRestore
    case accountBoundary
}

enum ExperimentalCloudRestoreTransactionState: String, Codable, Sendable {

    case preparing
    case prepared

    case keepLocalWriteAuthorized

    case commitAuthorized

    case completed
}

struct ExperimentalCloudRestoreRecoveryManifest: Codable, Sendable {
    let schemaVersion: Int
    let transactionID: UUID
    var state: ExperimentalCloudRestoreTransactionState
    let recoveryKind: ExperimentalCloudRestoreRecoveryKind
    var accountBoundaryContext: ExperimentalCloudRestoreBoundaryContext?
    let hasCanonicalArchiveRecovery: Bool
    let hasMediaStateRecoveryTransaction: Bool
    let keepLocalTransportPayloadByteCount: Int?
    let keepLocalTransportPayloadSHA256: String?

    init(
        transactionID: UUID,
        state: ExperimentalCloudRestoreTransactionState,
        accountBoundaryContext: ExperimentalCloudRestoreBoundaryContext?,
        hasCanonicalArchiveRecovery: Bool,
        hasMediaStateRecoveryTransaction: Bool,
        keepLocalTransportPayload: Data? = nil
    ) {
        schemaVersion = 2
        self.transactionID = transactionID
        self.state = state
        recoveryKind = accountBoundaryContext == nil
            ? .ordinaryCloudRestore
            : .accountBoundary
        self.accountBoundaryContext = accountBoundaryContext
        self.hasCanonicalArchiveRecovery = hasCanonicalArchiveRecovery
        self.hasMediaStateRecoveryTransaction = hasMediaStateRecoveryTransaction
        keepLocalTransportPayloadByteCount = keepLocalTransportPayload?.count
#if canImport(CryptoKit)
        keepLocalTransportPayloadSHA256 = keepLocalTransportPayload.map {
            SHA256.hash(data: $0)
                .map { String(format: "%02x", $0) }
                .joined()
        }
#else
        keepLocalTransportPayloadSHA256 = keepLocalTransportPayload == nil ? nil : ""
#endif
    }

    var hasKeepLocalTransportPayload: Bool {
        keepLocalTransportPayloadByteCount != nil
            && keepLocalTransportPayloadSHA256 != nil
    }

    func validatesKeepLocalTransportPayload(_ payload: Data) -> Bool {
        guard let expectedByteCount = keepLocalTransportPayloadByteCount,
              let expectedDigest = keepLocalTransportPayloadSHA256,
              payload.count == expectedByteCount else {
            return false
        }
#if canImport(CryptoKit)
        let digest = SHA256.hash(data: payload)
            .map { String(format: "%02x", $0) }
            .joined()
        return digest == expectedDigest
#else
        return expectedDigest.isEmpty
#endif
    }
}

struct ExperimentalCloudKeepLocalReplay: @unchecked Sendable {
    let transactionID: UUID
    let context: ExperimentalCloudRestoreBoundaryContext
    let snapshot: ExperimentalCloudSnapshot
}

struct ExperimentalCloudRestoreRecoveryOwnership: Codable, Sendable {
    let schemaVersion: Int
    let transactionID: UUID
    let recoveryKind: ExperimentalCloudRestoreRecoveryKind
    let payloadByteCount: Int
    let payloadSHA256: String

    init(
        transactionID: UUID,
        recoveryKind: ExperimentalCloudRestoreRecoveryKind,
        payload: Data
    ) {
        schemaVersion = 1
        self.transactionID = transactionID
        self.recoveryKind = recoveryKind
        payloadByteCount = payload.count
#if canImport(CryptoKit)
        payloadSHA256 = SHA256.hash(data: payload)
            .map { String(format: "%02x", $0) }
            .joined()
#else
        payloadSHA256 = ""
#endif
    }

    func validates(
        transactionID expectedTransactionID: UUID,
        recoveryKind expectedRecoveryKind: ExperimentalCloudRestoreRecoveryKind,
        payload: Data
    ) -> Bool {
        guard schemaVersion == 1,
              transactionID == expectedTransactionID,
              recoveryKind == expectedRecoveryKind,
              payloadByteCount == payload.count else {
            return false
        }
#if canImport(CryptoKit)
        let digest = SHA256.hash(data: payload)
            .map { String(format: "%02x", $0) }
            .joined()
        return payloadSHA256 == digest
#else
        return payloadSHA256.isEmpty
#endif
    }
}

extension Notification.Name {
    static let experimentalCloudRestoreRecoveryDidComplete = Notification.Name(
        "experimentalCloudRestoreRecoveryDidComplete"
    )
}

struct BackupCollection: Codable {
    private static let maximumItemCount = 100_000

    let id: UUID
    let name: String
    let items: [LibraryItem]
    let description: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, items, description
    }

    /// Consume each array element through its own decoder so one hostile media
    /// identity cannot make a present collection (or neighboring valid items)
    /// disappear. The collection's `items` key remains required: missing/null
    /// still fails the collection decode and therefore cannot acquire empty
    /// replacement authority.
    private struct LossyLibraryItems: Decodable {
        let values: [LibraryItem]

        init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            if let count = container.count,
               count > BackupCollection.maximumItemCount {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Backup collection contains too many items."
                )
            }
            var decoded: [LibraryItem] = []
            decoded.reserveCapacity(
                min(container.count ?? 0, BackupCollection.maximumItemCount)
            )
            var consumedCount = 0
            while !container.isAtEnd {
                guard consumedCount < BackupCollection.maximumItemCount else {
                    throw DecodingError.dataCorruptedError(
                        in: container,
                        debugDescription: "Backup collection contains too many items."
                    )
                }
                let candidate = try container.decode(LossyLibraryItem.self)
                consumedCount += 1
                if let value = candidate.value {
                    decoded.append(value)
                }
            }
            values = decoded
        }
    }

    private struct LossyLibraryItem: Decodable {
        let value: LibraryItem?

        init(from decoder: Decoder) throws {
            value = try? LibraryItem(from: decoder)
        }
    }

    init(id: UUID, name: String, items: [LibraryItem], description: String?) {
        self.id = id
        self.name = name
        self.items = Self.sanitizedItems(items)
        self.description = description
    }

    init(from collection: LibraryCollection) {
        self.init(
            id: collection.id,
            name: collection.name,
            items: collection.items,
            description: collection.description
        )
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            items: try container.decode(LossyLibraryItems.self, forKey: .items).values,
            description: try container.decodeIfPresent(String.self, forKey: .description)
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(Self.sanitizedItems(items), forKey: .items)
        try container.encodeIfPresent(description, forKey: .description)
    }

    var sanitizedForPersistence: BackupCollection {
        BackupCollection(id: id, name: name, items: items, description: description)
    }

    func toLibraryCollection() -> LibraryCollection {
        LibraryCollection(
            id: id,
            name: name,
            items: Self.sanitizedItems(items),
            description: description
        )
    }

    private static func sanitizedItems(_ items: [LibraryItem]) -> [LibraryItem] {
        Array(items.compactMap { item -> LibraryItem? in
            guard let result = item.searchResult.sanitizedForPersistence else { return nil }
            return LibraryItem(searchResult: result, dateAdded: item.dateAdded)
        }.prefix(maximumItemCount))
    }
}

class BackupManager {
    static let shared = BackupManager()

    static func topLevelDomainIsAuthoritative(
        payloadWasDecoded: Bool,
        profileCaptureFlag: Bool?
    ) -> Bool {
        payloadWasDecoded && (profileCaptureFlag ?? true)
    }

    private let manualBackupFailureLock = NSLock()
    private var manualBackupFailureReason: String?

    var lastManualBackupFailureReason: String? {
        manualBackupFailureLock.lock()
        defer { manualBackupFailureLock.unlock() }
        return manualBackupFailureReason
    }

    private func recordManualBackupFailureReason(_ reason: String?) {
        manualBackupFailureLock.lock()
        defer { manualBackupFailureLock.unlock() }
        manualBackupFailureReason = reason
    }

    private enum BackupCreationError: LocalizedError {
        case sharedSourcePayloadBudgetExceeded(Int)
        case activeProfileChanged
        case profileRosterUnreadable
        case activeProfileCompatibilityDomainsUnreadable([String])
        case privateCloudConfigurationIncomplete
        case cloudSourcesUnreadable

        var errorDescription: String? {
            switch self {
            case .sharedSourcePayloadBudgetExceeded(let count):
                return "Backup needs \(count) additional inactive-profile source payload(s). Remove unused packages or reduce their size before exporting."
            case .activeProfileChanged:
                return "The active profile or profile roster changed while the backup was being captured. Try exporting again."
            case .profileRosterUnreadable:
                return "The saved profile roster could not be read, so Luna refused to export an authoritative fallback roster. Restore a valid backup or edit the profile roster, then try again."
            case .activeProfileCompatibilityDomainsUnreadable(let domains):
                return "The active profile's \(domains.joined(separator: ", ")) data could not be read. Luna refused to create a backup whose legacy compatibility copy could erase healthy data when restored by an older version."
            case .privateCloudConfigurationIncomplete:
                return "A private cloud configuration domain could not be captured completely, so Luna left the existing cloud snapshot unchanged."
            case .cloudSourcesUnreadable:
                return "Luna could not read the configured services and addons completely. The cloud snapshot was not updated, so the previous complete backup remains available."
            }
        }
    }

    private enum BackupRestoreError: LocalizedError {
        case activeProfileChanged

        var errorDescription: String? {
            "The active profile or profile roster changed while the restore was starting. Try importing again."
        }
    }

    private struct ActiveProfileScopeToken: Equatable {
        let profileID: UUID
        let servicesGeneration: Int
        let rosterGeneration: UInt64
    }

    private struct ScopedBackupApplicationResult {
        let scope: ActiveProfileScopeToken
    }

    private struct ShareServicesRestoreTransaction {
        let previousValue: Bool
        let requestedValue: Bool
        let activeProfileID: UUID
        let targetUsesSharedDefaults: Bool
        let targetStoreSnapshot: ServiceStoreScope.StoreFileSnapshot?
        let targetSettingsBeforeTransition: [String: Data]

        var didSwitch: Bool { previousValue != requestedValue }
    }

    private struct ShareServicesRestoreStart {
        let transaction: ShareServicesRestoreTransaction
        let scope: ActiveProfileScopeToken
    }

    private struct BackupCaptureContext {
        let scope: ActiveProfileScopeToken
        let profiles: [Profile]
    }

    static let maximumManualBackupFileBytes = 128 * 1_024 * 1_024

    private static let maximumExperimentalCloudSnapshotBytes = 50_000_000

    private static let maximumSharedSourcePayloadBytes = 32 * 1_024 * 1_024

    private static let maximumSkyStreamScriptBytes = 10 * 1_024 * 1_024
    private static let maximumSkyStreamArchiveBytes = 20 * 1_024 * 1_024

    private let fileManager = FileManager.default
    private let dateFormatter = ISO8601DateFormatter()

    private var opaqueSkyStreamStorageRootURL: URL? {
        guard let root = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        return root
            .appendingPathComponent("Luna", isDirectory: true)
            .appendingPathComponent("SkyStream", isDirectory: true)
    }

    private var manualOpaqueSkyStreamSnapshotURL: URL? {
        opaqueSkyStreamStorageRootURL?.appendingPathComponent(
            SkyStreamOpaqueStorageLayout.manualBackupFilename,
            isDirectory: false
        )
    }

    private var cloudOpaqueSkyStreamSnapshotURL: URL? {
        opaqueSkyStreamStorageRootURL?.appendingPathComponent(
            SkyStreamOpaqueStorageLayout.experimentalCloudBackupFilename,
            isDirectory: false
        )
    }

    private var legacyOpaqueSkyStreamSnapshotURL: URL? {
        opaqueSkyStreamStorageRootURL?.appendingPathComponent(
            SkyStreamOpaqueStorageLayout.legacySharedFilename,
            isDirectory: false
        )
    }

    private func loadOpaqueSkyStreamSnapshot(preferringSafeCloud: Bool) -> SkyStreamBackupSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manualCandidates = [manualOpaqueSkyStreamSnapshotURL, legacyOpaqueSkyStreamSnapshotURL]
            .compactMap { $0 }
            .map { ($0, Self.maximumManualBackupFileBytes, false) }
        let cloudCandidates = [cloudOpaqueSkyStreamSnapshotURL]
            .compactMap { $0 }
            .map { ($0, Self.maximumExperimentalCloudSnapshotBytes, true) }
        let candidates = preferringSafeCloud
            ? cloudCandidates + manualCandidates
            : manualCandidates + cloudCandidates
        for (url, maximumBytes, requiresSafeCloudFlag) in candidates {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  (values.fileSize ?? 0) <= maximumBytes,
                  let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                  data.count <= maximumBytes,
                  let snapshot = try? decoder.decode(SkyStreamBackupSnapshot.self, from: data),
                  !requiresSafeCloudFlag || snapshot.isSafeCloudSnapshot else {
                continue
            }
            return snapshot
        }
        return nil
    }

    private func persistOpaqueSkyStreamSnapshot(_ snapshot: SkyStreamBackupSnapshot) throws {
        let canonicalSnapshot: SkyStreamBackupSnapshot
        let maximumBytes: Int
        let url: URL
        if snapshot.isSafeCloudSnapshot {
            guard let sanitized = BackupData.skyStreamSnapshotForExperimentalCloudSync(snapshot),
                  let cloudURL = cloudOpaqueSkyStreamSnapshotURL else {
                throw CocoaError(.fileReadCorruptFile)
            }
            canonicalSnapshot = sanitized
            maximumBytes = Self.maximumExperimentalCloudSnapshotBytes
            url = cloudURL
        } else {
            guard let manualURL = manualOpaqueSkyStreamSnapshotURL else {
                throw CocoaError(.fileNoSuchFile)
            }
            canonicalSnapshot = snapshot
            maximumBytes = Self.maximumManualBackupFileBytes
            url = manualURL
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(canonicalSnapshot)
        guard data.count <= maximumBytes else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
        )
        try data.write(to: url, options: .atomic)
        for filename in SkyStreamOpaqueStorageLayout.filenamesInvalidatedAfterWrite(
            isSafeCloudSnapshot: snapshot.isSafeCloudSnapshot
        ) {
            let staleURL = url.deletingLastPathComponent().appendingPathComponent(filename)
            if fileManager.fileExists(atPath: staleURL.path) {
                try fileManager.removeItem(at: staleURL)
            }
        }
    }

    private func clearAdoptedOpaqueSkyStreamSnapshot(isSafeCloudSnapshot: Bool) {
        let candidates: [URL?]
        if isSafeCloudSnapshot {
            candidates = [cloudOpaqueSkyStreamSnapshotURL]
        } else {
            candidates = [
                manualOpaqueSkyStreamSnapshotURL,
                legacyOpaqueSkyStreamSnapshotURL,
                cloudOpaqueSkyStreamSnapshotURL
            ]
        }
        for url in candidates.compactMap({ $0 }) where fileManager.fileExists(atPath: url.path) {
            do {
                try fileManager.removeItem(at: url)
            } catch {
                Logger.shared.log(
                    "Failed to clear adopted opaque SkyStream snapshot errorType=\(String(reflecting: type(of: error)))",
                    type: "Error"
                )
            }
        }
    }

    private func performOnMainThread(_ work: () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.sync(execute: work)
        }
    }

    private func activeProfileScopeToken() -> ActiveProfileScopeToken {
        var token = ActiveProfileScopeToken(
            profileID: ProfileManager.defaultProfileID,
            servicesGeneration: -1,
            rosterGeneration: 0
        )
        performOnMainThread {
            token = ActiveProfileScopeToken(
                profileID: ProfileManager.shared.activeProfileID,
                servicesGeneration: ServiceStoreScope.generation,
                rosterGeneration: ProfileManager.shared.rosterGeneration
            )
        }
        return token
    }

    private func backupCaptureContext() -> BackupCaptureContext? {
        var context: BackupCaptureContext?
        performOnMainThread {
            let manager = ProfileManager.shared
            guard let profiles = manager.profilesForMediaStateSync else { return }
            context = BackupCaptureContext(
                scope: ActiveProfileScopeToken(
                    profileID: manager.activeProfileID,
                    servicesGeneration: ServiceStoreScope.generation,
                    rosterGeneration: manager.rosterGeneration
                ),
                profiles: profiles
            )
        }
        return context
    }

    private func activeProfileScopeIsCurrent(
        _ token: ActiveProfileScopeToken,
        includingRoster: Bool = true
    ) -> Bool {
        var isCurrent = false
        performOnMainThread {
            isCurrent = ProfileManager.shared.activeProfileID == token.profileID
                && ServiceStoreScope.isCurrent(token.servicesGeneration)
                && (!includingRoster
                    || ProfileManager.shared.rosterGeneration == token.rosterGeneration)
        }
        return isCurrent
    }

    private static func parseUserRatings(_ ratings: [String: Any]) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: ratings.compactMap { key, value -> (String, Double)? in
            let numericValue: Double?
            if let number = value as? NSNumber {
                numericValue = number.doubleValue
            } else if let value = value as? Double {
                numericValue = value
            } else if let value = value as? Int {
                numericValue = Double(value)
            } else {
                numericValue = nil
            }

            guard let numericValue else { return nil }
            let finiteValue = numericValue.isFinite ? numericValue : 0.5
            let halfStepValue = (finiteValue * 2).rounded() / 2
            return (key, max(0.5, min(10, halfStepValue)))
        })
    }

    private struct LegacyCloudMediaStateAuthority {
        let profileID: UUID
        let settings: MediaStateLegacyRestoreSettingSnapshot

        let collections: [LibraryCollection]?
        let progress: ProgressData?
        let ratings: (values: [String: Double], notes: [String: String], legacyAttachments: [String: UserRatingManager.LegacyAttachmentReceipt])?
    }

    private func captureLegacyCloudMediaStateAuthority() -> LegacyCloudMediaStateAuthority {
        let defaults = UserDefaults.standard
        let persistentDomain: [String: Any]
        if let bundleIdentifier = Bundle.main.bundleIdentifier {
            persistentDomain = defaults.persistentDomain(forName: bundleIdentifier) ?? [:]
        } else {

            persistentDomain = defaults.dictionaryRepresentation()
        }

        var collections: [LibraryCollection]?
        var progress: ProgressData?
        var ratings: (values: [String: Double], notes: [String: String], legacyAttachments: [String: UserRatingManager.LegacyAttachmentReceipt])?
        performOnMainThread {

            let profileManager = ProfileManager.shared
            guard profileManager.rosterStoreIsReadable else { return }
            let owner = profileManager.activeProfileID
            collections = LibraryManager.shared.collections(forProfile: owner)
            progress = ProgressManager.shared.progressData(forProfile: owner)
            if let pair = UserRatingManager.shared.ratingsAndNotes(forProfile: owner) {
                ratings = (values: pair.ratings, notes: pair.notes, legacyAttachments: pair.legacyAttachments)
            }
        }

        return LegacyCloudMediaStateAuthority(
            profileID: ProfileManager.shared.activeProfileID,
            settings: MediaStateLegacyRestoreSettingSnapshot(persistentDomain: persistentDomain),
            collections: collections,
            progress: progress,
            ratings: ratings
        )
    }

    private func restoreLegacyCloudMediaStateAuthority(_ authority: LegacyCloudMediaStateAuthority) {
        performOnMainThread {
            let defaults = UserDefaults.standard
            authority.settings.restore(to: defaults)

            if let collections = authority.collections {
                LibraryManager.shared.replaceCollectionsForMediaState(collections)
            }
            if let progress = authority.progress {
                ProgressManager.shared.replaceProgressDataForRestore(
                    progress,
                    expectedProfileID: authority.profileID
                )
            }
            if let ratings = authority.ratings {
                UserRatingManager.shared.restoreRatingsAndNotes(
                    ratings: ratings.values,
                    notes: ratings.notes,
                    legacyAttachments: ratings.legacyAttachments
                )
            }


            Task { @MainActor in
                LunaTheme.shared.reloadMediaAppearanceFromDefaults()
            }
        }
    }

    func createBackup() -> URL? {
        recordManualBackupFailureReason(nil)
        guard isSkyStreamBackupDomainReady() else {
            Logger.shared.log(
                "Backup deferred because the SkyStream plugin manager is still loading; no partial backup was written",
                type: "Info"
            )
            recordManualBackupFailureReason(
                "Sources are still loading. Wait a moment and try again."
            )
            return nil
        }
        do {
            let backupData = try gatherBackupData()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

            let jsonData = try encoder.encode(backupData)
            guard jsonData.count <= Self.maximumManualBackupFileBytes else {
                Logger.shared.log(
                    "Backup was not written because the encoded document exceeded the 128 MB safety limit",
                    type: "Error"
                )
                recordManualBackupFailureReason(
                    "The backup exceeded the 128 MB safety limit. Remove large source packages and try again."
                )
                return nil
            }

            let timestamp = Date()
            let formatter = AppCalendar.dateFormatter()
            formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
            let filename = "Luna_Backup_\(formatter.string(from: timestamp)).json"

            let documentsDir = fileManager.lunaDocumentsDirectories[0]
            let backupURL = documentsDir.appendingPathComponent(filename)

            try jsonData.write(to: backupURL, options: .atomic)
            Logger.shared.log("Backup created at: \(backupURL.path)", type: "Info")

            return backupURL
        } catch {
            Logger.shared.log("Failed to create backup: \(error.localizedDescription)", type: "Error")
            recordManualBackupFailureReason(error.localizedDescription)
            return nil
        }
    }

    func createExperimentalCloudSnapshotData() async -> Data? {
        await createExperimentalCloudSnapshot()?.data
    }

    @MainActor
    func createAccountBoundaryRecoverySnapshot() -> ExperimentalCloudSnapshot? {
        prepareAccountBoundaryRecoverySnapshot().snapshot
    }

    @MainActor
    func prepareAccountBoundaryRecoverySnapshot() -> ExperimentalCloudSnapshotPreparation {
        switch skyStreamBackupDomainReadiness() {
        case .ready:
            break
        case .loading:
            Logger.shared.log(
                "Account-boundary recovery snapshot deferred while SkyStream state is loading",
                type: "CloudSync"
            )
            return .deferredWhileSourcesLoad
        case .unavailable:
            Logger.shared.log(
                "Account-boundary recovery snapshot refused because SkyStream state failed to load",
                type: "CloudSync"
            )
            return .sourcesUnavailable
        }
        do {
            let snapshot = try gatherBackupData(
                useSafeCloudSkyStreamSnapshot: true,
                includePrivateCloudRecoveryPayloads: true
            )
            guard snapshot.privateCloudConfigurationWasCapturedCompletely else {
                throw BackupCreationError.privateCloudConfigurationIncomplete
            }

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snapshot)
            guard data.count <= Self.maximumManualBackupFileBytes else {
                throw BoundedURLSessionError.responseTooLarge(
                    maximumBytes: Self.maximumManualBackupFileBytes
                )
            }
            return .ready(
                ExperimentalCloudSnapshot(
                    data: data,
                    footprint: ExperimentalCloudSnapshotFootprint(
                        snapshot: snapshot,
                        encodedData: data
                    )
                )
            )
        } catch {
            Logger.shared.log(
                "Failed to create protected account-boundary recovery snapshot: \(error.localizedDescription)",
                type: "CloudSync"
            )
            return .failed
        }
    }

    var backupDomainReadiness: ExperimentalCloudBackupDomainReadiness {
        skyStreamBackupDomainReadiness()
    }

    var isBackupDomainReadyForSnapshots: Bool {
        isSkyStreamBackupDomainReady()
    }

    func createExperimentalCloudSnapshot() async -> ExperimentalCloudSnapshot? {
        await prepareExperimentalCloudSnapshot().snapshot
    }

    func prepareExperimentalCloudSnapshot() async -> ExperimentalCloudSnapshotPreparation {
        switch skyStreamBackupDomainReadiness() {
        case .ready:
            break
        case .loading:
            Logger.shared.log(
                "Experimental cloud snapshot deferred while SkyStream state is loading",
                type: "CloudSync"
            )
            return .deferredWhileSourcesLoad
        case .unavailable:
            Logger.shared.log(
                "Experimental cloud snapshot refused because SkyStream state failed to load",
                type: "CloudSync"
            )
            return .sourcesUnavailable
        }
        do {
            let snapshot = try gatherBackupData(useSafeCloudSkyStreamSnapshot: true)
                .redactedForExperimentalCloudSync(stripSkyStreamArchives: true)
            guard snapshot.privateCloudConfigurationWasCapturedCompletely else {
                throw BackupCreationError.privateCloudConfigurationIncomplete
            }
            return .ready(try await Task.detached(priority: .utility) {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.sortedKeys]
                var boundedSnapshot = snapshot
                var data = try encoder.encode(boundedSnapshot)

                if data.count > Self.maximumExperimentalCloudSnapshotBytes,
                   var skyStream = boundedSnapshot.skyStream {
                    let archiveIndexes = skyStream.plugins.indices
                        .filter { skyStream.plugins[$0].archivePayload != nil }
                        .sorted {
                            (skyStream.plugins[$0].archivePayload?.count ?? 0)
                                > (skyStream.plugins[$1].archivePayload?.count ?? 0)
                        }
                    for index in archiveIndexes {
                        skyStream.plugins[index].archivePayload = nil
                        skyStream.plugins[index].payloadWasRedacted = true
                        boundedSnapshot.skyStream = skyStream
                        data = try encoder.encode(boundedSnapshot)
                        if data.count <= Self.maximumExperimentalCloudSnapshotBytes { break }
                    }
                }

                guard data.count <= Self.maximumExperimentalCloudSnapshotBytes else {
                    throw BoundedURLSessionError.responseTooLarge(
                        maximumBytes: Self.maximumExperimentalCloudSnapshotBytes
                    )
                }
                return ExperimentalCloudSnapshot(
                    data: data,
                    footprint: ExperimentalCloudSnapshotFootprint(
                        snapshot: boundedSnapshot,
                        encodedData: data
                    )
                )
            }.value)
        } catch {
            Logger.shared.log("Failed to create experimental cloud snapshot: \(error.localizedDescription)", type: "CloudSync")
            return .failed
        }
    }

    func experimentalCloudSnapshotFootprint(from data: Data) -> ExperimentalCloudSnapshotFootprint? {
        do {
            guard Self.experimentalCloudSnapshotSchemaIsSupported(data) else {
                Logger.shared.log("Cloud snapshot uses a newer unsupported schema", type: "CloudSync")
                return nil
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let snapshot = try decoder.decode(BackupData.self, from: data).redactedForExperimentalCloudSync()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let canonicalData = try encoder.encode(snapshot)
            return ExperimentalCloudSnapshotFootprint(snapshot: snapshot, encodedData: canonicalData)
        } catch {
            Logger.shared.log("Failed to inspect experimental cloud snapshot: \(error.localizedDescription)", type: "CloudSync")
            return nil
        }
    }

    func restoreExperimentalCloudSnapshot(
        from data: Data,
        preserveMediaState: Bool = true
    ) async -> Bool {
        var shareServicesTransaction: ShareServicesRestoreTransaction?
        do {
            guard Self.experimentalCloudSnapshotSchemaIsSupported(data) else {
                Logger.shared.log("Refused to restore a newer unsupported cloud schema", type: "CloudSync")
                return false
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var snapshot = try decoder.decode(BackupData.self, from: data).redactedForExperimentalCloudSync()
            guard snapshot.privateCloudConfigurationWasCapturedCompletely else {
                Logger.shared.log(
                    "Refused to restore an incomplete cloud snapshot; existing local data was left unchanged",
                    type: "CloudSync"
                )
                return false
            }
            let intendedScope = activeProfileScopeToken()
            let restoreStart = try await beginShareServicesRestoreTransaction(
                for: snapshot,
                expectedScope: intendedScope
            )
            let transaction = restoreStart.transaction
            shareServicesTransaction = transaction
            let restoreScope = restoreStart.scope
            snapshot.progressData = Self.mergingDeviceLocalProviderReferences(
                into: snapshot.progressData,
                current: ProgressManager.shared.getProgressData()
            )
            let ownsTopLevelSources = appliesTopLevelSourceData(
                snapshot,
                activeProfileID: restoreScope.profileID
            )
            guard await restoreSkyStreamSnapshotAndWaitIfSupported(
                ownsTopLevelSources ? snapshot.skyStream : nil,
                expectedScope: restoreScope
            ) else {
                await restoreShareServicesModeAfterFailedRestore(transaction)
                return false
            }
            guard await restoreNuvioSnapshotIfSupported(
                ownsTopLevelSources ? snapshot.nuvioPlugins : nil,
                expectedScope: restoreScope,
                preservingDeviceLocalCloudState: true
            ) else {
                await restoreShareServicesModeAfterFailedRestore(transaction)
                return false
            }
            guard let postApply = await applyBackupDataIfScopeIsCurrent(
                snapshot,
                refreshCloudSources: true,
                preservingLegacyCloudMediaState: preserveMediaState,
                expectedScope: restoreScope
            ) else {
                await restoreShareServicesModeAfterFailedRestore(transaction)
                return false
            }
            let postApplyScope = postApply.scope

            await SkyStreamPluginManager.shared.captureSourceDefaultsState(
                expectedScopeGeneration: postApplyScope.servicesGeneration
            )

            await repairActiveProfileSkyStreamStateIfNeeded(
                snapshot,
                expectedScope: postApplyScope
            )
            guard await reloadSourceManagersAfterRestore(
                expectedScope: postApplyScope
            ) else {
                await restoreShareServicesModeAfterFailedRestore(transaction)
                return false
            }
            completeShareServicesRestoreTransaction(transaction)
            return true
        } catch {
            if let shareServicesTransaction {
                await restoreShareServicesModeAfterFailedRestore(shareServicesTransaction)
            }
            Logger.shared.log("Failed to restore experimental cloud snapshot: \(error.localizedDescription)", type: "CloudSync")
            return false
        }
    }

    private static func experimentalCloudSnapshotSchemaIsSupported(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String else {
            return true
        }
        return compareSchemaVersion(version, to: BackupData.currentCloudSchemaVersion) != .orderedDescending
    }

    private static func compareSchemaVersion(_ lhs: String, to rhs: String) -> ComparisonResult {
        let left = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let right = rhs.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let leftValue = index < left.count ? left[index] : 0
            let rightValue = index < right.count ? right[index] : 0
            if leftValue < rightValue { return .orderedAscending }
            if leftValue > rightValue { return .orderedDescending }
        }
        return .orderedSame
    }

    private static func mergingDeviceLocalProviderReferences(
        into incoming: ProgressData,
        current: ProgressData
    ) -> ProgressData {
        let currentMovies = Dictionary(
            current.movieProgress.map { ($0.id, $0) },
            uniquingKeysWith: { existing, candidate in
                candidate.lastUpdated >= existing.lastUpdated ? candidate : existing
            }
        )
        let currentEpisodes = Dictionary(
            current.episodeProgress.map { ($0.id, $0) },
            uniquingKeysWith: { existing, candidate in
                candidate.lastUpdated >= existing.lastUpdated ? candidate : existing
            }
        )

        var merged = incoming
        merged.movieProgress = incoming.movieProgress.map { entry in
            guard let local = currentMovies[entry.id] else { return entry }
            var result = entry
            result.lastHref = local.lastHref
            result.lastContentReference = local.lastContentReference
            result.lastServiceId = local.lastServiceId ?? entry.lastServiceId
            result.lastSourceId = local.lastSourceId ?? entry.lastSourceId
            return result
        }
        merged.episodeProgress = incoming.episodeProgress.map { entry in
            guard let local = currentEpisodes[entry.id] else { return entry }
            var result = entry
            result.lastHref = local.lastHref
            result.lastContentReference = local.lastContentReference
            result.lastServiceId = local.lastServiceId ?? entry.lastServiceId
            result.lastSourceId = local.lastSourceId ?? entry.lastSourceId
            return result
        }
        return merged
    }

    private static let experimentalCloudRestorePendingKey = "experimentalCloudRestorePendingV1"
    private static let experimentalCloudRestoreRecoveryPrefix = "CloudSyncRestoreRecovery."
    private static let experimentalCloudRestoreRecoverySuffix = ".json"
    private static let experimentalCloudRestoreOwnershipSuffix = ".owner.json"
    private static let experimentalCloudRestoreTransportSuffix = ".transport.json"
    private static let legacyExperimentalCloudRestoreRecoveryFilename = "CloudSyncRestoreRecovery.json"
    private static let maximumExperimentalCloudRestoreManifestBytes = 64 * 1_024
    private static let maximumExperimentalCloudRestoreOwnershipBytes = 16 * 1_024
    private static let maximumExperimentalCloudRestoreIdentityBytes = 4 * 1_024

    private enum ExperimentalCloudRestoreManifestLoadResult {
        case missing
        case unavailable(String)
        case invalid(String)
        case loaded(ExperimentalCloudRestoreRecoveryManifest)
    }

    private enum LegacyExperimentalCloudRestoreLoadResult {
        case missing
        case unavailable(String)
        case invalid(String)
        case loaded(Data)
    }

    private enum AuthorizedAccountBoundaryReplayDisposition {
        case adoptPending(CloudSyncProvider)
        case alreadyAdopted(CloudSyncProvider)
        case supersededConnection(CloudSyncProvider)
        case unavailable
        case invalid
    }

    private var activeExperimentalCloudRestoreTransactionID: UUID?
    private var experimentalCloudRestoreRecoveryTask: Task<Void, Never>?

    private static var experimentalCloudRestoreDirectoryURL: URL? {
        guard let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        let directory = applicationSupport.appendingPathComponent("Luna", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static var legacyExperimentalCloudRestoreRecoveryURL: URL? {
        experimentalCloudRestoreDirectoryURL?.appendingPathComponent(
            legacyExperimentalCloudRestoreRecoveryFilename
        )
    }

    private static func experimentalCloudRestoreRecoveryURL(transactionID: UUID) -> URL? {
        experimentalCloudRestoreDirectoryURL?.appendingPathComponent(
            "\(experimentalCloudRestoreRecoveryPrefix)\(transactionID.uuidString)\(experimentalCloudRestoreRecoverySuffix)"
        )
    }

    private static func experimentalCloudRestoreOwnershipURL(transactionID: UUID) -> URL? {
        experimentalCloudRestoreDirectoryURL?.appendingPathComponent(
            "\(experimentalCloudRestoreRecoveryPrefix)\(transactionID.uuidString)\(experimentalCloudRestoreOwnershipSuffix)"
        )
    }

    private static func experimentalCloudRestoreTransportURL(transactionID: UUID) -> URL? {
        experimentalCloudRestoreDirectoryURL?.appendingPathComponent(
            "\(experimentalCloudRestoreRecoveryPrefix)\(transactionID.uuidString)\(experimentalCloudRestoreTransportSuffix)"
        )
    }

    private static var experimentalCloudRestoreManifestURL: URL? {
        experimentalCloudRestoreDirectoryURL?
            .appendingPathComponent("CloudSyncRestoreRecovery.manifest.json")
    }

    private static func isValidExperimentalCloudRestoreBoundaryContext(
        _ context: ExperimentalCloudRestoreBoundaryContext
    ) -> Bool {
        guard let provider = CloudSyncProvider(rawValue: context.providerRawValue),
              provider.requiresAccountConnection,
              context.generation >= 0,
              (context.pendingIdentity?.utf8.count ?? 0)
                <= maximumExperimentalCloudRestoreIdentityBytes,
              context.outgoingProfileIDs.count <= ProfileManager.maximumProfiles,
              Set(context.outgoingProfileIDs).count
                == context.outgoingProfileIDs.count else {
            return false
        }
        return true
    }

    private static func experimentalCloudRestoreBoundaryAuthorityMatches(
        _ prepared: ExperimentalCloudRestoreBoundaryContext,
        _ committing: ExperimentalCloudRestoreBoundaryContext
    ) -> Bool {
        prepared.providerRawValue == committing.providerRawValue
            && prepared.generation == committing.generation
            && prepared.pendingIdentity == committing.pendingIdentity
            && prepared.outgoingProfileIDs == committing.outgoingProfileIDs
    }

    private static func boundedExperimentalCloudRestoreData(
        at url: URL,
        maximumBytes: Int
    ) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { handle.closeFile() }
        let data = handle.readData(ofLength: maximumBytes + 1)
        guard data.count <= maximumBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    private static func loadExperimentalCloudRestoreManifest()
        -> ExperimentalCloudRestoreManifestLoadResult {
        guard let url = experimentalCloudRestoreManifestURL else {
            return .unavailable("Application Support is unavailable")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .missing
        }
        let data: Data
        do {
            data = try boundedExperimentalCloudRestoreData(
                at: url,
                maximumBytes: maximumExperimentalCloudRestoreManifestBytes
            )
        } catch {
            return .unavailable(String(reflecting: type(of: error)))
        }
        let manifest: ExperimentalCloudRestoreRecoveryManifest
        do {
            manifest = try JSONDecoder().decode(
                ExperimentalCloudRestoreRecoveryManifest.self,
                from: data
            )
        } catch {
            return .invalid("manifest decode failed")
        }
        guard manifest.schemaVersion == 2 else {
            return .invalid("unsupported manifest schema")
        }
        switch (manifest.recoveryKind, manifest.accountBoundaryContext) {
        case (.ordinaryCloudRestore, nil):
            guard !manifest.hasCanonicalArchiveRecovery else {
                return .invalid("ordinary recovery claimed a canonical sidecar")
            }
        case (.accountBoundary, .some(let context)):
            guard isValidExperimentalCloudRestoreBoundaryContext(context) else {
                return .invalid("account-boundary context is invalid")
            }
        case (.ordinaryCloudRestore, .some), (.accountBoundary, nil):
            return .invalid("manifest kind and context disagree")
        }
        guard !manifest.hasCanonicalArchiveRecovery
                || manifest.hasMediaStateRecoveryTransaction else {
            return .invalid("canonical recovery is missing its media-state transaction")
        }
        if manifest.recoveryKind == .accountBoundary,
           manifest.hasCanonicalArchiveRecovery != manifest.hasMediaStateRecoveryTransaction {
            return .invalid("account-boundary media-state flags disagree")
        }
        if manifest.state == .commitAuthorized,
           manifest.recoveryKind != .accountBoundary {
            return .invalid("ordinary recovery cannot authorize an account-boundary commit")
        }
        let hasKeepLocalByteCount = manifest.keepLocalTransportPayloadByteCount != nil
        let hasKeepLocalDigest = manifest.keepLocalTransportPayloadSHA256 != nil
        guard hasKeepLocalByteCount == hasKeepLocalDigest else {
            return .invalid("keep-local payload ownership is incomplete")
        }
        if let byteCount = manifest.keepLocalTransportPayloadByteCount {
            guard manifest.recoveryKind == .accountBoundary,
                  byteCount > 0,
                  byteCount <= maximumExperimentalCloudSnapshotBytes,
                  let digest = manifest.keepLocalTransportPayloadSHA256,
                  digest.utf8.count <= 128,
                  manifest.accountBoundaryContext?.outgoingProfileIDs.isEmpty == true else {
                return .invalid("keep-local payload ownership is invalid")
            }
        }
        if manifest.state == .keepLocalWriteAuthorized,
           !manifest.hasKeepLocalTransportPayload {
            return .invalid("authorized keep-local recovery has no transport payload")
        }
        return .loaded(manifest)
    }

    private static func authorizedReplayDisposition(
        for context: ExperimentalCloudRestoreBoundaryContext
    ) -> AuthorizedAccountBoundaryReplayDisposition {
        guard let provider = CloudSyncProvider(rawValue: context.providerRawValue),
              provider.requiresAccountConnection else {
            return .invalid
        }
        let defaults = UserDefaults.standard
        let currentGeneration = defaults.integer(forKey: provider.accountGenerationKey)
        if currentGeneration > context.generation {
            return .supersededConnection(provider)
        }
        guard currentGeneration == context.generation else {
            return .invalid
        }

        let boundaryIsPending = defaults.bool(forKey: provider.accountBoundaryPendingKey)
        let parkedIdentity = defaults.string(forKey: provider.pendingAccountIdentityKey)
        let currentIdentity = defaults.string(forKey: provider.accountIdentityKey)
        let identityIsUnresolved = defaults.bool(forKey: provider.accountIdentityUnresolvedKey)
        let isFullyAdopted: Bool
        if let pendingIdentity = context.pendingIdentity {
            isFullyAdopted = !boundaryIsPending
                && parkedIdentity == nil
                && currentIdentity == pendingIdentity
                && !identityIsUnresolved
        } else {
            isFullyAdopted = !boundaryIsPending
                && parkedIdentity == nil
                && identityIsUnresolved
        }
        if isFullyAdopted {
            return .alreadyAdopted(provider)
        }

        let hasMatchingPendingEvidence: Bool
        if let pendingIdentity = context.pendingIdentity {
            hasMatchingPendingEvidence = parkedIdentity == pendingIdentity
                || currentIdentity == pendingIdentity
        } else {
            hasMatchingPendingEvidence = boundaryIsPending || identityIsUnresolved
        }
        guard (parkedIdentity == nil || parkedIdentity == context.pendingIdentity),
              hasMatchingPendingEvidence else {
            return .invalid
        }

#if canImport(UIKit)
        guard UIApplication.shared.isProtectedDataAvailable else {
            return .unavailable
        }
#endif
        guard CloudSyncTokenStore.hasToken(for: provider) else {
            return .invalid
        }
        return .adoptPending(provider)
    }

    private static func loadLegacyExperimentalCloudRestoreSnapshot()
        -> LegacyExperimentalCloudRestoreLoadResult {
        guard let url = legacyExperimentalCloudRestoreRecoveryURL else {
            return .unavailable("Application Support is unavailable")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .missing
        }
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else {
                return .invalid("legacy recovery is not a regular file")
            }
            if let fileSize = values.fileSize,
               fileSize > maximumExperimentalCloudSnapshotBytes {
                return .invalid("legacy recovery exceeds the cloud snapshot limit")
            }
            let data = try boundedExperimentalCloudRestoreData(
                at: url,
                maximumBytes: maximumExperimentalCloudSnapshotBytes
            )
            guard experimentalCloudSnapshotSchemaIsSupported(data) else {
                return .invalid("legacy recovery uses an unsupported schema")
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(BackupData.self, from: data)

            let safeSnapshot = decoded.redactedForExperimentalCloudSync()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let safeData = try encoder.encode(safeSnapshot)
            guard safeData.count <= maximumExperimentalCloudSnapshotBytes else {
                return .invalid("sanitized legacy recovery exceeds the cloud snapshot limit")
            }
            return .loaded(safeData)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            return .unavailable("protected data is unavailable")
        } catch {
            return .invalid("legacy recovery validation failed")
        }
    }

    private static func writeExperimentalCloudRestoreManifest(
        _ manifest: ExperimentalCloudRestoreRecoveryManifest
    ) throws {
        guard let url = experimentalCloudRestoreManifestURL else {
            throw CocoaError(.fileNoSuchFile)
        }
        let data = try JSONEncoder().encode(manifest)
        guard data.count <= maximumExperimentalCloudRestoreManifestBytes else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    private static func boundExperimentalCloudRestoreSnapshot(
        for manifest: ExperimentalCloudRestoreRecoveryManifest
    ) -> (url: URL, data: Data)? {
        guard let url = experimentalCloudRestoreRecoveryURL(
                transactionID: manifest.transactionID
              ),
              let ownershipURL = experimentalCloudRestoreOwnershipURL(
                transactionID: manifest.transactionID
              ),
              let data = try? boundedExperimentalCloudRestoreData(
                at: url,

                maximumBytes: maximumManualBackupFileBytes
              ),
              let ownershipData = try? boundedExperimentalCloudRestoreData(
                at: ownershipURL,
                maximumBytes: maximumExperimentalCloudRestoreOwnershipBytes
              ),
              let ownership = try? JSONDecoder().decode(
                ExperimentalCloudRestoreRecoveryOwnership.self,
                from: ownershipData
              ),
              ownership.validates(
                transactionID: manifest.transactionID,
                recoveryKind: manifest.recoveryKind,
                payload: data
              ) else {
            return nil
        }
        return (url, data)
    }

    private static func normalizedKeepLocalTransportPayload(from data: Data) throws -> Data {
        guard !data.isEmpty,
              data.count <= maximumManualBackupFileBytes,
              experimentalCloudSnapshotSchemaIsSupported(data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(BackupData.self, from: data)
        let safeSnapshot = decoded.redactedForExperimentalCloudSync(
            stripSkyStreamArchives: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let safeData = try encoder.encode(safeSnapshot)
        guard !safeData.isEmpty,
              safeData.count <= maximumExperimentalCloudSnapshotBytes else {
            throw BoundedURLSessionError.responseTooLarge(
                maximumBytes: maximumExperimentalCloudSnapshotBytes
            )
        }
        return safeData
    }

    private static func boundKeepLocalTransportPayload(
        for manifest: ExperimentalCloudRestoreRecoveryManifest
    ) -> Data? {
        guard manifest.hasKeepLocalTransportPayload,
              let url = experimentalCloudRestoreTransportURL(
                transactionID: manifest.transactionID
              ),
              let data = try? boundedExperimentalCloudRestoreData(
                at: url,
                maximumBytes: maximumExperimentalCloudSnapshotBytes
              ),
              manifest.validatesKeepLocalTransportPayload(data),
              experimentalCloudSnapshotSchemaIsSupported(data) else {
            return nil
        }
        return data
    }

    @MainActor
    func authorizedExperimentalCloudKeepLocalReplay()
        -> ExperimentalCloudKeepLocalReplay? {
        guard case .loaded(let manifest) = Self.loadExperimentalCloudRestoreManifest(),
              manifest.state == .keepLocalWriteAuthorized,
              activeExperimentalCloudRestoreTransactionID == manifest.transactionID,
              let context = manifest.accountBoundaryContext,
              let data = Self.boundKeepLocalTransportPayload(for: manifest),
              let footprint = experimentalCloudSnapshotFootprint(from: data) else {
            return nil
        }
        return ExperimentalCloudKeepLocalReplay(
            transactionID: manifest.transactionID,
            context: context,
            snapshot: ExperimentalCloudSnapshot(data: data, footprint: footprint)
        )
    }

    @MainActor
    func rebindAuthorizedExperimentalCloudKeepLocalReplay(
        providerRawValue: String,
        generation: Int,
        verifiedPendingIdentity: String
    ) -> ExperimentalCloudKeepLocalReplay? {
        guard !verifiedPendingIdentity.isEmpty,
              verifiedPendingIdentity.utf8.count
                <= Self.maximumExperimentalCloudRestoreIdentityBytes,
              case .loaded(var manifest) = Self.loadExperimentalCloudRestoreManifest(),
              manifest.state == .keepLocalWriteAuthorized,
              activeExperimentalCloudRestoreTransactionID == manifest.transactionID,
              let previousContext = manifest.accountBoundaryContext,
              previousContext.providerRawValue == providerRawValue,
              previousContext.pendingIdentity == verifiedPendingIdentity,
              previousContext.outgoingProfileIDs.isEmpty,
              generation >= previousContext.generation,
              let provider = CloudSyncProvider(rawValue: providerRawValue),
              provider.requiresAccountConnection,
              Self.boundKeepLocalTransportPayload(for: manifest) != nil else {
            return nil
        }

        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: provider.accountBoundaryPendingKey),
              defaults.integer(forKey: provider.accountGenerationKey) == generation,
              defaults.string(forKey: provider.pendingAccountIdentityKey)
                == verifiedPendingIdentity,
              CloudSyncTokenStore.hasToken(for: provider),
              defaults.synchronize() else {
            return nil
        }

        let reboundContext = ExperimentalCloudRestoreBoundaryContext(
            providerRawValue: providerRawValue,
            generation: generation,
            pendingIdentity: verifiedPendingIdentity,
            outgoingProfileIDs: []
        )
        guard Self.isValidExperimentalCloudRestoreBoundaryContext(reboundContext) else {
            return nil
        }
        if manifest.accountBoundaryContext != reboundContext {
            manifest.accountBoundaryContext = reboundContext
            do {
                try Self.writeExperimentalCloudRestoreManifest(manifest)
            } catch {
                Logger.shared.log(
                    "Could not rebind keep-local recovery to the verified account connection: \(error.localizedDescription)",
                    type: "CloudSync"
                )
                return nil
            }
        }
        return authorizedExperimentalCloudKeepLocalReplay()
    }

    private static func boundExperimentalCloudRestoreOwnershipIsValidForCleanup(
        _ manifest: ExperimentalCloudRestoreRecoveryManifest
    ) -> Bool {
        guard let recoveryURL = experimentalCloudRestoreRecoveryURL(
                transactionID: manifest.transactionID
              ),
              let ownershipURL = experimentalCloudRestoreOwnershipURL(
                transactionID: manifest.transactionID
              ) else {
            return false
        }
        let fileManager = FileManager.default
        let snapshotExists = fileManager.fileExists(atPath: recoveryURL.path)
        let ownershipExists = fileManager.fileExists(atPath: ownershipURL.path)
        if snapshotExists,
           boundExperimentalCloudRestoreSnapshot(for: manifest) == nil {
            return false
        }
        if manifest.hasKeepLocalTransportPayload,
           let transportURL = experimentalCloudRestoreTransportURL(
                transactionID: manifest.transactionID
           ),
           fileManager.fileExists(atPath: transportURL.path),
           boundKeepLocalTransportPayload(for: manifest) == nil {
            return false
        }
        if snapshotExists {
            return true
        }
        guard ownershipExists else { return true }
        guard let ownershipData = try? boundedExperimentalCloudRestoreData(
                at: ownershipURL,
                maximumBytes: maximumExperimentalCloudRestoreOwnershipBytes
              ),
              let ownership = try? JSONDecoder().decode(
                ExperimentalCloudRestoreRecoveryOwnership.self,
                from: ownershipData
              ) else {
            return false
        }
        return ownership.schemaVersion == 1
            && ownership.transactionID == manifest.transactionID
            && ownership.recoveryKind == manifest.recoveryKind
    }

    @MainActor
    func prepareExperimentalCloudRestoreRecovery(
        using snapshot: ExperimentalCloudSnapshot,
        accountBoundaryContext: ExperimentalCloudRestoreBoundaryContext? = nil,
        keepLocalTransportSnapshot: ExperimentalCloudSnapshot? = nil
    ) -> Bool {
        guard experimentalCloudRestoreRecoveryTask == nil,
              activeExperimentalCloudRestoreTransactionID == nil else {
            Logger.shared.log(
                "Refused to overwrite an unfinished cloud restore transaction",
                type: "CloudSync"
            )
            return false
        }

        switch Self.loadExperimentalCloudRestoreManifest() {
        case .loaded(let manifest) where manifest.state == .completed:
            activeExperimentalCloudRestoreTransactionID = manifest.transactionID
            guard durablyClearExperimentalCloudRestorePendingMirror(),
                  cleanupExperimentalCloudRestoreArtifacts(for: manifest) else {
                return false
            }
        case .missing:
            guard !UserDefaults.standard.bool(forKey: Self.experimentalCloudRestorePendingKey),
                  cleanupOrphanedExperimentalCloudRestoreArtifacts() else {
                Logger.shared.log(
                    "Refused to replace a cloud restore whose manifest is missing",
                    type: "CloudSync"
                )
                return false
            }
        case .loaded, .unavailable, .invalid:
            Logger.shared.log(
                "Refused to overwrite an unfinished or unreadable cloud restore transaction",
                type: "CloudSync"
            )
            return false
        }

        let keepLocalTransportPayload: Data?
        do {
            keepLocalTransportPayload = try keepLocalTransportSnapshot.map {
                try Self.normalizedKeepLocalTransportPayload(from: $0.data)
            }
        } catch {
            Logger.shared.log(
                "Refused an invalid keep-local transport recovery payload: \(error.localizedDescription)",
                type: "CloudSync"
            )
            return false
        }

        let transactionID = UUID()
        guard let url = Self.experimentalCloudRestoreRecoveryURL(transactionID: transactionID),
              let ownershipURL = Self.experimentalCloudRestoreOwnershipURL(
                transactionID: transactionID
              ),
              keepLocalTransportPayload == nil
                || Self.experimentalCloudRestoreTransportURL(transactionID: transactionID) != nil else {
            return false
        }
        let recoveryKind: ExperimentalCloudRestoreRecoveryKind = accountBoundaryContext == nil
            ? .ordinaryCloudRestore
            : .accountBoundary
        guard snapshot.data.count <= Self.maximumManualBackupFileBytes,
              accountBoundaryContext.map(Self.isValidExperimentalCloudRestoreBoundaryContext)
                ?? true,
              keepLocalTransportPayload == nil
                || (accountBoundaryContext?.outgoingProfileIDs.isEmpty == true) else {
            Logger.shared.log(
                "Refused an oversized or invalid cloud restore recovery point",
                type: "CloudSync"
            )
            return false
        }

        var intendsCanonicalArchiveRecovery = false
        var intendsMediaStateRecovery = false
#if os(iOS) || os(macOS)
        if #available(iOS 17.0, *) {
            intendsMediaStateRecovery = true
            intendsCanonicalArchiveRecovery = accountBoundaryContext != nil
        }
#else
        guard accountBoundaryContext == nil else {
            return false
        }
#endif
        var manifest = ExperimentalCloudRestoreRecoveryManifest(
            transactionID: transactionID,
            state: .preparing,
            accountBoundaryContext: accountBoundaryContext,
            hasCanonicalArchiveRecovery: intendsCanonicalArchiveRecovery,
            hasMediaStateRecoveryTransaction: intendsMediaStateRecovery,
            keepLocalTransportPayload: keepLocalTransportPayload
        )
        activeExperimentalCloudRestoreTransactionID = transactionID
        var manifestWasPersisted = false
        var mediaStateRecoveryWasAttempted = false
        do {
            try snapshot.data.write(to: url, options: [.atomic, .completeFileProtection])
            let ownership = ExperimentalCloudRestoreRecoveryOwnership(
                transactionID: transactionID,
                recoveryKind: recoveryKind,
                payload: snapshot.data
            )
            let ownershipData = try JSONEncoder().encode(ownership)
            try ownershipData.write(
                to: ownershipURL,
                options: [.atomic, .completeFileProtection]
            )
            if let keepLocalTransportPayload,
               let transportURL = Self.experimentalCloudRestoreTransportURL(
                    transactionID: transactionID
               ) {
                try keepLocalTransportPayload.write(
                    to: transportURL,
                    options: [.atomic, .completeFileProtection]
                )
            }

            try Self.writeExperimentalCloudRestoreManifest(manifest)
            manifestWasPersisted = true
            UserDefaults.standard.set(true, forKey: Self.experimentalCloudRestorePendingKey)
            guard UserDefaults.standard.synchronize() else {
                throw CocoaError(.fileWriteUnknown)
            }
#if os(iOS) || os(macOS)
            if #available(iOS 17.0, *) {
                mediaStateRecoveryWasAttempted = true
                if accountBoundaryContext != nil {
                    guard MediaStateSyncManager.shared
                        .prepareRemoteAccountBoundaryArchiveRecovery(transactionID: transactionID) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                } else {
                    guard MediaStateSyncManager.shared
                        .suspendMediaStateSyncForPreparedRecovery(transactionID: transactionID) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
            }
#endif
            manifest.state = .prepared
            try Self.writeExperimentalCloudRestoreManifest(manifest)
            return true
        } catch {

            var mediaStateReleaseSucceeded = !intendsMediaStateRecovery
#if os(iOS) || os(macOS)
            if mediaStateRecoveryWasAttempted, #available(iOS 17.0, *) {
                if intendsCanonicalArchiveRecovery {
                    mediaStateReleaseSucceeded = MediaStateSyncManager.shared
                        .completeRemoteAccountBoundaryArchiveRecovery(
                        transactionID: transactionID
                    )
                } else {
                    mediaStateReleaseSucceeded = MediaStateSyncManager.shared
                        .completeMediaStateSyncPreparedRecovery(transactionID: transactionID)
                }
            }
#endif
            if manifestWasPersisted {

                _ = discardPreparingExperimentalCloudRestore(
                    manifest,
                    mediaStateReleaseAlreadySucceeded: mediaStateReleaseSucceeded
                )
            } else {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: ownershipURL)
                if let transportURL = Self.experimentalCloudRestoreTransportURL(
                    transactionID: transactionID
                ) {
                    try? FileManager.default.removeItem(at: transportURL)
                }
                activeExperimentalCloudRestoreTransactionID = nil
            }
            Logger.shared.log(
                "Could not persist cloud restore recovery snapshot: \(error.localizedDescription)",
                type: "CloudSync"
            )
            return false
        }
    }

    @MainActor
    private func discardPreparingExperimentalCloudRestore(
        _ manifest: ExperimentalCloudRestoreRecoveryManifest,
        mediaStateReleaseAlreadySucceeded: Bool = false
    ) -> Bool {
        guard case .loaded(var current) = Self.loadExperimentalCloudRestoreManifest(),
              current.transactionID == manifest.transactionID,
              current.state == .preparing,
              activeExperimentalCloudRestoreTransactionID == current.transactionID else {
            return false
        }
        if current.hasMediaStateRecoveryTransaction,
           !mediaStateReleaseAlreadySucceeded,
           !releaseMediaStateRecoveryTransaction(for: current) {
            return false
        }
        guard durablyClearExperimentalCloudRestorePendingMirror() else {
            return false
        }
        current.state = .completed
        do {
            try Self.writeExperimentalCloudRestoreManifest(current)
        } catch {
            Logger.shared.log(
                "Could not abandon an incomplete cloud restore preparation: \(error.localizedDescription)",
                type: "CloudSync"
            )
            return false
        }
        return cleanupExperimentalCloudRestoreArtifacts(for: current)
    }

    @MainActor
    func authorizeExperimentalCloudKeepLocalWrite(
        context: ExperimentalCloudRestoreBoundaryContext
    ) -> Bool {
        guard case .loaded(var manifest) = Self.loadExperimentalCloudRestoreManifest(),
              manifest.state == .prepared,
              manifest.accountBoundaryContext == context,
              manifest.hasKeepLocalTransportPayload,
              Self.boundKeepLocalTransportPayload(for: manifest) != nil,
              activeExperimentalCloudRestoreTransactionID == manifest.transactionID else {
            return false
        }
        manifest.state = .keepLocalWriteAuthorized
        do {
            try Self.writeExperimentalCloudRestoreManifest(manifest)
            return true
        } catch {
            Logger.shared.log(
                "Could not authorize keep-local provider replay: \(error.localizedDescription)",
                type: "CloudSync"
            )
            return false
        }
    }

    @MainActor
    func authorizeExperimentalCloudRestoreCommit(
        context: ExperimentalCloudRestoreBoundaryContext
    ) -> Bool {
        guard case .loaded(var manifest) = Self.loadExperimentalCloudRestoreManifest(),
              manifest.state == .prepared || manifest.state == .keepLocalWriteAuthorized,
              let preparedContext = manifest.accountBoundaryContext,
              Self.experimentalCloudRestoreBoundaryAuthorityMatches(
                preparedContext,
                context
              ),
              Self.isValidExperimentalCloudRestoreBoundaryContext(context),
              activeExperimentalCloudRestoreTransactionID == manifest.transactionID else {
            return false
        }
        if manifest.state == .keepLocalWriteAuthorized {
            guard let provider = CloudSyncProvider(rawValue: context.providerRawValue),
                  UserDefaults.standard.bool(
                    forKey: provider.accountBoundaryPendingKey
                  ),
                  UserDefaults.standard.integer(
                    forKey: provider.accountGenerationKey
                  ) == context.generation,
                  UserDefaults.standard.string(
                    forKey: provider.pendingAccountIdentityKey
                  ) == context.pendingIdentity else {
                return false
            }
        }
        manifest.accountBoundaryContext = context
        manifest.state = .commitAuthorized
        do {
            try Self.writeExperimentalCloudRestoreManifest(manifest)
            return true
        } catch {
            Logger.shared.log(
                "Could not authorize the account-boundary recovery commit: \(error.localizedDescription)",
                type: "CloudSync"
            )
            return false
        }
    }

    @MainActor
    @discardableResult
    func completeExperimentalCloudRestoreRecovery() -> Bool {
        guard case .loaded(var manifest) = Self.loadExperimentalCloudRestoreManifest(),
              activeExperimentalCloudRestoreTransactionID == manifest.transactionID,
              manifest.state != .preparing,
              manifest.state != .keepLocalWriteAuthorized else {
            return false
        }
        if manifest.state == .commitAuthorized {
#if os(iOS) || os(macOS)
            guard let context = manifest.accountBoundaryContext,
                  completeAuthorizedAccountBoundary(context) else {
                Logger.shared.log(
                    "Authorized account-boundary recovery remains pending",
                    type: "CloudSync"
                )
                return false
            }
#else
            return false
#endif
        }
        guard durablyClearExperimentalCloudRestorePendingMirror() else {
            return false
        }
        if manifest.state != .completed {
            manifest.state = .completed
            do {
                try Self.writeExperimentalCloudRestoreManifest(manifest)
            } catch {
                Logger.shared.log(
                    "Could not mark cloud restore recovery complete: \(error.localizedDescription)",
                    type: "CloudSync"
                )
                return false
            }
        }
        return cleanupExperimentalCloudRestoreArtifacts(for: manifest)
    }

    @MainActor
    func recoverInterruptedExperimentalCloudRestoreIfNeeded() {
        guard experimentalCloudRestoreRecoveryTask == nil else { return }
        let defaults = UserDefaults.standard
        switch Self.loadExperimentalCloudRestoreManifest() {
        case .missing:
            if defaults.bool(forKey: Self.experimentalCloudRestorePendingKey) {
                switch Self.loadLegacyExperimentalCloudRestoreSnapshot() {
                case .loaded(let safeCloudData):
                    recoverLegacyExperimentalCloudRestore(safeCloudData)
                case .unavailable(let reason):
                    Logger.shared.log(
                        "Legacy cloud restore recovery is waiting for protected data (\(reason))",
                        type: "CloudSync"
                    )
                case .invalid(let reason):
                    Logger.shared.log(
                        "Legacy cloud restore recovery is blocked by an invalid snapshot (\(reason))",
                        type: "CloudSync"
                    )
                case .missing:
                    Logger.shared.log(
                        "Cloud restore recovery is blocked because both its manifest and legacy snapshot are missing",
                        type: "CloudSync"
                    )
                }
                return
            }
            if cleanupOrphanedExperimentalCloudRestoreArtifacts() {
                resumeSyncAfterExperimentalCloudRestoreRecovery()
            }
        case .unavailable(let reason):
            Logger.shared.log(
                "Cloud restore recovery is waiting for protected data (\(reason))",
                type: "CloudSync"
            )
        case .invalid(let reason):
            Logger.shared.log(
                "Cloud restore recovery is blocked by an invalid manifest (\(reason))",
                type: "CloudSync"
            )
        case .loaded(let manifest):
            if let activeExperimentalCloudRestoreTransactionID,
               activeExperimentalCloudRestoreTransactionID != manifest.transactionID {
                Logger.shared.log(
                    "Cloud restore recovery refused a mismatched active transaction",
                    type: "CloudSync"
                )
                return
            }
            activeExperimentalCloudRestoreTransactionID = manifest.transactionID
            switch manifest.state {
            case .preparing:

                if discardPreparingExperimentalCloudRestore(manifest) {
                    Logger.shared.log(
                        "Discarded an interrupted cloud restore preparation",
                        type: "CloudSync"
                    )
                }
            case .completed:
                guard durablyClearExperimentalCloudRestorePendingMirror() else { return }
                _ = cleanupExperimentalCloudRestoreArtifacts(for: manifest)
            case .commitAuthorized:

                if completeExperimentalCloudRestoreRecovery() {
                    Logger.shared.log(
                        "Finalized an interrupted committed account-boundary restore",
                        type: "CloudSync"
                    )
                }
            case .keepLocalWriteAuthorized:

                Logger.shared.log(
                    "Authorized keep-local cloud recovery is waiting for provider replay",
                    type: "CloudSync"
                )
            case .prepared:
                recoverPreparedExperimentalCloudRestore(manifest)
            }
        }
    }

    @MainActor
    private func recoverLegacyExperimentalCloudRestore(_ safeCloudData: Data) {
        guard experimentalCloudRestoreRecoveryTask == nil else { return }
        experimentalCloudRestoreRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.experimentalCloudRestoreRecoveryTask = nil }
            guard await self.restoreExperimentalCloudSnapshot(
                from: safeCloudData,
                preserveMediaState: false
            ) else {
                Logger.shared.log(
                    "Legacy cloud restore recovery remains pending",
                    type: "CloudSync"
                )
                return
            }

            guard self.durablyClearExperimentalCloudRestorePendingMirror() else {
                Logger.shared.log(
                    "Legacy cloud restore recovery could not durably commit",
                    type: "CloudSync"
                )
                return
            }
            guard self.cleanupOrphanedExperimentalCloudRestoreArtifacts() else {
                Logger.shared.log(
                    "Legacy cloud restore completed but its stale artifact could not be removed",
                    type: "CloudSync"
                )
                return
            }
            self.resumeSyncAfterExperimentalCloudRestoreRecovery()
            Logger.shared.log(
                "Recovered local state from the released cloud restore format",
                type: "CloudSync"
            )
        }
    }

    @MainActor
    private func recoverPreparedExperimentalCloudRestore(
        _ manifest: ExperimentalCloudRestoreRecoveryManifest
    ) {
        guard Self.boundExperimentalCloudRestoreSnapshot(for: manifest) != nil else {
            Logger.shared.log(
                "Prepared cloud restore recovery snapshot ownership is missing or invalid",
                type: "CloudSync"
            )
            return
        }
        experimentalCloudRestoreRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.experimentalCloudRestoreRecoveryTask = nil }
            let restored = await self.restorePreparedExperimentalCloudRestore(manifest)
            if restored, self.completeExperimentalCloudRestoreRecovery() {
                Logger.shared.log(
                    "Recovered local state after an interrupted cloud restore",
                    type: "CloudSync"
                )
            } else {
                Logger.shared.log(
                    "Interrupted cloud restore recovery remains pending",
                    type: "CloudSync"
                )
            }
        }
    }

    @MainActor
    private func restorePreparedExperimentalCloudRestore(
        _ manifest: ExperimentalCloudRestoreRecoveryManifest
    ) async -> Bool {
        guard let boundSnapshot = Self.boundExperimentalCloudRestoreSnapshot(
            for: manifest
        ) else {
            return false
        }
        switch manifest.recoveryKind {
        case .accountBoundary:
            guard manifest.accountBoundaryContext != nil else { return false }
            let restoredLocalState = await restoreBackup(from: boundSnapshot.url)
            guard restoredLocalState else { return false }
            guard manifest.hasCanonicalArchiveRecovery else {
                return true
            }
#if os(iOS) || os(macOS)
            if #available(iOS 17.0, *) {
                let restoredCanonicalArchive = MediaStateSyncManager.shared
                    .restoreRemoteAccountBoundaryArchiveRecovery(
                        transactionID: manifest.transactionID
                    )
                return restoredCanonicalArchive
            }
#endif
            return false
        case .ordinaryCloudRestore:
            return await restoreBackup(from: boundSnapshot.url)
        }
    }

    @MainActor
    func rollbackPreparedExperimentalCloudRestoreRecovery() async -> Bool {
        guard case .loaded(let manifest) = Self.loadExperimentalCloudRestoreManifest(),
              activeExperimentalCloudRestoreTransactionID == manifest.transactionID else {
            return false
        }
        if manifest.state == .commitAuthorized {
            return completeExperimentalCloudRestoreRecovery()
        }
        guard manifest.state == .prepared,
              Self.boundExperimentalCloudRestoreSnapshot(for: manifest) != nil else {
            return false
        }
        let restored = await restorePreparedExperimentalCloudRestore(manifest)
        guard restored else { return false }
        return completeExperimentalCloudRestoreRecovery()
    }

#if os(iOS) || os(macOS)
    @MainActor
    private func completeAuthorizedAccountBoundary(
        _ context: ExperimentalCloudRestoreBoundaryContext
    ) -> Bool {
        let disposition = Self.authorizedReplayDisposition(for: context)
        let identityPersisted: Bool
        switch disposition {
        case .adoptPending(let provider):
            let defaults = UserDefaults.standard
            if let pendingIdentity = context.pendingIdentity {
                defaults.set(pendingIdentity, forKey: provider.accountIdentityKey)
                defaults.removeObject(forKey: provider.accountIdentityUnresolvedKey)
            } else {
                defaults.removeObject(forKey: provider.accountIdentityKey)
                defaults.set(true, forKey: provider.accountIdentityUnresolvedKey)
            }
            defaults.removeObject(forKey: provider.pendingAccountIdentityKey)
            defaults.removeObject(forKey: provider.accountBoundaryPendingKey)
            identityPersisted = defaults.synchronize()
        case .alreadyAdopted:
            identityPersisted = UserDefaults.standard.synchronize()
        case .supersededConnection:

            identityPersisted = true
        case .unavailable, .invalid:
            return false
        }
        guard identityPersisted else { return false }

        if #available(iOS 17.0, *) {
            return MediaStateSyncManager.shared.finalizeMediaStateRemoteAccountBoundary()
        }
        return true
    }
#endif

    @MainActor
    private func durablyClearExperimentalCloudRestorePendingMirror() -> Bool {
        UserDefaults.standard.set(false, forKey: Self.experimentalCloudRestorePendingKey)
        guard UserDefaults.standard.synchronize() else {
            Logger.shared.log(
                "Could not durably clear the cloud restore pending mirror",
                type: "CloudSync"
            )
            return false
        }
        return true
    }

    @MainActor
    private func releaseMediaStateRecoveryTransaction(
        for manifest: ExperimentalCloudRestoreRecoveryManifest
    ) -> Bool {
        guard manifest.hasMediaStateRecoveryTransaction else { return true }
#if os(iOS) || os(macOS)
        if #available(iOS 17.0, *) {
            if manifest.hasCanonicalArchiveRecovery {
                return MediaStateSyncManager.shared
                    .completeRemoteAccountBoundaryArchiveRecovery(
                        transactionID: manifest.transactionID
                    )
            }
            return MediaStateSyncManager.shared
                .completeMediaStateSyncPreparedRecovery(
                    transactionID: manifest.transactionID
                )
        }
#endif
        return false
    }

    @MainActor
    private func cleanupExperimentalCloudRestoreArtifacts(
        for manifest: ExperimentalCloudRestoreRecoveryManifest
    ) -> Bool {
        guard case .loaded(let current) = Self.loadExperimentalCloudRestoreManifest(),
              current.transactionID == manifest.transactionID,
              current.state == .completed,
              Self.boundExperimentalCloudRestoreOwnershipIsValidForCleanup(manifest) else {
            return false
        }
        let fileManager = FileManager.default
        for url in [
            Self.experimentalCloudRestoreRecoveryURL(transactionID: manifest.transactionID),
            Self.experimentalCloudRestoreOwnershipURL(transactionID: manifest.transactionID),
            Self.experimentalCloudRestoreTransportURL(transactionID: manifest.transactionID)
        ].compactMap({ $0 }) where fileManager.fileExists(atPath: url.path) {
            do {
                try fileManager.removeItem(at: url)
            } catch {
                Logger.shared.log(
                    "Could not remove protected cloud restore recovery artifact: \(error.localizedDescription)",
                    type: "CloudSync"
                )
                return false
            }
        }
        if manifest.hasMediaStateRecoveryTransaction,
           !releaseMediaStateRecoveryTransaction(for: manifest) {
            Logger.shared.log(
                "Could not complete the bound media-state recovery transaction",
                type: "CloudSync"
            )
            return false
        }
        guard let manifestURL = Self.experimentalCloudRestoreManifestURL else { return false }
        do {
            if fileManager.fileExists(atPath: manifestURL.path) {
                try fileManager.removeItem(at: manifestURL)
            }
        } catch {
            Logger.shared.log(
                "Could not remove completed cloud restore manifest: \(error.localizedDescription)",
                type: "CloudSync"
            )
            return false
        }
        activeExperimentalCloudRestoreTransactionID = nil
        resumeSyncAfterExperimentalCloudRestoreRecovery()
        return true
    }

    @MainActor
    private func cleanupOrphanedExperimentalCloudRestoreArtifacts() -> Bool {
        guard case .missing = Self.loadExperimentalCloudRestoreManifest(),
              !UserDefaults.standard.bool(forKey: Self.experimentalCloudRestorePendingKey) else {
            return false
        }
        let fileManager = FileManager.default
        var succeeded = true
        guard let directory = Self.experimentalCloudRestoreDirectoryURL else {
            return false
        }
        let urls: [URL]
        do {
            urls = try fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil
            )
        } catch {
            Logger.shared.log(
                "Could not enumerate orphaned cloud restore recovery artifacts: \(error.localizedDescription)",
                type: "CloudSync"
            )
            return false
        }
        for url in urls {
            let name = url.lastPathComponent
            let isLegacy = name == Self.legacyExperimentalCloudRestoreRecoveryFilename
            let isBoundRecovery = name.hasPrefix(Self.experimentalCloudRestoreRecoveryPrefix)
                && name.hasSuffix(Self.experimentalCloudRestoreRecoverySuffix)
                && name != "CloudSyncRestoreRecovery.manifest.json"
            guard isLegacy || isBoundRecovery else { continue }
            do {
                try fileManager.removeItem(at: url)
            } catch {
                succeeded = false
                Logger.shared.log(
                    "Could not remove orphaned cloud restore recovery artifact: \(error.localizedDescription)",
                    type: "CloudSync"
                )
            }
        }
#if os(iOS) || os(macOS)
        if #available(iOS 17.0, *),
           !MediaStateSyncManager.shared.completeRemoteAccountBoundaryArchiveRecovery(
                transactionID: nil
           ) {
            succeeded = false
        }
#endif
        return succeeded
    }

    @MainActor
    private func resumeSyncAfterExperimentalCloudRestoreRecovery() {
        if #available(iOS 17.0, tvOS 17.0, *) {
            MediaStateSyncBootstrap.resumeAfterAccountBoundaryRecovery()
        }
        NotificationCenter.default.post(
            name: .experimentalCloudRestoreRecoveryDidComplete,
            object: nil
        )
    }

private struct ScopedSettingsDefaults {

    var appliesProfileScopedWrites = true

    var appliesServicesScopedWrites = true

    var decodedTopLevelSettingKeys: Set<String>? = nil

    var allTopLevelSettingsWereCaptured = true

    private func store(_ key: String) -> UserDefaults {
        ProfileSettingsStore.store(for: key)
    }

    private func canWrite(_ key: String) -> Bool {
        if let decodedTopLevelSettingKeys,
           !BackupData.topLevelSettingIsAuthoritative(
                storageKey: key,
                decodedWireKeys: decodedTopLevelSettingKeys,
                allSettingsWereCaptured: allTopLevelSettingsWereCaptured
           ) {
            return false
        }
        switch LunaSettingsRegistry.scope(for: key) {
        case .profile: return appliesProfileScopedWrites
        case .services: return appliesServicesScopedWrites
        case .device: return true
        }
    }

    func set(_ value: Any?, forKey key: String) {
        guard canWrite(key) else { return }
        store(key).set(value, forKey: key)
    }
    func removeObject(forKey key: String) {
        guard canWrite(key) else { return }
        store(key).removeObject(forKey: key)
    }
    func object(forKey key: String) -> Any? { store(key).object(forKey: key) }
    func string(forKey key: String) -> String? { store(key).string(forKey: key) }
    func bool(forKey key: String) -> Bool { store(key).bool(forKey: key) }
    func integer(forKey key: String) -> Int { store(key).integer(forKey: key) }
    func double(forKey key: String) -> Double { store(key).double(forKey: key) }
    func data(forKey key: String) -> Data? { store(key).data(forKey: key) }
    func stringArray(forKey key: String) -> [String]? { store(key).stringArray(forKey: key) }

    func dictionaryRepresentation() -> [String: Any] {
        ProfileSettingsStore.active.dictionaryRepresentation()
    }
}

    private func gatherBackupData(
        useSafeCloudSkyStreamSnapshot: Bool = false,
        includePrivateCloudRecoveryPayloads: Bool = false
    ) throws -> BackupData {

        guard let captureContext = backupCaptureContext() else {
            Logger.shared.log(
                "BackupManager: refused to export an unreadable profile roster",
                type: "Error"
            )
            throw BackupCreationError.profileRosterUnreadable
        }
        let capturedScope = captureContext.scope
        let activeProfileID = capturedScope.profileID
        let userDefaults = ScopedSettingsDefaults()

        var accentColorData: Data?
        if let colorData = userDefaults.data(forKey: "accentColor") {
            accentColorData = colorData
        }
        let settingsGradientColor = userDefaults.data(forKey: "eclipseThemeGradientColor")

        let selectedAppearance = BackupData.sanitizedAppearance(userDefaults.string(forKey: "selectedAppearance"))
        let enableSubtitlesByDefault = userDefaults.bool(forKey: "enableSubtitlesByDefault")
        let defaultSubtitleLanguage = userDefaults.string(forKey: "defaultSubtitleLanguage") ?? "en"
        let playerSubtitleAppearanceEnabled: Bool
        if userDefaults.object(forKey: "playerSubtitleAppearanceEnabled") == nil {
            playerSubtitleAppearanceEnabled = userDefaults.object(forKey: "enableVLCSubtitleEditMenu") as? Bool ?? true
        } else {
            playerSubtitleAppearanceEnabled = userDefaults.bool(forKey: "playerSubtitleAppearanceEnabled")
        }

        let preferredAutoAudioLanguage = userDefaults.string(forKey: "preferredAutoAudioLanguage") ?? "en"
        let preferredAnimeAudioLanguage = userDefaults.string(forKey: "preferredAnimeAudioLanguage") ?? "en"
        let inAppPlayer = PlaybackEngine.selected(
            persistedEngine: userDefaults.string(forKey: PlaybackEngine.defaultsKey),
            legacyInAppPlayer: userDefaults.object(forKey: "inAppPlayer") as? String,
            deviceFamily: .current
        ).rawValue
        let tmdbLanguage = userDefaults.string(forKey: "tmdbLanguage") ?? "en-US"
        let localNotificationSubscriptions = BackupData.sanitizedLocalNotificationSubscriptions(
            userDefaults.string(forKey: "localNotificationSubscriptions")
        )
        let localNotificationEpisodeReminders = BackupData.sanitizedLocalNotificationEpisodeReminders(
            userDefaults.string(forKey: "localNotificationEpisodeReminders")
        )
        let localNotificationEpisodeLeadTime = BackupData.sanitizedLocalNotificationEpisodeLeadTime(
            userDefaults.object(forKey: "localNotificationEpisodeLeadTime") as? Int
        )
        let localNotificationSeasonLeadTime = BackupData.sanitizedLocalNotificationSeasonLeadTime(
            userDefaults.object(forKey: "localNotificationSeasonLeadTime") as? Int
        )
        let localNotificationIncludeAnimeSpecials = userDefaults.object(forKey: "localNotificationIncludeAnimeSpecials") as? Bool

        let defaultPlaybackSpeed = BackupData.sanitizedDefaultPlaybackSpeed(
            userDefaults.double(forKey: "defaultPlaybackSpeed")
        )
        let holdSpeedPlayer = BackupData.sanitizedHoldSpeedPlayer(
            userDefaults.double(forKey: "holdSpeedPlayer")
        )
        let externalPlayer = userDefaults.string(forKey: "externalPlayer") ?? "none"
        let preferDownloadedMedia = userDefaults.bool(forKey: "preferDownloadedMedia")
        let alwaysLandscape = userDefaults.bool(forKey: "alwaysLandscape")
        let playerPlaybackLockEnabled = PlayerPlaybackLockSettings.isEnabled()
        let aniSkipEnabled = userDefaults.object(forKey: "aniSkipEnabled") == nil ? true : userDefaults.bool(forKey: "aniSkipEnabled")
        let introDBEnabled = userDefaults.object(forKey: "introDBEnabled") == nil ? true : userDefaults.bool(forKey: "introDBEnabled")
        let introDBAppEnabled = userDefaults.object(forKey: "introDBAppEnabled") == nil ? true : userDefaults.bool(forKey: "introDBAppEnabled")
        let aniSkipAutoSkip = userDefaults.bool(forKey: "aniSkipAutoSkip")
        let skip85sEnabled = userDefaults.bool(forKey: "skip85sEnabled")
        let skip85sAlwaysVisible = userDefaults.bool(forKey: "skip85sAlwaysVisible")
        let showNextEpisodeButton = userDefaults.object(forKey: "showNextEpisodeButton") == nil ? true : userDefaults.bool(forKey: "showNextEpisodeButton")
        let showEpisodeBrowserButton = userDefaults.object(forKey: "showEpisodeBrowserButton") == nil
            ? (userDefaults.object(forKey: "showVLCEpisodeBrowserButton") as? Bool ?? true)
            : userDefaults.bool(forKey: "showEpisodeBrowserButton")
        let showPlayerServicesButton = PlayerServicesButtonSettings.isEnabled()
        let showNextEpisodePosterButton = userDefaults.bool(forKey: "showNextEpisodePosterButton")
        let nextEpisodeThreshold = BackupData.sanitizedNextEpisodeThreshold(
            userDefaults.double(forKey: "nextEpisodeThreshold")
        )
        let nextEpisodeSkipFillerEnabled = NextEpisodeFillerSettings.isEnabled()
        let playerBrightnessGestureEnabled = userDefaults.object(forKey: "playerBrightnessGestureEnabled") == nil
            ? (userDefaults.object(forKey: "vlcBrightnessGestureEnabled") as? Bool ?? false)
            : userDefaults.bool(forKey: "playerBrightnessGestureEnabled")
        let playerVolumeGestureEnabled = userDefaults.object(forKey: "playerVolumeGestureEnabled") == nil
            ? (userDefaults.object(forKey: "vlcVolumeGestureEnabled") as? Bool ?? false)
            : userDefaults.bool(forKey: "playerVolumeGestureEnabled")
        let playerTwoFingerTapPlayPauseEnabled: Bool
        if userDefaults.object(forKey: "playerTwoFingerTapPlayPauseEnabled") == nil {
            playerTwoFingerTapPlayPauseEnabled = userDefaults.object(forKey: "mpvTwoFingerTapEnabled") as? Bool ?? true
        } else {
            playerTwoFingerTapPlayPauseEnabled = userDefaults.bool(forKey: "playerTwoFingerTapPlayPauseEnabled")
        }
        let playerCenterTapPlayPauseEnabled = userDefaults.object(forKey: "playerCenterTapPlayPauseEnabled") == nil ? true : userDefaults.bool(forKey: "playerCenterTapPlayPauseEnabled")
        let playerDoubleTapSeekEnabled = userDefaults.object(forKey: "playerDoubleTapSeekEnabled") == nil
            ? (userDefaults.object(forKey: "vlcDoubleTapSeekEnabled") as? Bool ?? true)
            : userDefaults.bool(forKey: "playerDoubleTapSeekEnabled")
        let savedDoubleTapSeekSeconds = userDefaults.object(forKey: "playerDoubleTapSeekSeconds") == nil
            ? userDefaults.double(forKey: "vlcDoubleTapSeekSeconds")
            : userDefaults.double(forKey: "playerDoubleTapSeekSeconds")
        let playerDoubleTapSeekSeconds = BackupData.sanitizedPlayerDoubleTapSeekSeconds(
            savedDoubleTapSeekSeconds
        )
        let playerOpenSubtitlesEnabled = userDefaults.object(forKey: "playerOpenSubtitlesEnabled") == nil
            ? (userDefaults.object(forKey: "vlcOpenSubtitlesEnabled") as? Bool ?? false)
            : userDefaults.bool(forKey: "playerOpenSubtitlesEnabled")
        let playerOpenSubtitlesAutoFallbackEnabled = userDefaults.object(forKey: "playerOpenSubtitlesAutoFallbackEnabled") == nil
            ? (userDefaults.object(forKey: "vlcOpenSubtitlesAutoFallbackEnabled") as? Bool ?? true)
            : userDefaults.bool(forKey: "playerOpenSubtitlesAutoFallbackEnabled")
        let playerPerformanceOverlayEnabled = false
        let mpvForegroundFPS = userDefaults.integer(forKey: "mpvForegroundFPS") == 60 ? 60 : 30
        let mpvRenderBackend = BackupData.sanitizedMPVRenderBackend(userDefaults.string(forKey: "mpvRenderBackend"))
        let mpvMetalQualityProfile = BackupData.sanitizedMPVMetalQualityProfile(userDefaults.string(forKey: "mpvMetalQualityProfile"))
        let mpvUpscalingMode = BackupData.sanitizedMPVUpscalingMode(userDefaults.string(forKey: "mpvUpscalingMode"))
        let mpvNeuralUpscaler = BackupData.sanitizedMPVNeuralUpscaler(userDefaults.string(forKey: "mpvNeuralUpscaler"))
        let mpvNeuralUpscalerTV = BackupData.sanitizedMPVNeuralUpscaler(userDefaults.string(forKey: "mpvNeuralUpscalerTV"))
        let mpvPlayerSkin = BackupData.sanitizedMPVPlayerSkin(userDefaults.string(forKey: MPVPlayerSkinSettings.skinKey))
        let mpvPlayerSkinCustomPrimaryColor = userDefaults.data(forKey: MPVPlayerSkinSettings.customPrimaryColorKey)
        let mpvPlayerSkinCustomSecondaryColor = userDefaults.data(forKey: MPVPlayerSkinSettings.customSecondaryColorKey)
        let mpvPlayerSkinAnimationsEnabled = MPVPlayerSkinSettings.animationsEnabled()
        let mpvPlayerSkinTintControlsOnly = MPVPlayerSkinSettings.tintControlsOnly()
        let mpvPictureInPictureEnabled = userDefaults.object(forKey: "mpvPictureInPictureEnabled") as? Bool ?? true
        let mpvAppExitPictureInPictureEnabled = userDefaults.bool(forKey: "mpvAppExitPictureInPictureEnabled")
        let mpvHDRMode = MPVHDRMode(rawValue: userDefaults.string(forKey: "mpvHDRMode") ?? MPVHDRMode.defaultMode.rawValue)?.rawValue ?? MPVHDRMode.defaultMode.rawValue
        let mpvSurroundSoundEnabled = userDefaults.object(forKey: "mpvSurroundSoundEnabled") == nil ? true : userDefaults.bool(forKey: "mpvSurroundSoundEnabled")
        let mpvDolbyAtmosEnabled = userDefaults.object(forKey: "mpvDolbyAtmosEnabled") == nil ? true : userDefaults.bool(forKey: "mpvDolbyAtmosEnabled")
        let mpvDolbyVisionEnabled = userDefaults.object(forKey: "mpvDolbyVisionEnabled") == nil ? true : userDefaults.bool(forKey: "mpvDolbyVisionEnabled")
        let smartInAppPlayerChoosingEnabled = false
        ExperimentalFeatureState.registerDefaults()
        let experimentalFeaturesEnabled = userDefaults.bool(forKey: ExperimentalFeatureState.enabledKey)
        let experimentalFeaturesLastChangedAt = BackupData.sanitizedExperimentalFeaturesLastChangedAt(
            userDefaults.double(forKey: ExperimentalFeatureState.lastChangedAtKey)
        )
        let experimentalMPVPreloadEnabled = userDefaults.bool(forKey: ExperimentalFeatureState.mpvPreloadEnabledKey)
        let experimentalMPVSmoothTransitionEnabled = userDefaults.bool(forKey: ExperimentalFeatureState.mpvSmoothTransitionEnabledKey)
        let experimentalMPVPreloadCellularEnabled = userDefaults.bool(forKey: ExperimentalFeatureState.mpvPreloadCellularEnabledKey)
        let experimentalMPVPreloadWifiLimitMB = ExperimentalFeatureState.resolvedMPVPreloadWifiLimitMB(userDefaults.integer(forKey: ExperimentalFeatureState.mpvPreloadWifiLimitMBKey))
        let experimentalMPVPreloadCellularLimitMB = ExperimentalFeatureState.resolvedMPVPreloadCellularLimitMB(userDefaults.integer(forKey: ExperimentalFeatureState.mpvPreloadCellularLimitMBKey))
        let experimentalMPVShowRemainingTime = userDefaults.bool(forKey: ExperimentalFeatureState.mpvShowRemainingTimeKey)
        let experimentalMPVPreciseProgress = userDefaults.bool(forKey: ExperimentalFeatureState.mpvPreciseProgressKey)
        let experimentalMPVIgnoreSpecialSubtitleStyles = userDefaults.bool(forKey: ExperimentalFeatureState.mpvIgnoreSpecialSubtitleStylesKey)
        let experimentalMPVPreloadAutoClear = userDefaults.bool(forKey: ExperimentalFeatureState.mpvPreloadAutoClearKey)

        let subtitleForegroundColor = userDefaults.data(forKey: "subtitles_foregroundColor")
        let subtitleStrokeColor = userDefaults.data(forKey: "subtitles_strokeColor")
        let subtitleStrokeWidth = BackupData.sanitizedSubtitleStrokeWidth(
            userDefaults.double(forKey: "subtitles_strokeWidth")
        )
        let subtitleFontSize = BackupData.sanitizedSubtitleFontSize(
            userDefaults.double(forKey: "subtitles_fontSize")
        )
        let subtitleVerticalOffset: Double
        if userDefaults.object(forKey: "playerSubtitleOverlayBottomConstant") != nil {
            subtitleVerticalOffset = BackupData.sanitizedSubtitleVerticalOffset(
                userDefaults.double(forKey: "playerSubtitleOverlayBottomConstant")
            )
        } else if userDefaults.object(forKey: "vlcSubtitleOverlayBottomConstant") != nil {
            subtitleVerticalOffset = BackupData.sanitizedSubtitleVerticalOffset(
                userDefaults.double(forKey: "vlcSubtitleOverlayBottomConstant")
            )
        } else {
            subtitleVerticalOffset = -6.0
        }
        let subtitlesVisible = userDefaults.bool(forKey: "subtitles_isVisible")

        let hideSplashScreen = userDefaults.bool(forKey: "hideSplashScreen")
        let modeSwitchAnimationEnabled = ModeSwitchAnimationSettings.isEnabled()
        let seasonMenu = MediaDetailPlatformDefaults.usesCompactSeasonMenu()
        let horizontalEpisodeList = MediaDetailPlatformDefaults.usesHorizontalEpisodes()
        let mediaDetailTitleArtworkEnabled = MediaDetailTitleArtworkSettings.isEnabled()
        let mediaDetailAlternatePosterEnabled = MediaDetailAlternatePosterSettings.isEnabled()
        let mediaDetailSimilarTitlesEnabled = MediaDetailSimilarTitlesSettings.isEnabled()
        let homeAnimatedBackgroundEnabled = AmbientBackgroundSettings.isEnabled()
        let homeAnimatedBackgroundQuality = BackupData.sanitizedAmbientBackgroundQuality(userDefaults.string(forKey: AmbientBackgroundQuality.storageKey))
        let homeAnimatedBackgroundFrameRate = BackupData.sanitizedAmbientBackgroundFrameRate(userDefaults.string(forKey: AmbientBackgroundFrameRate.storageKey))
        let appPerformanceOverlayEnabled = AppPerformanceOverlaySettings.isEnabled()
        let experimentalMediaDesignPreset = BackupData.sanitizedExperimentalMediaDesignPreset(userDefaults.string(forKey: ExperimentalMediaDesignPreset.storageKey))
        let experimentalHeroBleedLevel = BackupData.sanitizedExperimentalHeroBleedLevel(userDefaults.string(forKey: ExperimentalHeroBleedLevel.storageKey))
        let experimentalMultiGradientPalette = BackupData.sanitizedExperimentalMultiGradientPalette(userDefaults.string(forKey: ExperimentalMultiGradientPalette.storageKey))
        let experimentalHeroHeightScale = BackupData.sanitizedExperimentalHeroHeightScale(BackupData.optionalDouble(from: userDefaults.object(forKey: ExperimentalVisualTuning.heroHeightScaleKey), defaultValue: ExperimentalVisualTuning.defaultHeroHeightScale))
        let experimentalHeroBleedStrength = BackupData.sanitizedExperimentalHeroBleedStrength(BackupData.optionalDouble(from: userDefaults.object(forKey: ExperimentalVisualTuning.heroBleedStrengthKey), defaultValue: ExperimentalVisualTuning.defaultHeroBleedStrength))
        let experimentalHeroFadeDistanceScale = BackupData.sanitizedExperimentalHeroFadeDistanceScale(BackupData.optionalDouble(from: userDefaults.object(forKey: ExperimentalVisualTuning.heroFadeDistanceScaleKey), defaultValue: ExperimentalVisualTuning.defaultHeroFadeDistanceScale))
        let experimentalSectionSpacingScale = BackupData.sanitizedExperimentalSectionSpacingScale(BackupData.optionalDouble(from: userDefaults.object(forKey: ExperimentalVisualTuning.sectionSpacingScaleKey), defaultValue: ExperimentalVisualTuning.defaultSectionSpacingScale))
        let experimentalCardRadiusScale = BackupData.sanitizedExperimentalCardRadiusScale(BackupData.optionalDouble(from: userDefaults.object(forKey: ExperimentalVisualTuning.cardRadiusScaleKey), defaultValue: ExperimentalVisualTuning.defaultCardRadiusScale))
        let experimentalMediaCardScale = BackupData.sanitizedExperimentalMediaCardScale(BackupData.optionalDouble(from: userDefaults.object(forKey: ExperimentalVisualTuning.mediaCardScaleKey), defaultValue: ExperimentalVisualTuning.defaultMediaCardScale))
        let experimentalGlassStrength = BackupData.sanitizedExperimentalGlassStrength(BackupData.optionalDouble(from: userDefaults.object(forKey: ExperimentalVisualTuning.glassStrengthKey), defaultValue: ExperimentalVisualTuning.defaultGlassStrength))
        let experimentalGradientBaseDarkness = BackupData.sanitizedExperimentalGradientBaseDarkness(BackupData.optionalDouble(from: userDefaults.object(forKey: ExperimentalVisualTuning.gradientBaseDarknessKey), defaultValue: ExperimentalVisualTuning.defaultGradientBaseDarkness))
        let experimentalGradientAccentIntensity = BackupData.sanitizedExperimentalGradientAccentIntensity(BackupData.optionalDouble(from: userDefaults.object(forKey: ExperimentalVisualTuning.gradientAccentIntensityKey), defaultValue: ExperimentalVisualTuning.defaultGradientAccentIntensity))
        let experimentalGradientScrollMotion = BackupData.sanitizedExperimentalGradientScrollMotion(BackupData.optionalDouble(from: userDefaults.object(forKey: ExperimentalVisualTuning.gradientScrollMotionKey), defaultValue: ExperimentalVisualTuning.defaultGradientScrollMotion))
        let experimentalGradientUseCustomColors = userDefaults.bool(forKey: ExperimentalVisualTuning.gradientUseCustomColorsKey)
        let experimentalGradientColorA = userDefaults.data(forKey: ExperimentalVisualTuning.gradientColorAKey)
        let experimentalGradientColorB = userDefaults.data(forKey: ExperimentalVisualTuning.gradientColorBKey)
        let experimentalGradientColorC = userDefaults.data(forKey: ExperimentalVisualTuning.gradientColorCKey)
        let atmosphereStyle = BackupData.sanitizedAtmosphereStyle(userDefaults.string(forKey: "atmosphereStyle"))
        let atmosphereSolidColorSource = BackupData.sanitizedAtmosphereSolidColorSource(userDefaults.string(forKey: "atmosphereSolidColorSource"))
        let atmosphereSolidColor = userDefaults.data(forKey: "atmosphereSolidColor")
        let mediaDetailElementOrder = BackupData.sanitizedMediaDetailElementOrder(userDefaults.string(forKey: MediaDetailElement.orderStorageKey))
        let mediaDetailHiddenElements = MediaDetailElement.rawValue(for: MediaDetailElement.hiddenElements())
        let mediaColumnsPortrait = userDefaults.object(forKey: "mediaColumnsPortrait") != nil ? userDefaults.integer(forKey: "mediaColumnsPortrait") : 3
        let mediaColumnsLandscape = userDefaults.object(forKey: "mediaColumnsLandscape") != nil ? userDefaults.integer(forKey: "mediaColumnsLandscape") : 5

        let autoClearCacheEnabled = userDefaults.bool(forKey: "autoClearCacheEnabled")
        let autoClearCacheThresholdMB = BackupData.sanitizedAutoClearCacheThresholdMB(
            userDefaults.double(forKey: "autoClearCacheThresholdMB")
        )
        let highQualityThreshold = BackupData.sanitizedHighQualityThreshold(
            userDefaults.object(forKey: "highQualityThreshold") as? Double
        )
        let backgroundHLSPipelineEnabled = userDefaults.bool(forKey: "backgroundHLSPipelineEnabled")
        let autoUpdateServicesEnabled = userDefaults.object(forKey: "autoUpdateServicesEnabled") == nil ? true : userDefaults.bool(forKey: "autoUpdateServicesEnabled")
        let servicesAutoModeEnabled = AutoModeSettings.isEnabled()
        let servicesAutoSelectEpisodesEnabled = userDefaults.bool(forKey: "servicesAutoSelectEpisodesEnabled")
        let servicesAutoModeErrorIntelligenceEnabled = AutoModeErrorIntelligenceSettings.isEnabled()
        let servicesAutoModeSourceIds = BackupData.sanitizedStringList(userDefaults.stringArray(forKey: "servicesAutoModeSourceIds"))
        let servicesAutoModeSourceOrderIds = BackupData.sanitizedStringList(userDefaults.stringArray(forKey: "servicesAutoModeSourceOrderIds"))
        let servicesAutoModeQualityPreference = AutoModeQualityPreference.sanitizedRawValue(userDefaults.string(forKey: AutoModeQualityPreference.storageKey))
        let servicesResultMinimumSimilarity = ServicesResultRankingSettings.minimumSimilarity()
        let servicesDropMismatchedResults = ServicesResultRankingSettings.dropsMismatchedResults()
        let servicesStremioStyleSheetEnabled = ServicesSheetPresentationSettings.usesStremioStyle()
        let servicesIncludedStreamLanguages = StreamLanguageFilter.includedLanguages()
        let servicesHiddenStreamLanguages = StreamLanguageFilter.hiddenLanguages()
        let servicesHideStreamsWithoutLanguageData = StreamLanguageFilter.hidesStreamsWithoutLanguageData()
        let servicesAssumeOriginalAudio = StreamLanguageFilter.assumesOriginalAudio()
        let servicesTreatDubbedAnimeAsEnglish = StreamLanguageFilter.treatsDubbedAnimeAsEnglish()
        let servicesHiddenStreamQualities = StreamLanguageFilter.hiddenQualityHeights()
        let servicesHideStreamsWithoutDetectedQuality = StreamLanguageFilter.hidesStreamsWithoutDetectedQuality()
        let servicesExtraRulesSourceIds = StreamLanguageFilter.extraRulesSourceIds()
        let githubReleaseAutoCheckEnabled = userDefaults.object(forKey: "githubReleaseAutoCheckEnabled") == nil ? true : userDefaults.bool(forKey: "githubReleaseAutoCheckEnabled")
        let githubReleaseUpdateAvailable = userDefaults.bool(forKey: "githubReleaseUpdateAvailable")
        let githubReleaseLatestVersion = userDefaults.string(forKey: "githubReleaseLatestVersion") ?? ""
        let githubReleaseURL = userDefaults.string(forKey: "githubReleaseURL") ?? ""
        let githubReleaseShowAlertPending = userDefaults.bool(forKey: "githubReleaseShowAlertPending")
        let githubReleaseLastPromptedVersion = userDefaults.string(forKey: "githubReleaseLastPromptedVersion") ?? ""
        let filterHorrorContent = userDefaults.bool(forKey: "filterHorror")
        let selectedSimilarityAlgorithm = BackupData.sanitizedSimilarityAlgorithm(userDefaults.string(forKey: "selectedSimilarityAlgorithm"))

        let searchHistory: BackupSearchHistory
        if let historyData = userDefaults.data(forKey: "searchHistory") {
            if let decoded = BackupSearchHistory.decodedQueries(from: historyData) {
                searchHistory = BackupSearchHistory(queries: decoded, wasCaptured: true)
            } else {
                searchHistory = BackupSearchHistory()
            }
        } else {
            searchHistory = BackupSearchHistory(wasCaptured: true)
        }

        let libraryManager = LibraryManager.shared
        let activeCollections = libraryManager.collections(forProfile: activeProfileID)

        let progressManager = ProgressManager.shared
        let activeProgress = progressManager.progressData(forProfile: activeProfileID)
        let activeRatings = UserRatingManager.shared.ratingsAndNotes(forProfile: activeProfileID)

        var unreadableCompatibilityDomains: [String] = []
        if activeCollections == nil { unreadableCompatibilityDomains.append("library") }
        if activeProgress == nil { unreadableCompatibilityDomains.append("progress") }
        if activeRatings == nil { unreadableCompatibilityDomains.append("ratings") }
        guard unreadableCompatibilityDomains.isEmpty,
              let activeCollections,
              let activeProgress,
              let activeRatings
              else {
            Logger.shared.log(
                "BackupManager: refused to export unreadable active-profile legacy domains (\(unreadableCompatibilityDomains.joined(separator: ", ")))",
                type: "Error"
            )
            throw BackupCreationError.activeProfileCompatibilityDomainsUnreadable(
                unreadableCompatibilityDomains
            )
        }
        let backupCollections = activeCollections.map { BackupCollection(from: $0) }
        let progressData = activeProgress


        let sourceCapture: (services: [BackupService], addons: [BackupStremioAddon])? = {
            do {
                let services = try ServiceStore.shared.backupRows().map { row in
                    BackupService(
                        id: row.id,
                        url: row.url,
                        jsonMetadata: row.jsonMetadata,
                        jsScript: row.jsScript,
                        isActive: row.isActive,
                        sortIndex: row.sortIndex
                    )
                }
                let addons = try StremioAddonStore.shared.backupRows().map { row in
                    let resolvedURL = StremioConfiguredURLVault.resolve(
                        addonID: row.id,
                        persistedURL: row.configuredURL,
                        profileID: activeProfileID
                    )
                    guard !StremioConfiguredURLVault.isUnresolvedReference(resolvedURL) else {
                        throw CocoaError(.coderInvalidValue)
                    }
                    return BackupStremioAddon(
                        id: row.id,
                        configuredURL: resolvedURL,
                        manifestJSON: row.manifestJSON,
                        isActive: row.isActive,
                        sortIndex: row.sortIndex
                    )
                }
                return (services, addons)
            } catch {
                Logger.shared.log(
                    "BackupManager: active Service/Stremio source capture was unavailable; the source roster was omitted",
                    type: "Storage"
                )
                return nil
            }
        }()
        if useSafeCloudSkyStreamSnapshot, sourceCapture == nil {
            throw BackupCreationError.cloudSourcesUnreadable
        }
        let services = sourceCapture?.services ?? []
        let stremioAddons = sourceCapture?.addons

        var nuvioPlugins: NuvioStoredPluginsState? = nil
        performOnMainThread {
            MainActor.assumeIsolated {
                let nuvioManager = NuvioPluginManager.shared
                guard nuvioManager.isLoaded else { return }
                nuvioPlugins = nuvioManager.backupState()
            }
        }

        var skyStream: SkyStreamBackupSnapshot? = nil
        var skyStreamBackupError: Error?
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS)
        var skyStreamManualCapturePlan: SkyStreamManualBackupCapturePlan?
        if let opaqueSnapshot = loadOpaqueSkyStreamSnapshot(
            preferringSafeCloud: useSafeCloudSkyStreamSnapshot
        ) {

            skyStream = useSafeCloudSkyStreamSnapshot
                ? BackupData.skyStreamSnapshotForExperimentalCloudSync(
                    opaqueSnapshot,
                    stripArchives: !includePrivateCloudRecoveryPayloads
                )
                : opaqueSnapshot
        } else {
            performOnMainThread {
                MainActor.assumeIsolated {
                    let manager = SkyStreamPluginManager.shared
                    guard manager.isLoaded else { return }
                    if useSafeCloudSkyStreamSnapshot {
                        skyStream = includePrivateCloudRecoveryPayloads
                            ? manager.completePrivateCloudBackupSnapshot()
                            : manager.completePrivateCloudMetadataSnapshot()
                    } else {
                        do {

                            skyStreamManualCapturePlan = try manager.manualBackupCapturePlan()
                        } catch {
                            skyStreamBackupError = error
                        }
                    }
                }
            }
        }
        if let skyStreamManualCapturePlan, skyStreamBackupError == nil {
            do {
                skyStream = try SkyStreamPluginManager.materializeManualBackupSnapshot(
                    skyStreamManualCapturePlan
                )
            } catch {
                skyStreamBackupError = error
            }
        }
#else
        if let opaqueSnapshot = loadOpaqueSkyStreamSnapshot(
            preferringSafeCloud: useSafeCloudSkyStreamSnapshot
        ) {
            skyStream = useSafeCloudSkyStreamSnapshot
                ? BackupData.skyStreamSnapshotForExperimentalCloudSync(
                    opaqueSnapshot,
                    stripArchives: !includePrivateCloudRecoveryPayloads
                )
                : opaqueSnapshot
        }
#endif
        if let skyStreamBackupError { throw skyStreamBackupError }

        let backup = BackupData(
            createdDate: Date(),
            accentColor: accentColorData,
            settingsGradientColor: settingsGradientColor,
            tmdbLanguage: tmdbLanguage,
            selectedAppearance: selectedAppearance,
            enableSubtitlesByDefault: enableSubtitlesByDefault,
            defaultSubtitleLanguage: defaultSubtitleLanguage,
            playerSubtitleAppearanceEnabled: playerSubtitleAppearanceEnabled,

            preferredAutoAudioLanguage: preferredAutoAudioLanguage,
            preferredAnimeAudioLanguage: preferredAnimeAudioLanguage,
            inAppPlayer: inAppPlayer,
            localNotificationSubscriptions: localNotificationSubscriptions,
            localNotificationEpisodeReminders: localNotificationEpisodeReminders,
            localNotificationEpisodeLeadTime: localNotificationEpisodeLeadTime,
            localNotificationSeasonLeadTime: localNotificationSeasonLeadTime,
            localNotificationIncludeAnimeSpecials: localNotificationIncludeAnimeSpecials,

            defaultPlaybackSpeed: defaultPlaybackSpeed,
            holdSpeedPlayer: holdSpeedPlayer,
            externalPlayer: externalPlayer,
            preferDownloadedMedia: preferDownloadedMedia,
            alwaysLandscape: alwaysLandscape,
            playerPlaybackLockEnabled: playerPlaybackLockEnabled,
            aniSkipEnabled: aniSkipEnabled,
            introDBEnabled: introDBEnabled,
            introDBAppEnabled: introDBAppEnabled,
            aniSkipAutoSkip: aniSkipAutoSkip,
            skip85sEnabled: skip85sEnabled,
            skip85sAlwaysVisible: skip85sAlwaysVisible,
            showNextEpisodeButton: showNextEpisodeButton,
            showEpisodeBrowserButton: showEpisodeBrowserButton,
            showPlayerServicesButton: showPlayerServicesButton,
            showNextEpisodePosterButton: showNextEpisodePosterButton,
            nextEpisodeThreshold: nextEpisodeThreshold,
            nextEpisodeSkipFillerEnabled: nextEpisodeSkipFillerEnabled,
            playerBrightnessGestureEnabled: playerBrightnessGestureEnabled,
            playerVolumeGestureEnabled: playerVolumeGestureEnabled,
            playerTwoFingerTapPlayPauseEnabled: playerTwoFingerTapPlayPauseEnabled,
            playerCenterTapPlayPauseEnabled: playerCenterTapPlayPauseEnabled,
            playerDoubleTapSeekEnabled: playerDoubleTapSeekEnabled,
            playerDoubleTapSeekSeconds: playerDoubleTapSeekSeconds,
            playerOpenSubtitlesEnabled: playerOpenSubtitlesEnabled,
            playerOpenSubtitlesAutoFallbackEnabled: playerOpenSubtitlesAutoFallbackEnabled,
            playerPerformanceOverlayEnabled: playerPerformanceOverlayEnabled,
            mpvForegroundFPS: mpvForegroundFPS,
            mpvRenderBackend: mpvRenderBackend,
            mpvMetalQualityProfile: mpvMetalQualityProfile,
            mpvUpscalingMode: mpvUpscalingMode,
            mpvNeuralUpscaler: mpvNeuralUpscaler,
            mpvNeuralUpscalerTV: mpvNeuralUpscalerTV,
            mpvPlayerSkin: mpvPlayerSkin,
            mpvPlayerSkinCustomPrimaryColor: mpvPlayerSkinCustomPrimaryColor,
            mpvPlayerSkinCustomSecondaryColor: mpvPlayerSkinCustomSecondaryColor,
            mpvPlayerSkinAnimationsEnabled: mpvPlayerSkinAnimationsEnabled,
            mpvPlayerSkinTintControlsOnly: mpvPlayerSkinTintControlsOnly,
            mpvPictureInPictureEnabled: mpvPictureInPictureEnabled,
            mpvAppExitPictureInPictureEnabled: mpvAppExitPictureInPictureEnabled,
            mpvHDRMode: mpvHDRMode,
            mpvSurroundSoundEnabled: mpvSurroundSoundEnabled,
            mpvDolbyAtmosEnabled: mpvDolbyAtmosEnabled,
            mpvDolbyVisionEnabled: mpvDolbyVisionEnabled,
            smartInAppPlayerChoosingEnabled: smartInAppPlayerChoosingEnabled,
            experimentalFeaturesEnabled: experimentalFeaturesEnabled,
            experimentalFeaturesLastChangedAt: experimentalFeaturesLastChangedAt,
            experimentalMPVPreloadEnabled: experimentalMPVPreloadEnabled,
            experimentalMPVSmoothTransitionEnabled: experimentalMPVSmoothTransitionEnabled,
            experimentalMPVPreloadCellularEnabled: experimentalMPVPreloadCellularEnabled,
            experimentalMPVPreloadWifiLimitMB: experimentalMPVPreloadWifiLimitMB,
            experimentalMPVPreloadCellularLimitMB: experimentalMPVPreloadCellularLimitMB,
            experimentalMPVShowRemainingTime: experimentalMPVShowRemainingTime,
            experimentalMPVPreciseProgress: experimentalMPVPreciseProgress,
            experimentalMPVIgnoreSpecialSubtitleStyles: experimentalMPVIgnoreSpecialSubtitleStyles,
            experimentalMPVPreloadAutoClear: experimentalMPVPreloadAutoClear,

            subtitleForegroundColor: subtitleForegroundColor,
            subtitleStrokeColor: subtitleStrokeColor,
            subtitleStrokeWidth: subtitleStrokeWidth,
            subtitleFontSize: subtitleFontSize,
            subtitleVerticalOffset: subtitleVerticalOffset,
            subtitlesVisible: subtitlesVisible,

            hideSplashScreen: hideSplashScreen,
            modeSwitchAnimationEnabled: modeSwitchAnimationEnabled,
            seasonMenu: seasonMenu,
            horizontalEpisodeList: horizontalEpisodeList,
            mediaDetailTitleArtworkEnabled: mediaDetailTitleArtworkEnabled,
            mediaDetailAlternatePosterEnabled: mediaDetailAlternatePosterEnabled,
            mediaDetailSimilarTitlesEnabled: mediaDetailSimilarTitlesEnabled,
            homeAnimatedBackgroundEnabled: homeAnimatedBackgroundEnabled,
            homeAnimatedBackgroundQuality: homeAnimatedBackgroundQuality,
            homeAnimatedBackgroundFrameRate: homeAnimatedBackgroundFrameRate,
            appPerformanceOverlayEnabled: appPerformanceOverlayEnabled,
            experimentalMediaDesignPreset: experimentalMediaDesignPreset,
            experimentalHeroBleedLevel: experimentalHeroBleedLevel,
            experimentalMultiGradientPalette: experimentalMultiGradientPalette,
            experimentalHeroHeightScale: experimentalHeroHeightScale,
            experimentalHeroBleedStrength: experimentalHeroBleedStrength,
            experimentalHeroFadeDistanceScale: experimentalHeroFadeDistanceScale,
            experimentalSectionSpacingScale: experimentalSectionSpacingScale,
            experimentalCardRadiusScale: experimentalCardRadiusScale,
            experimentalMediaCardScale: experimentalMediaCardScale,
            experimentalGlassStrength: experimentalGlassStrength,
            experimentalGradientBaseDarkness: experimentalGradientBaseDarkness,
            experimentalGradientAccentIntensity: experimentalGradientAccentIntensity,
            experimentalGradientScrollMotion: experimentalGradientScrollMotion,
            experimentalGradientUseCustomColors: experimentalGradientUseCustomColors,
            experimentalGradientColorA: experimentalGradientColorA,
            experimentalGradientColorB: experimentalGradientColorB,
            experimentalGradientColorC: experimentalGradientColorC,
            atmosphereStyle: atmosphereStyle,
            atmosphereSolidColorSource: atmosphereSolidColorSource,
            atmosphereSolidColor: atmosphereSolidColor,
            mediaDetailElementOrder: mediaDetailElementOrder,
            mediaDetailHiddenElements: mediaDetailHiddenElements,
            mediaColumnsPortrait: mediaColumnsPortrait,
            mediaColumnsLandscape: mediaColumnsLandscape,

            autoClearCacheEnabled: autoClearCacheEnabled,
            autoClearCacheThresholdMB: autoClearCacheThresholdMB,
            highQualityThreshold: highQualityThreshold,
            backgroundHLSPipelineEnabled: backgroundHLSPipelineEnabled,
            autoUpdateServicesEnabled: autoUpdateServicesEnabled,
            servicesAutoModeEnabled: servicesAutoModeEnabled,
            servicesAutoSelectEpisodesEnabled: servicesAutoSelectEpisodesEnabled,
            servicesAutoModeErrorIntelligenceEnabled: servicesAutoModeErrorIntelligenceEnabled,
            servicesAutoModeSourceIds: servicesAutoModeSourceIds,
            servicesAutoModeSourceOrderIds: servicesAutoModeSourceOrderIds,
            servicesAutoModeQualityPreference: servicesAutoModeQualityPreference,
            servicesResultMinimumSimilarity: servicesResultMinimumSimilarity,
            servicesDropMismatchedResults: servicesDropMismatchedResults,
            servicesStremioStyleSheetEnabled: servicesStremioStyleSheetEnabled,
            servicesIncludedStreamLanguages: servicesIncludedStreamLanguages,
            servicesHiddenStreamLanguages: servicesHiddenStreamLanguages,
            servicesHideStreamsWithoutLanguageData: servicesHideStreamsWithoutLanguageData,
            servicesAssumeOriginalAudio: servicesAssumeOriginalAudio,
            servicesTreatDubbedAnimeAsEnglish: servicesTreatDubbedAnimeAsEnglish,
            servicesHiddenStreamQualities: servicesHiddenStreamQualities,
            servicesHideStreamsWithoutDetectedQuality: servicesHideStreamsWithoutDetectedQuality,
            servicesExtraRulesSourceIds: servicesExtraRulesSourceIds,
            githubReleaseAutoCheckEnabled: githubReleaseAutoCheckEnabled,
            githubReleaseUpdateAvailable: githubReleaseUpdateAvailable,
            githubReleaseLatestVersion: githubReleaseLatestVersion,
            githubReleaseURL: githubReleaseURL,
            githubReleaseShowAlertPending: githubReleaseShowAlertPending,
            githubReleaseLastPromptedVersion: githubReleaseLastPromptedVersion,
            filterHorrorContent: filterHorrorContent,
            selectedSimilarityAlgorithm: selectedSimilarityAlgorithm,

            collections: backupCollections,
            progressData: progressData,
            services: services,
            stremioAddons: stremioAddons,
            skyStream: skyStream,
            nuvioPlugins: nuvioPlugins,
            searchHistory: searchHistory,
            userRatings: activeRatings.ratings,
            userRatingNotes: activeRatings.notes,
            userRatingLegacyAttachments: activeRatings.legacyAttachments,
            mediaStateSettings: BackupData.captureMediaStateSettings(),
            servicesPresent: sourceCapture != nil
        )

        var backupWithProfiles = backup

        if let servicesSettings = Self.captureServicesScopedSettings() {
            backupWithProfiles.servicesSettings = servicesSettings
            backupWithProfiles.servicesSettingsWereCaptured = true
        } else {
            guard !useSafeCloudSkyStreamSnapshot else {
                throw BackupCreationError.cloudSourcesUnreadable
            }
            backupWithProfiles.servicesSettings = nil
            backupWithProfiles.servicesSettingsWereCaptured = false
        }
        backupWithProfiles.sharesServices = ProfileSettingsStore.sharesServices
        if !useSafeCloudSkyStreamSnapshot, ProfileSettingsStore.sharesServices {
            backupWithProfiles.mangayomiMediaState = BackupMangayomiMediaState.capture(
                metadataStore: ProfileSettingsStore.services,
                preferenceStore: nil
            )
        }
        backupWithProfiles.profiles = try Self.captureProfileSnapshots(
            profiles: captureContext.profiles,
            includeCloudSourceMetadata: useSafeCloudSkyStreamSnapshot
        )
        backupWithProfiles.activeProfileID = activeProfileID

        if !useSafeCloudSkyStreamSnapshot || includePrivateCloudRecoveryPayloads {
            try Self.captureSharedSourcePayloads(into: &backupWithProfiles)
        }
        if useSafeCloudSkyStreamSnapshot {
            backupWithProfiles.excludeDeviceLocalMangayomiSelections(
                using: MangayomiMediaLocalSelectionSnapshot(store: ProfileSettingsStore.services)
            )
        }
        guard activeProfileScopeIsCurrent(capturedScope) else {
            Logger.shared.log(
                "BackupManager: discarded a backup captured across a profile scope or roster change",
                type: "Error"
            )
            throw BackupCreationError.activeProfileChanged
        }
        return backupWithProfiles
    }

    private static func captureSharedSourcePayloads(into backup: inout BackupData) throws {
        guard !ProfileSettingsStore.sharesServices,
              let snapshots = backup.profiles else { return }
        guard let activeProfileID = backup.activeProfileID else {
            throw BackupCreationError.activeProfileChanged
        }
        let inactiveSnapshots = snapshots.filter { $0.id != activeProfileID }
        guard !inactiveSnapshots.isEmpty else { return }

        var remainingBytes = maximumSharedSourcePayloadBytes
        var skippedForBudget = 0

        var coveredPayloadPaths = Set<String>()
        var coveredArchiveHashes = Set<String>()
        var skyStreamPayloads: [BackupSkyStreamSharedPayload] = []
        for snapshot in inactiveSnapshots {
            guard let document = snapshot.skyStreamStateData,
                  let plugins = decodedSkyStreamInstalledPlugins(document) else { continue }
            for plugin in plugins where coveredPayloadPaths.insert(plugin.payloadRelativePath).inserted {
                let archiveHash = plugin.archiveSHA256.lowercased()
                let carriesArchive = !coveredArchiveHashes.contains(archiveHash)
                guard let payload = sharedSkyStreamPayload(
                    for: plugin,
                    includingArchive: carriesArchive
                ) else { continue }
                let byteCount = payload.script.count + (payload.archive?.count ?? 0)
                guard byteCount <= remainingBytes else {
                    skippedForBudget += 1
                    continue
                }
                remainingBytes -= byteCount
                skyStreamPayloads.append(payload)

                if payload.archive != nil {
                    coveredArchiveHashes.insert(archiveHash)
                }
            }
        }
        if !skyStreamPayloads.isEmpty {
            backup.skyStreamSharedPayloads = skyStreamPayloads
        }

        var coveredNuvioFiles = Set<String>()
        var nuvioPayloads: [BackupNuvioSharedPayload] = []
        for snapshot in inactiveSnapshots {
            for scraper in snapshot.nuvioPlugins?.scrapers ?? [] {
                let identity = "\(scraper.repositoryId)/\(scraper.codeFileName)"
                guard coveredNuvioFiles.insert(identity).inserted,
                      let code = NuvioPluginStore.shared.readCode(
                        repositoryID: scraper.repositoryId,
                        codeFileName: scraper.codeFileName
                      ) else { continue }
                let byteCount = code.utf8.count
                guard byteCount <= remainingBytes else {
                    skippedForBudget += 1
                    continue
                }
                remainingBytes -= byteCount
                nuvioPayloads.append(
                    BackupNuvioSharedPayload(
                        repositoryID: scraper.repositoryId,
                        scraperID: scraper.id,
                        codeFileName: scraper.codeFileName,
                        code: code
                    )
                )
            }
        }
        if !nuvioPayloads.isEmpty {
            backup.nuvioSharedPayloads = nuvioPayloads
        }

        if skippedForBudget > 0 {
            Logger.shared.log(
                "BackupManager: refused an incomplete export because \(skippedForBudget) inactive-profile source payload(s) exceeded the shared-payload budget",
                type: "Error"
            )
            throw BackupCreationError.sharedSourcePayloadBudgetExceeded(skippedForBudget)
        }
        if !skyStreamPayloads.isEmpty || !nuvioPayloads.isEmpty {
            Logger.shared.log(
                "BackupManager: carried \(skyStreamPayloads.count) SkyStream and \(nuvioPayloads.count) Nuvio payload(s) for inactive profiles",
                type: "Services"
            )
        }
    }

    private static func sharedSkyStreamPayload(
        for plugin: SkyStreamInstalledPluginState,
        includingArchive: Bool
    ) -> BackupSkyStreamSharedPayload? {
        guard let payloadURL = sharedSkyStreamPayloadURL(relativePath: plugin.payloadRelativePath),
              let script = try? Data(
                contentsOf: payloadURL.appendingPathComponent("plugin.js", isDirectory: false),
                options: [.mappedIfSafe]
              ),
              script.count <= maximumSkyStreamScriptBytes,
              sha256Hex(script).caseInsensitiveCompare(plugin.scriptSHA256) == .orderedSame else {
            Logger.shared.log(
                "BackupManager: could not carry the SkyStream payload for \(plugin.id); its script is missing or does not match the hash its profile recorded",
                type: "Error"
            )
            return nil
        }

        var archive: Data?
        if includingArchive,
           let archiveURL = sharedSkyStreamArchiveURL(
            packageID: plugin.id,
            archiveSHA256: plugin.archiveSHA256
           ),
           let bytes = try? Data(contentsOf: archiveURL, options: [.mappedIfSafe]),
           bytes.count <= maximumSkyStreamArchiveBytes,
           sha256Hex(bytes).caseInsensitiveCompare(plugin.archiveSHA256) == .orderedSame {
            archive = bytes
        }

        return BackupSkyStreamSharedPayload(
            packageID: plugin.id,
            payloadRelativePath: plugin.payloadRelativePath,
            scriptSHA256: plugin.scriptSHA256.lowercased(),
            archiveSHA256: plugin.archiveSHA256.lowercased(),
            script: script,
            archive: archive
        )
    }

    private struct SkyStreamPersistedInstalls: Decodable {
        let installedPlugins: [SkyStreamInstalledPluginState]

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            installedPlugins = try container.decodeIfPresent(
                [SkyStreamInstalledPluginState].self,
                forKey: .installedPlugins
            ) ?? []
        }

        private enum CodingKeys: String, CodingKey {
            case installedPlugins
        }
    }

    private static func decodedSkyStreamInstalledPlugins(_ document: Data) -> [SkyStreamInstalledPluginState]? {
        guard document.count <= 8 * 1_024 * 1_024,
              let decoded = try? JSONDecoder().decode(SkyStreamPersistedInstalls.self, from: document) else {
            return nil
        }
        return decoded.installedPlugins
    }

    private static var sharedSkyStreamRootURL: URL? {
        guard let support = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return nil }
        return support.appendingPathComponent("SkyStream", isDirectory: true).standardizedFileURL
    }

    private static func sharedSkyStreamPayloadURL(relativePath: String) -> URL? {
        guard let root = sharedSkyStreamRootURL,
              !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("\\"),
              !relativePath.split(separator: "/").contains("..") else { return nil }
        let packageRoot = root
            .appendingPathComponent("Packages", isDirectory: true)
            .standardizedFileURL
        let url = root.appendingPathComponent(relativePath, isDirectory: true).standardizedFileURL
        guard url.path.hasPrefix(packageRoot.path + "/") else { return nil }
        return url
    }

    private static func sharedSkyStreamArchiveURL(packageID: String, archiveSHA256: String) -> URL? {
        guard let root = sharedSkyStreamRootURL,
              SkyStreamStableID.isValidPackageName(packageID),
              isSHA256Hex(archiveSHA256) else { return nil }
        return root
            .appendingPathComponent("Archives", isDirectory: true)
            .appendingPathComponent(packageID, isDirectory: true)
            .appendingPathComponent("\(archiveSHA256.lowercased()).sky", isDirectory: false)
    }

    private static func isSHA256Hex(_ value: String) -> Bool {
        let normalized = value.lowercased()
        return normalized.count == 64 && normalized.allSatisfy(\.isHexDigit)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func migratingNuvioSharedPayloadsForRestore(
        _ source: BackupData,
        writeCode: (_ code: String, _ repositoryID: String, _ scraperID: String) throws -> String
    ) -> NuvioSharedPayloadMigrationResult {
        var backup = source
        var migratedPayloads: [BackupNuvioSharedPayload] = []
        var migratedPayloadCount = 0
        var refusedPayloadCount = 0
        for payload in source.nuvioSharedPayloads ?? [] {
            let legacyName = NuvioPluginSupport.codeFileName(forScraperID: payload.scraperID)
            let contentAddressedName = NuvioPluginStore.codeFileName(
                forScraperID: payload.scraperID,
                code: payload.code
            )
            guard !payload.code.isEmpty,
                  payload.code.utf8.count <= NuvioPluginStore.Bounds.codeBytes,
                  payload.codeFileName == legacyName
                    || payload.codeFileName == contentAddressedName,
                  backupContainsNuvioPayloadReference(backup, payload: payload) else {
                refusedPayloadCount += 1
                continue
            }
            let writtenName: String
            do {
                writtenName = try writeCode(
                    payload.code,
                    payload.repositoryID,
                    payload.scraperID
                )
            } catch {
                refusedPayloadCount += 1
                continue
            }
            guard writtenName == contentAddressedName else {
                refusedPayloadCount += 1
                continue
            }
            var rewrittenCount = replaceNuvioPayloadReferences(
                in: &backup.nuvioPlugins,
                payload: payload,
                codeFileName: writtenName
            )
            if var profiles = backup.profiles {
                for index in profiles.indices {
                    rewrittenCount += replaceNuvioPayloadReferences(
                        in: &profiles[index].nuvioPlugins,
                        payload: payload,
                        codeFileName: writtenName
                    )
                }
                backup.profiles = profiles
            }
            guard rewrittenCount > 0 else {
                refusedPayloadCount += 1
                continue
            }
            migratedPayloads.append(BackupNuvioSharedPayload(
                repositoryID: payload.repositoryID,
                scraperID: payload.scraperID,
                codeFileName: writtenName,
                code: payload.code
            ))
            migratedPayloadCount += 1
        }
        backup.nuvioSharedPayloads = migratedPayloads.isEmpty ? nil : migratedPayloads
        return NuvioSharedPayloadMigrationResult(
            backup: backup,
            migratedPayloadCount: migratedPayloadCount,
            refusedPayloadCount: refusedPayloadCount
        )
    }

    private static func backupContainsNuvioPayloadReference(
        _ backup: BackupData,
        payload: BackupNuvioSharedPayload
    ) -> Bool {
        if nuvioStateContainsPayloadReference(backup.nuvioPlugins, payload: payload) {
            return true
        }
        return backup.profiles?.contains(where: {
            nuvioStateContainsPayloadReference($0.nuvioPlugins, payload: payload)
        }) == true
    }

    private static func nuvioStateContainsPayloadReference(
        _ state: NuvioStoredPluginsState?,
        payload: BackupNuvioSharedPayload
    ) -> Bool {
        state?.scrapers.contains(where: {
            $0.id == payload.scraperID
                && $0.repositoryId == payload.repositoryID
                && $0.codeFileName == payload.codeFileName
        }) == true
    }

    @discardableResult
    private static func replaceNuvioPayloadReferences(
        in state: inout NuvioStoredPluginsState?,
        payload: BackupNuvioSharedPayload,
        codeFileName: String
    ) -> Int {
        guard var restoredState = state else { return 0 }
        var replacedCount = 0
        restoredState.scrapers = restoredState.scrapers.map { scraper in
            guard scraper.id == payload.scraperID,
                  scraper.repositoryId == payload.repositoryID,
                  scraper.codeFileName == payload.codeFileName else {
                return scraper
            }
            replacedCount += 1
            return NuvioPluginScraper(
                id: scraper.id,
                providerKey: scraper.providerKey,
                repositoryId: scraper.repositoryId,
                repositoryUrl: scraper.repositoryUrl,
                name: scraper.name,
                description: scraper.description,
                author: scraper.author,
                version: scraper.version,
                filename: scraper.filename,
                codeFileName: codeFileName,
                supportedTypes: scraper.supportedTypes,
                enabled: scraper.enabled,
                manifestEnabled: scraper.manifestEnabled,
                declaresSettings: scraper.declaresSettings,
                logo: scraper.logo,
                contentLanguage: scraper.contentLanguage,
                formats: scraper.formats
            )
        }
        state = restoredState
        return replacedCount
    }

    private func migratingNuvioSharedPayloadsForRestore(_ source: BackupData) -> BackupData {
        let store = NuvioPluginStore.shared
        let migration = Self.migratingNuvioSharedPayloadsForRestore(source) {
            code, repositoryID, scraperID in
            try store.writeCode(
                code,
                repositoryID: repositoryID,
                scraperID: scraperID
            )
        }
        if migration.migratedPayloadCount > 0 || migration.refusedPayloadCount > 0 {
            Logger.shared.log(
                "BackupManager: migrated \(migration.migratedPayloadCount) Nuvio shared payload(s) to content-addressed storage; refused \(migration.refusedPayloadCount)",
                type: "Services"
            )
        }
        return migration.backup
    }

    private func restoreSharedSourcePayloads(_ backup: BackupData) {
        var restoredScripts = 0
        var refusedPayloads = 0
        for payload in backup.skyStreamSharedPayloads ?? [] {
            guard let payloadURL = Self.sharedSkyStreamPayloadURL(
                relativePath: payload.payloadRelativePath
            ),
                  payload.script.count <= Self.maximumSkyStreamScriptBytes,
                  Self.isSHA256Hex(payload.scriptSHA256),
                  Self.sha256Hex(payload.script)
                    .caseInsensitiveCompare(payload.scriptSHA256) == .orderedSame else {
                refusedPayloads += 1
                continue
            }

            let scriptURL = payloadURL.appendingPathComponent("plugin.js", isDirectory: false)
            if !fileManager.fileExists(atPath: scriptURL.path) {
                do {
                    try fileManager.createDirectory(
                        at: payloadURL,
                        withIntermediateDirectories: true
                    )
                    try payload.script.write(to: scriptURL, options: .atomic)
                    restoredScripts += 1
                } catch {
                    Logger.shared.log(
                        "BackupManager: could not write the shared SkyStream payload for \(payload.packageID): \(error.localizedDescription)",
                        type: "Error"
                    )
                    continue
                }
            }

            guard let archive = payload.archive,
                  archive.count <= Self.maximumSkyStreamArchiveBytes,
                  Self.sha256Hex(archive)
                    .caseInsensitiveCompare(payload.archiveSHA256) == .orderedSame,
                  let archiveURL = Self.sharedSkyStreamArchiveURL(
                    packageID: payload.packageID,
                    archiveSHA256: payload.archiveSHA256
                  ),
                  !fileManager.fileExists(atPath: archiveURL.path) else { continue }
            try? fileManager.createDirectory(
                at: archiveURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? archive.write(to: archiveURL, options: .atomic)
        }

        var restoredNuvioFiles = 0
        let nuvioStore = NuvioPluginStore.shared
        for payload in backup.nuvioSharedPayloads ?? [] {
            let usesContentAddressedName = payload.codeFileName == NuvioPluginStore.codeFileName(
                forScraperID: payload.scraperID,
                code: payload.code
            )
            guard !payload.code.isEmpty,
                  payload.code.utf8.count <= NuvioPluginStore.Bounds.codeBytes,
                  usesContentAddressedName else {
                refusedPayloads += 1
                continue
            }
            guard !nuvioStore.hasCode(
                repositoryID: payload.repositoryID,
                codeFileName: payload.codeFileName
            ) else { continue }
            do {
                _ = try nuvioStore.writeCode(
                    payload.code,
                    repositoryID: payload.repositoryID,
                    scraperID: payload.scraperID
                )
                restoredNuvioFiles += 1
            } catch {
                refusedPayloads += 1
            }
        }

        if restoredScripts > 0 || restoredNuvioFiles > 0 || refusedPayloads > 0 {
            Logger.shared.log(
                "BackupManager: restored \(restoredScripts) SkyStream and \(restoredNuvioFiles) Nuvio shared payload(s); refused \(refusedPayloads)",
                type: "Services"
            )
        }
    }

    private static func captureProfileSnapshots(
        profiles: [Profile],
        includeCloudSourceMetadata: Bool
    ) throws -> [BackupProfileSnapshot] {
        try profiles.map { profile in
            var snapshot = BackupProfileSnapshot(
                id: profile.id,
                name: profile.name,
                avatarSymbol: profile.avatarSymbol,
                avatarColorHex: profile.avatarColorHex,
                avatarPhotoData: profile.avatarPhotoData,
                isKidsProfile: profile.isKidsProfile,
                createdAt: profile.createdAt,
                pinHash: profile.pinHash,
                pinChangedAt: profile.pinChangedAt,
                kidsFlagChangedAt: profile.kidsFlagChangedAt
            )
            if let progress = ProgressManager.shared.progressData(forProfile: profile.id) {
                snapshot.progressData = progress
            } else {
                snapshot.progressWasCaptured = false
                Logger.shared.log(
                    "BackupManager: profile \(profile.id)'s progress store could not be read; its watch history is absent from this backup rather than recorded as empty",
                    type: "Error"
                )
            }
            if let ratings = UserRatingManager.shared.ratingsAndNotes(forProfile: profile.id) {
                snapshot.userRatings = ratings.ratings
                snapshot.userRatingNotes = ratings.notes
                snapshot.userRatingLegacyAttachments = ratings.legacyAttachments
            } else {
                snapshot.ratingsWereCaptured = false
                Logger.shared.log(
                    "BackupManager: profile \(profile.id)'s ratings store could not be read; its ratings are absent from this backup rather than recorded as empty",
                    type: "Error"
                )
            }
            if let collections = LibraryManager.shared.collections(forProfile: profile.id) {
                snapshot.collections = collections.map(BackupCollection.init(from:))
            } else {
                snapshot.collectionsWereCaptured = false
                Logger.shared.log(
                    "BackupManager: profile \(profile.id)'s library store could not be read; its collections are absent from this backup rather than recorded as empty",
                    type: "Error"
                )
            }


            snapshot.settings = try captureProfileScopedSettings(forProfile: profile.id)
            if !includeCloudSourceMetadata {
                let profileStore = ProfileSettingsStore.shared.store(for: profile.id)
                snapshot.mangayomiMediaState = BackupMangayomiMediaState.capture(
                    metadataStore: ProfileSettingsStore.sharesServices ? nil : profileStore,
                    preferenceStore: profileStore
                )
            }

            if let historyData = ProfileSettingsStore.shared.store(for: profile.id).data(forKey: "searchHistory") {
                if let queries = BackupSearchHistory.decodedQueries(from: historyData) {
                    snapshot.searchHistory = BackupSearchHistory(queries: queries, wasCaptured: true)
                }
            } else {
                snapshot.searchHistory = BackupSearchHistory(wasCaptured: true)
            }
            try captureProfileSources(
                into: &snapshot,
                profileID: profile.id,
                includeCloudSourceMetadata: includeCloudSourceMetadata
            )
            if includeCloudSourceMetadata {
                let localSelections = MangayomiMediaLocalSelectionSnapshot(
                    store: ProfileSettingsStore.shared.store(for: profile.id)
                )
                snapshot.servicesSettings = localSelections.cloudSettings(snapshot.servicesSettings)
            }
            return snapshot
        }
    }

    private static func captureServicesScopedSettings() -> [String: Data]? {
        let store = ProfileSettingsStore.services
        let domainName: String
        if ProfileSettingsStore.sharesServices
            || ProfileManager.shared.activeProfileID == ProfileManager.defaultProfileID {
            domainName = Bundle.main.bundleIdentifier ?? "app.Eclipse"
        } else {
            domainName = ProfileSettingsStore.suiteName(for: ProfileManager.shared.activeProfileID)
        }
        let domain = UserDefaults.standard.persistentDomain(forName: domainName) ?? [:]

        var result: [String: Data] = [:]
        for (key, _) in domain where LunaSettingsRegistry.scope(for: key) == .services
            && !BackupData.isLegacySourceSetting(key)
            && !BackupData.isTypedMangayomiMediaSetting(key) {
            guard let value = store.object(forKey: key),
                  let data = try? PropertyListSerialization.data(
                    fromPropertyList: value,
                    format: .binary,
                    options: 0
                  ),
                  data.count <= maximumProfileSettingValueBytes else {
                return nil
            }
            result[key] = data
        }
        return BackupData.servicesSettingsForExperimentalCloudSync(result)
    }

    private func restoreProfileSources(
        _ snapshot: BackupProfileSnapshot,
        into store: UserDefaults,
        profileID: UUID,
        preservingDeviceLocalNuvioCloudState: Bool = false
    ) -> Bool {

        let currentNuvioState = preservingDeviceLocalNuvioCloudState
            ? NuvioPluginStore(defaults: store).load()
            : nil
        let nuvioRestorePlan = snapshot.nuvioPlugins.map { incoming in
            guard let currentNuvioState else {
                return ExperimentalCloudNuvioRestorePlan(
                    state: incoming,
                    deviceLocalSourceIDs: []
                )
            }
            return BackupData.nuvioRestorePlanForExperimentalCloudSync(
                incoming: incoming,
                current: currentNuvioState
            )
        }
        let preservedDeviceLocalNuvioSourceIDs: Set<String>
        if let nuvioRestorePlan {
            preservedDeviceLocalNuvioSourceIDs = nuvioRestorePlan.deviceLocalSourceIDs
        } else if let currentNuvioState {
            // A missing captured domain has no source-deletion authority.
            preservedDeviceLocalNuvioSourceIDs = Set(
                currentNuvioState.repositories.map(\.id)
                    + currentNuvioState.scrapers.map(\.id)
            )
        } else {
            preservedDeviceLocalNuvioSourceIDs = []
        }

        Self.restoreServicesSettings(
            snapshot.servicesSettings,
            capturedCompletely: snapshot.servicesSettingsWereCaptured,
            to: store,
            preserving: preservedDeviceLocalNuvioSourceIDs
        )

        if let nuvio = nuvioRestorePlan?.state,
           let encoded = try? JSONEncoder().encode(nuvio) {
            store.set(encoded, forKey: "nuvioPluginsState.v2")
        }

        if let skyStream = snapshot.skyStream, skyStream.isSafeCloudSnapshot {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let encoded = try? encoder.encode(skyStream), encoded.count <= 50_000_000 {
                store.set(encoded, forKey: SkyStreamPluginManager.pendingSafeCloudSnapshotKey)
            }
        }

        guard let services = snapshot.services, let addons = snapshot.stremioAddons else {
            return true
        }

        if profileID == ProfileManager.shared.activeProfileID {
            restoreActiveProfileSources(services: services, addons: addons)
            return true
        }

        ServiceStoreScope.restoreSources(
            services: services.map {
                ServiceStoreScope.RestoredService(
                    id: $0.id,
                    url: $0.url,
                    jsonMetadata: $0.jsonMetadata,
                    jsScript: $0.jsScript,
                    isActive: $0.isActive,
                    sortIndex: $0.sortIndex
                )
            },
            addons: addons.map {
                ServiceStoreScope.RestoredAddon(
                    id: $0.id,
                    configuredURL: $0.configuredURL,
                    manifestJSON: $0.manifestJSON,
                    isActive: $0.isActive,
                    sortIndex: $0.sortIndex
                )
            },
            skyStreamStateData: snapshot.skyStreamStateData,
            forProfile: profileID
        )
        return true
    }

    private func restoreActiveProfileSources(
        services: [BackupService],
        addons: [BackupStremioAddon]
    ) {
        let serviceStore = ServiceStore.shared
        for existing in serviceStore.getServices() {
            serviceStore.remove(existing)
        }
        for (index, service) in services.enumerated() {

            guard let script = ServiceStoreScope.securedScriptForRestore(
                service.jsScript,
                serviceID: service.id,
                profileID: ProfileManager.shared.activeProfileID
            ) else { continue }
            serviceStore.storeService(
                id: service.id,
                url: service.url,
                jsonMetadata: service.jsonMetadata,
                jsScript: script,
                isActive: service.isActive,
                sortIndex: Int64(index)
            )
        }

        let stremioStore = StremioAddonStore.shared
        stremioStore.removeAll()
        for (index, addon) in addons.enumerated() {

            guard !StremioConfiguredURLVault.isUnresolvedReference(addon.configuredURL) else {
                continue
            }
            guard let manifestData = addon.manifestJSON.data(using: .utf8),
                  let manifest = try? JSONDecoder().decode(StremioManifest.self, from: manifestData),
                  manifest.supportsInstallableResources else {
                Logger.shared.log("Skipping invalid Stremio addon from profile snapshot: \(addon.id)", type: "Stremio")
                continue
            }
            stremioStore.storeAddon(
                id: addon.id,
                configuredURL: addon.configuredURL,
                manifestJSON: addon.manifestJSON,
                isActive: addon.isActive,
                sortIndex: Int64(index)
            )
        }

        Task { @MainActor in
            ServiceManager.shared.loadServicesFromCloud()
            StremioAddonManager.shared.loadAddons()
        }
    }

    private static func captureProfileSources(
        into snapshot: inout BackupProfileSnapshot,
        profileID: UUID,
        includeCloudSourceMetadata: Bool
    ) throws {
        let store = ProfileSettingsStore.shared.store(for: profileID)
        guard !ProfileSettingsStore.sharesServices else { return }

        typealias CapturedSources = (
            services: [BackupService],
            addons: [BackupStremioAddon],
            skyStreamState: Data?,
            skyStreamStateWasCaptured: Bool
        )
        let captured = ServiceStoreScope.withReadOnlyStore(forProfile: profileID) { context -> Result<CapturedSources, Error> in
            Result {
                let serviceRequest = NSFetchRequest<NSManagedObject>(entityName: "ServiceEntity")
                let serviceEntities = try context.fetch(serviceRequest)
                var serviceRowsWereComplete = true
                let services = serviceEntities.compactMap { entity -> BackupService? in
                    guard let id = entity.value(forKey: "id") as? UUID else {
                        serviceRowsWereComplete = false
                        return nil
                    }
                    return BackupService(
                        id: id,
                        url: entity.value(forKey: "url") as? String ?? "",
                        jsonMetadata: entity.value(forKey: "jsonMetadata") as? String ?? "",
                        jsScript: entity.value(forKey: "jsScript") as? String ?? "",
                        isActive: entity.value(forKey: "isActive") as? Bool ?? true,
                        sortIndex: entity.value(forKey: "sortIndex") as? Int64 ?? 0
                    )
                }

                let addonRequest = NSFetchRequest<NSManagedObject>(entityName: "StremioAddonEntity")
                let addonEntities = try context.fetch(addonRequest)
                var addonRowsWereComplete = true
                let addons = addonEntities.compactMap { entity -> BackupStremioAddon? in
                    guard let id = entity.value(forKey: "id") as? UUID else {
                        addonRowsWereComplete = false
                        return nil
                    }
                    let persisted = entity.value(forKey: "configuredURL") as? String ?? ""
                    let configuredURL = StremioConfiguredURLVault.resolve(
                        addonID: id,
                        persistedURL: persisted,
                        profileID: profileID
                    )
                    guard !StremioConfiguredURLVault.isUnresolvedReference(configuredURL) else {
                        addonRowsWereComplete = false
                        return nil
                    }
                    return BackupStremioAddon(
                        id: id,
                        configuredURL: configuredURL,
                        manifestJSON: entity.value(forKey: "manifestJSON") as? String ?? "",
                        isActive: entity.value(forKey: "isActive") as? Bool ?? true,
                        sortIndex: entity.value(forKey: "sortIndex") as? Int64 ?? 0
                    )
                }
                guard serviceRowsWereComplete,
                      addonRowsWereComplete,
                      services.count == serviceEntities.count,
                      addons.count == addonEntities.count else {
                    throw CocoaError(.coderInvalidValue)
                }

                let stateRequest = NSFetchRequest<NSManagedObject>(entityName: "SkyStreamStateEntity")
                stateRequest.predicate = NSPredicate(format: "id == %@", SkyStreamStateEntity.singletonID)
                stateRequest.fetchLimit = 1
                let stateEntity = try context.fetch(stateRequest).first
                let skyStreamState: Data?
                let skyStreamStateWasCaptured: Bool
                if stateEntity == nil {
                    skyStreamState = nil
                    skyStreamStateWasCaptured = true
                } else if let json = stateEntity?.value(forKey: "jsonState") as? String,
                   let data = json.data(using: .utf8),
                   data.count <= 8 * 1_024 * 1_024 {
                    skyStreamState = data
                    skyStreamStateWasCaptured = true
                } else {
                    skyStreamState = nil
                    skyStreamStateWasCaptured = false
                }
                return (
                    services,
                    addons,
                    skyStreamState,
                    skyStreamStateWasCaptured
                )
            }
        }

        if case .success(let values)? = captured {
            snapshot.services = values.services
            snapshot.stremioAddons = values.addons
            snapshot.skyStreamStateData = values.skyStreamState
            if includeCloudSourceMetadata,
               PlatformCapabilities.current.supportsSkyStreamPlugins,
               values.skyStreamStateWasCaptured {
                if let stateData = values.skyStreamState {
                    var safeSnapshot: SkyStreamBackupSnapshot?
                    let capture = {
                        MainActor.assumeIsolated {
                            safeSnapshot = SkyStreamPluginManager.completePrivateCloudMetadataSnapshot(
                                fromPersistedStateData: stateData
                            )
                        }
                    }
                    if Thread.isMainThread {
                        capture()
                    } else {
                        DispatchQueue.main.sync(execute: capture)
                    }
                    snapshot.skyStream = safeSnapshot
                } else {
                    snapshot.skyStream = SkyStreamBackupSnapshot(
                        repositories: [],
                        plugins: [],
                        createdAt: Date(timeIntervalSince1970: 0),
                        isSafeCloudSnapshot: true,
                        privateCloudConfigurationIsComplete: true
                    )
                }
            }
        } else {
            if case .failure(let error)? = captured {
                Logger.shared.log(
                    "Backup: source fetch failed for profile \(profileID): \(error.localizedDescription)",
                    type: "Storage"
                )
            }
            Logger.shared.log(
                "Backup: could not read the services database for profile \(profileID); its sources are absent from this backup rather than recorded as empty",
                type: "Storage"
            )
        }

        let domainName = profileID == ProfileManager.defaultProfileID
            ? (Bundle.main.bundleIdentifier ?? "app.Eclipse")
            : ProfileSettingsStore.suiteName(for: profileID)
        let domain = UserDefaults.standard.persistentDomain(forName: domainName) ?? [:]
        var servicesSettings: [String: Data] = [:]
        for (key, _) in domain where LunaSettingsRegistry.scope(for: key) == .services
            && !BackupData.isLegacySourceSetting(key)
            && !BackupData.isTypedMangayomiMediaSetting(key)
            && !BackupData.cloudUnsafeServicesSettingsKeys.contains(key) {
            guard let value = store.object(forKey: key),
                  let data = try? PropertyListSerialization.data(
                    fromPropertyList: value,
                    format: .binary,
                    options: 0
                  ), data.count <= maximumProfileSettingValueBytes else {
                snapshot.servicesSettings = [:]
                snapshot.servicesSettingsWereCaptured = false
                return
            }
            servicesSettings[key] = data
        }
        if let safeSettings = BackupData.servicesSettingsForExperimentalCloudSync(
            servicesSettings
        ) {
            snapshot.servicesSettings = safeSettings
            snapshot.servicesSettingsWereCaptured = true
        }

        if includeCloudSourceMetadata,
           PlatformCapabilities.current.supportsNuvioPlugins {
            let nuvioStore = NuvioPluginStore(defaults: store)
            let state = nuvioStore.load()
            if !nuvioStore.stateWritesSuspended {
                snapshot.nuvioPlugins = state
            }
        } else if let data = store.data(forKey: "nuvioPluginsState.v2"),
                  let state = try? JSONDecoder().decode(
                    NuvioStoredPluginsState.self,
                    from: data
                  ) {
            snapshot.nuvioPlugins = state
        }
    }

    // Includes legacy reader and tracker keys (below) so stale defaults from
    // pre-removal installs are never captured into profile backups.
    private static let deviceLocalProfileSettingKeys: Set<String> = [
        "searchHistory",
        "eclipseServicesSettingsSeededV1",
        "appearanceMigratedV1",
        "experimentalMPVPreloadHashedCacheKeysMigrated",
        "sourceHealthRecordsV1",
        "sourceHealthLastDailyCheckTimestamp",
        "trackerPendingCredentialDeletions.v1",
        "trackerPendingDiscardedProfileCleanup.v1",
        "traktHistoryWriteReceipts.v1",
        "localNotificationFutureMetadataRefreshDates",
        "Reader.upscaleModelName"
    ]

    // Includes legacy prefixes for removed sync providers so old device-local
    // keys are never carried into a profile backup.
    private static let deviceLocalProfileSettingPrefixes = [
        "rememberedPlaybackSelectionsV1",
        "libraryCollections",
        "enabledCatalogs",
        "mangaLibraryCollections",
        "mangaReadingProgress",
        "kanzenMangaCatalogs",
        "kanzenCustomCatalogs",
        "kanzenReaderLegacyUnavailableV1",
        "readerExtensions.legacyReconnectLedger",
        "mediaStateCloudKitSuspended",
        "experimentalCloudSync",
        "experimentalICloudSync",
        "experimentalGoogleDriveSync",
        "experimentalOneDriveSync"
    ]

    static let maximumProfileSettingValueBytes = 512 * 1_024
    static let maximumProfileSettingKeys = 1_024

    static func carriesProfileScopedSetting(_ key: String) -> Bool {
        !MediaStateSettingRegistry.isLegacyReaderKey(key)
            && isLunaSettingKey(key)
            && LunaSettingsRegistry.scope(for: key) == .profile
            && !BackupData.isTypedMangayomiMediaSetting(key)
            && !deviceLocalProfileSettingKeys.contains(key)
            && !deviceLocalProfileSettingPrefixes.contains(where: key.hasPrefix)
    }

    static func validatedBackupSettingValue(from data: Data, forKey key: String) -> Any? {
        guard data.count <= maximumProfileSettingValueBytes else { return nil }
        if let scope = MediaStateSettingRegistry.scope(for: key) {
            guard scope.appliesToCurrentPlatform else { return nil }
            return MediaStateSettingValueValidator.validatedValue(from: data, forKey: key)
        }
        return try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        )
    }

    static func servicesSettingParticipatesInPrivateCloud(_ key: String) -> Bool {
        LunaSettingsRegistry.scope(for: key) == .services
            && !BackupData.cloudUnsafeServicesSettingsKeys.contains(key)
            && !BackupData.isLegacySourceSetting(key)
            && !BackupData.isTypedMangayomiMediaSetting(key)
    }

    static func missingAuthoritativeServicesSettingKeys(
        current: Set<String>,
        incoming: Set<String>,
        capturedCompletely: Bool
    ) -> [String] {
        guard capturedCompletely else { return [] }
        return current.filter {
            servicesSettingParticipatesInPrivateCloud($0)
                && !incoming.contains($0)
        }.sorted()
    }

    private static func restoreServicesSettings(
        _ settings: [String: Data],
        capturedCompletely: Bool,
        to store: UserDefaults,
        preserving deviceLocalSourceIDs: Set<String>
    ) {
        let keys = orderedRawServicesSettingKeys(settings)
        let incomingKeys = Set(keys)
        let missingKeys = missingAuthoritativeServicesSettingKeys(
            current: Set(store.dictionaryRepresentation().keys),
            incoming: incomingKeys,
            capturedCompletely: capturedCompletely
        )
        for key in missingKeys {
            let resetValue = ExperimentalCloudLocalSourceSelectionPolicy.restoredValue(
                [String](),
                forKey: key,
                currentStore: store,
                preserving: deviceLocalSourceIDs
            )
            if let retained = resetValue as? [String], !retained.isEmpty {
                store.set(retained, forKey: key)
            } else {
                store.removeObject(forKey: key)
            }
        }
        for key in keys.prefix(maximumProfileSettingKeys) {
            guard let data = settings[key],
                  let decodedValue = validatedBackupSettingValue(
                    from: data,
                    forKey: key
                  ) else { continue }
            let value = ExperimentalCloudLocalSourceSelectionPolicy.restoredValue(
                decodedValue,
                forKey: key,
                currentStore: store,
                preserving: deviceLocalSourceIDs
            )
            store.set(value, forKey: key)
        }
    }

    private static func orderedRawServicesSettingKeys(
        _ settings: [String: Data]
    ) -> [String] {
        settings.keys.filter {
            servicesSettingParticipatesInPrivateCloud($0)
        }.sorted { lhs, rhs in
            let lhsIsRegistered = MediaStateSettingRegistry.scope(for: lhs) != nil
            let rhsIsRegistered = MediaStateSettingRegistry.scope(for: rhs) != nil
            if lhsIsRegistered != rhsIsRegistered { return lhsIsRegistered }
            return lhs < rhs
        }
    }

    private static func isLunaSettingKey(_ key: String) -> Bool {
        guard let first = key.first, first.isASCII, first.isLowercase else { return false }
        return !key.hasPrefix("com.")
    }

    private static func captureProfileScopedSettings(forProfile profileID: UUID) throws -> [String: Data] {
        let store = ProfileSettingsStore.shared.store(for: profileID)
        let domainName = profileID == ProfileManager.defaultProfileID
            ? (Bundle.main.bundleIdentifier ?? "app.Eclipse")
            : ProfileSettingsStore.suiteName(for: profileID)
        let domain = UserDefaults.standard.persistentDomain(forName: domainName) ?? [:]

        var seen = Set(MediaStateSettingRegistry.allKeys.filter(carriesProfileScopedSetting))
        var keys = seen.sorted()
        keys.append(contentsOf: domain.keys.filter {
            carriesProfileScopedSetting($0) && seen.insert($0).inserted
        }.sorted())

        var result: [String: Data] = [:]
        var oversizedKeys: [String] = []
        var unencodableKeys: [String] = []
        for key in keys {
            guard let value = store.object(forKey: key) else { continue }
            guard PropertyListSerialization.propertyList(value, isValidFor: .binary),
                  let data = try? PropertyListSerialization.data(
                    fromPropertyList: value,
                    format: .binary,
                    options: 0
                  ) else {
                unencodableKeys.append(key)
                continue
            }
            guard data.count <= maximumProfileSettingValueBytes else {
                oversizedKeys.append(key)
                continue
            }
            guard result.count < maximumProfileSettingKeys else {
                throw NSError(
                    domain: "LunaBackupCapture",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Profile settings exceed the backup limit for profile \\(profileID). No incomplete cloud snapshot was created."]
                )
            }
            result[key] = data
        }
        guard oversizedKeys.isEmpty, unencodableKeys.isEmpty else {
            let omitted = (oversizedKeys + unencodableKeys).sorted().prefix(8).joined(separator: ", ")
            throw NSError(
                domain: "LunaBackupCapture",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Could not safely capture every profile setting for profile \\(profileID) (\\(omitted)). No incomplete cloud snapshot was created."]
            )
        }
        return result
    }

    private func isSkyStreamBackupDomainReady() -> Bool {
        skyStreamBackupDomainReadiness() == .ready
    }

    private func skyStreamBackupDomainReadiness() -> ExperimentalCloudBackupDomainReadiness {
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS)
        var readiness = ExperimentalCloudBackupDomainReadiness.loading
        performOnMainThread {
            readiness = MainActor.assumeIsolated {
                let manager = SkyStreamPluginManager.shared
                if manager.isLoaded { return .ready }
                return manager.lastErrorMessage == nil ? .loading : .unavailable
            }
        }
        return readiness
#else
        return .ready
#endif
    }

    func restoreManualBackup(
        from url: URL,
        scope: ManualBackupRestoreScope
    ) async -> Bool {
#if os(iOS) || os(macOS)
        guard let syncSession = await MainActor.run(body: {
            ExperimentalCloudSyncManager.shared.beginManualRestore(
                keepsChangesOnThisDevice: scope.keepsChangesOnThisDevice
            )
        }) else {
            Logger.shared.log(
                "Backup restore waited because a cloud operation is still active",
                type: "CloudSync"
            )
            return false
        }

        let succeeded: Bool
        if #available(iOS 17.0, *) {
            succeeded = await MediaStateSyncManager.shared
                .performAuthoritativeSnapshotRestore {
                    await self.restoreBackup(from: url)
                }
        } else {
            succeeded = await restoreBackup(from: url)
        }
        await MainActor.run {
            ExperimentalCloudSyncManager.shared.finishManualRestore(
                syncSession,
                succeeded: succeeded
            )
        }
        return succeeded
#else
        return await restoreBackup(from: url)
#endif
    }

    func restoreBackup(
        from url: URL,
        preservesSyncedMediaState: Bool = false
    ) async -> Bool {
        do {
            let jsonData = try BoundedLocalStoreReader.read(
                from: url,
                maximumBytes: Self.maximumManualBackupFileBytes
            )
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601

            var backupData: BackupData

            do {
                backupData = try decoder.decode(BackupData.self, from: jsonData)
                backupData = migratingNuvioSharedPayloadsForRestore(backupData)
                Logger.shared.log("Backup decoded successfully", type: "Info")
            } catch {
                Logger.shared.log("Standard decode failed, attempting lenient restore: \(error.localizedDescription)", type: "Info")

                guard let decodedBackupData = tryLenientDecode(from: jsonData) else {
                    Logger.shared.log("Lenient decode also failed", type: "Error")
                    return false
                }
                let backupData = migratingNuvioSharedPayloadsForRestore(decodedBackupData)

                Logger.shared.log("Lenient decode succeeded with partial data", type: "Info")
                let intendedScope = activeProfileScopeToken()
                let restoreStart = try await beginShareServicesRestoreTransaction(
                    for: backupData,
                    expectedScope: intendedScope
                )
                let shareServicesTransaction = restoreStart.transaction
                let restoreScope = restoreStart.scope

                let ownsTopLevelSources = appliesTopLevelSourceData(
                    backupData,
                    activeProfileID: restoreScope.profileID
                )
                guard await restoreSkyStreamSnapshotAndWaitIfSupported(
                    ownsTopLevelSources ? backupData.skyStream : nil,
                    expectedScope: restoreScope
                ) else {
                    await restoreShareServicesModeAfterFailedRestore(shareServicesTransaction)
                    return false
                }
                guard await restoreNuvioSnapshotIfSupported(
                    ownsTopLevelSources ? backupData.nuvioPlugins : nil,
                    expectedScope: restoreScope
                ) else {
                    await restoreShareServicesModeAfterFailedRestore(shareServicesTransaction)
                    return false
                }
                guard let postApply = await applyBackupDataIfScopeIsCurrent(
                    backupData,
                    preservingLegacyCloudMediaState: preservesSyncedMediaState,
                    expectedScope: restoreScope
                ) else {
                    await restoreShareServicesModeAfterFailedRestore(shareServicesTransaction)
                    return false
                }
                let postApplyScope = postApply.scope
                await SkyStreamPluginManager.shared.captureSourceDefaultsState(
                    expectedScopeGeneration: postApplyScope.servicesGeneration
                )
                await repairActiveProfileSkyStreamStateIfNeeded(
                    backupData,
                    expectedScope: postApplyScope
                )
                guard await reloadSourceManagersAfterRestore(
                expectedScope: postApplyScope
            ) else {
                    await restoreShareServicesModeAfterFailedRestore(shareServicesTransaction)
                    return false
                }
                completeShareServicesRestoreTransaction(shareServicesTransaction)
                return true
            }

            let intendedScope = activeProfileScopeToken()
            let restoreStart = try await beginShareServicesRestoreTransaction(
                for: backupData,
                expectedScope: intendedScope
            )
            let shareServicesTransaction = restoreStart.transaction
            let restoreScope = restoreStart.scope
            let ownsTopLevelSources = appliesTopLevelSourceData(
                backupData,
                activeProfileID: restoreScope.profileID
            )
            guard await restoreSkyStreamSnapshotAndWaitIfSupported(
                ownsTopLevelSources ? backupData.skyStream : nil,
                expectedScope: restoreScope
            ) else {
                await restoreShareServicesModeAfterFailedRestore(shareServicesTransaction)
                return false
            }
            guard await restoreNuvioSnapshotIfSupported(
                ownsTopLevelSources ? backupData.nuvioPlugins : nil,
                expectedScope: restoreScope
            ) else {
                await restoreShareServicesModeAfterFailedRestore(shareServicesTransaction)
                return false
            }
            guard let postApply = await applyBackupDataIfScopeIsCurrent(
                backupData,
                preservingLegacyCloudMediaState: preservesSyncedMediaState,
                expectedScope: restoreScope
            ) else {
                await restoreShareServicesModeAfterFailedRestore(shareServicesTransaction)
                return false
            }
            let postApplyScope = postApply.scope
            await SkyStreamPluginManager.shared.captureSourceDefaultsState(
                expectedScopeGeneration: postApplyScope.servicesGeneration
            )
            await repairActiveProfileSkyStreamStateIfNeeded(
                backupData,
                expectedScope: postApplyScope
            )
            guard await reloadSourceManagersAfterRestore(
                expectedScope: postApplyScope
            ) else {
                await restoreShareServicesModeAfterFailedRestore(shareServicesTransaction)
                return false
            }
            completeShareServicesRestoreTransaction(shareServicesTransaction)
            return true
        } catch {
            Logger.shared.log("Failed to restore backup: \(error.localizedDescription)", type: "Error")
            return false
        }
    }

    private func tryLenientDecode(from jsonData: Data) -> BackupData? {
        guard let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return nil
        }

        let lenientDecoder = JSONDecoder()
        lenientDecoder.dateDecodingStrategy = .iso8601

        let createdDate: Date
        if let dateString = json["createdDate"] as? String {
            let formatter = ISO8601DateFormatter()
            createdDate = formatter.date(from: dateString) ?? Date()
        } else {
            createdDate = Date()
        }

        let version = json["version"] as? String ?? "1.0"
        let accentColor = BackupData.backupColorData(from: json["accentColor"])
        let settingsGradientColor = BackupData.backupColorData(from: json["settingsGradientColor"])
        let tmdbLanguage = json["tmdbLanguage"] as? String ?? "en-US"
        let selectedAppearance = BackupData.sanitizedAppearance(json["selectedAppearance"] as? String)
        let enableSubtitlesByDefault = json["enableSubtitlesByDefault"] as? Bool ?? false
        let defaultSubtitleLanguage = json["defaultSubtitleLanguage"] as? String ?? "en"
        let playerSubtitleAppearanceEnabled = json["playerSubtitleAppearanceEnabled"] as? Bool
            ?? json["enableVLCSubtitleEditMenu"] as? Bool
            ?? true
        let preferredAutoAudioLanguage = json["preferredAutoAudioLanguage"] as? String ?? "en"
        let preferredAnimeAudioLanguage = json["preferredAnimeAudioLanguage"] as? String ?? "en"
        let inAppPlayer = Settings.normalizedInAppPlayer(json["inAppPlayer"] as? String ?? json["playerChoice"] as? String)
        let localNotificationSubscriptions = BackupData.sanitizedLocalNotificationSubscriptions(
            json["localNotificationSubscriptions"] as? String
        )
        let localNotificationEpisodeReminders = BackupData.sanitizedLocalNotificationEpisodeReminders(
            json["localNotificationEpisodeReminders"] as? String
        )
        let localNotificationEpisodeLeadTime = BackupData.sanitizedLocalNotificationEpisodeLeadTime(
            json["localNotificationEpisodeLeadTime"] as? Int
        )
        let localNotificationSeasonLeadTime = BackupData.sanitizedLocalNotificationSeasonLeadTime(
            json["localNotificationSeasonLeadTime"] as? Int
        )
        let localNotificationIncludeAnimeSpecials = json["localNotificationIncludeAnimeSpecials"] as? Bool

        let defaultPlaybackSpeed = BackupData.sanitizedDefaultPlaybackSpeed(
            json["defaultPlaybackSpeed"] as? Double
        )
        let holdSpeedPlayer = BackupData.sanitizedHoldSpeedPlayer(
            json["holdSpeedPlayer"] as? Double
        )
        let externalPlayer = json["externalPlayer"] as? String ?? "none"
        let preferDownloadedMedia = json["preferDownloadedMedia"] as? Bool ?? false
        let alwaysLandscape = json["alwaysLandscape"] as? Bool ?? false
        let playerPlaybackLockEnabled = json["playerPlaybackLockEnabled"] as? Bool ?? PlayerPlaybackLockSettings.defaultEnabled
        let aniSkipEnabled = json["aniSkipEnabled"] as? Bool ?? true
        let introDBEnabled = json["introDBEnabled"] as? Bool ?? true
        let introDBAppEnabled = json["introDBAppEnabled"] as? Bool ?? true
        let aniSkipAutoSkip = json["aniSkipAutoSkip"] as? Bool ?? false
        let skip85sEnabled = json["skip85sEnabled"] as? Bool ?? false
        let skip85sAlwaysVisible = json["skip85sAlwaysVisible"] as? Bool ?? false
        let showNextEpisodeButton = json["showNextEpisodeButton"] as? Bool ?? true
        let showEpisodeBrowserButton = json["showEpisodeBrowserButton"] as? Bool ?? json["showVLCEpisodeBrowserButton"] as? Bool ?? true
        let showPlayerServicesButton = json["showPlayerServicesButton"] as? Bool ?? false
        let showNextEpisodePosterButton = json["showNextEpisodePosterButton"] as? Bool ?? false
        let nextEpisodeThreshold = BackupData.sanitizedNextEpisodeThreshold(
            json["nextEpisodeThreshold"] as? Double
        )
        let nextEpisodeSkipFillerEnabled = json["nextEpisodeSkipFillerEnabled"] as? Bool ?? NextEpisodeFillerSettings.defaultEnabled
        let playerBrightnessGestureEnabled = json["playerBrightnessGestureEnabled"] as? Bool ?? json["vlcBrightnessGestureEnabled"] as? Bool ?? false
        let playerVolumeGestureEnabled = json["playerVolumeGestureEnabled"] as? Bool ?? json["vlcVolumeGestureEnabled"] as? Bool ?? false
        let playerTwoFingerTapPlayPauseEnabled = json["playerTwoFingerTapPlayPauseEnabled"] as? Bool ?? true
        let playerCenterTapPlayPauseEnabled = json["playerCenterTapPlayPauseEnabled"] as? Bool ?? true
        let playerDoubleTapSeekEnabled = json["playerDoubleTapSeekEnabled"] as? Bool ?? json["vlcDoubleTapSeekEnabled"] as? Bool ?? true
        let playerDoubleTapSeekSeconds = BackupData.sanitizedPlayerDoubleTapSeekSeconds(
            json["playerDoubleTapSeekSeconds"] as? Double
                ?? json["vlcDoubleTapSeekSeconds"] as? Double
        )
        let playerOpenSubtitlesEnabled = json["playerOpenSubtitlesEnabled"] as? Bool ?? json["vlcOpenSubtitlesEnabled"] as? Bool ?? false
        let playerOpenSubtitlesAutoFallbackEnabled = json["playerOpenSubtitlesAutoFallbackEnabled"] as? Bool ?? json["vlcOpenSubtitlesAutoFallbackEnabled"] as? Bool ?? true
        let playerPerformanceOverlayEnabled = json["playerPerformanceOverlayEnabled"] as? Bool ?? false
        let mpvForegroundFPSRaw = BackupData.optionalInt(
            from: json["mpvForegroundFPS"],
            defaultValue: 30
        )
        let mpvForegroundFPS = mpvForegroundFPSRaw == 60 ? 60 : 30
        let mpvRenderBackend = BackupData.sanitizedMPVRenderBackend(json["mpvRenderBackend"] as? String)
        let mpvMetalQualityProfile = BackupData.sanitizedMPVMetalQualityProfile(json["mpvMetalQualityProfile"] as? String)
        let mpvUpscalingMode = BackupData.sanitizedMPVUpscalingMode(json["mpvUpscalingMode"] as? String)
        let mpvNeuralUpscaler = BackupData.sanitizedMPVNeuralUpscaler(json["mpvNeuralUpscaler"] as? String)
        let mpvNeuralUpscalerTV = BackupData.sanitizedMPVNeuralUpscaler(json["mpvNeuralUpscalerTV"] as? String)
        let mpvPlayerSkin = BackupData.sanitizedMPVPlayerSkin(json["mpvPlayerSkin"] as? String)
        let mpvPlayerSkinCustomPrimaryColor = BackupData.backupColorData(from: json["mpvPlayerSkinCustomPrimaryColor"])
        let mpvPlayerSkinCustomSecondaryColor = BackupData.backupColorData(from: json["mpvPlayerSkinCustomSecondaryColor"])
        let mpvPlayerSkinAnimationsEnabled = json["mpvPlayerSkinAnimationsEnabled"] as? Bool ?? MPVPlayerSkinSettings.defaultAnimationsEnabled
        let mpvPlayerSkinTintControlsOnly = json["mpvPlayerSkinTintControlsOnly"] as? Bool ?? MPVPlayerSkinSettings.defaultTintControlsOnly
        let mpvPictureInPictureEnabled = json["mpvPictureInPictureEnabled"] as? Bool ?? true
        let mpvAppExitPictureInPictureEnabled = json["mpvAppExitPictureInPictureEnabled"] as? Bool ?? false
        let mpvHDRMode = MPVHDRMode(rawValue: json["mpvHDRMode"] as? String ?? MPVHDRMode.defaultMode.rawValue)?.rawValue ?? MPVHDRMode.defaultMode.rawValue
        let mpvSurroundSoundEnabled = json["mpvSurroundSoundEnabled"] as? Bool ?? true
        let mpvDolbyAtmosEnabled = json["mpvDolbyAtmosEnabled"] as? Bool ?? true
        let mpvDolbyVisionEnabled = json["mpvDolbyVisionEnabled"] as? Bool ?? true
        let smartInAppPlayerChoosingEnabled = json["smartInAppPlayerChoosingEnabled"] as? Bool ?? false
        let experimentalFeaturesEnabled = json["experimentalFeaturesEnabled"] as? Bool
        let experimentalFeaturesLastChangedAt = BackupData.sanitizedExperimentalFeaturesLastChangedAt(
            json["experimentalFeaturesLastChangedAt"] as? Double
        )
        let experimentalMPVPreloadEnabled = json["experimentalMPVPreloadEnabled"] as? Bool ?? true
        let experimentalMPVSmoothTransitionEnabled = json["experimentalMPVSmoothTransitionEnabled"] as? Bool ?? true
        let experimentalMPVPreloadCellularEnabled = json["experimentalMPVPreloadCellularEnabled"] as? Bool ?? false
        let experimentalMPVPreloadWifiLimitMB = ExperimentalFeatureState.resolvedMPVPreloadWifiLimitMB(BackupData.optionalInt(from: json["experimentalMPVPreloadWifiLimitMB"], defaultValue: ExperimentalFeatureState.mpvPreloadWifiDefaultLimitMB))
        let experimentalMPVPreloadCellularLimitMB = ExperimentalFeatureState.resolvedMPVPreloadCellularLimitMB(BackupData.optionalInt(from: json["experimentalMPVPreloadCellularLimitMB"], defaultValue: ExperimentalFeatureState.mpvPreloadCellularDefaultLimitMB))
        let experimentalMPVShowRemainingTime = json["experimentalMPVShowRemainingTime"] as? Bool ?? true
        let experimentalMPVPreciseProgress = json["experimentalMPVPreciseProgress"] as? Bool ?? true
        let experimentalMPVIgnoreSpecialSubtitleStyles = json["experimentalMPVIgnoreSpecialSubtitleStyles"] as? Bool ?? false
        let experimentalMPVPreloadAutoClear = json["experimentalMPVPreloadAutoClear"] as? Bool ?? true

        let subtitleForegroundColor = BackupData.backupColorData(from: json["subtitleForegroundColor"])
        let subtitleStrokeColor = BackupData.backupColorData(from: json["subtitleStrokeColor"])
        let subtitleStrokeWidth = BackupData.sanitizedSubtitleStrokeWidth(
            json["subtitleStrokeWidth"] as? Double
        )
        let subtitleFontSize = BackupData.sanitizedSubtitleFontSize(
            json["subtitleFontSize"] as? Double
        )
        let subtitleVerticalOffset = BackupData.sanitizedSubtitleVerticalOffset(
            json["subtitleVerticalOffset"] as? Double
        )
        let subtitlesVisible = json["subtitlesVisible"] as? Bool ?? false

        let hideSplashScreen = json["hideSplashScreen"] as? Bool
        let modeSwitchAnimationEnabled = json["modeSwitchAnimationEnabled"] as? Bool ?? ModeSwitchAnimationSettings.defaultEnabled
        let seasonMenu = json["seasonMenu"] as? Bool ?? false
        let horizontalEpisodeList = json["horizontalEpisodeList"] as? Bool ?? false
        let mediaDetailTitleArtworkEnabled = json["mediaDetailTitleArtworkEnabled"] as? Bool ?? MediaDetailTitleArtworkSettings.defaultEnabled
        let mediaDetailAlternatePosterEnabled = json["mediaDetailAlternatePosterEnabled"] as? Bool ?? MediaDetailAlternatePosterSettings.defaultEnabled
        let mediaDetailSimilarTitlesEnabled = json["mediaDetailSimilarTitlesEnabled"] as? Bool ?? MediaDetailSimilarTitlesSettings.defaultEnabled
        let homeAnimatedBackgroundEnabled = json["homeAnimatedBackgroundEnabled"] as? Bool
        let homeAnimatedBackgroundQuality = BackupData.sanitizedAmbientBackgroundQuality(json["homeAnimatedBackgroundQuality"] as? String)
        let homeAnimatedBackgroundFrameRate = BackupData.sanitizedAmbientBackgroundFrameRate(json["homeAnimatedBackgroundFrameRate"] as? String)
        let appPerformanceOverlayEnabled = json["appPerformanceOverlayEnabled"] as? Bool ?? AppPerformanceOverlaySettings.defaultEnabled
        let experimentalMediaDesignPreset = BackupData.sanitizedExperimentalMediaDesignPreset(json["experimentalMediaDesignPreset"] as? String)
        let experimentalHeroBleedLevel = BackupData.sanitizedExperimentalHeroBleedLevel(json["experimentalHeroBleedLevel"] as? String)
        let experimentalMultiGradientPalette = BackupData.sanitizedExperimentalMultiGradientPalette(json["experimentalMultiGradientPalette"] as? String)
        let experimentalHeroHeightScale = BackupData.sanitizedExperimentalHeroHeightScale(BackupData.optionalDouble(from: json["experimentalHeroHeightScale"], defaultValue: ExperimentalVisualTuning.defaultHeroHeightScale))
        let experimentalHeroBleedStrength = BackupData.sanitizedExperimentalHeroBleedStrength(BackupData.optionalDouble(from: json["experimentalHeroBleedStrength"], defaultValue: ExperimentalVisualTuning.defaultHeroBleedStrength))
        let experimentalHeroFadeDistanceScale = BackupData.sanitizedExperimentalHeroFadeDistanceScale(BackupData.optionalDouble(from: json["experimentalHeroFadeDistanceScale"], defaultValue: ExperimentalVisualTuning.defaultHeroFadeDistanceScale))
        let experimentalSectionSpacingScale = BackupData.sanitizedExperimentalSectionSpacingScale(BackupData.optionalDouble(from: json["experimentalSectionSpacingScale"], defaultValue: ExperimentalVisualTuning.defaultSectionSpacingScale))
        let experimentalCardRadiusScale = BackupData.sanitizedExperimentalCardRadiusScale(BackupData.optionalDouble(from: json["experimentalCardRadiusScale"], defaultValue: ExperimentalVisualTuning.defaultCardRadiusScale))
        let experimentalMediaCardScale = BackupData.sanitizedExperimentalMediaCardScale(BackupData.optionalDouble(from: json["experimentalMediaCardScale"], defaultValue: ExperimentalVisualTuning.defaultMediaCardScale))
        let experimentalGlassStrength = BackupData.sanitizedExperimentalGlassStrength(BackupData.optionalDouble(from: json["experimentalGlassStrength"], defaultValue: ExperimentalVisualTuning.defaultGlassStrength))
        let experimentalGradientBaseDarkness = BackupData.sanitizedExperimentalGradientBaseDarkness(BackupData.optionalDouble(from: json["experimentalGradientBaseDarkness"], defaultValue: ExperimentalVisualTuning.defaultGradientBaseDarkness))
        let experimentalGradientAccentIntensity = BackupData.sanitizedExperimentalGradientAccentIntensity(BackupData.optionalDouble(from: json["experimentalGradientAccentIntensity"], defaultValue: ExperimentalVisualTuning.defaultGradientAccentIntensity))
        let experimentalGradientScrollMotion = BackupData.sanitizedExperimentalGradientScrollMotion(BackupData.optionalDouble(from: json["experimentalGradientScrollMotion"], defaultValue: ExperimentalVisualTuning.defaultGradientScrollMotion))
        let experimentalGradientUseCustomColors = json["experimentalGradientUseCustomColors"] as? Bool ?? false
        let experimentalGradientColorA = BackupData.backupColorData(from: json["experimentalGradientColorA"])
        let experimentalGradientColorB = BackupData.backupColorData(from: json["experimentalGradientColorB"])
        let experimentalGradientColorC = BackupData.backupColorData(from: json["experimentalGradientColorC"])
        let atmosphereStyle = BackupData.sanitizedAtmosphereStyle(json["atmosphereStyle"] as? String)
        let atmosphereSolidColorSource = BackupData.sanitizedAtmosphereSolidColorSource(json["atmosphereSolidColorSource"] as? String)
        let atmosphereSolidColor = BackupData.backupColorData(from: json["atmosphereSolidColor"])
        let mediaDetailElementOrder = BackupData.sanitizedMediaDetailElementOrder(json["mediaDetailElementOrder"] as? String)
        let mediaDetailHiddenElements = BackupData.sanitizedMediaDetailHiddenElements(json["mediaDetailHiddenElements"] as? String)
        let mediaColumnsPortrait = json["mediaColumnsPortrait"] as? Int ?? 3
        let mediaColumnsLandscape = json["mediaColumnsLandscape"] as? Int ?? 5

        let autoClearCacheEnabled = json["autoClearCacheEnabled"] as? Bool ?? false
        let autoClearCacheThresholdMB = BackupData.sanitizedAutoClearCacheThresholdMB(
            json["autoClearCacheThresholdMB"] as? Double
        )
        let highQualityThreshold = BackupData.sanitizedHighQualityThreshold(
            json["highQualityThreshold"] as? Double
        )
        let backgroundHLSPipelineEnabled = json["backgroundHLSPipelineEnabled"] as? Bool ?? false
        let autoUpdateServicesEnabled = json["autoUpdateServicesEnabled"] as? Bool ?? true
        let servicesAutoModeEnabled = json["servicesAutoModeEnabled"] as? Bool ?? AutoModeSettings.defaultEnabled
        let servicesAutoSelectEpisodesEnabled = json["servicesAutoSelectEpisodesEnabled"] as? Bool ?? false
        let servicesAutoModeErrorIntelligenceEnabled = json["servicesAutoModeErrorIntelligenceEnabled"] as? Bool ?? AutoModeErrorIntelligenceSettings.defaultEnabled
        let servicesAutoModeSourceIds = BackupData.sanitizedStringList(BackupData.stringList(from: json["servicesAutoModeSourceIds"]))
        let servicesAutoModeSourceOrderIds = BackupData.sanitizedStringList(BackupData.stringList(from: json["servicesAutoModeSourceOrderIds"]))
        let servicesAutoModeQualityPreference = AutoModeQualityPreference.sanitizedRawValue(json["servicesAutoModeQualityPreference"] as? String)
        let servicesResultMinimumSimilarity = BackupData.sanitizedServicesResultMinimumSimilarity(
            BackupData.optionalDouble(from: json["servicesResultMinimumSimilarity"], defaultValue: ServicesResultRankingSettings.defaultMinimumSimilarity)
        )
        let servicesDropMismatchedResults = json["servicesDropMismatchedResults"] as? Bool ?? ServicesResultRankingSettings.defaultDropMismatchedResults
        let servicesStremioStyleSheetEnabled = json["servicesStremioStyleSheetEnabled"] as? Bool ?? ServicesSheetPresentationSettings.defaultStremioStyleEnabled
        let servicesIncludedStreamLanguages = StreamLanguageFilter.sanitizedLanguageList(BackupData.stringList(from: json["servicesIncludedStreamLanguages"]))
        let servicesHiddenStreamLanguages = StreamLanguageFilter.sanitizedLanguageList(BackupData.stringList(from: json["servicesHiddenStreamLanguages"]))
        let servicesHideStreamsWithoutLanguageData = json["servicesHideStreamsWithoutLanguageData"] as? Bool ?? false
        let servicesAssumeOriginalAudio = json["servicesAssumeOriginalAudio"] as? Bool ?? false
        let servicesTreatDubbedAnimeAsEnglish = json["servicesTreatDubbedAnimeAsEnglish"] as? Bool ?? false
        let servicesHiddenStreamQualities = StreamLanguageFilter.sanitizedQualityHeights(BackupData.intList(from: json["servicesHiddenStreamQualities"]))
        let servicesHideStreamsWithoutDetectedQuality = json["servicesHideStreamsWithoutDetectedQuality"] as? Bool ?? false
        let servicesExtraRulesSourceIds: [String]?
        if let rawSourceIds = json["servicesExtraRulesSourceIds"] as? [String] {
            servicesExtraRulesSourceIds = StreamLanguageFilter.sanitizedExtraRulesSourceIds(rawSourceIds)
        } else {
            servicesExtraRulesSourceIds = nil
        }
        let githubReleaseAutoCheckEnabled = json["githubReleaseAutoCheckEnabled"] as? Bool ?? true
        let githubReleaseUpdateAvailable = json["githubReleaseUpdateAvailable"] as? Bool ?? false
        let githubReleaseLatestVersion = json["githubReleaseLatestVersion"] as? String ?? ""
        let githubReleaseURL = json["githubReleaseURL"] as? String ?? ""
        let githubReleaseShowAlertPending = json["githubReleaseShowAlertPending"] as? Bool ?? false
        let githubReleaseLastPromptedVersion = json["githubReleaseLastPromptedVersion"] as? String ?? ""
        let filterHorrorContent = json["filterHorror"] as? Bool ?? false
        let selectedSimilarityAlgorithm = BackupData.sanitizedSimilarityAlgorithm(json["selectedSimilarityAlgorithm"] as? String)

        // Lenient restore may salvage independent fields, but a destructive
        // domain is authoritative only when its entire payload decodes. A
        // malformed member must not turn the rest into a partial replacement.
        let decodedCollections = decodeBackupJSONValue(
            [BackupCollection].self,
            from: json["collections"],
            using: lenientDecoder
        )
        let decodedProgressData = decodeBackupJSONValue(
            ProgressData.self,
            from: json["progressData"],
            using: lenientDecoder
        )
        let decodedServices = decodeBackupJSONValue(
            [BackupService].self,
            from: json["services"],
            using: lenientDecoder
        )
        let collections = decodedCollections ?? []
        let progressData = decodedProgressData ?? ProgressData()
        let services = decodedServices ?? []

        let stremioAddons = decodeBackupJSONValue(
            [BackupStremioAddon].self,
            from: json["stremioAddons"],
            using: lenientDecoder
        )

        var skyStream: SkyStreamBackupSnapshot? = nil
        if let skyStreamValue = json["skyStream"],
           JSONSerialization.isValidJSONObject(skyStreamValue),
           let skyStreamJSON = try? JSONSerialization.data(withJSONObject: skyStreamValue) {
            skyStream = try? lenientDecoder.decode(SkyStreamBackupSnapshot.self, from: skyStreamJSON)
        }

        var nuvioPlugins: NuvioStoredPluginsState? = nil
        if let nuvioValue = json["nuvioPlugins"],
           JSONSerialization.isValidJSONObject(nuvioValue),
           let nuvioJSON = try? JSONSerialization.data(withJSONObject: nuvioValue) {
            nuvioPlugins = try? lenientDecoder.decode(NuvioStoredPluginsState.self, from: nuvioJSON)
        }

        let searchHistory = BackupSearchHistory(jsonValue: json["searchHistory"])


        let decodedUserRatings: [String: Double]? = decodeBackupJSONValue(
            [String: Double].self,
            from: json["userRatings"],
            using: lenientDecoder
        ) ?? decodeBackupJSONValue(
            [String: Int].self,
            from: json["userRatings"],
            using: lenientDecoder
        ).map { $0.mapValues(Double.init) }
        let decodedUserRatingNotes = decodeBackupJSONValue(
            [String: String].self,
            from: json["userRatingNotes"],
            using: lenientDecoder
        )
        let userRatings = BackupData.sanitizedUserRatings(decodedUserRatings ?? [:])
        let userRatingNotes = BackupData.sanitizedUserRatingNotes(decodedUserRatingNotes ?? [:])
        let userRatingLegacyAttachments = BackupData.sanitizedUserRatingLegacyAttachments(
            decodeBackupJSONValue([String: UserRatingManager.LegacyAttachmentReceipt].self,
                                  from: json["userRatingLegacyAttachments"], using: lenientDecoder)
        )

        let mediaStateSettings = BackupData.mediaStateSettings(fromJSONValue: json["mediaStateSettings"])
        let collectionsPresent = decodedCollections != nil
        let progressDataPresent = decodedProgressData != nil
        let servicesPresent = decodedServices != nil
        let userRatingsPresent = decodedUserRatings != nil && decodedUserRatingNotes != nil

        var lenient = BackupData(
            version: version,
            createdDate: createdDate,
            accentColor: accentColor,
            settingsGradientColor: settingsGradientColor,
            tmdbLanguage: tmdbLanguage,
            selectedAppearance: selectedAppearance,
            enableSubtitlesByDefault: enableSubtitlesByDefault,
            defaultSubtitleLanguage: defaultSubtitleLanguage,
            playerSubtitleAppearanceEnabled: playerSubtitleAppearanceEnabled,
            preferredAutoAudioLanguage: preferredAutoAudioLanguage,
            preferredAnimeAudioLanguage: preferredAnimeAudioLanguage,
            inAppPlayer: inAppPlayer,
            localNotificationSubscriptions: localNotificationSubscriptions,
            localNotificationEpisodeReminders: localNotificationEpisodeReminders,
            localNotificationEpisodeLeadTime: localNotificationEpisodeLeadTime,
            localNotificationSeasonLeadTime: localNotificationSeasonLeadTime,
            localNotificationIncludeAnimeSpecials: localNotificationIncludeAnimeSpecials,
            defaultPlaybackSpeed: defaultPlaybackSpeed,
            holdSpeedPlayer: holdSpeedPlayer,
            externalPlayer: externalPlayer,
            preferDownloadedMedia: preferDownloadedMedia,
            alwaysLandscape: alwaysLandscape,
            playerPlaybackLockEnabled: playerPlaybackLockEnabled,
            aniSkipEnabled: aniSkipEnabled,
            introDBEnabled: introDBEnabled,
            introDBAppEnabled: introDBAppEnabled,
            aniSkipAutoSkip: aniSkipAutoSkip,
            skip85sEnabled: skip85sEnabled,
            skip85sAlwaysVisible: skip85sAlwaysVisible,
            showNextEpisodeButton: showNextEpisodeButton,
            showEpisodeBrowserButton: showEpisodeBrowserButton,
            showPlayerServicesButton: showPlayerServicesButton,
            showNextEpisodePosterButton: showNextEpisodePosterButton,
            nextEpisodeThreshold: nextEpisodeThreshold,
            nextEpisodeSkipFillerEnabled: nextEpisodeSkipFillerEnabled,
            playerBrightnessGestureEnabled: playerBrightnessGestureEnabled,
            playerVolumeGestureEnabled: playerVolumeGestureEnabled,
            playerTwoFingerTapPlayPauseEnabled: playerTwoFingerTapPlayPauseEnabled,
            playerCenterTapPlayPauseEnabled: playerCenterTapPlayPauseEnabled,
            playerDoubleTapSeekEnabled: playerDoubleTapSeekEnabled,
            playerDoubleTapSeekSeconds: playerDoubleTapSeekSeconds,
            playerOpenSubtitlesEnabled: playerOpenSubtitlesEnabled,
            playerOpenSubtitlesAutoFallbackEnabled: playerOpenSubtitlesAutoFallbackEnabled,
            playerPerformanceOverlayEnabled: playerPerformanceOverlayEnabled,
            mpvForegroundFPS: mpvForegroundFPS,
            mpvRenderBackend: mpvRenderBackend,
            mpvMetalQualityProfile: mpvMetalQualityProfile,
            mpvUpscalingMode: mpvUpscalingMode,
            mpvNeuralUpscaler: mpvNeuralUpscaler,
            mpvNeuralUpscalerTV: mpvNeuralUpscalerTV,
            mpvPlayerSkin: mpvPlayerSkin,
            mpvPlayerSkinCustomPrimaryColor: mpvPlayerSkinCustomPrimaryColor,
            mpvPlayerSkinCustomSecondaryColor: mpvPlayerSkinCustomSecondaryColor,
            mpvPlayerSkinAnimationsEnabled: mpvPlayerSkinAnimationsEnabled,
            mpvPlayerSkinTintControlsOnly: mpvPlayerSkinTintControlsOnly,
            mpvPictureInPictureEnabled: mpvPictureInPictureEnabled,
            mpvAppExitPictureInPictureEnabled: mpvAppExitPictureInPictureEnabled,
            mpvHDRMode: mpvHDRMode,
            mpvSurroundSoundEnabled: mpvSurroundSoundEnabled,
            mpvDolbyAtmosEnabled: mpvDolbyAtmosEnabled,
            mpvDolbyVisionEnabled: mpvDolbyVisionEnabled,
            smartInAppPlayerChoosingEnabled: smartInAppPlayerChoosingEnabled,
            experimentalFeaturesEnabled: experimentalFeaturesEnabled,
            experimentalFeaturesLastChangedAt: experimentalFeaturesLastChangedAt,
            experimentalMPVPreloadEnabled: experimentalMPVPreloadEnabled,
            experimentalMPVSmoothTransitionEnabled: experimentalMPVSmoothTransitionEnabled,
            experimentalMPVPreloadCellularEnabled: experimentalMPVPreloadCellularEnabled,
            experimentalMPVPreloadWifiLimitMB: experimentalMPVPreloadWifiLimitMB,
            experimentalMPVPreloadCellularLimitMB: experimentalMPVPreloadCellularLimitMB,
            experimentalMPVShowRemainingTime: experimentalMPVShowRemainingTime,
            experimentalMPVPreciseProgress: experimentalMPVPreciseProgress,
            experimentalMPVIgnoreSpecialSubtitleStyles: experimentalMPVIgnoreSpecialSubtitleStyles,
            experimentalMPVPreloadAutoClear: experimentalMPVPreloadAutoClear,
            subtitleForegroundColor: subtitleForegroundColor,
            subtitleStrokeColor: subtitleStrokeColor,
            subtitleStrokeWidth: subtitleStrokeWidth,
            subtitleFontSize: subtitleFontSize,
            subtitleVerticalOffset: subtitleVerticalOffset,
            subtitlesVisible: subtitlesVisible,
            hideSplashScreen: hideSplashScreen,
            modeSwitchAnimationEnabled: modeSwitchAnimationEnabled,
            seasonMenu: seasonMenu,
            horizontalEpisodeList: horizontalEpisodeList,
            mediaDetailTitleArtworkEnabled: mediaDetailTitleArtworkEnabled,
            mediaDetailAlternatePosterEnabled: mediaDetailAlternatePosterEnabled,
            mediaDetailSimilarTitlesEnabled: mediaDetailSimilarTitlesEnabled,
            homeAnimatedBackgroundEnabled: homeAnimatedBackgroundEnabled,
            homeAnimatedBackgroundQuality: homeAnimatedBackgroundQuality,
            homeAnimatedBackgroundFrameRate: homeAnimatedBackgroundFrameRate,
            appPerformanceOverlayEnabled: appPerformanceOverlayEnabled,
            experimentalMediaDesignPreset: experimentalMediaDesignPreset,
            experimentalHeroBleedLevel: experimentalHeroBleedLevel,
            experimentalMultiGradientPalette: experimentalMultiGradientPalette,
            experimentalHeroHeightScale: experimentalHeroHeightScale,
            experimentalHeroBleedStrength: experimentalHeroBleedStrength,
            experimentalHeroFadeDistanceScale: experimentalHeroFadeDistanceScale,
            experimentalSectionSpacingScale: experimentalSectionSpacingScale,
            experimentalCardRadiusScale: experimentalCardRadiusScale,
            experimentalMediaCardScale: experimentalMediaCardScale,
            experimentalGlassStrength: experimentalGlassStrength,
            experimentalGradientBaseDarkness: experimentalGradientBaseDarkness,
            experimentalGradientAccentIntensity: experimentalGradientAccentIntensity,
            experimentalGradientScrollMotion: experimentalGradientScrollMotion,
            experimentalGradientUseCustomColors: experimentalGradientUseCustomColors,
            experimentalGradientColorA: experimentalGradientColorA,
            experimentalGradientColorB: experimentalGradientColorB,
            experimentalGradientColorC: experimentalGradientColorC,
            atmosphereStyle: atmosphereStyle,
            atmosphereSolidColorSource: atmosphereSolidColorSource,
            atmosphereSolidColor: atmosphereSolidColor,
            mediaDetailElementOrder: mediaDetailElementOrder,
            mediaDetailHiddenElements: mediaDetailHiddenElements,
            mediaColumnsPortrait: mediaColumnsPortrait,
            mediaColumnsLandscape: mediaColumnsLandscape,
            autoClearCacheEnabled: autoClearCacheEnabled,
            autoClearCacheThresholdMB: autoClearCacheThresholdMB,
            highQualityThreshold: highQualityThreshold,
            backgroundHLSPipelineEnabled: backgroundHLSPipelineEnabled,
            autoUpdateServicesEnabled: autoUpdateServicesEnabled,
            servicesAutoModeEnabled: servicesAutoModeEnabled,
            servicesAutoSelectEpisodesEnabled: servicesAutoSelectEpisodesEnabled,
            servicesAutoModeErrorIntelligenceEnabled: servicesAutoModeErrorIntelligenceEnabled,
            servicesAutoModeSourceIds: servicesAutoModeSourceIds,
            servicesAutoModeSourceOrderIds: servicesAutoModeSourceOrderIds,
            servicesAutoModeQualityPreference: servicesAutoModeQualityPreference,
            servicesResultMinimumSimilarity: servicesResultMinimumSimilarity,
            servicesDropMismatchedResults: servicesDropMismatchedResults,
            servicesStremioStyleSheetEnabled: servicesStremioStyleSheetEnabled,
            servicesIncludedStreamLanguages: servicesIncludedStreamLanguages,
            servicesHiddenStreamLanguages: servicesHiddenStreamLanguages,
            servicesHideStreamsWithoutLanguageData: servicesHideStreamsWithoutLanguageData,
            servicesAssumeOriginalAudio: servicesAssumeOriginalAudio,
            servicesTreatDubbedAnimeAsEnglish: servicesTreatDubbedAnimeAsEnglish,
            servicesHiddenStreamQualities: servicesHiddenStreamQualities,
            servicesHideStreamsWithoutDetectedQuality: servicesHideStreamsWithoutDetectedQuality,
            servicesExtraRulesSourceIds: servicesExtraRulesSourceIds,
            githubReleaseAutoCheckEnabled: githubReleaseAutoCheckEnabled,
            githubReleaseUpdateAvailable: githubReleaseUpdateAvailable,
            githubReleaseLatestVersion: githubReleaseLatestVersion,
            githubReleaseURL: githubReleaseURL,
            githubReleaseShowAlertPending: githubReleaseShowAlertPending,
            githubReleaseLastPromptedVersion: githubReleaseLastPromptedVersion,
            filterHorrorContent: filterHorrorContent,
            selectedSimilarityAlgorithm: selectedSimilarityAlgorithm,
            collections: collections,
            progressData: progressData,
            services: services,
            stremioAddons: stremioAddons,
            skyStream: skyStream,
            nuvioPlugins: nuvioPlugins,
            searchHistory: searchHistory,
            userRatings: userRatings,
            userRatingNotes: userRatingNotes,
            userRatingLegacyAttachments: userRatingLegacyAttachments,
            mediaStateSettings: mediaStateSettings,
            collectionsPresent: collectionsPresent,
            progressDataPresent: progressDataPresent,
            servicesPresent: servicesPresent,
            userRatingsPresent: userRatingsPresent
        )

        if let profilesJSON = json["profiles"], !(profilesJSON is NSNull) {
            guard let decodedProfiles = decodeBackupJSONValue(
                [BackupProfileSnapshot].self,
                from: profilesJSON,
                using: lenientDecoder
            ) else {
                Logger.shared.log(
                    "Lenient decode refused an unreadable profile roster",
                    type: "Error"
                )
                return nil
            }
            lenient.profiles = decodedProfiles
        } else if json["profiles"] is NSNull {
            Logger.shared.log(
                "Lenient decode found a null profile roster; only independently authoritative top-level domains can restore",
                type: "Info"
            )
        }
        lenient.activeProfileID = (json["activeProfileID"] as? String).flatMap(UUID.init(uuidString:))

        lenient.sharesServices = json["sharesServices"] as? Bool
        if let servicesJSON = json["servicesSettings"],
           let servicesData = try? JSONSerialization.data(withJSONObject: servicesJSON),
           let decodedServices = try? lenientDecoder.decode([String: Data].self, from: servicesData) {
            lenient.servicesSettings = decodedServices
        }

        if let payloadsJSON = json["skyStreamSharedPayloads"],
           let payloadsData = try? JSONSerialization.data(withJSONObject: payloadsJSON),
           let decoded = try? lenientDecoder.decode([BackupSkyStreamSharedPayload].self, from: payloadsData) {
            lenient.skyStreamSharedPayloads = decoded
        }
        if let payloadsJSON = json["nuvioSharedPayloads"],
           let payloadsData = try? JSONSerialization.data(withJSONObject: payloadsJSON),
           let decoded = try? lenientDecoder.decode([BackupNuvioSharedPayload].self, from: payloadsData) {
            lenient.nuvioSharedPayloads = decoded
        }
        lenient.allTopLevelSettingsWereCaptured = false
        let decodedSettingKeys = BackupData.decodedTopLevelSettingKeys(
            fromJSONObject: json
        )
        if json.keys.contains("topLevelSettingKeys") {
            lenient.decodedTopLevelSettingKeys = decodedSettingKeys.intersection(
                BackupData.sanitizedDeclaredTopLevelSettingKeys(
                    json["topLevelSettingKeys"] as? [String]
                )
            )
        } else {
            lenient.decodedTopLevelSettingKeys = decodedSettingKeys
        }
        return lenient
    }

    @MainActor
    private func restoreNuvioSnapshotIfSupported(
        _ snapshot: NuvioStoredPluginsState?,
        expectedScope: ActiveProfileScopeToken,
        preservingDeviceLocalCloudState: Bool = false
    ) async -> Bool {
        guard ProfileManager.shared.activeProfileID == expectedScope.profileID,
              ServiceStoreScope.isCurrent(expectedScope.servicesGeneration),
              ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration else {
            return false
        }
        guard let snapshot else { return true }
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS)
        guard PlatformCapabilities.current.supportsNuvioPlugins else { return true }
        let manager = NuvioPluginManager.shared
        manager.load()
        guard ProfileManager.shared.activeProfileID == expectedScope.profileID,
              ServiceStoreScope.isCurrent(expectedScope.servicesGeneration),
              ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration else {
            return false
        }
        let stateToRestore: NuvioStoredPluginsState
        if preservingDeviceLocalCloudState {
            stateToRestore = BackupData.nuvioRestorePlanForExperimentalCloudSync(
                incoming: snapshot,
                current: manager.backupState() ?? NuvioStoredPluginsState()
            ).state
        } else {
            stateToRestore = snapshot
        }
        let result = await manager.restoreBackupState(
            stateToRestore,
            expectedScopeGeneration: expectedScope.servicesGeneration
        )
        guard result.restoreWasPersisted, !result.wasInterrupted else {
            return false
        }
#endif
        return ProfileManager.shared.activeProfileID == expectedScope.profileID
            && ServiceStoreScope.isCurrent(expectedScope.servicesGeneration)
            && ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration
    }

    @MainActor
    private func restoreSkyStreamSnapshotAndWaitIfSupported(
        _ snapshot: SkyStreamBackupSnapshot?,
        expectedScope: ActiveProfileScopeToken
    ) async -> Bool {
        guard ProfileManager.shared.activeProfileID == expectedScope.profileID,
              ServiceStoreScope.isCurrent(expectedScope.servicesGeneration),
              ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration else {
            return false
        }
        guard let snapshot else { return true }

#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS)
        if !PlatformCapabilities.current.supportsSkyStreamPlugins {
            do {

                try persistOpaqueSkyStreamSnapshot(snapshot)
                return ProfileManager.shared.activeProfileID == expectedScope.profileID
                    && ServiceStoreScope.isCurrent(expectedScope.servicesGeneration)
                    && ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration
            } catch {
                Logger.shared.log(
                    "Failed to preserve disabled SkyStream restore errorType=\(String(reflecting: type(of: error)))",
                    type: snapshot.isSafeCloudSnapshot ? "CloudSync" : "Error"
                )
                return false
            }
        }
        let safeSnapshot = snapshot.isSafeCloudSnapshot
            ? BackupData.skyStreamSnapshotForExperimentalCloudSync(snapshot)
            : nil
        if snapshot.isSafeCloudSnapshot, safeSnapshot == nil {
            Logger.shared.log("Refused invalid safe SkyStream backup metadata", type: "CloudSync")
            return false
        }

        let manager = SkyStreamPluginManager.shared
        await manager.reloadPersistedStateAfterRestore()
        guard manager.isLoaded, !Task.isCancelled,
              ProfileManager.shared.activeProfileID == expectedScope.profileID,
              ServiceStoreScope.isCurrent(expectedScope.servicesGeneration),
              ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration else {
            let context = snapshot.isSafeCloudSnapshot ? "cloud metadata merge" : "manual restore"
            Logger.shared.log(
                "SkyStream \(context) skipped because the plugin manager did not finish loading",
                type: snapshot.isSafeCloudSnapshot ? "CloudSync" : "Error"
            )
            return false
        }
        do {
            if let safeSnapshot {
                let result = try await manager.restoreSafeCloudSnapshot(safeSnapshot)
                if result.isComplete {
                    clearAdoptedOpaqueSkyStreamSnapshot(isSafeCloudSnapshot: true)
                    Logger.shared.log("Safe SkyStream cloud metadata merged", type: "CloudSync")
                } else {
                    Logger.shared.log(
                        "Safe SkyStream cloud metadata partially merged unresolvedCount=\(result.unresolvedPackageIDs.count)",
                        type: "CloudSync"
                    )
                }
            } else {
                try await manager.restoreManualBackupSnapshot(snapshot)
                clearAdoptedOpaqueSkyStreamSnapshot(isSafeCloudSnapshot: false)
                Logger.shared.log("Authoritative SkyStream manual backup restored", type: "Info")
            }
            return ProfileManager.shared.activeProfileID == expectedScope.profileID
                && ServiceStoreScope.isCurrent(expectedScope.servicesGeneration)
                && ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration
        } catch {
            let context = snapshot.isSafeCloudSnapshot ? "cloud metadata merge" : "manual restore"
            Logger.shared.log(
                "Failed SkyStream \(context) errorType=\(String(reflecting: type(of: error)))",
                type: snapshot.isSafeCloudSnapshot ? "CloudSync" : "Error"
            )
            return false
        }
#else
        do {

            try persistOpaqueSkyStreamSnapshot(snapshot)
            return ProfileManager.shared.activeProfileID == expectedScope.profileID
                && ServiceStoreScope.isCurrent(expectedScope.servicesGeneration)
                && ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration
        } catch {
            Logger.shared.log(
                "Failed to preserve opaque SkyStream backup errorType=\(String(reflecting: type(of: error)))",
                type: snapshot.isSafeCloudSnapshot ? "CloudSync" : "Error"
            )
            return false
        }
#endif
    }

    private func repairActiveProfileSkyStreamStateIfNeeded(
        _ backup: BackupData,
        expectedScope: ActiveProfileScopeToken
    ) async {
        guard !ProfileSettingsStore.sharesServices else { return }

        guard activeProfileScopeIsCurrent(expectedScope, includingRoster: false) else { return }
        let activeProfileID = expectedScope.profileID
        guard let owner = backup.activeProfileID, owner != activeProfileID else { return }
        guard let stateData = backup.profiles?
            .first(where: { $0.id == activeProfileID })?
            .skyStreamStateData else { return }
        do {
            try await ServiceStore.shared.saveSkyStreamStateData(
                stateData,
                expectedScopeGeneration: expectedScope.servicesGeneration
            )
        } catch {
            Logger.shared.log(
                "BackupManager: could not restore the active profile's own SkyStream state after an owner-mismatched restore: \(error.localizedDescription)",
                type: "Error"
            )
            return
        }
        Logger.shared.log(
            "BackupManager: applied the active profile's own SkyStream state over the top-level owner's (\(owner))",
            type: "Services"
        )
    }

    private func appliesTopLevelSourceData(_ backup: BackupData, activeProfileID: UUID) -> Bool {
        if backup.sharesServices ?? ProfileSettingsStore.sharesServices { return true }

        guard currentProfileRosterIsReadable() else { return false }
        guard let owner = backup.activeProfileID else { return true }
        return owner == activeProfileID
    }

    private func currentActiveProfileID() -> UUID {
        var id = ProfileManager.defaultProfileID
        performOnMainThread {
            id = ProfileManager.shared.activeProfileID
        }
        return id
    }

    private func currentProfileRosterIsReadable() -> Bool {
        var isReadable = false
        performOnMainThread {
            isReadable = ProfileManager.shared.rosterStoreIsReadable
        }
        return isReadable
    }

    @MainActor
    private func applyBackupDataIfScopeIsCurrent(
        _ backup: BackupData,
        refreshCloudSources: Bool = false,
        preservingLegacyCloudMediaState: Bool = false,
        expectedScope: ActiveProfileScopeToken
    ) -> ScopedBackupApplicationResult? {
        guard ProfileManager.shared.activeProfileID == expectedScope.profileID,
              ServiceStoreScope.isCurrent(expectedScope.servicesGeneration),
              ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration else {
            Logger.shared.log(
                "BackupManager: aborted restore because the active profile changed",
                type: "Error"
            )
            return nil
        }
        let mediaStateAuthority = preservingLegacyCloudMediaState
            ? captureLegacyCloudMediaStateAuthority()
            : nil
        let applied = applyBackupData(
            backup,
            refreshCloudSources: refreshCloudSources,
            preservingCanonicalMediaState: preservingLegacyCloudMediaState
        )
        if let mediaStateAuthority {
            restoreLegacyCloudMediaStateAuthority(mediaStateAuthority)
        }
        guard applied else { return nil }
        performOnMainThread {
            LunaTheme.shared.reloadForActiveProfile()
            AlgorithmManager.shared.reloadForActiveProfile()
            AccentColorManager.shared.reloadForActiveProfile()
            Settings.current?.reloadForActiveProfile()
        }

        return ScopedBackupApplicationResult(
            scope: ActiveProfileScopeToken(
                profileID: ProfileManager.shared.activeProfileID,
                servicesGeneration: ServiceStoreScope.generation,
                rosterGeneration: ProfileManager.shared.rosterGeneration
            )
        )
    }

    private func applyShareServicesModeIfNeeded(_ backup: BackupData) {
        guard let sharesServices = backup.sharesServices,
              sharesServices != ProfileSettingsStore.sharesServices else { return }
        ProfileSettingsStore.sharesServices = sharesServices
        performOnMainThread {
            ServiceStoreScope.activeProfileDidChange()
        }
        Logger.shared.log(
            "BackupManager: applied the backup's Share Services mode (\(sharesServices)) before restoring sources",
            type: "Services"
        )
    }

    @MainActor
    private func beginShareServicesRestoreTransaction(
        for backup: BackupData,
        expectedScope: ActiveProfileScopeToken
    ) throws -> ShareServicesRestoreStart {
        guard ProfileManager.shared.activeProfileID == expectedScope.profileID,
              ServiceStoreScope.isCurrent(expectedScope.servicesGeneration),
              ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration else {
            throw BackupRestoreError.activeProfileChanged
        }
        let previousValue = ProfileSettingsStore.sharesServices
        let requestedValue = backup.sharesServices ?? previousValue
        let activeProfileID = ProfileManager.shared.activeProfileID
        let targetUsesSharedDefaults = requestedValue
            || activeProfileID == ProfileManager.defaultProfileID
        let targetStoreURL = targetUsesSharedDefaults
            ? ServiceStoreScope.sharedStoreURL
            : ServiceStoreScope.scopedStoreURL(forProfile: activeProfileID)

        ServiceStoreScope.willChangeActiveProfile()
        let targetStoreSnapshot = try ServiceStoreScope.captureStoreFileSnapshot(
            at: targetStoreURL,
            scopedVaultProfileID: targetUsesSharedDefaults ? nil : activeProfileID
        )
        let targetSettings = captureServicesSettingsForRollback(
            profileID: activeProfileID,
            usesSharedDefaults: targetUsesSharedDefaults
        )
        let transaction = ShareServicesRestoreTransaction(
            previousValue: previousValue,
            requestedValue: requestedValue,
            activeProfileID: activeProfileID,
            targetUsesSharedDefaults: targetUsesSharedDefaults,
            targetStoreSnapshot: targetStoreSnapshot,
            targetSettingsBeforeTransition: targetSettings
        )

        if transaction.didSwitch {
            ProfileSettingsStore.sharesServices = requestedValue
            ServiceStoreScope.activeProfileDidChange(notifyObservers: false)
            Logger.shared.log(
                "BackupManager: applied the backup's Share Services mode (\(requestedValue)) before restoring sources",
                type: "Services"
            )
        }
        let postTransitionScope = ActiveProfileScopeToken(
            profileID: ProfileManager.shared.activeProfileID,
            servicesGeneration: ServiceStoreScope.generation,
            rosterGeneration: ProfileManager.shared.rosterGeneration
        )
        guard transaction.activeProfileID == postTransitionScope.profileID,
              postTransitionScope.rosterGeneration == expectedScope.rosterGeneration else {
            throw BackupRestoreError.activeProfileChanged
        }
        return ShareServicesRestoreStart(
            transaction: transaction,
            scope: postTransitionScope
        )
    }

    private func captureServicesSettingsForRollback(
        profileID: UUID,
        usesSharedDefaults: Bool
    ) -> [String: Data] {
        let domainName = usesSharedDefaults
            ? (Bundle.main.bundleIdentifier ?? "app.Eclipse")
            : ProfileSettingsStore.suiteName(for: profileID)
        let domain = UserDefaults.standard.persistentDomain(forName: domainName) ?? [:]
        return domain.reduce(into: [String: Data]()) { result, entry in
            guard entry.key == "eclipseServicesSettingsSeededV1"
                    || LunaSettingsRegistry.scope(for: entry.key) == .services,
                  let data = try? PropertyListSerialization.data(
                    fromPropertyList: entry.value,
                    format: .binary,
                    options: 0
                  ) else { return }
            result[entry.key] = data
        }
    }

    private func restoreServicesSettingsAfterFailedTransition(
        _ transaction: ShareServicesRestoreTransaction
    ) {
        let profileID = transaction.activeProfileID
        let store = transaction.targetUsesSharedDefaults
            ? UserDefaults.standard
            : ProfileSettingsStore.shared.store(for: profileID)
        let domainName = transaction.targetUsesSharedDefaults
            ? (Bundle.main.bundleIdentifier ?? "app.Eclipse")
            : ProfileSettingsStore.suiteName(for: profileID)
        let currentDomain = UserDefaults.standard.persistentDomain(forName: domainName) ?? [:]
        for key in currentDomain.keys where key == "eclipseServicesSettingsSeededV1"
            || LunaSettingsRegistry.scope(for: key) == .services {
            store.removeObject(forKey: key)
        }
        for (key, data) in transaction.targetSettingsBeforeTransition {
            guard let value = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            ) else { continue }
            store.set(value, forKey: key)
        }
    }

    @MainActor
    private func restoreShareServicesModeAfterFailedRestore(
        _ transaction: ShareServicesRestoreTransaction
    ) async {
        if transaction.didSwitch {
            ProfileSettingsStore.sharesServices = transaction.previousValue
            ServiceStoreScope.activeProfileDidChange(notifyObservers: false)
        } else {
            ServiceStoreScope.willChangeActiveProfile()
        }
        if let snapshot = transaction.targetStoreSnapshot {
            do {
                try ServiceStoreScope.restoreStoreFileSnapshot(snapshot)
            } catch {
                Logger.shared.log(
                    "BackupManager: failed to restore the pre-attempt services database: \(error.localizedDescription)",
                    type: "Error"
                )
            }
            ServiceStoreScope.discardStoreFileSnapshot(snapshot)
        }
        restoreServicesSettingsAfterFailedTransition(transaction)
        _ = await reloadSourceManagersAfterRestore(
            expectedScope: activeProfileScopeToken()
        )
        Logger.shared.log(
            "BackupManager: restored Share Services mode and scoped source state after a failed restore",
            type: "Services"
        )
    }

    private func completeShareServicesRestoreTransaction(
        _ transaction: ShareServicesRestoreTransaction
    ) {
        if let snapshot = transaction.targetStoreSnapshot {
            ServiceStoreScope.discardStoreFileSnapshot(snapshot)
        }
    }

    @MainActor
    func replaceActiveSourcesWithAccountNeutralState(
        outgoingProfileIDs: Set<UUID>
    ) -> Bool {
        let serviceStore = ServiceStore.shared
        TVServiceSettingVault.removeAllAccountsForAccountBoundary()
        StremioConfiguredURLVault.removeAllAccountsForAccountBoundary()

        let clearedServices = serviceStore.removeAllServicesForAccountBoundary()
        let clearedAddons = StremioAddonStore.shared.removeAll()
        let clearedSkyStream = serviceStore.clearSkyStreamStateDataForAccountBoundary()

        let defaults = ProfileSettingsStore.services
        for key in defaults.dictionaryRepresentation().keys
            where LunaSettingsRegistry.scope(for: key) == .services
                && !BackupData.isTypedMangayomiMediaSetting(key) {
            defaults.removeObject(forKey: key)
        }

        MangayomiMediaManager.shared.reload()
        ServiceManager.shared.loadServicesFromCloud()
        StremioAddonManager.shared.loadAddons()
        SourceHealthStore.shared.reloadPersistedStateAfterRestore()
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS)
        NuvioPluginManager.shared.load()
#endif

        return clearedServices && clearedAddons && clearedSkyStream
    }

    @MainActor
    func reloadSourceManagersAfterAccountBoundary() async -> Bool {
        await reloadSourceManagersAfterRestore(
            expectedScope: activeProfileScopeToken()
        )
    }

    @MainActor
    private func reloadSourceManagersAfterRestore(
        expectedScope: ActiveProfileScopeToken
    ) async -> Bool {
        guard ProfileManager.shared.activeProfileID == expectedScope.profileID,
              ServiceStoreScope.isCurrent(expectedScope.servicesGeneration),
              ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration else {
            return false
        }

        MangayomiMediaManager.shared.reload()
        ServiceManager.shared.loadServicesFromCloud()
        StremioAddonManager.shared.loadAddons()
        SourceHealthStore.shared.reloadPersistedStateAfterRestore()

        await SkyStreamPluginManager.shared.reloadPersistedStateAfterRestore()
        guard ProfileManager.shared.activeProfileID == expectedScope.profileID,
              ServiceStoreScope.isCurrent(expectedScope.servicesGeneration),
              ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration else {
            return false
        }

#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS)
        if PlatformCapabilities.current.supportsNuvioPlugins {
            guard await NuvioPluginManager.shared.reloadPersistedStateAfterRestore(
                expectedScopeGeneration: expectedScope.servicesGeneration
            ) else { return false }
        }
#endif

        return ProfileManager.shared.activeProfileID == expectedScope.profileID
            && ServiceStoreScope.isCurrent(expectedScope.servicesGeneration)
            && ProfileManager.shared.rosterGeneration == expectedScope.rosterGeneration
    }

    private func applyBackupData(
        _ backup: BackupData,
        refreshCloudSources: Bool = false,
        preservingCanonicalMediaState: Bool = false
    ) -> Bool {
        var localSelections: [MangayomiMediaLocalSelectionSnapshot] = []
        if ProfileSettingsStore.sharesServices {
            if refreshCloudSources || preservingCanonicalMediaState || backup.mangayomiMediaState?.stateWasCaptured != true {
                localSelections.append(.init(store: ProfileSettingsStore.services))
            }
        } else {
            let owners = Set((backup.profiles ?? []).map(\.id) + [currentActiveProfileID()])
            for owner in owners {
                let captured = backup.profiles?.first(where: { $0.id == owner })?.mangayomiMediaState?.stateWasCaptured == true
                if refreshCloudSources || preservingCanonicalMediaState || !captured {
                    localSelections.append(.init(store: ProfileSettingsStore.shared.store(for: owner)))
                }
            }
        }
        defer { localSelections.forEach { $0.restore() } }

        let topLevelOwner = backup.activeProfileID

        let activeProfileID = currentActiveProfileID()
        var appliesTopLevelPerProfileData = currentProfileRosterIsReadable()
            && !preservingCanonicalMediaState
        if appliesTopLevelPerProfileData,
           let topLevelOwner {
            appliesTopLevelPerProfileData = topLevelOwner == activeProfileID
        }
        if !appliesTopLevelPerProfileData {
            Logger.shared.log(
                "BackupManager: the top-level payload belongs to profile \(topLevelOwner?.uuidString ?? "?"), which is not active here; it will be restored from the per-profile roster instead",
                type: "Info"
            )
        }

        let topLevelSnapshot = topLevelOwner.flatMap { owner in
            backup.profiles?.first { $0.id == owner }
        }
        let appliesTopLevelCollections = appliesTopLevelPerProfileData
            && Self.topLevelDomainIsAuthoritative(
                payloadWasDecoded: backup.hasCollections,
                profileCaptureFlag: topLevelSnapshot?.collectionsWereCaptured
            )
        let appliesTopLevelProgress = appliesTopLevelPerProfileData
            && Self.topLevelDomainIsAuthoritative(
                payloadWasDecoded: backup.hasProgressData,
                profileCaptureFlag: topLevelSnapshot?.progressWasCaptured
            )
        let appliesTopLevelRatings = appliesTopLevelPerProfileData
            && Self.topLevelDomainIsAuthoritative(
                payloadWasDecoded: backup.hasUserRatings,
                profileCaptureFlag: topLevelSnapshot?.ratingsWereCaptured
            )
        if appliesTopLevelPerProfileData,
           !appliesTopLevelCollections || !appliesTopLevelProgress || !appliesTopLevelRatings {
            Logger.shared.log(
                "BackupManager: the top-level payload is missing domains its own profile could not capture (collections=\(appliesTopLevelCollections) progress=\(appliesTopLevelProgress) ratings=\(appliesTopLevelRatings)); this device keeps its own copy of those",
                type: "Error"
            )
        }

        let appliesTopLevelSources = appliesTopLevelSourceData(backup, activeProfileID: activeProfileID)
        if !appliesTopLevelSources {
            Logger.shared.log(
                "BackupManager: the top-level sources belong to profile \(topLevelOwner?.uuidString ?? "?") and services are not shared; this profile keeps its own sources",
                type: "Services"
            )
        }

        let userDefaults = ScopedSettingsDefaults(
            appliesProfileScopedWrites: appliesTopLevelPerProfileData,
            appliesServicesScopedWrites: appliesTopLevelSources,
            decodedTopLevelSettingKeys: backup.decodedTopLevelSettingKeys,
            allTopLevelSettingsWereCaptured: backup.allTopLevelSettingsWereCaptured
        )

        let preservesLocalSkySourceSettings = backup.skyStream == nil
            || backup.skyStream?.isSafeCloudSnapshot == true

        let preservesLocalNuvioSourceSettings = backup.nuvioPlugins == nil
        let currentAutoModeSourceIds = userDefaults.stringArray(
            forKey: "servicesAutoModeSourceIds"
        ) ?? []
        let currentAutoModeSourceOrderIds = userDefaults.stringArray(
            forKey: "servicesAutoModeSourceOrderIds"
        ) ?? []
        let currentExtraRulesSourceIds = StreamLanguageFilter.extraRulesSourceIds()
        var preservedLocalSourceIDs = Set<String>()
        if preservesLocalSkySourceSettings {
            preservedLocalSourceIDs.formUnion(currentAutoModeSourceIds.filter(
                StreamLanguageFilter.isValidSkyStreamSourceID
            ))
            preservedLocalSourceIDs.formUnion(currentAutoModeSourceOrderIds.filter(
                StreamLanguageFilter.isValidSkyStreamSourceID
            ))
            preservedLocalSourceIDs.formUnion((currentExtraRulesSourceIds ?? []).filter(
                StreamLanguageFilter.isValidSkyStreamSourceID
            ))
        }
        if preservesLocalNuvioSourceSettings {
            preservedLocalSourceIDs.formUnion(currentAutoModeSourceIds.filter(
                StreamLanguageFilter.isValidNuvioSourceID
            ))
            preservedLocalSourceIDs.formUnion(currentAutoModeSourceOrderIds.filter(
                StreamLanguageFilter.isValidNuvioSourceID
            ))
            preservedLocalSourceIDs.formUnion((currentExtraRulesSourceIds ?? []).filter(
                StreamLanguageFilter.isValidNuvioSourceID
            ))
        }
        if refreshCloudSources,
           appliesTopLevelSources,
           let incomingNuvioState = backup.nuvioPlugins {
            let currentNuvioState = NuvioPluginStore(
                defaults: ProfileSettingsStore.services
            ).load()
            preservedLocalSourceIDs.formUnion(
                BackupData.nuvioRestorePlanForExperimentalCloudSync(
                    incoming: incomingNuvioState,
                    current: currentNuvioState
                ).deviceLocalSourceIDs
            )
        }
        if refreshCloudSources {
            for service in ServiceStore.shared.getServices() {
                let metadata = (try? JSONEncoder().encode(service.metadata))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let backupService = BackupService(
                    id: service.id,
                    url: service.url,
                    jsonMetadata: metadata,
                    jsScript: service.jsScript,
                    isActive: service.isActive,
                    sortIndex: service.sortIndex
                )
                if BackupData.serviceForExperimentalCloudSync(backupService) == nil {
                    preservedLocalSourceIDs.insert("service:\(service.id.uuidString)")
                }
            }
            for addon in StremioAddonStore.shared.getAddons() {
                let manifestJSON = (try? JSONEncoder().encode(addon.manifest))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let backupAddon = BackupStremioAddon(
                    id: addon.id,
                    configuredURL: addon.configuredURL,
                    manifestJSON: manifestJSON,
                    isActive: addon.isActive,
                    sortIndex: addon.sortIndex
                )
                if BackupData.stremioAddonForExperimentalCloudSync(backupAddon) == nil {
                    preservedLocalSourceIDs.insert("stremio:\(addon.id.uuidString)")
                }
            }
        }
        let preservedExtraRulesLocalSourceIds = (currentExtraRulesSourceIds
            ?? currentAutoModeSourceOrderIds).filter(preservedLocalSourceIDs.contains)

        if !preservingCanonicalMediaState {
            BackupData.restoreMediaStateSettings(
                backup.mediaStateSettings,
                appliesProfileScopedWrites: appliesTopLevelPerProfileData,
                appliesServicesScopedWrites: appliesTopLevelSources
            )
        }

        if let accentColorData = backup.accentColor {
            userDefaults.set(accentColorData, forKey: "accentColor")
        }
        if let settingsGradientColor = backup.settingsGradientColor {
            userDefaults.set(settingsGradientColor, forKey: "eclipseThemeGradientColor")
        }
        userDefaults.set(backup.tmdbLanguage, forKey: "tmdbLanguage")
        userDefaults.set(BackupData.sanitizedAppearance(backup.selectedAppearance), forKey: "selectedAppearance")
        userDefaults.set(backup.enableSubtitlesByDefault, forKey: "enableSubtitlesByDefault")
        userDefaults.set(backup.defaultSubtitleLanguage, forKey: "defaultSubtitleLanguage")
        userDefaults.set(backup.playerSubtitleAppearanceEnabled, forKey: "playerSubtitleAppearanceEnabled")

        userDefaults.set(backup.preferredAutoAudioLanguage, forKey: "preferredAutoAudioLanguage")
        userDefaults.set(backup.preferredAnimeAudioLanguage, forKey: "preferredAnimeAudioLanguage")
        let restoredEngineRaw = Settings.normalizedInAppPlayer(backup.inAppPlayer)
        let decodedEngine = PlaybackEngine(rawValue: restoredEngineRaw)
            ?? PlaybackEngine.defaultSelection(deviceFamily: .current)
        let restoredEngine = PlaybackEngine.supportedSelection(
            decodedEngine,
            deviceFamily: .current
        )
        userDefaults.set(restoredEngine.rawValue, forKey: PlaybackEngine.defaultsKey)

        userDefaults.set(restoredEngine.rawValue, forKey: "inAppPlayer")
        if let value = BackupData.sanitizedLocalNotificationSubscriptions(
            backup.localNotificationSubscriptions
        ) {
            userDefaults.set(value, forKey: "localNotificationSubscriptions")
        }
        if let value = BackupData.sanitizedLocalNotificationEpisodeReminders(
            backup.localNotificationEpisodeReminders
        ) {
            userDefaults.set(value, forKey: "localNotificationEpisodeReminders")
        }
        if let value = BackupData.sanitizedLocalNotificationEpisodeLeadTime(
            backup.localNotificationEpisodeLeadTime
        ) {
            userDefaults.set(value, forKey: "localNotificationEpisodeLeadTime")
        }
        if let value = BackupData.sanitizedLocalNotificationSeasonLeadTime(
            backup.localNotificationSeasonLeadTime
        ) {
            userDefaults.set(value, forKey: "localNotificationSeasonLeadTime")
        }
        if let value = backup.localNotificationIncludeAnimeSpecials {
            userDefaults.set(value, forKey: "localNotificationIncludeAnimeSpecials")
        }

        userDefaults.set(
            BackupData.sanitizedDefaultPlaybackSpeed(backup.defaultPlaybackSpeed),
            forKey: "defaultPlaybackSpeed"
        )
        userDefaults.set(
            BackupData.sanitizedHoldSpeedPlayer(backup.holdSpeedPlayer),
            forKey: "holdSpeedPlayer"
        )
        userDefaults.set(backup.externalPlayer, forKey: "externalPlayer")
        userDefaults.set(backup.preferDownloadedMedia, forKey: "preferDownloadedMedia")
        userDefaults.set(backup.alwaysLandscape, forKey: "alwaysLandscape")

        if appliesTopLevelPerProfileData,
           backup.topLevelSettingIsAuthoritative(
                storageKey: PlayerPlaybackLockSettings.enabledKey
           ) {
            PlayerPlaybackLockSettings.setEnabled(backup.playerPlaybackLockEnabled)
        }
        userDefaults.set(backup.aniSkipEnabled, forKey: "aniSkipEnabled")
        userDefaults.set(backup.introDBEnabled, forKey: "introDBEnabled")
        userDefaults.set(backup.introDBAppEnabled, forKey: "introDBAppEnabled")
        userDefaults.set(backup.aniSkipAutoSkip, forKey: "aniSkipAutoSkip")
        userDefaults.set(backup.skip85sEnabled, forKey: "skip85sEnabled")
        userDefaults.set(backup.skip85sAlwaysVisible, forKey: "skip85sAlwaysVisible")
        userDefaults.set(backup.showNextEpisodeButton, forKey: "showNextEpisodeButton")
        userDefaults.set(backup.showEpisodeBrowserButton, forKey: "showEpisodeBrowserButton")
        userDefaults.set(backup.showPlayerServicesButton, forKey: PlayerServicesButtonSettings.key)
        userDefaults.set(backup.showNextEpisodePosterButton, forKey: "showNextEpisodePosterButton")
        userDefaults.set(
            BackupData.sanitizedNextEpisodeThreshold(backup.nextEpisodeThreshold),
            forKey: "nextEpisodeThreshold"
        )
        userDefaults.set(backup.nextEpisodeSkipFillerEnabled, forKey: NextEpisodeFillerSettings.enabledKey)
        userDefaults.set(backup.playerBrightnessGestureEnabled, forKey: "playerBrightnessGestureEnabled")
        userDefaults.set(backup.playerVolumeGestureEnabled, forKey: "playerVolumeGestureEnabled")
        userDefaults.set(backup.playerTwoFingerTapPlayPauseEnabled, forKey: "playerTwoFingerTapPlayPauseEnabled")
        userDefaults.set(backup.playerCenterTapPlayPauseEnabled, forKey: "playerCenterTapPlayPauseEnabled")
        userDefaults.set(backup.playerDoubleTapSeekEnabled, forKey: "playerDoubleTapSeekEnabled")
        userDefaults.set(
            BackupData.sanitizedPlayerDoubleTapSeekSeconds(
                backup.playerDoubleTapSeekSeconds
            ),
            forKey: "playerDoubleTapSeekSeconds"
        )
        userDefaults.set(backup.playerOpenSubtitlesEnabled, forKey: "playerOpenSubtitlesEnabled")
        userDefaults.set(backup.playerOpenSubtitlesAutoFallbackEnabled, forKey: "playerOpenSubtitlesAutoFallbackEnabled")
        userDefaults.set(backup.playerPerformanceOverlayEnabled, forKey: "playerPerformanceOverlayEnabled")
        userDefaults.set(backup.mpvForegroundFPS == 60 ? 60 : 30, forKey: "mpvForegroundFPS")
        userDefaults.set(BackupData.sanitizedMPVRenderBackend(backup.mpvRenderBackend), forKey: "mpvRenderBackend")
        userDefaults.set(BackupData.sanitizedMPVMetalQualityProfile(backup.mpvMetalQualityProfile), forKey: "mpvMetalQualityProfile")
        userDefaults.set(BackupData.sanitizedMPVUpscalingMode(backup.mpvUpscalingMode), forKey: "mpvUpscalingMode")
        userDefaults.set(BackupData.sanitizedMPVNeuralUpscaler(backup.mpvNeuralUpscaler), forKey: "mpvNeuralUpscaler")
        userDefaults.set(BackupData.sanitizedMPVNeuralUpscaler(backup.mpvNeuralUpscalerTV), forKey: "mpvNeuralUpscalerTV")
        userDefaults.set(BackupData.sanitizedMPVPlayerSkin(backup.mpvPlayerSkin), forKey: MPVPlayerSkinSettings.skinKey)
        if let primaryColor = backup.mpvPlayerSkinCustomPrimaryColor {
            userDefaults.set(primaryColor, forKey: MPVPlayerSkinSettings.customPrimaryColorKey)
        } else {
            userDefaults.removeObject(forKey: MPVPlayerSkinSettings.customPrimaryColorKey)
        }
        if let secondaryColor = backup.mpvPlayerSkinCustomSecondaryColor {
            userDefaults.set(secondaryColor, forKey: MPVPlayerSkinSettings.customSecondaryColorKey)
        } else {
            userDefaults.removeObject(forKey: MPVPlayerSkinSettings.customSecondaryColorKey)
        }
        userDefaults.set(backup.mpvPlayerSkinAnimationsEnabled, forKey: MPVPlayerSkinSettings.animationsEnabledKey)
        userDefaults.set(backup.mpvPlayerSkinTintControlsOnly, forKey: MPVPlayerSkinSettings.tintControlsOnlyKey)
        userDefaults.set(backup.mpvPictureInPictureEnabled, forKey: "mpvPictureInPictureEnabled")
        userDefaults.set(backup.mpvAppExitPictureInPictureEnabled, forKey: "mpvAppExitPictureInPictureEnabled")
        userDefaults.set(MPVHDRMode(rawValue: backup.mpvHDRMode)?.rawValue ?? MPVHDRMode.defaultMode.rawValue, forKey: "mpvHDRMode")
        userDefaults.set(backup.mpvSurroundSoundEnabled, forKey: "mpvSurroundSoundEnabled")
        userDefaults.set(backup.mpvDolbyAtmosEnabled, forKey: "mpvDolbyAtmosEnabled")
        userDefaults.set(backup.mpvDolbyVisionEnabled, forKey: "mpvDolbyVisionEnabled")
        userDefaults.set(backup.smartInAppPlayerChoosingEnabled, forKey: "smartInAppPlayerChoosingEnabled")
        if let experimentalFeaturesEnabled = backup.experimentalFeaturesEnabled {
            userDefaults.set(experimentalFeaturesEnabled, forKey: ExperimentalFeatureState.enabledKey)
            userDefaults.set(
                BackupData.sanitizedExperimentalFeaturesLastChangedAt(
                    backup.experimentalFeaturesLastChangedAt
                ) ?? 0,
                forKey: ExperimentalFeatureState.lastChangedAtKey
            )
        }
        userDefaults.set(backup.experimentalMPVPreloadEnabled, forKey: ExperimentalFeatureState.mpvPreloadEnabledKey)
        userDefaults.set(backup.experimentalMPVSmoothTransitionEnabled, forKey: ExperimentalFeatureState.mpvSmoothTransitionEnabledKey)
        userDefaults.set(backup.experimentalMPVPreloadCellularEnabled, forKey: ExperimentalFeatureState.mpvPreloadCellularEnabledKey)
        userDefaults.set(ExperimentalFeatureState.clampedMPVPreloadWifiLimitMB(backup.experimentalMPVPreloadWifiLimitMB), forKey: ExperimentalFeatureState.mpvPreloadWifiLimitMBKey)
        userDefaults.set(ExperimentalFeatureState.clampedMPVPreloadCellularLimitMB(backup.experimentalMPVPreloadCellularLimitMB), forKey: ExperimentalFeatureState.mpvPreloadCellularLimitMBKey)
        userDefaults.set(backup.experimentalMPVShowRemainingTime, forKey: ExperimentalFeatureState.mpvShowRemainingTimeKey)
        userDefaults.set(backup.experimentalMPVPreciseProgress, forKey: ExperimentalFeatureState.mpvPreciseProgressKey)
        userDefaults.set(backup.experimentalMPVIgnoreSpecialSubtitleStyles, forKey: ExperimentalFeatureState.mpvIgnoreSpecialSubtitleStylesKey)
        userDefaults.set(backup.experimentalMPVPreloadAutoClear, forKey: ExperimentalFeatureState.mpvPreloadAutoClearKey)

        if let fgColor = backup.subtitleForegroundColor {
            userDefaults.set(fgColor, forKey: "subtitles_foregroundColor")
        }
        if let strokeColor = backup.subtitleStrokeColor {
            userDefaults.set(strokeColor, forKey: "subtitles_strokeColor")
        }
        userDefaults.set(
            BackupData.sanitizedSubtitleStrokeWidth(backup.subtitleStrokeWidth),
            forKey: "subtitles_strokeWidth"
        )
        userDefaults.set(
            BackupData.sanitizedSubtitleFontSize(backup.subtitleFontSize),
            forKey: "subtitles_fontSize"
        )
        userDefaults.set(
            BackupData.sanitizedSubtitleVerticalOffset(backup.subtitleVerticalOffset),
            forKey: "playerSubtitleOverlayBottomConstant"
        )
        userDefaults.set(backup.subtitlesVisible, forKey: "subtitles_isVisible")

        if let hideSplashScreen = backup.hideSplashScreen {
            userDefaults.set(hideSplashScreen, forKey: "hideSplashScreen")
        }
        userDefaults.set(backup.modeSwitchAnimationEnabled, forKey: ModeSwitchAnimationSettings.enabledKey)
        userDefaults.set(backup.seasonMenu, forKey: "seasonMenu")
        userDefaults.set(backup.horizontalEpisodeList, forKey: "horizontalEpisodeList")
        userDefaults.set(backup.mediaDetailTitleArtworkEnabled, forKey: MediaDetailTitleArtworkSettings.enabledKey)
        userDefaults.set(backup.mediaDetailAlternatePosterEnabled, forKey: MediaDetailAlternatePosterSettings.enabledKey)
        userDefaults.set(backup.mediaDetailSimilarTitlesEnabled, forKey: MediaDetailSimilarTitlesSettings.enabledKey)
        if let homeAnimatedBackgroundEnabled = backup.homeAnimatedBackgroundEnabled {
            userDefaults.set(homeAnimatedBackgroundEnabled, forKey: AmbientBackgroundSettings.enabledKey)
        }
        userDefaults.set(BackupData.sanitizedAmbientBackgroundQuality(backup.homeAnimatedBackgroundQuality), forKey: AmbientBackgroundQuality.storageKey)
        userDefaults.set(BackupData.sanitizedAmbientBackgroundFrameRate(backup.homeAnimatedBackgroundFrameRate), forKey: AmbientBackgroundFrameRate.storageKey)
        userDefaults.set(backup.appPerformanceOverlayEnabled, forKey: AppPerformanceOverlaySettings.enabledKey)
        userDefaults.set(BackupData.sanitizedExperimentalMediaDesignPreset(backup.experimentalMediaDesignPreset), forKey: ExperimentalMediaDesignPreset.storageKey)
        userDefaults.set(BackupData.sanitizedExperimentalHeroBleedLevel(backup.experimentalHeroBleedLevel), forKey: ExperimentalHeroBleedLevel.storageKey)
        userDefaults.set(BackupData.sanitizedExperimentalMultiGradientPalette(backup.experimentalMultiGradientPalette), forKey: ExperimentalMultiGradientPalette.storageKey)
        userDefaults.set(BackupData.sanitizedExperimentalHeroHeightScale(backup.experimentalHeroHeightScale), forKey: ExperimentalVisualTuning.heroHeightScaleKey)
        userDefaults.set(BackupData.sanitizedExperimentalHeroBleedStrength(backup.experimentalHeroBleedStrength), forKey: ExperimentalVisualTuning.heroBleedStrengthKey)
        userDefaults.set(BackupData.sanitizedExperimentalHeroFadeDistanceScale(backup.experimentalHeroFadeDistanceScale), forKey: ExperimentalVisualTuning.heroFadeDistanceScaleKey)
        userDefaults.set(BackupData.sanitizedExperimentalSectionSpacingScale(backup.experimentalSectionSpacingScale), forKey: ExperimentalVisualTuning.sectionSpacingScaleKey)
        userDefaults.set(BackupData.sanitizedExperimentalCardRadiusScale(backup.experimentalCardRadiusScale), forKey: ExperimentalVisualTuning.cardRadiusScaleKey)
        userDefaults.set(BackupData.sanitizedExperimentalMediaCardScale(backup.experimentalMediaCardScale), forKey: ExperimentalVisualTuning.mediaCardScaleKey)
        userDefaults.set(BackupData.sanitizedExperimentalGlassStrength(backup.experimentalGlassStrength), forKey: ExperimentalVisualTuning.glassStrengthKey)
        userDefaults.set(BackupData.sanitizedExperimentalGradientBaseDarkness(backup.experimentalGradientBaseDarkness), forKey: ExperimentalVisualTuning.gradientBaseDarknessKey)
        userDefaults.set(BackupData.sanitizedExperimentalGradientAccentIntensity(backup.experimentalGradientAccentIntensity), forKey: ExperimentalVisualTuning.gradientAccentIntensityKey)
        userDefaults.set(BackupData.sanitizedExperimentalGradientScrollMotion(backup.experimentalGradientScrollMotion), forKey: ExperimentalVisualTuning.gradientScrollMotionKey)
        userDefaults.set(backup.experimentalGradientUseCustomColors, forKey: ExperimentalVisualTuning.gradientUseCustomColorsKey)
        if let experimentalGradientColorA = backup.experimentalGradientColorA {
            userDefaults.set(experimentalGradientColorA, forKey: ExperimentalVisualTuning.gradientColorAKey)
        }
        if let experimentalGradientColorB = backup.experimentalGradientColorB {
            userDefaults.set(experimentalGradientColorB, forKey: ExperimentalVisualTuning.gradientColorBKey)
        }
        if let experimentalGradientColorC = backup.experimentalGradientColorC {
            userDefaults.set(experimentalGradientColorC, forKey: ExperimentalVisualTuning.gradientColorCKey)
        }
        userDefaults.set(BackupData.sanitizedAtmosphereStyle(backup.atmosphereStyle), forKey: "atmosphereStyle")
        userDefaults.set(BackupData.sanitizedAtmosphereSolidColorSource(backup.atmosphereSolidColorSource), forKey: "atmosphereSolidColorSource")
        if let atmosphereSolidColor = backup.atmosphereSolidColor {
            userDefaults.set(atmosphereSolidColor, forKey: "atmosphereSolidColor")
        }
        let restoredMediaDetailHiddenElements = BackupData.sanitizedMediaDetailHiddenElements(backup.mediaDetailHiddenElements)
        userDefaults.set(BackupData.sanitizedMediaDetailElementOrder(backup.mediaDetailElementOrder), forKey: MediaDetailElement.orderStorageKey)
        userDefaults.set(restoredMediaDetailHiddenElements, forKey: MediaDetailElement.hiddenStorageKey)
        userDefaults.set(!MediaDetailElement.hiddenElements(from: restoredMediaDetailHiddenElements, legacyShowCastSection: true).contains(.cast), forKey: MediaDetailElement.legacyShowCastStorageKey)
        userDefaults.set(backup.mediaColumnsPortrait, forKey: "mediaColumnsPortrait")
        userDefaults.set(backup.mediaColumnsLandscape, forKey: "mediaColumnsLandscape")


        userDefaults.set(backup.autoClearCacheEnabled, forKey: "autoClearCacheEnabled")
        userDefaults.set(
            BackupData.sanitizedAutoClearCacheThresholdMB(
                backup.autoClearCacheThresholdMB
            ),
            forKey: "autoClearCacheThresholdMB"
        )
        userDefaults.set(
            BackupData.sanitizedHighQualityThreshold(backup.highQualityThreshold),
            forKey: "highQualityThreshold"
        )
        userDefaults.set(backup.backgroundHLSPipelineEnabled, forKey: "backgroundHLSPipelineEnabled")
        userDefaults.set(backup.autoUpdateServicesEnabled, forKey: "autoUpdateServicesEnabled")
        userDefaults.set(backup.servicesAutoModeEnabled, forKey: "servicesAutoModeEnabled")
        userDefaults.set(backup.servicesAutoSelectEpisodesEnabled, forKey: "servicesAutoSelectEpisodesEnabled")
        userDefaults.set(backup.servicesAutoModeErrorIntelligenceEnabled, forKey: AutoModeErrorIntelligenceSettings.enabledKey)
        let restoredAutoModeSourceIds = ExperimentalCloudLocalSourceSelectionPolicy.membership(
            current: currentAutoModeSourceIds,
            incoming: backup.servicesAutoModeSourceIds,
            preserving: preservedLocalSourceIDs
        )
        let orderedAutoModeSourceIds = BackupData.sanitizedStringList(backup.servicesAutoModeSourceOrderIds)
        let restoredAutoModeSourceOrderIds = ExperimentalCloudLocalSourceSelectionPolicy.order(
            current: currentAutoModeSourceOrderIds,
            incoming: orderedAutoModeSourceIds + restoredAutoModeSourceIds.filter {
                !orderedAutoModeSourceIds.contains($0)
            },
            preserving: preservedLocalSourceIDs
        )
        userDefaults.set(restoredAutoModeSourceIds, forKey: "servicesAutoModeSourceIds")
        userDefaults.set(restoredAutoModeSourceOrderIds, forKey: "servicesAutoModeSourceOrderIds")
        userDefaults.set(AutoModeQualityPreference.sanitizedRawValue(backup.servicesAutoModeQualityPreference), forKey: AutoModeQualityPreference.storageKey)

        if appliesTopLevelSources {
            if backup.topLevelSettingIsAuthoritative(
                storageKey: ServicesResultRankingSettings.minimumSimilarityKey
            ) {
                ServicesResultRankingSettings.setMinimumSimilarity(backup.servicesResultMinimumSimilarity)
            }
            if backup.topLevelSettingIsAuthoritative(
                storageKey: ServicesResultRankingSettings.dropMismatchedResultsKey
            ) {
                ServicesResultRankingSettings.setDropsMismatchedResults(backup.servicesDropMismatchedResults)
            }
            if backup.topLevelSettingIsAuthoritative(storageKey: "servicesIncludedStreamLanguages") {
                StreamLanguageFilter.setIncludedLanguages(backup.servicesIncludedStreamLanguages)
            }
            if backup.topLevelSettingIsAuthoritative(storageKey: "servicesHiddenStreamLanguages") {
                StreamLanguageFilter.setHiddenLanguages(backup.servicesHiddenStreamLanguages)
            }
            if backup.topLevelSettingIsAuthoritative(storageKey: "servicesHideStreamsWithoutLanguageData") {
                StreamLanguageFilter.setHidesStreamsWithoutLanguageData(backup.servicesHideStreamsWithoutLanguageData)
            }
            if backup.topLevelSettingIsAuthoritative(storageKey: "servicesAssumeOriginalAudio") {
                StreamLanguageFilter.setAssumesOriginalAudio(backup.servicesAssumeOriginalAudio)
            }
            if backup.topLevelSettingIsAuthoritative(storageKey: "servicesTreatDubbedAnimeAsEnglish") {
                StreamLanguageFilter.setTreatsDubbedAnimeAsEnglish(backup.servicesTreatDubbedAnimeAsEnglish)
            }
            if backup.topLevelSettingIsAuthoritative(storageKey: "servicesHiddenStreamQualities") {
                StreamLanguageFilter.setHiddenQualityHeights(backup.servicesHiddenStreamQualities)
            }
            if backup.topLevelSettingIsAuthoritative(storageKey: "servicesHideStreamsWithoutDetectedQuality") {
                StreamLanguageFilter.setHidesStreamsWithoutDetectedQuality(backup.servicesHideStreamsWithoutDetectedQuality)
            }
        }
        userDefaults.set(backup.servicesStremioStyleSheetEnabled, forKey: ServicesSheetPresentationSettings.stremioStyleEnabledKey)
        let restoredExtraRulesSourceIds: [String]?
        if backup.servicesExtraRulesSourceIds == nil,
           currentExtraRulesSourceIds == nil {

            restoredExtraRulesSourceIds = nil
        } else {
            let restoredBase = backup.servicesExtraRulesSourceIds
                .map(BackupData.sanitizedStringList)
                ?? restoredAutoModeSourceOrderIds
            restoredExtraRulesSourceIds = ExperimentalCloudLocalSourceSelectionPolicy.membership(
                current: preservedExtraRulesLocalSourceIds,
                incoming: restoredBase,
                preserving: preservedLocalSourceIDs
            )
        }
        if appliesTopLevelSources,
           backup.topLevelSettingIsAuthoritative(storageKey: "servicesExtraRulesSourceIds") {
            StreamLanguageFilter.setExtraRulesSourceIds(restoredExtraRulesSourceIds)
        }
        userDefaults.set(backup.githubReleaseAutoCheckEnabled, forKey: "githubReleaseAutoCheckEnabled")
        userDefaults.set(backup.githubReleaseUpdateAvailable, forKey: "githubReleaseUpdateAvailable")
        userDefaults.set(backup.githubReleaseLatestVersion, forKey: "githubReleaseLatestVersion")
        userDefaults.set(backup.githubReleaseURL, forKey: "githubReleaseURL")
        userDefaults.set(backup.githubReleaseShowAlertPending, forKey: "githubReleaseShowAlertPending")
        userDefaults.set(backup.githubReleaseLastPromptedVersion, forKey: "githubReleaseLastPromptedVersion")
        userDefaults.set(backup.filterHorrorContent, forKey: "filterHorror")
        userDefaults.set(BackupData.sanitizedSimilarityAlgorithm(backup.selectedSimilarityAlgorithm), forKey: "selectedSimilarityAlgorithm")

        if appliesTopLevelPerProfileData,
           backup.searchHistory.wasCaptured || !backup.searchHistory.queries.isEmpty,
           let searchHistoryData = try? JSONEncoder().encode(backup.searchHistory.queries) {
            userDefaults.set(searchHistoryData, forKey: "searchHistory")
        }
        performOnMainThread {

            if appliesTopLevelPerProfileData,
               backup.topLevelSettingIsAuthoritative(storageKey: "filterHorror") {
                TMDBContentFilter.shared.filterHorror = backup.filterHorrorContent
            }
            if appliesTopLevelPerProfileData,
               backup.topLevelSettingIsAuthoritative(storageKey: "selectedSimilarityAlgorithm") {
                AlgorithmManager.shared.selectedAlgorithm = SimilarityAlgorithm(rawValue: BackupData.sanitizedSimilarityAlgorithm(backup.selectedSimilarityAlgorithm)) ?? .hybrid
            }

            let settings = Settings.shared
            let theme = LunaTheme.shared
            settings.objectWillChange.send()
            theme.objectWillChange.send()
        }

        if appliesTopLevelCollections {
            let restoredCollections = backup.collections.map { $0.toLibraryCollection() }
            performOnMainThread {

                LibraryManager.shared.replaceCollectionsForMediaState(restoredCollections)
            }
        }

        if appliesTopLevelProgress {
            let progressManager = ProgressManager.shared
            progressManager.replaceProgressDataForRestore(
                BackupData.sanitizedProgressData(
                    backup.progressData,
                    preservingDeviceLocalReferences: true
                ),
                expectedProfileID: activeProfileID
            )
        }


        applyShareServicesModeIfNeeded(backup)

        let serviceStore = ServiceStore.shared
        let appliesTopLevelServices = appliesTopLevelSources && backup.hasServices
        let existingServices = appliesTopLevelServices ? serviceStore.getServices() : []
        let incomingServices = (appliesTopLevelServices ? backup.services : []).sorted(by: {
            if $0.sortIndex == $1.sortIndex {
                return $0.id.uuidString < $1.id.uuidString
            }
            return $0.sortIndex < $1.sortIndex
        })
        let servicesToRestore: [BackupService]
        var deviceLocalServiceIDs = Set<UUID>()
        if refreshCloudSources {
            let currentServices = existingServices.map { service in
                let metadata = (try? JSONEncoder().encode(service.metadata))
                    .flatMap { String(data: $0, encoding: .utf8) } ?? ""
                return BackupService(
                    id: service.id,
                    url: service.url,
                    jsonMetadata: metadata,
                    jsScript: service.jsScript,
                    isActive: service.isActive,
                    sortIndex: service.sortIndex
                )
            }
            deviceLocalServiceIDs = Set(currentServices.compactMap { service in
                BackupData.serviceForExperimentalCloudSync(service) == nil ? service.id : nil
            })
            servicesToRestore = ExperimentalCloudSourceRestorePolicy.services(
                current: currentServices,
                incoming: incomingServices
            )
        } else {
            servicesToRestore = incomingServices
        }
        let servicesToRemove = refreshCloudSources
            ? existingServices.filter { !deviceLocalServiceIDs.contains($0.id) }
            : existingServices
        servicesToRemove.forEach { serviceStore.remove($0) }
        for svc in servicesToRestore where !deviceLocalServiceIDs.contains(svc.id) {

            guard let script = ServiceStoreScope.securedScriptForRestore(
                svc.jsScript,
                serviceID: svc.id,
                profileID: activeProfileID
            ) else { continue }
            serviceStore.storeService(
                id: svc.id,
                url: svc.url,
                jsonMetadata: svc.jsonMetadata,
                jsScript: script,
                isActive: svc.isActive,
                sortIndex: svc.sortIndex
            )
        }
        if refreshCloudSources {
            let entities = serviceStore.getEntities()
            for (index, service) in servicesToRestore.enumerated() {
                entities.first(where: { $0.id == service.id })?.sortIndex = Int64(index)
            }
            serviceStore.save()
        }

        if appliesTopLevelSources, let stremioAddons = backup.stremioAddons {
            let stremioStore = StremioAddonStore.shared
            let incomingAddons = stremioAddons.sorted {
                if $0.sortIndex == $1.sortIndex {
                    return $0.id.uuidString < $1.id.uuidString
                }
                return $0.sortIndex < $1.sortIndex
            }
            let addonsToRestore: [BackupStremioAddon]
            var deviceLocalAddonIDs = Set<UUID>()
            if refreshCloudSources {
                let currentAddons = stremioStore.getAddons().map { addon in
                    let manifestJSON = (try? JSONEncoder().encode(addon.manifest))
                        .flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    return BackupStremioAddon(
                        id: addon.id,
                        configuredURL: addon.configuredURL,
                        manifestJSON: manifestJSON,
                        isActive: addon.isActive,
                        sortIndex: addon.sortIndex
                    )
                }
                deviceLocalAddonIDs = Set(currentAddons.compactMap { addon in
                    BackupData.stremioAddonForExperimentalCloudSync(addon) == nil ? addon.id : nil
                })
                addonsToRestore = ExperimentalCloudSourceRestorePolicy.stremioAddons(
                    current: currentAddons,
                    incoming: incomingAddons
                )
            } else {
                addonsToRestore = incomingAddons
            }

            let resolvedURLsByAddonID: [UUID: String] = addonsToRestore.reduce(into: [:]) { result, addon in
                let resolved = StremioConfiguredURLVault.resolve(
                    addonID: addon.id,
                    persistedURL: addon.configuredURL
                )
                guard resolved != addon.configuredURL else { return }
                result[addon.id] = resolved
            }

            if refreshCloudSources {
                for addon in stremioStore.getAddons() where !deviceLocalAddonIDs.contains(addon.id) {
                    stremioStore.remove(addon)
                }
            } else {
                stremioStore.removeAll()
            }

            for addon in addonsToRestore where !deviceLocalAddonIDs.contains(addon.id) {

                let storedURL = resolvedURLsByAddonID[addon.id] ?? addon.configuredURL
                let configuredURL = storedURL.trimmingCharacters(in: .whitespacesAndNewlines)
                if StremioConfiguredURLVault.isUnresolvedReference(configuredURL) {
                    Logger.shared.log(
                        "Skipping Stremio addon \(addon.id) from backup: its configured URL was stored in this device's Keychain and is not in the backup. Re-add it to restore it.",
                        type: "Stremio"
                    )
                    continue
                }
                guard !configuredURL.isEmpty,
                      let manifestData = addon.manifestJSON.data(using: .utf8),
                      let manifest = try? JSONDecoder().decode(StremioManifest.self, from: manifestData),
                      manifest.supportsInstallableResources else {
                    Logger.shared.log("Skipping invalid Stremio addon from backup: \(addon.id)", type: "Stremio")
                    continue
                }

                stremioStore.storeAddon(
                    id: addon.id,
                    configuredURL: configuredURL,

                    manifestJSON: addon.manifestJSON,
                    isActive: addon.isActive,
                    sortIndex: addon.sortIndex
                )
            }
            if refreshCloudSources {
                let entities = stremioStore.getEntities()
                for (index, addon) in addonsToRestore.enumerated() {
                    entities.first(where: { $0.id == addon.id })?.sortIndex = Int64(index)
                }
                stremioStore.save()
            }

        }


        if appliesTopLevelRatings, backup.hasUserRatings {
            UserRatingManager.shared.restoreRatingsAndNotes(
                ratings: BackupData.sanitizedUserRatings(backup.userRatings),
                notes: BackupData.sanitizedUserRatingNotes(backup.userRatingNotes),
                legacyAttachments: backup.userRatingLegacyAttachments
            )
        }

        if appliesTopLevelSources, let servicesSettings = backup.servicesSettings {
            let store = ProfileSettingsStore.services
            Self.restoreServicesSettings(
                servicesSettings,
                capturedCompletely: backup.servicesSettingsWereCaptured,
                to: store,
                preserving: refreshCloudSources ? preservedLocalSourceIDs : []
            )
        }

        restoreSharedSourcePayloads(backup)

        if !refreshCloudSources, !preservingCanonicalMediaState,
           appliesTopLevelSources, ProfileSettingsStore.sharesServices,
           let state = backup.mangayomiMediaState {
            do {
                try state.restore(metadataStore: ProfileSettingsStore.services, preferenceStore: nil)
            } catch {
                Logger.shared.log("BackupManager: Mangayomi inventory restore was refused; existing inventory preserved", type: "Storage")
                return false
            }
        }

        let privateConfigurationWasRestored = restoreProfileSnapshots(
            backup,
            preservingCanonicalMediaState: preservingCanonicalMediaState,
            preservingDeviceLocalNuvioCloudState: refreshCloudSources,
            restoresMangayomiMedia: !refreshCloudSources && !preservingCanonicalMediaState
        )
        guard privateConfigurationWasRestored else {
            Logger.shared.log(
                "BackupManager: private cloud configuration did not persist durably; restore requires rollback",
                type: "CloudSync"
            )
            return false
        }

        guard ProfileManager.shared.rosterStoreIsReadable else {
            Logger.shared.log(
                "BackupManager: restore did not contain a valid profile roster; the unreadable local roster remains quarantined",
                type: "Error"
            )
            return false
        }

#if os(iOS) || os(macOS)
        Task { @MainActor in
            await LocalNotificationManager.shared.reloadPersistedSelectionsAfterRestore()
        }
#endif

        Logger.shared.log("Backup restored successfully", type: "Info")
        return true
    }

    static let maximumProfileNameUTF8Bytes = ProfileManager.maximumNameUTF8Bytes
    static let maximumProfileAvatarSymbolUTF8Bytes = ProfileManager.maximumAvatarSymbolUTF8Bytes

    static func sanitizedProfileSnapshotForRestore(
        _ source: BackupProfileSnapshot,
        now: Date = Date()
    ) -> BackupProfileSnapshot? {
        var snapshot = source
        guard let name = ProfileManager.sanitizedName(source.name) else { return nil }
        snapshot.name = name
        snapshot.avatarSymbol = ProfileManager.sanitizedAvatarSymbol(source.avatarSymbol)
        snapshot.avatarColorHex = ProfileManager.sanitizedAvatarColorHex(source.avatarColorHex)
        if snapshot.avatarPhotoData?.isEmpty == true
            || (snapshot.avatarPhotoData?.count ?? 0) > ProfileAvatar.maximumPhotoBytes {
            snapshot.avatarPhotoData = nil
        }

        let sanitizedPINHash = ProfilePINHasher.sanitizedHash(source.pinHash)
        snapshot.pinHash = sanitizedPINHash
        snapshot.createdAt = sanitizedRequiredProfileClock(source.createdAt, now: now)
        snapshot.pinChangedAt = sanitizedPINHash == nil && source.pinHash != nil
            ? nil
            : sanitizedOptionalProfileClock(source.pinChangedAt, now: now)
        snapshot.kidsFlagChangedAt = sanitizedOptionalProfileClock(
            source.kidsFlagChangedAt,
            now: now
        )
        snapshot.servicesSettings = BackupData.servicesSettingsForExperimentalCloudSync(
            source.servicesSettings
        ) ?? [:]
        return snapshot
    }

    private static func sanitizedRequiredProfileClock(_ value: Date, now: Date) -> Date {
        let seconds = value.timeIntervalSince1970
        let maximum = now.timeIntervalSince1970
            + MediaStateEnvelopeValidator.maximumFutureClockSkew
        guard seconds.isFinite else { return now }
        if seconds < 0 { return Date(timeIntervalSince1970: 0) }
        if seconds > maximum { return now }
        return value
    }

    private static func sanitizedOptionalProfileClock(_ value: Date?, now: Date) -> Date? {
        guard let value else { return nil }
        let seconds = value.timeIntervalSince1970
        let maximum = now.timeIntervalSince1970
            + MediaStateEnvelopeValidator.maximumFutureClockSkew
        guard seconds.isFinite, seconds >= 0 else { return nil }
        return seconds > maximum ? now : value
    }

    static func profileSnapshotsAdmittedForRestore(
        _ snapshots: [BackupProfileSnapshot],
        existingProfileIDs: Set<UUID>,
        admittingUnrosteredPrivateConfiguration: Bool = false
    ) -> [BackupProfileSnapshot] {
        var seenIDs = Set<UUID>()
        var candidates: [BackupProfileSnapshot] = []
        candidates.reserveCapacity(min(snapshots.count, ProfileManager.maximumProfiles))

        let now = Date()
        for rawSnapshot in snapshots {
            guard let snapshot = sanitizedProfileSnapshotForRestore(rawSnapshot, now: now),
                  seenIDs.insert(snapshot.id).inserted else { continue }
            candidates.append(snapshot)
        }

        let existingCandidateIDs = Set(
            candidates.lazy
                .filter { existingProfileIDs.contains($0.id) }
                .prefix(ProfileManager.maximumProfiles)
                .map(\.id)
        )
        let newcomerCapacity = max(
            0,
            ProfileManager.maximumProfiles - (
                admittingUnrosteredPrivateConfiguration
                    ? existingCandidateIDs.count
                    : existingProfileIDs.count
            )
        )
        var admittedNewcomers = 0
        var admitted: [BackupProfileSnapshot] = []
        admitted.reserveCapacity(min(candidates.count, ProfileManager.maximumProfiles))
        for snapshot in candidates {
            if existingCandidateIDs.contains(snapshot.id) {
                admitted.append(snapshot)
            } else if admittedNewcomers < newcomerCapacity {
                admittedNewcomers += 1
                admitted.append(snapshot)
            }
        }
        return admitted
    }

    private func restoreProfileSnapshots(
        _ backup: BackupData,
        preservingCanonicalMediaState: Bool = false,
        preservingDeviceLocalNuvioCloudState: Bool = false,
        restoresMangayomiMedia: Bool = false
    ) -> Bool {
        guard let snapshots = backup.profiles, !snapshots.isEmpty else {
            if let owner = backup.activeProfileID,
               owner != ProfileManager.shared.activeProfileID {
                Logger.shared.log(
                    "BackupManager: this backup holds a single profile (\(owner)) and was restored into \(ProfileManager.shared.activeProfileID)",
                    type: "Info"
                )
            }
            return true
        }
        var existingProfileIDs = Set<UUID>()
        performOnMainThread {
            let manager = ProfileManager.shared

            existingProfileIDs = manager.rosterStoreIsReadable
                ? Set(manager.profiles.map(\.id))
                : []
        }
        let admittedSnapshots = Self.profileSnapshotsAdmittedForRestore(
            snapshots,
            existingProfileIDs: existingProfileIDs,
            admittingUnrosteredPrivateConfiguration: preservingCanonicalMediaState
        )
        if admittedSnapshots.count != snapshots.count {
            Logger.shared.log(
                "BackupManager: admitted \(admittedSnapshots.count) of \(snapshots.count) unique, valid profile snapshot(s) within the roster cap",
                type: "Error"
            )
        }

        var acceptedProfileIDs = Set<UUID>()
        if preservingCanonicalMediaState {
            acceptedProfileIDs = Set(admittedSnapshots.map(\.id))
        } else {
            performOnMainThread {

                acceptedProfileIDs = ProfileManager.shared.mergeProfilesFromBackup(
                admittedSnapshots.map {
                    Profile(
                        id: $0.id,
                        name: $0.name,
                        avatarSymbol: $0.avatarSymbol,
                        avatarColorHex: $0.avatarColorHex,
                        avatarPhotoData: $0.avatarPhotoData,
                        pinHash: $0.pinHash,
                        isKidsProfile: $0.isKidsProfile,
                        createdAt: $0.createdAt,
                        pinChangedAt: $0.pinChangedAt,
                        kidsFlagChangedAt: $0.kidsFlagChangedAt
                    )
                }
                )

            }
        }

        var privateConfigurationWasRestored = true
        for snapshot in admittedSnapshots {
            let id = snapshot.id
            let isUnrosteredCanonicalProfile = preservingCanonicalMediaState
                && !existingProfileIDs.contains(id)
            guard acceptedProfileIDs.contains(id) else {
                Logger.shared.log(
                    "BackupManager: skipped profile \(id)'s data; the roster merge did not admit it",
                    type: "Error"
                )
                continue
            }

            if !preservingCanonicalMediaState, snapshot.progressWasCaptured {
                ProgressManager.shared.applyRestoredProgressData(
                    BackupData.sanitizedProgressData(
                        snapshot.progressData,
                        preservingDeviceLocalReferences: true
                    ),
                    forProfile: id
                )
            }
            if !preservingCanonicalMediaState, snapshot.ratingsWereCaptured {
                UserRatingManager.shared.restoreRatingsAndNotes(
                    ratings: BackupData.sanitizedUserRatings(snapshot.userRatings),
                    notes: BackupData.sanitizedUserRatingNotes(snapshot.userRatingNotes),
                    legacyAttachments: snapshot.userRatingLegacyAttachments,
                    forProfile: id
                )
            }
            if !preservingCanonicalMediaState, snapshot.collectionsWereCaptured {
                performOnMainThread {
                    LibraryManager.shared.replaceCollectionsForMediaState(
                        snapshot.collections.map { $0.toLibraryCollection() },
                        forProfile: id
                    )
                }
            }
            let store = ProfileSettingsStore.shared.store(for: id)

            if isUnrosteredCanonicalProfile {
                continue
            }

            if restoresMangayomiMedia, let state = snapshot.mangayomiMediaState {
                do {
                    try state.restore(
                        metadataStore: ProfileSettingsStore.sharesServices ? nil : store,
                        preferenceStore: store
                    )
                } catch {
                    Logger.shared.log("BackupManager: Mangayomi profile configuration restore was refused; existing configuration preserved", type: "Storage")
                    privateConfigurationWasRestored = false
                }
            }

            if snapshot.searchHistory.wasCaptured || !snapshot.searchHistory.queries.isEmpty,
               let searchHistoryData = try? JSONEncoder().encode(snapshot.searchHistory.queries) {
                store.set(searchHistoryData, forKey: "searchHistory")
            }
            let preservesNuvioStateForThisDestination = preservingDeviceLocalNuvioCloudState
                && existingProfileIDs.contains(id)
                && (!ProfileSettingsStore.sharesServices
                    || id == ProfileManager.defaultProfileID)
            _ = restoreProfileSources(
                snapshot,
                into: store,
                profileID: id,
                preservingDeviceLocalNuvioCloudState: preservesNuvioStateForThisDestination
            )

            var appliedSettingCount = 0
            for (key, data) in snapshot.settings where Self.carriesProfileScopedSetting(key) {
                if preservingCanonicalMediaState,
                   MediaStateSettingRegistry.scope(for: key) != nil {
                    continue
                }
                guard appliedSettingCount < Self.maximumProfileSettingKeys else { break }
                guard let value = Self.validatedBackupSettingValue(
                    from: data,
                    forKey: key
                ) else { continue }
                store.set(value, forKey: key)
                appliedSettingCount += 1
            }
        }
        Logger.shared.log(
            "BackupManager: restored \(admittedSnapshots.filter { acceptedProfileIDs.contains($0.id) }.count) of \(snapshots.count) profiles from the backup",
            type: "Info"
        )
        return privateConfigurationWasRestored
    }
}
