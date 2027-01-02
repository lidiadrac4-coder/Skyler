//
//  PlayerSettingsView.swift
//  Sora
//
//  Created by Francesco on 19/09/25.
//

import SwiftUI

enum ExternalPlayer: String, CaseIterable, Identifiable {
    case none = "Default"
    case infuse = "Infuse"
    case vlc = "VLC"
    case outPlayer = "OutPlayer"
    case nPlayer = "nPlayer"
    case senPlayer = "SenPlayer"
    case tracy = "TracyPlayer"
    case vidHub = "VidHub"

    var id: String { rawValue }

    func schemeURL(for urlString: String) -> URL? {
        let endpoint: String
        switch self {
        case .infuse:
            endpoint = "infuse://x-callback-url/play"
        case .senPlayer:
            endpoint = "senplayer://x-callback-url/play"
        case .tracy:
            endpoint = "tracy://open"
        case .vidHub:
            endpoint = "open-vidhub://x-callback-url/open"
        case .vlc, .outPlayer, .nPlayer:
            let url = urlString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? urlString
            switch self {
            case .vlc: return URL(string: "vlc://\(url)")
            case .outPlayer: return URL(string: "outplayer://\(url)")
            case .nPlayer: return URL(string: "nplayer-\(url)")
            default: return nil
            }
        case .none:
            return nil
        }
        var components = URLComponents(string: endpoint)
        components?.queryItems = [URLQueryItem(name: "url", value: urlString)]
        let encodedQuery = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components?.percentEncodedQuery = encodedQuery
        return components?.url
    }

}

final class PlayerSettingsStore: ObservableObject {

    private let profileStore: UserDefaults

    @Published var playbackEngine: PlaybackEngine {
        didSet { PlaybackEngine.setSelected(playbackEngine, defaults: profileStore) }
    }

    @Published var defaultPlaybackSpeed: Double {
        didSet { profileStore.set(defaultPlaybackSpeed, forKey: "defaultPlaybackSpeed") }
    }

    @Published var holdSpeed: Double {
        didSet { profileStore.set(holdSpeed, forKey: "holdSpeedPlayer") }
    }

    @Published var externalPlayer: ExternalPlayer {
        didSet { profileStore.set(externalPlayer.rawValue, forKey: "externalPlayer") }
    }

    @Published var landscapeOnly: Bool {
        didSet { profileStore.set(landscapeOnly, forKey: "alwaysLandscape") }
    }

    @Published var playerPlaybackLockEnabled: Bool {
        didSet { PlayerPlaybackLockSettings.setEnabled(playerPlaybackLockEnabled, defaults: profileStore) }
    }

    #if !os(tvOS)
    @Published var preferDownloadedMedia: Bool {
        didSet { profileStore.set(preferDownloadedMedia, forKey: "preferDownloadedMedia") }
    }
    #endif

    @Published var aniSkipAutoSkip: Bool {
        didSet { profileStore.set(aniSkipAutoSkip, forKey: "aniSkipAutoSkip") }
    }

    @Published var aniSkipEnabled: Bool {
        didSet { profileStore.set(aniSkipEnabled, forKey: "aniSkipEnabled") }
    }

    @Published var introDBEnabled: Bool {
        didSet { profileStore.set(introDBEnabled, forKey: "introDBEnabled") }
    }

    @Published var introDBAppEnabled: Bool {
        didSet { profileStore.set(introDBAppEnabled, forKey: "introDBAppEnabled") }
    }

    @Published var skip85sEnabled: Bool {
        didSet { profileStore.set(skip85sEnabled, forKey: "skip85sEnabled") }
    }

    @Published var skip85sAlwaysVisible: Bool {
        didSet { profileStore.set(skip85sAlwaysVisible, forKey: "skip85sAlwaysVisible") }
    }

    @Published var autoplayNextEpisodeEnabled: Bool {
        didSet { profileStore.set(autoplayNextEpisodeEnabled, forKey: AutoplayNextEpisodeSettings.enabledKey) }
    }

    @Published var showNextEpisodeButton: Bool {
        didSet { profileStore.set(showNextEpisodeButton, forKey: "showNextEpisodeButton") }
    }

    @Published var showPlayerServicesButton: Bool {
        didSet { profileStore.set(showPlayerServicesButton, forKey: PlayerServicesButtonSettings.key) }
    }

    @Published var showNextEpisodePosterButton: Bool {
        didSet { profileStore.set(showNextEpisodePosterButton, forKey: "showNextEpisodePosterButton") }
    }

    @Published var nextEpisodeThreshold: Double {
        didSet { profileStore.set(nextEpisodeThreshold, forKey: "nextEpisodeThreshold") }
    }

    @Published var nextEpisodeSkipFillerEnabled: Bool {
        didSet { profileStore.set(nextEpisodeSkipFillerEnabled, forKey: NextEpisodeFillerSettings.enabledKey) }
    }

    @Published var playerBrightnessGestureEnabled: Bool {
        didSet { profileStore.set(playerBrightnessGestureEnabled, forKey: "playerBrightnessGestureEnabled") }
    }

    @Published var playerVolumeGestureEnabled: Bool {
        didSet { profileStore.set(playerVolumeGestureEnabled, forKey: "playerVolumeGestureEnabled") }
    }

    @Published var playerTwoFingerTapPlayPauseEnabled: Bool {
        didSet { profileStore.set(playerTwoFingerTapPlayPauseEnabled, forKey: "playerTwoFingerTapPlayPauseEnabled") }
    }

    @Published var playerCenterTapPlayPauseEnabled: Bool {
        didSet { profileStore.set(playerCenterTapPlayPauseEnabled, forKey: "playerCenterTapPlayPauseEnabled") }
    }

    @Published var playerDoubleTapSeekEnabled: Bool {
        didSet { profileStore.set(playerDoubleTapSeekEnabled, forKey: "playerDoubleTapSeekEnabled") }
    }

    @Published var playerDoubleTapSeekSeconds: Double {
        didSet { profileStore.set(playerDoubleTapSeekSeconds, forKey: "playerDoubleTapSeekSeconds") }
    }

    @Published var playerOpenSubtitlesEnabled: Bool {
        didSet { profileStore.set(playerOpenSubtitlesEnabled, forKey: "playerOpenSubtitlesEnabled") }
    }

    @Published var playerOpenSubtitlesAutoFallbackEnabled: Bool {
        didSet { profileStore.set(playerOpenSubtitlesAutoFallbackEnabled, forKey: "playerOpenSubtitlesAutoFallbackEnabled") }
    }

    @Published var playerSubtitleAppearanceEnabled: Bool {
        didSet { profileStore.set(playerSubtitleAppearanceEnabled, forKey: "playerSubtitleAppearanceEnabled") }
    }

    @Published var mpvForegroundFPS: Int {
        didSet { profileStore.set(mpvForegroundFPS == 60 ? 60 : 30, forKey: "mpvForegroundFPS") }
    }

    @Published var mpvMetalQualityProfile: MPVMetalQualityProfile {
        didSet { profileStore.set(mpvMetalQualityProfile.rawValue, forKey: "mpvMetalQualityProfile") }
    }

    @Published var mpvUpscalingMode: MPVUpscalingMode {
        didSet { profileStore.set(mpvUpscalingMode.rawValue, forKey: "mpvUpscalingMode") }
    }

    @Published var mpvAnimeUpscalingMode: MPVUpscalingMode {
        didSet { profileStore.set(mpvAnimeUpscalingMode.rawValue, forKey: "mpvAnimeUpscalingMode") }
    }

    @Published var mpvLiveUpscalingMode: MPVUpscalingMode {
        didSet { profileStore.set(mpvLiveUpscalingMode.rawValue, forKey: "mpvLiveUpscalingMode") }
    }

    @Published var mpvAdditionalUpscalingEnabled: Bool {
        didSet { profileStore.set(mpvAdditionalUpscalingEnabled, forKey: "mpvAdditionalUpscalingEnabled") }
    }

    @Published var mpvNeuralUpscaler: MPVNeuralUpscaler {
        didSet { profileStore.set(mpvNeuralUpscaler.rawValue, forKey: "mpvNeuralUpscaler") }
    }

    @Published var mpvUpscalingTargetTV: MPVTVUpscalingTarget {
        didSet { profileStore.set(mpvUpscalingTargetTV.rawValue, forKey: MPVTVUpscalingTarget.defaultsKey) }
    }

    @Published var mpvNeuralUpscalerTV: MPVNeuralUpscaler {
        didSet { profileStore.set(mpvNeuralUpscalerTV.rawValue, forKey: "mpvNeuralUpscalerTV") }
    }


    @Published var mpvPerformanceOverlayEnabled: Bool {
        didSet { profileStore.set(mpvPerformanceOverlayEnabled, forKey: "mpvPerformanceOverlayEnabled") }
    }

    @Published var mpvAppExitPictureInPictureEnabled: Bool {
        didSet { profileStore.set(mpvAppExitPictureInPictureEnabled, forKey: "mpvAppExitPictureInPictureEnabled") }
    }

    @Published var mpvPictureInPictureEnabled: Bool {
        didSet { profileStore.set(mpvPictureInPictureEnabled, forKey: "mpvPictureInPictureEnabled") }
    }

    @Published var mpvDolbyVisionEnabled: Bool {
        didSet { profileStore.set(mpvDolbyVisionEnabled, forKey: "mpvDolbyVisionEnabled") }
    }

    @Published var mpvDolbyAtmosEnabled: Bool {
        didSet { profileStore.set(mpvDolbyAtmosEnabled, forKey: "mpvDolbyAtmosEnabled") }
    }

    @Published var mpvTrueHDAtmosEnabled: Bool {
        didSet { profileStore.set(mpvTrueHDAtmosEnabled, forKey: "mpvTrueHDAtmosEnabled") }
    }

    @Published var mpvHDRMode: MPVHDRMode {
        didSet { profileStore.set(mpvHDRMode.rawValue, forKey: "mpvHDRMode") }
    }

    @Published var audioComfortMode: AudioComfortMode {
        didSet { profileStore.set(audioComfortMode.rawValue, forKey: "audioComfortMode") }
    }

    @Published var audioComfortScopeCategories: Set<AudioComfortContentCategory> {
        didSet { profileStore.set(audioComfortScopeCategories.map { $0.rawValue }, forKey: "audioComfortScopeCategories") }
    }

    @Published var mpvSurroundSoundEnabled: Bool {
        didSet { profileStore.set(mpvSurroundSoundEnabled, forKey: "mpvSurroundSoundEnabled") }
    }

    @Published var experimentalMPVPreloadEnabled: Bool {
        didSet { profileStore.set(experimentalMPVPreloadEnabled, forKey: ExperimentalFeatureState.mpvPreloadEnabledKey) }
    }

    @Published var experimentalMPVSmoothTransitionEnabled: Bool {
        didSet { profileStore.set(experimentalMPVSmoothTransitionEnabled, forKey: ExperimentalFeatureState.mpvSmoothTransitionEnabledKey) }
    }

    @Published var experimentalMPVPreloadCellularEnabled: Bool {
        didSet { profileStore.set(experimentalMPVPreloadCellularEnabled, forKey: ExperimentalFeatureState.mpvPreloadCellularEnabledKey) }
    }

    @Published var experimentalMPVPreloadWifiLimitMB: Int {
        didSet { profileStore.set(ExperimentalFeatureState.clampedMPVPreloadWifiLimitMB(experimentalMPVPreloadWifiLimitMB), forKey: ExperimentalFeatureState.mpvPreloadWifiLimitMBKey) }
    }

    @Published var experimentalMPVPreloadCellularLimitMB: Int {
        didSet { profileStore.set(ExperimentalFeatureState.clampedMPVPreloadCellularLimitMB(experimentalMPVPreloadCellularLimitMB), forKey: ExperimentalFeatureState.mpvPreloadCellularLimitMBKey) }
    }

    @Published var experimentalMPVPreloadAutoClearEnabled: Bool {
        didSet { profileStore.set(experimentalMPVPreloadAutoClearEnabled, forKey: ExperimentalFeatureState.mpvPreloadAutoClearKey) }
    }

    @Published var experimentalMPVShowRemainingTime: Bool {
        didSet { profileStore.set(experimentalMPVShowRemainingTime, forKey: ExperimentalFeatureState.mpvShowRemainingTimeKey) }
    }

    @Published var experimentalMPVPreciseProgress: Bool {
        didSet { profileStore.set(experimentalMPVPreciseProgress, forKey: ExperimentalFeatureState.mpvPreciseProgressKey) }
    }

    @Published var experimentalMPVIgnoreSpecialSubtitleStyles: Bool {
        didSet { profileStore.set(experimentalMPVIgnoreSpecialSubtitleStyles, forKey: ExperimentalFeatureState.mpvIgnoreSpecialSubtitleStylesKey) }
    }

    private static func migratedBool(store: UserDefaults, genericKey: String, legacyKey: String, defaultValue: Bool) -> Bool {
        if store.object(forKey: genericKey) == nil {
            let value = store.object(forKey: legacyKey) as? Bool ?? defaultValue
            store.set(value, forKey: genericKey)
            return value
        }
        return store.bool(forKey: genericKey)
    }

    private static func migratedDouble(store: UserDefaults, genericKey: String, legacyKey: String, defaultValue: Double) -> Double {
        if store.object(forKey: genericKey) == nil {
            let value = store.double(forKey: legacyKey)
            let resolved = value.isFinite && value > 0 ? value : defaultValue
            store.set(resolved, forKey: genericKey)
            return resolved
        }
        let value = store.double(forKey: genericKey)
        return value.isFinite && value > 0 ? value : defaultValue
    }

    private static func resolvedBool(store: UserDefaults, genericKey: String, legacyKey: String, defaultValue: Bool) -> Bool {
        if store.object(forKey: genericKey) == nil {
            return store.object(forKey: legacyKey) as? Bool ?? defaultValue
        }
        return store.bool(forKey: genericKey)
    }

    private static func resolvedDouble(store: UserDefaults, genericKey: String, legacyKey: String, defaultValue: Double) -> Double {
        if store.object(forKey: genericKey) == nil {
            let value = store.double(forKey: legacyKey)
            return value.isFinite && value > 0 ? value : defaultValue
        }
        let value = store.double(forKey: genericKey)
        return value.isFinite && value > 0 ? value : defaultValue
    }

    static func sanitizedNumericSetting(
        _ value: Double,
        default defaultValue: Double,
        range: ClosedRange<Double>
    ) -> Double {
        guard value.isFinite, value > 0 else { return defaultValue }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    func migrateLegacyKeysIfNeeded() {
        let store = profileStore

        _ = Self.migratedBool(store: store, genericKey: "playerBrightnessGestureEnabled", legacyKey: "vlcBrightnessGestureEnabled", defaultValue: false)
        _ = Self.migratedBool(store: store, genericKey: "playerVolumeGestureEnabled", legacyKey: "vlcVolumeGestureEnabled", defaultValue: false)

        if store.object(forKey: "playerTwoFingerTapPlayPauseEnabled") == nil {
            store.set(store.object(forKey: "mpvTwoFingerTapEnabled") as? Bool ?? true, forKey: "playerTwoFingerTapPlayPauseEnabled")
        }

        if store.object(forKey: "playerCenterTapPlayPauseEnabled") == nil {
            store.set(true, forKey: "playerCenterTapPlayPauseEnabled")
        }

        _ = Self.migratedBool(store: store, genericKey: "playerDoubleTapSeekEnabled", legacyKey: "vlcDoubleTapSeekEnabled", defaultValue: true)
        _ = Self.migratedDouble(store: store, genericKey: "playerDoubleTapSeekSeconds", legacyKey: "vlcDoubleTapSeekSeconds", defaultValue: 10.0)
        _ = Self.migratedBool(store: store, genericKey: "playerOpenSubtitlesEnabled", legacyKey: "vlcOpenSubtitlesEnabled", defaultValue: false)
        _ = Self.migratedBool(store: store, genericKey: "playerOpenSubtitlesAutoFallbackEnabled", legacyKey: "vlcOpenSubtitlesAutoFallbackEnabled", defaultValue: true)
        _ = Self.migratedBool(store: store, genericKey: "playerSubtitleAppearanceEnabled", legacyKey: "enableVLCSubtitleEditMenu", defaultValue: true)

        if store.object(forKey: "playerSubtitleOverlayBottomConstant") == nil,
           store.object(forKey: "vlcSubtitleOverlayBottomConstant") != nil {
            store.set(store.double(forKey: "vlcSubtitleOverlayBottomConstant"), forKey: "playerSubtitleOverlayBottomConstant")
        }
    }

    init() {
        let store = ProfileSettingsStore.active
        self.profileStore = store
        self.playbackEngine = PlaybackEngine.selected(defaults: store)
        let savedDefaultSpeed = store.double(forKey: "defaultPlaybackSpeed")
        self.defaultPlaybackSpeed = Self.sanitizedNumericSetting(
            savedDefaultSpeed,
            default: 1.0,
            range: 0.25...3.0
        )

        let savedSpeed = store.double(forKey: "holdSpeedPlayer")
        self.holdSpeed = Self.sanitizedNumericSetting(
            savedSpeed,
            default: 2.0,
            range: 0.1...3.0
        )

        let raw = store.string(forKey: "externalPlayer") ?? ExternalPlayer.none.rawValue
        self.externalPlayer = ExternalPlayer(rawValue: raw) ?? .none

        self.landscapeOnly = store.bool(forKey: "alwaysLandscape")
        self.playerPlaybackLockEnabled = PlayerPlaybackLockSettings.isEnabled(defaults: store)

        #if !os(tvOS)
        self.preferDownloadedMedia = store.bool(forKey: "preferDownloadedMedia")
        #endif

        self.aniSkipAutoSkip = store.bool(forKey: "aniSkipAutoSkip")

        if store.object(forKey: "aniSkipEnabled") == nil {
            self.aniSkipEnabled = true
        } else {
            self.aniSkipEnabled = store.bool(forKey: "aniSkipEnabled")
        }

        if store.object(forKey: "introDBEnabled") == nil {
            self.introDBEnabled = true
        } else {
            self.introDBEnabled = store.bool(forKey: "introDBEnabled")
        }

        if store.object(forKey: "introDBAppEnabled") == nil {
            self.introDBAppEnabled = true
        } else {
            self.introDBAppEnabled = store.bool(forKey: "introDBAppEnabled")
        }

        self.skip85sEnabled = store.bool(forKey: "skip85sEnabled")
        self.skip85sAlwaysVisible = store.bool(forKey: "skip85sAlwaysVisible")

        if store.object(forKey: "showNextEpisodeButton") == nil {
            self.showNextEpisodeButton = true
        } else {
            self.showNextEpisodeButton = store.bool(forKey: "showNextEpisodeButton")
        }

        self.showPlayerServicesButton = PlayerServicesButtonSettings.isEnabled(defaults: store)

        self.showNextEpisodePosterButton = store.bool(forKey: "showNextEpisodePosterButton")

        let savedThreshold = store.double(forKey: "nextEpisodeThreshold")
        self.nextEpisodeThreshold = Self.sanitizedNumericSetting(
            savedThreshold,
            default: 0.90,
            range: 0.50...0.99
        )
        self.nextEpisodeSkipFillerEnabled = NextEpisodeFillerSettings.isEnabled(defaults: store)
        self.autoplayNextEpisodeEnabled = AutoplayNextEpisodeSettings.isEnabled(defaults: store)

        self.playerBrightnessGestureEnabled = Self.resolvedBool(store: store, genericKey: "playerBrightnessGestureEnabled", legacyKey: "vlcBrightnessGestureEnabled", defaultValue: false)
        self.playerVolumeGestureEnabled = Self.resolvedBool(store: store, genericKey: "playerVolumeGestureEnabled", legacyKey: "vlcVolumeGestureEnabled", defaultValue: false)
        self.playerTwoFingerTapPlayPauseEnabled = Self.resolvedBool(store: store, genericKey: "playerTwoFingerTapPlayPauseEnabled", legacyKey: "mpvTwoFingerTapEnabled", defaultValue: true)
        self.playerCenterTapPlayPauseEnabled = store.object(forKey: "playerCenterTapPlayPauseEnabled") == nil
            ? true
            : store.bool(forKey: "playerCenterTapPlayPauseEnabled")

        self.playerDoubleTapSeekEnabled = Self.resolvedBool(store: store, genericKey: "playerDoubleTapSeekEnabled", legacyKey: "vlcDoubleTapSeekEnabled", defaultValue: true)
        self.playerDoubleTapSeekSeconds = Self.sanitizedNumericSetting(
            Self.resolvedDouble(
                store: store,
                genericKey: "playerDoubleTapSeekSeconds",
                legacyKey: "vlcDoubleTapSeekSeconds",
                defaultValue: 10.0
            ),
            default: 10.0,
            range: 5.0...60.0
        )
        self.playerOpenSubtitlesEnabled = Self.resolvedBool(store: store, genericKey: "playerOpenSubtitlesEnabled", legacyKey: "vlcOpenSubtitlesEnabled", defaultValue: false)
        self.playerOpenSubtitlesAutoFallbackEnabled = Self.resolvedBool(store: store, genericKey: "playerOpenSubtitlesAutoFallbackEnabled", legacyKey: "vlcOpenSubtitlesAutoFallbackEnabled", defaultValue: true)
        self.playerSubtitleAppearanceEnabled = Self.resolvedBool(store: store, genericKey: "playerSubtitleAppearanceEnabled", legacyKey: "enableVLCSubtitleEditMenu", defaultValue: true)

        self.mpvForegroundFPS = store.integer(forKey: "mpvForegroundFPS") == 30 ? 30 : 60
        let metalQualityRaw = store.string(forKey: "mpvMetalQualityProfile") ?? MPVMetalQualityProfile.defaultProfile.rawValue
        self.mpvMetalQualityProfile = MPVMetalQualityProfile(rawValue: metalQualityRaw) ?? .defaultProfile
        let upscalingRaw = store.string(forKey: "mpvUpscalingMode") ?? MPVUpscalingMode.defaultMode.rawValue
        self.mpvUpscalingMode = MPVUpscalingMode(rawValue: upscalingRaw) ?? .defaultMode
        let animeUpscalingRaw = store.string(forKey: "mpvAnimeUpscalingMode") ?? upscalingRaw
        self.mpvAnimeUpscalingMode = MPVUpscalingMode(rawValue: animeUpscalingRaw) ?? .defaultMode
        let liveUpscalingRaw = store.string(forKey: "mpvLiveUpscalingMode") ?? upscalingRaw
        self.mpvLiveUpscalingMode = MPVUpscalingMode(rawValue: liveUpscalingRaw) ?? .defaultMode
        self.mpvAdditionalUpscalingEnabled = store.object(forKey: "mpvAdditionalUpscalingEnabled") as? Bool ?? true
        let neuralUpscalerRaw = store.string(forKey: "mpvNeuralUpscaler") ?? MPVNeuralUpscaler.defaultUpscaler.rawValue
        self.mpvNeuralUpscaler = MPVNeuralUpscaler(rawValue: neuralUpscalerRaw) ?? .defaultUpscaler
        let neuralUpscalerTVRaw = store.string(forKey: "mpvNeuralUpscalerTV") ?? MPVNeuralUpscaler.defaultUpscaler.rawValue
        self.mpvNeuralUpscalerTV = MPVNeuralUpscaler(rawValue: neuralUpscalerTVRaw) ?? .defaultUpscaler
        self.mpvUpscalingTargetTV = MPVTVUpscalingTarget.selected(defaults: store)
        self.mpvPerformanceOverlayEnabled = store.bool(forKey: "mpvPerformanceOverlayEnabled")
        self.mpvAppExitPictureInPictureEnabled = store.bool(forKey: "mpvAppExitPictureInPictureEnabled")
        self.mpvPictureInPictureEnabled = store.object(forKey: "mpvPictureInPictureEnabled") as? Bool ?? false
        let hdrModeRaw = store.string(forKey: "mpvHDRMode") ?? MPVHDRMode.defaultMode.rawValue
        self.mpvHDRMode = MPVHDRMode(rawValue: hdrModeRaw) ?? .defaultMode
        self.mpvDolbyVisionEnabled = store.object(forKey: "mpvDolbyVisionEnabled") as? Bool ?? true
        self.mpvDolbyAtmosEnabled = store.object(forKey: "mpvDolbyAtmosEnabled") as? Bool ?? true
        self.mpvTrueHDAtmosEnabled = store.object(forKey: "mpvTrueHDAtmosEnabled") as? Bool ?? true
        let audioComfortModeRaw = store.string(forKey: "audioComfortMode") ?? AudioComfortMode.defaultMode.rawValue
        self.audioComfortMode = AudioComfortMode(rawValue: audioComfortModeRaw) ?? .defaultMode
        if let rawScopes = store.array(forKey: "audioComfortScopeCategories") as? [String] {
            self.audioComfortScopeCategories = Set(rawScopes.compactMap { AudioComfortContentCategory(rawValue: $0) })
        } else {
            self.audioComfortScopeCategories = AudioComfortContentCategory.defaultScope
        }
        self.mpvSurroundSoundEnabled = store.object(forKey: "mpvSurroundSoundEnabled") == nil
            ? true
            : store.bool(forKey: "mpvSurroundSoundEnabled")

        self.experimentalMPVPreloadEnabled = store.object(forKey: ExperimentalFeatureState.mpvPreloadEnabledKey) as? Bool ?? true
        self.experimentalMPVSmoothTransitionEnabled = store.object(forKey: ExperimentalFeatureState.mpvSmoothTransitionEnabledKey) as? Bool ?? true
        self.experimentalMPVPreloadCellularEnabled = store.bool(forKey: ExperimentalFeatureState.mpvPreloadCellularEnabledKey)
        let wifiLimit = store.integer(forKey: ExperimentalFeatureState.mpvPreloadWifiLimitMBKey)
        self.experimentalMPVPreloadWifiLimitMB = ExperimentalFeatureState.resolvedMPVPreloadWifiLimitMB(wifiLimit)
        let cellularLimit = store.integer(forKey: ExperimentalFeatureState.mpvPreloadCellularLimitMBKey)
        self.experimentalMPVPreloadCellularLimitMB = ExperimentalFeatureState.resolvedMPVPreloadCellularLimitMB(cellularLimit)
        self.experimentalMPVPreloadAutoClearEnabled = (store.object(forKey: ExperimentalFeatureState.mpvPreloadAutoClearKey) as? Bool) ?? true
        self.experimentalMPVShowRemainingTime = store.object(forKey: ExperimentalFeatureState.mpvShowRemainingTimeKey) as? Bool ?? true
        self.experimentalMPVPreciseProgress = store.object(forKey: ExperimentalFeatureState.mpvPreciseProgressKey) as? Bool ?? true
        self.experimentalMPVIgnoreSpecialSubtitleStyles = store.bool(forKey: ExperimentalFeatureState.mpvIgnoreSpecialSubtitleStylesKey)

        // Repair legacy, synced, or manually edited numeric values before any
        // player path reads them directly from the profile store.
        store.set(self.defaultPlaybackSpeed, forKey: "defaultPlaybackSpeed")
        store.set(self.holdSpeed, forKey: "holdSpeedPlayer")
        store.set(self.nextEpisodeThreshold, forKey: "nextEpisodeThreshold")
        store.set(self.playerDoubleTapSeekSeconds, forKey: "playerDoubleTapSeekSeconds")
    }
}

enum PlayerSettingsSearchTarget: String, Hashable {
    case defaultPlaybackSpeed
    case holdSpeed
    case forceLandscape
    case playbackLock
    case servicesButton
    case externalPlayer
    case inAppPlayer
    case preferDownloadedEpisodes
    case mpvSettings
    case subtitleDefaults
    case enableSubtitlesByDefault
    case defaultSubtitleLanguage
    case subtitleDelay
    case autoAudioLanguage
    case preferredAnimeAudio
    case subtitleAppearance
    case subtitleEditMenu
    case subtitleTextColor
    case subtitleStrokeColor
    case subtitleStrokeWidth
    case subtitleFontSize
    case subtitleVerticalPosition
    case captionBackground
    case resetSubtitleStyle
    case moltenVKQuality
    case playbackGestures
    case brightnessGesture
    case volumeGesture
    case twoFingerPlayPause
    case centerTapPlayPause
    case doubleTapSeek
    case seekAmount
    case openSubtitles
    case openSubtitlesAutoFallback
    case skipSegments
    case aniSkip
    case theIntroDB
    case introDB
    case autoSkip
    case skip85sFallback
    case alwaysShowSkip85s
    case nextEpisode
    case showNextEpisodeButton
    case useEpisodePoster
    case skipFillerEpisodes
    case appearanceThreshold
    case streamWarmupCache
    case nextEpisodeStaging
    case allowCellularWarmup
    case autoClearWarmupCache
    case wifiCacheLimit
    case cellularCacheLimit
    case showRemainingTime
    case preciseProgressAdjustment
    case ignoreSpecialSubtitleStyles
    case pictureInPicture
    case pipWhenLeavingApp
    case upscaling
    case neuralUpscaling
    case performanceOverlay
    case hdrOutput
    case dolbyVision
    case dolbyAtmos
    case trueHDAtmos
    case surroundSound
    case comfortAudio
    case comfortAudioApplyToAll
    case inlineFrameRate

    var anchorID: String {
        "player-settings-search-\(rawValue)"
    }

    func isAvailable(
        compatibility: IntelMacCompatibilityPolicy = PlatformCapabilities.current.intelMacCompatibility,
        playbackEngine: PlaybackEngine? = nil
    ) -> Bool {
        guard compatibility.isEnabled else { return true }
        switch self {
        case .moltenVKQuality, .upscaling, .neuralUpscaling, .hdrOutput:
            return compatibility.supportsEnhancedMPVRendering
        case .dolbyAtmos, .trueHDAtmos:
            return compatibility.supportsAtmosPassthrough
        case .pictureInPicture, .pipWhenLeavingApp:
            let selection: PlaybackEngine
            if let playbackEngine {
                selection = playbackEngine
            } else {
                let store = ProfileSettingsStore.active
                selection = PlaybackEngine.selected(
                    persistedEngine: store.string(forKey: PlaybackEngine.defaultsKey),
                    legacyInAppPlayer: store.string(forKey: "inAppPlayer"),
                    deviceFamily: .current
                )
            }
            return compatibility.supportsMPVPictureInPicture
                || PlaybackLaunchPlan.make(selection: selection, deviceFamily: .current).primary == .avPlayer
        default:
            return true
        }
    }

    var isMPVSettingsTarget: Bool {
        let usesAVPlayer: Bool
#if os(tvOS)
        usesAVPlayer = PlaybackEngine.selected == .avPlayer
#else
        usesAVPlayer = PlaybackLaunchPlan.make(
            selection: .selected,
            deviceFamily: .current
        ).primary == .avPlayer
#endif
        if usesAVPlayer {
            switch self {
            case .subtitleDefaults,
                 .enableSubtitlesByDefault,
                 .defaultSubtitleLanguage,
                 .autoAudioLanguage,
                 .preferredAnimeAudio,
                 .subtitleAppearance,
                 .subtitleTextColor,
                 .subtitleStrokeColor,
                 .subtitleStrokeWidth,
                 .subtitleFontSize,
                 .subtitleVerticalPosition,
                 .captionBackground,
                 .resetSubtitleStyle,
                 .seekAmount,
                 .nextEpisode,
                 .showNextEpisodeButton,
                 .appearanceThreshold,
                 .pictureInPicture:
                return false
#if !os(tvOS)
            case .playbackGestures,
                 .doubleTapSeek,
                 .pipWhenLeavingApp:
                return false
#endif
#if os(tvOS)

            case .aniSkip,
                 .theIntroDB,
                 .introDB,
                 .autoSkip:
                return false
#endif
            default:
                break
            }
        }
        switch self {
        case .defaultPlaybackSpeed,
             .holdSpeed,
             .forceLandscape,
             .playbackLock,
             .servicesButton,
             .externalPlayer,
             .inAppPlayer,
             .preferDownloadedEpisodes:
            return false
        default:
            return true
        }
    }

    var expandedGroup: String? {
        switch self {
        case .subtitleDefaults,
             .enableSubtitlesByDefault,
             .defaultSubtitleLanguage,
             .subtitleDelay:
            return "subDefaults"
        case .autoAudioLanguage, .preferredAnimeAudio:
            return "autoAudio"
        case .subtitleAppearance,
             .subtitleEditMenu,
             .subtitleTextColor,
             .subtitleStrokeColor,
             .subtitleStrokeWidth,
             .subtitleFontSize,
             .subtitleVerticalPosition,
             .captionBackground,
             .resetSubtitleStyle:
            return "subAppearance"
        case .playbackGestures,
             .brightnessGesture,
             .volumeGesture,
             .twoFingerPlayPause,
             .centerTapPlayPause,
             .doubleTapSeek:
            return "gestures"
        case .seekAmount:
#if os(tvOS)
            return "remote"
#else
            return "gestures"
#endif
        case .pictureInPicture,
             .pipWhenLeavingApp,
             .moltenVKQuality,
             .upscaling,
             .neuralUpscaling,
             .performanceOverlay,
             .hdrOutput,
             .dolbyVision,
             .dolbyAtmos,
             .trueHDAtmos,
             .surroundSound,
             .comfortAudio,
             .comfortAudioApplyToAll,
             .inlineFrameRate:
            return "rendering"
        case .openSubtitles, .openSubtitlesAutoFallback:
            return "openSubs"
        case .skipSegments,
             .aniSkip,
             .theIntroDB,
             .introDB,
             .autoSkip,
             .skip85sFallback,
             .alwaysShowSkip85s:
            return "skip"
        case .nextEpisode,
             .showNextEpisodeButton,
             .useEpisodePoster,
             .skipFillerEpisodes,
             .appearanceThreshold:
            return "nextEp"
        case .streamWarmupCache,
             .nextEpisodeStaging,
             .allowCellularWarmup,
             .autoClearWarmupCache,
             .wifiCacheLimit,
             .cellularCacheLimit,
             .showRemainingTime,
             .preciseProgressAdjustment,
             .ignoreSpecialSubtitleStyles:
            return "experimental"
        case .defaultPlaybackSpeed,
             .holdSpeed,
             .forceLandscape,
             .playbackLock,
             .servicesButton,
             .externalPlayer,
             .inAppPlayer,
             .preferDownloadedEpisodes,
             .mpvSettings:
            return nil
        }
    }
}

struct PlayerSettingsView: View {
#if os(macOS)
    @AppStorage(MacExternalPlayerRegistry.selectedBundleIdentifierKey, store: .standard) private var macExternalPlayer = ""
#endif
    let initialSearchTarget: PlayerSettingsSearchTarget?
    private let showsMPVSettingsOnly: Bool
    @StateObject private var store = PlayerSettingsStore()
    @Environment(\.dismiss) private var dismiss
#if !os(tvOS)
    @Environment(\.lunaSettingsSearchPresentation) private var settingsSearchPresentation
#endif
    @State private var expandedGroups: Set<String> = []
    @State private var didFocusInitialSearchTarget = false
    private var playbackSpeedOptions: [Double] {
#if os(tvOS)
        TVPlayerSettingsOptions.preservingSelection(
            [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0],
            selected: store.defaultPlaybackSpeed
        )
#else
        [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
#endif
    }
    private let doubleTapSeekOptions: [Double] = [5, 10, 15, 20, 30, 45, 60]

    init(initialSearchTarget: PlayerSettingsSearchTarget? = nil) {
        let reachableTarget = Self.reachableSearchTarget(initialSearchTarget)
        self.initialSearchTarget = reachableTarget
        self.showsMPVSettingsOnly = reachableTarget?.isMPVSettingsTarget == true
    }

    private static func reachableSearchTarget(
        _ target: PlayerSettingsSearchTarget?
    ) -> PlayerSettingsSearchTarget? {
        guard let target else { return nil }
        guard target.isAvailable() else { return .mpvSettings }
        switch target {
        case .pipWhenLeavingApp:
#if os(tvOS)
            return .pictureInPicture
#else
            let masterEnabled = ProfileSettingsStore.active.object(forKey: "mpvPictureInPictureEnabled") as? Bool ?? false
            return masterEnabled ? target : .pictureInPicture
#endif
        case .appearanceThreshold, .useEpisodePoster, .skipFillerEpisodes:
#if os(tvOS)
            if target != .appearanceThreshold { return .showNextEpisodeButton }
#endif
            let nextEnabled = ProfileSettingsStore.active.object(forKey: "showNextEpisodeButton") as? Bool ?? true
            return nextEnabled ? target : .showNextEpisodeButton
        case .openSubtitlesAutoFallback:
            return ProfileSettingsStore.active.bool(forKey: "playerOpenSubtitlesEnabled")
                ? target
                : .openSubtitles
        default:
            return target
        }
    }

    private var accent: Color { KitsuneVisualTheme.kitsune.accent }

    private var usesMPVSettings: Bool {
        #if os(tvOS)
        store.playbackEngine != .avPlayer
        #else
        PlaybackLaunchPlan.make(
            selection: store.playbackEngine,
            deviceFamily: .current
        ).primary == .mpv
        #endif
    }

    private var mpvPlayerSettingsSummary: String {
        if PlatformCapabilities.current.intelMacCompatibility.isEnabled {
            return "Rendering, subtitles, keyboard controls, skipping, and next episode."
        }
        #if os(tvOS)
        return "Rendering, subtitles, remote controls, PiP, skipping, and next episode."
        #else
        return "Rendering, subtitles, gestures, PiP, skipping, and next episode."
        #endif
    }

    private var pictureInPictureSettingsDescription: String {
        #if os(tvOS)
        "Show the Picture in Picture button when supported."
        #else
        "Show Picture in Picture controls when the current stream supports them."
        #endif
    }

    private var defaultPlayerSettingsDisabled: Bool {
        #if os(macOS)
        !macExternalPlayer.isEmpty
        #elseif os(tvOS)
        false
        #else
        store.externalPlayer != .none
        #endif
    }

    private var mpvLockedFooter: String {
        #if os(tvOS)
        "Choose MPV to use MPV features."
        #else
        "Use MPV, Default external playback, and MoltenVK to unlock advanced features."
        #endif
    }

    var body: some View {
        Group {
            if showsMPVSettingsOnly {
                MPVPlayerSettingsPage(store: store, initialSearchTarget: initialSearchTarget)
            } else {
                playerOverview
            }
        }
        .task {
            store.migrateLegacyKeysIfNeeded()
        }
    }

    private var playerOverview: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(spacing: 22) {
                LunaScrollingPageHeading("Media Player")
                VStack(spacing: 8) {
                    GlassSection(header: isTvOS ? "Playback Defaults" : "Default Player") {
                        VStack(spacing: 0) {
                            GlassDetailRow(title: "Default Playback Speed") {
                                Picker("", selection: $store.defaultPlaybackSpeed) {
                                    ForEach(playbackSpeedOptions, id: \.self) { speed in
                                        Text(formatSpeed(speed)).tag(speed)
                                    }
                                }
                                .playerSettingsMenuStyle()
                            }
                            .id(PlayerSettingsSearchTarget.defaultPlaybackSpeed.anchorID)

#if os(iOS)
                            GlassDivider(leadingInset: 16)
                            GlassDetailRow(title: String(format: "Hold Speed: %.1fx", store.holdSpeed)) {
                                Stepper("", value: $store.holdSpeed, in: 0.1...3, step: 0.1)
                                    .labelsHidden()
                            }
                            .id(PlayerSettingsSearchTarget.holdSpeed.anchorID)
#endif

                            #if os(iOS)
                            GlassDivider(leadingInset: 16)
                            GlassDetailRow(title: "Force Landscape") {
                                Toggle("", isOn: $store.landscapeOnly)
                                    .labelsHidden()
                                    .tint(accent)
                            }
                            .id(PlayerSettingsSearchTarget.forceLandscape.anchorID)
                            #endif
                        }
                    }
                    .disabled(defaultPlayerSettingsDisabled)

                }

                VStack(spacing: 8) {
                    GlassSection {
                        VStack(spacing: 0) {
#if os(macOS)
                        GlassDetailRow(title: "Media Player") {
                            Picker("", selection: $macExternalPlayer) {
                                Text("Pandora").tag("")
                                ForEach(MacExternalPlayerRegistry.shared.installedApplications) { application in
                                    Text(application.name).tag(application.id)
                                }
                            }
                            .playerSettingsMenuStyle()
                        }
                        .id(PlayerSettingsSearchTarget.externalPlayer.anchorID)
                        GlassDivider(leadingInset: 16)
#elseif !os(tvOS)
                        GlassDetailRow(title: "Media Player") {
                            Picker("", selection: $store.externalPlayer) {
                                ForEach(ExternalPlayer.allCases) { player in
                                    Text(player.rawValue).tag(player)
                                }
                            }
                            .playerSettingsMenuStyle()
                        }
                        .id(PlayerSettingsSearchTarget.externalPlayer.anchorID)

                        GlassDivider(leadingInset: 16)
#endif

                        GlassDetailRow(title: "Playback Engine") {
                            Picker("", selection: $store.playbackEngine) {
                                ForEach(PlaybackEngine.availableSelections(deviceFamily: .current)) { engine in
                                    Text(engine.displayName).tag(engine)
                                }
                            }
                            .playerSettingsMenuStyle()
                        }
                        .id(PlayerSettingsSearchTarget.inAppPlayer.anchorID)

#if os(iOS)
                        GlassDivider(leadingInset: 16)

                        GlassDetailRow(
                            title: "Playback Lock Button",
) {
                            Toggle("", isOn: $store.playerPlaybackLockEnabled)
                                .labelsHidden()
                                .tint(accent)
                        }
                        .id(PlayerSettingsSearchTarget.playbackLock.anchorID)
#endif
#if !os(tvOS)
                        GlassDivider(leadingInset: 16)

                        GlassDetailRow(
                            title: "Services Button",
) {
                            Toggle("", isOn: $store.showPlayerServicesButton)
                                .labelsHidden()
                                .tint(accent)
                        }
                        .id(PlayerSettingsSearchTarget.servicesButton.anchorID)

                        GlassDivider(leadingInset: 16)

                        GlassDetailRow(title: "Prefer Downloaded Episodes") {
                            Toggle("", isOn: $store.preferDownloadedMedia)
                                .labelsHidden()
                                .tint(accent)
                        }
                        .id(PlayerSettingsSearchTarget.preferDownloadedEpisodes.anchorID)
#endif
                        }
                    }
#if !os(tvOS)
                    if isIPad {
                    }
#endif
                }

                if usesMPVSettings {
                    VStack(spacing: 8) {
                        GlassSection {
                            NavigationLink {
                                searchableMPVSettingsPage
                            } label: {
                                GlassDetailRow(
                                    icon: "play.rectangle.fill",
                                    iconColor: .indigo,
                                    title: "MPV Player Settings",
) {
                                    valueChevron("Open")
                                }
                            }
                            .playerSettingsRowButtonStyle()
                            .id(PlayerSettingsSearchTarget.mpvSettings.anchorID)
                        }
                    }
                } else {
                    #if os(tvOS)
                    VStack(spacing: 8) {
                        GlassSection(header: "Playback") {
                            VStack(spacing: 0) {
                                PlayerSubtitleDefaultsGroup(expandedGroups: $expandedGroups, usesMPVSettings: usesMPVSettings)
                                GlassDivider()
                                PlayerSubtitleAppearanceGroup(store: store, expandedGroups: $expandedGroups, usesMPVSettings: usesMPVSettings)
                                GlassDivider()
                                PlayerRemoteControlsGroup(store: store, expandedGroups: $expandedGroups)
                                GlassDivider()
                                PlayerSkipSegmentsGroup(store: store, expandedGroups: $expandedGroups)
                                GlassDivider()
                                PlayerNextEpisodeGroup(store: store, expandedGroups: $expandedGroups)
                                if PlatformCapabilities.current.supportsPictureInPicture {
                                    GlassDivider()
                                    settingsToggleRow(
                                        title: "Picture in Picture",
                                        binding: $store.mpvPictureInPictureEnabled
                                    )
                                }
                            }
                        }
                    }
                    #endif
#if !os(tvOS)
                    VStack(spacing: 8) {
                        GlassSection(header: "AVPlayer Core") {
                            VStack(spacing: 0) {
                                PlayerSubtitleDefaultsGroup(expandedGroups: $expandedGroups, usesMPVSettings: usesMPVSettings)
                                GlassDivider()
                                PlayerSubtitleAppearanceGroup(store: store, expandedGroups: $expandedGroups, usesMPVSettings: usesMPVSettings)
                                GlassDivider()
                                avPlayerGesturesGroup
                                GlassDivider()
                                avPlayerNextEpisodeGroup
                                if PlatformCapabilities.current.supportsPictureInPicture {
                                    GlassDivider()
                                    settingsToggleRow(
                                        title: "Picture in Picture",
                                        binding: $store.mpvPictureInPictureEnabled
                                    )
                                    .id(PlayerSettingsSearchTarget.pictureInPicture.anchorID)
#if os(iOS)
                                    if store.mpvPictureInPictureEnabled {
                                        GlassDivider(leadingInset: 16)
                                        settingsToggleRow(
                                            title: "PiP When Leaving App",
                                            binding: $store.mpvAppExitPictureInPictureEnabled
                                        )
                                        .id(PlayerSettingsSearchTarget.pipWhenLeavingApp.anchorID)
                                    }
#endif
                                }
                            }
                        }
                    }
#endif
                    VStack(spacing: 8) {
                        GlassSection(header: "MPV Advanced Features") {
                            HStack(spacing: 10) {
                                Image(systemName: "lock.fill")
                                    .foregroundColor(.white.opacity(0.5))
                                Text(isTvOS ? "Requires MPV" : "Requires MoltenVK MPV")
                                    .font(.subheadline)
                                    .foregroundColor(.white.opacity(0.5))
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                        }
                        GlassSectionFooter(mpvLockedFooter)
                    }
                }
                }
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
            .onAppear {
                focusInitialSearchTarget(using: scrollProxy)
            }
        }
        .lunaPageTitle("Media Player")
        .lunaHideScrollIndicators()
        .background(SettingsGradientBackground().ignoresSafeArea())
        .lunaDarkToolbar()
    }

    @ViewBuilder
    private var searchableMPVSettingsPage: some View {
#if os(tvOS)
        MPVPlayerSettingsPage(store: store, initialSearchTarget: initialSearchTarget)
#else
        if let settingsSearchPresentation {
            ScopedSettingsSearchContainer(
                content: { MPVPlayerSettingsPage(store: store, initialSearchTarget: initialSearchTarget) },
                results: settingsSearchPresentation.results
            )
        } else {
            MPVPlayerSettingsPage(store: store, initialSearchTarget: initialSearchTarget)
        }
#endif
    }

    @ViewBuilder
    private var avPlayerGesturesGroup: some View {
        disclosureHeader(PlatformCapabilities.current.platform == .macOS ? "Keyboard and Pointer" : "Playback Gestures", icon: PlatformCapabilities.current.platform == .macOS ? "keyboard" : "hand.draw", iconColor: .green, key: "gestures")
            .id(PlayerSettingsSearchTarget.playbackGestures.anchorID)
        if isExpanded("gestures") {
#if os(macOS)
#else
            GlassDivider(leadingInset: 16)
            settingsToggleRow(
                title: "Double-Tap Seek",
                binding: $store.playerDoubleTapSeekEnabled
            )
            .id(PlayerSettingsSearchTarget.doubleTapSeek.anchorID)
#endif
            GlassDivider(leadingInset: 16)
            GlassDetailRow(
                title: "Seek Amount",
) {
#if os(tvOS)
                Picker("", selection: $store.playerDoubleTapSeekSeconds) {
                    ForEach(TVPlayerSettingsOptions.preservingSelection(doubleTapSeekOptions, selected: store.playerDoubleTapSeekSeconds), id: \.self) { seconds in
                        Text("\(Int(seconds))s").tag(seconds)
                    }
                }
                .playerSettingsMenuStyle()
#else
                Stepper("", value: $store.playerDoubleTapSeekSeconds, in: 5...60, step: 5)
                    .labelsHidden()
#endif
            }
            .id(PlayerSettingsSearchTarget.seekAmount.anchorID)
        }
    }

    @ViewBuilder
    private var avPlayerNextEpisodeGroup: some View {
        disclosureHeader("Next Episode", icon: "forward.end.fill", iconColor: .yellow, key: "nextEp")
            .id(PlayerSettingsSearchTarget.nextEpisode.anchorID)
        if isExpanded("nextEp") {
            GlassDivider(leadingInset: 16)
            settingsToggleRow(
                title: "Autoplay Next Episode",
                binding: $store.autoplayNextEpisodeEnabled
            )
            GlassDivider(leadingInset: 16)
            settingsToggleRow(
                title: "Show Next Episode Button",
                binding: $store.showNextEpisodeButton
            )
            .id(PlayerSettingsSearchTarget.showNextEpisodeButton.anchorID)
            if store.showNextEpisodeButton {
                GlassDivider(leadingInset: 16)
                GlassDetailRow(
                    title: "Appearance Threshold",
) {
                    HStack(spacing: 8) {
#if !os(tvOS)
                        Text("\(Int(store.nextEpisodeThreshold * 100))%")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.5))
#endif
#if os(tvOS)
                        Picker("Appearance Threshold", selection: $store.nextEpisodeThreshold) {
                            ForEach(TVPlayerSettingsOptions.nextEpisodeThresholds(including: store.nextEpisodeThreshold), id: \.self) { value in
                                Text("\(Int((value * 100).rounded()))%").tag(value)
                            }
                        }
                        .labelsHidden()
                        .playerSettingsMenuStyle()
#else
                        Stepper("", value: $store.nextEpisodeThreshold, in: 0.50...0.99, step: 0.05)
                            .labelsHidden()
#endif
                    }
                }
                .id(PlayerSettingsSearchTarget.appearanceThreshold.anchorID)
            }
        }
    }

    private func isExpanded(_ key: String) -> Bool {
        expandedGroups.contains(key)
    }

    private func disclosureHeader(_ title: String, icon: String, iconColor: Color, key: String) -> some View {
        PlayerSettingsDisclosureHeader(
            title: title,
            icon: icon,
            iconColor: iconColor,
            key: key,
            expandedGroups: $expandedGroups
        )
    }

    private func valueChevron(_ text: String) -> some View {
        PlayerSettingsValueChevron(text: text)
    }

    private func formatSpeed(_ speed: Double) -> String {
        let oneDecimal = (speed * 10).rounded() / 10
        if abs(speed - oneDecimal) < 0.001 {
            return String(format: "%.1fx", speed)
        }
        return String(format: "%.2fx", speed)
    }

    private func focusInitialSearchTarget(using scrollProxy: ScrollViewProxy) {
        guard !didFocusInitialSearchTarget, let initialSearchTarget else { return }
        didFocusInitialSearchTarget = true

        if let expandedGroup = initialSearchTarget.expandedGroup {
            expandedGroups.insert(expandedGroup)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.easeInOut(duration: 0.28)) {
                scrollProxy.scrollTo(initialSearchTarget.anchorID, anchor: .center)
            }
        }
    }

    private func settingsToggleRow(title: String, detail: String = "", binding: Binding<Bool>) -> some View {
        GlassDetailRow(title: title) {
            Toggle("", isOn: binding)
                .labelsHidden()
                .accessibilityLabel(title)
#if os(tvOS)
                .accessibilityIdentifier(title == "Autoplay Next Episode" ? "tv.settings.player.autoplayNextEpisode" : "")
#endif
                .tint(KitsuneVisualTheme.kitsune.accent)
        }
    }
}

private struct PlayerSettingsDisclosureHeader: View {
    let title: String
    let icon: String
    let iconColor: Color
    let key: String
    @Binding var expandedGroups: Set<String>

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                if expandedGroups.contains(key) {
                    expandedGroups.remove(key)
                } else {
                    expandedGroups.insert(key)
                }
            }
        } label: {
            GlassDetailRow(icon: icon, iconColor: iconColor, title: title) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(isTvOS ? Color.secondary : Color.white.opacity(0.4))
                    .rotationEffect(.degrees(expandedGroups.contains(key) ? 90 : 0))
            }
        }
        .playerSettingsRowButtonStyle()
#if os(tvOS)
        .accessibilityIdentifier("tv.settings.player.group.\(key)")
        .accessibilityValue(expandedGroups.contains(key) ? "Expanded" : "Collapsed")
#endif
    }
}

private struct PlayerSettingsValueChevron: View {
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Text(text)
                .font(.caption)
                .foregroundColor(isTvOS ? Color.secondary : Color.white.opacity(0.5))
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(isTvOS ? Color.secondary : Color.white.opacity(0.3))
        }
    }
}



private struct PlayerAutoAudioGroup: View {
    @Binding var expandedGroups: Set<String>
    @AppStorage("preferredAutoAudioLanguage", store: ProfileSettingsStore.active) private var preferredAutoAudioLanguage = "en"
    @AppStorage("preferredAnimeAudioLanguage", store: ProfileSettingsStore.active) private var preferredAnimeAudioLanguage = "en"

    var body: some View {
        Group {
        disclosureHeader("Auto audio", icon: "waveform", iconColor: .mint, key: "autoAudio")
            .id(PlayerSettingsSearchTarget.autoAudioLanguage.anchorID)
        if expandedGroups.contains("autoAudio") {
            GlassDivider(leadingInset: 16)
            NavigationLink(destination: PlayerLanguageSelectionView(
                title: "Auto Audio Language",
                selectedLanguage: $preferredAutoAudioLanguage,
                allowedLanguageIDs: ["en", "es", "es-419"],
                displayNameOverrides: ["es-419": "Latino"]
            )) {
                GlassDetailRow(title: "Auto Audio Language") {
                    valueChevron(preferredAutoAudioLanguage == "es-419" ? "Latino" : MediaLanguageCatalog.displayName(for: preferredAutoAudioLanguage))
                }
            }
            .playerSettingsRowButtonStyle()
            .id(PlayerSettingsSearchTarget.autoAudioLanguage.anchorID)
            GlassDivider(leadingInset: 16)
            NavigationLink(destination: PlayerLanguageSelectionView(
                title: "Preferred Anime Audio",
                selectedLanguage: $preferredAnimeAudioLanguage,
                allowedLanguageIDs: ["en", "es", "es-419"],
                displayNameOverrides: ["es-419": "Latino"]
            )) {
                GlassDetailRow(title: "Preferred Anime Audio") {
                    valueChevron(preferredAnimeAudioLanguage == "es-419" ? "Latino" : MediaLanguageCatalog.displayName(for: preferredAnimeAudioLanguage))
                }
            }
            .playerSettingsRowButtonStyle()
            .id(PlayerSettingsSearchTarget.preferredAnimeAudio.anchorID)
        }
        }
        .onAppear {
            normalizeLanguagePreference(&preferredAutoAudioLanguage)
            normalizeLanguagePreference(&preferredAnimeAudioLanguage)
        }
    }

    private func disclosureHeader(_ title: String, icon: String, iconColor: Color, key: String) -> some View {
        PlayerSettingsDisclosureHeader(
            title: title,
            icon: icon,
            iconColor: iconColor,
            key: key,
            expandedGroups: $expandedGroups
        )
    }

    private func valueChevron(_ text: String) -> some View {
        PlayerSettingsValueChevron(text: text)
    }

    private func normalizeLanguagePreference(_ value: inout String) {
        let allowed = Set(["en", "es", "es-419"])
        let canonical = MediaLanguageCatalog.canonicalID(for: value) ?? value
        value = allowed.contains(canonical) ? canonical : "en"
    }
}

private struct PlayerSubtitleDefaultsGroup: View {
    @Binding var expandedGroups: Set<String>
    let usesMPVSettings: Bool
    @AppStorage("playerSubtitleDelaySeconds", store: ProfileSettingsStore.active) private var subtitleDelaySeconds = 0.0
    @AppStorage("enableSubtitlesByDefault", store: ProfileSettingsStore.active) private var enableSubtitlesByDefault = false
    @AppStorage("defaultSubtitleLanguage", store: ProfileSettingsStore.active) private var defaultSubtitleLanguage = "en"
    var body: some View {
        subtitleDefaultsGroup
    }

    @ViewBuilder
    private var subtitleDefaultsGroup: some View {
        disclosureHeader("Subtitle Defaults", icon: "captions.bubble", iconColor: .blue, key: "subDefaults")
            .id(PlayerSettingsSearchTarget.subtitleDefaults.anchorID)
        if isExpanded("subDefaults") {
            GlassDivider(leadingInset: 16)
            settingsToggleRow(
                title: "Enable Subtitles by Default",
                binding: $enableSubtitlesByDefault
            )
            .id(PlayerSettingsSearchTarget.enableSubtitlesByDefault.anchorID)

            GlassDivider(leadingInset: 16)

            NavigationLink(destination: PlayerLanguageSelectionView(
                title: "Default Subtitle Language",
                selectedLanguage: $defaultSubtitleLanguage,
                allowedLanguageIDs: ["en", "es"]
            )) {
                GlassDetailRow(title: "Default Subtitle Language") {
                    valueChevron(getLanguageName(defaultSubtitleLanguage))
                }
            }
            .playerSettingsRowButtonStyle()
            .id(PlayerSettingsSearchTarget.defaultSubtitleLanguage.anchorID)

            if usesMPVSettings {
                GlassDivider(leadingInset: 16)

                GlassDetailRow(title: "Subtitle Delay") {
                    VStack(spacing: 10) {
                        Text(PlayerSubtitleTiming.label(subtitleDelaySeconds))
                            .monospacedDigit()
                        HStack(spacing: 18) {
                            Button {
                                subtitleDelaySeconds = PlayerSubtitleTiming.sanitized(PlayerSubtitleTiming.sanitized(subtitleDelaySeconds) - PlayerSubtitleTiming.step)
                            } label: {
                                Image(systemName: "minus")
                            }
                            .accessibilityLabel("Decrease subtitle delay by 0.25 seconds")
                            Button("Reset") { subtitleDelaySeconds = 0 }
                            Button {
                                subtitleDelaySeconds = PlayerSubtitleTiming.sanitized(PlayerSubtitleTiming.sanitized(subtitleDelaySeconds) + PlayerSubtitleTiming.step)
                            } label: {
                                Image(systemName: "plus")
                            }
                            .accessibilityLabel("Increase subtitle delay by 0.25 seconds")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .id(PlayerSettingsSearchTarget.subtitleDelay.anchorID)
            }

            GlassDivider(leadingInset: 16)

        }
    }

    private func getLanguageName(_ code: String) -> String {
        MediaLanguageCatalog.displayName(for: code)
    }
    private func isExpanded(_ key: String) -> Bool {
        expandedGroups.contains(key)
    }

    private func disclosureHeader(_ title: String, icon: String, iconColor: Color, key: String) -> some View {
        PlayerSettingsDisclosureHeader(
            title: title,
            icon: icon,
            iconColor: iconColor,
            key: key,
            expandedGroups: $expandedGroups
        )
    }

    private func valueChevron(_ text: String) -> some View {
        PlayerSettingsValueChevron(text: text)
    }

    private func settingsToggleRow(title: String, detail: String = "", binding: Binding<Bool>) -> some View {
        GlassDetailRow(title: title) {
            Toggle("", isOn: binding)
                .labelsHidden()
                .accessibilityLabel(title)
                .tint(KitsuneVisualTheme.kitsune.accent)
        }
    }

}

private struct PlayerSubtitleAppearanceGroup: View {
    @ObservedObject var store: PlayerSettingsStore
    @Binding var expandedGroups: Set<String>
    let usesMPVSettings: Bool
    @State private var subtitleTextColorName: String = "White"
    @State private var subtitleStrokeColorName: String = "Black"
    @State private var subtitleStrokeWidth: Double = 1.0
    @State private var subtitleFontSizePresetName: String = "Medium"
    @State private var subtitleVerticalOffset: Double = -6.0
    @State private var subtitleClosedCaptionBackground: Bool = false

    var body: some View {
        subtitleAppearanceGroup
    }

    @ViewBuilder
    private var subtitleAppearanceGroup: some View {
        disclosureHeader("Subtitle Appearance", icon: "textformat.size", iconColor: .purple, key: "subAppearance")
            .id(PlayerSettingsSearchTarget.subtitleAppearance.anchorID)
            .onAppear {
                refreshPlayerSubtitleStyleStateFromDefaults()
            }
        if isExpanded("subAppearance") {
#if !os(tvOS)
            if usesMPVSettings {
                GlassDivider(leadingInset: 16)
                settingsToggleRow(
                    title: "Subtitle Edit Menu",
                    binding: $store.playerSubtitleAppearanceEnabled
                )
                .id(PlayerSettingsSearchTarget.subtitleEditMenu.anchorID)
            }
#endif

            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: "Subtitle Text Color") {
                Picker("", selection: subtitleTextColorBinding) {
                    ForEach(subtitleTextColorOptions.map(\.name), id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .playerSettingsMenuStyle()
            }
            .id(PlayerSettingsSearchTarget.subtitleTextColor.anchorID)

            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: "Subtitle Stroke Color") {
                Picker("", selection: subtitleStrokeColorBinding) {
                    ForEach(subtitleStrokeColorOptions.map(\.name), id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .playerSettingsMenuStyle()
            }
            .id(PlayerSettingsSearchTarget.subtitleStrokeColor.anchorID)

            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: "Subtitle Stroke Width") {
                Picker("", selection: subtitleStrokeWidthBinding) {
                    Text("None").tag(0.0)
                    Text("Thin").tag(0.5)
                    Text("Normal").tag(1.0)
                    Text("Medium").tag(1.5)
                    Text("Thick").tag(2.0)
                }
                .playerSettingsMenuStyle()
            }
            .id(PlayerSettingsSearchTarget.subtitleStrokeWidth.anchorID)

            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: "Subtitle Font Size") {
                Picker("", selection: subtitleFontSizePresetBinding) {
                    ForEach(subtitleFontSizeOptions.map(\.name), id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .playerSettingsMenuStyle()
            }
            .id(PlayerSettingsSearchTarget.subtitleFontSize.anchorID)

            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: "Subtitle Vertical Position") {
                Picker("", selection: subtitleVerticalOffsetBinding) {
                    Text("Highest").tag(-24.0)
                    Text("Higher").tag(-16.0)
                    Text("Default").tag(-6.0)
                    Text("Lower").tag(6.0)
                    Text("Lowest").tag(18.0)
                }
                .playerSettingsMenuStyle()
            }
            .id(PlayerSettingsSearchTarget.subtitleVerticalPosition.anchorID)

            GlassDivider(leadingInset: 16)
            settingsToggleRow(
                title: "Caption Background",
                binding: subtitleClosedCaptionBackgroundBinding
            )
            .id(PlayerSettingsSearchTarget.captionBackground.anchorID)

            GlassDivider(leadingInset: 16)
            Button(action: resetPlayerSubtitleStyleDefaults) {
                GlassDetailRow(icon: "arrow.counterclockwise", iconColor: .orange, title: "Reset Subtitle Style") {
                    EmptyView()
                }
            }
            .playerSettingsRowButtonStyle()
            .id(PlayerSettingsSearchTarget.resetSubtitleStyle.anchorID)
        }
    }

    private var subtitleTextColorOptions: [(name: String, color: UIColor)] {
        [("White", .white), ("Yellow", .yellow), ("Cyan", .cyan), ("Green", .green), ("Magenta", .magenta)]
    }

    private var subtitleStrokeColorOptions: [(name: String, color: UIColor)] {
        [("Black", .black), ("Dark Gray", .darkGray), ("White", .white), ("None", .clear)]
    }

    private var subtitleTextColorBinding: Binding<String> {
        Binding(
            get: { subtitleTextColorName },
            set: { selectedName in
                subtitleTextColorName = selectedName
                if let selected = subtitleTextColorOptions.first(where: { $0.name == selectedName })?.color {
                    saveSubtitleColor(selected, forKey: "subtitles_foregroundColor")
                }
            }
        )
    }

    private var subtitleStrokeColorBinding: Binding<String> {
        Binding(
            get: { subtitleStrokeColorName },
            set: { selectedName in
                subtitleStrokeColorName = selectedName
                if let selected = subtitleStrokeColorOptions.first(where: { $0.name == selectedName })?.color {
                    saveSubtitleColor(selected, forKey: "subtitles_strokeColor")
                }
            }
        )
    }

    private var subtitleStrokeWidthBinding: Binding<Double> {
        Binding(
            get: { subtitleStrokeWidth },
            set: {
                let clamped = max(0, min($0, 2.0))
                subtitleStrokeWidth = clamped
                ProfileSettingsStore.active.set(clamped, forKey: "subtitles_strokeWidth")
            }
        )
    }

    private var subtitleFontSizeOptions: [(name: String, size: Double)] {
        [
            ("Very Small", 20.0),
            ("Small", 24.0),
            ("Medium", 30.0),
            ("Large", 34.0),
            ("Extra Large", 38.0),
            ("Huge", 42.0),
            ("Extra Huge", 46.0)
        ]
    }

    private var subtitleFontSizePresetBinding: Binding<String> {
        Binding(
            get: { subtitleFontSizePresetName },
            set: { selectedName in
                subtitleFontSizePresetName = selectedName
                if let selected = subtitleFontSizeOptions.first(where: { $0.name == selectedName }) {
                    ProfileSettingsStore.active.set(selected.size, forKey: "subtitles_fontSize")
                }
            }
        )
    }

    private var subtitleVerticalOffsetBinding: Binding<Double> {
        Binding(
            get: { subtitleVerticalOffset },
            set: { selectedValue in
                let clamped = max(-24, min(selectedValue, 24))
                subtitleVerticalOffset = clamped
                ProfileSettingsStore.active.set(clamped, forKey: "playerSubtitleOverlayBottomConstant")
            }
        )
    }

    private var subtitleClosedCaptionBackgroundBinding: Binding<Bool> {
        Binding(
            get: { subtitleClosedCaptionBackground },
            set: {
                subtitleClosedCaptionBackground = $0
                ProfileSettingsStore.active.set($0, forKey: "subtitles_closedCaptionBackground")
            }
        )
    }

    private static let subtitleColorCache: NSCache<NSData, UIColor> = {
        let cache = NSCache<NSData, UIColor>()
        cache.countLimit = 16
        return cache
    }()

    private func loadSubtitleColor(forKey key: String, defaultColor: UIColor) -> UIColor {
        guard let data = ProfileSettingsStore.active.data(forKey: key) else { return defaultColor }
        let cacheKey = data as NSData
        if let cached = Self.subtitleColorCache.object(forKey: cacheKey) {
            return cached
        }
        guard let color = try? PortableColorArchive.color(from: data) else {
            return defaultColor
        }
        Self.subtitleColorCache.setObject(color, forKey: cacheKey)
        return color
    }

    private func saveSubtitleColor(_ color: UIColor, forKey key: String) {
        if let data = try? PortableColorArchive.data(for: color, requiringSecureCoding: false) {
            ProfileSettingsStore.active.set(data, forKey: key)
            Self.subtitleColorCache.setObject(color, forKey: data as NSData)
        }
    }

    private func resetPlayerSubtitleStyleDefaults() {
        saveSubtitleColor(.white, forKey: "subtitles_foregroundColor")
        saveSubtitleColor(.black, forKey: "subtitles_strokeColor")
        ProfileSettingsStore.active.set(1.0, forKey: "subtitles_strokeWidth")
        ProfileSettingsStore.active.set(30.0, forKey: "subtitles_fontSize")
        ProfileSettingsStore.active.set(-6.0, forKey: "playerSubtitleOverlayBottomConstant")
        ProfileSettingsStore.active.set(false, forKey: "subtitles_closedCaptionBackground")
        refreshPlayerSubtitleStyleStateFromDefaults()
    }

    private func refreshPlayerSubtitleStyleStateFromDefaults() {
        let textColor = loadSubtitleColor(forKey: "subtitles_foregroundColor", defaultColor: .white)
        subtitleTextColorName = subtitleTextColorOptions.first(where: { $0.color.isEqual(textColor) })?.name ?? "White"

        let strokeColor = loadSubtitleColor(forKey: "subtitles_strokeColor", defaultColor: .black)
        subtitleStrokeColorName = subtitleStrokeColorOptions.first(where: { $0.color.isEqual(strokeColor) })?.name ?? "Black"

        if ProfileSettingsStore.active.object(forKey: "subtitles_strokeWidth") != nil {
            let savedStrokeWidth = ProfileSettingsStore.active.double(forKey: "subtitles_strokeWidth")
            subtitleStrokeWidth = max(0, min(savedStrokeWidth, 2.0))
        } else {
            subtitleStrokeWidth = 1.0
        }

        let savedFontSize = ProfileSettingsStore.active.double(forKey: "subtitles_fontSize")
        let resolvedFontSize = savedFontSize > 0 ? savedFontSize : 30.0
        if let exact = subtitleFontSizeOptions.first(where: { abs($0.size - resolvedFontSize) < 0.01 }) {
            subtitleFontSizePresetName = exact.name
        } else {
            let nearest = subtitleFontSizeOptions.min(by: { abs($0.size - resolvedFontSize) < abs($1.size - resolvedFontSize) })
            subtitleFontSizePresetName = nearest?.name ?? "Medium"
        }

        if ProfileSettingsStore.active.object(forKey: "playerSubtitleOverlayBottomConstant") != nil {
            let savedBottomConstant = ProfileSettingsStore.active.double(forKey: "playerSubtitleOverlayBottomConstant")
            subtitleVerticalOffset = max(-24, min(savedBottomConstant, 24))
        } else if ProfileSettingsStore.active.object(forKey: "vlcSubtitleOverlayBottomConstant") != nil {
            let legacyBottomConstant = ProfileSettingsStore.active.double(forKey: "vlcSubtitleOverlayBottomConstant")
            subtitleVerticalOffset = max(-24, min(legacyBottomConstant, 24))
        } else {
            subtitleVerticalOffset = -6.0
        }

        subtitleClosedCaptionBackground = ProfileSettingsStore.active.bool(forKey: "subtitles_closedCaptionBackground")
    }
    private func isExpanded(_ key: String) -> Bool {
        expandedGroups.contains(key)
    }

    private func disclosureHeader(_ title: String, icon: String, iconColor: Color, key: String) -> some View {
        PlayerSettingsDisclosureHeader(
            title: title,
            icon: icon,
            iconColor: iconColor,
            key: key,
            expandedGroups: $expandedGroups
        )
    }

    private func valueChevron(_ text: String) -> some View {
        PlayerSettingsValueChevron(text: text)
    }

    private func settingsToggleRow(title: String, detail: String = "", binding: Binding<Bool>) -> some View {
        GlassDetailRow(title: title) {
            Toggle("", isOn: binding)
                .labelsHidden()
                .accessibilityLabel(title)
                .tint(KitsuneVisualTheme.kitsune.accent)
        }
    }

}

#if os(tvOS)
private struct PlayerRemoteControlsGroup: View {
    @ObservedObject var store: PlayerSettingsStore
    @Binding var expandedGroups: Set<String>
    private let doubleTapSeekOptions: [Double] = [5, 10, 15, 20, 30, 45, 60]

    var body: some View {
        remoteControlsGroup
    }

    @ViewBuilder
    private var remoteControlsGroup: some View {
        disclosureHeader("Remote Controls", icon: "appletvremote.gen4.fill", iconColor: .green, key: "remote")
        if isExpanded("remote") {
            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: "Seek Amount") {
                Picker("", selection: $store.playerDoubleTapSeekSeconds) {
                    ForEach(TVPlayerSettingsOptions.preservingSelection(doubleTapSeekOptions, selected: store.playerDoubleTapSeekSeconds), id: \.self) { seconds in
                        Text("\(Int(seconds))s").tag(seconds)
                    }
                }
                .playerSettingsMenuStyle()
            }
            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: "Match Content") {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundColor(.green)
            }
        }
    }
    private func isExpanded(_ key: String) -> Bool {
        expandedGroups.contains(key)
    }

    private func disclosureHeader(_ title: String, icon: String, iconColor: Color, key: String) -> some View {
        PlayerSettingsDisclosureHeader(
            title: title,
            icon: icon,
            iconColor: iconColor,
            key: key,
            expandedGroups: $expandedGroups
        )
    }

    private func valueChevron(_ text: String) -> some View {
        PlayerSettingsValueChevron(text: text)
    }

    private func settingsToggleRow(title: String, detail: String = "", binding: Binding<Bool>) -> some View {
        GlassDetailRow(title: title) {
            Toggle("", isOn: binding)
                .labelsHidden()
                .accessibilityLabel(title)
                .tint(KitsuneVisualTheme.kitsune.accent)
        }
    }

}
#endif

private struct PlayerSkipSegmentsGroup: View {
    @ObservedObject var store: PlayerSettingsStore
    @Binding var expandedGroups: Set<String>

    var body: some View {
        skipSegmentsGroup
    }

    @ViewBuilder
    private var skipSegmentsGroup: some View {
        disclosureHeader("Skip Segments", icon: "forward.fill", iconColor: .pink, key: "skip")
            .id(PlayerSettingsSearchTarget.skipSegments.anchorID)
        if isExpanded("skip") {
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "AniSkip", binding: $store.aniSkipEnabled)
                .id(PlayerSettingsSearchTarget.aniSkip.anchorID)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "TheIntroDB", binding: $store.introDBEnabled)
                .id(PlayerSettingsSearchTarget.theIntroDB.anchorID)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "IntroDB", binding: $store.introDBAppEnabled)
                .id(PlayerSettingsSearchTarget.introDB.anchorID)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Auto Skip", binding: $store.aniSkipAutoSkip)
                .id(PlayerSettingsSearchTarget.autoSkip.anchorID)
#if !os(tvOS)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Skip 85s Fallback", binding: $store.skip85sEnabled)
                .id(PlayerSettingsSearchTarget.skip85sFallback.anchorID)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Always Show Skip 85s", binding: $store.skip85sAlwaysVisible)
                .id(PlayerSettingsSearchTarget.alwaysShowSkip85s.anchorID)
#endif
        }
    }
    private func isExpanded(_ key: String) -> Bool {
        expandedGroups.contains(key)
    }

    private func disclosureHeader(_ title: String, icon: String, iconColor: Color, key: String) -> some View {
        PlayerSettingsDisclosureHeader(
            title: title,
            icon: icon,
            iconColor: iconColor,
            key: key,
            expandedGroups: $expandedGroups
        )
    }

    private func valueChevron(_ text: String) -> some View {
        PlayerSettingsValueChevron(text: text)
    }

    private func settingsToggleRow(title: String, detail: String = "", binding: Binding<Bool>) -> some View {
        GlassDetailRow(title: title) {
            Toggle("", isOn: binding)
                .labelsHidden()
                .accessibilityLabel(title)
                .tint(KitsuneVisualTheme.kitsune.accent)
        }
    }

}

private struct PlayerNextEpisodeGroup: View {
    @ObservedObject var store: PlayerSettingsStore
    @Binding var expandedGroups: Set<String>

    var body: some View {
        nextEpisodeGroup
    }

    @ViewBuilder
    private var nextEpisodeGroup: some View {
        disclosureHeader("Next Episode", icon: "forward.end.fill", iconColor: .yellow, key: "nextEp")
            .id(PlayerSettingsSearchTarget.nextEpisode.anchorID)
        if isExpanded("nextEp") {
            GlassDivider(leadingInset: 16)
            settingsToggleRow(
                title: "Autoplay Next Episode",
                binding: $store.autoplayNextEpisodeEnabled
            )
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Show Next Episode Button", binding: $store.showNextEpisodeButton)
                .id(PlayerSettingsSearchTarget.showNextEpisodeButton.anchorID)

            if store.showNextEpisodeButton {
                #if !os(tvOS)
                GlassDivider(leadingInset: 16)
                settingsToggleRow(title: "Use Episode Poster", binding: $store.showNextEpisodePosterButton)
                    .id(PlayerSettingsSearchTarget.useEpisodePoster.anchorID)

                #if os(iOS) || os(macOS)
                GlassDivider(leadingInset: 16)
                settingsToggleRow(
                    title: "Skip Filler Episodes",
                    binding: $store.nextEpisodeSkipFillerEnabled
                )
                .id(PlayerSettingsSearchTarget.skipFillerEpisodes.anchorID)
                #endif
                #endif

                GlassDivider(leadingInset: 16)
                GlassDetailRow(title: "Appearance Threshold") {
                    HStack(spacing: 8) {
#if !os(tvOS)
                        Text("\(Int(store.nextEpisodeThreshold * 100))%")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.5))
#endif
#if os(tvOS)
                        Picker("Appearance Threshold", selection: $store.nextEpisodeThreshold) {
                            ForEach(TVPlayerSettingsOptions.nextEpisodeThresholds(including: store.nextEpisodeThreshold), id: \.self) { value in
                                Text("\(Int((value * 100).rounded()))%").tag(value)
                            }
                        }
                        .labelsHidden()
                        .playerSettingsMenuStyle()
#else
                        Stepper("", value: $store.nextEpisodeThreshold, in: 0.50...0.99, step: 0.05)
                            .labelsHidden()
#endif
                    }
                }
                .id(PlayerSettingsSearchTarget.appearanceThreshold.anchorID)
            }
        }
    }
    private func isExpanded(_ key: String) -> Bool {
        expandedGroups.contains(key)
    }

    private func disclosureHeader(_ title: String, icon: String, iconColor: Color, key: String) -> some View {
        PlayerSettingsDisclosureHeader(
            title: title,
            icon: icon,
            iconColor: iconColor,
            key: key,
            expandedGroups: $expandedGroups
        )
    }

    private func valueChevron(_ text: String) -> some View {
        PlayerSettingsValueChevron(text: text)
    }

    private func settingsToggleRow(title: String, detail: String = "", binding: Binding<Bool>) -> some View {
        GlassDetailRow(title: title) {
            Toggle("", isOn: binding)
                .labelsHidden()
                .accessibilityLabel(title)
#if os(tvOS)
                .accessibilityIdentifier(title == "Autoplay Next Episode" ? "tv.settings.player.autoplayNextEpisode" : "")
#endif
                .tint(KitsuneVisualTheme.kitsune.accent)
        }
    }

}

private struct MPVPlayerSettingsPage: View {
    @ObservedObject var store: PlayerSettingsStore
    let initialSearchTarget: PlayerSettingsSearchTarget?

    @State private var expandedGroups: Set<String> = []
    @State private var didFocusInitialSearchTarget = false
    private let doubleTapSeekOptions: [Double] = [5, 10, 15, 20, 30, 45, 60]
    #if !os(tvOS)
    private let mpvForegroundFPSOptions: [Int] = [30, 60]
    #endif

    private var accent: Color { KitsuneVisualTheme.kitsune.accent }

    var body: some View {
        mpvSettingsPage
    }

    private var mpvSettingsPage: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    LunaScrollingPageHeading("MPV Player")
                    if usesMPVSettings {
                        GlassSection {
                            VStack(spacing: 0) {
                                PlayerSubtitleDefaultsGroup(expandedGroups: $expandedGroups, usesMPVSettings: usesMPVSettings)
                                GlassDivider()
                                PlayerAutoAudioGroup(expandedGroups: $expandedGroups)
                                GlassDivider()
                                PlayerSubtitleAppearanceGroup(store: store, expandedGroups: $expandedGroups, usesMPVSettings: usesMPVSettings)
                                GlassDivider()
                                mpvRenderingGroup
                                GlassDivider()
                                #if os(tvOS)
                                PlayerRemoteControlsGroup(store: store, expandedGroups: $expandedGroups)
                                GlassDivider()
                                PlayerSkipSegmentsGroup(store: store, expandedGroups: $expandedGroups)
                                GlassDivider()
                                PlayerNextEpisodeGroup(store: store, expandedGroups: $expandedGroups)
                                #else
                                gesturesGroup
                                #endif
#if !os(tvOS)
                                GlassDivider()
                                openSubtitlesGroup
                                GlassDivider()
                                PlayerSkipSegmentsGroup(store: store, expandedGroups: $expandedGroups)
                                GlassDivider()
                                if canUseMetalMPVAdvancedSettings {
                                    experimentalMPVDisclosure
                                } else {
                                    HStack(spacing: 10) {
                                        Image(systemName: "lock.fill")
                                            .foregroundColor(.white.opacity(0.5))
                                        Text(mpvAdvancedRequirementMessage)
                                            .font(.caption)
                                            .foregroundColor(.white.opacity(0.5))
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                }
                                GlassDivider()
                                PlayerNextEpisodeGroup(store: store, expandedGroups: $expandedGroups)
#endif
                            }
                        }
                        .id(PlayerSettingsSearchTarget.mpvSettings.anchorID)
                        if PlatformCapabilities.current.intelMacCompatibility.isEnabled {
                        }
                    } else {
                        GlassSection {
                            HStack(spacing: 10) {
                                Image(systemName: "lock.fill")
                                    .foregroundColor(.white.opacity(0.5))
                                Text(mpvAdvancedRequirementMessage)
                                    .font(.subheadline)
                                    .foregroundColor(.white.opacity(0.5))
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                        }
                        .id(PlayerSettingsSearchTarget.mpvSettings.anchorID)
                        GlassSectionFooter(mpvLockedFooter)
                    }
                }
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
            .onAppear {
                focusInitialSearchTarget(using: scrollProxy)
            }
        }
        .lunaPageTitle("MPV Player")
        .lunaHideScrollIndicators()
        .background(SettingsGradientBackground().ignoresSafeArea())
        .lunaDarkToolbar()
    }


    @ViewBuilder
    private var mpvRenderingGroup: some View {
        disclosureHeader("MPV Rendering", icon: "display", iconColor: .cyan, key: "rendering")
        if isExpanded("rendering") {
            GlassDivider(leadingInset: 16)
            // Upscaling controls live here in MPV Rendering and
            // must NOT be gated on the MoltenVK/Metal backend:
            // the shipping OpenGL renderer implements them
            // (literal 4K FBO + ArtCNN/FSR), and gating them on
            // metalRenderingSettingsAvailable hid them entirely
            // (user 2027-01-02). Same persisted keys/bindings.
            #if !os(tvOS)
            if PlatformCapabilities.current.intelMacCompatibility.supportsEnhancedMPVRendering {
                GlassDetailRow(title: "Anime Upscaling") {
                    Picker("", selection: $store.mpvAnimeUpscalingMode) {
                        ForEach(MPVUpscalingMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .playerSettingsMenuStyle()
                }
                .id(PlayerSettingsSearchTarget.upscaling.anchorID)

                GlassDivider(leadingInset: 16)
                GlassDetailRow(title: "TV & Movies Upscaling") {
                    Picker("", selection: $store.mpvLiveUpscalingMode) {
                        ForEach(MPVUpscalingMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .playerSettingsMenuStyle()
                }

                GlassDivider(leadingInset: 16)
                settingsToggleRow(
                    title: "Additional Enhancement",
                    binding: $store.mpvAdditionalUpscalingEnabled
                )

                if MPVUserShaderLibrary.isAvailable {
                    GlassDivider(leadingInset: 16)
                    GlassDetailRow(title: "Enhanced Upscaling") {
                        Picker("", selection: $store.mpvNeuralUpscaler) {
                            ForEach(MPVUserShaderLibrary.pickerUpscalers(including: store.mpvNeuralUpscaler)) { upscaler in
                                Text(upscaler.displayName).tag(upscaler)
                            }
                        }
                        .playerSettingsMenuStyle()
                    }
                    .id(PlayerSettingsSearchTarget.neuralUpscaling.anchorID)
                }

                GlassDivider(leadingInset: 16)
            }
            #endif
            if metalRenderingSettingsAvailable {
                if PlatformCapabilities.current.intelMacCompatibility.supportsEnhancedMPVRendering {
                    #if !os(tvOS)
                    GlassDetailRow(title: "MoltenVK Quality") {
                        Picker("", selection: $store.mpvMetalQualityProfile) {
                            ForEach(MPVMetalQualityProfile.allCases) { profile in
                                Text(profile.displayName).tag(profile)
                            }
                        }
                        .playerSettingsMenuStyle()
                    }
                    .id(PlayerSettingsSearchTarget.moltenVKQuality.anchorID)

                    GlassDivider(leadingInset: 16)
                    #endif
                }

                #if os(tvOS)
                GlassDetailRow(title: "Upscaling Target") {
                    Picker("Upscaling Target", selection: $store.mpvUpscalingTargetTV) {
                        ForEach(MPVTVUpscalingTarget.allCases) { target in
                            Text(target.displayName).tag(target)
                        }
                    }
                    .labelsHidden()
                    .playerSettingsMenuStyle()
                }
                .id(PlayerSettingsSearchTarget.upscaling.anchorID)
                .accessibilityIdentifier("tv.settings.player.upscalingTarget")

                if MPVUserShaderLibrary.isAvailable {
                    GlassDivider(leadingInset: 16)
                    GlassDetailRow(title: "Enhanced Upscaling") {
                        Picker("Enhanced Upscaling", selection: $store.mpvNeuralUpscalerTV) {
                            ForEach(MPVUserShaderLibrary.pickerUpscalers(including: store.mpvNeuralUpscalerTV)) { upscaler in
                                Text(upscaler.displayName).tag(upscaler)
                            }
                        }
                        .labelsHidden()
                        .playerSettingsMenuStyle()
                    }
                    .id(PlayerSettingsSearchTarget.neuralUpscaling.anchorID)
                    .accessibilityIdentifier("tv.settings.player.upscaling")
                }
                #endif

                #if os(tvOS)
                GlassDivider(leadingInset: 16)
                #endif
            }

            // Performance Overlay and Dolby Vision must NOT be
            // gated on the MoltenVK/Metal backend, same as the
            // upscaling controls above: the overlay is read by
            // the OpenGL player (NormalPlayer /
            // PlayerViewController) and the Dolby Vision toggle
            // feeds PlaybackRequest's visionEnabled detection/
            // routing, so gating them on
            // metalRenderingSettingsAvailable hid both in the
            // shipping OpenGL build (user 2027-01-02). Same
            // persisted keys/bindings/anchors, no duplicates:
            // MoltenVK Quality and HDR Output stay Metal-gated.
            settingsToggleRow(
                title: "Performance Overlay",
                binding: $store.mpvPerformanceOverlayEnabled
            )
            .id(PlayerSettingsSearchTarget.performanceOverlay.anchorID)

            if metalRenderingSettingsAvailable,
               PlatformCapabilities.current.intelMacCompatibility.supportsEnhancedMPVRendering {
                GlassDivider(leadingInset: 16)
                GlassDetailRow(title: "HDR Output") {
                    Picker("", selection: $store.mpvHDRMode) {
                        ForEach(MPVHDRMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .playerSettingsMenuStyle()
                }
                .id(PlayerSettingsSearchTarget.hdrOutput.anchorID)
            }

            GlassDivider(leadingInset: 16)
            settingsToggleRow(
                title: "Dolby Vision",
                binding: $store.mpvDolbyVisionEnabled
            )
            .id(PlayerSettingsSearchTarget.dolbyVision.anchorID)

            GlassDivider(leadingInset: 16)

            settingsToggleRow(
                title: "Surround Sound",
                binding: $store.mpvSurroundSoundEnabled
            )
            .id(PlayerSettingsSearchTarget.surroundSound.anchorID)

            if PlatformCapabilities.current.intelMacCompatibility.supportsAtmosPassthrough {
                GlassDivider(leadingInset: 16)
                settingsToggleRow(
                    title: "Dolby Atmos",
                    binding: $store.mpvDolbyAtmosEnabled
                )
                .id(PlayerSettingsSearchTarget.dolbyAtmos.anchorID)

                GlassDivider(leadingInset: 16)
                settingsToggleRow(
                    title: "TrueHD Dolby Atmos",
                    binding: $store.mpvTrueHDAtmosEnabled
                )
                .id(PlayerSettingsSearchTarget.trueHDAtmos.anchorID)
            }

#if os(iOS)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(
                title: "Dolby Atmos",
                binding: $store.mpvDolbyAtmosEnabled
            )
            .id(PlayerSettingsSearchTarget.dolbyAtmos.anchorID)
            Text("E-AC-3 Atmos is requested on compatible AirPlay routes. TrueHD is decoded losslessly to multichannel PCM; TrueHD Atmos bitstream passthrough is not available on this iOS output path.")
                .font(.footnote)
                .foregroundColor(.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
#endif

            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: "Comfort Audio") {
                Picker("Comfort Audio", selection: $store.audioComfortMode) {
                    ForEach(AudioComfortMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .playerSettingsMenuStyle()
            }
            .id(PlayerSettingsSearchTarget.comfortAudio.anchorID)

            if store.audioComfortMode != .original {
                GlassDivider(leadingInset: 16)
                settingsToggleRow(
                    title: "Apply to All",
                    binding: Binding(
                        get: { store.audioComfortScopeCategories == Set(AudioComfortContentCategory.allCases) },
                        set: { isOn in store.audioComfortScopeCategories = isOn ? Set(AudioComfortContentCategory.allCases) : [] }
                    )
                )
                .id(PlayerSettingsSearchTarget.comfortAudioApplyToAll.anchorID)
                ForEach(AudioComfortContentCategory.allCases) { category in
                    let detail: String = {
                        switch category {
                        case .anime: return "Japanese/Asian animation."
                        case .westernAnimation: return "Cartoons and other non-anime animation."
                        case .liveAction: return "Films, series - everything that isn't animation."
                        }
                    }()
                    GlassDivider(leadingInset: 16)
                    settingsToggleRow(
                        title: category.displayName,
                        binding: Binding(
                            get: { store.audioComfortScopeCategories.contains(category) },
                            set: { isOn in
                                var set = store.audioComfortScopeCategories
                                if isOn { set.insert(category) } else { set.remove(category) }
                                store.audioComfortScopeCategories = set
                            }
                        )
                    )
                }
            }

            #if os(iOS)
            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: "Inline Frame Rate") {
                Picker("", selection: $store.mpvForegroundFPS) {
                    ForEach(mpvForegroundFPSOptions, id: \.self) { fps in
                        Text("\(fps) fps").tag(fps)
                    }
                }
                .playerSettingsMenuStyle()
            }
            .id(PlayerSettingsSearchTarget.inlineFrameRate.anchorID)
            #endif

            if PlatformCapabilities.current.supportsPictureInPicture,
               PlatformCapabilities.current.intelMacCompatibility.supportsMPVPictureInPicture {
                GlassDivider(leadingInset: 16)
                settingsToggleRow(
                    title: "Picture in Picture",
                    binding: $store.mpvPictureInPictureEnabled
                )
                .id(PlayerSettingsSearchTarget.pictureInPicture.anchorID)
            }
            #if os(iOS)
            if store.mpvPictureInPictureEnabled {
                GlassDivider(leadingInset: 16)
                settingsToggleRow(
                    title: "PiP When Leaving App",
                    binding: $store.mpvAppExitPictureInPictureEnabled
                )
                .id(PlayerSettingsSearchTarget.pipWhenLeavingApp.anchorID)
            }
            #endif
        }
    }

    @ViewBuilder
    private var gesturesGroup: some View {
        disclosureHeader(PlatformCapabilities.current.platform == .macOS ? "Keyboard and Pointer" : "Playback Gestures", icon: PlatformCapabilities.current.platform == .macOS ? "keyboard" : "hand.draw", iconColor: .green, key: "gestures")
            .id(PlayerSettingsSearchTarget.playbackGestures.anchorID)
        if isExpanded("gestures") {
#if os(macOS)
#else
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Brightness Gesture", binding: $store.playerBrightnessGestureEnabled)
                .id(PlayerSettingsSearchTarget.brightnessGesture.anchorID)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Volume Gesture", binding: $store.playerVolumeGestureEnabled)
                .id(PlayerSettingsSearchTarget.volumeGesture.anchorID)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Two-Finger Play/Pause", binding: $store.playerTwoFingerTapPlayPauseEnabled)
                .id(PlayerSettingsSearchTarget.twoFingerPlayPause.anchorID)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Center-Tap Play/Pause", binding: $store.playerCenterTapPlayPauseEnabled)
                .id(PlayerSettingsSearchTarget.centerTapPlayPause.anchorID)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Double-Tap Seek", binding: $store.playerDoubleTapSeekEnabled)
                .id(PlayerSettingsSearchTarget.doubleTapSeek.anchorID)
#endif
            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: "Seek Amount") {
#if os(tvOS)
                Picker("", selection: $store.playerDoubleTapSeekSeconds) {
                    ForEach(TVPlayerSettingsOptions.preservingSelection(doubleTapSeekOptions, selected: store.playerDoubleTapSeekSeconds), id: \.self) { seconds in
                        Text("\(Int(seconds))s").tag(seconds)
                    }
                }
                .playerSettingsMenuStyle()
#else
                Stepper("", value: $store.playerDoubleTapSeekSeconds, in: 5...60, step: 5)
                    .labelsHidden()
#endif
            }
            .id(PlayerSettingsSearchTarget.seekAmount.anchorID)
        }
    }

    @ViewBuilder
    private var openSubtitlesGroup: some View {
        disclosureHeader("OpenSubtitles", icon: "globe", iconColor: .indigo, key: "openSubs")
        if isExpanded("openSubs") {
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "OpenSubtitles", binding: $store.playerOpenSubtitlesEnabled)
                .id(PlayerSettingsSearchTarget.openSubtitles.anchorID)

            if store.playerOpenSubtitlesEnabled {
                GlassDivider(leadingInset: 16)
                settingsToggleRow(title: "Use as Auto Fallback", binding: $store.playerOpenSubtitlesAutoFallbackEnabled)
                    .id(PlayerSettingsSearchTarget.openSubtitlesAutoFallback.anchorID)
            }
        }
    }

    #if !os(tvOS)
    @ViewBuilder
    private var experimentalMPVDisclosure: some View {
        disclosureHeader("MPV Advanced", icon: "sparkles", iconColor: .purple, key: "experimental")
        if isExpanded("experimental") {
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Stream Warmup Cache", binding: $store.experimentalMPVPreloadEnabled)
                .id(PlayerSettingsSearchTarget.streamWarmupCache.anchorID)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Next Episode Staging", binding: $store.experimentalMPVSmoothTransitionEnabled)
                .id(PlayerSettingsSearchTarget.nextEpisodeStaging.anchorID)
#if os(iOS)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Allow Cellular Warmup", binding: $store.experimentalMPVPreloadCellularEnabled)
                .id(PlayerSettingsSearchTarget.allowCellularWarmup.anchorID)
#endif
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Auto-Clear Warmup Cache", binding: $store.experimentalMPVPreloadAutoClearEnabled)
                .id(PlayerSettingsSearchTarget.autoClearWarmupCache.anchorID)
            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: PlayerInputSettingsDescription.warmupCacheTitle) {
                Stepper("", value: $store.experimentalMPVPreloadWifiLimitMB, in: ExperimentalFeatureState.mpvPreloadWifiLimitRange, step: 32)
                    .labelsHidden()
            }
            .id(PlayerSettingsSearchTarget.wifiCacheLimit.anchorID)
#if os(iOS)
            GlassDivider(leadingInset: 16)
            GlassDetailRow(title: "Cellular Cache Limit") {
                Stepper("", value: $store.experimentalMPVPreloadCellularLimitMB, in: ExperimentalFeatureState.mpvPreloadCellularLimitRange, step: 8)
                    .labelsHidden()
            }
            .id(PlayerSettingsSearchTarget.cellularCacheLimit.anchorID)
#endif
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Show Remaining Time", binding: $store.experimentalMPVShowRemainingTime)
                .id(PlayerSettingsSearchTarget.showRemainingTime.anchorID)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Precise Progress Adjustment", binding: $store.experimentalMPVPreciseProgress)
                .id(PlayerSettingsSearchTarget.preciseProgressAdjustment.anchorID)
            GlassDivider(leadingInset: 16)
            settingsToggleRow(title: "Ignore Special Subtitle Styles", binding: $store.experimentalMPVIgnoreSpecialSubtitleStyles)
                .id(PlayerSettingsSearchTarget.ignoreSpecialSubtitleStyles.anchorID)
        }
    }
    #endif

    private var metalRenderingSettingsAvailable: Bool {
        #if os(tvOS)
        true
        #else
        MPVRenderBackendSupport.metalIsFullySupported
        #endif
    }

    private var canUseMetalMPVAdvancedSettings: Bool {
#if os(tvOS)
        store.playbackEngine != .avPlayer
#else
        let usesMPV = PlaybackLaunchPlan.make(selection: store.playbackEngine, deviceFamily: .current).primary == .mpv
#if os(macOS)
        return usesMPV && UserDefaults.standard.string(forKey: MacExternalPlayerRegistry.selectedBundleIdentifierKey).map(\.isEmpty) != false
#else
        return usesMPV && store.externalPlayer == .none
#endif
#endif
    }

    private var usesMPVSettings: Bool {
        #if os(tvOS)
        store.playbackEngine != .avPlayer
        #else
        PlaybackLaunchPlan.make(
            selection: store.playbackEngine,
            deviceFamily: .current
        ).primary == .mpv
        #endif
    }

    private var playerSettingsFooter: String {
        #if os(tvOS)
        "Apple TV playback, subtitle, remote, and display settings."
        #else
        "In-app playback, subtitle, and gesture settings."
        #endif
    }

    private var pictureInPictureSettingsDescription: String {
        #if os(tvOS)
        "Show the Picture in Picture button when supported."
        #else
        "Show Picture in Picture controls when the current stream supports them."
        #endif
    }

    private var surroundSoundSettingsDescription: String {
        if PlatformCapabilities.current.intelMacCompatibility.isEnabled {
            return "Use decoded surround sound on supported routes. Off requests stereo. Applies on next playback."
        }
        return "Enable Spatial Audio on compatible AirPods and surround sound on supported routes. Off requests stereo and disables Dolby Atmos. Applies on next playback."
    }

    private var mpvLockedFooter: String {
        #if os(tvOS)
        "Choose MPV to use MPV features."
        #else
        "Use MPV, Default external playback, and MoltenVK to unlock advanced features."
        #endif
    }

    private var mpvAdvancedRequirementMessage: String {
        #if os(tvOS)
        if store.playbackEngine == .avPlayer {
            return "Choose MPV to use advanced features."
        }
        return "Advanced features use the MoltenVK renderer."
        #else
        if PlaybackLaunchPlan.make(
            selection: store.playbackEngine,
            deviceFamily: .current
        ).primary != .mpv {
            return "Set MPV as the in-app player to use advanced features."
        }
#if os(macOS)
        if UserDefaults.standard.string(forKey: MacExternalPlayerRegistry.selectedBundleIdentifierKey).map(\.isEmpty) == false {
            return "Set external playback to Pandora to use advanced features."
        }
#else
        if store.externalPlayer != .none {
            return "Set external playback to Default to use advanced features."
        }
#endif
        if !MPVRenderBackendSupport.metalIsFullySupported {
            return "This build needs the MoltenVK renderer for advanced features."
        }
        return "Advanced features use the MoltenVK renderer."
        #endif
    }

    private var mpvQualityDescription: String {
        switch store.mpvMetalQualityProfile {
        case .auto:
            return "Balances picture quality and heat automatically. Recommended."
        case .balanced:
            return "Uses less heat with little loss in quality."
        case .lowHeat:
            return "Uses the least power, but video may look softer."
        case .sharp:
            return "Prioritizes picture quality and uses more power."
        }
    }

    private var mpvUpscalingDescription: String {
        switch store.mpvUpscalingMode {
        case .off:
            return "No enhancement. Uses the least power."
        case .upscaleTo1080:
            return "Enhances video below 1080p while saving power on HD."
        case .upscaleTo4K:
            return "Enhances video below 4K. Uses more power."
        case .oneLevelAlways:
            return "Enhances every video by one resolution step."
        case .auto:
            return "Sharpest picture. Uses the most power."
        }
    }

    private var mpvNeuralUpscalerDescription: String {
        Self.neuralUpscalerSummary(store.mpvNeuralUpscaler)
    }

    private var mpvNeuralUpscalerTVDescription: String {
        Self.neuralUpscalerSummary(store.mpvNeuralUpscalerTV)
    }

    private static func neuralUpscalerSummary(_ upscaler: MPVNeuralUpscaler) -> String {
        switch upscaler {
        case .off:
            return "No extra shader. Uses the least power."
        case .automatic:
            return "ArtCNN on animation, FSR 1 on live action."
        case .anime:
            return "Neural network rebuild. Best on animation, uses the most power."
        case .animeLowBitrate:
            return "Neural rebuild tuned for blocky, low-bitrate animation."
        case .general:
            return "Edge-adaptive scaling and sharpening. Best on live action."
        }
    }

    private var mpvHDRDescription: String {
        switch store.mpvHDRMode {
        case .auto:
            return "Uses HDR on compatible displays and SDR everywhere else. Dolby Vision dynamic metadata depends on the MPV renderer, video profile, and display; otherwise MPV may render the HDR base layer."
        case .hdr:
            return "Forces HDR and may look wrong on non-HDR displays."
        case .sdr:
            return "Converts HDR to SDR for a consistent picture."
        }
    }

    private var comfortAudioDescription: String {
        switch store.audioComfortMode {
        case .original:
            return "Plays the original audio mix."
        case .comfort:
            return "Keeps dialogue and loud moments closer in volume."
        case .dialogue:
            return "Makes voices clearer."
        case .night:
            return "Reduces sudden loud sounds for late-night viewing."
        }
    }

    private func focusInitialSearchTarget(using scrollProxy: ScrollViewProxy) {
        guard !didFocusInitialSearchTarget, let initialSearchTarget else { return }
        didFocusInitialSearchTarget = true

        if let expandedGroup = initialSearchTarget.expandedGroup {
            expandedGroups.insert(expandedGroup)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.easeInOut(duration: 0.28)) {
                scrollProxy.scrollTo(initialSearchTarget.anchorID, anchor: .center)
            }
        }
    }
    private func isExpanded(_ key: String) -> Bool {
        expandedGroups.contains(key)
    }

    private func disclosureHeader(_ title: String, icon: String, iconColor: Color, key: String) -> some View {
        PlayerSettingsDisclosureHeader(
            title: title,
            icon: icon,
            iconColor: iconColor,
            key: key,
            expandedGroups: $expandedGroups
        )
    }

    private func valueChevron(_ text: String) -> some View {
        PlayerSettingsValueChevron(text: text)
    }

    private func settingsToggleRow(title: String, detail: String = "", binding: Binding<Bool>) -> some View {
        GlassDetailRow(title: title) {
            Toggle("", isOn: binding)
                .labelsHidden()
                .accessibilityLabel(title)
                .tint(KitsuneVisualTheme.kitsune.accent)
        }
    }

}

private extension View {
    @ViewBuilder
    func playerSettingsMenuStyle() -> some View {
#if os(tvOS)
        self
            .pickerStyle(.menu)
            .buttonStyle(TVPlayerSettingsMenuButtonStyle())
#else
        self
            .pickerStyle(.menu)
            .tint(.white.opacity(0.7))
#endif
    }

    @ViewBuilder
    func playerSettingsRowButtonStyle() -> some View {
#if os(tvOS)
        self.buttonStyle(TVGlassRowButtonStyle())
#else
        self.buttonStyle(.plain)
#endif
    }
}

#if os(tvOS)
private struct TVPlayerSettingsMenuButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(
                LunaLiquidGlassSurface(
                    shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                    tint: Color.white.opacity(isFocused ? 0.20 : 0.08),
                    realGlass: true
                )
            )
            .scaleEffect(isFocused ? 1.02 : 1)
    }
}

private enum TVPlayerSettingsOptions {
    static func preservingSelection(_ presets: [Double], selected: Double) -> [Double] {
        guard selected.isFinite else { return presets }
        return (presets.filter { abs($0 - selected) > 0.000_001 } + [selected]).sorted()
    }

    static func nextEpisodeThresholds(including selected: Double) -> [Double] {
        preservingSelection(
            stride(from: 50, through: 95, by: 5).map { Double($0) / 100 } + [0.99],
            selected: selected
        )
    }
}
#endif

private enum PlayerInputSettingsDescription {
    static var warmupCacheTitle: String {
#if os(macOS)
        "Warmup Cache Limit"
#else
        "Wi-Fi Cache Limit"
#endif
    }

    static func seekAmount(seconds: Double) -> String {
#if os(macOS)
        "Seek \(Int(seconds)) seconds with arrow keys, skip buttons, and Picture in Picture."
#else
        "Seek \(Int(seconds)) seconds with skip buttons, PiP, and double-tap when enabled."
#endif
    }
}
