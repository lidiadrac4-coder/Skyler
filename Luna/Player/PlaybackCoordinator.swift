import AVFoundation
import AVKit
import Combine
import MediaPlayer
import UIKit

@MainActor
final class PlaybackCoordinator {
    static let shared = PlaybackCoordinator()

    private var activeHandoffs: [ObjectIdentifier: UUID] = [:]

    private let presentationHosts = NSMapTable<UIViewController, UIViewController>(
        keyOptions: .weakMemory,
        valueOptions: .strongMemory
    )

    private init() {}

    // MARK: - Playback crash marker

    /// Written before a player controller is created and cleared when
    /// playback is confirmed or the player closes cleanly. If a later
    /// launch finds a marker from a different session, the previous
    /// launch died during a playback attempt (native crash closing the
    /// app on stream tap), so the next attempt avoids repeating the
    /// engine that died. Format: `session|engine|timestamp`.
    private static let playbackCrashMarkerKey = "playbackCrashMarker.v1"
    private static let currentPlaybackSessionID = UUID()

    /// Scheme/host only, for breadcrumbs. Never log the full URL (it can
    /// carry signed query parameters) or any headers.
    private static func breadcrumbOrigin(for url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? "none"
        guard scheme != "file" else { return "scheme=file host=-" }
        return "scheme=\(scheme) host=\(url.host ?? "-")"
    }

    /// The engine that will actually run for this attempt, resolving
    /// `.selected`/`.automatic` through the launch plan (phone and
    /// television automatic resolve to MPV) and the overrides applied
    /// in `makeViewController`.
    /// Whether this attempt will require MPV, including an external
    /// audio request that `prepare` will turn into an EDL compound
    /// (non-HLS video/audio) even though the unprepared URL does not
    /// yet report `requiresMPV`.
    private static func willRequireMPV(_ request: PlaybackRequest) -> Bool {
        if PlaybackExternalAudioTransport.requiresMPV(request.url) {
            return true
        }
        return !request.externalAudioTracks.isEmpty
            && request.launchContext?.sourceKind != .stremio
            && !PlaybackExternalAudioTransport.usesHLS(
                video: request.url,
                tracks: request.externalAudioTracks
            )
    }

    private func resolvedPlaybackEngine(
        requested: PlaybackEngine,
        request: PlaybackRequest
    ) -> PlaybackEngine {
        if Self.willRequireMPV(request) {
            return .mpv
        }
        let effectiveEngine = TypedPluginPlaybackEnginePolicy.effectiveEngine(
            requested: requested,
            sourceKind: request.launchContext?.sourceKind
        )
        let deviceFamily = PlaybackDeviceFamily.current
        let plan = PlaybackLaunchPlan.make(
            selection: effectiveEngine,
            deviceFamily: deviceFamily
        )
#if !os(tvOS)
        if deviceFamily == .pad,
           plan.primary == .avPlayer,
           plan.preStartFallback == .mpv,
           Self.isKnownAVPlayerIncompatibleContainer(request.url) {
            return .mpv
        }
        if plan.primary == .mpv,
           (Self.shouldPreferAVPlayerForDolbyVision(request: request, effectiveEngine: effectiveEngine)
                || Self.shouldPreferAVPlayerForDolbyAtmos(request: request, effectiveEngine: effectiveEngine)) {
            return .avPlayer
        }
#endif
        return plan.primary
    }

    private func playbackCrashMarker() -> (session: String, engine: PlaybackEngine, timestamp: String)? {
        guard let raw = UserDefaults.standard.string(forKey: Self.playbackCrashMarkerKey) else {
            return nil
        }
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let engine = PlaybackEngine(rawValue: String(parts[1])) else {
            return nil
        }
        return (String(parts[0]), engine, String(parts[2]))
    }

    private func writePlaybackCrashMarker(engine: PlaybackEngine) {
        let value = "\(Self.currentPlaybackSessionID.uuidString)|\(engine.rawValue)|\(Int(Date().timeIntervalSince1970))"
        UserDefaults.standard.set(value, forKey: Self.playbackCrashMarkerKey)
        _ = UserDefaults.standard.synchronize()
    }

    private func clearPlaybackCrashMarkerIfCurrentSession() {
        guard let marker = playbackCrashMarker(),
              marker.session == Self.currentPlaybackSessionID.uuidString else {
            return
        }
        UserDefaults.standard.removeObject(forKey: Self.playbackCrashMarkerKey)
        _ = UserDefaults.standard.synchronize()
    }

    /// Call once playback has actually started. Clears the crash marker
    /// only if it belongs to this launch session.
    func notePlaybackConfirmed(engine: PlaybackEngine) {
        Logger.shared.breadcrumb(
            "PlaybackCoordinator: playback confirmed engine=\(engine.rawValue); clearing crash marker"
        )
        clearPlaybackCrashMarkerIfCurrentSession()
    }

    /// Call when the player is dismissed without a crash. Clears the
    /// crash marker only if it belongs to this launch session.
    func notePlaybackClosedCleanly(engine: PlaybackEngine) {
        Logger.shared.breadcrumb(
            "PlaybackCoordinator: playback closed cleanly engine=\(engine.rawValue); clearing crash marker"
        )
        clearPlaybackCrashMarkerIfCurrentSession()
    }

    // MARK: - Playback input guards

    private static func playbackURLValidationError(_ url: URL) -> NSError? {
        switch url.scheme?.lowercased() ?? "" {
        case "file":
            return nil
        case "http", "https":
            if let host = url.host, !host.isEmpty {
                return nil
            }
        default:
            break
        }
        return NSError(
            domain: "PlaybackCoordinator",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey: "This stream has an unsupported or invalid address and cannot be played."
            ]
        )
    }

    private static func strippedControlCharacters(_ value: String) -> String {
        String(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
    }

    /// Strips CR/LF and other control characters from header keys and
    /// values so a hostile or malformed source cannot smuggle extra
    /// header lines into MPV/AVPlayer requests.
    private static func sanitizedPlaybackHeaders(_ headers: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in headers {
            let cleanKey = strippedControlCharacters(key)
                .trimmingCharacters(in: .whitespaces)
            let cleanValue = strippedControlCharacters(value)
                .trimmingCharacters(in: .whitespaces)
            guard !cleanKey.isEmpty, !cleanValue.isEmpty else { continue }
            result[cleanKey] = cleanValue
        }
        return result
    }

    /// `PlaybackRequest` is immutable, so rebuild it (and its launch
    /// context, whose headers are reused on retries) only when header
    /// sanitisation actually changed something.
    private static func requestWithSanitizedHeaders(_ request: PlaybackRequest) -> PlaybackRequest {
        let headers = sanitizedPlaybackHeaders(request.headers)
        let subtitleHeaders = request.subtitleHeadersByURL?.mapValues {
            sanitizedPlaybackHeaders($0)
        }
        let contextHeaders = request.launchContext.map {
            sanitizedPlaybackHeaders($0.headers)
        }
        let contextSubtitleHeaders = request.launchContext?.subtitleHeadersByURL?.mapValues {
            sanitizedPlaybackHeaders($0)
        }
        let tracks = request.externalAudioTracks.map {
            PlaybackExternalAudioTrack(
                url: $0.url,
                label: $0.label,
                headers: sanitizedPlaybackHeaders($0.headers)
            )
        }
        let changed = headers != request.headers
            || subtitleHeaders != request.subtitleHeadersByURL
            || tracks != request.externalAudioTracks
            || contextHeaders != request.launchContext?.headers
            || contextSubtitleHeaders != request.launchContext?.subtitleHeadersByURL
        guard changed else { return request }

        Logger.shared.breadcrumb(
            "PlaybackCoordinator: stripped control characters from playback headers"
        )
        let launchContext = request.launchContext.map { context in
            PlaybackLaunchContext(
                traceID: context.traceID,
                traceCreatedAt: context.traceCreatedAt,
                sourceId: context.sourceId,
                sourceName: context.sourceName,
                sourceKind: context.sourceKind,
                autoMode: context.autoMode,
                streamURL: context.streamURL,
                streamName: context.streamName,
                headers: contextHeaders ?? context.headers,
                subtitles: context.subtitles,
                subtitleNames: context.subtitleNames,
                subtitleHeadersByURL: contextSubtitleHeaders,
                headersDroppedBySanitizer: context.headersDroppedBySanitizer,
                retryCount: context.retryCount,
                titleCandidates: context.titleCandidates,
                serviceContentHref: context.serviceContentHref,
                providerContentReference: context.providerContentReference,
                ephemeralProxyOwnership: context.ephemeralProxyOwnership
            )
        }
        return PlaybackRequest(
            url: request.url,
            preset: request.preset,
            headers: headers,
            subtitles: request.subtitles,
            subtitleNames: request.subtitleNames,
            subtitleHeadersByURL: subtitleHeaders,
            externalAudioTracks: tracks,
            mediaSelectionIntent: request.mediaSelectionIntent,
            mediaInfo: request.mediaInfo,
            kidsPolicyDetails: request.kidsPolicyDetails,
            mediaYear: request.mediaYear,
            imdbID: request.imdbID,
            episodePlaybackContext: request.episodePlaybackContext,
            launchContext: launchContext,
            resumePosition: request.resumePosition,
            title: request.title,
            subtitle: request.subtitle,
            artworkURL: request.artworkURL,
            isAnime: request.isAnime,
            isAnimation: request.isAnimation,
            originalTMDBSeasonNumber: request.originalTMDBSeasonNumber,
            originalTMDBEpisodeNumber: request.originalTMDBEpisodeNumber,
            servicesOriginalTitle: request.servicesOriginalTitle,
            servicesOriginalAudioLanguage: request.servicesOriginalAudioLanguage,
            onRequestNextEpisode: request.onRequestNextEpisode,
            onRequestResolvedNextEpisode: request.onRequestResolvedNextEpisode,
            onPlaybackStartupFailure: request.onPlaybackStartupFailure,
            localNextEpisodeFallback: request.localNextEpisodeFallback
        )
    }

    func makeViewController(
        for request: PlaybackRequest,
        engine: PlaybackEngine = .selected
    ) -> UIViewController {
        Logger.shared.breadcrumb(
            "PlaybackCoordinator: makeViewController entry engine=\(engine.rawValue) \(Self.breadcrumbOrigin(for: request.url))"
        )
        let prepared: PlaybackRequest
        do {
            prepared = try PlaybackExternalAudioTransport.prepare(request)
        } catch {
            Logger.shared.breadcrumb(
                "PlaybackCoordinator: makeViewController preparation failed error=\(type(of: error)) \(Self.breadcrumbOrigin(for: request.url))"
            )
            return PlaybackPreparationFailureViewController(request: request, error: error)
        }
        let sanitized = Self.requestWithSanitizedHeaders(prepared)
        if let validationError = Self.playbackURLValidationError(sanitized.url) {
            Logger.shared.breadcrumb(
                "PlaybackCoordinator: makeViewController rejected invalid playback URL \(Self.breadcrumbOrigin(for: sanitized.url))"
            )
            return PlaybackPreparationFailureViewController(
                request: sanitized,
                error: validationError
            )
        }
        let request = sanitized
        let externalAudioRequiresMPV = PlaybackExternalAudioTransport.requiresMPV(request.url)
        let effectiveEngine = externalAudioRequiresMPV ? .mpv : TypedPluginPlaybackEnginePolicy.effectiveEngine(
            requested: engine,
            sourceKind: request.launchContext?.sourceKind
        )
#if os(tvOS)
        Logger.shared.breadcrumb(
            "PlaybackCoordinator: makeViewController tvOS effectiveEngine=\(effectiveEngine.rawValue) \(Self.breadcrumbOrigin(for: request.url))"
        )
        return TVPlaybackViewController(request: request, requestedEngine: effectiveEngine)
#else
        let deviceFamily = PlaybackDeviceFamily.current
        let plan = PlaybackLaunchPlan.make(
            selection: effectiveEngine,
            deviceFamily: deviceFamily
        )
        Logger.shared.breadcrumb(
            "PlaybackCoordinator: makeViewController plan primary=\(plan.primary.rawValue) preStartFallback=\(plan.preStartFallback?.rawValue ?? "none") device=\(deviceFamily) \(Self.breadcrumbOrigin(for: request.url))"
        )
        if deviceFamily == .pad,
           plan.primary == .avPlayer,
           plan.preStartFallback == .mpv,
           Self.isKnownAVPlayerIncompatibleContainer(request.url) {
            Logger.shared.log(
                "PlaybackCoordinator: iPad Automatic bypassing AVPlayer for .\(request.url.pathExtension.lowercased()) and starting Molten directly",
                type: "Player"
            )
            return makeIOSMPVPlayer(for: request)
        }
        if plan.primary == .mpv,
           Self.shouldPreferAVPlayerForDolbyVision(request: request, effectiveEngine: effectiveEngine) {
            // AVPlayer is the only path here that can really render
            // Dolby Vision; the OpenGL MPV renderer tone-maps the
            // base layer and cannot apply the RPU. MPV stays armed
            // as the startup fallback if AVPlayer cannot play it.
            Logger.shared.breadcrumb(
                "PlaybackCoordinator: preferring AVPlayer for Dolby Vision stream \(Self.breadcrumbOrigin(for: request.url))"
            )
            return makeIOSAVPlayer(for: request, preStartFallback: .mpv)
        }
        if plan.primary == .mpv,
           Self.shouldPreferAVPlayerForDolbyAtmos(request: request, effectiveEngine: effectiveEngine) {
            // AVPlayer/AVAudioSession provide the system's native
            // E-AC-3 JOC and spatial-audio path. Keep MPV armed as a
            // startup fallback for sources AVPlayer cannot decode.
            Logger.shared.breadcrumb(
                "PlaybackCoordinator: preferring AVPlayer for Dolby Atmos stream \(Self.breadcrumbOrigin(for: request.url))"
            )
            return makeIOSAVPlayer(for: request, preStartFallback: .mpv)
        }
        switch plan.primary {
        case .avPlayer:
            return makeIOSAVPlayer(for: request, preStartFallback: plan.preStartFallback)
        case .mpv:
            return makeIOSMPVPlayer(for: request, preStartFallback: plan.preStartFallback)
        case .automatic:
            return makeIOSMPVPlayer(for: request) // defensive: never trap on stream tap
        }
#endif
    }

    func present(
        _ request: PlaybackRequest,
        from presenter: UIViewController,
        engine: PlaybackEngine = .selected,
        animated: Bool = true
    ) {
        Logger.shared.breadcrumb(
            "PlaybackCoordinator: present entry engine=\(engine.rawValue) \(Self.breadcrumbOrigin(for: request.url))"
        )
        switch KidsPlaybackGate.decision(for: request) {
        case .allow:
            presentApprovedPlayer(request, from: presenter, engine: engine, animated: animated)
        case .deny:
            invalidateAbandonedTypedTransport(request)
            KidsPlaybackGate.presentDenial(from: presenter, animated: animated)
        case .resolve(let identity):
            let pendingGateLease = request.launchContext?.ephemeralProxyOwnership?.acquireLease()
            KidsPlaybackGate.presentResolving(
                identity,
                from: presenter,
                animated: animated
            ) { [weak presenter] host in

                host.dismiss(animated: false) {
                    guard let presenter,
                          !presenter.isBeingDismissed,
                          presenter.viewIfLoaded?.window != nil,
                          presenter.presentedViewController == nil else {
                        self.invalidateAbandonedTypedTransport(request)
                        pendingGateLease?.release()
                        return
                    }
                    self.presentApprovedPlayer(
                        request,
                        from: presenter,
                        engine: engine,
                        animated: false
                    )
                    pendingGateLease?.release()
                }
            }
        }
    }

    private func presentApprovedPlayer(
        _ request: PlaybackRequest,
        from presenter: UIViewController,
        engine: PlaybackEngine,
        animated: Bool
    ) {
        var effectiveEngine = engine
        if let marker = playbackCrashMarker(),
           marker.session != Self.currentPlaybackSessionID.uuidString {
            // A marker from another session means the previous launch
            // died during a playback attempt before playback was
            // confirmed or closed cleanly.
            let requiresMPV = Self.willRequireMPV(request)
            let forceAVPlayer = marker.engine == .mpv
                && engine != .avPlayer
                && !requiresMPV
            Logger.shared.breadcrumb(
                "PlaybackCoordinator: previous launch ended during playback attempt engine=\(marker.engine.rawValue) at=\(marker.timestamp) requested=\(engine.rawValue) requiresMPV=\(requiresMPV) forceAVPlayer=\(forceAVPlayer) \(Self.breadcrumbOrigin(for: request.url))"
            )
            if forceAVPlayer {
                effectiveEngine = .avPlayer
            }
        }
        let engineActuallyUsed = resolvedPlaybackEngine(
            requested: effectiveEngine,
            request: request
        )
        writePlaybackCrashMarker(engine: engineActuallyUsed)
        Logger.shared.breadcrumb(
            "PlaybackCoordinator: crash marker written engine=\(engineActuallyUsed.rawValue) requested=\(effectiveEngine.rawValue) \(Self.breadcrumbOrigin(for: request.url))"
        )
        let controller = makeViewController(for: request, engine: effectiveEngine)
        if controller is PlaybackPreparationFailureViewController {
            Logger.shared.breadcrumb(
                "PlaybackCoordinator: preparation failed before playback started; clearing crash marker"
            )
            clearPlaybackCrashMarkerIfCurrentSession()
        }
        controller.modalPresentationStyle = .fullScreen
        presentationHosts.setObject(presenter, forKey: controller)
        // Defensive presentation (2026-12-29 stream-tap crash report):
        // the presenter may be the Download Source sheet host that is
        // mid-dismissal, already presenting, or detached from its
        // window. Presenting from such a controller can wedge or
        // crash the presentation stack, so resolve the topmost
        // attached controller and retry briefly while a dismissal
        // is in flight instead of presenting blindly.
        presentPlayer(controller, from: presenter, animated: animated, attempt: 0)
    }

    private func presentPlayer(
        _ controller: UIViewController,
        from presenter: UIViewController,
        animated: Bool,
        attempt: Int
    ) {
        guard controller.presentingViewController == nil,
              controller.parent == nil else {
            Logger.shared.breadcrumb(
                "PlaybackCoordinator: host present skipped controller=\(type(of: controller)) alreadyPresented=\(controller.presentingViewController != nil) hasParent=\(controller.parent != nil)"
            )
            return
        }
        var host = presenter
        while let presented = host.presentedViewController,
              !presented.isBeingDismissed {
            host = presented
        }
#if os(iOS)
        // Rotation-closes-player (repeat, many reports): the usual
        // host is the stream-results sheet. A player presented from
        // that adaptive sheet dies with it when UIKit reconfigures
        // or dismisses the sheet for the new size class during
        // rotation, no matter what the player itself does in
        // viewWillTransition/viewDidDisappear. Decouple the player
        // from any sheet host: dismiss the sheet first (the
        // auto-mode path already did this) and present from the
        // controller underneath, so rotation has no sheet to take
        // the player down with. Closing the player returns to the
        // detail page instead of the stream list.
        if host.presentingViewController != nil,
           host.modalPresentationStyle == .pageSheet
            || host.modalPresentationStyle == .formSheet
            || host.modalPresentationStyle == .automatic {
            let underneath = host.presentingViewController
            Logger.shared.breadcrumb(
                "PlaybackCoordinator: dismissing sheet host before player presentation so rotation cannot dismiss the player with it"
            )
            host.dismiss(animated: false) { [weak self] in
                guard let self, let underneath else { return }
                self.presentPlayer(
                    controller,
                    from: underneath,
                    animated: animated,
                    attempt: attempt + 1
                )
            }
            return
        }
        controller.isModalInPresentation = true
#endif
        let hostReady = host.viewIfLoaded?.window != nil
            && !host.isBeingDismissed
            && host.presentedViewController == nil
        guard hostReady else {
            guard attempt < 20 else {
                Logger.shared.log(
                    "PlaybackCoordinator: no attached presenter for player after retries; playback not presented",
                    type: "Error"
                )
                Logger.shared.breadcrumb(
                    "PlaybackCoordinator: host present abandoned after retries controller=\(type(of: controller)); clearing crash marker"
                )
                clearPlaybackCrashMarkerIfCurrentSession()
                invalidateAbandonedTypedTransportForUnpresentedPlayer(controller)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak presenter] in
                guard let self, let presenter else { return }
                self.presentPlayer(controller, from: presenter, animated: animated, attempt: attempt + 1)
            }
            return
        }
        Logger.shared.breadcrumb(
            "PlaybackCoordinator: host present call controller=\(type(of: controller)) animated=\(animated) attempt=\(attempt)"
        )
        host.present(controller, animated: animated) {
            Logger.shared.breadcrumb(
                "PlaybackCoordinator: host present completion controller=\(type(of: controller))"
            )
#if !os(tvOS)
            (controller as? NormalPlayer)?.playAtDefaultSpeed()
#endif
        }
    }

    private func invalidateAbandonedTypedTransportForUnpresentedPlayer(_ controller: UIViewController) {
        presentationHosts.removeObject(forKey: controller)
    }

    private func invalidateAbandonedTypedTransport(_ request: PlaybackRequest) {
        request.launchContext?.ephemeralProxyOwnership?.invalidate()
        guard request.launchContext?.sourceKind == .skyStream else { return }
        MPVHeaderProxy.shared.invalidateSession(for: request.url)
    }

#if !os(tvOS)
    private func makeIOSMPVPlayer(
        for request: PlaybackRequest,
        preStartFallback: PlaybackEngine? = nil,
        isEngineFallback: Bool = false
    ) -> UIViewController {
        let controller = PlayerViewController(
            url: request.url,
            preset: request.preset,
            headers: request.headers,
            subtitles: request.subtitles.isEmpty ? nil : request.subtitles,
            subtitleNames: request.subtitleNames,
            subtitleHeadersByURL: request.subtitleHeadersByURL,
            mediaSelectionIntent: request.mediaSelectionIntent,
            mediaInfo: request.mediaInfo,
            imdbId: request.imdbID
        )
        controller.isAnimeHint = request.isAnime
        controller.isAnimationContentHint = request.isAnimation
        controller.playerTitleOverride = request.title
        controller.servicesSelectionContext = PlayerServicesSelectionContext(request: request)
        controller.originalTMDBSeasonNumber = request.originalTMDBSeasonNumber
        controller.originalTMDBEpisodeNumber = request.originalTMDBEpisodeNumber
        controller.episodePlaybackContext = request.episodePlaybackContext
        controller.playbackLaunchContext = request.launchContext ?? Self.syntheticLaunchContext(for: request)
        controller.retainEphemeralProxyOwnership(request.launchContext?.ephemeralProxyOwnership)
        controller.onRequestNextEpisode = request.onRequestNextEpisode
        controller.onRequestResolvedNextEpisode = request.onRequestResolvedNextEpisode
        controller.localNextEpisodeFallback = request.localNextEpisodeFallback
        controller.onPlaybackStartupFailure = request.onPlaybackStartupFailure
        controller.isCoordinatorEngineFallback = isEngineFallback
        controller.forceHeaderProxyForStartup = isEngineFallback
        if PlaybackExternalAudioTransport.requiresMPV(request.url) {
            controller.externalAudioTransportNotice = PlaybackExternalAudioTransport.mpvReason
        }
        // The phone default (MPV) launch plan has no pre-start fallback,
        // so an MPV startup failure used to be terminal. Arm the same
        // AVPlayer replacement for a plain MPV start too, but never for
        // an engine-fallback MPV (that would loop AVPlayer -> MPV ->
        // AVPlayer) and never when external audio requires MPV.
        let shouldArmAVPlayerFallback = preStartFallback == .avPlayer
            || (preStartFallback == nil
                && !PlaybackExternalAudioTransport.requiresMPV(request.url))
        if shouldArmAVPlayerFallback {
            if preStartFallback == nil {
                Logger.shared.breadcrumb(
                    "PlaybackCoordinator: arming MPV startup fallback to AVPlayer \(Self.breadcrumbOrigin(for: request.url))"
                )
            }
            controller.onAutomaticPlaybackFallback = { [weak controller] report in
                guard let controller else {
                    request.onPlaybackStartupFailure?(report)
                    return
                }
                self.replace(
                    controller,
                    after: report,
                    with: .avPlayer,
                    request: request
                )
            }
        }
        controller.modalPresentationStyle = .fullScreen
        return controller
    }

    private func makeIOSAVPlayer(
        for request: PlaybackRequest,
        preStartFallback: PlaybackEngine? = nil,
        isEngineFallback: Bool = false
    ) -> UIViewController {
        let controller = NormalPlayer()
        controller.configure(with: request)
        controller.isCoordinatorEngineFallback = isEngineFallback
        if preStartFallback == .mpv {
            armMoltenFallback(for: controller, request: request)
        }
        controller.modalPresentationStyle = .fullScreen
        return controller
    }

    func armMoltenFallback(for controller: NormalPlayer, request: PlaybackRequest) {
        controller.automaticallyFallsBackToMolten = true
        controller.onAutomaticPlaybackFallback = { [weak controller] report in
            guard let controller else {
                request.onPlaybackStartupFailure?(report)
                return
            }
            self.replace(
                controller,
                after: report,
                with: .mpv,
                request: request
            )
        }
    }

    func shouldHandOffAVPlayerDirectly(for request: PlaybackRequest) -> Bool {
        Self.isKnownAVPlayerIncompatibleContainer(request.url)
    }

    func handOffAVPlayerToMolten(
        _ controller: NormalPlayer,
        request: PlaybackRequest,
        reason: String
    ) {
        controller.beginPlaybackEngineHandoff()
        let report = PlaybackFailureReport(
            context: request.launchContext ?? Self.syntheticLaunchContext(for: request),
            message: reason,
            isSourceFailure: false
        )
        replace(
            controller,
            after: report,
            with: .mpv,
            request: request
        )
    }

    private func replace(
        _ controller: UIViewController,
        after report: PlaybackFailureReport,
        with fallbackEngine: PlaybackEngine,
        request: PlaybackRequest,
        presentationRetryCount: Int = 0,
        handoffID suppliedHandoffID: UUID? = nil,
        handoffWasEverVisible: Bool = false
    ) {
        if suppliedHandoffID == nil {
            Logger.shared.breadcrumb(
                "PlaybackCoordinator: fallback replace controller=\(type(of: controller)) -> engine=\(fallbackEngine.rawValue) \(Self.breadcrumbOrigin(for: request.url))"
            )
            // The replacement engine is now the one actually being
            // attempted, so the crash marker must name it.
            writePlaybackCrashMarker(engine: fallbackEngine)
        }
        let controllerID = ObjectIdentifier(controller)
        let wasEverVisible = handoffWasEverVisible || Self.hasBeenVisible(controller)
        let handoffID: UUID
        if let suppliedHandoffID {
            guard activeHandoffs[controllerID] == suppliedHandoffID else { return }
            handoffID = suppliedHandoffID
        } else {
            handoffID = UUID()
            activeHandoffs[controllerID] = handoffID
        }

        guard !controller.isBeingDismissed else {
            activeHandoffs.removeValue(forKey: controllerID)
            invalidateAbandonedTypedTransport(request)
            return
        }

        if controller.isBeingPresented {
            if let transitionCoordinator = controller.transitionCoordinator {
                let registered = transitionCoordinator.animate(alongsideTransition: nil) { _ in

                    DispatchQueue.main.async {
                        self.replace(
                            controller,
                            after: report,
                            with: fallbackEngine,
                            request: request,
                            presentationRetryCount: presentationRetryCount + 1,
                            handoffID: handoffID,
                            handoffWasEverVisible: wasEverVisible
                        )
                    }
                }
                if registered { return }
            }
            guard presentationRetryCount < 40 else {
                failHandoff(
                    controller,
                    controllerID: controllerID,
                    handoffID: handoffID,
                    report: report,
                    request: request,
                    wasEverVisible: wasEverVisible
                )
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self.replace(
                    controller,
                    after: report,
                    with: fallbackEngine,
                    request: request,
                    presentationRetryCount: presentationRetryCount + 1,
                    handoffID: handoffID,
                    handoffWasEverVisible: wasEverVisible
                )
            }
            return
        }

        if let child = controller.presentedViewController {
            if !child.isBeingDismissed {
                child.dismiss(animated: false)
            }
            guard presentationRetryCount < 120 else {
                failHandoff(
                    controller,
                    controllerID: controllerID,
                    handoffID: handoffID,
                    report: report,
                    request: request,
                    wasEverVisible: wasEverVisible
                )
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self.replace(
                    controller,
                    after: report,
                    with: fallbackEngine,
                    request: request,
                    presentationRetryCount: presentationRetryCount + 1,
                    handoffID: handoffID,
                    handoffWasEverVisible: wasEverVisible
                )
            }
            return
        }

        guard let presenter = controller.presentingViewController else {
            if presentationRetryCount < 40 {

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    self.replace(
                        controller,
                        after: report,
                        with: fallbackEngine,
                        request: request,
                        presentationRetryCount: presentationRetryCount + 1,
                        handoffID: handoffID,
                        handoffWasEverVisible: wasEverVisible
                    )
                }
                return
            }
            if let presentationHost = presentationHosts.object(forKey: controller),
               !presentationHost.isBeingDismissed,
               presentationHost.viewIfLoaded?.window != nil,
               presentationHost.presentedViewController == nil,
               let replacement = makeReplacementController(
                    for: fallbackEngine,
                    request: request
               ) {
                activeHandoffs.removeValue(forKey: controllerID)
                presentationHosts.removeObject(forKey: controller)
                replacement.modalPresentationStyle = .fullScreen
                presentationHosts.setObject(presentationHost, forKey: replacement)
                Logger.shared.log(
                    "PlaybackCoordinator: primary player never attached; presenting the same request with \(fallbackEngine.displayName)",
                    type: "Player"
                )
                Logger.shared.breadcrumb(
                    "PlaybackCoordinator: fallback replace presenting replacement=\(type(of: replacement)) engine=\(fallbackEngine.rawValue)"
                )
                presentationHost.present(replacement, animated: false) {
                    Logger.shared.breadcrumb(
                        "PlaybackCoordinator: fallback replace present completion replacement=\(type(of: replacement))"
                    )
                    (replacement as? NormalPlayer)?.playAtDefaultSpeed()
                }
                return
            }
            failHandoff(
                controller,
                controllerID: controllerID,
                handoffID: handoffID,
                report: report,
                request: request,
                wasEverVisible: wasEverVisible
            )
            return
        }
        guard !presenter.isBeingDismissed,
              presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController === controller else {
            failHandoff(
                controller,
                controllerID: controllerID,
                handoffID: handoffID,
                report: report,
                request: request,
                wasEverVisible: wasEverVisible
            )
            return
        }
        guard let replacement = makeReplacementController(
            for: fallbackEngine,
            request: request
        ) else {
            activeHandoffs.removeValue(forKey: controllerID)
            invalidateAbandonedTypedTransport(request)
            request.onPlaybackStartupFailure?(report)
            return
        }
        replacement.modalPresentationStyle = .fullScreen
        presentationHosts.setObject(presenter, forKey: replacement)
        Logger.shared.log(
            "PlaybackCoordinator: \(type(of: controller)) failed before playback; retrying the same request with \(fallbackEngine.displayName)",
            type: "Player"
        )
        controller.dismiss(animated: false) {
            guard self.activeHandoffs[controllerID] == handoffID else { return }
            self.activeHandoffs.removeValue(forKey: controllerID)
            self.presentationHosts.removeObject(forKey: controller)
            guard !presenter.isBeingDismissed,
                  presenter.viewIfLoaded?.window != nil,
                  presenter.presentedViewController == nil else {

                self.invalidateAbandonedTypedTransport(request)
                return
            }
            Logger.shared.breadcrumb(
                "PlaybackCoordinator: fallback replace presenting replacement=\(type(of: replacement)) engine=\(fallbackEngine.rawValue)"
            )
            presenter.present(replacement, animated: false) {
                Logger.shared.breadcrumb(
                    "PlaybackCoordinator: fallback replace present completion replacement=\(type(of: replacement))"
                )
                (replacement as? NormalPlayer)?.playAtDefaultSpeed()
            }
        }
    }

    private func makeReplacementController(
        for fallbackEngine: PlaybackEngine,
        request: PlaybackRequest
    ) -> UIViewController? {
        if fallbackEngine == .avPlayer, PlaybackExternalAudioTransport.requiresMPV(request.url) { return nil }
        switch fallbackEngine {
        case .mpv:
            return makeIOSMPVPlayer(for: request, isEngineFallback: true)
        case .avPlayer:
            return makeIOSAVPlayer(for: request, isEngineFallback: true)
        case .automatic:
            return nil
        }
    }

    private func failHandoff(
        _ controller: UIViewController,
        controllerID: ObjectIdentifier,
        handoffID: UUID,
        report: PlaybackFailureReport,
        request: PlaybackRequest,
        wasEverVisible: Bool
    ) {
        guard activeHandoffs[controllerID] == handoffID else { return }
        activeHandoffs.removeValue(forKey: controllerID)
        presentationHosts.removeObject(forKey: controller)
        invalidateAbandonedTypedTransport(request)
        guard !controller.isBeingDismissed else { return }
        guard controller.viewIfLoaded?.window != nil else {

            if !wasEverVisible, !Self.hasBeenVisible(controller) {
                request.onPlaybackStartupFailure?(report)
            }
            return
        }
        if let player = controller as? PlayerViewController {
            player.playbackEngineHandoffDidFail(report)
        } else if let player = controller as? NormalPlayer {
            player.playbackEngineHandoffDidFail(report)
        } else {
            request.onPlaybackStartupFailure?(report)
        }
    }

    private static func hasBeenVisible(_ controller: UIViewController) -> Bool {
        if controller.viewIfLoaded?.window != nil { return true }
        if let player = controller as? PlayerViewController {
            return player.playbackHandoffHasAppeared
        }
        if let player = controller as? NormalPlayer {
            return player.playbackHandoffHasAppeared
        }
        return false
    }

    private static func syntheticLaunchContext(for request: PlaybackRequest) -> PlaybackLaunchContext {
        PlaybackLaunchContext(
            sourceId: request.url.isFileURL ? "local-playback" : "direct-playback",
            sourceName: request.url.isFileURL ? "Downloaded Media" : "Direct Stream",
            sourceKind: .service,
            autoMode: false,
            streamURL: request.url.absoluteString,
            headers: request.headers,
            subtitles: request.subtitles,
            subtitleNames: request.subtitleNames,
            subtitleHeadersByURL: request.subtitleHeadersByURL,
            headersDroppedBySanitizer: ServiceStreamHeaderSanitizerLedger.shared
                .droppedKeys(for: request.url.absoluteString),
            retryCount: 0
        )
    }

    private static func isKnownAVPlayerIncompatibleContainer(_ url: URL) -> Bool {
        ["avi", "flv", "mkv", "mpd", "webm", "wmv"].contains(url.pathExtension.lowercased())
    }
#endif

    /// Prefer the native system audio path for streams explicitly
    /// labelled Dolby Atmos when they use an AVPlayer-compatible
    /// container. MPV remains the fallback if AVPlayer cannot start.
    private static func shouldPreferAVPlayerForDolbyAtmos(
        request: PlaybackRequest,
        effectiveEngine: PlaybackEngine
    ) -> Bool {
        guard effectiveEngine != .avPlayer,
              request.launchContext?.sourceKind != .skyStream,
              !PlaybackExternalAudioTransport.requiresMPV(request.url),
              request.externalAudioTracks.isEmpty,
              ["m3u8", "mp4", "mov", "m4v"].contains(request.url.pathExtension.lowercased())
        else { return false }
        let persistedEngine = ProfileSettingsStore.active.string(forKey: PlaybackEngine.defaultsKey)
        guard persistedEngine == nil || persistedEngine == PlaybackEngine.automatic.rawValue
        else { return false }
        let hintText = [
            request.launchContext?.streamName ?? "",
            request.url.lastPathComponent
        ].joined(separator: " ").lowercased()
        let tokens = Set(hintText.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty })
        return tokens.contains("atmos")
            || hintText.contains("dolby atmos")
            || hintText.contains("eac3-joc")
            || hintText.contains("ec-3-joc")
    }

    /// Whether this stream should start in AVPlayer because it is
    /// signalled as Dolby Vision in a container AVPlayer can play
    /// (HLS/MP4/MOV/M4V). The signal is only a routing hint from
    /// the stream name / file name — it is never shown as a Dolby
    /// Vision label, which comes from real track metadata in the
    /// player. An explicit user choice of MPV is respected, as is
    /// the SkyStream MPV policy and external-audio MPV requirement.
    private static func shouldPreferAVPlayerForDolbyVision(
        request: PlaybackRequest,
        effectiveEngine: PlaybackEngine
    ) -> Bool {
        guard effectiveEngine != .avPlayer,
              request.launchContext?.sourceKind != .skyStream,
              !PlaybackExternalAudioTransport.requiresMPV(request.url),
              request.externalAudioTracks.isEmpty,
              ["m3u8", "mp4", "mov", "m4v"].contains(request.url.pathExtension.lowercased())
        else { return false }
        // Respect an explicit MPV selection; only the default /
        // automatic choice is rerouted for Dolby Vision.
        let persistedEngine = ProfileSettingsStore.active.string(forKey: PlaybackEngine.defaultsKey)
        guard persistedEngine == nil || persistedEngine == PlaybackEngine.automatic.rawValue
        else { return false }
        let hintText = [
            request.launchContext?.streamName ?? "",
            request.url.lastPathComponent
        ].joined(separator: " ").lowercased()
        let tokens = Set(hintText.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty })
        if tokens.contains("dvhe") || tokens.contains("dvh1")
            || tokens.contains("dovi") || tokens.contains("dv") {
            return true
        }
        return hintText.contains("dolby vision") || hintText.contains("dolby-vision")
    }
}

/// Pandora playback-failure card, shared by every player surface
/// (MPV, AVPlayer, TV). It deliberately shows only "Playback
/// Failed" with Cancel / Retry: the raw stream URL and error text
/// are never shown to the user (they can carry signed URLs and
/// tokens); the detail goes to the logger only, which is gated by
/// the user's logger setting and redacts URLs. Presented
/// over-full-screen from the player itself, so it works when the
/// player is topmost and survives rotation (centred card, safe-area
/// constraints, no orientation override).
@MainActor
final class PandoraPlaybackFailureViewController: UIViewController {
    private let onRetry: () -> Void
    private let onCancel: () -> Void
    private var didChooseAction = false
    private let retryButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)

    init(
        logDetail: String?,
        onRetry: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.onRetry = onRetry
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
        isModalInPresentation = true
        if let logDetail, !logDetail.isEmpty {
            // Logger.log is a no-op when the logger is disabled and
            // redacts URLs/tokens when it is enabled.
            Logger.shared.log("Playback failed: \(logDetail)", type: "Player")
        }
    }

    required init?(coder: NSCoder) { return nil }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        [retryButton]
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.45)

        let gold = UIColor(red: 0.85, green: 0.69, blue: 0.42, alpha: 1.0)
        let cream = UIColor(red: 0.98, green: 0.94, blue: 0.86, alpha: 1.0)
        let indigo = UIColor(red: 0.10, green: 0.11, blue: 0.24, alpha: 1.0)

        // Real liquid glass with the Pandora gold lining, matching
        // the player chrome; blur material before iOS/tvOS 26.
        let card = UIVisualEffectView(effect: nil)
        if #available(iOS 26.0, tvOS 26.0, *) {
            let effect = UIGlassEffect(style: .clear)
            effect.isInteractive = false
            effect.tintColor = indigo.withAlphaComponent(0.35)
            card.effect = effect
        } else {
            card.effect = UIBlurEffect(style: .systemThinMaterialDark)
        }
        card.clipsToBounds = true
        card.layer.cornerRadius = 24
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1
        card.layer.borderColor = gold.withAlphaComponent(0.65).cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        let titleLabel = UILabel()
        titleLabel.text = "Playback Failed"
        titleLabel.font = UIFont(name: "Georgia", size: 20)
            ?? .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textColor = cream
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        titleLabel.accessibilityTraits = .header

        configure(cancelButton, title: "Cancel", gold: gold, cream: cream, prominent: false)
        configure(retryButton, title: "Retry", gold: gold, cream: cream, prominent: true)
        cancelButton.addAction(UIAction { [weak self] _ in self?.choose(cancel: true) },
                               for: .primaryActionTriggered)
        retryButton.addAction(UIAction { [weak self] _ in self?.choose(cancel: false) },
                              for: .primaryActionTriggered)

        let buttonStack = UIStackView(arrangedSubviews: [cancelButton, retryButton])
        buttonStack.axis = .horizontal
        buttonStack.alignment = .fill
        buttonStack.distribution = .fillEqually
        buttonStack.spacing = 14

        let contentStack = UIStackView(arrangedSubviews: [titleLabel, buttonStack])
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = 22
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor,
                                        constant: -48),
            card.widthAnchor.constraint(greaterThanOrEqualToConstant: 280),
            contentStack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor,
                                                  constant: 28),
            contentStack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor,
                                                   constant: -28),
            contentStack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 26),
            contentStack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor,
                                                  constant: -26),
            cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        ])
    }

    private func configure(
        _ button: UIButton,
        title: String,
        gold: UIColor,
        cream: UIColor,
        prominent: Bool
    ) {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont(name: "Georgia", size: 16)
                ?? .systemFont(ofSize: 16, weight: .semibold)
            return attributes
        }
        configuration.baseForegroundColor = prominent ? gold : cream
        configuration.background.backgroundColor = prominent
            ? gold.withAlphaComponent(0.20)
            : UIColor.white.withAlphaComponent(0.08)
        configuration.background.cornerRadius = 14
        configuration.background.strokeColor = gold.withAlphaComponent(prominent ? 0.85 : 0.40)
        configuration.background.strokeWidth = 1
        configuration.contentInsets = NSDirectionalEdgeInsets(
            top: 12, leading: 20, bottom: 12, trailing: 20
        )
        button.configuration = configuration
        button.accessibilityLabel = title
    }

    private func choose(cancel: Bool) {
        guard !didChooseAction else { return }
        didChooseAction = true
        let action = cancel ? onCancel : onRetry
        // Dismiss first so Retry reloads / Cancel closes the player
        // underneath without this card still covering it.
        dismiss(animated: true) { action() }
    }
}

@MainActor
private final class PlaybackPreparationFailureViewController: UIViewController {
    private let request: PlaybackRequest
    private let failure: Error
    private var didReport = false

    init(request: PlaybackRequest, error: Error) {
        self.request = request
        failure = error
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        // Never show the raw error (it can contain the stream URL);
        // it is logged only, gated by the logger setting.
        Logger.shared.log("Playback preparation failed: \(failure.localizedDescription)", type: "Player")
        let label = UILabel()
        label.text = "Playback Failed"
        label.textColor = .white
        label.numberOfLines = 0
        label.textAlignment = .center
        let close = UIButton(type: .system)
        close.setTitle("Cancel", for: .normal)
        close.addTarget(self, action: #selector(closePlayback), for: .primaryActionTriggered)
        let retry = UIButton(type: .system)
        retry.setTitle("Retry", for: .normal)
        retry.addTarget(self, action: #selector(retryPlayback), for: .primaryActionTriggered)
        let stack = UIStackView(arrangedSubviews: [label, retry, close])
        stack.axis = .vertical
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 40),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -40)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didReport else { return }
        didReport = true
        if let context = request.launchContext, let callback = request.onPlaybackStartupFailure {
            let sourceFailure = (failure as? PlaybackExternalAudioTransport.Failure) == .invalidSource
            let report = PlaybackFailureReport(context: context, message: failure.localizedDescription, isSourceFailure: sourceFailure)
            if context.autoMode, presentingViewController != nil {
                dismiss(animated: true) { callback(report) }
            } else {
                callback(report)
            }
        }
    }

    @objc private func closePlayback() { dismiss(animated: true) }

    @objc private func retryPlayback() {
        // Re-present the same request from the controller underneath
        // once this failure screen is gone.
        let presenter = presentingViewController
        let request = request
        dismiss(animated: true) {
            guard let presenter, presenter.viewIfLoaded?.window != nil else { return }
            PlaybackCoordinator.shared.present(request, from: presenter)
        }
    }
}

#if os(tvOS)

@MainActor
final class TVPlaybackViewController: UIViewController {
#if DEBUG
    var startsPlaybackAutomatically = true
#endif
    private let request: PlaybackRequest
    private let requestedEngine: PlaybackEngine
    private var activeChild: UIViewController?
    private var mpvController: TVMPVPlayerViewController?
    private var avPlayerController: AVPlayerViewController?

    private var pictureInPictureSessionRetainer: TVPlaybackViewController?
    private var isPictureInPictureActiveOrStarting = false
    private var hasViewDisappeared = false
    private var avPlayerResourceLoader: AVPlayerResourceLoader?
    private var avExternalSubtitleController: TVAVPlayerExternalSubtitleController?
    private var avMediaSelectionTask: Task<Void, Never>?
    private var avPlayerStatusObservation: NSKeyValueObservation?
    private var avPlayerTimeControlObservation: NSKeyValueObservation?
    private var avPlayerTimeObserver: Any?
    private var avPlayerEndToken: NSObjectProtocol?
    private var avPlayerTimeJumpToken: NSObjectProtocol?
    private var hasAttemptedAutomaticFallback = false
    private var hasBegunPlaybackLease = false
    private var hasEndedPlaybackLease = false
    private var hasFinalizedPlayback = false
    private var ephemeralProxySessionLease: PlaybackProxySessionOwnership.Lease?
    private let playerInterfaceCoverageIdentifier = UUID().uuidString
    private var playbackDidStart = false
    private var currentPosition: Double = 0
    private var currentDuration: Double = 0
    private var lastProgressPersistAt: CFTimeInterval = 0
    private var nextEpisodeState: TVNextEpisodeState = .watching
    private var nextEpisodeResolutionTask: Task<Void, Never>?
    private var naturalEndResolutionTimeoutTask: Task<Void, Never>?
    private var nextEpisodeResolution: NextEpisodeResolution?
    private var autoplayWasCancelledAtEnd = false
    private var didReachNaturalPlaybackEnd = false
    private var wasPlayingBeforeNextEpisodePrompt = false
    private var isTransitioningToNextEpisode = false
    private var hasPreparedAVPlayerItem = false
    private var skipSegmentFetchTask: Task<Void, Never>?
    private var didRequestSkipSegments = false
    private var skipSegments: [SkipSegment] = []
    private var activeSkipSegment: SkipSegment?
    private var autoSkippedSegmentKeys = Set<String>()

    private let playbackProfileAuthority: (
        owner: UUID,
        progress: ProgressManager.ProfileMutationAuthority?
    ) = {
        let owner = ProfileManager.shared.activeProfileID
        return (
            owner,
            ProgressManager.shared.profileMutationAuthority(requiredOwner: owner)
        )
    }()
    private var playbackOwnerProfileID: UUID { playbackProfileAuthority.owner }
    private var activeProfileWillChangeCancellable: AnyCancellable?
    private var didReportAbandonedProgressWrite = false

    private let skipSegmentButton = UIButton(type: .system)
    private let nextEpisodeOverlay = UIView()
    private let nextEpisodeCard = UIView()
    private let nextEpisodeTitleLabel = UILabel()
    private let nextEpisodeMessageLabel = UILabel()
    private let nextEpisodeButtonStack = UIStackView()
    private var nextEpisodeCardCenterConstraints: [NSLayoutConstraint] = []
    private var nextEpisodeCardCornerConstraints: [NSLayoutConstraint] = []
    private let playNextEpisodeButton = UIButton(type: .system)
    private let keepWatchingButton = UIButton(type: .system)
    private lazy var nextEpisodeBackGesture: UITapGestureRecognizer = {
        let gesture = UITapGestureRecognizer(target: self, action: #selector(handleNextEpisodeBack))
        gesture.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        gesture.isEnabled = false
        return gesture
    }()

    init(request: PlaybackRequest, requestedEngine: PlaybackEngine) {
        self.request = request
        self.requestedEngine = PlaybackEngine.supportedSelection(
            TypedPluginPlaybackEnginePolicy.effectiveEngine(
                requested: requestedEngine,
                sourceKind: request.launchContext?.sourceKind
            ),
            deviceFamily: .television
        )
        super.init(nibName: nil, bundle: nil)
        ephemeralProxySessionLease = request.launchContext?
            .ephemeralProxyOwnership?
            .acquireLease()
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureSkipSegmentButton()
        configureNextEpisodeOverlay()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleCurrentUserBoundary),
            name: .mediaStateWillChangeCurrentUser,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleActiveProfileChange),
            name: .activeProfileDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleApplicationWillTerminate),
            name: UIApplication.willTerminateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(cancelAutoplayForSceneDeactivation(_:)),
            name: UIScene.willDeactivateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(cancelAutoplayForApplicationDeactivation),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        activeProfileWillChangeCancellable = ProfileManager.shared.$activeProfileID
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] incomingProfileID in
                self?.handleActiveProfileWillChange(to: incomingProfileID)
            }
        resolveNextEpisodeIfNeeded()
        switch requestedEngine {
        case .avPlayer:
            startAVPlayer(reason: "selected", selectionIntent: request.mediaSelectionIntent)
        case .mpv:
            startMPV(allowsAutomaticFallback: false)
        case .automatic:
            startMPV(allowsAutomaticFallback: true)
        }
    }

    deinit {
        ephemeralProxySessionLease?.release()
        if MediaStatePlaybackLeaseLifecyclePolicy.shouldEnd(
            hasBegunLease: hasBegunPlaybackLease,
            hasEndedLease: hasEndedPlaybackLease
        ) {
            MediaStatePlaybackLease.end()
        }
        NotificationCenter.default.removeObserver(
            self,
            name: .mediaStateWillChangeCurrentUser,
            object: nil
        )
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        if !nextEpisodeOverlay.isHidden {
            return [playNextEpisodeButton]
        }
        if let activeChild {
            return [activeChild]
        }
        return super.preferredFocusEnvironments
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .menu }),
              nextEpisodeOverlay.isHidden else {
            super.pressesBegan(presses, with: event)
            return
        }
        if let mpvController {
            mpvController.handleBackPress()
            return
        }
        guard avPlayerController != nil, presentedViewController == nil else {
            super.pressesBegan(presses, with: event)
            return
        }
        dismissPlayback()
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard mpvController != nil else {
            super.pressesEnded(presses, with: event)
            return
        }
        let remaining = Set(presses.filter { $0.type != .menu })
        guard !remaining.isEmpty else { return }
        super.pressesEnded(remaining, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard mpvController != nil else {
            super.pressesCancelled(presses, with: event)
            return
        }
        let remaining = Set(presses.filter { $0.type != .menu })
        guard !remaining.isEmpty else { return }
        super.pressesCancelled(remaining, with: event)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasViewDisappeared = false
        postPlayerInterfaceCoverage(covered: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed || navigationController?.isBeingDismissed == true || view.window == nil else { return }
        postPlayerInterfaceCoverage(covered: false)
        hasViewDisappeared = true
        if isPictureInPictureActiveOrStarting {

            Logger.shared.log(
                "[TVPlayback] deferring finalization to the Picture in Picture window",
                type: "Player"
            )
            return
        }
        finalizePlaybackIfNeeded()
    }

    private func postPlayerInterfaceCoverage(covered: Bool) {
        NotificationCenter.default.post(
            name: .playerInterfaceCoverageDidChange,
            object: self,
            userInfo: PlayerInterfaceCoverageNotification.userInfo(
                covered: covered,
                playerIdentifier: playerInterfaceCoverageIdentifier,

                sceneSessionIdentifier: nil
            )
        )
    }

    private func startMPV(allowsAutomaticFallback: Bool) {
        guard MPVTVRenderer.isAvailable else {
            if allowsAutomaticFallback {
                fallbackToAVPlayer(reason: "The MPV Metal renderer is unavailable.")
            } else {
                showTerminalError(
                    "The MPV Metal renderer is unavailable on this Apple TV.",
                    isSourceFailure: false
                )
            }
            return
        }

        isModalInPresentation = true
        let controller = TVMPVPlayerViewController(request: request)
        controller.onFirstFrame = { [weak self] in
            guard let self else { return }
            self.playbackDidStart = true
            self.beginPlaybackLeaseIfNeeded()
        }
        controller.onPlaybackInteraction = { [weak self] in
            guard let self, self.didReachNaturalPlaybackEnd else { return }
            self.autoplayWasCancelledAtEnd = true
        }
        controller.onPlaybackEnd = { [weak self, weak controller] in
            guard let self, let controller, self.mpvController === controller,
                  !self.hasFinalizedPlayback else { return }
            self.handleNaturalPlaybackEnd()
        }
        controller.onProgress = { [weak self] position, duration, isPlaying in
            self?.handlePlaybackProgress(position: position, duration: duration, isPlaying: isPlaying)
        }
        controller.onStartupFailure = { [weak self] message in
            guard let self else { return }
            guard self.request.launchContext?.sourceKind != .skyStream,
                  !PlaybackExternalAudioTransport.requiresMPV(self.request.url) else {
                self.showTerminalError(message)
                return
            }
            let decision = PlaybackFallbackPolicy.decision(
                requestedEngine: self.requestedEngine,
                playbackDidStart: self.playbackDidStart,
                hasAttemptedAutomaticFallback: self.hasAttemptedAutomaticFallback
            )
            if allowsAutomaticFallback, decision == .retryAutomaticallyWithAVPlayer {
                self.fallbackToAVPlayer(reason: message)
            } else if decision == .offerManualAVPlayerRetry {
                self.showMPVFailure(message)
            } else {
                self.showTerminalError(message)
            }
        }
        controller.onRetryWithAVPlayer = { [weak self] message in
            self?.fallbackToAVPlayer(reason: message)
        }
        controller.onDismiss = { [weak self] in self?.dismissPlayback() }
        mpvController = controller
        install(controller, animated: false)
#if DEBUG
        guard startsPlaybackAutomatically else { return }
#endif
        controller.startPlayback()
    }

    private func fallbackToAVPlayer(reason: String) {
        guard request.launchContext?.sourceKind != .skyStream,
              !PlaybackExternalAudioTransport.requiresMPV(request.url) else {
            showTerminalError(reason)
            return
        }
        guard requestedEngine == .automatic || mpvController != nil else { return }
        if requestedEngine == .automatic {
            guard !hasAttemptedAutomaticFallback else {
                showTerminalError(reason)
                return
            }
            hasAttemptedAutomaticFallback = true
        }
        let selectionIntent = mpvController?.avPlayerFallbackSelectionIntent()
            ?? request.mediaSelectionIntent
        mpvController?.stopPlayback()
        mpvController = nil
        Logger.shared.log("[TVPlayback] retrying with AVPlayer reason=\(reason)", type: "Player")
        startAVPlayer(reason: reason, selectionIntent: selectionIntent)
    }

    private func startAVPlayer(
        reason: String,
        selectionIntent: PlaybackMediaSelectionIntent
    ) {
        isModalInPresentation = false
        avPlayerStatusObservation?.invalidate()
        avPlayerStatusObservation = nil
        avPlayerTimeControlObservation?.invalidate()
        avPlayerTimeControlObservation = nil
        removeAVPlayerTimeObserver()
        avMediaSelectionTask?.cancel()
        avMediaSelectionTask = nil
        avExternalSubtitleController?.invalidate()
        avExternalSubtitleController = nil
        hasPreparedAVPlayerItem = false
        if let avPlayerEndToken {
            NotificationCenter.default.removeObserver(avPlayerEndToken)
            self.avPlayerEndToken = nil
        }
        if let avPlayerTimeJumpToken {
            NotificationCenter.default.removeObserver(avPlayerTimeJumpToken)
            self.avPlayerTimeJumpToken = nil
        }
        avPlayerResourceLoader?.invalidate()
        let backedItem = AVPlayerResourceLoader.makeItem(url: request.url, headers: request.headers)
        avPlayerResourceLoader = backedItem.loader
        let item = backedItem.item
        item.appliesPerFrameHDRDisplayMetadata = true
        item.allowedAudioSpatializationFormats = .monoStereoAndMultichannel
        item.textStyleRules = PlayerSubtitleAppearance().avTextStyleRules
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.defaultRate = resolvedAVPlayerRate()

        let controller = AVPlayerViewController()
        controller.player = player
        controller.delegate = self
        controller.showsPlaybackControls = true
        let pictureInPictureEnabled = ProfileSettingsStore.active.object(
            forKey: "mpvPictureInPictureEnabled"
        ) as? Bool ?? true
        controller.allowsPictureInPicturePlayback = pictureInPictureEnabled
            && AVPictureInPictureController.isPictureInPictureSupported()
        controller.appliesPreferredDisplayCriteriaAutomatically = true
        let seekInterval = ProfileSettingsStore.active.double(forKey: "playerDoubleTapSeekSeconds")
        let normalizedSeekInterval = seekInterval > 0 ? min(max(seekInterval, 5), 60) : 10
        let remoteCommands = MPRemoteCommandCenter.shared()
        remoteCommands.skipForwardCommand.preferredIntervals = [NSNumber(value: normalizedSeekInterval)]
        remoteCommands.skipBackwardCommand.preferredIntervals = [NSNumber(value: normalizedSeekInterval)]
        let externalSubtitles = TVAVPlayerExternalSubtitleController(
            request: request,
            selectionIntent: selectionIntent,
            playerViewController: controller
        )
        externalSubtitles.onSelectionChanged = { [weak self, weak item, weak externalSubtitles] _ in
            guard let self, let item else { return }
            Task { @MainActor in
                await AVPlayerMediaSelectionAdapter.applySubtitleIntent(
                    selectionIntent,
                    to: item,
                    externalSubtitleSelected: false,
                    currentExternalSubtitleSelection: { externalSubtitles?.hasSelection == true },
                    isStillCurrent: { self.avPlayerController?.player?.currentItem === item }
                )
            }
        }
        avExternalSubtitleController = externalSubtitles
        avPlayerController = controller

        avPlayerStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self, weak item] _, _ in
            Task { @MainActor in
                guard let self, let item else { return }
                switch item.status {
                case .readyToPlay:
                    guard !self.hasPreparedAVPlayerItem else { return }
                    self.hasPreparedAVPlayerItem = true
                    self.avMediaSelectionTask?.cancel()
                    self.avMediaSelectionTask = Task { @MainActor [weak self, weak item] in
                        guard let self, let item else { return }
                        await AVPlayerMediaSelectionAdapter.apply(
                            selectionIntent,
                            to: item,
                            externalSubtitleSelected: false,
                            currentExternalSubtitleSelection: { externalSubtitles.hasSelection },
                            isStillCurrent: { self.avPlayerController?.player?.currentItem === item }
                        )
                        guard !Task.isCancelled,
                              self.avPlayerController?.player?.currentItem === item else { return }
                        let playbackRate = self.resolvedAVPlayerRate()
                        player.defaultRate = playbackRate
                        let resume = self.currentPosition > 0
                            ? self.currentPosition
                            : self.resolvedResumePosition()
                        if let resume {
                            player.seek(to: CMTime(seconds: resume, preferredTimescale: 600)) { _ in
                                player.playImmediately(atRate: playbackRate)
                            }
                        } else {
                            player.playImmediately(atRate: playbackRate)
                        }
                    }
                case .failed:
                    self.showTerminalError(item.error?.localizedDescription ?? "AVPlayer could not play this stream.")
                default:
                    break
                }
            }
        }
        avPlayerTimeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self else { return }
                if player.timeControlStatus == .playing {
                    self.playbackDidStart = true
                    self.beginPlaybackLeaseIfNeeded()
                }
            }
        }
        avPlayerTimeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self, weak item] time in
            Task { @MainActor in
                guard let self, let item else { return }
                let duration = item.duration.seconds
                guard time.seconds.isFinite, duration.isFinite, duration > 0 else { return }
                if time.seconds > 0.1 {
                    self.playbackDidStart = true
                    self.beginPlaybackLeaseIfNeeded()
                }
                self.handlePlaybackProgress(
                    position: time.seconds,
                    duration: duration,
                    isPlaying: player.timeControlStatus == .playing
                )
                self.avExternalSubtitleController?.update(time: time.seconds)
            }
        }
        avPlayerTimeJumpToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemTimeJumped,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item,
                      self.avPlayerController?.player?.currentItem === item,
                      self.didReachNaturalPlaybackEnd else { return }
                self.autoplayWasCancelledAtEnd = true
            }
        }
        avPlayerEndToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item,
                      self.avPlayerController?.player?.currentItem === item,
                      !self.hasFinalizedPlayback else { return }
                self.handlePlaybackProgress(
                    position: item.currentTime().seconds,
                    duration: item.duration.seconds,
                    isPlaying: false
                )
                self.handleNaturalPlaybackEnd()
            }
        }

        Logger.shared.log("[TVPlayback] starting AVPlayer reason=\(reason)", type: "Player")
        install(controller, animated: activeChild != nil)
    }

    private func install(_ controller: UIViewController, animated: Bool) {
        let previous = activeChild
        previous?.willMove(toParent: nil)

        addChild(controller)
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(controller.view)
        NSLayoutConstraint.activate([
            controller.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            controller.view.topAnchor.constraint(equalTo: view.topAnchor),
            controller.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        controller.didMove(toParent: self)
        activeChild = controller
        view.bringSubviewToFront(skipSegmentButton)
        view.bringSubviewToFront(nextEpisodeOverlay)

        let removePrevious = {
            previous?.view.removeFromSuperview()
            previous?.removeFromParent()
        }
        guard animated, let previous else { removePrevious(); return }
        controller.view.alpha = 0
        UIView.animate(withDuration: 0.25, animations: {
            controller.view.alpha = 1
            previous.view.alpha = 0
        }, completion: { _ in removePrevious() })
    }

    private func configureNextEpisodeOverlay() {
        nextEpisodeOverlay.translatesAutoresizingMaskIntoConstraints = false
        nextEpisodeOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        nextEpisodeOverlay.isHidden = true
        nextEpisodeOverlay.accessibilityViewIsModal = false
        view.addSubview(nextEpisodeOverlay)
        view.addGestureRecognizer(nextEpisodeBackGesture)

        nextEpisodeCard.translatesAutoresizingMaskIntoConstraints = false
        nextEpisodeCard.backgroundColor = UIColor(white: 0.10, alpha: 0.97)
        nextEpisodeCard.layer.cornerRadius = 34
        nextEpisodeCard.layer.cornerCurve = .continuous
        nextEpisodeOverlay.addSubview(nextEpisodeCard)

        nextEpisodeTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        nextEpisodeTitleLabel.text = "Next Episode"
        nextEpisodeTitleLabel.textColor = .white
        nextEpisodeTitleLabel.font = .systemFont(ofSize: 46, weight: .bold)
        nextEpisodeTitleLabel.textAlignment = .center
        nextEpisodeTitleLabel.accessibilityTraits = .header

        nextEpisodeMessageLabel.translatesAutoresizingMaskIntoConstraints = false
        nextEpisodeMessageLabel.textColor = UIColor.white.withAlphaComponent(0.78)
        nextEpisodeMessageLabel.font = .systemFont(ofSize: 27, weight: .regular)
        nextEpisodeMessageLabel.textAlignment = .center
        nextEpisodeMessageLabel.numberOfLines = 2

        var playConfiguration = UIButton.Configuration.borderedProminent()
        playConfiguration.title = "Play Next Episode"
        playConfiguration.image = UIImage(systemName: "forward.end.fill")
        playConfiguration.imagePadding = 14
        playConfiguration.cornerStyle = .large
        playNextEpisodeButton.configuration = playConfiguration
        playNextEpisodeButton.translatesAutoresizingMaskIntoConstraints = false
        playNextEpisodeButton.accessibilityHint = "Closes this player, then opens the next episode."
        playNextEpisodeButton.addAction(UIAction { [weak self] _ in
            self?.applyNextEpisodeEvent(.playNext)
        }, for: .primaryActionTriggered)

        var keepConfiguration = UIButton.Configuration.bordered()
        keepConfiguration.title = "Keep Watching"
        keepConfiguration.cornerStyle = .large
        keepWatchingButton.configuration = keepConfiguration
        keepWatchingButton.translatesAutoresizingMaskIntoConstraints = false
        keepWatchingButton.accessibilityHint = "Returns to the current episode without opening the next one."
        keepWatchingButton.addAction(UIAction { [weak self] _ in
            self?.applyNextEpisodeEvent(.keepWatching)
        }, for: .primaryActionTriggered)

        [playNextEpisodeButton, keepWatchingButton].forEach(nextEpisodeButtonStack.addArrangedSubview)
        nextEpisodeButtonStack.translatesAutoresizingMaskIntoConstraints = false
        nextEpisodeButtonStack.axis = .horizontal
        nextEpisodeButtonStack.alignment = .fill
        nextEpisodeButtonStack.distribution = .fillEqually
        nextEpisodeButtonStack.spacing = 34

        let contentStack = UIStackView(arrangedSubviews: [
            nextEpisodeTitleLabel,
            nextEpisodeMessageLabel,
            nextEpisodeButtonStack
        ])
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = 24
        contentStack.setCustomSpacing(40, after: nextEpisodeMessageLabel)
        nextEpisodeCard.addSubview(contentStack)

        nextEpisodeCardCenterConstraints = [
            nextEpisodeCard.centerXAnchor.constraint(equalTo: nextEpisodeOverlay.centerXAnchor),
            nextEpisodeCard.centerYAnchor.constraint(equalTo: nextEpisodeOverlay.centerYAnchor),
            nextEpisodeCard.widthAnchor.constraint(equalTo: nextEpisodeOverlay.safeAreaLayoutGuide.widthAnchor, multiplier: 0.64)
        ]
        nextEpisodeCardCornerConstraints = [
            nextEpisodeCard.trailingAnchor.constraint(equalTo: nextEpisodeOverlay.safeAreaLayoutGuide.trailingAnchor, constant: -72),
            nextEpisodeCard.bottomAnchor.constraint(equalTo: nextEpisodeOverlay.safeAreaLayoutGuide.bottomAnchor, constant: -72),
            nextEpisodeCard.widthAnchor.constraint(equalTo: nextEpisodeOverlay.safeAreaLayoutGuide.widthAnchor, multiplier: 0.34)
        ]
        NSLayoutConstraint.activate([
            nextEpisodeOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            nextEpisodeOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            nextEpisodeOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            nextEpisodeOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            contentStack.leadingAnchor.constraint(equalTo: nextEpisodeCard.leadingAnchor, constant: 58),
            contentStack.trailingAnchor.constraint(equalTo: nextEpisodeCard.trailingAnchor, constant: -58),
            contentStack.topAnchor.constraint(equalTo: nextEpisodeCard.topAnchor, constant: 48),
            contentStack.bottomAnchor.constraint(equalTo: nextEpisodeCard.bottomAnchor, constant: -48),
            nextEpisodeButtonStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 88)
        ] + nextEpisodeCardCenterConstraints)
    }

    private func configureSkipSegmentButton() {
        var configuration = UIButton.Configuration.borderedProminent()
        configuration.title = "Skip Segment"
        configuration.image = UIImage(systemName: "forward.fill")
        configuration.imagePadding = 12
        configuration.cornerStyle = .large
        skipSegmentButton.configuration = configuration
        skipSegmentButton.translatesAutoresizingMaskIntoConstraints = false
        skipSegmentButton.isHidden = true
        skipSegmentButton.accessibilityIdentifier = "TVPlayer.SkipSegment"
        skipSegmentButton.accessibilityHint = "Seeks to the end of this segment."
        skipSegmentButton.addAction(UIAction { [weak self] _ in
            self?.skipActiveSegment()
        }, for: .primaryActionTriggered)
        view.addSubview(skipSegmentButton)

        NSLayoutConstraint.activate([
            skipSegmentButton.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -72
            ),
            skipSegmentButton.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -150
            ),
            skipSegmentButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 78),
            skipSegmentButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 230)
        ])
    }

    private func showMPVFailure(_ message: String) {
        guard presentedViewController == nil else { return }
        // Only "Playback Failed" is shown; the raw message (which can
        // contain the stream URL) goes to the logger only. Retry
        // retries the same stream through the existing AVPlayer
        // fallback; Cancel closes playback cleanly.
        let failure = PandoraPlaybackFailureViewController(
            logDetail: message,
            onRetry: { [weak self] in self?.fallbackToAVPlayer(reason: message) },
            onCancel: { [weak self] in self?.dismissPlayback() }
        )
        present(failure, animated: true)
    }

    private func showTerminalError(_ message: String, isSourceFailure: Bool = true) {
        if isSourceFailure,
           !playbackDidStart,
           presentingViewController != nil,
           let launchContext = request.launchContext,
           launchContext.autoMode,
           let reportFailure = request.onPlaybackStartupFailure {
            Logger.shared.log(
                "[TVPlayback] reporting startup failure to Auto Mode reason=\(message)",
                type: "Player"
            )
            SourceHealthStore.shared.recordPlaybackFailure(
                sourceId: launchContext.sourceId,
                sourceName: launchContext.sourceName,
                reason: message,
                isSourceFailure: true
            )
            let report = PlaybackFailureReport(
                context: launchContext,
                message: message,
                isSourceFailure: true
            )
            dismissPlayback { reportFailure(report) }
            return
        }
        guard presentedViewController == nil else { return }
        let failure = PandoraPlaybackFailureViewController(
            logDetail: message,
            onRetry: { [weak self] in self?.retryPlaybackAfterFailure() },
            onCancel: { [weak self] in self?.dismissPlayback() }
        )
        present(failure, animated: true)
    }

    /// Retry the same stream on the engine that was running, using
    /// the existing start paths (which tear down the failed child).
    private func retryPlaybackAfterFailure() {
        playbackDidStart = false
        hasAttemptedAutomaticFallback = false
        if mpvController != nil {
            mpvController?.stopPlayback()
            mpvController = nil
            startMPV(allowsAutomaticFallback: requestedEngine == .automatic)
        } else {
            startAVPlayer(reason: "retry", selectionIntent: request.mediaSelectionIntent)
        }
    }

    private func dismissPlayback(completion: (() -> Void)? = nil) {
        mpvController?.stopPlayback()
        if !isPictureInPictureActiveOrStarting {
            avPlayerController?.player?.pause()
            finalizePlaybackIfNeeded()
        }
        dismiss(animated: true, completion: completion)
    }

    private func handleActiveProfileWillChange(to incomingProfileID: UUID) {
        guard incomingProfileID != playbackOwnerProfileID else { return }
        Logger.shared.log(
            "TVPlaybackViewController: closing playback before its owning profile changes",
            type: "Player"
        )
        endPlaybackForRestrictedContent()
    }

    @objc private func handleActiveProfileChange() {
        guard ProfileManager.shared.isKidsModeActive else { return }
        guard KidsPlaybackGate.decision(for: request) != .allow else { return }
        endPlaybackForRestrictedContent()
    }

    @objc private func handleCurrentUserBoundary() {

        endPlaybackForRestrictedContent()
    }

    @objc private func cancelAutoplayForSceneDeactivation(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              scene === viewIfLoaded?.window?.windowScene else { return }
        if didReachNaturalPlaybackEnd { autoplayWasCancelledAtEnd = true }
    }

    @objc private func cancelAutoplayForApplicationDeactivation() {
        if didReachNaturalPlaybackEnd { autoplayWasCancelledAtEnd = true }
    }

    @objc private func handleApplicationWillTerminate() {
        finalizePlaybackIfNeeded()
    }

    private func endPlaybackForRestrictedContent() {
        let wasFinalized = hasFinalizedPlayback
        mpvController?.stopPlayback()
        stopAVPlayerAndPictureInPicture()
        guard !wasFinalized else { return }
        finalizePlaybackIfNeeded()
        dismiss(animated: false)
    }

    private func beginPlaybackLeaseIfNeeded() {
        guard MediaStatePlaybackLeaseLifecyclePolicy.shouldBegin(
            hasFinalizedPlayback: hasFinalizedPlayback,
            hasBegunLease: hasBegunPlaybackLease
        ) else { return }
        hasBegunPlaybackLease = true
        MediaStatePlaybackLease.begin()
    }

    private func finishPlaybackLeaseIfNeeded() {
        guard MediaStatePlaybackLeaseLifecyclePolicy.shouldEnd(
            hasBegunLease: hasBegunPlaybackLease,
            hasEndedLease: hasEndedPlaybackLease
        ) else { return }
        hasEndedPlaybackLease = true
        MediaStatePlaybackLease.end()
    }

    private func removeAVPlayerTimeObserver() {
        guard let token = avPlayerTimeObserver else { return }
        avPlayerController?.player?.removeTimeObserver(token)
        avPlayerTimeObserver = nil
    }

    private func stopAVPlayerAndPictureInPicture() {
        isPictureInPictureActiveOrStarting = false
        guard let controller = avPlayerController else { return }
        controller.player?.pause()
        controller.allowsPictureInPicturePlayback = false

        removeAVPlayerTimeObserver()
        controller.player?.replaceCurrentItem(with: nil)
        controller.player = nil
        releasePictureInPictureSessionRetainer()
    }

    private func releasePictureInPictureSessionRetainer() {

        if hasFinalizedPlayback {
            avPlayerResourceLoader?.invalidate()
            avPlayerResourceLoader = nil
        }
        guard let retained = pictureInPictureSessionRetainer else { return }
        pictureInPictureSessionRetainer = nil

        DispatchQueue.main.async { withExtendedLifetime(retained) {} }
    }

    private func resolvedResumePosition() -> Double? {
        if let explicit = request.resumePosition { return explicit }
        guard let mediaInfo = request.mediaInfo else { return nil }
        let progress: Double
        let position: Double
        switch mediaInfo {
        case .movie(let id, let title, _, _):
            progress = ProgressManager.shared.getMovieProgress(movieId: id, title: title)
            position = ProgressManager.shared.getMovieCurrentTime(movieId: id, title: title)
        case .episode(let showID, let season, let episode, _, _, _):
            progress = ProgressManager.shared.getEpisodeProgress(showId: showID, seasonNumber: season, episodeNumber: episode, playbackContext: request.episodePlaybackContext)
            position = ProgressManager.shared.getEpisodeCurrentTime(showId: showID, seasonNumber: season, episodeNumber: episode, playbackContext: request.episodePlaybackContext)
        }
        return progress < 0.95 && position > 0 ? position : nil
    }

    private func handlePlaybackProgress(position: Double, duration: Double, isPlaying: Bool) {
        guard position.isFinite, duration.isFinite, duration >= 5, position >= 0 else { return }
        if didReachNaturalPlaybackEnd, isPlaying || !AutoplayNextEpisodeSettings.isComplete(position: position, duration: duration) {
            autoplayWasCancelledAtEnd = true
        }
        currentPosition = min(position, duration)
        currentDuration = duration
        startSkipSegmentFetchIfNeeded(duration: duration)
        updateSkipSegmentState(isPlaying: isPlaying)

        let now = CACurrentMediaTime()
        if now - lastProgressPersistAt >= 1 || currentPosition >= duration - 0.5 {
            lastProgressPersistAt = now
            persistCurrentProgress()
        }
        offerNextEpisodeAtThresholdIfNeeded()
    }

    private func startSkipSegmentFetchIfNeeded(duration: Double) {
        guard !didRequestSkipSegments,
              duration.isFinite,
              duration >= 5,
              let mediaInfo = request.mediaInfo else { return }

        let defaults = ProfileSettingsStore.active
        let aniSkipEnabled = defaults.object(forKey: "aniSkipEnabled") as? Bool ?? true
        let introDBEnabled = defaults.object(forKey: "introDBEnabled") as? Bool ?? true
        let introDBAppEnabled = defaults.object(forKey: "introDBAppEnabled") as? Bool ?? true

        let tmdbID: Int
        let storedSeason: Int?
        let storedEpisode: Int?
        let showTitle: String?
        let mediaIsAnime: Bool
        switch mediaInfo {
        case .movie(let id, _, _, let isAnime):
            tmdbID = id
            storedSeason = nil
            storedEpisode = nil
            showTitle = nil
            mediaIsAnime = isAnime
        case .episode(let showID, let season, let episode, let title, _, let isAnime):
            tmdbID = showID
            storedSeason = season
            storedEpisode = episode
            let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            showTitle = trimmedTitle.isEmpty ? nil : trimmedTitle
            mediaIsAnime = isAnime
        }

        let isAnime = request.isAnime
            || mediaIsAnime
            || request.episodePlaybackContext?.hasAnimeMediaId == true
        let aniSkipEpisode: Int? = (aniSkipEnabled && isAnime) ? storedEpisode : nil

        guard aniSkipEpisode != nil
                || introDBEnabled
                || (introDBAppEnabled && request.imdbID != nil) else {
            didRequestSkipSegments = true
            return
        }

        let tmdbSeason = request.originalTMDBSeasonNumber
            ?? request.episodePlaybackContext?.resolvedTMDBSeasonNumber
            ?? storedSeason
        let tmdbEpisode = request.originalTMDBEpisodeNumber
            ?? request.episodePlaybackContext?.resolvedTMDBEpisodeNumber
            ?? storedEpisode
        let imdbSeason = request.episodePlaybackContext?.isSpecial == true
            ? tmdbSeason
            : storedSeason
        let imdbEpisode = request.episodePlaybackContext?.isSpecial == true
            ? tmdbEpisode
            : storedEpisode

        didRequestSkipSegments = true
        let aniSkipSeason = storedSeason ?? 1
        skipSegmentFetchTask = Task { [weak self] in
            guard let self else { return }
            var fetched: [SkipSegment] = []

            if let aniSkipEpisode {
                fetched = await self.fetchAniSkipSegments(
                    tmdbID: tmdbID,
                    seasonNumber: aniSkipSeason,
                    episodeNumber: aniSkipEpisode,
                    showTitle: showTitle,
                    duration: duration
                )
            }

            if fetched.isEmpty, introDBEnabled {
                do {
                    fetched = try await IntroDBService.shared.fetchSkipTimes(
                        tmdbId: tmdbID,
                        seasonNumber: tmdbSeason,
                        episodeNumber: tmdbEpisode,
                        episodeDuration: duration
                    )
                } catch {
                    Logger.shared.log(
                        "[TVPlayback] TheIntroDB skip lookup failed category=network-or-decoding",
                        type: "Player"
                    )
                }
            }

            if fetched.isEmpty,
               introDBAppEnabled,
               let imdbID = request.imdbID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !imdbID.isEmpty {
                do {
                    fetched = try await IntroDBAppService.shared.fetchSkipTimes(
                        imdbId: imdbID,
                        seasonNumber: imdbSeason,
                        episodeNumber: imdbEpisode,
                        episodeDuration: duration
                    )
                } catch {
                    Logger.shared.log(
                        "[TVPlayback] IntroDB skip lookup failed category=network-or-decoding",
                        type: "Player"
                    )
                }
            }

            guard !Task.isCancelled, !hasFinalizedPlayback else { return }
            skipSegments = TVSkipSegmentPolicy.normalized(fetched, duration: duration)
            updateSkipSegmentState(isPlaying: activePlaybackIsPlaying)
        }
    }

    private func fetchAniSkipSegments(
        tmdbID: Int,
        seasonNumber: Int,
        episodeNumber: Int,
        showTitle: String?,
        duration: Double
    ) async -> [SkipSegment] {
        guard request.episodePlaybackContext?.supportsCanonicalEpisodeLookup != false else { return [] }
        let skipsAniListTraversal = PerformanceModeSettings.skipsAniListTraversalForAnimeDetails

        // AniSkip is keyed by the anime's MAL identity (metadata only).
        var malID = request.episodePlaybackContext?.exactMALMediaId

        if malID == nil, !skipsAniListTraversal,
           let aniListID = request.episodePlaybackContext?.positiveAniListMediaId {
            malID = await AniMapMappingService.shared.mappings(forAniListId: aniListID)
                .first(where: { $0.anilistId == aniListID })?.malId
        }

        if malID == nil, !skipsAniListTraversal {
            let mappings = await AniMapMappingService.shared.mappings(forTMDBShowId: tmdbID)
            malID = mappings.first(where: { $0.tmdbSeason == seasonNumber })?.malId
                ?? (mappings.count == 1 ? mappings.first?.malId : nil)
        }

        if malID == nil, !skipsAniListTraversal, let showTitle {
            do {
                let animeData = try await AniListService.shared.fetchAnimeDetailsWithEpisodes(
                    title: showTitle,
                    tmdbShowId: tmdbID,
                    tmdbService: TMDBService.shared,
                    tmdbShowPoster: nil
                )
                malID = animeData.seasons.first(
                    where: { $0.seasonNumber == seasonNumber }
                )?.malId ?? animeData.malId
            } catch {
                Logger.shared.log(
                    "[TVPlayback] AniSkip AniList season resolution failed category=network-or-decoding",
                    type: "Player"
                )
            }
        }

        guard let malID else {
            Logger.shared.log(
                "[TVPlayback] AniSkip skipped: unresolved anime id tmdbId=\(tmdbID) s=\(seasonNumber)",
                type: "Player"
            )
            return []
        }

        do {
            let segments = try await AniSkipService.shared.fetchSkipTimes(
                malId: malID,
                episodeNumber: episodeNumber,
                episodeDuration: duration
            )
            Logger.shared.log(
                "[TVPlayback] AniSkip returned \(segments.count) segment(s) malId=\(malID) ep=\(episodeNumber)",
                type: "Player"
            )
            return segments
        } catch {
            Logger.shared.log(
                "[TVPlayback] AniSkip lookup failed category=network-or-decoding",
                type: "Player"
            )
            return []
        }
    }

    private var activePlaybackIsPlaying: Bool {
        if let mpvController {
            return mpvController.isPlaybackActive
        }
        guard let player = avPlayerController?.player else { return false }
        return player.timeControlStatus == .playing || player.rate > 0
    }

    private func updateSkipSegmentState(isPlaying: Bool) {
        guard let segment = TVSkipSegmentPolicy.activeSegment(
            in: skipSegments,
            position: currentPosition
        ) else {
            activeSkipSegment = nil
            setSkipSegmentButtonVisible(false)
            return
        }

        activeSkipSegment = segment
        let autoSkipEnabled = ProfileSettingsStore.active.bool(forKey: "aniSkipAutoSkip")
        if isPlaying,
           autoSkipEnabled,
           autoSkippedSegmentKeys.insert(segment.uniqueKey).inserted {
            setSkipSegmentButtonVisible(false)
            seekActivePlayback(to: segment.endTime + 0.25)
            return
        }

        skipSegmentButton.configuration?.title = segment.type.displayLabel
        skipSegmentButton.accessibilityLabel = segment.type.displayLabel
        setSkipSegmentButtonVisible(nextEpisodeOverlay.isHidden)
    }

    private func skipActiveSegment() {
        guard let segment = activeSkipSegment else { return }
        autoSkippedSegmentKeys.insert(segment.uniqueKey)
        setSkipSegmentButtonVisible(false)
        seekActivePlayback(to: segment.endTime + 0.25)
        let skippedName = segment.type.displayLabel.replacingOccurrences(of: "Skip ", with: "")
        UIAccessibility.post(
            notification: .announcement,
            argument: "\(skippedName) skipped"
        )
    }

    private func seekActivePlayback(to position: Double) {
        let boundedPosition = currentDuration > 0
            ? min(max(0, position), currentDuration)
            : max(0, position)
        if let mpvController {
            mpvController.seekToPlaybackPosition(boundedPosition)
        } else {
            avPlayerController?.player?.seek(
                to: CMTime(seconds: boundedPosition, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
        }
    }

    private func setSkipSegmentButtonVisible(_ visible: Bool) {
        let wasFocused = skipSegmentButton.isFocused
        skipSegmentButton.isHidden = !visible
        guard wasFocused, !visible else { return }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func persistCurrentProgress() {
        guard let mediaInfo = request.mediaInfo,
              currentDuration >= 5,
              currentPosition >= 0,
              playbackProfileIsStillActive() else { return }
        switch mediaInfo {
        case .movie(let id, let title, let posterURL, _):
            ProgressManager.shared.updateMovieProgress(
                movieId: id,
                title: title,
                currentTime: currentPosition,
                totalDuration: currentDuration,
                posterURL: posterURL,
                playbackContext: request.episodePlaybackContext,
                owner: playbackOwnerProfileID
            )
        case .episode(let showID, let season, let episode, let title, let posterURL, let isAnime):
            ProgressManager.shared.updateEpisodeProgress(
                showId: showID,
                seasonNumber: season,
                episodeNumber: episode,
                currentTime: currentPosition,
                totalDuration: currentDuration,
                showTitle: title,
                showPosterURL: posterURL,
                playbackContext: request.episodePlaybackContext?.forEpisodeNumber(episode),
                isAnime: isAnime || request.episodePlaybackContext?.hasAnimeMediaId == true,
                owner: playbackOwnerProfileID
            )
        }
    }

    private func playbackProfileIsStillActive() -> Bool {
        if ProfileManager.shared.isStillActive(playbackOwnerProfileID),
           playbackProfileAuthority.progress.map(
               ProgressManager.shared.profileMutationAuthorityIsCurrent
           ) == true {
            return true
        }
        if !didReportAbandonedProgressWrite {
            didReportAbandonedProgressWrite = true
            Logger.shared.log(
                "Abandoned a playback write: the profile changed after this session started",
                type: "Playback"
            )
        }
        return false
    }

    private var nextEpisodeTarget: ResolvedNextEpisodeTarget? {
        let enabled = (ProfileSettingsStore.active.object(forKey: "showNextEpisodeButton") as? Bool ?? true)
            || AutoplayNextEpisodeSettings.isEnabled()
        guard enabled, case .available(let target) = nextEpisodeResolution else { return nil }
        return target
    }

    private func resolveNextEpisodeIfNeeded() {
        let enabled = (ProfileSettingsStore.active.object(forKey: "showNextEpisodeButton") as? Bool ?? true)
            || AutoplayNextEpisodeSettings.isEnabled()
        guard enabled, NextEpisodeSeed(request: request) != nil else {
            nextEpisodeResolution = .noAvailableEpisode
            return
        }

        nextEpisodeResolutionTask?.cancel()
        let request = request
        nextEpisodeResolutionTask = Task { [weak self] in
            let resolution = await NextEpisodeResolver().resolve(for: request)
            guard !Task.isCancelled, let self, !self.hasFinalizedPlayback else { return }
            self.nextEpisodeResolution = resolution
            self.nextEpisodeResolutionTask = nil
            self.handleCompletedNextEpisodeResolution()
        }
    }

    private func handleCompletedNextEpisodeResolution() {
        guard !hasFinalizedPlayback else { return }
        if didReachNaturalPlaybackEnd {
            naturalEndResolutionTimeoutTask?.cancel()
            naturalEndResolutionTimeoutTask = nil
            if nextEpisodeTarget != nil {
                if attemptAutoplayNextEpisode() { return }
                applyNextEpisodeEvent(.naturalEnd)
            } else {
                dismissPlayback()
            }
            return
        }
        offerNextEpisodeAtThresholdIfNeeded()
    }

    private func offerNextEpisodeAtThresholdIfNeeded() {
        guard !AutoplayNextEpisodeSettings.isEnabled() else { return }
        guard nextEpisodeTarget != nil, currentDuration > 0 else { return }
        let savedThreshold = ProfileSettingsStore.active.double(forKey: "nextEpisodeThreshold")
        let threshold = savedThreshold > 0 ? min(max(savedThreshold, 0.5), 0.99) : 0.90
        guard currentPosition / currentDuration >= threshold else { return }
        applyNextEpisodeEvent(.thresholdReached)
    }

    private func attemptAutoplayNextEpisode() -> Bool {
        guard !autoplayWasCancelledAtEnd, AutoplayNextEpisodeSettings.isEnabled(),
              AutoplayNextEpisodeSettings.isComplete(position: currentPosition, duration: currentDuration),
              request.episodePlaybackContext?.allowsProjectedPlaybackCompletion(duration: currentDuration) != false,
              !hasFinalizedPlayback, !isTransitioningToNextEpisode,
              !isPictureInPictureActiveOrStarting,
              mpvController?.isPictureInPictureActiveOrStarting != true,
              presentedViewController == nil,
              mpvController?.presentedViewController == nil,
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              ProfileManager.shared.isStillActive(playbackOwnerProfileID),
              playbackProfileAuthority.progress.map(ProgressManager.shared.profileMutationAuthorityIsCurrent) == true,
              nextEpisodeTarget != nil else { return false }
        transitionToNextEpisode()
        return true
    }

    private func handleNaturalPlaybackEnd() {
        guard !hasFinalizedPlayback, !didReachNaturalPlaybackEnd else { return }
        didReachNaturalPlaybackEnd = true
        if isPictureInPictureActiveOrStarting
            || mpvController?.isPictureInPictureActiveOrStarting == true
            || presentedViewController != nil
            || mpvController?.presentedViewController != nil
            || viewIfLoaded?.window?.windowScene?.activationState != .foregroundActive {
            autoplayWasCancelledAtEnd = true
        }

        if nextEpisodeTarget != nil {
            if attemptAutoplayNextEpisode() { return }
            applyNextEpisodeEvent(.naturalEnd)
            return
        }
        if nextEpisodeResolution != nil {
            dismissPlayback()
            return
        }

        naturalEndResolutionTimeoutTask?.cancel()
        naturalEndResolutionTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, !self.hasFinalizedPlayback else { return }
            self.dismissPlayback()
        }
    }

    private func applyNextEpisodeEvent(_ event: TVNextEpisodeEvent) {
        let transition = TVNextEpisodePolicy.transition(
            from: nextEpisodeState,
            event: event,
            hasNextEpisode: nextEpisodeTarget != nil
        )
        nextEpisodeState = transition.state

        switch transition.action {
        case .none:
            break
        case .showPrompt(let atNaturalEnd):
            showNextEpisodePrompt(atNaturalEnd: atNaturalEnd)
        case .hidePrompt(let resumePlayback):
            hideNextEpisodePrompt(resumePlayback: resumePlayback)
        case .playNext:
            transitionToNextEpisode()
        }
    }

    private func showNextEpisodePrompt(atNaturalEnd: Bool) {

        guard !isPictureInPictureActiveOrStarting,
              mpvController?.isPictureInPictureActiveOrStarting != true else { return }
        wasPlayingBeforeNextEpisodePrompt = atNaturalEnd ? pauseActivePlaybackForPrompt() : false
        setSkipSegmentButtonVisible(false)
        let destination = nextEpisodeTarget.map {
            $0.isAnime
                ? "Episode \($0.episode.episodeNumber)"
                : "Season \($0.episode.seasonNumber), Episode \($0.episode.episodeNumber)"
        } ?? "the next episode"
        nextEpisodeMessageLabel.text = atNaturalEnd
            ? "Playback has ended. Play \(destination) or stay here."
            : "\(destination) is up next."
        nextEpisodeOverlay.backgroundColor = UIColor.black.withAlphaComponent(atNaturalEnd ? 0.58 : 0)
        NSLayoutConstraint.deactivate(atNaturalEnd ? nextEpisodeCardCornerConstraints : nextEpisodeCardCenterConstraints)
        NSLayoutConstraint.activate(atNaturalEnd ? nextEpisodeCardCenterConstraints : nextEpisodeCardCornerConstraints)
        nextEpisodeButtonStack.axis = atNaturalEnd ? .horizontal : .vertical
        nextEpisodeOverlay.isHidden = false
        nextEpisodeOverlay.accessibilityViewIsModal = true
        nextEpisodeBackGesture.isEnabled = true
        view.bringSubviewToFront(nextEpisodeOverlay)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        UIAccessibility.post(notification: .screenChanged, argument: playNextEpisodeButton)
    }

    private func hideNextEpisodePrompt(resumePlayback: Bool) {
        nextEpisodeOverlay.isHidden = true
        nextEpisodeOverlay.accessibilityViewIsModal = false
        nextEpisodeBackGesture.isEnabled = false
        if resumePlayback, wasPlayingBeforeNextEpisodePrompt {
            resumeActivePlaybackAfterPrompt()
        }
        wasPlayingBeforeNextEpisodePrompt = false
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func pauseActivePlaybackForPrompt() -> Bool {
        if let mpvController {
            return mpvController.pauseForNextEpisodePrompt()
        }
        guard let player = avPlayerController?.player else { return false }
        let wasPlaying = player.timeControlStatus == .playing || player.rate > 0
        player.pause()
        return wasPlaying
    }

    private func resumeActivePlaybackAfterPrompt() {
        if let mpvController {
            mpvController.resumeAfterNextEpisodePrompt()
        } else if let player = avPlayerController?.player {
            let playbackRate = resolvedAVPlayerRate()
            player.defaultRate = playbackRate
            player.playImmediately(atRate: playbackRate)
        }
    }

    private func resolvedAVPlayerRate() -> Float {
        Float(PlaybackSpeedPolicy.normalized(
            ProfileSettingsStore.active.double(forKey: "defaultPlaybackSpeed")
        ))
    }

    @objc private func handleNextEpisodeBack() {
        applyNextEpisodeEvent(.back)
    }

    private func transitionToNextEpisode() {
        guard !hasFinalizedPlayback,
              !isTransitioningToNextEpisode,
              ProfileManager.shared.activeProfileID == playbackOwnerProfileID,
              let target = nextEpisodeTarget else { return }
        let authority = TVNextEpisodeRoutingCenter.shared.captureAuthority()
        isTransitioningToNextEpisode = true
        nextEpisodeOverlay.isHidden = true
        nextEpisodeBackGesture.isEnabled = false
        mpvController?.stopPlayback()
        avPlayerController?.player?.pause()
        finalizePlaybackIfNeeded()

        let launchNext: () -> Void = {
            Task { @MainActor in
                await TVNextEpisodeRoutingCenter.shared.route(target, authority: authority)
            }
        }
        guard presentingViewController != nil else {
            launchNext()
            return
        }
        dismiss(animated: true, completion: launchNext)
    }

    private func finalizePlaybackIfNeeded() {
        guard !hasFinalizedPlayback else { return }
        hasFinalizedPlayback = true
        ephemeralProxySessionLease?.release()
        ephemeralProxySessionLease = nil

        mpvController?.stopPlayback()

        avPlayerController?.player?.pause()
        nextEpisodeResolutionTask?.cancel()
        nextEpisodeResolutionTask = nil
        naturalEndResolutionTimeoutTask?.cancel()
        naturalEndResolutionTimeoutTask = nil
        skipSegmentFetchTask?.cancel()
        skipSegmentFetchTask = nil
        avPlayerStatusObservation?.invalidate()
        avPlayerStatusObservation = nil
        avPlayerTimeControlObservation?.invalidate()
        avPlayerTimeControlObservation = nil
        removeAVPlayerTimeObserver()
        if let avPlayerEndToken {
            NotificationCenter.default.removeObserver(avPlayerEndToken)
            self.avPlayerEndToken = nil
        }
        if let avPlayerTimeJumpToken {
            NotificationCenter.default.removeObserver(avPlayerTimeJumpToken)
            self.avPlayerTimeJumpToken = nil
        }

        if pictureInPictureSessionRetainer == nil {
            avPlayerResourceLoader?.invalidate()
            avPlayerResourceLoader = nil
        }
        avMediaSelectionTask?.cancel()
        avMediaSelectionTask = nil
        avExternalSubtitleController?.invalidate()
        avExternalSubtitleController = nil
        if playbackDidStart {
            persistCurrentProgress()
        }
        ProgressManager.shared.flushPendingSave()

        var userInfo: [String: Any] = [:]
        if let mediaInfo = request.mediaInfo {
            switch mediaInfo {
            case .movie(let id, _, _, _):
                userInfo["tmdbId"] = id
                userInfo["isMovie"] = true
            case .episode(let showID, _, _, _, _, _):
                userInfo["tmdbId"] = showID
                userInfo["isMovie"] = false
            }
        }
        NotificationCenter.default.post(name: .playerDidClose, object: self, userInfo: userInfo)
        finishPlaybackLeaseIfNeeded()
    }
}

extension TVPlaybackViewController: @preconcurrency AVPlayerViewControllerDelegate {
    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        if didReachNaturalPlaybackEnd { autoplayWasCancelledAtEnd = true }
        isPictureInPictureActiveOrStarting = true
        pictureInPictureSessionRetainer = self
    }

    func playerViewControllerDidStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        isPictureInPictureActiveOrStarting = true
    }

    func playerViewController(
        _ playerViewController: AVPlayerViewController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        isPictureInPictureActiveOrStarting = false
        if hasViewDisappeared {
            finalizePlaybackIfNeeded()
        }
        releasePictureInPictureSessionRetainer()
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        isPictureInPictureActiveOrStarting = false
        if hasViewDisappeared {
            finalizePlaybackIfNeeded()
        }
        releasePictureInPictureSessionRetainer()
    }
}
#endif

#if os(tvOS)
@MainActor
private final class TVAVPlayerExternalSubtitleController {
    private struct Candidate {
        let url: URL
        let title: String
        let languageTag: String?
        let headers: [String: String]
    }

    var onSelectionChanged: ((Bool) -> Void)?
    var hasSelection: Bool { selectedIndex != nil }

    private weak var playerViewController: AVPlayerViewController?
    private let candidates: [Candidate]
    private let subtitleSourceKind: PlaybackSourceKind?
    private let subtitleSourceID: String?
    private let label = UILabel()
    private var selectedIndex: Int?
    private var cues: [TVExternalSubtitleCue] = []
    private var download: TVBoundedSubtitleDownload?

    init(
        request: PlaybackRequest,
        selectionIntent: PlaybackMediaSelectionIntent,
        playerViewController: AVPlayerViewController
    ) {
        self.playerViewController = playerViewController
        subtitleSourceKind = request.launchContext?.sourceKind
        subtitleSourceID = request.launchContext?.sourceId
        candidates = Self.makeCandidates(from: request)
        configureOverlay(in: playerViewController)

        if selectionIntent.subtitlesEnabled, !candidates.isEmpty {
            let descriptors = candidates.map {
                PlaybackLanguageSelectionPolicy.Option(
                    languageTag: $0.languageTag,
                    displayName: $0.title
                )
            }
            selectedIndex = PlaybackLanguageSelectionPolicy.preferredIndex(
                in: descriptors,
                preferredLanguage: selectionIntent.preferredSubtitleLanguage
            ) ?? 0
        }
        rebuildMenu()
        if let selectedIndex {
            loadCandidate(at: selectedIndex, notify: false)
        }
    }

    func update(time: Double) {
        guard selectedIndex != nil, !cues.isEmpty, time.isFinite else {
            label.isHidden = true
            return
        }
        var lower = 0
        var upper = cues.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if cues[middle].start <= time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        let index = lower - 1
        guard index >= 0, cues[index].end > time else {
            label.isHidden = true
            return
        }
        label.attributedText = Self.styledCueText(cues[index].text)
        label.isHidden = false
    }

    func invalidate() {
        download?.cancel()
        download = nil
        cues = []
        label.removeFromSuperview()
        if let playerViewController {
            playerViewController.transportBarCustomMenuItems = []
        }
    }

    private func configureOverlay(in controller: AVPlayerViewController) {
        controller.loadViewIfNeeded()
        guard let overlay = controller.contentOverlayView else { return }
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 4
        label.textAlignment = .center
        label.textColor = Self.subtitleColor(forKey: "subtitles_foregroundColor", fallback: .white)
        label.backgroundColor = ProfileSettingsStore.active.bool(forKey: "subtitles_closedCaptionBackground")
            ? UIColor.black.withAlphaComponent(0.72)
            : .clear
        label.layer.cornerRadius = 12
        label.layer.masksToBounds = true
        label.font = .systemFont(
            ofSize: PlayerSubtitleAppearance().fontSize,
            weight: .semibold
        )
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.72
        label.isHidden = true
        label.accessibilityTraits = .staticText
        overlay.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.safeAreaLayoutGuide.leadingAnchor, constant: 100),
            label.trailingAnchor.constraint(lessThanOrEqualTo: overlay.safeAreaLayoutGuide.trailingAnchor, constant: -100),
            label.bottomAnchor.constraint(
                equalTo: overlay.safeAreaLayoutGuide.bottomAnchor,
                constant: Self.subtitleBottomConstant
            ),
            label.widthAnchor.constraint(lessThanOrEqualTo: overlay.safeAreaLayoutGuide.widthAnchor, multiplier: 0.82)
        ])
    }

    private func rebuildMenu() {
        guard let playerViewController, !candidates.isEmpty else { return }
        let off = UIAction(
            title: "Off",
            image: UIImage(systemName: "captions.bubble")
        ) { [weak self] _ in
            self?.disableExternalSubtitles()
        }
        off.state = selectedIndex == nil ? .on : .off

        let actions = candidates.enumerated().map { index, candidate in
            let action = UIAction(title: candidate.title) { [weak self] _ in
                self?.loadCandidate(at: index, notify: true)
            }
            action.state = selectedIndex == index ? .on : .off
            return action
        }
        let menu = UIMenu(
            title: "External Subtitles",
            image: UIImage(systemName: "captions.bubble.fill"),
            children: [off] + actions
        )
        playerViewController.transportBarCustomMenuItems = [menu]
    }

    private func disableExternalSubtitles() {
        download?.cancel()
        download = nil
        selectedIndex = nil
        cues = []
        label.isHidden = true
        rebuildMenu()
        onSelectionChanged?(false)
    }

    private func loadCandidate(at index: Int, notify: Bool) {
        guard candidates.indices.contains(index) else { return }
        guard PlaybackAttachedSubtitleAdmission.allows(
            sourceKind: subtitleSourceKind,
            sourceID: subtitleSourceID
        ) else {
            disableExternalSubtitles()
            return
        }
        download?.cancel()
        cues = []
        label.isHidden = true
        selectedIndex = index
        rebuildMenu()
        if notify { onSelectionChanged?(true) }

        let candidate = candidates[index]
        let download = TVBoundedSubtitleDownload(
            url: candidate.url,
            headers: candidate.headers
        )
        self.download = download
        download.start { [weak self, weak download] result in
            guard let self, self.download === download, self.selectedIndex == index else { return }
            self.download = nil
            switch result {
            case .success(let data):
                let parsed = TVExternalSubtitleParser.parse(data)
                guard !parsed.isEmpty else {
                    self.disableExternalSubtitles()
                    return
                }
                self.cues = parsed
            case .failure:

                self.disableExternalSubtitles()
            }
        }
    }

    private static func makeCandidates(from request: PlaybackRequest) -> [Candidate] {
        guard PlaybackAttachedSubtitleAdmission.allows(
            sourceKind: request.launchContext?.sourceKind,
            sourceID: request.launchContext?.sourceId
        ) else { return [] }
        return request.subtitles.enumerated().compactMap { index, rawValue in
            guard let url = URL(string: rawValue),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                return nil
            }
            let suppliedName: String?
            if let names = request.subtitleNames, names.indices.contains(index) {
                suppliedName = names[index].trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                suppliedName = nil
            }
            let title = suppliedName.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
                ?? "Subtitle \(index + 1)"
            let rawHeaders = request.subtitleHeadersByURL?[rawValue]
                ?? request.subtitleHeadersByURL?[url.absoluteString]
                ?? [:]
            return Candidate(
                url: url,
                title: title,
                languageTag: inferredLanguageTag(from: title),
                headers: AVPlayerResourceLoader.sanitizedHTTPHeaders(rawHeaders)
            )
        }
    }

    private static func inferredLanguageTag(from title: String) -> String? {
        let tokens = title
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { (2...3).contains($0.count) }
        let locale = Locale(identifier: "en")
        return tokens.first { locale.localizedString(forLanguageCode: $0) != nil }
    }

    private static func styledCueText(_ text: String) -> NSAttributedString {
        PlayerSubtitleAppearance().attributedText(text)
    }

    private static func subtitleColor(forKey key: String, fallback: UIColor) -> UIColor {
        guard let data = ProfileSettingsStore.active.data(forKey: key),
              let color = try? NSKeyedUnarchiver.unarchivedObject(
                ofClass: UIColor.self,
                from: data
              ) else {
            return fallback
        }
        return color
    }

    private static var subtitleBottomConstant: CGFloat {
        PlayerSubtitleAppearance().overlayBottomConstant
    }
}
#endif
