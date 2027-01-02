import Foundation
#if os(iOS)
import GoogleCast
import UIKit
import Network
import Darwin
#endif


#if os(iOS)
enum CastMediaPolicy {
    static let defaultReceiverApplicationID = kGCKDefaultMediaReceiverApplicationID

    // Build.xcconfig supplies the registered receiver ID; CC1AD845 is the safe default.
    static var receiverApplicationID: String {
        guard let configured = Bundle.main.object(forInfoDictionaryKey: "LunaCastReceiverApplicationID") as? String else {
            return defaultReceiverApplicationID
        }
        let identifier = configured.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let isValid = identifier.count == 8 && identifier.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "0123456789ABCDEF").contains($0)
        }
        return isValid ? identifier : defaultReceiverApplicationID
    }

    static var usesCustomReceiver: Bool {
        receiverApplicationID != defaultReceiverApplicationID
    }

    static func validCandidates(streamURL: String?, initialURL: URL?) -> [URL] {
        var result: [URL] = []
        if let raw = streamURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let url = URL(string: raw),
           isUsableSourceURL(url) {
            result.append(url)
        }
        if let initialURL, isUsableSourceURL(initialURL),
           !result.contains(where: { $0.absoluteString == initialURL.absoluteString }) {
            result.append(initialURL)
        }
        return result
    }

    private static func isUsableSourceURL(_ url: URL) -> Bool {
        if url.isFileURL { return true }
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            return false
        }
        return true
    }

    static func contentType(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "m3u8":
            return "application/x-mpegURL"
        case "mpd":
            return "application/dash+xml"
        case "mp4", "m4v":
            return "video/mp4"
        case "webm":
            return "video/webm"
        case "ts":
            return "video/mp2t"
        default:
            return nil
        }
    }

    static func rejectionReason(for url: URL, headers: [String: String]) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else {
            return "This stream does not have a TV-accessible HTTP or HTTPS address."
        }
        guard contentType(for: url) != nil else {
            return "This TV does not support this stream format. Cast supports HLS, DASH, MP4, and WebM; MKV requires a compatible receiver or transcoding."
        }
        let receiverSafeHeaders: Set<String> = ["user-agent", "accept", "accept-encoding"]
        if !usesCustomReceiver && headers.keys.contains(where: { !receiverSafeHeaders.contains($0.lowercased()) }) {
            return "This source requires custom request headers. Configure Pandora's registered Web Receiver to cast it to Chromecast."
        }
        let host = (url.host ?? "").lowercased()
        if host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" || host == "::1" || host == "[::1]" {
            return "This stream is hosted on this iPhone or iPad and cannot be reached by a TV."
        }
        return nil
    }

    static func mediaInformation(url: URL, title: String, headers: [String: String]) -> GCKMediaInformation? {
        guard rejectionReason(for: url, headers: headers) == nil,
              let contentType = contentType(for: url) else { return nil }

        let metadata = GCKMediaMetadata()
        let cleanedTitle = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(180))
        metadata.setString(cleanedTitle.isEmpty ? "Pandora" : cleanedTitle, forKey: kGCKMetadataKeyTitle)

        let builder = GCKMediaInformationBuilder(contentURL: url)
        builder.contentType = contentType
        builder.streamType = .buffered
        builder.metadata = metadata
        if usesCustomReceiver, !headers.isEmpty {
            builder.customData = ["eclipse": ["headers": headers]]
        }
        return builder.build()
    }
}

@MainActor
final class LunaCastCoordinator: NSObject, @preconcurrency GCKSessionManagerListener, @preconcurrency GCKRequestDelegate {
    static let shared = LunaCastCoordinator()
    static let didLoadMediaNotification = Notification.Name("LunaCastDidLoadMedia")
    static let didEndSessionNotification = Notification.Name("LunaCastDidEndSession")
    static let didFailMediaNotification = Notification.Name("LunaCastDidFailMedia")

    private var isConfigured = false
    private var pendingMediaInformation: GCKMediaInformation?
    private var activeLoadRequest: GCKRequest?

    func configure() {
        guard !isConfigured else { return }
        let criteria = GCKDiscoveryCriteria(applicationID: CastMediaPolicy.receiverApplicationID)
        let options = GCKCastOptions(discoveryCriteria: criteria)
        GCKCastContext.setSharedInstanceWith(options)
        let context = GCKCastContext.sharedInstance()
        context.useDefaultExpandedMediaControls = true
        context.sessionManager.add(self)
        isConfigured = true
    }

    func prepareForCasting(url: URL, title: String, headers: [String: String]) -> String? {
        if let reason = CastMediaPolicy.rejectionReason(for: url, headers: headers) {
            pendingMediaInformation = nil
            return reason
        }
        guard let mediaInformation = CastMediaPolicy.mediaInformation(url: url, title: title, headers: headers) else {
            pendingMediaInformation = nil
            return "Pandora could not prepare this stream for casting."
        }
        pendingMediaInformation = mediaInformation
        if GCKCastContext.sharedInstance().sessionManager.currentSession != nil {
            loadPendingMediaIfConnected()
        }
        return nil
    }

    private func loadPendingMediaIfConnected() {
        guard let mediaInformation = pendingMediaInformation,
              let remoteClient = GCKCastContext.sharedInstance().sessionManager.currentSession?.remoteMediaClient else {
            return
        }
        pendingMediaInformation = nil
        let request = remoteClient.loadMedia(mediaInformation)
        activeLoadRequest = request
        request.delegate = self
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didStart session: GCKSession) {
        loadPendingMediaIfConnected()
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didResumeSession session: GCKSession) {
        loadPendingMediaIfConnected()
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didEnd session: GCKSession, withError error: Error?) {
        pendingMediaInformation = nil
        activeLoadRequest = nil
        LocalFileLANServer.shared.stop()
        NotificationCenter.default.post(name: Self.didEndSessionNotification, object: nil)
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didFailToStartSessionWithError error: Error?) {
        pendingMediaInformation = nil
        LocalFileLANServer.shared.stop()
        NotificationCenter.default.post(
            name: Self.didFailMediaNotification,
            object: error?.localizedDescription ?? "Could not connect to the TV."
        )
    }

    func sessionManager(_ sessionManager: GCKSessionManager, didFailToResumeSession session: GCKSession, withError error: Error?) {
        pendingMediaInformation = nil
        LocalFileLANServer.shared.stop()
        NotificationCenter.default.post(
            name: Self.didFailMediaNotification,
            object: error?.localizedDescription ?? "Could not reconnect to the TV."
        )
    }

    func requestDidComplete(_ request: GCKRequest) {
        guard activeLoadRequest === request else { return }
        activeLoadRequest = nil
        NotificationCenter.default.post(name: Self.didLoadMediaNotification, object: nil)
        GCKCastContext.sharedInstance().presentDefaultExpandedMediaControls()
    }

    func request(_ request: GCKRequest, didFailWithError error: GCKError) {
        guard activeLoadRequest === request else { return }
        activeLoadRequest = nil
        LocalFileLANServer.shared.stop()
        NotificationCenter.default.post(name: Self.didFailMediaNotification, object: error.localizedDescription)
    }
}
#endif

enum PlaybackEngine: String, CaseIterable, Codable, Identifiable {
    case automatic
    case mpv
    case avPlayer

    static let defaultsKey = "playbackEngine"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .mpv: return "MPV"
        case .avPlayer: return "AVPlayer"
        }
    }

    var settingsDescription: String {
        switch self {
        case .automatic:
#if os(macOS)
            return "Use AVPlayer first and retry the same stream with MPV if AVPlayer cannot start playback."
#elseif os(tvOS)
            return "Use MPV by default. Dolby Vision and Dolby Atmos stay in the MPV playback pipeline; no automatic AVPlayer switch."
#else
            return "Use MPV by default on iPhone and iPad. Dolby Vision and Dolby Atmos stay in the MPV playback pipeline; no automatic AVPlayer switch."
#endif
        case .mpv:
            return "Always use the MoltenVK MPV renderer."
        case .avPlayer:
            return "Always use Apple's system player."
        }
    }

    static var selected: PlaybackEngine {
        get { selected() }
        set { setSelected(newValue) }
    }

    static func selected(defaults: UserDefaults = ProfileSettingsStore.active) -> PlaybackEngine {
        let persistedEngine = defaults.string(forKey: defaultsKey)
        let resolved = selected(
            persistedEngine: persistedEngine,
            legacyInAppPlayer: defaults.object(forKey: "inAppPlayer") as? String,
            deviceFamily: .current
        )

        if persistedEngine != nil, persistedEngine != resolved.rawValue {
            defaults.set(resolved.rawValue, forKey: defaultsKey)
        }
        return resolved
    }

    static func setSelected(
        _ engine: PlaybackEngine,
        defaults: UserDefaults = ProfileSettingsStore.active
    ) {
        let resolved = supportedSelection(engine, deviceFamily: .current)
        defaults.set(resolved.rawValue, forKey: defaultsKey)
    }

    static func availableSelections(
        deviceFamily: PlaybackDeviceFamily
    ) -> [PlaybackEngine] {
        deviceFamily == .phone || deviceFamily == .television ? [.mpv, .avPlayer] : allCases
    }

    static func supportedSelection(
        _ selection: PlaybackEngine,
        deviceFamily: PlaybackDeviceFamily
    ) -> PlaybackEngine {
        if deviceFamily == .phone || deviceFamily == .television, selection == .automatic {
            return .mpv
        }
        return selection
    }

    static func defaultSelection(
        deviceFamily: PlaybackDeviceFamily
    ) -> PlaybackEngine {
        .mpv
    }

    static func selected(
        persistedEngine: String?,
        legacyInAppPlayer: String?,
        deviceFamily: PlaybackDeviceFamily
    ) -> PlaybackEngine {
        if let persistedEngine,
           let engine = PlaybackEngine(rawValue: persistedEngine) {
            return supportedSelection(engine, deviceFamily: deviceFamily)
        }
        guard let legacy = legacyInAppPlayer?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !legacy.isEmpty else {
            return defaultSelection(deviceFamily: deviceFamily)
        }
        let selection: PlaybackEngine
        switch legacy {
        case "mpv", "vlc":
            selection = .mpv
        case "normal", "avplayer", "av player":
            selection = .avPlayer
        case "automatic", "auto":
            selection = .automatic
        default:
            selection = defaultSelection(deviceFamily: deviceFamily)
        }
        return supportedSelection(selection, deviceFamily: deviceFamily)
    }
}

enum TypedPluginPlaybackEnginePolicy {
    static func effectiveEngine(
        requested: PlaybackEngine,
        sourceKind: PlaybackSourceKind?
    ) -> PlaybackEngine {
        switch sourceKind {
        case .skyStream:
            return .mpv
        default:
            return requested
        }
    }
}

enum PlaybackDeviceFamily: Equatable {
    case phone
    case pad
    case television
    case mac
    case other

    static var current: PlaybackDeviceFamily {
#if os(macOS)
        return .mac
#elseif os(tvOS)
        return .television
#elseif os(iOS)
        switch UIDevice.current.userInterfaceIdiom {
        case .phone: return .phone
        case .pad: return .pad

        default: return .phone
        }
#else
        return .other
#endif
    }
}

struct PlaybackLaunchPlan: Equatable {
    let primary: PlaybackEngine
    let preStartFallback: PlaybackEngine?

    static func make(
        selection: PlaybackEngine,
        deviceFamily: PlaybackDeviceFamily
    ) -> PlaybackLaunchPlan {
        switch PlaybackEngine.supportedSelection(selection, deviceFamily: deviceFamily) {
        case .mpv:
            return PlaybackLaunchPlan(primary: .mpv, preStartFallback: nil)
        case .avPlayer:
            return PlaybackLaunchPlan(primary: .avPlayer, preStartFallback: nil)
        case .automatic:
            // On Apple mobile devices, keep the same MPV renderer for
            // HDR/Dolby playback instead of silently routing iPad streams
            // through AVPlayer. Desktop keeps its existing AVPlayer-first
            // behavior; explicit AVPlayer selection remains available.
            if deviceFamily == .mac || deviceFamily == .other {
                return PlaybackLaunchPlan(primary: .avPlayer, preStartFallback: .mpv)
            }
            return PlaybackLaunchPlan(primary: .mpv, preStartFallback: nil)
        }
    }
}

/// One classifier for every playback startup failure in both
/// engines (user: "sometimes playback fails", 2027-01-02).
/// Previously only gateway errors retried; timeouts, resets,
/// TLS, demuxer and codec failures dead-ended on first failure
/// even when other streams existed, and bare-digit substring
/// matching misclassified messages. Recoverable classes now
/// retry the same stream (bounded, with backoff) in both
/// engines including Auto Mode, then fall through to the
/// alternate engine where that can help, then to the next
/// stream/source, and only then to the Playback Failed card.
enum PlaybackFailureClass: String {
    case gateway
    case httpServer
    case httpClient
    case timeout
    case connection
    case tls
    case demuxer
    case noTrack
    case codec
    case offline
    case unknown
}

struct PlaybackFailureClassification {
    let failureClass: PlaybackFailureClass
    let httpStatus: Int?
    /// Bounded same-stream silent retries before fallthrough.
    let retrySameStreamMax: Int
    /// Whether the other engine could plausibly succeed on
    /// the same URL after retries are exhausted.
    let tryAlternateEngine: Bool

    var diagnosticToken: String {
        "class=\(failureClass.rawValue) http=\(httpStatus.map(String.init) ?? "none") retryMax=\(retrySameStreamMax) alternate=\(tryAlternateEngine)"
    }
}

enum PlaybackFailureClassifier {

    static func classify(message: String) -> PlaybackFailureClassification {
        let lower = message.lowercased()

        if lower.contains("no internet")
            || lower.contains("not connected to the internet")
            || lower.contains("internet connection appears to be offline")
            || lower.contains("network is unreachable") && lower.contains("offline") {
            return .init(failureClass: .offline, httpStatus: nil,
                         retrySameStreamMax: 2, tryAlternateEngine: false)
        }

        if let status = httpStatus(in: lower) {
            switch status {
            case 408, 425, 429, 502, 503, 504:
                return .init(failureClass: .gateway, httpStatus: status,
                             retrySameStreamMax: 2, tryAlternateEngine: false)
            case 500, 501, 505, 507, 508, 511:
                return .init(failureClass: .httpServer, httpStatus: status,
                             retrySameStreamMax: 1, tryAlternateEngine: false)
            case 400...499:
                // Dead/expired/forbidden URL: retrying the same
                // URL or engine cannot help; next stream can.
                return .init(failureClass: .httpClient, httpStatus: status,
                             retrySameStreamMax: 0, tryAlternateEngine: false)
            default:
                return .init(failureClass: .httpServer, httpStatus: status,
                             retrySameStreamMax: 1, tryAlternateEngine: false)
            }
        }
        if lower.contains("bad gateway") || lower.contains("gateway timeout")
            || lower.contains("service unavailable") || lower.contains("too many requests") {
            return .init(failureClass: .gateway, httpStatus: nil,
                         retrySameStreamMax: 2, tryAlternateEngine: false)
        }
        if lower.contains("unauthorized") || lower.contains("forbidden")
            || lower.contains("signed url expired") || lower.contains("not found") {
            return .init(failureClass: .httpClient, httpStatus: nil,
                         retrySameStreamMax: 0, tryAlternateEngine: false)
        }
        if lower.contains("tls") || lower.contains("ssl")
            || lower.contains("certificate") || lower.contains("secure connection") {
            return .init(failureClass: .tls, httpStatus: nil,
                         retrySameStreamMax: 1, tryAlternateEngine: true)
        }
        if lower.contains("no video") || lower.contains("no audio")
            || lower.contains("no streams selected") || lower.contains("no track") {
            return .init(failureClass: .noTrack, httpStatus: nil,
                         retrySameStreamMax: 0, tryAlternateEngine: true)
        }
        if lower.contains("codec") || lower.contains("decoder")
            || lower.contains("unsupported") && lower.contains("format") {
            return .init(failureClass: .codec, httpStatus: nil,
                         retrySameStreamMax: 0, tryAlternateEngine: true)
        }
        if lower.contains("timed out") || lower.contains("timeout")
            || lower.contains("taking too long") || lower.contains("stayed idle")
            || lower.contains("remained idle") || lower.contains("stalled") {
            return .init(failureClass: .timeout, httpStatus: nil,
                         retrySameStreamMax: 2, tryAlternateEngine: true)
        }
        if lower.contains("connection reset") || lower.contains("connection was lost")
            || lower.contains("network connection was lost")
            || lower.contains("connection refused") || lower.contains("cannot connect")
            || lower.contains("could not connect") || lower.contains("unreachable")
            || lower.contains("dns") || lower.contains("hostname")
            || lower.contains("i/o error") || lower.contains("connection") {
            return .init(failureClass: .connection, httpStatus: nil,
                         retrySameStreamMax: 2, tryAlternateEngine: false)
        }
        if lower.contains("recognize file") || lower.contains("invalid data")
            || lower.contains("moov atom") || lower.contains("demux")
            || lower.contains("failed to open") || lower.contains("error opening")
            || lower.contains("loading failed") || lower.contains("cannot open")
            || lower.contains("ended before playback") {
            return .init(failureClass: .demuxer, httpStatus: nil,
                         retrySameStreamMax: 1, tryAlternateEngine: true)
        }
        // Unknown failures still get one silent retry and the
        // alternate engine: never dead-end on first failure
        // when recovery or other streams exist.
        return .init(failureClass: .unknown, httpStatus: nil,
                     retrySameStreamMax: 1, tryAlternateEngine: true)
    }

    /// Parses "HTTP error 502", "Stream returned HTTP 403",
    /// "status code: 404" forms. Bare digits elsewhere in the
    /// message (ports, byte counts) do not match.
    static func httpStatus(in lowercasedMessage: String) -> Int? {
        guard let expression = try? NSRegularExpression(
            pattern: #"(?:http(?:\s+error)?|status(?:\s+code)?)\s*[:=]?\s*([1-5]\d{2})\b"#
        ), let match = expression.firstMatch(
            in: lowercasedMessage,
            range: NSRange(lowercasedMessage.startIndex..<lowercasedMessage.endIndex,
                           in: lowercasedMessage)
        ), match.numberOfRanges > 1,
           let range = Range(match.range(at: 1), in: lowercasedMessage) else {
            return nil
        }
        return Int(lowercasedMessage[range])
    }
}

enum PlaybackEngineRetryPolicy {

    static func shouldTryAlternateEngine(message: String) -> Bool {
        PlaybackFailureClassifier.classify(message: message).tryAlternateEngine
    }
}

enum PlaybackFallbackDecision: Equatable {
    case retryAutomaticallyWithAVPlayer
    case offerManualAVPlayerRetry
    case terminalError
}

enum PlaybackFallbackPolicy {
    static func decision(
        requestedEngine: PlaybackEngine,
        playbackDidStart: Bool,
        hasAttemptedAutomaticFallback: Bool
    ) -> PlaybackFallbackDecision {
        guard requestedEngine != .avPlayer else { return .terminalError }
        if playbackDidStart || requestedEngine == .mpv {
            return .offerManualAVPlayerRetry
        }
        return hasAttemptedAutomaticFallback
            ? .terminalError
            : .retryAutomaticallyWithAVPlayer
    }
}

/// Truthful performance-overlay wording for Dolby Vision.
///
/// The Video row's range used to come only from the base layer's
/// transfer function/primaries (PQ + BT.2020 = "HDR10"), while the
/// Dolby Vision row came from the DV configuration/RPU. A Profile
/// 8.1 stream therefore read "Video HDR10" next to "Dolby Vision
/// Detected (Profile 8)", which looks contradictory even though
/// both facts are true: 8.1 *is* an HDR10-compatible base layer
/// plus DV metadata. When DV is signalled the Video row now names
/// Dolby Vision first and demotes the base range to a suffix, so
/// plain HDR10/HLG/SDR wording only appears when no DV is present.
/// The compatibility digit (8.1/8.2/8.4) is only shown when it was
/// really parsed from a dvcC/dvvC box; MPV's track-list exposes
/// the profile but not the compatibility ID, so MPV shows
/// "Profile 8 (HDR10 base)" from the base layer's own signalling
/// instead of guessing 8.1.
enum DolbyVisionOverlayWording {
    /// Range text for the Video row. `baseRangeText` is the
    /// base-layer range ("HDR10", "HDR HLG", "HDR PQ", "SDR", …)
    /// or nil/"—" when unknown.
    static func videoRangeText(
        dolbyVisionDetected: Bool,
        profile: Int?,
        compatibilityID: Int?,
        baseRangeText: String?
    ) -> String? {
        let base = normalizedBaseRange(baseRangeText)
        guard dolbyVisionDetected else { return base }
        let profileLabel = MPVDolbyVisionDetectionPolicy.profileLabel(
            profile: profile,
            compatibilityID: compatibilityID
        )
        var text = profileLabel.map { "Dolby Vision \($0)" } ?? "Dolby Vision"
        if let baseSuffix = baseLayerSuffix(
            profile: profile,
            compatibilityID: compatibilityID,
            base: base
        ) {
            text += " (\(baseSuffix) base)"
        }
        return text
    }

    /// Suffix for the Dolby Vision row distinguishing detection
    /// from rendering. The shipping MPV OpenGL renderer cannot
    /// render Dolby Vision; it shows the compatible base layer
    /// (Profile 5 has no compatible base, so it is simply not
    /// DV-rendered). AVPlayer really renders Profile 5/8; a
    /// Profile 7 enhancement layer is ignored there, leaving the
    /// HDR10 base layer.
    static func renderingSuffix(
        engine: PlaybackEngine,
        profile: Int?
    ) -> String? {
        switch engine {
        case .mpv, .automatic:
            switch profile {
            case 7, 8: return "base layer only"
            default: return "not DV-rendered"
            }
        case .avPlayer:
            return profile == 7 ? "base layer only" : nil
        }
    }

    private static func normalizedBaseRange(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text != "\u{2014}" else { return nil }
        // "HDR HLG" is redundant; the plain format name is HLG.
        if text.caseInsensitiveCompare("HDR HLG") == .orderedSame { return "HLG" }
        return text
    }

    private static func baseLayerSuffix(
        profile: Int?,
        compatibilityID: Int?,
        base: String?
    ) -> String? {
        // The signalled compatibility ID is authoritative for
        // Profile 8: 1 = HDR10, 2 = SDR, 4 = HLG base layer.
        if profile == 8, let compatibilityID {
            switch compatibilityID {
            case 1: return "HDR10"
            case 2: return "SDR"
            case 4: return "HLG"
            default: break
            }
        }
        // Profile 5 carries no compatible base layer; its PQ
        // signalling must not be relabelled as an HDR10 base.
        // An unknown profile (RPU/fourCC only) could be Profile 5,
        // so no base is claimed there either.
        guard let profile, profile != 5, let base else { return nil }
        switch base {
        case "HDR10", "HLG", "SDR":
            return base
        case "HDR PQ", "HDR":
            // PQ/HDR signalling without BT.2020 confirmation is an
            // HDR base, not proven HDR10.
            return "HDR"
        default:
            return nil
        }
    }
}

/// Dolby TrueHD support policy.
///
/// AVPlayer cannot decode TrueHD/MLP at all, so a TrueHD file must
/// play in MPV (FFmpeg's truehd/mlp decoder) or fail truthfully —
/// never silently fall back to a different audio track. iOS also
/// cannot bitstream TrueHD to a receiver from an app, and FFmpeg
/// decodes a TrueHD Atmos stream as its channel bed (5.1/7.1)
/// without rendering the Atmos objects, so TrueHD must always be
/// decoded to PCM in MPV, never sent through `audio-spdif`
/// passthrough, and never labelled as object-rendered Atmos.
enum TrueHDAudioPolicy {
    static let mpvHandoffReason =
        "AVPlayer cannot decode Dolby TrueHD audio; MPV decodes it instead."

    /// TrueHD/MLP evidence in a stream label or file name. This is
    /// routing evidence only (it decides the engine before the
    /// file is opened); track labelling below uses real codec
    /// data, never labels.
    static func indicatesTrueHD(in text: String?) -> Bool {
        guard let text, !text.isEmpty else { return false }
        let decoded = text.removingPercentEncoding ?? text
        let pattern = #"(?i)(?<![a-z0-9])true[\s._-]*hd(?=atmos|[^a-z0-9]|$)|(?<![a-z0-9])mlpa?(?![a-z0-9])"#
        return decoded.range(of: pattern, options: .regularExpression) != nil
    }

    /// Whether the request's stream label, file name or external
    /// audio tracks indicate TrueHD. The URL query is deliberately
    /// not inspected (signed parameters are not metadata), and
    /// media titles are not inspected (a title is not a codec).
    static func requestIndicatesTrueHD(_ request: PlaybackRequest) -> Bool {
        if indicatesTrueHD(in: request.launchContext?.streamName) { return true }
        if indicatesTrueHD(in: request.url.lastPathComponent) { return true }
        return request.externalAudioTracks.contains {
            indicatesTrueHD(in: $0.label)
                || indicatesTrueHD(in: $0.url.lastPathComponent)
        }
    }

    /// Whether an AVFoundation audio option is a TrueHD/MLP track
    /// (`mlpa` is the MP4 sample-entry fourCC for TrueHD).
    static func isTrueHDCodec(_ codec: String) -> Bool {
        ["truehd", "mlp", "mlpa"].contains(
            codec.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        )
    }

    /// Removes `truehd` from an mpv `audio-spdif` passthrough list
    /// so the track is decoded to PCM instead of being handed to
    /// an iOS audio output that cannot bitstream it. Other
    /// passthrough codecs (E-AC-3 Atmos) are preserved.
    static func passthroughCodecsWithoutTrueHD(_ codecs: String) -> String {
        codecs
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty && $0 != "truehd" && $0 != "mlp" }
            .joined(separator: ",")
    }

    /// Audio-menu label for a TrueHD track, from the real codec
    /// and FFmpeg codec profile. "TrueHD Atmos" is only used when
    /// the profile signals Atmos ("Dolby TrueHD + Dolby Atmos");
    /// a plain TrueHD track whose supplied title claims Atmos is
    /// corrected when the profile is known to carry no Atmos.
    /// Non-TrueHD labels pass through unchanged.
    static func trackLabel(
        existingLabel: String,
        codec: String,
        codecProfile: String
    ) -> String {
        guard isTrueHDCodec(codec) else { return existingLabel }
        let profile = codecProfile.lowercased()
        let atmosSignalled = profile.contains("atmos")
        let profileKnown = !profile.trimmingCharacters(in: .whitespaces).isEmpty
        var label = existingLabel
        let lower = label.lowercased()
        if atmosSignalled {
            if lower.contains("truehd") || lower.contains("true hd") {
                if !lower.contains("atmos") {
                    label = label.replacingOccurrences(
                        of: "TrueHD", with: "TrueHD Atmos",
                        options: .caseInsensitive
                    )
                }
            } else if lower.contains("dolby atmos") {
                label = label.replacingOccurrences(
                    of: "Dolby Atmos", with: "TrueHD Atmos",
                    options: .caseInsensitive
                )
            } else {
                label += " \u{00B7} TrueHD Atmos"
            }
        } else {
            if profileKnown, lower.contains("atmos") {
                // The decoded profile carries no Atmos object
                // layer, so the title's Atmos claim is not
                // signalled; do not present it as Atmos.
                label = label
                    .replacingOccurrences(
                        of: "TrueHD/Atmos", with: "TrueHD",
                        options: .caseInsensitive
                    )
                    .replacingOccurrences(
                        of: "TrueHD Atmos", with: "TrueHD",
                        options: .caseInsensitive
                    )
                    .replacingOccurrences(
                        of: "Dolby Atmos", with: "TrueHD",
                        options: .caseInsensitive
                    )
                    .replacingOccurrences(
                        of: " Atmos", with: "",
                        options: .caseInsensitive
                    )
                    .replacingOccurrences(
                        of: "Atmos \u{00B7} ", with: "",
                        options: .caseInsensitive
                    )
                    .replacingOccurrences(
                        of: " \u{00B7} Atmos", with: "",
                        options: .caseInsensitive
                    )
            }
            if !label.lowercased().contains("truehd"),
               !label.lowercased().contains("true hd") {
                label += " \u{00B7} TrueHD"
            }
        }
        return label
    }

    /// Within-language audio quality rank for MPV track
    /// auto-selection. Language stays primary (handled by the
    /// caller); among same-language tracks TrueHD Atmos and plain
    /// (lossless) TrueHD outrank E-AC-3, which outranks AC-3/DTS.
    /// The Atmos wording in a label only exists when real
    /// object-audio evidence was detected (see `trackLabel` and
    /// `PlaybackAudioTrackLabel`).
    static func qualityRank(label: String) -> Int {
        let lower = label.lowercased()
        let isTrueHD = lower.contains("truehd") || lower.contains("true hd")
        if isTrueHD, lower.contains("atmos") { return 7 }
        if isTrueHD { return 6 }
        if lower.contains("dolby atmos") { return 5 }
        if lower.contains("e-ac-3") { return 4 }
        if lower.contains("ac-3") || lower.contains("dts") { return 2 }
        return 1
    }
}

enum PlaybackSpeedPolicy {
    static func normalized(_ savedValue: Double) -> Double {
        guard savedValue.isFinite, savedValue > 0 else { return 1 }
        return max(0.25, min(savedValue, 3))
    }
}

#if os(tvOS)
enum TVSkipSegmentPolicy {
    static func normalized(_ segments: [SkipSegment], duration: Double) -> [SkipSegment] {
        guard duration.isFinite, duration > 0 else { return [] }

        var seen = Set<String>()
        return segments
            .compactMap { segment -> SkipSegment? in
                guard segment.startTime.isFinite,
                      segment.endTime.isFinite else { return nil }
                let start = max(0, segment.startTime)
                let end = min(duration, segment.endTime)
                guard start < duration, end > start else { return nil }
                let normalized = SkipSegment(startTime: start, endTime: end, type: segment.type)
                guard seen.insert(normalized.uniqueKey).inserted else { return nil }
                return normalized
            }
            .sorted {
                if $0.startTime == $1.startTime { return $0.endTime < $1.endTime }
                return $0.startTime < $1.startTime
            }
    }

    static func activeSegment(
        in segments: [SkipSegment],
        position: Double
    ) -> SkipSegment? {
        guard position.isFinite, position >= 0 else { return nil }
        return segments.first { position >= $0.startTime && position < $0.endTime }
    }
}

enum TVNextEpisodeState: Equatable {
    case watching
    case promptingNearEnd
    case declinedNearEnd
    case promptingAtEnd
    case declinedAtEnd
    case playNextSelected
}

enum TVNextEpisodeEvent: Equatable {
    case thresholdReached
    case naturalEnd
    case keepWatching
    case back
    case playNext
}

enum TVNextEpisodeAction: Equatable {
    case none
    case showPrompt(atNaturalEnd: Bool)
    case hidePrompt(resumePlayback: Bool)
    case playNext
}

struct TVNextEpisodeTransition: Equatable {
    let state: TVNextEpisodeState
    let action: TVNextEpisodeAction
}

enum TVNextEpisodePolicy {
    static func transition(
        from state: TVNextEpisodeState,
        event: TVNextEpisodeEvent,
        hasNextEpisode: Bool
    ) -> TVNextEpisodeTransition {
        guard hasNextEpisode else {
            return TVNextEpisodeTransition(state: state, action: .none)
        }

        switch (state, event) {
        case (.watching, .thresholdReached):
            return TVNextEpisodeTransition(
                state: .promptingNearEnd,
                action: .showPrompt(atNaturalEnd: false)
            )
        case (.watching, .naturalEnd),
             (.declinedNearEnd, .naturalEnd),
             (.promptingNearEnd, .naturalEnd):
            return TVNextEpisodeTransition(
                state: .promptingAtEnd,
                action: .showPrompt(atNaturalEnd: true)
            )
        case (.promptingNearEnd, .keepWatching),
             (.promptingNearEnd, .back):
            return TVNextEpisodeTransition(
                state: .declinedNearEnd,
                action: .hidePrompt(resumePlayback: true)
            )
        case (.promptingAtEnd, .keepWatching),
             (.promptingAtEnd, .back):
            return TVNextEpisodeTransition(
                state: .declinedAtEnd,
                action: .hidePrompt(resumePlayback: false)
            )
        case (.promptingNearEnd, .playNext),
             (.promptingAtEnd, .playNext):
            return TVNextEpisodeTransition(state: .playNextSelected, action: .playNext)
        default:
            return TVNextEpisodeTransition(state: state, action: .none)
        }
    }
}
#endif


#if os(iOS)
/// A short-lived LAN media endpoint used by Google Cast's Default Media Receiver.
/// Provider credentials remain on the phone; the receiver sees only this random,
/// temporary URL. Only the current source and resources discovered in its HLS
/// manifests can be requested through the endpoint.
final class LocalFileLANServer {
    static let shared = LocalFileLANServer()

    private struct Session {
        let token: String
        let sourceURL: URL
        let headers: [String: String]
        var allowedHosts: Set<String>
    }

    private let queue = DispatchQueue(label: "app.luna.local-media-server")
    private let lock = NSLock()
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, LocalFileLANServer.isHTTPURL(url) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }
    private lazy var upstreamSession = URLSession(
        configuration: .ephemeral,
        delegate: RedirectGuard(),
        delegateQueue: nil
    )
    private var listener: NWListener?
    private var session: Session?
    private var localAddress: String?
    private var localPort: UInt16?

    private init() {}

    @discardableResult
    func start() -> Bool {
        ensureListener()
    }

    func publish(_ sourceURL: URL) -> URL? {
        publish(sourceURL, headers: [:])
    }

    func publish(_ sourceURL: URL, headers: [String: String]) -> URL? {
        guard sourceURL.isFileURL || Self.isHTTPURL(sourceURL) else { return nil }
        guard ensureListener() else { return nil }
        guard let address = localAddress, let port = localPort else { return nil }

        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var allowed = Set<String>()
        if let host = sourceURL.host?.lowercased() { allowed.insert(host) }
        lock.lock()
        session = Session(token: token, sourceURL: sourceURL, headers: headers, allowedHosts: allowed)
        lock.unlock()

        let ext = sourceURL.pathExtension.lowercased()
        let suffix = ext.isEmpty ? "mp4" : ext
        return URL(string: "http://\(address):\(port)/\(token)/stream.\(suffix)")
    }

    func stop() {
        lock.lock()
        session = nil
        lock.unlock()
    }

    private func ensureListener() -> Bool {
        if listener != nil, localAddress != nil, localPort != nil,
           localAddress == Self.wifiIPv4Address() { return true }
        listener?.cancel()
        listener = nil
        localAddress = nil
        localPort = nil
        do {
            let chosenPort = NWEndpoint.Port(rawValue: UInt16.random(in: 49_152...65_535))!
            let newListener = try NWListener(using: .tcp, on: chosenPort)
            newListener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            newListener.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state {
                    Logger.shared.log("Local media server failed: \(error.localizedDescription)", type: "Player")
                    self?.lock.lock()
                    self?.listener = nil
                    self?.localPort = nil
                    self?.localAddress = nil
                    self?.lock.unlock()
                }
            }
            listener = newListener
            newListener.start(queue: queue)
            guard let address = Self.wifiIPv4Address() else {
                newListener.cancel()
                listener = nil
                return false
            }
            localPort = chosenPort.rawValue
            localAddress = address
            return true
        } catch {
            Logger.shared.log("Could not start local media server: \(error.localizedDescription)", type: "Player")
            return false
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, accumulated: Data())
    }

    private func receiveRequest(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { connection.cancel(); return }
            var buffer = accumulated
            if let data { buffer.append(data) }
            if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = buffer.subdata(in: 0..<range.lowerBound)
                guard let text = String(data: headerData, encoding: .utf8),
                      let request = Self.parseRequest(text) else {
                    self.sendSimple(400, "Bad Request", on: connection)
                    return
                }
                Task { await self.serve(request, on: connection) }
            } else if isComplete || buffer.count > 65_536 {
                self.sendSimple(400, "Bad Request", on: connection)
            } else {
                self.receiveRequest(on: connection, accumulated: buffer)
            }
        }
    }

    private struct HTTPRequest {
        let method: String
        let target: String
        let headers: [String: String]
    }

    private static func parseRequest(_ text: String) -> HTTPRequest? {
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return HTTPRequest(method: String(parts[0]).uppercased(), target: String(parts[1]), headers: headers)
    }

    private func serve(_ request: HTTPRequest, on connection: NWConnection) async {
        guard request.method == "GET" || request.method == "HEAD",
              let components = URLComponents(string: "http://luna.local\(request.target)") else {
            sendSimple(405, "Method Not Allowed", on: connection)
            return
        }
        let path = components.path.split(separator: "/").map(String.init)
        guard path.count >= 2 else { sendSimple(404, "Not Found", on: connection); return }

        guard let current = sessionSnapshot(), path[0] == current.token else {
            sendSimple(403, "Expired Session", on: connection)
            return
        }

        let upstreamURL: URL
        if path[1].hasPrefix("stream.") {
            upstreamURL = current.sourceURL
        } else if path[1] == "resource",
                  let encoded = components.queryItems?.first(where: { $0.name == "u" })?.value,
                  let data = Self.decodeURLSafeBase64(encoded),
                  let value = String(data: data, encoding: .utf8),
                  let url = URL(string: value),
                  Self.isHTTPURL(url),
                  isAllowed(url, token: current.token) {
            upstreamURL = url
        } else {
            sendSimple(404, "Not Found", on: connection)
            return
        }

        if upstreamURL.isFileURL {
            await serveFile(upstreamURL, request: request, on: connection)
        } else {
            await serveRemote(upstreamURL, session: current, request: request, on: connection)
        }
    }

    private func sessionSnapshot() -> Session? {
        lock.lock()
        defer { lock.unlock() }
        return session
    }

    private func isAllowed(_ url: URL, token: String) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty,
              !Self.isPrivateOrLocalHost(host) else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let current = session, current.token == token else { return false }
        if current.allowedHosts.contains(host) { return true }
        // A new CDN hostname is accepted only after it has been discovered in
        // a playlist fetched through this already-authenticated session.
        return false
    }

    private func allowDiscoveredHost(_ url: URL, token: String) {
        guard let host = url.host?.lowercased(), !Self.isPrivateOrLocalHost(host) else { return }
        lock.lock()
        if var current = session, current.token == token {
            current.allowedHosts.insert(host)
            session = current
        }
        lock.unlock()
    }

    private func serveRemote(_ url: URL, session current: Session, request: HTTPRequest, on connection: NWConnection) async {
        var upstream = URLRequest(url: url)
        upstream.httpMethod = request.method
        upstream.timeoutInterval = 60
        let blocked = Set(["host", "connection", "content-length", "transfer-encoding", "accept-encoding"])
        let originHost = current.sourceURL.host?.lowercased()
        let sensitiveHeaders: Set<String> = ["authorization", "cookie", "proxy-authorization", "x-api-key"]
        for (key, value) in current.headers where !blocked.contains(key.lowercased()) {
            guard !value.contains("\r"), !value.contains("\n") else { continue }
            // Never disclose credentials to a CDN host discovered in a playlist.
            if sensitiveHeaders.contains(key.lowercased()), url.host?.lowercased() != originHost { continue }
            upstream.setValue(value, forHTTPHeaderField: key)
        }
        if let range = request.headers["range"] { upstream.setValue(range, forHTTPHeaderField: "Range") }
        if let accept = request.headers["accept"] { upstream.setValue(accept, forHTTPHeaderField: "Accept") }

        do {
            if url.pathExtension.lowercased() == "mpd" {
                let (data, response) = try await upstreamSession.data(for: upstream)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    sendSimple(502, "DASH Manifest Error", on: connection)
                    return
                }
                let rewritten = rewriteDASH(data, baseURL: url, token: current.token)
                sendBody(rewritten, status: http.statusCode, contentType: "application/dash+xml", extraHeaders: [:], on: connection)
                return
            }
            if url.pathExtension.lowercased() == "m3u8" || url.pathExtension.lowercased() == "m3u" {
                let (data, response) = try await URLSession.shared.data(for: upstream)
                guard let http = response as? HTTPURLResponse,
                      let finalURL = http.url, Self.isHTTPURL(finalURL) else {
                    sendSimple(502, "Bad Gateway", on: connection); return
                }
                guard (200..<300).contains(http.statusCode) else {
                    sendSimple(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode), on: connection); return
                }
                allowDiscoveredHost(finalURL, token: current.token)
                let rewritten = rewriteHLS(data, baseURL: finalURL, token: current.token)
                sendBody(rewritten, status: http.statusCode, contentType: "application/vnd.apple.mpegurl", extraHeaders: [:], on: connection)
                return
            }

            let (bytes, response) = try await upstreamSession.bytes(for: upstream)
            guard let http = response as? HTTPURLResponse,
                  let finalURL = http.url, Self.isHTTPURL(finalURL) else {
                sendSimple(502, "Bad Gateway", on: connection); return
            }
            allowDiscoveredHost(finalURL, token: current.token)
            let status = http.statusCode
            guard (200..<300).contains(status) || status == 206 else {
                sendSimple(status, HTTPURLResponse.localizedString(forStatusCode: status), on: connection); return
            }
            var responseHeaders: [String: String] = [:]
            for key in ["content-range", "accept-ranges", "last-modified", "etag"] {
                if let value = http.value(forHTTPHeaderField: key) { responseHeaders[key] = value }
            }
            let mime = http.value(forHTTPHeaderField: "content-type")
                ?? CastMediaPolicy.contentType(for: url)
                ?? "application/octet-stream"
            if request.method == "HEAD" {
                responseHeaders["Content-Length"] = http.value(forHTTPHeaderField: "content-length")
                sendStreamingHeaders(status, contentType: mime, extraHeaders: responseHeaders, chunked: false, on: connection)
                connection.cancel()
                return
            }
            sendStreamingHeaders(status, contentType: mime, extraHeaders: responseHeaders, on: connection)
            var chunk = Data()
            for try await byte in bytes {
                chunk.append(byte)
                if chunk.count >= 64 * 1024 {
                    try await sendChunk(chunk, on: connection)
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            if !chunk.isEmpty { try await sendChunk(chunk, on: connection) }
            try await sendChunk(Data(), on: connection, final: true)
            connection.cancel()
        } catch {
            Logger.shared.log("Local media proxy request failed: \(error.localizedDescription)", type: "Player")
            sendSimple(502, "Upstream Error", on: connection)
        }
    }

    private func rewriteHLS(_ data: Data, baseURL: URL, token: String) -> Data {
        guard var playlist = String(data: data, encoding: .utf8) else { return data }
        func proxy(_ raw: String) -> String {
            guard let resolved = URL(string: raw, relativeTo: baseURL)?.absoluteURL,
                  Self.isHTTPURL(resolved),
                  !Self.isPrivateOrLocalHost(resolved.host?.lowercased() ?? "") else { return raw }
            allowDiscoveredHost(resolved, token: token)
            let encoded = Data(resolved.absoluteString.utf8).base64EncodedString()
            let safe = encoded.replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return "/\(token)/resource?u=\(safe)"
        }
        let lines = playlist.components(separatedBy: .newlines)
        playlist = lines.map { line in
            if line.hasPrefix("#") {
                guard let regex = try? NSRegularExpression(pattern: #"URI="([^"]+)""#) else { return line }
                let ns = line as NSString
                let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
                var updated = line
                for match in matches.reversed() where match.numberOfRanges > 1 {
                    let range = match.range(at: 1)
                    let value = ns.substring(with: range)
                    let replacement = proxy(value)
                    updated = (updated as NSString).replacingCharacters(in: range, with: replacement)
                }
                return updated
            }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? line : proxy(trimmed)
        }.joined(separator: "\n")
        return Data(playlist.utf8)
    }

    private func rewriteDASH(_ data: Data, baseURL: URL, token: String) -> Data {
        guard var manifest = String(data: data, encoding: .utf8) else { return data }
        func proxy(_ raw: String) -> String {
            guard let resolved = URL(string: raw, relativeTo: baseURL)?.absoluteURL,
                  Self.isHTTPURL(resolved) else { return raw }
            allowDiscoveredHost(resolved, token: token)
            let encoded = Data(resolved.absoluteString.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return "/\(token)/resource?u=\(encoded)"
        }
        // DASH manifests commonly reference media through BaseURL text and
        // media/initialization/sourceURL attributes. Rewrite only URL values.
        if let baseRegex = try? NSRegularExpression(pattern: #"(?<=<BaseURL>)[^<]+(?=</BaseURL>)"#) {
            let ns = manifest as NSString
            for match in baseRegex.matches(in: manifest, range: NSRange(location: 0, length: ns.length)).reversed() {
                let value = ns.substring(with: match.range)
                manifest = (manifest as NSString).replacingCharacters(in: match.range, with: proxy(value))
            }
        }
        guard let attrRegex = try? NSRegularExpression(pattern: #"\b(media|initialization|sourceURL)="([^"]+)""#) else {
            return Data(manifest.utf8)
        }
        let ns = manifest as NSString
        for match in attrRegex.matches(in: manifest, range: NSRange(location: 0, length: ns.length)).reversed() where match.numberOfRanges > 2 {
            let range = match.range(at: 2)
            let value = ns.substring(with: range)
            manifest = (manifest as NSString).replacingCharacters(in: range, with: proxy(value))
        }
        return Data(manifest.utf8)
    }

    private func serveFile(_ url: URL, request: HTTPRequest, on connection: NWConnection) async {
        guard FileManager.default.fileExists(atPath: url.path),
              let handle = try? FileHandle(forReadingFrom: url) else {
            sendSimple(404, "File Not Found", on: connection); return
        }
        defer { try? handle.close() }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        var start: Int64 = 0
        var end = max(0, size - 1)
        var status = 200
        if let range = request.headers["range"], range.hasPrefix("bytes=") {
            let parts = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            if let first = parts.first, let parsed = Int64(first), parsed >= 0 { start = parsed }
            if parts.count > 1, let last = Int64(parts[1]) { end = min(end, last) }
            if start <= end, start < size { status = 206 } else {
                sendSimple(416, "Range Not Satisfiable", on: connection); return
            }
        }
        let count = max(0, end - start + 1)
        if request.method == "HEAD" {
            sendBody(Data(), status: status, contentType: CastMediaPolicy.contentType(for: url) ?? "application/octet-stream",
                     extraHeaders: ["Content-Length": "\(count)", "Accept-Ranges": "bytes",
                                                "Content-Range": status == 206 ? "bytes \(start)-\(end)/\(size)" : ""], on: connection)
            return
        }
        do {
            try handle.seek(toOffset: UInt64(start))
            sendStreamingHeaders(status, contentType: CastMediaPolicy.contentType(for: url) ?? "application/octet-stream",
                                 extraHeaders: ["Content-Length": "\(count)", "Accept-Ranges": "bytes",
                                                "Content-Range": status == 206 ? "bytes \(start)-\(end)/\(size)" : ""],
                                 chunked: false, on: connection)
            var remaining = count
            while remaining > 0 {
                let part = try handle.read(upToCount: Int(min(64 * 1024, remaining))) ?? Data()
                if part.isEmpty { break }
                try await sendRaw(part, on: connection)
                remaining -= Int64(part.count)
            }
            connection.cancel()
        } catch {
            connection.cancel()
        }
    }

    private func sendSimple(_ status: Int, _ message: String, on connection: NWConnection) {
        sendBody(Data(message.utf8), status: status, contentType: "text/plain; charset=utf-8", extraHeaders: [:], on: connection)
    }

    private func sendBody(_ body: Data, status: Int, contentType: String, extraHeaders: [String: String], on connection: NWConnection) {
        var headers = extraHeaders
        if headers["Content-Length"] == nil {
            headers["Content-Length"] = "\(body.count)"
        }
        sendStreamingHeaders(status, contentType: contentType, extraHeaders: headers, chunked: false, on: connection)
        Task {
            try? await sendRaw(body, on: connection)
            connection.cancel()
        }
    }

    private func sendStreamingHeaders(_ status: Int, contentType: String, extraHeaders: [String: String],
                                      chunked: Bool = true, on connection: NWConnection) {
        let phrase = HTTPURLResponse.localizedString(forStatusCode: status)
        var text = "HTTP/1.1 \(status) \(phrase)\r\nContent-Type: \(contentType)\r\nConnection: close\r\n"
        if chunked { text += "Transfer-Encoding: chunked\r\n" }
        for (key, value) in extraHeaders where !value.isEmpty && !key.contains("\r") && !value.contains("\r") && !value.contains("\n") {
            text += "\(key): \(value)\r\n"
        }
        text += "\r\n"
        connection.send(content: Data(text.utf8), completion: .contentProcessed { error in
            if error != nil { connection.cancel() }
        })
    }

    private func sendChunk(_ data: Data, on connection: NWConnection, final: Bool = false) async throws {
        if final { try await sendRaw(Data("0\r\n\r\n".utf8), on: connection); return }
        var framed = Data(String(data.count, radix: 16).utf8)
        framed.append(Data("\r\n".utf8))
        framed.append(data)
        framed.append(Data("\r\n".utf8))
        try await sendRaw(framed, on: connection)
    }

    private func sendRaw(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            })
        }
    }

    private static func decodeURLSafeBase64(_ value: String) -> Data? {
        var normalized = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while normalized.count % 4 != 0 { normalized.append("=") }
        return Data(base64Encoded: normalized)
    }

    private static func isHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return false }
        return !isPrivateOrLocalHost(host.lowercased())
    }

    private static func isPrivateOrLocalHost(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local")
            || host.hasSuffix(".internal") || host.hasSuffix(".lan") || host.hasSuffix(".home")
            || host == "::1" || host == "[::1]" || host.hasPrefix("fc") || host.hasPrefix("fd")
            || host.hasPrefix("fe80:") || host.hasPrefix("[fe80:") { return true }
        if host.hasPrefix("10.") || host.hasPrefix("127.") || host.hasPrefix("192.168.") || host.hasPrefix("169.254.") { return true }
        if let second = host.split(separator: ".").dropFirst().first.flatMap({ Int($0) }), host.hasPrefix("172."), (16...31).contains(second) { return true }
        return false
    }

    private static func wifiIPv4Address() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return nil }
        defer { freeifaddrs(interfaces) }
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = item.pointee
            guard let name = String(validatingUTF8: interface.ifa_name), name == "en0",
                  let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            if result == 0 { return String(cString: host) }
        }
        return nil
    }
}
#endif
