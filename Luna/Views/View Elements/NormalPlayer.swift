//
//  NormalPlayer.swift
//  Sora · Media Hub
//
//  Created by Francesco on 27/11/24.
//

import AVKit
import CoreMedia
import SwiftUI
import Combine
#if canImport(Darwin)
import Darwin
#endif

#if os(iOS)

private enum IOSAVPlayerControlStyle {
    static let gold = UIColor(red: 0.91, green: 0.75, blue: 0.48, alpha: 1.0)
    static let cream = UIColor(red: 0.98, green: 0.94, blue: 0.86, alpha: 1.0)
    static let indigoGlass = UIColor(red: 0.075, green: 0.085, blue: 0.17, alpha: 0.55)

    /// Cream Georgia serif under Pandora; otherwise system fonts.
    static func serifFont(size: CGFloat, bold: Bool = false) -> UIFont {
        return UIFont(name: bold ? "Georgia-Bold" : "Georgia", size: size)
            ?? .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    }

    static var labelColor: UIColor { cream}
    static var iconColor: UIColor { gold}

    /// Real liquid glass (iOS 26 `UIGlassEffect`, material fallback)
    /// with the single gold lining under Pandora. Otherwise no
    /// effect and no lining, preserving the plain chrome.
    static func applyGlass(to view: UIVisualEffectView, cornerRadius: CGFloat) {
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .continuous
        view.clipsToBounds = true
        if #available(iOS 26.0, *) {
            // Clear glass, lightly tinted — regular glass at 0.35
            // indigo read as flat dark plastic over the letterbox.
            let glass = UIGlassEffect(style: .clear)
            // Non-interactive: rails/orbs are decoration behind the
            // icons, not controls. Interactive glass renders its
            // own highlight layer over neighbouring content, which
            // made the icons look covered by glass.
            glass.isInteractive = false
            glass.tintColor = UIColor(red: 0.03, green: 0.04, blue: 0.12, alpha: 0.42)
            view.effect = glass
        } else {
            view.effect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        }
        view.layer.borderWidth = 1
        view.layer.borderColor = gold.withAlphaComponent(0.55).cgColor
    }

    static func configuration(
        imageName: String,
        title: String? = nil,
        pointSize: CGFloat = 18,
        contentInsets: NSDirectionalEdgeInsets = NSDirectionalEdgeInsets(
            top: 8,
            leading: 8,
            bottom: 8,
            trailing: 8
        ),
        imagePadding: CGFloat = 0,
        titlePointSize: CGFloat = 15,
        imagePlacement: NSDirectionalRectEdge = .leading,
        insideGlassBar: Bool = false,
        clearBackground: Bool = false
    ) -> UIButton.Configuration {
        var configuration = UIButton.Configuration.filled()
        configuration.image = UIImage(systemName: imageName)
            ?? UIImage(systemName: "chart.xyaxis.line")
        configuration.title = title
        configuration.imagePadding = imagePadding
        configuration.imagePlacement = imagePlacement
        configuration.titleAlignment = .center
        configuration.baseForegroundColor = gold
        // Bare gold icon/caption on the real glass rail or orb
        // behind it — no flat filled circle, no double lining.
        configuration.baseBackgroundColor = .clear
        configuration.contentInsets = contentInsets
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = serifFont(size: titlePointSize)
            return attributes
        }
        configuration.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = serifFont(size: 10.5)
            attributes.foregroundColor = cream.withAlphaComponent(0.9)
            return attributes
        }
        return configuration
    }


    /// Pandora scrubber thumb: resting glass circle (34pt) with
    /// the Pandora rabbit visible untouched (user, 2027-01-02);
    /// while scrubbing a larger 54pt glass bubble with the
    /// rabbit. Gold dot only as missing-asset fallback.
    static func pandoraThumbImage(diameter: CGFloat, scrubbing: Bool) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: diameter, height: diameter)).image { _ in
            let rect = CGRect(x: 1, y: 1, width: diameter - 2, height: diameter - 2)
            UIColor(red: 0.03, green: 0.04, blue: 0.12, alpha: 0.42).setFill()
            UIBezierPath(ovalIn: rect).fill()
            gold.withAlphaComponent(0.85).setStroke()
            let ring = UIBezierPath(ovalIn: rect)
            ring.lineWidth = 1.2
            ring.stroke()
            UIColor.white.withAlphaComponent(0.30).setFill()
            UIBezierPath(ovalIn: CGRect(
                x: diameter * 0.22, y: diameter * 0.12,
                width: diameter * 0.34, height: diameter * 0.18
            )).fill()
            let center = CGPoint(x: diameter / 2, y: diameter / 2)
            // Pandora rabbit (transparent-background asset) in
            // BOTH states, sized to sit inside the bubble with
            // the ear tips clear of the rim; the resting bubble
            // is bigger than before so the rabbit reads untouched,
            // and scrubbing still grows it. Falls back to the
            // gold dot if the asset is missing.
            if let rabbit = UIImage(named: "PandoraRabbitScrubber"),
               rabbit.size.height > 0 {
                let rabbitHeight = diameter * 0.82
                let rabbitWidth = rabbitHeight * rabbit.size.width / rabbit.size.height
                rabbit.draw(in: CGRect(
                    x: center.x - rabbitWidth / 2,
                    y: center.y - rabbitHeight / 2,
                    width: rabbitWidth,
                    height: rabbitHeight
                ))
            } else {
                UIColor(red: 0.98, green: 0.88, blue: 0.62, alpha: 1).setFill()
                let core = diameter * 0.16
                UIBezierPath(ovalIn: CGRect(
                    x: center.x - core, y: center.y - core,
                    width: core * 2, height: core * 2
                )).fill()
            }
        }.withRenderingMode(.alwaysOriginal)
    }

    /// Redesigned 10s skip glyph: gold crescent arc, serif
    /// seconds, sakura petal — matching the MPV player.
    static func sakuraSkipImage(seconds: Int, forward: Bool) -> UIImage {
        let size = CGSize(width: 44, height: 44)
        return UIGraphicsImageRenderer(size: size).image { context in
            let cg = context.cgContext
            let center = CGPoint(x: 22, y: 22)
            cg.setStrokeColor(gold.cgColor)
            cg.setLineWidth(2.4)
            cg.setLineCap(.round)
            let start: CGFloat = forward ? -0.55 * .pi : 0.45 * .pi
            let end: CGFloat = forward ? 0.75 * .pi : 1.75 * .pi
            cg.addArc(center: center, radius: 17, startAngle: start, endAngle: end, clockwise: forward)
            cg.strokePath()
            let tipAngle = forward ? start : end
            let tip = CGPoint(x: center.x + 17 * cos(tipAngle), y: center.y + 17 * sin(tipAngle))
            cg.setFillColor(gold.cgColor)
            cg.move(to: tip)
            cg.addLine(to: CGPoint(x: tip.x + (forward ? -7 : 7), y: tip.y - 1))
            cg.addLine(to: CGPoint(x: tip.x + (forward ? -1 : 1), y: tip.y + 7))
            cg.closePath()
            cg.fillPath()
            let text = "\(seconds)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: serifFont(size: 15),
                .foregroundColor: cream
            ]
            let textSize = text.size(withAttributes: attributes)
            text.draw(
                at: CGPoint(x: center.x - textSize.width / 2, y: center.y - textSize.height / 2 - 2),
                withAttributes: attributes
            )
            // Gold circular-arrow + seconds only (2027-01-01
            // redesign); the sakura petal is gone.
        }.withRenderingMode(.alwaysOriginal)
    }

    static func applyShadow(to button: UIButton) {
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.42
        button.layer.shadowRadius = 5
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
    }

    static func applyChrome(to view: UIView) {
        view.backgroundColor = UIColor(red: 0.10, green: 0.11, blue: 0.24, alpha: 0.18)
        view.layer.cornerRadius = 22
        view.layer.borderWidth = 1
        view.layer.borderColor = gold.withAlphaComponent(0.55).cgColor
        view.layer.cornerCurve = .continuous
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.42
        view.layer.shadowRadius = 5
        view.layer.shadowOffset = CGSize(width: 0, height: 1)
    }
}
#endif

final class NormalPlayer: UIViewController, AVPlayerViewControllerDelegate, AVPictureInPictureControllerDelegate, UIGestureRecognizerDelegate {
    private let systemPlayerViewController = AVPlayerViewController()
#if os(iOS)
    private let playerSurfaceView = IOSAVPlayerSurfaceView()
    private var pictureInPictureController: AVPictureInPictureController?
    private var pictureInPicturePossibleObservation: NSKeyValueObservation?
#endif
    private var resourceLoader: AVPlayerResourceLoader?
#if !os(tvOS)
    private var headerProxyURL: URL?
#endif
    private var configuredRequest: PlaybackRequest?
    private var mediaSelectionIntent = PlaybackMediaSelectionIntent.currentDefaults(isAnime: false)
    private var embeddedSubtitlesAllowed = false
    private var isApplyingMediaSelection = false
    private var pendingResumePosition: Double?
    private var originalRate: Float = 1.0
    private var isHoldSpeedActive = false
    private var timeObserverToken: Any?
    private var startupTimeObserverToken: Any?
    private var interfaceTimeObserverToken: Any?
    private var itemStatusObservation: NSKeyValueObservation?
    private var playerStatusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var startupWorkItem: DispatchWorkItem?
    private var startupProbeTask: Task<Void, Never>?
    private var postStartStallWorkItem: DispatchWorkItem?
    private var autoplayTimeJumpObserver: NSObjectProtocol?
    private var naturalEndObserver: NSObjectProtocol?
    private var autoplayEndGeneration: Int?
    private var didAttemptAutoplayGeneration: Int?
    private var failedToEndObserver: NSObjectProtocol?
    private var playbackStalledObserver: NSObjectProtocol?
    private var mediaSelectionObserver: NSObjectProtocol?
    private var playbackDidStart = false
    /// User/app playback intent, distinct from the player's
    /// momentary timeControlStatus: autoplay loads intend playing;
    /// only an explicit user pause (controls toggle, PiP pause,
    /// close/handoff) clears it. Pauses arriving while intent is
    /// playing are unintended (interruption, route loss, stall,
    /// rotation) and get a bounded auto-resume (2027-01-01:
    /// content started playing then just paused, downloads too).
    private var playbackIntentIsPlaying = true
    private var playbackIntentGeneration = 0
    private var unintendedPauseResumeAttempts = 0
    private var unintendedPauseResumeWorkItem: DispatchWorkItem?
    private var lastTransportInteractionAt: Date?
    private var playbackFailureHandled = false
    /// Bounded classified startup retries per stream
    /// (PlaybackFailureClassifier), before alternate-engine /
    /// Auto Mode fallthrough / failure card.
    private var classifiedStartupRetryKey: String?
    private var classifiedStartupRetryCount = 0
    private var slowProbeCount = 0
    private var playbackLoadGeneration = 0
    private var startupLastObservedTime: Double?
    private var startupProgressAdvanceCount = 0
    private var hasBegunMediaStatePlaybackLease = false
    private var hasEndedMediaStatePlaybackLease = false
    private var hasFinalizedPlaybackSession = false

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
    private var reportedAbandonedProfileWrites: Set<String> = []
    private var isHandingOffPlaybackEngine = false
    /// One TrueHD-to-MPV handoff per configured item, so a failed
    /// handoff cannot loop AVPlayer -> MPV -> AVPlayer.
    private var trueHDHandoffRequested = false
    private var pendingPlaybackFailureAlert: PandoraPlaybackFailureViewController?
    private weak var playerInterfaceWindowScene: UIWindowScene?
    private let playerInterfaceCoverageIdentifier = UUID().uuidString
    var isCoordinatorEngineFallback = false
    var automaticallyFallsBackToMolten = false
    private(set) var playbackHandoffHasAppeared = false
    var mediaInfo: MediaInfo?
    var episodePlaybackContext: EpisodePlaybackContext?
    var playbackLaunchContext: PlaybackLaunchContext?
    private var ephemeralProxySessionLease: PlaybackProxySessionOwnership.Lease?
    var onPlaybackStartupFailure: ((PlaybackFailureReport) -> Void)?
    var onAutomaticPlaybackFallback: ((PlaybackFailureReport) -> Void)?
    var onRequestNextEpisode: ((_ seasonNumber: Int, _ episodeNumber: Int) -> Void)?

    var player: AVPlayer? {
        get {
#if os(iOS)
            playerSurfaceView.player
#else
            systemPlayerViewController.player
#endif
        }
        set {
#if os(iOS)
            playerSurfaceView.player = newValue
#else
            systemPlayerViewController.player = newValue
#endif
        }
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

#if os(iOS)
    private var holdGesture: UILongPressGestureRecognizer?
    private var doubleTapGesture: PlayerDoubleTapGestureRecognizer?
    private var mediaControlsTapGesture: UITapGestureRecognizer?
    private var mediaControlsTouchDownGesture: UILongPressGestureRecognizer?
    private var mediaControlsWereVisibleAtTouchDown = false
    private var mediaSelectionTask: Task<Void, Never>?
    private var mediaSelectionOperationGeneration = 0
    private var mediaControlsController: IOSAVPlayerMediaControlsController?
    private var isReplacingCurrentPlayback = false
    private var playbackReplacementGeneration = 0
    private var activeSourceSelectionID: UUID?
    private var committedSourceSelectionID: UUID?
    private weak var committedSourceSelectionItem: AVPlayerItem?
    private var nextEpisodeResolutionTask: Task<Void, Never>?
    private var nextEpisodeTarget: ResolvedNextEpisodeTarget?
    private var localNextEpisodeFallback: (seasonNumber: Int, episodeNumber: Int)?
    private var nextEpisodeResolutionStarted = false
    private var didRequestNextEpisode = false
    private var nextEpisodeVisibilityGeneration = 0
    private var currentPosition: Double = 0
    private var currentDuration: Double = 0
    private lazy var nextEpisodeButton = makeNextEpisodeButton()
    private var isPictureInPictureActiveOrStarting = false
    private var hasViewDisappeared = false
    /// True from `viewWillTransition` until the size transition
    /// completes plus a grace period. Rotation is not a close:
    /// failure dismissal/handoff verdicts reached on transient
    /// state are deferred and re-validated after it settles.
    private var isInSizeTransition = false
    private var sizeTransitionGeneration = 0
    private var deferredUntilSizeTransitionEnds: [() -> Void] = []

    private func deferUntilSizeTransitionEnds(_ work: @escaping () -> Void) {
        guard isInSizeTransition, !hasFinalizedPlaybackSession else { work(); return }
        deferredUntilSizeTransitionEnds.append(work)
    }
    private var isRestoringFromPictureInPicture = false
    private var pictureInPictureSessionRetainer: NormalPlayer?
    private weak var originatingWindowScene: UIWindowScene?
#endif

    func configure(with request: PlaybackRequest) {
        Logger.shared.breadcrumb("NormalPlayer configure begin target={\(request.url.scheme?.lowercased() ?? "unknown")://\(request.url.host?.lowercased() ?? (request.url.isFileURL ? "local-file" : "unknown")) ext=\(request.url.pathExtension.isEmpty ? "none" : request.url.pathExtension.lowercased())} headers=\(request.headers.count)")
        retainEphemeralProxyOwnership(request.launchContext?.ephemeralProxyOwnership)
        configuredRequest = request
        mediaInfo = request.mediaInfo
        episodePlaybackContext = request.episodePlaybackContext
        playbackLaunchContext = request.launchContext
        onPlaybackStartupFailure = request.onPlaybackStartupFailure
        onRequestNextEpisode = request.onRequestNextEpisode
        mediaSelectionIntent = request.mediaSelectionIntent
        embeddedSubtitlesAllowed = request.mediaSelectionIntent.subtitlesEnabled
        pendingResumePosition = request.resumePosition
        trueHDHandoffRequested = false
        playbackIntentIsPlaying = true
        playbackIntentGeneration &+= 1
        unintendedPauseResumeAttempts = 0
        installPlayerItem(url: request.url, headers: request.headers)
        Logger.shared.breadcrumb("NormalPlayer configure done player=\(player != nil) item=\(player?.currentItem != nil)")
    }

    func configureRemotePlayback(url: URL, headers: [String: String]) {
        Logger.shared.breadcrumb("NormalPlayer configureRemotePlayback begin target={\(url.scheme?.lowercased() ?? "unknown")://\(url.host?.lowercased() ?? (url.isFileURL ? "local-file" : "unknown")) ext=\(url.pathExtension.isEmpty ? "none" : url.pathExtension.lowercased())} headers=\(headers.count)")
        installPlayerItem(url: url, headers: headers)
        Logger.shared.breadcrumb("NormalPlayer configureRemotePlayback done player=\(player != nil) item=\(player?.currentItem != nil)")
    }

    private func retainEphemeralProxyOwnership(_ ownership: PlaybackProxySessionOwnership?) {
        let replacementLease = ownership?.acquireLease()
        ephemeralProxySessionLease?.release()
        ephemeralProxySessionLease = replacementLease
    }

    private func releaseEphemeralProxyOwnership() {
        ephemeralProxySessionLease?.release()
        ephemeralProxySessionLease = nil
    }

    func beginPlaybackEngineHandoff() {
        guard !hasFinalizedPlaybackSession else { return }
        playbackIntentIsPlaying = false
        playbackIntentGeneration &+= 1
        unintendedPauseResumeWorkItem?.cancel()
        isHandingOffPlaybackEngine = true
        playbackFailureHandled = true
        onAutomaticPlaybackFallback = nil
        player?.pause()
    }

    private func installPlayerItem(url: URL, headers: [String: String]) {
        invalidatePlaybackTransport()
#if !os(tvOS)
        if !headers.isEmpty,
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           let proxyURL = MPVHeaderProxy.shared.makeProxyURL(
                for: url,
                headers: headers,
                logType: "AVPlayer",
                traceID: playbackLaunchContext?.traceID,
                allowsSharedCloudflareBypass: configuredRequest?.usesMangayomiSource != true
           ) {
            headerProxyURL = proxyURL
            let item = AVPlayerItem(asset: AVURLAsset(url: proxyURL))
            Self.configureDolbyPlayback(item)
            item.textStyleRules = PlayerSubtitleAppearance().avTextStyleRules
            if let player {
                player.replaceCurrentItem(with: item)
            } else {
                player = makeAVPlayer(item: item)
            }
            Logger.shared.log(
                "NormalPlayer: using loopback header proxy for \(url.host ?? "remote stream")",
                type: "Player"
            )
            return
        }
#endif
        let backedItem = AVPlayerResourceLoader.makeItem(url: url, headers: headers)
        resourceLoader = backedItem.loader
        Self.configureDolbyPlayback(backedItem.item)
        backedItem.item.textStyleRules = PlayerSubtitleAppearance().avTextStyleRules
        if let player {
            player.replaceCurrentItem(with: backedItem.item)
        } else {
            player = makeAVPlayer(item: backedItem.item)
        }
    }

    /// AVPlayer is the path that can really render Dolby Vision
    /// (profile 5/8 HLS/MP4/MOV) and Dolby Atmos: keep per-frame
    /// HDR/DV display metadata applied and allow mono/stereo +
    /// multichannel spatialization (never disable spatial audio).
    static func configureDolbyPlayback(_ item: AVPlayerItem) {
        // Allow the highest (up to 4K) HLS variant; AVPlayer
        // scaling itself is system-provided, no shader upscaling.
        item.preferredMaximumResolution = CGSize(width: 3840, height: 2160)
        item.appliesPerFrameHDRDisplayMetadata = true
        item.allowedAudioSpatializationFormats = .monoStereoAndMultichannel
    }

    private func makeAVPlayer(item: AVPlayerItem) -> AVPlayer {
        let player = AVPlayer(playerItem: item)
#if os(iOS)

        player.allowsExternalPlayback = true
        player.usesExternalPlaybackWhileExternalScreenIsActive = true
#endif
        return player
    }

    private func invalidatePlaybackTransport() {
        resourceLoader?.invalidate()
        resourceLoader = nil
#if !os(tvOS)
        if let headerProxyURL {
            MPVHeaderProxy.shared.invalidateSession(for: headerProxyURL)
            self.headerProxyURL = nil
        }
#endif
    }

    override func viewDidLoad() {
        Logger.shared.breadcrumb("NormalPlayer viewDidLoad entry configured=\(configuredRequest != nil) player=\(player != nil)")
        super.viewDidLoad()
        view.backgroundColor = .black
#if os(iOS)
        playerSurfaceView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(playerSurfaceView)
        NSLayoutConstraint.activate([
            playerSurfaceView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            playerSurfaceView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            playerSurfaceView.topAnchor.constraint(equalTo: view.topAnchor),
            playerSurfaceView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
#else
        addChild(systemPlayerViewController)
        systemPlayerViewController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(systemPlayerViewController.view)
        NSLayoutConstraint.activate([
            systemPlayerViewController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            systemPlayerViewController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            systemPlayerViewController.view.topAnchor.constraint(equalTo: view.topAnchor),
            systemPlayerViewController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        systemPlayerViewController.didMove(toParent: self)
#endif
        beginMediaStatePlaybackLeaseIfNeeded()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMediaStateAccountBoundary),
            name: .mediaStateWillChangeCurrentUser,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleActiveProfileDidChange),
            name: .activeProfileDidChange,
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
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(audioSessionInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(audioSessionRouteChanged(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        )
        activeProfileWillChangeCancellable = ProfileManager.shared.$activeProfileID
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] incomingProfileID in
                self?.handleActiveProfileWillChange(to: incomingProfileID)
            }

#if os(iOS)
        if configuredRequest == nil {
            let isAnime: Bool
            switch mediaInfo {
            case .movie(_, _, _, let value), .episode(_, _, _, _, _, let value):
                isAnime = value || episodePlaybackContext?.hasAnimeMediaId == true
            case nil:
                isAnime = episodePlaybackContext?.hasAnimeMediaId == true
            }
            mediaSelectionIntent = .currentDefaults(isAnime: isAnime)
            embeddedSubtitlesAllowed = mediaSelectionIntent.subtitlesEnabled
        }
        setupHoldGesture()
        setupDoubleTapGesture()
        setupPictureInPictureHandling()
        setupMediaControls()
        setupMediaControlsVisibilityGesture()
        setupNextEpisodeButton()
        applyPlaybackLockState(capturingOrientationIfNeeded: false)
#endif
        if let info = mediaInfo {
            setupProgressTracking(for: info)
        }
        setupPlaybackStartupMonitoring()
        setupItemNotifications()
        setupInterfaceTimeObserver()
        setupAudioSession()
#if os(iOS)
        scheduleMediaSelection()
#endif
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)

        // A full-screen player can receive a disappearance callback while UIKit
        // is reconfiguring its presentation during a size/orientation transition.
        // Do not treat that as a user closing playback: the view may be attached
        // again as soon as the transition completes.
        // A disappearance during a size transition is UIKit
        // reconfiguring the presentation for the new size, even when
        // it flags isBeingDismissed; only a real dismissal counts.
        let isExplicitlyClosing = !isInSizeTransition && (isBeingDismissed
            || navigationController?.isBeingDismissed == true
            || presentingViewController?.isBeingDismissed == true
            || isMovingFromParent)
        guard isExplicitlyClosing else {
            let transition = transitionCoordinator
            let restorePlayerCoverage = { [weak self] in
                guard let self else { return }
                guard !self.isBeingDismissed,
                      self.viewIfLoaded?.window != nil else {
                    // Player really gone: release coverage so the
                    // settings gear returns (user, 2026-12-31).
                    if self.viewIfLoaded?.window == nil {
                        self.postPlayerInterfaceCoverage(covered: false)
                    }
                    return
                }
                self.hasViewDisappeared = false
                self.postPlayerInterfaceCoverage(covered: true)
                self.applyPlaybackLockState(capturingOrientationIfNeeded: false)
            }
            if let transition, transition.isAnimated {
                transition.animate(alongsideTransition: nil) { _ in
                    DispatchQueue.main.async(execute: restorePlayerCoverage)
                }
            } else {
                DispatchQueue.main.async(execute: restorePlayerCoverage)
            }
            return
        }

        postPlayerInterfaceCoverage(covered: false)
#if os(iOS)
        if let scene = view.window?.windowScene ?? playerInterfaceWindowScene {
            AppDelegate.setOrientationLock(.all, for: scene)
        }
        hasViewDisappeared = true
        if isPictureInPictureActiveOrStarting {
            return
        }
#endif
        if isHandingOffPlaybackEngine {
            player?.pause()
            tearDownPlaybackObservers()
            finishMediaStatePlaybackLeaseIfNeeded()
            return
        }
        finalizePlaybackSessionIfNeeded()
        tearDownPlaybackObservers()
    }

    private func postPlayerInterfaceCoverage(covered: Bool) {
        let sceneSessionIdentifier = (viewIfLoaded?.window?.windowScene ?? playerInterfaceWindowScene)?
            .session.persistentIdentifier
        NotificationCenter.default.post(
            name: .playerInterfaceCoverageDidChange,
            object: self,
            userInfo: PlayerInterfaceCoverageNotification.userInfo(
                covered: covered,
                playerIdentifier: playerInterfaceCoverageIdentifier,
                sceneSessionIdentifier: sceneSessionIdentifier
            )
        )
    }

    @objc private func cancelAutoplayForSceneDeactivation(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              scene === viewIfLoaded?.window?.windowScene else { return }
        autoplayEndGeneration = nil
    }

    @objc private func cancelAutoplayForApplicationDeactivation() {
        autoplayEndGeneration = nil
    }

    @objc private func audioSessionInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue),
              type == .ended else { return }
        let optionsValue = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        guard AVAudioSession.InterruptionOptions(rawValue: optionsValue).contains(.shouldResume),
              playbackIntentIsPlaying, playbackDidStart,
              !hasFinalizedPlaybackSession, !isHandingOffPlaybackEngine else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        scheduleUnintendedPauseResume(reason: "audio-interruption-ended")
    }

    @objc private func audioSessionRouteChanged(_ notification: Notification) {
        guard let info = notification.userInfo,
              let reasonValue = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue),
              reason == .oldDeviceUnavailable,
              playbackIntentIsPlaying, playbackDidStart,
              !hasFinalizedPlaybackSession, !isHandingOffPlaybackEngine,
              // Only resume onto another external output (device
              // switch); never blast onto the built-in speaker
              // after headphones disconnect.
              AVAudioSession.sharedInstance().currentRoute.outputs.contains(
                where: { $0.portType != .builtInSpeaker }
              ) else { return }
        scheduleUnintendedPauseResume(reason: "audio-route-lost")
    }

    /// Bounded auto-resume for a pause the user did not ask for:
    /// max 3 attempts per load, generation-checked (user pause,
    /// close, handoff or new load cancels), never at genuine end,
    /// never while PiP owns playback, never right after a
    /// transport interaction (scrubbing pauses on purpose).
    private func scheduleUnintendedPauseResume(reason: String) {
        guard playbackIntentIsPlaying, playbackDidStart,
              !hasFinalizedPlaybackSession, !isHandingOffPlaybackEngine,
              unintendedPauseResumeAttempts < 3,
              !AutoplayNextEpisodeSettings.isComplete(
                position: player?.currentTime().seconds ?? 0,
                duration: player?.currentItem?.duration.seconds ?? 0
              ) else { return }
        if let lastTransportInteractionAt,
           Date().timeIntervalSince(lastTransportInteractionAt) < 2.0 {
            return
        }
        unintendedPauseResumeWorkItem?.cancel()
        let intentGeneration = playbackIntentGeneration
        let loadGeneration = playbackLoadGeneration
        let attempt = unintendedPauseResumeAttempts + 1
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.playbackIntentIsPlaying,
                  self.playbackIntentGeneration == intentGeneration,
                  self.playbackLoadGeneration == loadGeneration,
                  !self.hasFinalizedPlaybackSession,
                  !self.isHandingOffPlaybackEngine,
                  self.viewIfLoaded?.window != nil,
                  !AutoplayNextEpisodeSettings.isComplete(
                    position: self.player?.currentTime().seconds ?? 0,
                    duration: self.player?.currentItem?.duration.seconds ?? 0
                  ) else { return }
#if os(iOS)
            guard !self.isPictureInPictureActiveOrStarting else { return }
#endif
            guard let player = self.player,
                  player.timeControlStatus == .paused else {
                self.unintendedPauseResumeAttempts = 0
                return
            }
            self.unintendedPauseResumeAttempts = attempt
            Logger.shared.log(
                "NormalPlayer: unintended pause auto-resume reason=\(reason) attempt=\(attempt)",
                type: "Player"
            )
            self.playAtDefaultSpeed()
        }
        unintendedPauseResumeWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + 0.6 * Double(attempt), execute: workItem
        )
    }

    private func tearDownPlaybackObservers() {
#if os(iOS)
        pictureInPicturePossibleObservation?.invalidate()
        pictureInPicturePossibleObservation = nil
        pictureInPictureController?.delegate = nil
        pictureInPictureController = nil
#endif
        tearDownPlaybackItemObservers()
    }

    private func tearDownPlaybackItemObservers() {
#if os(iOS)
        mediaSelectionTask?.cancel()
        mediaSelectionTask = nil
        mediaSelectionOperationGeneration &+= 1
        nextEpisodeResolutionTask?.cancel()
        nextEpisodeResolutionTask = nil
        mediaControlsController?.invalidate()
        mediaControlsController = nil
        isApplyingMediaSelection = false
#endif
        if let token = timeObserverToken {
            player?.removeTimeObserver(token)
            timeObserverToken = nil
        }
        if let token = startupTimeObserverToken {
            player?.removeTimeObserver(token)
            startupTimeObserverToken = nil
        }
        if let token = interfaceTimeObserverToken {
            player?.removeTimeObserver(token)
            interfaceTimeObserverToken = nil
        }
        if let autoplayTimeJumpObserver {
            NotificationCenter.default.removeObserver(autoplayTimeJumpObserver)
            self.autoplayTimeJumpObserver = nil
        }
        if let naturalEndObserver {
            NotificationCenter.default.removeObserver(naturalEndObserver)
            self.naturalEndObserver = nil
        }
        if let failedToEndObserver {
            NotificationCenter.default.removeObserver(failedToEndObserver)
            self.failedToEndObserver = nil
        }
        if let playbackStalledObserver {
            NotificationCenter.default.removeObserver(playbackStalledObserver)
            self.playbackStalledObserver = nil
        }
        if let mediaSelectionObserver {
            NotificationCenter.default.removeObserver(mediaSelectionObserver)
            self.mediaSelectionObserver = nil
        }
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        playerStatusObservation?.invalidate()
        playerStatusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        startupWorkItem?.cancel()
        startupWorkItem = nil
        startupProbeTask?.cancel()
        startupProbeTask = nil
        postStartStallWorkItem?.cancel()
        postStartStallWorkItem = nil
        invalidatePlaybackTransport()
    }

    private func playbackProfileIsStillActive(_ reason: String) -> Bool {
        if ProfileManager.shared.isStillActive(playbackOwnerProfileID),
           playbackProfileAuthority.progress.map(
               ProgressManager.shared.profileMutationAuthorityIsCurrent
           ) == true {
            return true
        }
        if reportedAbandonedProfileWrites.insert(reason).inserted {
            Logger.shared.log(
                "NormalPlayer: abandoned \(reason) because the session's profile is no longer active",
                type: "Progress"
            )
        }
        return false
    }

    private func postPlayerDidCloseNotification() {
        var userInfo: [String: Any] = [:]
        if let mediaInfo {
            switch mediaInfo {
            case .movie(let id, _, _, _):
                userInfo["tmdbId"] = id
                userInfo["isMovie"] = true
            case .episode(let showId, _, _, _, _, _):
                userInfo["tmdbId"] = showId
                userInfo["isMovie"] = false
            }
        }
        NotificationCenter.default.post(name: .playerDidClose, object: self, userInfo: userInfo)
    }

    private func beginMediaStatePlaybackLeaseIfNeeded() {
        guard mediaInfo != nil, !hasBegunMediaStatePlaybackLease else { return }
        hasBegunMediaStatePlaybackLease = true
        MediaStatePlaybackLease.begin()
    }

    private func finishMediaStatePlaybackLeaseIfNeeded() {
        guard hasBegunMediaStatePlaybackLease, !hasEndedMediaStatePlaybackLease else { return }
        hasEndedMediaStatePlaybackLease = true
        MediaStatePlaybackLease.end()
    }

    private func persistCurrentProgressForAccountBoundary() {
        guard playbackProfileIsStillActive("the final position write") else { return }
        guard let mediaInfo,
              let item = player?.currentItem else { return }
        let currentTime = player?.currentTime().seconds ?? .nan
        let duration = item.duration.seconds
        guard currentTime.isFinite,
              duration.isFinite,
              currentTime >= 0,
              duration >= 5,
              currentTime <= duration else { return }

        switch mediaInfo {
        case .movie(let id, let title, let posterURL, _):
            ProgressManager.shared.updateMovieProgress(
                movieId: id,
                title: title,
                currentTime: currentTime,
                totalDuration: duration,
                posterURL: posterURL,
                playbackContext: episodePlaybackContext,
                owner: playbackOwnerProfileID
            )
        case .episode(let showId, let seasonNumber, let episodeNumber, let showTitle, let showPosterURL, let isAnime):
            ProgressManager.shared.updateEpisodeProgress(
                showId: showId,
                seasonNumber: seasonNumber,
                episodeNumber: episodeNumber,
                currentTime: currentTime,
                totalDuration: duration,
                showTitle: showTitle,
                showPosterURL: showPosterURL,
                playbackContext: episodePlaybackContext?.forEpisodeNumber(episodeNumber),
                isAnime: isAnime || episodePlaybackContext?.hasAnimeMediaId == true,
                owner: playbackOwnerProfileID
            )
        }
    }

    private func finalizePlaybackSessionIfNeeded(persistLatestPosition: Bool = false) {
        guard !hasFinalizedPlaybackSession else { return }
        playbackIntentIsPlaying = false
        playbackIntentGeneration &+= 1
        unintendedPauseResumeWorkItem?.cancel()
        hasFinalizedPlaybackSession = true
        releaseEphemeralProxyOwnership()
        playbackLoadGeneration &+= 1
        onAutomaticPlaybackFallback = nil
        startupWorkItem?.cancel()
        startupProbeTask?.cancel()
        postStartStallWorkItem?.cancel()
        player?.pause()
        if persistLatestPosition {
            persistCurrentProgressForAccountBoundary()
        }
        ProgressManager.shared.flushPendingSave()
        postPlayerDidCloseNotification()
        finishMediaStatePlaybackLeaseIfNeeded()
    }

    @objc private func handleMediaStateAccountBoundary() {

        guard hasBegunMediaStatePlaybackLease, !hasEndedMediaStatePlaybackLease else { return }
#if os(iOS)
        stopPictureInPictureForTeardown()
#endif
        finalizePlaybackSessionIfNeeded(persistLatestPosition: true)
        tearDownPlaybackObservers()
#if os(iOS)
        isPictureInPictureActiveOrStarting = false
        isRestoringFromPictureInPicture = false
        pictureInPictureSessionRetainer = nil
#endif
        player = nil
        dismiss(animated: false)
    }

    private func handleActiveProfileWillChange(to incomingProfileID: UUID) {
        guard incomingProfileID != playbackOwnerProfileID,
              !hasFinalizedPlaybackSession else { return }
        Logger.shared.log(
            "NormalPlayer: closing playback before its owning profile changes",
            type: "Player"
        )
        if hasBegunMediaStatePlaybackLease, !hasEndedMediaStatePlaybackLease {
            handleMediaStateAccountBoundary()
            return
        }
        player?.pause()
#if os(iOS)
        stopPictureInPictureForTeardown()
#endif
        releaseEphemeralProxyOwnership()
        tearDownPlaybackObservers()
#if os(iOS)
        isPictureInPictureActiveOrStarting = false
        isRestoringFromPictureInPicture = false
        pictureInPictureSessionRetainer = nil
#endif
        player = nil
        dismiss(animated: false)
    }

    @objc private func handleActiveProfileDidChange() {

        guard !hasFinalizedPlaybackSession, shouldStopPlaybackForActiveProfile() else { return }
        Logger.shared.log(
            "NormalPlayer: stopping playback because the newly active profile may not see this title",
            type: "Player"
        )
        player?.pause()
#if os(iOS)
        stopPictureInPictureForTeardown()
#endif

        finalizePlaybackSessionIfNeeded(persistLatestPosition: true)
        tearDownPlaybackObservers()
#if os(iOS)
        isPictureInPictureActiveOrStarting = false
        isRestoringFromPictureInPicture = false
        pictureInPictureSessionRetainer = nil
#endif
        player = nil
        dismiss(animated: false)
    }

    private func shouldStopPlaybackForActiveProfile() -> Bool {
        guard ProfileManager.shared.isKidsModeActive else { return false }
        guard let request = kidsGateRequestForCurrentPlayback() else { return true }
        return KidsPlaybackGate.decision(for: request) != .allow
    }

    private func kidsGateRequestForCurrentPlayback() -> PlaybackRequest? {
        guard let mediaInfo else { return nil }
        return PlaybackRequest(
            url: configuredRequest?.url ?? URL(fileURLWithPath: "/"),
            mediaInfo: mediaInfo,
            kidsPolicyDetails: configuredRequest?.kidsPolicyDetails,
            episodePlaybackContext: episodePlaybackContext,
            title: configuredRequest?.title ?? "",
            isAnime: configuredRequest?.isAnime ?? false
        )
    }

    deinit {
        NotificationCenter.default.post(
            name: .playerInterfaceCoverageDidChange,
            object: nil,
            userInfo: PlayerInterfaceCoverageNotification.userInfo(
                covered: false,
                playerIdentifier: playerInterfaceCoverageIdentifier,
                sceneSessionIdentifier: nil
            )
        )
        Logger.shared.breadcrumb("NormalPlayer deinit entry playbackDidStart=\(playbackDidStart)")
        // PlaybackCoordinator is @MainActor; deinit is nonisolated. Never trap
        // on assumeIsolated if the last release happens off the main thread.
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                PlaybackCoordinator.shared.notePlaybackClosedCleanly(engine: .avPlayer)
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    PlaybackCoordinator.shared.notePlaybackClosedCleanly(engine: .avPlayer)
                }
            }
        }
        // Explicitly invalidate KVO and remove AVPlayer time observers so the
        // player/item cannot be deallocated with observers still registered
        // (e.g. swipe-dismiss paths that never reached closeAVPlayer()).
        itemStatusObservation?.invalidate()
        playerStatusObservation?.invalidate()
        timeControlObservation?.invalidate()
#if os(iOS)
        pictureInPicturePossibleObservation?.invalidate()
#endif
        if let token = timeObserverToken { player?.removeTimeObserver(token) }
        if let token = startupTimeObserverToken { player?.removeTimeObserver(token) }
        if let token = interfaceTimeObserverToken { player?.removeTimeObserver(token) }
        if let naturalEndObserver { NotificationCenter.default.removeObserver(naturalEndObserver) }
        if let autoplayTimeJumpObserver { NotificationCenter.default.removeObserver(autoplayTimeJumpObserver) }
        NotificationCenter.default.removeObserver(self)

        releaseEphemeralProxyOwnership()
        invalidatePlaybackTransport()
        finishMediaStatePlaybackLeaseIfNeeded()
    }

#if os(iOS)
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hasViewDisappeared = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        playbackHandoffHasAppeared = true
        hasViewDisappeared = false
        isRestoringFromPictureInPicture = false
        originatingWindowScene = view.window?.windowScene ?? originatingWindowScene
        playerInterfaceWindowScene = view.window?.windowScene ?? playerInterfaceWindowScene
        presentationController?.delegate = self
        applyPlaybackLockState(capturingOrientationIfNeeded: true)
        postPlayerInterfaceCoverage(covered: true)
        if let pendingPlaybackFailureAlert {
            self.pendingPlaybackFailureAlert = nil
            presentPlaybackFailureAlert(pendingPlaybackFailureAlert)
        }
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if let lockedMask = PlayerPlaybackLockSettings.lockedOrientationMask() {
            return lockedMask
        }
        if ProfileSettingsStore.active.bool(forKey: "alwaysLandscape") {
            return .landscape
        } else {
            return .all
        }
    }

    override var shouldAutorotate: Bool {
        !PlayerPlaybackLockSettings.isLocked()
    }

    /// Rotation empty-screen guard (2027-01-02): the AVPlayerLayer
    /// is the surface view's backing layer and resizes with it,
    /// but a PiP/controls cycle can leave the surface or layer
    /// hidden/transparent, with stale contentsScale/videoGravity,
    /// at the new landscape size. Reassert the visible surface
    /// at the final bounds (never while PiP owns the layer) and
    /// log shape only. Playback intent/pause state untouched.
    private func reassertPlayerSurfaceVisible(reason: String) {
        guard !isPictureInPictureActiveOrStarting,
              !hasFinalizedPlaybackSession else { return }
        playerSurfaceView.isHidden = false
        playerSurfaceView.alpha = 1.0
        let layer = playerSurfaceView.playerLayer
        layer.isHidden = false
        layer.opacity = 1.0
        layer.videoGravity = .resizeAspect
        let scale = view.window?.screen.nativeScale ?? UIScreen.main.nativeScale
        if scale > 0 {
            playerSurfaceView.contentScaleFactor = scale
            layer.contentsScale = scale
        }
        playerSurfaceView.setNeedsLayout()
        playerSurfaceView.layoutIfNeeded()
        layer.setNeedsDisplay()
        Logger.shared.log(
            "NormalPlayer surface reassert reason=\(reason) view=\(String(format: "%.0fx%.0f", view.bounds.width, view.bounds.height)) surface=\(String(format: "%.0fx%.0f", playerSurfaceView.bounds.width, playerSurfaceView.bounds.height)) layer=\(String(format: "%.0fx%.0f", layer.bounds.width, layer.bounds.height)) hidden=\(playerSurfaceView.isHidden)/\(layer.isHidden) alpha=\(String(format: "%.2f", playerSurfaceView.alpha)) opacity=\(String(format: "%.2f", layer.opacity)) readyForDisplay=\(layer.isReadyForDisplay) playerAttached=\(layer.player != nil) itemStatus=\(player?.currentItem?.status.rawValue ?? -1)",
            type: "Player"
        )
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Keep the surface pinned/visible through every layout
        // pass, including intermediate rotation sizes; cheap
        // property reasserts only, no logging here.
        guard !isPictureInPictureActiveOrStarting,
              !hasFinalizedPlaybackSession,
              view.bounds.width > 0, view.bounds.height > 0 else { return }
        if playerSurfaceView.isHidden || playerSurfaceView.alpha < 1.0
            || playerSurfaceView.playerLayer.isHidden
            || playerSurfaceView.playerLayer.opacity < 1.0 {
            reassertPlayerSurfaceVisible(reason: "layout")
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        // AVPlayerLayer is the surface view's backing layer, so it resizes
        // with the view; force a clean layout pass at the final size so
        // controls/scrubber don't keep portrait geometry after rotating
        // to landscape. Rotation must never close or stop the player:
        // mark the transition so failure/handoff dismissal defers,
        // and capture the playing state to restore it verbatim.
        isInSizeTransition = true
        sizeTransitionGeneration += 1
        let generation = sizeTransitionGeneration
        pictureInPictureController?.canStartPictureInPictureAutomaticallyFromInline = false
        // Intent, not momentary status: buffering/waiting reads
        // not-playing, and the old restore then paused content
        // that started during the transition.
        let wasPlaying = playbackIntentIsPlaying
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.view.setNeedsLayout()
            self?.view.layoutIfNeeded()
        }, completion: { [weak self] _ in
            guard let self else { return }
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
            self.reassertPlayerSurfaceVisible(reason: "rotation-complete")
            self.mediaControlsController?.refreshSelectionState()
            self.mediaControlsController?.raiseControlIconsAboveGlass()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.sizeTransitionGeneration == generation else { return }
                self.isInSizeTransition = false
                if !self.hasFinalizedPlaybackSession,
                   !self.isHandingOffPlaybackEngine,
                   !self.isPictureInPictureActiveOrStarting,
                   let player = self.player {
                    // Rotation never originates a pause; only
                    // resume when intent is still playing.
                    if wasPlaying, self.playbackIntentIsPlaying,
                       player.timeControlStatus == .paused {
                        self.playAtDefaultSpeed()
                    }
                }
                self.reassertPlayerSurfaceVisible(reason: "rotation-settled")
                self.pictureInPictureController?.canStartPictureInPictureAutomaticallyFromInline =
                    ProfileSettingsStore.active.bool(forKey: "mpvAppExitPictureInPictureEnabled")
                let deferred = self.deferredUntilSizeTransitionEnds
                self.deferredUntilSizeTransitionEnds = []
                deferred.forEach { $0() }
            }
        })
    }

    private func setupHoldGesture() {
        holdGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleHoldGesture(_:)))
        holdGesture?.minimumPressDuration = 0.5
        holdGesture?.cancelsTouchesInView = false
        holdGesture?.delegate = self
        if let holdGesture = holdGesture {
            view.addGestureRecognizer(holdGesture)
        }
    }

    private func setupDoubleTapGesture() {
        let gesture = PlayerDoubleTapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        gesture.cancelsTouchesInView = false
        gesture.delegate = self
        view.addGestureRecognizer(gesture)
        doubleTapGesture = gesture
    }

    private func setupMediaControlsVisibilityGesture() {

        let touchDownGesture = UILongPressGestureRecognizer(
            target: self,
            action: #selector(handleMediaControlsTouchDown(_:))
        )
        touchDownGesture.minimumPressDuration = 0
        touchDownGesture.allowableMovement = 18
        touchDownGesture.cancelsTouchesInView = false
        touchDownGesture.delegate = self
        view.addGestureRecognizer(touchDownGesture)
        mediaControlsTouchDownGesture = touchDownGesture

        let gesture = UITapGestureRecognizer(
            target: self,
            action: #selector(handleMediaControlsVisibilityTap(_:))
        )
        gesture.cancelsTouchesInView = false
        gesture.delegate = self
        if let doubleTapGesture {
            gesture.require(toFail: doubleTapGesture)
        }
        view.addGestureRecognizer(gesture)
        mediaControlsTapGesture = gesture
    }

    @objc private func handleMediaControlsTouchDown(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began,
              let mediaControlsController else { return }
        mediaControlsWereVisibleAtTouchDown = mediaControlsController.controlsAreVisible
    }

    @objc private func handleMediaControlsVisibilityTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        mediaControlsController?.finishSurfaceTap(
            startedWithControlsVisible: mediaControlsWereVisibleAtTouchDown
        )
    }

    @objc private func handleDoubleTap(_ gesture: PlayerDoubleTapGestureRecognizer) {
        guard gesture.state == .ended,
              !UIAccessibility.isVoiceOverRunning,
              ProfileSettingsStore.active.object(forKey: "playerDoubleTapSeekEnabled") == nil
                || ProfileSettingsStore.active.bool(forKey: "playerDoubleTapSeekEnabled"),
              let player else { return }
        let location = gesture.location(in: view)
        let width = max(view.bounds.width, 1)
        let direction: Double
        if location.x <= width * 0.4 {
            direction = -1
        } else if location.x >= width * 0.6 {
            direction = 1
        } else {
            return
        }
        autoplayEndGeneration = nil
        let saved = ProfileSettingsStore.active.double(forKey: "playerDoubleTapSeekSeconds")
        let interval = min(max(saved > 0 ? saved : 10, 5), 60)
        let current = player.currentTime().seconds
        guard current.isFinite else { return }
        let duration = player.currentItem?.duration.seconds ?? .nan
        let unclamped = current + direction * interval
        let target = duration.isFinite && duration > 0
            ? min(max(unclamped, 0), duration)
            : max(unclamped, 0)
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: CMTime(seconds: 0.1, preferredTimescale: 600),
            toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600)
        )
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === doubleTapGesture {
            guard !UIAccessibility.isVoiceOverRunning,
                  ProfileSettingsStore.active.object(forKey: "playerDoubleTapSeekEnabled") == nil
                    || ProfileSettingsStore.active.bool(forKey: "playerDoubleTapSeekEnabled") else { return false }
            let location = touch.location(in: view)
            let width = max(view.bounds.width, 1)
            guard location.x <= width * 0.4 || location.x >= width * 0.6 else { return false }
        }
        var touchedView: UIView? = touch.view
        while let candidate = touchedView {
            if candidate is UIControl { return false }
            touchedView = candidate.superview
        }
        return true
    }

    private func setupPictureInPictureHandling() {
        let defaults = ProfileSettingsStore.active
        let pictureInPictureEnabled = defaults.object(forKey: "mpvPictureInPictureEnabled") as? Bool ?? true
        let automaticPictureInPictureEnabled = defaults.bool(forKey: "mpvAppExitPictureInPictureEnabled")
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              pictureInPictureEnabled else { return }
        guard let controller = AVPictureInPictureController(
            playerLayer: playerSurfaceView.playerLayer
        ) else { return }
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = automaticPictureInPictureEnabled
        pictureInPictureController = controller
        pictureInPicturePossibleObservation = controller.observe(
            \.isPictureInPicturePossible,
            options: [.initial, .new]
        ) { [weak self] controller, _ in
            DispatchQueue.main.async { [weak self] in
                self?.mediaControlsController?.setPictureInPictureAvailable(
                    controller.isPictureInPicturePossible
                )
            }
        }
    }

    private func stopPictureInPictureForTeardown() {
        guard isPictureInPictureActiveOrStarting
                || pictureInPictureController?.isPictureInPictureActive == true else { return }
        pictureInPictureController?.stopPictureInPicture()
    }

    func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        autoplayEndGeneration = nil
        isPictureInPictureActiveOrStarting = true
        pictureInPictureSessionRetainer = self
    }

    func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        isPictureInPictureActiveOrStarting = true
        // Never dismiss for a PiP start that rotation triggered:
        // only a real backgrounding/explicit PiP while settled.
        if !isInSizeTransition,
           UIApplication.shared.applicationState == .active,
           presentingViewController != nil {
            dismiss(animated: true)
        }
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        isPictureInPictureActiveOrStarting = false
        pictureInPictureSessionRetainer = nil
        mediaControlsController?.showTemporarily()
        if hasViewDisappeared {
            finalizePlaybackSessionIfNeeded()
            tearDownPlaybackObservers()
        }
    }

    func pictureInPictureControllerWillStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {

    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        isPictureInPictureActiveOrStarting = false
        if hasViewDisappeared, !isRestoringFromPictureInPicture {
            finalizePlaybackSessionIfNeeded()
            tearDownPlaybackObservers()
        }
        isRestoringFromPictureInPicture = false
        pictureInPictureSessionRetainer = nil
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        isRestoringFromPictureInPicture = true
        restoreUserInterfaceAfterPictureInPicture(
            completionHandler: completionHandler,
            remainingRunLoopRetries: 1
        )
    }

    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        autoplayEndGeneration = nil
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
        pictureInPictureSessionRetainer = nil
        if hasViewDisappeared {
            finalizePlaybackSessionIfNeeded()
            tearDownPlaybackObservers()
        }
    }

    func playerViewControllerWillStopPictureInPicture(_ playerViewController: AVPlayerViewController) {

    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        isPictureInPictureActiveOrStarting = false
        if hasViewDisappeared, !isRestoringFromPictureInPicture {
            finalizePlaybackSessionIfNeeded()
            tearDownPlaybackObservers()
        }
        isRestoringFromPictureInPicture = false
        pictureInPictureSessionRetainer = nil
    }

    func playerViewController(_ playerViewController: AVPlayerViewController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        isRestoringFromPictureInPicture = true
        restoreUserInterfaceAfterPictureInPicture(
            completionHandler: completionHandler,
            remainingRunLoopRetries: 1
        )
    }

    private func restoreUserInterfaceAfterPictureInPicture(
        completionHandler: @escaping (Bool) -> Void,
        remainingRunLoopRetries: Int
    ) {
        let activeScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let candidateScenes: [UIWindowScene]
        if let originatingWindowScene,
           originatingWindowScene.activationState != .unattached {

            candidateScenes = [originatingWindowScene]
        } else {

            candidateScenes = activeScenes
        }

        let topVC = candidateScenes.lazy.compactMap { scene -> UIViewController? in
            let window = scene.windows.first(where: { $0.isKeyWindow && $0.rootViewController != nil })
                ?? scene.windows.first(where: {
                    !$0.isHidden
                        && $0.alpha > 0
                        && $0.windowLevel == .normal
                        && $0.rootViewController != nil
                })
                ?? (scene.activationState == .foregroundActive
                    ? scene.windows.first(where: { $0.rootViewController != nil })
                    : nil)
            return window?.rootViewController?.topmostViewController()
        }.first

        if let topVC {
            if topVC != self {
                topVC.present(self, animated: true) {
                    self.hasViewDisappeared = false
                    self.isRestoringFromPictureInPicture = false
                    completionHandler(true)
                }
            } else {
                hasViewDisappeared = false
                isRestoringFromPictureInPicture = false
                completionHandler(true)
            }
            return
        }

        guard remainingRunLoopRetries > 0 else {
            isRestoringFromPictureInPicture = false
            completionHandler(false)
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                completionHandler(false)
                return
            }
            self.restoreUserInterfaceAfterPictureInPicture(
                completionHandler: completionHandler,
                remainingRunLoopRetries: remainingRunLoopRetries - 1
            )
        }
    }

    @objc private func handleHoldGesture(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            beginHoldSpeed()
        case .ended, .cancelled:
            endHoldSpeed()
        default:
            break
        }
    }
#endif

    private func beginHoldSpeed() {
        guard let player,
              player.timeControlStatus == .playing,
              player.rate > 0 else { return }
        originalRate = player.rate
        isHoldSpeedActive = true
        let store = ProfileSettingsStore.active
        let savedSpeed = store.double(forKey: "holdSpeedPlayer")
        let sanitizedSpeed = PlayerSettingsStore.sanitizedNumericSetting(
            savedSpeed,
            default: 2,
            range: 0.1...3
        )
        if savedSpeed != sanitizedSpeed {
            store.set(sanitizedSpeed, forKey: "holdSpeedPlayer")
        }
        player.rate = Float(sanitizedSpeed)
    }

    private func endHoldSpeed() {
        guard isHoldSpeedActive else { return }
        isHoldSpeedActive = false
        guard let player else { return }
        if #available(iOS 16.0, tvOS 16.0, *) {
            player.defaultRate = originalRate
        }
        if player.timeControlStatus != .paused {

            player.rate = originalRate
        }
    }

    func playAtDefaultSpeed() {
        playbackIntentIsPlaying = true
        let savedSpeed = ProfileSettingsStore.active.double(forKey: "defaultPlaybackSpeed")
        let speed = Float(savedSpeed > 0 ? min(max(savedSpeed, 0.25), 3.0) : 1.0)
        Logger.shared.breadcrumb("NormalPlayer playAtDefaultSpeed speed=\(speed) player=\(player != nil) item=\(player?.currentItem != nil)")
        guard let player else { return }
        if abs(speed - 1.0) < 0.01 {
            player.play()
        } else {
            player.playImmediately(atRate: speed)
        }
    }

    private func setupPlaybackStartupMonitoring() {
        guard let player else { return }

        playbackLoadGeneration &+= 1
        let generation = playbackLoadGeneration
        startupLastObservedTime = nil
        startupProgressAdvanceCount = 0
        startupProbeTask?.cancel()
        startupProbeTask = nil
        postStartStallWorkItem?.cancel()
        postStartStallWorkItem = nil

        itemStatusObservation?.invalidate()
        playerStatusObservation?.invalidate()
        timeControlObservation?.invalidate()
        // The previous periodic time observer must be removed from the player
        // before its token is overwritten, otherwise it leaks and can never
        // be removed before the player is deallocated.
        if let token = startupTimeObserverToken {
            player.removeTimeObserver(token)
            startupTimeObserverToken = nil
        }

        itemStatusObservation = player.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.playbackLoadGeneration == generation,
                      !self.hasFinalizedPlaybackSession,
                      !self.isHandingOffPlaybackEngine,
                      self.player?.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.handleItemReady()
                case .failed:
                    self.handlePlaybackStartupFailure(item.error?.localizedDescription ?? "AVPlayer could not load this stream", isSourceFailure: true)
                default:
                    break
                }
            }
        }

        playerStatusObservation = player.observe(\.status, options: [.initial, .new]) { [weak self] player, _ in
            DispatchQueue.main.async { [weak self, weak player] in
                guard let self,
                      let player,
                      self.playbackLoadGeneration == generation,
                      !self.hasFinalizedPlaybackSession,
                      !self.isHandingOffPlaybackEngine,
                      self.player === player,
                      player.status == .failed else { return }
                self.handlePlaybackStartupFailure(
                    player.error?.localizedDescription ?? "AVPlayer could not open this stream",
                    isSourceFailure: true
                )
            }
        }

        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            if player.timeControlStatus == .playing {
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.playbackLoadGeneration == generation,
                          !self.hasFinalizedPlaybackSession,
                          !self.isHandingOffPlaybackEngine else { return }
                    self.postStartStallWorkItem?.cancel()
                    self.postStartStallWorkItem = nil
                    self.unintendedPauseResumeAttempts = 0
                    self.unintendedPauseResumeWorkItem?.cancel()
                    self.unintendedPauseResumeWorkItem = nil
                }
            } else if player.timeControlStatus == .paused {
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.playbackLoadGeneration == generation,
                          !self.hasFinalizedPlaybackSession,
                          !self.isHandingOffPlaybackEngine else { return }
                    self.postStartStallWorkItem?.cancel()
                    self.postStartStallWorkItem = nil
                    if self.playbackIntentIsPlaying {
                        self.scheduleUnintendedPauseResume(
                            reason: "time-control-paused-intent-playing"
                        )
                    }
                }
            } else if player.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.playbackLoadGeneration == generation,
                          !self.hasFinalizedPlaybackSession,
                          !self.isHandingOffPlaybackEngine else { return }
                    self.schedulePostStartStallRecoveryIfNeeded()
                }
            }
        }

        startupTimeObserverToken = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC)),
            queue: .main
        ) { [weak self, weak player] time in
            guard let self,
                  self.playbackLoadGeneration == generation,
                  !self.hasFinalizedPlaybackSession,
                  !self.isHandingOffPlaybackEngine else { return }
            let seconds = time.seconds
            guard seconds.isFinite,
                  seconds >= 0,
                  player?.timeControlStatus == .playing else { return }
            if let previous = self.startupLastObservedTime {
                if seconds > previous + 0.05 {
                    self.startupProgressAdvanceCount += 1
                } else if seconds + 0.5 < previous {
                    self.startupProgressAdvanceCount = 0
                }
            }
            self.startupLastObservedTime = seconds
            if self.startupProgressAdvanceCount >= 2 {
                self.markPlaybackStarted()
            }
        }

        if let context = effectiveFailureContext(),
           let url = URL(string: context.streamURL) {

            if automaticallyFallsBackToMolten || !url.isFileURL {
                schedulePlaybackStartupCheck(
                    url: url,
                    headers: context.headers,
                    delay: automaticallyFallsBackToMolten ? 15 : 35
                )
            }
        }
    }

    private func handleItemReady() {
        applyInitialResumePositionIfNeeded()
#if os(iOS)
        mediaControlsController?.refreshMediaOptions()
        scheduleMediaSelection()
#endif
    }

    private func schedulePlaybackStartupCheck(url: URL, headers: [String: String], delay: TimeInterval) {
        startupWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  self.committedSourceSelectionID == nil,
                  !self.playbackDidStart,
                  !self.playbackFailureHandled else { return }
            if self.automaticallyFallsBackToMolten,
               self.onAutomaticPlaybackFallback != nil {
                self.handlePlaybackStartupFailure(
                    "AVPlayer did not begin playback within 15 seconds.",
                    isSourceFailure: false
                )
                return
            }
            self.runPlaybackStartupProbe(url: url, headers: headers)
        }
        startupWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func markPlaybackStarted() {
        guard !playbackDidStart,
              !hasFinalizedPlaybackSession,
              !isHandingOffPlaybackEngine else { return }
        playbackDidStart = true
        classifiedStartupRetryKey = nil
        classifiedStartupRetryCount = 0
        Logger.shared.breadcrumb("NormalPlayer playback confirmed")
        PlaybackCoordinator.shared.notePlaybackConfirmed(engine: .avPlayer)
        startupWorkItem?.cancel()
        startupProbeTask?.cancel()
        startupProbeTask = nil
        if let context = playbackLaunchContext {
            SourceHealthStore.shared.recordPlaybackSuccess(sourceId: context.sourceId, sourceName: context.sourceName)
        }
    }

    private func runPlaybackStartupProbe(url: URL, headers: [String: String]) {
        let generation = playbackLoadGeneration
        startupProbeTask?.cancel()
        startupProbeTask = Task { [weak self] in
            let result = await SourceHealthMonitor.shared.probeStream(url: url, headers: headers)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self,
                      self.playbackLoadGeneration == generation,
                      self.committedSourceSelectionID == nil,
                      !self.playbackDidStart,
                      !self.playbackFailureHandled else { return }
                self.startupProbeTask = nil
                switch result {
                case .reachable:
                    self.slowProbeCount += 1
                    if self.slowProbeCount >= 3 {
                        self.handlePlaybackStartupFailure(
                            "The stream is reachable, but AVPlayer remained idle.",
                            isSourceFailure: false
                        )
                    } else {
                        self.schedulePlaybackStartupCheck(url: url, headers: headers, delay: 20)
                    }
                case .slowOrIndeterminate(let reason):
                    self.slowProbeCount += 1
                    if self.slowProbeCount >= 3 {
                        self.handlePlaybackStartupFailure("Playback is taking too long: \(reason)", isSourceFailure: false)
                    } else {
                        self.schedulePlaybackStartupCheck(url: url, headers: headers, delay: 20)
                    }
                case .networkUnavailable:
                    self.handlePlaybackStartupFailure("No internet connection is available.", isSourceFailure: false)
                case .sourceFailed(let reason):
                    self.handlePlaybackStartupFailure(reason, isSourceFailure: true)
                }
            }
        }
    }

    private func handlePlaybackStartupFailure(_ message: String, isSourceFailure: Bool) {
        if isInSizeTransition, !hasFinalizedPlaybackSession {
            deferUntilSizeTransitionEnds { [weak self] in
                self?.handlePlaybackStartupFailure(message, isSourceFailure: isSourceFailure)
            }
            return
        }
        guard !playbackDidStart,
              !playbackFailureHandled,
              committedSourceSelectionID == nil,
              !hasFinalizedPlaybackSession,
              !isHandingOffPlaybackEngine,
              let context = effectiveFailureContext() else { return }
        // Classified recoverable failures get bounded silent
        // retries with backoff — including in Auto Mode, before
        // alternate-engine / next-stream fallthrough — instead
        // of dead-ending on first failure (2027-01-02).
        let classification = PlaybackFailureClassifier.classify(message: message)
        Logger.shared.log(
            "[PlaybackFailure] engine=avplayer \(classification.diagnosticToken) sourceFailure=\(isSourceFailure) autoMode=\(context.autoMode) attempt=\(classifiedStartupRetryCount)",
            type: "PlaybackFailure"
        )
        if classification.retrySameStreamMax > 0 {
            let retryKey = context.streamURL
            if classifiedStartupRetryKey != retryKey {
                classifiedStartupRetryKey = retryKey
                classifiedStartupRetryCount = 0
            }
            if classifiedStartupRetryCount < classification.retrySameStreamMax {
                classifiedStartupRetryCount += 1
                startupWorkItem?.cancel()
                let delay = classifiedStartupRetryCount == 1 ? 1.5 : 4.0
                Logger.shared.log(
                    "[PlaybackFailure] engine=avplayer retry \(classifiedStartupRetryCount)/\(classification.retrySameStreamMax) after \(delay)s \(classification.diagnosticToken)",
                    type: "PlaybackFailure"
                )
                let generation = playbackLoadGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, !self.hasFinalizedPlaybackSession,
                          !self.playbackDidStart,
                          self.playbackLoadGeneration == generation else { return }
                    self.retryPlaybackAfterFailure()
                }
                return
            }
        }
        playbackFailureHandled = true
        startupWorkItem?.cancel()

        let elapsedMilliseconds = Int(
            max(0, Date().timeIntervalSince(context.traceCreatedAt) * 1_000).rounded()
        )
        Logger.shared.log(
            "[PlaybackTrace \(context.traceID)] owner=appPlayer stage=startup-failure engine=avplayer sourceID=\(context.sourceId) attribution=\(isSourceFailure ? "providerUpstream" : "app") elapsedMs=\(elapsedMilliseconds)",
            type: "PlaybackTrace"
        )
        let report = PlaybackFailureReport(context: context, message: message, isSourceFailure: isSourceFailure)
        if let onAutomaticPlaybackFallback,
           (automaticallyFallsBackToMolten
                || PlaybackEngineRetryPolicy.shouldTryAlternateEngine(message: message)) {
            Logger.shared.log(
                "NormalPlayer: AVPlayer startup failed; handing the same request to Molten reason=\(message)",
                type: "Player"
            )
            self.onAutomaticPlaybackFallback = nil
            isHandingOffPlaybackEngine = true
            onAutomaticPlaybackFallback(report)
            return
        }

        if playbackLaunchContext != nil {
            SourceHealthStore.shared.recordPlaybackFailure(
                sourceId: context.sourceId,
                sourceName: context.sourceName,
                reason: message,
                isSourceFailure: isSourceFailure
            )
        }

        if context.autoMode, isCoordinatorEngineFallback, onPlaybackStartupFailure == nil {
            showCoordinatorFallbackFailureAlert(report)
        } else if context.autoMode, onPlaybackStartupFailure != nil {
            dismissAndReportPlaybackFailure(report)
        } else {
            showManualPlaybackFailureAlert(report)
        }
    }

    private func showCoordinatorFallbackFailureAlert(_ report: PlaybackFailureReport) {
        // Both players failed. Same short card: Retry retries this
        // stream; Cancel closes, handing the failure back to Auto
        // Mode (another source) when that callback is armed.
        let failure = PandoraPlaybackFailureViewController(
            logDetail: report.message,
            onRetry: { [weak self] in self?.retryPlaybackAfterFailure() },
            onCancel: { [weak self] in
                guard let self else { return }
                if self.onPlaybackStartupFailure != nil {
                    self.dismissAndReportPlaybackFailure(report)
                } else {
                    self.closeAVPlayer()
                }
            }
        )
        presentPlaybackFailureAlert(failure)
    }

    private func showManualPlaybackFailureAlert(_ report: PlaybackFailureReport) {
        // Only "Playback Failed" + Cancel/Retry is shown; the raw
        // message (which can contain the stream URL) is logged only.
        let failure = PandoraPlaybackFailureViewController(
            logDetail: report.message,
            onRetry: { [weak self] in self?.retryPlaybackAfterFailure() },
            onCancel: { [weak self] in self?.closeAVPlayer() }
        )
        presentPlaybackFailureAlert(failure)
    }

    private func presentPlaybackFailureAlert(_ alert: PandoraPlaybackFailureViewController) {
        guard !hasFinalizedPlaybackSession,
              !isBeingDismissed else { return }
        guard viewIfLoaded?.window != nil else {

            pendingPlaybackFailureAlert = alert
            return
        }
        if isBeingPresented, let transitionCoordinator {
            transitionCoordinator.animate(alongsideTransition: nil) { [weak self] _ in
                self?.presentPlaybackFailureAlert(alert)
            }
            return
        }
        if let presentedViewController {
            presentedViewController.dismiss(animated: true) { [weak self] in
                self?.presentPlaybackFailureAlert(alert)
            }
            return
        }
        present(alert, animated: true)
    }

    private func dismissAndReportPlaybackFailure(_ report: PlaybackFailureReport) {
        if isInSizeTransition, !hasFinalizedPlaybackSession {
            deferUntilSizeTransitionEnds { [weak self] in
                self?.dismissAndReportPlaybackFailure(report)
            }
            return
        }
        if playbackDidStart, !hasFinalizedPlaybackSession {
            Logger.shared.breadcrumb("NormalPlayer dismissAndReportPlaybackFailure dropped: playback started")
            return
        }
        let callback = onPlaybackStartupFailure
        releaseEphemeralProxyOwnership()
        player?.pause()
        if presentingViewController != nil {
            dismiss(animated: true) {
                callback?(report)
            }
        } else {
            callback?(report)
        }
    }

    func playbackEngineHandoffDidFail(_ report: PlaybackFailureReport) {
        // The window is transiently nil during rotation; dropping
        // the verdict here left a dead player on screen.
        if isInSizeTransition, !hasFinalizedPlaybackSession {
            deferUntilSizeTransitionEnds { [weak self] in
                self?.playbackEngineHandoffDidFail(report)
            }
            return
        }
        guard !isBeingDismissed, viewIfLoaded?.window != nil else { return }
        isHandingOffPlaybackEngine = false
        onAutomaticPlaybackFallback = nil
        playbackFailureHandled = true
        if report.context.autoMode, onPlaybackStartupFailure != nil {
            dismissAndReportPlaybackFailure(report)
        } else {
            showManualPlaybackFailureAlert(report)
        }
    }

    private func effectiveFailureContext() -> PlaybackLaunchContext? {
        if let playbackLaunchContext { return playbackLaunchContext }
        guard let request = configuredRequest else { return nil }
        return PlaybackLaunchContext(
            sourceId: request.url.isFileURL ? "local-playback" : "direct-playback",
            sourceName: request.url.isFileURL ? "Downloaded Media" : "AVPlayer",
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

    private func retryPlaybackAfterFailure() {
        guard let context = effectiveFailureContext(), let sourceURL = URL(string: context.streamURL) else {
            player?.seek(to: .zero)
            playAtDefaultSpeed()
            return
        }

        let compoundRequest = configuredRequest.flatMap { PlaybackExternalAudioTransport.isCompound($0.url) ? $0 : nil }
        let url = compoundRequest?.url ?? sourceURL
        let headers = compoundRequest?.headers ?? context.headers
        let retryResumePosition = currentPosition > 0
            ? currentPosition
            : configuredRequest?.resumePosition
        playbackLoadGeneration &+= 1
        tearDownPlaybackItemObservers()

        playbackFailureHandled = false
        playbackDidStart = false
        slowProbeCount = 0
        pendingPlaybackFailureAlert = nil
        pendingResumePosition = retryResumePosition
#if os(iOS)
        nextEpisodeResolutionStarted = false
        nextEpisodeTarget = nil
        localNextEpisodeFallback = nil
        didRequestNextEpisode = false
        nextEpisodeVisibilityGeneration &+= 1
        nextEpisodeButton.layer.removeAllAnimations()
        nextEpisodeButton.isEnabled = true
        nextEpisodeButton.alpha = 0
        nextEpisodeButton.isHidden = true
#endif

        if player?.status == .failed {
            player = nil
        }
        installPlayerItem(url: url, headers: headers)
#if os(iOS)
        setupMediaControls()
#endif
        if let mediaInfo {
            setupProgressTracking(for: mediaInfo)
        }
        setupPlaybackStartupMonitoring()
        setupItemNotifications()
        setupInterfaceTimeObserver()
#if os(iOS)
        scheduleMediaSelection()
#endif
        playAtDefaultSpeed()
    }

    private func setupItemNotifications() {
        if let autoplayTimeJumpObserver {
            NotificationCenter.default.removeObserver(autoplayTimeJumpObserver)
            self.autoplayTimeJumpObserver = nil
        }
        if let naturalEndObserver {
            NotificationCenter.default.removeObserver(naturalEndObserver)
            self.naturalEndObserver = nil
        }
        if let failedToEndObserver {
            NotificationCenter.default.removeObserver(failedToEndObserver)
        }
        if let mediaSelectionObserver {
            NotificationCenter.default.removeObserver(mediaSelectionObserver)
        }
        if let playbackStalledObserver {
            NotificationCenter.default.removeObserver(playbackStalledObserver)
        }
        guard let item = player?.currentItem else { return }
        let generation = playbackLoadGeneration
        autoplayTimeJumpObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemTimeJumped,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.playbackLoadGeneration == generation else { return }
            self.autoplayEndGeneration = nil
        }
        naturalEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.playbackLoadGeneration == generation,
                  self.player?.currentItem === item else { return }
#if os(iOS)
            guard self.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
                  self.presentedViewController == nil,
                  !self.isPictureInPictureActiveOrStarting else { return }
            self.currentPosition = item.currentTime().seconds
            self.currentDuration = item.duration.seconds
            self.autoplayEndGeneration = generation
            self.attemptAutoplayNextEpisode()
#endif
        }
        failedToEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  self.playbackLoadGeneration == generation,
                  !self.hasFinalizedPlaybackSession,
                  !self.isHandingOffPlaybackEngine,
                  self.player?.currentItem === item else { return }
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            self.handleRuntimePlaybackFailure(
                error?.localizedDescription ?? "AVPlayer stopped before the video ended."
            )
        }
        playbackStalledObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self,
                  self.playbackLoadGeneration == generation,
                  !self.hasFinalizedPlaybackSession,
                  !self.isHandingOffPlaybackEngine,
                  self.player?.currentItem === item else { return }
            self.schedulePostStartStallRecoveryIfNeeded()
        }
        mediaSelectionObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.mediaSelectionDidChangeNotification,
            object: item,
            queue: .main
        ) { [weak self, weak item] _ in
            guard let self, let item,
                  self.playbackLoadGeneration == generation,
                  self.player?.currentItem === item,
                  !self.isApplyingMediaSelection else { return }
#if os(iOS)
            Task { @MainActor [weak self, weak item] in
                guard let self, let item,
                      self.playbackLoadGeneration == generation,
                      self.player?.currentItem === item else { return }
                self.mediaControlsController?.refreshSelectionState()
                guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                      !Task.isCancelled,
                      self.playbackLoadGeneration == generation,
                      self.player?.currentItem === item,
                      !self.isApplyingMediaSelection,
                      let selected = item.currentMediaSelection.selectedMediaOption(in: group) else { return }
                self.embeddedSubtitlesAllowed = true
                self.mediaSelectionIntent = self.mediaSelectionIntent.overridingRendererSelection(
                    audioLanguage: nil,
                    subtitleLanguage: selected.extendedLanguageTag,
                    hasSelectedSubtitle: true
                )
                self.mediaControlsController?.disableForNativeSelection()
            }
#endif
        }
    }

    private func setupInterfaceTimeObserver() {
        if let interfaceTimeObserverToken {
            player?.removeTimeObserver(interfaceTimeObserverToken)
            self.interfaceTimeObserverToken = nil
        }
        guard let player, let item = player.currentItem else { return }
        let generation = playbackLoadGeneration
        interfaceTimeObserverToken = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self, weak player] time in
            Task { @MainActor [weak self, weak player] in
                guard let self, let player,
                      self.playbackLoadGeneration == generation,
                      !self.hasFinalizedPlaybackSession,
                      !self.isHandingOffPlaybackEngine,
                      self.player === player,
                      player.currentItem === item else { return }
                if self.autoplayEndGeneration != nil, player.timeControlStatus == .playing {
                    self.autoplayEndGeneration = nil
                }
                let position = time.seconds
                let duration = player.currentItem?.duration.seconds ?? .nan
                self.currentPosition = position.isFinite ? max(0, position) : 0
                self.currentDuration = duration.isFinite && duration > 0 ? duration : 0
#if os(iOS)
                self.mediaControlsController?.update(time: self.currentPosition)
                self.updateNextEpisodeState(position: self.currentPosition, duration: self.currentDuration)
#endif
            }
        }
    }

    private func handleRuntimePlaybackFailure(_ message: String) {
        guard committedSourceSelectionID == nil else { return }
        guard playbackDidStart else {
            handlePlaybackStartupFailure(message, isSourceFailure: true)
            return
        }
        let classification = PlaybackFailureClassifier.classify(message: message)
        Logger.shared.log(
            "[PlaybackFailure] engine=avplayer runtime \(classification.diagnosticToken)",
            type: "PlaybackFailure"
        )
        // Auto Mode: hand back for the next stream/source
        // instead of dead-ending on the card mid-playback.
        if let context = effectiveFailureContext(), context.autoMode,
           onPlaybackStartupFailure != nil {
            let report = PlaybackFailureReport(
                context: context, message: message, isSourceFailure: true
            )
            persistCurrentProgressForAccountBoundary()
            ProgressManager.shared.flushPendingSave()
            dismissAndReportPlaybackFailure(report)
            return
        }
        // Runtime failure after playback started: same short card.
        // Retry first tries the other player when that handoff is
        // armed (the previous "Try Other Player" path), otherwise
        // it retries this stream in AVPlayer; Cancel closes.
        let failure = PandoraPlaybackFailureViewController(
            logDetail: message,
            onRetry: { [weak self] in
                guard let self else { return }
                if let context = self.effectiveFailureContext(),
                   let onAutomaticPlaybackFallback = self.onAutomaticPlaybackFallback {
                    let report = PlaybackFailureReport(
                        context: context, message: message, isSourceFailure: false
                    )
                    self.persistCurrentProgressForAccountBoundary()
                    ProgressManager.shared.flushPendingSave()
                    self.onAutomaticPlaybackFallback = nil
                    self.isHandingOffPlaybackEngine = true
                    onAutomaticPlaybackFallback(report)
                } else {
                    self.retryPlaybackAfterFailure()
                }
            },
            onCancel: { [weak self] in self?.closeAVPlayer() }
        )
        if presentedViewController == nil {
            present(failure, animated: true)
        }
    }

    private func schedulePostStartStallRecoveryIfNeeded() {
        guard playbackDidStart,
              committedSourceSelectionID == nil,
              postStartStallWorkItem == nil,
              player?.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.postStartStallWorkItem = nil
            guard self.playbackDidStart,
                  self.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate,
                  self.viewIfLoaded?.window != nil else { return }
            self.handleRuntimePlaybackFailure(
                "Playback has remained stalled for 30 seconds."
            )
        }
        postStartStallWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: workItem)
        // Recover before failing: a waiting player whose intent is
        // playing gets nudged back to play (local files included)
        // instead of sitting paused until the failure card.
        let loadGeneration = playbackLoadGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self,
                  self.playbackLoadGeneration == loadGeneration,
                  self.playbackIntentIsPlaying, self.playbackDidStart,
                  !self.hasFinalizedPlaybackSession,
                  !self.isHandingOffPlaybackEngine,
                  self.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
            else { return }
            Logger.shared.log(
                "NormalPlayer: stall recovery nudge play",
                type: "Player"
            )
            self.playAtDefaultSpeed()
        }
    }

    func setupAudioSession() {
        do {
            let audioSession = AVAudioSession.sharedInstance()
            // Long-form movie audio: keeps multichannel/Atmos
            // routing (AirPods spatial, HomePod, HDMI) available
            // instead of a stereo-only session.
            try audioSession.setCategory(
                .playback, mode: .moviePlayback, policy: .longFormAudio
            )
            let surroundEnabled = Settings.shared.mpvSurroundSoundEnabled
            if #available(iOS 15.0, tvOS 15.0, *),
               audioSession.supportsMultichannelContent != surroundEnabled {
                try? audioSession.setSupportsMultichannelContent(surroundEnabled)
            }
            let maximumChannels = audioSession.maximumOutputNumberOfChannels
            if let desiredChannels = PlaybackAudioOutputPolicy.preferredChannelCount(
                maximum: maximumChannels, surroundEnabled: surroundEnabled
            ), desiredChannels != audioSession.preferredOutputNumberOfChannels {
                try? audioSession.setPreferredOutputNumberOfChannels(desiredChannels)
            }
            try audioSession.setActive(true)
        } catch {
            Logger.shared.log("Failed to set up AVAudioSession: \(error)")
        }
    }

    func setupProgressTracking(for mediaInfo: MediaInfo) {
        if let token = timeObserverToken {
            player?.removeTimeObserver(token)
        }
        guard let player = player else {
            Logger.shared.log("No player available for progress tracking", type: "Warning")
            return
        }

        timeObserverToken = ProgressManager.shared.addPeriodicTimeObserver(
            to: player,
            for: mediaInfo,
            playbackContext: episodePlaybackContext,
            owner: playbackOwnerProfileID
        )
    }

    private func applyInitialResumePositionIfNeeded() {
        let resumePosition: Double?
        if let pendingResumePosition,
           pendingResumePosition.isFinite,
           pendingResumePosition > 0 {
            resumePosition = pendingResumePosition
        } else if let mediaInfo,
                  getProgressPercentage(for: mediaInfo) < 0.95 {
            switch mediaInfo {
            case .movie(let id, let title, _, _):
                resumePosition = ProgressManager.shared.getMovieCurrentTime(movieId: id, title: title)
            case .episode(let showId, let seasonNumber, let episodeNumber, _, _, _):
                resumePosition = ProgressManager.shared.getEpisodeCurrentTime(
                    showId: showId,
                    seasonNumber: seasonNumber,
                    episodeNumber: episodeNumber, playbackContext: episodePlaybackContext
                )
            }
        } else {
            resumePosition = nil
        }
        pendingResumePosition = nil
        guard let resumePosition,
              resumePosition.isFinite,
              resumePosition > 0 else { return }
        let duration = player?.currentItem?.duration.seconds ?? .nan
        // A stale resume point at/past the real end (different
        // cut, re-download) paused at EOF instead of playing:
        // restart from the beginning in that case.
        if duration.isFinite, duration > 0, resumePosition >= duration - 5 {
            player?.seek(to: .zero) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.playbackIntentIsPlaying else { return }
                    self.playAtDefaultSpeed()
                }
            }
            return
        }
        player?.seek(to: CMTime(seconds: resumePosition, preferredTimescale: 600)) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.playbackIntentIsPlaying,
                      self.player?.timeControlStatus == .paused else { return }
                self.playAtDefaultSpeed()
            }
        }
        Logger.shared.log("Resumed AVPlayer playback from \(Int(resumePosition))s", type: "Progress")
    }

    private func getProgressPercentage(for mediaInfo: MediaInfo) -> Double {
        switch mediaInfo {
        case .movie(let id, let title, _, _):
            return ProgressManager.shared.getMovieProgress(movieId: id, title: title)

        case .episode(let showId, let seasonNumber, let episodeNumber, _, _, _):
            return ProgressManager.shared.getEpisodeProgress(showId: showId, seasonNumber: seasonNumber, episodeNumber: episodeNumber, playbackContext: episodePlaybackContext)
        }
    }
}

#if os(iOS)
private extension NormalPlayer {
    func scheduleMediaSelection() {
        mediaSelectionTask?.cancel()
        mediaSelectionTask = nil
        mediaSelectionOperationGeneration &+= 1
        let operationGeneration = mediaSelectionOperationGeneration
        let loadGeneration = playbackLoadGeneration
        guard let item = player?.currentItem else { return }
        let intent = PlaybackMediaSelectionIntent(
            preferredAudioLanguage: mediaSelectionIntent.preferredAudioLanguage,
            preferredSubtitleLanguage: mediaSelectionIntent.preferredSubtitleLanguage,
            subtitlesEnabled: embeddedSubtitlesAllowed
        )
        let externalSelected = mediaControlsController?.hasSelectedSubtitle == true
        mediaSelectionTask = Task { @MainActor [weak self, weak item] in
            guard let self, let item,
                  self.mediaSelectionOperationGeneration == operationGeneration,
                  self.playbackLoadGeneration == loadGeneration,
                  self.player?.currentItem === item else { return }
            self.isApplyingMediaSelection = true
            await AVPlayerMediaSelectionAdapter.apply(
                intent,
                to: item,
                externalSubtitleSelected: externalSelected,
                isStillCurrent: { [weak self, weak item] in
                    guard let self, let item else { return false }
                    return self.mediaSelectionOperationGeneration == operationGeneration
                        && self.playbackLoadGeneration == loadGeneration
                        && self.player?.currentItem === item
                }
            )
            guard !Task.isCancelled,
                  self.mediaSelectionOperationGeneration == operationGeneration,
                  self.playbackLoadGeneration == loadGeneration,
                  self.player?.currentItem === item else { return }
            self.isApplyingMediaSelection = false
            self.mediaSelectionTask = nil
            self.mediaControlsController?.refreshSelectionState()
            await self.handOffToMPVIfTrueHDAudioSelected(
                in: item,
                preferredAudioLanguage: intent.preferredAudioLanguage,
                operationGeneration: operationGeneration,
                loadGeneration: loadGeneration
            )
        }
    }

    /// AVPlayer cannot decode Dolby TrueHD/MLP. If the selected
    /// audio option is TrueHD, or a TrueHD option exists in the
    /// preferred language (auto-selection would otherwise silently
    /// settle for a lower-quality AC-3/AAC track of that language),
    /// hand the same request to MPV, which decodes TrueHD to PCM.
    /// A TrueHD track in another language does not force a handoff.
    private func handOffToMPVIfTrueHDAudioSelected(
        in item: AVPlayerItem,
        preferredAudioLanguage: String?,
        operationGeneration: Int,
        loadGeneration: Int
    ) async {
        guard !trueHDHandoffRequested,
              !hasFinalizedPlaybackSession,
              !isHandingOffPlaybackEngine,
              configuredRequest != nil,
              let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
              !Task.isCancelled,
              mediaSelectionOperationGeneration == operationGeneration,
              playbackLoadGeneration == loadGeneration,
              player?.currentItem === item else { return }
        func isTrueHD(_ option: AVMediaSelectionOption) -> Bool {
            TrueHDAudioPolicy.isTrueHDCodec(
                AVPlayerMediaSelectionAdapter.mediaSubtype(of: option)
            )
        }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        let selectedIsTrueHD = selected.map(isTrueHD) ?? false
        let preferredIsTrueHD: Bool = {
            guard let preferredAudioLanguage else { return false }
            let descriptors = group.options.map {
                PlaybackLanguageSelectionPolicy.Option(
                    languageTag: $0.extendedLanguageTag ?? $0.locale?.identifier,
                    displayName: $0.displayName
                )
            }
            return descriptors.indices.contains { index in
                isTrueHD(group.options[index])
                    && PlaybackLanguageSelectionPolicy.preferredIndex(
                        in: [descriptors[index]],
                        preferredLanguage: preferredAudioLanguage
                    ) != nil
            }
        }()
        guard selectedIsTrueHD || preferredIsTrueHD else { return }
        Logger.shared.log(
            "NormalPlayer: TrueHD audio selected/preferred in AVPlayer; handing off to MPV for decoding",
            type: "Player"
        )
        handOffTrueHDToMPV()
    }

    /// Hands the current request to MPV at the current position
    /// because AVPlayer cannot decode its TrueHD audio.
    func handOffTrueHDToMPV() {
        guard !trueHDHandoffRequested,
              !hasFinalizedPlaybackSession,
              !isHandingOffPlaybackEngine,
              let request = configuredRequest else { return }
        trueHDHandoffRequested = true
        let position = player?.currentTime().seconds ?? .nan
        PlaybackCoordinator.shared.handOffAVPlayerToMolten(
            self,
            request: request,
            reason: TrueHDAudioPolicy.mpvHandoffReason,
            resumePosition: position.isFinite && position > 0 ? position : nil
        )
    }

    func scheduleSubtitleSelection() {
        mediaSelectionTask?.cancel()
        mediaSelectionTask = nil
        mediaSelectionOperationGeneration &+= 1
        let operationGeneration = mediaSelectionOperationGeneration
        let loadGeneration = playbackLoadGeneration
        guard let item = player?.currentItem else { return }
        let intent = PlaybackMediaSelectionIntent(
            preferredAudioLanguage: mediaSelectionIntent.preferredAudioLanguage,
            preferredSubtitleLanguage: mediaSelectionIntent.preferredSubtitleLanguage,
            subtitlesEnabled: embeddedSubtitlesAllowed
        )
        let externalSelected = mediaControlsController?.hasSelectedSubtitle == true
        mediaSelectionTask = Task { @MainActor [weak self, weak item] in
            guard let self, let item,
                  self.mediaSelectionOperationGeneration == operationGeneration,
                  self.playbackLoadGeneration == loadGeneration,
                  self.player?.currentItem === item else { return }
            self.isApplyingMediaSelection = true
            await AVPlayerMediaSelectionAdapter.applySubtitleIntent(
                intent,
                to: item,
                externalSubtitleSelected: externalSelected,
                isStillCurrent: { [weak self, weak item] in
                    guard let self, let item else { return false }
                    return self.mediaSelectionOperationGeneration == operationGeneration
                        && self.playbackLoadGeneration == loadGeneration
                        && self.player?.currentItem === item
                }
            )
            guard !Task.isCancelled,
                  self.mediaSelectionOperationGeneration == operationGeneration,
                  self.playbackLoadGeneration == loadGeneration,
                  self.player?.currentItem === item else { return }
            self.isApplyingMediaSelection = false
            self.mediaSelectionTask = nil
            self.mediaControlsController?.refreshSelectionState()
        }
    }

    func setupMediaControls() {
        mediaControlsController?.invalidate()
        mediaControlsController = nil
        guard let player else { return }
        let subtitleURLs = configuredRequest?.subtitles ?? playbackLaunchContext?.subtitles ?? []
        let subtitleSource = configuredRequest?.launchContext ?? playbackLaunchContext
        let controller = IOSAVPlayerMediaControlsController(
            subtitleURLs: subtitleURLs,
            subtitleNames: configuredRequest?.subtitleNames ?? playbackLaunchContext?.subtitleNames,
            subtitleHeadersByURL: configuredRequest?.subtitleHeadersByURL
                ?? playbackLaunchContext?.subtitleHeadersByURL,
            subtitleSourceKind: subtitleSource?.sourceKind,
            subtitleSourceID: subtitleSource?.sourceId,
            selectionIntent: mediaSelectionIntent,
            player: player,
            overlayView: view,
            title: avPlayerDisplayTitle()
        )
        controller.onPlaybackIntentChange = { [weak self] in
            self?.autoplayEndGeneration = nil
            self?.lastTransportInteractionAt = Date()
            self?.unintendedPauseResumeWorkItem?.cancel()
        }
        controller.onUserPlayPauseIntent = { [weak self] willPlay in
            guard let self else { return }
            self.playbackIntentIsPlaying = willPlay
            self.playbackIntentGeneration &+= 1
            self.lastTransportInteractionAt = Date()
            if willPlay {
                self.unintendedPauseResumeAttempts = 0
            } else {
                self.unintendedPauseResumeWorkItem?.cancel()
            }
        }
        controller.onClose = { [weak self] in
            self?.closeAVPlayer()
        }
        controller.onPlaybackLockToggle = { [weak self] in
            self?.togglePlaybackLock()
        }
        controller.onPictureInPicture = { [weak self] in
            guard let self,
                  let pictureInPictureController,
                  pictureInPictureController.isPictureInPicturePossible else { return }
            self.autoplayEndGeneration = nil
            pictureInPictureController.startPictureInPicture()
        }
        controller.onServices = { [weak self] in
            self?.autoplayEndGeneration = nil
            self?.presentServicesSheet()
        }
        controller.onSelectionChanged = { [weak self, weak controller] externalSelected, allowEmbeddedFallback in
            guard let self else { return }
            self.embeddedSubtitlesAllowed = allowEmbeddedFallback
                ? self.mediaSelectionIntent.subtitlesEnabled
                : false
            if externalSelected {
                self.mediaSelectionIntent = self.mediaSelectionIntent.overridingRendererSelection(
                    audioLanguage: nil,
                    subtitleLanguage: controller?.selectedExternalSubtitleLanguage,
                    hasSelectedSubtitle: true
                )
            } else if !allowEmbeddedFallback {
                self.mediaSelectionIntent = self.mediaSelectionIntent.overridingRendererSelection(
                    audioLanguage: nil,
                    subtitleLanguage: nil,
                    hasSelectedSubtitle: false
                )
            }
            self.scheduleSubtitleSelection()
        }
        controller.onEmbeddedSubtitleSelectionChanged = { [weak self] languageTag in
            guard let self else { return }
            self.embeddedSubtitlesAllowed = true
            self.mediaSelectionIntent = self.mediaSelectionIntent.overridingRendererSelection(
                audioLanguage: nil,
                subtitleLanguage: languageTag,
                hasSelectedSubtitle: true
            )
        }
        controller.onAudioSelectionChanged = { [weak self] languageTag in
            guard let self else { return }
            self.mediaSelectionIntent = self.mediaSelectionIntent.overridingRendererSelection(
                audioLanguage: languageTag,
                subtitleLanguage: nil,
                hasSelectedSubtitle: nil
            )
        }
        controller.onTrueHDAudioSelected = { [weak self] in
            self?.handOffTrueHDToMPV()
        }
        mediaControlsController = controller
        controller.setServicesAvailable(
            PlayerServicesButtonSettings.isEnabled()
                && configuredRequest.flatMap(PlayerServicesSelectionContext.init(request:)) != nil
        )
        controller.setPictureInPictureAvailable(
            pictureInPictureController?.isPictureInPicturePossible == true
        )
        controller.setPlaybackLocked(PlayerPlaybackLockSettings.isLocked())
        controller.showTemporarily()
        if controller.hasSelectedSubtitle {
            embeddedSubtitlesAllowed = false
        }
    }

    func avPlayerDisplayTitle() -> String {
        if let title = configuredRequest?.title.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return title
        }
        switch mediaInfo {
        case .movie(_, let title, _, _):
            return title
        case .episode(_, let seasonNumber, let episodeNumber, let showTitle, _, _):
            let episode = "S\(seasonNumber) · E\(episodeNumber)"
            guard let showTitle = showTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !showTitle.isEmpty else { return episode }
            return "\(showTitle)  ·  \(episode)"
        case nil:
            return "Now Playing"
        }
    }

    func closeAVPlayer() {
        guard !PlayerPlaybackLockSettings.isLocked() else {
            mediaControlsController?.showTemporarily()
            return
        }
        finalizePlaybackSessionIfNeeded(persistLatestPosition: true)
        tearDownPlaybackObservers()
        player = nil
        dismiss(animated: true)
    }

    func togglePlaybackLock() {
        let shouldLock = !PlayerPlaybackLockSettings.isLocked()
        let orientation = PlayerPlaybackLockSettings.capturedInterfaceOrientation(
            scene: view.window?.windowScene,
            viewBounds: view.bounds
        )
        PlayerPlaybackLockSettings.setLocked(
            shouldLock,
            interfaceOrientation: orientation
        )
        applyPlaybackLockState(capturingOrientationIfNeeded: true)
        mediaControlsController?.showTemporarily()
    }

    func applyPlaybackLockState(capturingOrientationIfNeeded: Bool) {
        if capturingOrientationIfNeeded,
           PlayerPlaybackLockSettings.isLocked(),
           PlayerPlaybackLockSettings.lockedOrientationMask() == nil {
            PlayerPlaybackLockSettings.setLocked(
                true,
                interfaceOrientation: view.window?.windowScene?.interfaceOrientation
            )
        }

        let locked = PlayerPlaybackLockSettings.isLocked()
        isModalInPresentation = locked
        mediaControlsController?.setPlaybackLocked(locked)
        // Never request orientation re-evaluation or a scene geometry
        // update while a size transition is in flight: that request,
        // issued from the rotation's own viewDidAppear, made UIKit
        // reconfigure (and tear down) the full-screen presentation.
        // Re-applied when the transition settles.
        guard !isInSizeTransition else {
            deferUntilSizeTransitionEnds { [weak self] in
                self?.applyPlaybackLockState(capturingOrientationIfNeeded: false)
            }
            return
        }
        if let scene = view.window?.windowScene ?? playerInterfaceWindowScene {
            AppDelegate.setOrientationLock(
                locked ? (PlayerPlaybackLockSettings.lockedOrientationMask() ?? supportedInterfaceOrientations) : .all,
                for: scene
            )
        }
        if #available(iOS 16.0, *) {
            setNeedsUpdateOfSupportedInterfaceOrientations()
        } else {
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    func makeNextEpisodeButton() -> UIButton {
        let button = UIButton(type: .system)
        button.configuration = IOSAVPlayerControlStyle.configuration(
            imageName: "forward.end.fill",
            title: "Next Episode",
            contentInsets: NSDirectionalEdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18),
            imagePadding: 8,
            titlePointSize: 15
        )
        IOSAVPlayerControlStyle.applyShadow(to: button)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.alpha = 0
        button.isHidden = true
        button.accessibilityIdentifier = "AVPlayer.NextEpisode"
        button.addAction(UIAction { [weak self] _ in
            self?.requestResolvedNextEpisode()
        }, for: .primaryActionTriggered)
        return button
    }

    func setupNextEpisodeButton() {
        view.addSubview(nextEpisodeButton)
        NSLayoutConstraint.activate([
            nextEpisodeButton.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -24
            ),
            nextEpisodeButton.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -132
            ),
            nextEpisodeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        ])
    }

    func attemptAutoplayNextEpisode() {
        guard autoplayEndGeneration == playbackLoadGeneration,
              didAttemptAutoplayGeneration != playbackLoadGeneration,
              AutoplayNextEpisodeSettings.isEnabled(), playbackDidStart,
              AutoplayNextEpisodeSettings.isComplete(position: currentPosition, duration: currentDuration),
              episodePlaybackContext?.allowsProjectedPlaybackCompletion(duration: currentDuration) != false,
              !hasFinalizedPlaybackSession, !isHandingOffPlaybackEngine,
              !isPictureInPictureActiveOrStarting,
              playbackProfileIsStillActive("autoplay next episode"),
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              presentedViewController == nil else { return }
        resolveNextEpisodeIfNeeded()
        guard nextEpisodeTarget != nil || localNextEpisodeFallback != nil else { return }
        didAttemptAutoplayGeneration = playbackLoadGeneration
        autoplayEndGeneration = nil
        requestResolvedNextEpisode()
    }

    func updateNextEpisodeState(position: Double, duration: Double) {
        guard playbackDidStart,
              duration.isFinite,
              duration >= 5,
              position.isFinite,
              case .episode = mediaInfo else {
            hideNextEpisodeButton()
            return
        }
        let enabled = ProfileSettingsStore.active.object(forKey: "showNextEpisodeButton") == nil
            || ProfileSettingsStore.active.bool(forKey: "showNextEpisodeButton")
        if AutoplayNextEpisodeSettings.isEnabled() { resolveNextEpisodeIfNeeded() }
        guard enabled else {
            hideNextEpisodeButton()
            return
        }
        let savedThreshold = ProfileSettingsStore.active.double(forKey: "nextEpisodeThreshold")
        let threshold = min(max(savedThreshold > 0 ? savedThreshold : 0.90, 0.50), 0.99)
        let progress = min(max(position / duration, 0), 1)
        let resolutionLead = max(0.25, threshold - (duration < 900 ? 0.30 : 0.18))
        if progress >= resolutionLead {
            resolveNextEpisodeIfNeeded()
        }
        if progress >= threshold,
           nextEpisodeTarget != nil || localNextEpisodeFallback != nil {
            showNextEpisodeButton()
        } else {
            hideNextEpisodeButton()
        }
    }

    func resolveNextEpisodeIfNeeded() {
        guard !nextEpisodeResolutionStarted,
              let request = nextEpisodeResolutionRequest() else { return }
        nextEpisodeResolutionStarted = true
        let generation = playbackLoadGeneration
        nextEpisodeResolutionTask = Task { [weak self] in
            let resolution = await NextEpisodeResolver().resolve(for: request)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self,
                      self.playbackLoadGeneration == generation,
                      !self.hasFinalizedPlaybackSession,
                      !self.isHandingOffPlaybackEngine,
                      self.configuredRequest?.url == request.url else { return }
                self.nextEpisodeTarget = nil
                self.localNextEpisodeFallback = nil
                switch resolution {
                case .available(let target):
                    let usesLocalOnlyNextEpisode = request.url.isFileURL
                        && request.onRequestResolvedNextEpisode == nil
                    if usesLocalOnlyNextEpisode {

                        if let localTarget = request.localNextEpisodeFallback,
                           target.episode.seasonNumber == localTarget.seasonNumber,
                           target.episode.episodeNumber == localTarget.episodeNumber {
                            self.nextEpisodeTarget = target
                        }
                    } else {
                        self.nextEpisodeTarget = target
                    }
                case .unavailable:
                    if request.url.isFileURL,
                       request.onRequestNextEpisode != nil,
                       let localTarget = request.localNextEpisodeFallback {
                        self.localNextEpisodeFallback = (
                            localTarget.seasonNumber,
                            localTarget.episodeNumber
                        )
                    }
                case .noAvailableEpisode:
                    break
                }
                self.nextEpisodeResolutionTask = nil
                self.attemptAutoplayNextEpisode()
                self.updateNextEpisodeState(
                    position: self.currentPosition,
                    duration: self.currentDuration
                )
            }
        }
    }

    func nextEpisodeResolutionRequest() -> PlaybackRequest? {
        if let configuredRequest { return configuredRequest }
        guard let mediaInfo,
              let url = playbackLaunchContext.flatMap({ URL(string: $0.streamURL) })
                ?? (player?.currentItem?.asset as? AVURLAsset)?.url else { return nil }
        let title: String
        let isAnime: Bool
        switch mediaInfo {
        case .movie:
            return nil
        case .episode(_, _, _, let showTitle, _, let mediaIsAnime):
            title = showTitle ?? ""
            isAnime = mediaIsAnime || episodePlaybackContext?.hasAnimeMediaId == true
        }
        return PlaybackRequest(
            url: url,
            headers: playbackLaunchContext?.headers ?? [:],
            subtitles: playbackLaunchContext?.subtitles ?? [],
            subtitleNames: playbackLaunchContext?.subtitleNames,
            subtitleHeadersByURL: playbackLaunchContext?.subtitleHeadersByURL,
            mediaSelectionIntent: mediaSelectionIntent,
            mediaInfo: mediaInfo,
            mediaYear: configuredRequest?.mediaYear,
            episodePlaybackContext: episodePlaybackContext,
            launchContext: playbackLaunchContext,
            title: title,
            isAnime: isAnime,
            originalTMDBSeasonNumber: episodePlaybackContext?.resolvedTMDBSeasonNumber,
            originalTMDBEpisodeNumber: episodePlaybackContext?.resolvedTMDBEpisodeNumber,
            onRequestNextEpisode: onRequestNextEpisode,
            onRequestResolvedNextEpisode: configuredRequest?.onRequestResolvedNextEpisode,
            onPlaybackStartupFailure: onPlaybackStartupFailure
        )
    }

    func showNextEpisodeButton() {
        guard nextEpisodeTarget != nil || localNextEpisodeFallback != nil else { return }
        nextEpisodeVisibilityGeneration &+= 1
        nextEpisodeButton.layer.removeAllAnimations()
        if let target = nextEpisodeTarget {
            nextEpisodeButton.configuration?.title = target.episode.name.isEmpty
                ? "Next Episode"
                : "Next: \(String(target.episode.name.prefix(42)))"
            nextEpisodeButton.accessibilityLabel = "Play next episode, season \(target.episode.seasonNumber), episode \(target.episode.episodeNumber)"
        } else if let localNextEpisodeFallback {
            nextEpisodeButton.configuration?.title = "Next Downloaded Episode"
            nextEpisodeButton.accessibilityLabel = "Play downloaded season \(localNextEpisodeFallback.seasonNumber), episode \(localNextEpisodeFallback.episodeNumber)"
        }
        if !nextEpisodeButton.isHidden, nextEpisodeButton.alpha >= 0.99 { return }
        nextEpisodeButton.isHidden = false
        UIView.animate(withDuration: 0.2) {
            self.nextEpisodeButton.alpha = 1
        }
    }

    func hideNextEpisodeButton() {
        guard !nextEpisodeButton.isHidden || nextEpisodeButton.alpha > 0 else { return }
        nextEpisodeVisibilityGeneration &+= 1
        let generation = nextEpisodeVisibilityGeneration
        nextEpisodeButton.layer.removeAllAnimations()
        UIView.animate(withDuration: 0.15, animations: {
            self.nextEpisodeButton.alpha = 0
        }) { [weak self] _ in
            guard let self, self.nextEpisodeVisibilityGeneration == generation else { return }
            self.nextEpisodeButton.isHidden = true
        }
    }

    func requestResolvedNextEpisode() {
        guard !didRequestNextEpisode,
              !isPictureInPictureActiveOrStarting,
              nextEpisodeTarget != nil || localNextEpisodeFallback != nil else { return }
        didRequestNextEpisode = true
        nextEpisodeButton.isEnabled = false
        if let target = nextEpisodeTarget {
            let prefersLocal = ProfileSettingsStore.active.bool(forKey: "preferDownloadedMedia")
                || configuredRequest?.url.isFileURL == true
            if prefersLocal,
               let resolved = downloadedNextEpisodeRequest(for: target) {
                replacePlaybackFromNextEpisode(with: resolved, target: target)
                return
            }
            presentNextEpisodeSourceSheet(for: target)
            return
        }

        if let coordinate = localNextEpisodeFallback,
           let replacement = downloadedNextEpisodePlaybackRequest(for: coordinate) {
            replaceCurrentPlayback(with: replacement, reason: "next-episode-downloaded")
            return
        }

        didRequestNextEpisode = false
        nextEpisodeButton.isEnabled = true
        mediaControlsController?.showTemporarily()
        Logger.shared.log(
            "NormalPlayer: exact next-episode destination was no longer available",
            type: "Player"
        )
    }

    private func presentNextEpisodeSourceSheet(for target: ResolvedNextEpisodeTarget) {
        guard presentedViewController == nil,
              !hasFinalizedPlaybackSession,
              !hasEndedMediaStatePlaybackLease,
              !isHandingOffPlaybackEngine,
              !isPictureInPictureActiveOrStarting else {
            didRequestNextEpisode = false
            nextEpisodeButton.isEnabled = true
            return
        }

        let selectionID = UUID()
        beginSourceSelection(selectionID)
        let sheet = ModulesSearchResultsSheet(
            mediaTitle: target.mediaTitle,
            seasonTitleOverride: target.seasonTitleOverride,
            originalTitle: target.originalTitle,
            isMovie: false,
            isAnimeContent: target.isAnime,
            selectedEpisode: target.episode,
            tmdbId: target.showID,
            mediaYear: target.mediaYear ?? configuredRequest?.mediaYear,
            animeSeasonTitle: target.seasonTitleOverride ?? target.mediaTitle,
            posterPath: target.posterURL,
            originalAudioLanguage: configuredRequest?.servicesOriginalAudioLanguage,
            imdbId: target.imdbID ?? configuredRequest?.imdbID,
            originalTMDBSeasonNumber: target.originalTMDBSeasonNumber,
            originalTMDBEpisodeNumber: target.originalTMDBEpisodeNumber,
            specialTitleOnlySearch: target.playbackContext?.titleOnlySearch ?? false,
            episodePlaybackContext: target.playbackContext,
            autoModeOnly: AutoModeSettings.isEnabled(),
            onResolvedPlaybackRequest: { [weak self] resolved in
                guard let self, self.activeSourceSelectionID == selectionID else {
                    Self.invalidateAbandonedSkyStreamPlayback(resolved)
                    return
                }
                self.activeSourceSelectionID = nil
                Logger.shared.log("NormalPlayer: received next-episode replacement request", type: "Player")
                self.replacePlaybackFromNextEpisode(with: resolved, target: target)
            },
            onPlaybackSelectionCommitted: { [weak self] in
                self?.fenceOutgoingPlayback(for: selectionID)
            },
            isAnimationGenre16: target.isAnimation
        )
        let host = UIHostingController(rootView: sheet.onDisappear { [weak self] in
            self?.scheduleSourceSelectionCancellation(
                selectionID,
                restoresNextEpisodeControl: true
            )
        }.profileScopedAppStorage())
        present(host, animated: true)
    }

    private func scheduleSourceSelectionCancellation(
        _ selectionID: UUID,
        restoresNextEpisodeControl: Bool
    ) {

        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.activeSourceSelectionID == selectionID else { return }
            self.activeSourceSelectionID = nil
            self.restoreOutgoingPlaybackFenceIfNeeded(for: selectionID)
            if restoresNextEpisodeControl {
                self.didRequestNextEpisode = false
                self.nextEpisodeButton.isEnabled = true
            }
        }
    }

    private func downloadedNextEpisodeRequest(
        for target: ResolvedNextEpisodeTarget
    ) -> PlayerResolvedPlaybackRequest? {
        guard let download = DownloadManager.shared.completedEpisodeDownloadItem(
            tmdbId: target.showID,
            seasonNumber: target.episode.seasonNumber,
            episodeNumber: target.episode.episodeNumber,
            playbackContext: target.playbackContext
        ),
        let fileURL = DownloadManager.shared.localFileURL(for: download) else { return nil }

        return PlayerResolvedPlaybackRequest(
            url: fileURL,
            preset: PlayerPreset.presets.first
                ?? PlayerPreset(id: .sdrRec709, title: "Default", summary: "", stream: nil, commands: []),
            headers: [:],
            subtitles: DownloadManager.shared.localSubtitleURL(for: download).map { [$0.absoluteString] },
            subtitleNames: nil,
            mediaInfo: .episode(
                showId: target.showID,
                seasonNumber: target.episode.seasonNumber,
                episodeNumber: target.episode.episodeNumber,
                showTitle: target.mediaTitle,
                showPosterURL: target.posterURL,
                isAnime: target.isAnime
            ),
            imdbId: target.imdbID ?? configuredRequest?.imdbID,
            isAnimeHint: download.isAnime || target.isAnime,
            isAnimationContentHint: target.isAnimation,
            originalTMDBSeasonNumber: target.originalTMDBSeasonNumber,
            originalTMDBEpisodeNumber: target.originalTMDBEpisodeNumber,
            episodePlaybackContext: target.playbackContext ?? download.episodePlaybackContext,
            launchContext: nil,
            mediaYear: target.mediaYear ?? configuredRequest?.mediaYear
        )
    }

    private func downloadedNextEpisodePlaybackRequest(
        for coordinate: (seasonNumber: Int, episodeNumber: Int)
    ) -> PlaybackRequest? {
        guard let existing = configuredRequest,
              case .episode(let showID, _, _, _, _, _) = mediaInfo,
              let download = DownloadManager.shared.completedEpisodeDownloadItem(
                tmdbId: showID,
                seasonNumber: coordinate.seasonNumber,
                episodeNumber: coordinate.episodeNumber,
                playbackContext: nil
              ),
              let fileURL = DownloadManager.shared.localFileURL(for: download) else { return nil }

        let context = download.episodePlaybackContext
        let followingDownload = nextCompletedDownloadedEpisode(after: download)
        return PlaybackRequest(
            url: fileURL,
            preset: PlayerPreset.presets.first,
            headers: [:],
            subtitles: DownloadManager.shared.localSubtitleURL(for: download).map { [$0.absoluteString] } ?? [],
            mediaSelectionIntent: mediaSelectionIntent,
            mediaInfo: download.mediaInfo,
            mediaYear: existing.mediaYear,
            imdbID: existing.imdbID,
            episodePlaybackContext: context,
            resumePosition: nil,
            title: download.playerTitleBase,
            subtitle: download.episodeName,
            artworkURL: download.posterURL.flatMap(URL.init(string:)),
            isAnime: download.isAnime || context?.hasAnimeMediaId == true,
            isAnimation: existing.isAnimation,
            originalTMDBSeasonNumber: context?.resolvedTMDBSeasonNumber ?? coordinate.seasonNumber,
            originalTMDBEpisodeNumber: context?.resolvedTMDBEpisodeNumber ?? coordinate.episodeNumber,
            servicesOriginalTitle: existing.servicesOriginalTitle,
            servicesOriginalAudioLanguage: existing.servicesOriginalAudioLanguage,
            onRequestNextEpisode: existing.onRequestNextEpisode,
            onRequestResolvedNextEpisode: existing.onRequestResolvedNextEpisode,
            onPlaybackStartupFailure: nil,
            localNextEpisodeFallback: PlaybackEpisodeCoordinate(
                seasonNumber: followingDownload?.seasonNumber,
                episodeNumber: followingDownload?.episodeNumber
            )
        )
    }

    private func nextCompletedDownloadedEpisode(after current: DownloadItem) -> DownloadItem? {
        let manager = DownloadManager.shared

        guard !current.isAnime,
              current.episodePlaybackContext?.hasAnimeMediaId != true else {
            return nil
        }
        let episodes = manager.completedDownloads
            .filter {
                !$0.isMovie
                    && $0.tmdbId == current.tmdbId
                    && $0.seasonNumber != nil
                    && $0.episodeNumber != nil
                    && manager.localFileURL(for: $0) != nil
            }
            .sorted {
                if $0.seasonNumber == $1.seasonNumber {
                    return ($0.episodeNumber ?? 0) < ($1.episodeNumber ?? 0)
                }
                return ($0.seasonNumber ?? 0) < ($1.seasonNumber ?? 0)
            }
        guard let currentIndex = episodes.firstIndex(where: { $0.id == current.id }) else { return nil }
        let nextIndex = episodes.index(after: currentIndex)
        return nextIndex < episodes.endIndex ? episodes[nextIndex] : nil
    }

}

#endif

#if os(iOS)
extension NormalPlayer: UIAdaptivePresentationControllerDelegate {
    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        // Adaptive dismissal must never close the player: not on
        // rotation, not on a size-class change, not ever. The
        // close button (and lock rules) are the only way out.
        return hasFinalizedPlaybackSession
    }

    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        mediaControlsController?.showTemporarily()
    }

    private func presentServicesSheet() {
        guard PlayerServicesButtonSettings.isEnabled(),
              let request = configuredRequest,
              let context = PlayerServicesSelectionContext(request: request),
              presentedViewController == nil,
              !isPictureInPictureActiveOrStarting else {
            mediaControlsController?.showTemporarily()
            return
        }

        let selectionID = UUID()
        beginSourceSelection(selectionID)
        let sheet = ModulesSearchResultsSheet(
            mediaTitle: context.mediaTitle,
            seasonTitleOverride: context.seasonTitleOverride,
            originalTitle: context.originalTitle,
            isMovie: context.isMovie,
            isAnimeContent: context.isAnime,
            selectedEpisode: context.selectedEpisode,
            tmdbId: context.tmdbID,
            mediaYear: context.mediaYear,
            animeSeasonTitle: context.animeSeasonTitle,
            posterPath: context.posterPath,
            originalAudioLanguage: context.originalAudioLanguage,
            imdbId: context.imdbID,
            originalTMDBSeasonNumber: context.originalTMDBSeasonNumber,
            originalTMDBEpisodeNumber: context.originalTMDBEpisodeNumber,
            specialTitleOnlySearch: context.specialTitleOnlySearch,
            episodePlaybackContext: context.episodePlaybackContext,
            autoModeOnly: false,
            ignoresAutoMode: true,
            onResolvedPlaybackRequest: { [weak self] resolved in
                guard let self, self.activeSourceSelectionID == selectionID else {
                    Self.invalidateAbandonedSkyStreamPlayback(resolved)
                    return
                }
                self.activeSourceSelectionID = nil
                Logger.shared.log("NormalPlayer: received Services replacement request", type: "Player")
                self.replacePlaybackFromServices(with: resolved, context: context)
            },
            onPlaybackSelectionCommitted: { [weak self] in
                self?.fenceOutgoingPlayback(for: selectionID)
            },
            isAnimationGenre16: context.isAnimation
        )
        let host = UIHostingController(rootView: sheet.onDisappear { [weak self] in
            self?.scheduleSourceSelectionCancellation(
                selectionID,
                restoresNextEpisodeControl: false
            )
        }.profileScopedAppStorage())
        present(host, animated: true)
    }

    private static func invalidateAbandonedSkyStreamPlayback(
        _ request: PlayerResolvedPlaybackRequest
    ) {
        request.launchContext?.ephemeralProxyOwnership?.invalidate()
#if os(iOS) && !targetEnvironment(macCatalyst)
        guard request.launchContext?.sourceKind == .skyStream else { return }
        MPVHeaderProxy.shared.invalidateSession(for: request.url)
#endif
    }

    private static func invalidateAbandonedSkyStreamPlayback(_ request: PlaybackRequest) {
        request.launchContext?.ephemeralProxyOwnership?.invalidate()
#if os(iOS) && !targetEnvironment(macCatalyst)
        guard request.launchContext?.sourceKind == .skyStream else { return }
        MPVHeaderProxy.shared.invalidateSession(for: request.url)
#endif
    }

    private func replacePlaybackFromNextEpisode(
        with resolved: PlayerResolvedPlaybackRequest,
        target: ResolvedNextEpisodeTarget
    ) {
        guard let existing = configuredRequest else {
            Self.invalidateAbandonedSkyStreamPlayback(resolved)
            return
        }
        let existingShowTitle: String? = {
            guard case .episode(_, _, _, let title, _, _) = existing.mediaInfo else { return nil }
            return title
        }()
        let showTitle = existingShowTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedContext = resolved.episodePlaybackContext ?? target.playbackContext
        let currentDownload: DownloadItem? = resolved.url.isFileURL
            ? DownloadManager.shared.completedEpisodeDownloadItem(
                tmdbId: target.showID,
                seasonNumber: target.episode.seasonNumber,
                episodeNumber: target.episode.episodeNumber,
                playbackContext: resolvedContext
              )
            : nil
        let followingDownload = currentDownload.flatMap(nextCompletedDownloadedEpisode(after:))
        let replacement = PlaybackRequest(
            url: resolved.url,
            preset: resolved.preset,
            headers: resolved.headers ?? [:],
            subtitles: resolved.subtitles ?? [],
            subtitleNames: resolved.subtitleNames,
            subtitleHeadersByURL: resolved.subtitleHeadersByURL,
            externalAudioTracks: resolved.externalAudioTracks,
            mediaSelectionIntent: mediaSelectionIntent,
            mediaInfo: resolved.mediaInfo ?? .episode(
                showId: target.showID,
                seasonNumber: target.episode.seasonNumber,
                episodeNumber: target.episode.episodeNumber,
                showTitle: showTitle?.isEmpty == false ? showTitle : target.mediaTitle,
                showPosterURL: target.posterURL,
                isAnime: target.isAnime
            ),
            mediaYear: resolved.mediaYear ?? target.mediaYear ?? existing.mediaYear,
            imdbID: resolved.imdbId ?? target.imdbID ?? existing.imdbID,
            episodePlaybackContext: resolvedContext,
            launchContext: resolved.launchContext,
            resumePosition: nil,
            title: target.mediaTitle,
            subtitle: target.episode.name,
            artworkURL: (target.episode.fullStillURL ?? target.posterURL).flatMap(URL.init(string:)),
            isAnime: resolved.isAnimeHint
                || target.isAnime
                || existing.isAnime
                || resolvedContext?.hasAnimeMediaId == true,
            isAnimation: resolved.isAnimationContentHint ?? target.isAnimation,
            originalTMDBSeasonNumber: resolved.originalTMDBSeasonNumber
                ?? resolvedContext?.resolvedTMDBSeasonNumber
                ?? target.originalTMDBSeasonNumber,
            originalTMDBEpisodeNumber: resolved.originalTMDBEpisodeNumber
                ?? resolvedContext?.resolvedTMDBEpisodeNumber
                ?? target.originalTMDBEpisodeNumber,
            servicesOriginalTitle: target.originalTitle ?? existing.servicesOriginalTitle,
            servicesOriginalAudioLanguage: existing.servicesOriginalAudioLanguage,
            onRequestNextEpisode: existing.onRequestNextEpisode,
            onRequestResolvedNextEpisode: existing.onRequestResolvedNextEpisode,
            // The launch-site recovery callback owns the prior episode/source sheet. If both
            // players reject this new episode, keep failure UI in this player instead of allowing
            // a stale callback to reopen the previous episode behind it.
            onPlaybackStartupFailure: nil,
            localNextEpisodeFallback: PlaybackEpisodeCoordinate(
                seasonNumber: followingDownload?.seasonNumber,
                episodeNumber: followingDownload?.episodeNumber
            )
        )
        replaceCurrentPlayback(with: replacement, reason: "next-episode")
    }

    private func replacePlaybackFromServices(
        with resolved: PlayerResolvedPlaybackRequest,
        context: PlayerServicesSelectionContext
    ) {
        guard let existing = configuredRequest else {
            Self.invalidateAbandonedSkyStreamPlayback(resolved)
            return
        }

        let replacement = PlaybackRequest(
            url: resolved.url,
            preset: resolved.preset,
            headers: resolved.headers ?? [:],
            subtitles: resolved.subtitles ?? [],
            subtitleNames: resolved.subtitleNames,
            subtitleHeadersByURL: resolved.subtitleHeadersByURL,
            externalAudioTracks: resolved.externalAudioTracks,
            mediaSelectionIntent: mediaSelectionIntent,
            mediaInfo: resolved.mediaInfo ?? existing.mediaInfo,
            mediaYear: resolved.mediaYear ?? context.mediaYear ?? existing.mediaYear,
            imdbID: resolved.imdbId ?? existing.imdbID,
            episodePlaybackContext: resolved.episodePlaybackContext ?? existing.episodePlaybackContext,
            launchContext: resolved.launchContext,
            resumePosition: currentPlaybackPositionForReplacement() ?? existing.resumePosition,
            title: context.mediaTitle,
            subtitle: existing.subtitle,
            artworkURL: existing.artworkURL,
            isAnime: resolved.isAnimeHint
                || existing.isAnime
                || existing.episodePlaybackContext?.hasAnimeMediaId == true,
            isAnimation: resolved.isAnimationContentHint ?? existing.isAnimation,
            originalTMDBSeasonNumber: resolved.originalTMDBSeasonNumber
                ?? (resolved.episodePlaybackContext ?? existing.episodePlaybackContext)?.resolvedTMDBSeasonNumber
                ?? existing.originalTMDBSeasonNumber,
            originalTMDBEpisodeNumber: resolved.originalTMDBEpisodeNumber
                ?? (resolved.episodePlaybackContext ?? existing.episodePlaybackContext)?.resolvedTMDBEpisodeNumber
                ?? existing.originalTMDBEpisodeNumber,
            servicesOriginalTitle: existing.servicesOriginalTitle,
            servicesOriginalAudioLanguage: existing.servicesOriginalAudioLanguage,
            onRequestNextEpisode: existing.onRequestNextEpisode,
            onRequestResolvedNextEpisode: existing.onRequestResolvedNextEpisode,
            onPlaybackStartupFailure: existing.onPlaybackStartupFailure,
            localNextEpisodeFallback: existing.localNextEpisodeFallback
        )

        replaceCurrentPlayback(with: replacement, reason: "services")
    }

    private func currentPlaybackPositionForReplacement() -> Double? {
        let position = player?.currentTime().seconds ?? .nan
        guard position.isFinite, position > 0 else { return nil }
        return position
    }

    private func hasSameMediaIdentity(_ lhs: MediaInfo?, _ rhs: MediaInfo?) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none):
            return true
        case let (.movie(leftID, _, _, _), .movie(rightID, _, _, _)):
            return leftID == rightID
        case let (
            .episode(leftShowID, leftSeason, leftEpisode, _, _, _),
            .episode(rightShowID, rightSeason, rightEpisode, _, _, _)
        ):
            return leftShowID == rightShowID
                && leftSeason == rightSeason
                && leftEpisode == rightEpisode
        default:
            return false
        }
    }

    private func replaceCurrentPlayback(with replacement: PlaybackRequest, reason: String) {
        guard !isReplacingCurrentPlayback,
              !hasFinalizedPlaybackSession,
              !hasEndedMediaStatePlaybackLease,
              !isHandingOffPlaybackEngine,
              !isPictureInPictureActiveOrStarting,
              viewIfLoaded?.window != nil else {
            Self.invalidateAbandonedSkyStreamPlayback(replacement)
            restoreOutgoingPlaybackFenceIfNeeded()
            Logger.shared.log(
                "NormalPlayer: ignored stale or unavailable replacement reason=\(reason)",
                type: "Player"
            )
            return
        }

        let prepared: PlaybackRequest
        do {
            prepared = try PlaybackExternalAudioTransport.prepare(replacement)
        } catch {
            Self.invalidateAbandonedSkyStreamPlayback(replacement)
            restoreOutgoingPlaybackFenceIfNeeded()
            if let context = replacement.launchContext,
               context.autoMode, let callback = replacement.onPlaybackStartupFailure {
                let report = PlaybackFailureReport(context: context, message: error.localizedDescription, isSourceFailure: true)
                dismiss(animated: true) { callback(report) }
            } else if let context = replacement.launchContext {
                showManualPlaybackFailureAlert(.init(context: context, message: error.localizedDescription, isSourceFailure: true))
            }
            return
        }
        let replacement = prepared

        playbackReplacementGeneration &+= 1
        let generation = playbackReplacementGeneration
        let selectionController = presentedViewController
        activeSourceSelectionID = nil
        isReplacingCurrentPlayback = true
        Logger.shared.log(
            "NormalPlayer: beginning in-place playback replacement reason=\(reason)",
            type: "Player"
        )
        finishInPlaceReplacement(
            replacement,
            reason: reason,
            generation: generation,
            selectionController: selectionController,
            retryCount: 0
        )
    }

    private func finishInPlaceReplacement(
        _ replacement: PlaybackRequest,
        reason: String,
        generation: Int,
        selectionController: UIViewController?,
        retryCount: Int
    ) {
        guard isReplacingCurrentPlayback,
              playbackReplacementGeneration == generation,
              !hasFinalizedPlaybackSession,
              !hasEndedMediaStatePlaybackLease,
              !isHandingOffPlaybackEngine,
              !isPictureInPictureActiveOrStarting,
              viewIfLoaded?.window != nil else {
            Self.invalidateAbandonedSkyStreamPlayback(replacement)
            cancelInPlaceReplacement(reason: "lifecycle changed while waiting reason=\(reason)")
            return
        }

        if let presented = presentedViewController {
            guard selectionController === presented else {
                Self.invalidateAbandonedSkyStreamPlayback(replacement)
                cancelInPlaceReplacement(reason: "another controller replaced the source picker reason=\(reason)")
                return
            }
            if !presented.isBeingDismissed {
                presented.dismiss(animated: false)
            }
            guard retryCount < 120 else {
                Self.invalidateAbandonedSkyStreamPlayback(replacement)
                cancelInPlaceReplacement(reason: "source picker dismissal timed out reason=\(reason)")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else {
                    Self.invalidateAbandonedSkyStreamPlayback(replacement)
                    return
                }
                self.finishInPlaceReplacement(
                    replacement,
                    reason: reason,
                    generation: generation,
                    selectionController: selectionController,
                    retryCount: retryCount + 1
                )
            }
            return
        }

        applyInPlacePlaybackReplacement(replacement, reason: reason, generation: generation)
    }

    private func cancelInPlaceReplacement(reason: String) {
        guard isReplacingCurrentPlayback else { return }
        isReplacingCurrentPlayback = false
        restoreOutgoingPlaybackFenceIfNeeded()
        didRequestNextEpisode = false
        nextEpisodeButton.isEnabled = true
        mediaControlsController?.showTemporarily()
        Logger.shared.log("NormalPlayer: cancelled in-place replacement \(reason)", type: "Player")
    }

    private func applyInPlacePlaybackReplacement(
        _ replacement: PlaybackRequest,
        reason: String,
        generation: Int
    ) {
        guard playbackReplacementGeneration == generation,
              isReplacingCurrentPlayback,
              !hasFinalizedPlaybackSession,
              !hasEndedMediaStatePlaybackLease,
              !isHandingOffPlaybackEngine,
              !isPictureInPictureActiveOrStarting,
              viewIfLoaded?.window != nil else {
            Self.invalidateAbandonedSkyStreamPlayback(replacement)
            cancelInPlaceReplacement(reason: "commit became stale reason=\(reason)")
            return
        }

        let changesMedia = !hasSameMediaIdentity(mediaInfo, replacement.mediaInfo)
        let preferredEngine = PlaybackEngine.selected
        let requiresTypedMPVTransport = replacement.launchContext?.sourceKind == .skyStream
        let requiresExternalAudioMPV = PlaybackExternalAudioTransport.requiresMPV(replacement.url)

        endHoldSpeed()
        player?.pause()
        persistCurrentProgressForAccountBoundary()
        ProgressManager.shared.flushPendingSave()
        if requiresTypedMPVTransport
            || requiresExternalAudioMPV
            || preferredEngine == .mpv
            || PlaybackCoordinator.shared.shouldHandOffAVPlayerDirectly(for: replacement) {
            isReplacingCurrentPlayback = false
            clearOutgoingPlaybackFence()
            let handoffReason: String
            if PlaybackCoordinator.shared.requiresMPVForTrueHD(replacement) {
                handoffReason = TrueHDAudioPolicy.mpvHandoffReason
            } else if requiresExternalAudioMPV {
                handoffReason = PlaybackExternalAudioTransport.mpvReason
            } else if requiresTypedMPVTransport {
                handoffReason = "This provider uses Pandora's typed MPV transport."
            } else if preferredEngine == .mpv {
                handoffReason = "The saved playback engine preference is MPV."
            } else {
                handoffReason = "AVPlayer does not support this stream container."
            }
            Logger.shared.log(
                "NormalPlayer: handing selected stream to Molten preference=\(preferredEngine.rawValue) extension=.\(replacement.url.pathExtension.lowercased()) reason=\(reason)",
                type: "Player"
            )
            PlaybackCoordinator.shared.handOffAVPlayerToMolten(
                self,
                request: replacement,
                reason: handoffReason
            )
            return
        }

        clearOutgoingPlaybackFence()
        playbackLoadGeneration &+= 1
        tearDownPlaybackItemObservers()

        playbackDidStart = false
        playbackFailureHandled = false
        slowProbeCount = 0
        startupLastObservedTime = nil
        startupProgressAdvanceCount = 0
        currentPosition = 0
        currentDuration = 0
        pendingPlaybackFailureAlert = nil
        isHandingOffPlaybackEngine = false
        isCoordinatorEngineFallback = false
        automaticallyFallsBackToMolten = false
        onAutomaticPlaybackFallback = nil
        nextEpisodeTarget = nil
        localNextEpisodeFallback = nil
        nextEpisodeResolutionStarted = false
        didRequestNextEpisode = false
        nextEpisodeVisibilityGeneration &+= 1
        nextEpisodeButton.layer.removeAllAnimations()
        nextEpisodeButton.isEnabled = true
        nextEpisodeButton.alpha = 0
        nextEpisodeButton.isHidden = true

        if player?.status == .failed {
            player = nil
        }
        configure(with: replacement)
        beginMediaStatePlaybackLeaseIfNeeded()
        if preferredEngine == .automatic {
            PlaybackCoordinator.shared.armMoltenFallback(for: self, request: replacement)
        }

        setupMediaControls()
        if let mediaInfo {
            setupProgressTracking(for: mediaInfo)
        }
        setupPlaybackStartupMonitoring()
        setupItemNotifications()
        setupInterfaceTimeObserver()
        scheduleMediaSelection()
        applyPlaybackLockState(capturingOrientationIfNeeded: false)
        view.bringSubviewToFront(nextEpisodeButton)

        isReplacingCurrentPlayback = false
        Logger.shared.log(
            "NormalPlayer: completed in-place playback replacement reason=\(reason) preference=\(preferredEngine.rawValue) moltenFallback=\(preferredEngine == .automatic)",
            type: "Player"
        )
        playAtDefaultSpeed()
    }

    private func fenceOutgoingPlayback(for selectionID: UUID) {
        guard activeSourceSelectionID == selectionID,
              !hasFinalizedPlaybackSession,
              !hasEndedMediaStatePlaybackLease,
              !isHandingOffPlaybackEngine,
              let item = player?.currentItem else { return }
        if committedSourceSelectionID == selectionID { return }

        committedSourceSelectionID = selectionID
        committedSourceSelectionItem = item
        playbackLoadGeneration &+= 1
        if let startupTimeObserverToken {
            player?.removeTimeObserver(startupTimeObserverToken)
            self.startupTimeObserverToken = nil
        }
        startupWorkItem?.cancel()
        startupWorkItem = nil
        startupProbeTask?.cancel()
        startupProbeTask = nil
        postStartStallWorkItem?.cancel()
        postStartStallWorkItem = nil
        mediaSelectionTask?.cancel()
        mediaSelectionTask = nil
        mediaSelectionOperationGeneration &+= 1
        isApplyingMediaSelection = false
        Logger.shared.log(
            "NormalPlayer: fenced outgoing AV item for committed source selection",
            type: "Player"
        )
    }

    private func beginSourceSelection(_ selectionID: UUID) {

        restoreOutgoingPlaybackFenceIfNeeded()
        activeSourceSelectionID = selectionID
    }

    private func clearOutgoingPlaybackFence() {
        committedSourceSelectionID = nil
        committedSourceSelectionItem = nil
    }

    private func restoreOutgoingPlaybackFenceIfNeeded(for selectionID: UUID? = nil) {
        guard let committedID = committedSourceSelectionID,
              selectionID == nil || selectionID == committedID else { return }
        let item = committedSourceSelectionItem
        clearOutgoingPlaybackFence()
        guard !hasFinalizedPlaybackSession,
              !hasEndedMediaStatePlaybackLease,
              !isHandingOffPlaybackEngine,
              viewIfLoaded?.window != nil,
              let item,
              player?.currentItem === item else { return }

        setupPlaybackStartupMonitoring()
        setupItemNotifications()
        setupInterfaceTimeObserver()
        scheduleMediaSelection()
        Logger.shared.log(
            "NormalPlayer: restored outgoing AV item after source selection cancellation",
            type: "Player"
        )
    }
}
#endif

#if os(iOS)
private final class IOSAVPlayerSurfaceView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var player: AVPlayer? {
        get { playerLayer.player }
        set { playerLayer.player = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }
}

private final class IOSAVPlayerGradientView: UIView {
    enum Edge {
        case top
        case bottom
    }

    private let edge: Edge
    private var gradientLayer: CAGradientLayer { layer as! CAGradientLayer }

    override class var layerClass: AnyClass { CAGradientLayer.self }

    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1)
        switch edge {
        case .top:
            gradientLayer.colors = [
                UIColor.black.withAlphaComponent(0.72).cgColor,
                UIColor.black.withAlphaComponent(0.32).cgColor,
                UIColor.clear.cgColor
            ]
        case .bottom:
            gradientLayer.colors = [
                UIColor.clear.cgColor,
                UIColor.black.withAlphaComponent(0.34).cgColor,
                UIColor.black.withAlphaComponent(0.76).cgColor
            ]
        }
    }

    required init?(coder: NSCoder) {
        nil
    }
}

@MainActor
private final class IOSAVPlayerMediaControlsController {
    private struct Candidate {
        let url: URL
        let title: String
        let languageTag: String?
        let headers: [String: String]
    }

    var onSelectionChanged: ((_ externalSelected: Bool, _ allowEmbeddedFallback: Bool) -> Void)?
    var onEmbeddedSubtitleSelectionChanged: ((_ languageTag: String?) -> Void)?
    var onAudioSelectionChanged: ((_ languageTag: String?) -> Void)?
    /// The user picked a TrueHD track AVPlayer cannot decode;
    /// the owner hands playback to MPV instead of going silent.
    var onTrueHDAudioSelected: (() -> Void)?
    var onClose: (() -> Void)?
    var onPlaybackIntentChange: (() -> Void)?
    var onUserPlayPauseIntent: ((Bool) -> Void)?
    var onPlaybackLockToggle: (() -> Void)?
    var onPictureInPicture: (() -> Void)?
    var onServices: (() -> Void)?
    var hasSelectedSubtitle: Bool { selectedIndex != nil }
    var selectedExternalSubtitleLanguage: String? {
        guard let selectedIndex, candidates.indices.contains(selectedIndex) else { return nil }
        return candidates[selectedIndex].languageTag
    }

    private weak var player: AVPlayer?
    private let candidates: [Candidate]
    private let subtitleSourceKind: PlaybackSourceKind?
    private let subtitleSourceID: String?
    private let label = UILabel()
    private let topGradient = IOSAVPlayerGradientView(edge: .top)
    private let bottomGradient = IOSAVPlayerGradientView(edge: .bottom)
    private let topRail = UIVisualEffectView(effect: nil)
    private let controlRail = UIVisualEffectView(effect: nil)
    private let transportContainer = UIView()
    private let closeButton = UIButton(type: .system)
    private let playbackLockButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let episodeSubtitleLabel = UILabel()
    private let scrubTooltipLabel = UILabel()
    private var scrubTooltipCenterConstraint: NSLayoutConstraint?
    private let subtitleButton = UIButton(type: .system)
    private let audioButton = UIButton(type: .system)
    private let pictureInPictureButton = UIButton(type: .system)
    private let airPlayRoutePickerContainer = UIView()
    private let airPlayRoutePickerView = AVRoutePickerView()
    private let servicesButton = UIButton(type: .system)
    private let speedButton = UIButton(type: .system)
    private let performanceButton = UIButton(type: .system)
    private let performancePanel = UIVisualEffectView(effect: nil)
    private let performanceLabel = UILabel()
    private let rewindGlass = UIVisualEffectView(effect: nil)
    private let playPauseGlass = UIVisualEffectView(effect: nil)
    private let forwardGlass = UIVisualEffectView(effect: nil)
    private let rewindButton = UIButton(type: .system)
    private let playPauseButton = UIButton(type: .system)
    private let forwardButton = UIButton(type: .system)
    private let timelineSlider = UISlider()
    private let currentTimeLabel = UILabel()
    private let durationLabel = UILabel()
    private var subtitleBottomConstraint: NSLayoutConstraint?
    private var isScrubbing = false
    private var wasPlayingBeforeScrub = false
    private var selectedIndex: Int?
    private var cues: [TVExternalSubtitleCue] = []
    private var download: TVBoundedSubtitleDownload?
    private var localLoadTask: Task<Void, Never>?
    private var localLoadGeneration = UUID()
    private var mediaOptionsTask: Task<Void, Never>?
    private var mediaOptionsLoadGeneration = 0
    private var visibilityWorkItem: DispatchWorkItem?
    private var embeddedSubtitleGroup: AVMediaSelectionGroup?
    private var audioGroup: AVMediaSelectionGroup?
    private var isLoadingMediaOptions = true
    /// Speed chosen in the speed menu (seeded from the
    /// `defaultPlaybackSpeed` setting); pause/resume and scrubbing
    /// resume at this rate instead of resetting to 1x.
    private var selectedSpeed: Float = 1.0
    private var performanceTimer: Timer?
    private var isPerformanceOverlayShown = false
    private var performanceOverlaySuppressed = false
    private weak var performanceTrackItem: AVPlayerItem?
    private var performanceNaturalSize: CGSize = .zero
    private var performanceHasDolbyVision: Bool?
    private var performanceDolbyVisionProfile: Int?
    private var performanceDolbyVisionCompatibilityID: Int?
    private var performanceRangeText: String?
    private var performanceCodecName: String?
    private var performanceBitDepth: Int?
    private var performanceTrackLoadInFlight = false
    private var lastCPUProcessTime: TimeInterval?
    private var lastCPUWallTime: TimeInterval?
    private var lastCPUUsagePercent: Double = 0

    init(
        subtitleURLs: [String],
        subtitleNames: [String]?,
        subtitleHeadersByURL: [String: [String: String]]?,
        subtitleSourceKind: PlaybackSourceKind?,
        subtitleSourceID: String?,
        selectionIntent: PlaybackMediaSelectionIntent,
        player: AVPlayer,
        overlayView: UIView,
        title: String
    ) {
        self.player = player
        self.subtitleSourceKind = subtitleSourceKind
        self.subtitleSourceID = subtitleSourceID
        candidates = PlaybackAttachedSubtitleAdmission.allows(
            sourceKind: subtitleSourceKind,
            sourceID: subtitleSourceID
        ) ? Self.makeCandidates(
            subtitleURLs: subtitleURLs,
            subtitleNames: subtitleNames,
            subtitleHeadersByURL: subtitleHeadersByURL
        ) : []
        let savedSpeed = ProfileSettingsStore.active.double(forKey: "defaultPlaybackSpeed")
        selectedSpeed = Float(savedSpeed > 0 ? min(max(savedSpeed, 0.25), 3.0) : 1.0)
        if #available(iOS 16.0, *) {
            player.defaultRate = selectedSpeed
        }
        configureOverlay(in: overlayView, title: title)
        syncPerformanceOverlay()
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
        rebuildMenus()
        refreshMediaOptions()
        if let selectedIndex {
            loadCandidate(at: selectedIndex, notify: false)
        }
    }

    func update(time: Double) {
        updateTransport(time: time)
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

    func disableForNativeSelection() {
        clearExternalSelection()
        rebuildMenus()
    }

    func refreshMediaOptions() {
        mediaOptionsTask?.cancel()
        mediaOptionsLoadGeneration &+= 1
        let generation = mediaOptionsLoadGeneration
        embeddedSubtitleGroup = nil
        audioGroup = nil
        isLoadingMediaOptions = true
        rebuildMenus()
        guard let item = player?.currentItem else {
            isLoadingMediaOptions = false
            rebuildMenus()
            return
        }

        mediaOptionsTask = Task { @MainActor [weak self, weak item] in
            guard let self, let item else { return }
            let subtitleGroup = try? await item.asset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled,
                  self.mediaOptionsLoadGeneration == generation,
                  self.player?.currentItem === item else { return }
            let audioGroup = try? await item.asset.loadMediaSelectionGroup(for: .audible)
            guard !Task.isCancelled,
                  self.mediaOptionsLoadGeneration == generation,
                  self.player?.currentItem === item else { return }
            self.embeddedSubtitleGroup = subtitleGroup
            self.audioGroup = audioGroup
            self.isLoadingMediaOptions = false
            self.mediaOptionsTask = nil

            if subtitleGroup?.allowsEmptySelection == false, self.selectedIndex != nil {
                self.clearExternalSelection()
                self.onSelectionChanged?(false, true)
            }
            self.rebuildMenus()
        }
    }

    func refreshSelectionState() {
        rebuildMenus()
    }

    func invalidate() {
        stopPerformanceTimer()
        cancelLoads()
        visibilityWorkItem?.cancel()
        visibilityWorkItem = nil
        mediaOptionsTask?.cancel()
        mediaOptionsTask = nil
        mediaOptionsLoadGeneration &+= 1
        selectedIndex = nil
        cues = []
        embeddedSubtitleGroup = nil
        audioGroup = nil
        label.removeFromSuperview()
        topGradient.removeFromSuperview()
        bottomGradient.removeFromSuperview()
        topRail.removeFromSuperview()
        transportContainer.removeFromSuperview()
        controlRail.removeFromSuperview()
        performancePanel.removeFromSuperview()
    }

    var controlsAreVisible: Bool {
        !topRail.isHidden && topRail.alpha > 0.01
    }

    func finishSurfaceTap(startedWithControlsVisible: Bool) {
        if startedWithControlsVisible {
            hideControls()
        } else {

            showTemporarily()
        }
    }

    /// Keep every control glyph strictly above its glass rail/orb.
    /// UIButton re-inserts its image/title views on state and
    /// configuration changes, so pin z-order in layer space and
    /// re-assert it whenever the controls are shown. The scrubber
    /// slider/thumb is deliberately not touched.
    func raiseControlIconsAboveGlass() {
        let buttons = [
            closeButton, playbackLockButton, pictureInPictureButton,
            subtitleButton, servicesButton,
            speedButton, audioButton, performanceButton,
            rewindButton, playPauseButton, forwardButton
        ]
        for button in buttons {
            if let imageView = button.imageView {
                imageView.layer.zPosition = 2
                imageView.alpha = 1
                button.bringSubviewToFront(imageView)
            }
            if let titleLabel = button.titleLabel {
                titleLabel.layer.zPosition = 2
                titleLabel.alpha = 1
                button.bringSubviewToFront(titleLabel)
            }
        }
        titleLabel.layer.zPosition = 2
        topRail.contentView.layer.zPosition = 1
        controlRail.contentView.layer.zPosition = 1
    }

    func showTemporarily() {
        raiseControlIconsAboveGlass()
        performanceOverlaySuppressed = false
        syncPerformanceOverlay()
        visibilityWorkItem?.cancel()
        topGradient.isHidden = false
        bottomGradient.isHidden = false
        topRail.isHidden = false
        transportContainer.isHidden = false
        controlRail.isHidden = false
        subtitleBottomConstraint?.constant = min(Self.subtitleBottomConstant, -140)
        UIView.animate(
            withDuration: 0.2,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.topGradient.alpha = 1
            self.bottomGradient.alpha = 1
            self.topRail.alpha = 1
            self.transportContainer.alpha = 1
            self.controlRail.alpha = 1
            self.label.superview?.layoutIfNeeded()
        }

        let workItem = DispatchWorkItem { [weak self] in
            self?.hideControls()
        }
        visibilityWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: workItem)
    }

    private func hideControls() {
        visibilityWorkItem?.cancel()
        visibilityWorkItem = nil
        UIView.animate(
            withDuration: 0.2,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.topGradient.alpha = 0
            self.bottomGradient.alpha = 0
            self.topRail.alpha = 0
            self.transportContainer.alpha = 0
            self.controlRail.alpha = 0
        } completion: { [weak self] _ in
            guard let self, self.controlRail.alpha == 0 else { return }
            self.topGradient.isHidden = true
            self.bottomGradient.isHidden = true
            self.topRail.isHidden = true
            self.transportContainer.isHidden = true
            self.controlRail.isHidden = true
            self.subtitleBottomConstraint?.constant = Self.subtitleBottomConstant
        }
    }

    func setPictureInPictureAvailable(_ available: Bool) {
        pictureInPictureButton.isEnabled = available
        pictureInPictureButton.alpha = available ? 1 : 0.42
    }

    func setServicesAvailable(_ available: Bool) {
        servicesButton.isHidden = !available
        servicesButton.isEnabled = available
    }

    func hideImmediately() {
        visibilityWorkItem?.cancel()
        visibilityWorkItem = nil
        topGradient.isHidden = true
        bottomGradient.isHidden = true
        topRail.isHidden = true
        transportContainer.isHidden = true
        controlRail.isHidden = true
        // The overlay returns with the controls if its setting is
        // still enabled.
        performanceOverlaySuppressed = true
        syncPerformanceOverlay()
    }

    func setPlaybackLocked(_ locked: Bool) {
        let isAvailable = PlayerPlaybackLockSettings.isEnabled()
        playbackLockButton.isHidden = !isAvailable
        playbackLockButton.isEnabled = isAvailable
        playbackLockButton.setImage(
            UIImage(systemName: locked ? "lock.fill" : "lock.open"),
            for: .normal
        )
        playbackLockButton.accessibilityLabel = locked ? "Unlock player" : "Lock player"
        playbackLockButton.accessibilityHint = locked
            ? "Allows orientation changes and closing the video"
            : "Locks the current orientation and prevents closing the video"
        playbackLockButton.accessibilityValue = locked ? "Locked" : "Unlocked"
        closeButton.isEnabled = !locked
        closeButton.alpha = locked ? 0.35 : 1.0
        closeButton.accessibilityHint = locked ? "Unlock the player before closing" : nil
    }

    private func configureOverlay(in overlay: UIView, title: String) {
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 4
        label.textAlignment = .center
        label.textColor = .white
        label.backgroundColor = UIColor(red: 0.02, green: 0.03, blue: 0.10, alpha: 0.62)
        label.layer.cornerRadius = 12
        label.layer.masksToBounds = true
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.72
        label.isHidden = true
        label.accessibilityTraits = .staticText
        overlay.addSubview(label)

        configureChromeButton(
            closeButton,
            imageName: "xmark",
            accessibilityLabel: "Close player",
            insideGlassBar: true
        ) { [weak self] in
            self?.onClose?()
        }

        configureChromeButton(
            playbackLockButton,
            imageName: "lock.open",
            accessibilityLabel: "Lock player",
            insideGlassBar: true
        ) { [weak self] in
            self?.onPlaybackLockToggle?()
        }
        setPlaybackLocked(PlayerPlaybackLockSettings.isLocked())

        configureMenuButton(
            subtitleButton,
            imageName: "captions.bubble",
            label: "Subtitles",
            accessibilityLabel: "Subtitles",
            accessibilityIdentifier: "AVPlayer.Subtitles"
        )
        configureMenuButton(
            audioButton,
            imageName: "speaker.wave.2",
            label: "Audio",
            accessibilityLabel: "Audio tracks",
            accessibilityIdentifier: "AVPlayer.Audio"
        )
        configureMenuButton(
            speedButton,
            imageName: "gauge.with.dots.needle.50percent",
            label: "Speed",
            accessibilityLabel: "Playback speed",
            accessibilityIdentifier: "AVPlayer.Speed"
        )
        configureChromeButton(
            servicesButton,
            imageName: "square.stack.3d.up",
            label: "Source",
            accessibilityLabel: "Choose another source"
        ) { [weak self] in
            self?.showTemporarily()
            self?.onServices?()
        }
        servicesButton.accessibilityHint = "Opens Services for the current media"
        servicesButton.accessibilityIdentifier = "AVPlayer.Services"

        configureChromeButton(
            performanceButton,
            imageName: "gauge.with.dots.needle.50percent",
            label: "Performance",
            accessibilityLabel: "Performance overlay"
        ) { [weak self] in
            self?.togglePerformanceOverlay()
        }
        performanceButton.accessibilityHint = "Shows or hides playback performance"
        performanceButton.accessibilityIdentifier = "AVPlayer.PerformanceOverlay"

        configureChromeButton(
            pictureInPictureButton,
            imageName: "pip.enter",
            accessibilityLabel: "Picture in Picture",
            insideGlassBar: true
        ) { [weak self] in
            self?.showTemporarily()
            self?.onPictureInPicture?()
        }
        setPictureInPictureAvailable(false)

        configureAirPlayRoutePicker()

        configureChromeButton(
            rewindButton,
            imageName: "gobackward.10",
            accessibilityLabel: "Back 10 seconds",
            pointSize: 30,
            clearBackground: true
        ) { [weak self] in
            self?.seek(by: -10)
        }
        configureChromeButton(
            playPauseButton,
            imageName: "play.fill",
            accessibilityLabel: "Play",
            pointSize: 46,
            clearBackground: true
        ) { [weak self] in
            self?.togglePlayback()
        }
        configureChromeButton(
            forwardButton,
            imageName: "goforward.10",
            accessibilityLabel: "Forward 10 seconds",
            pointSize: 30,
            clearBackground: true
        ) { [weak self] in
            self?.seek(by: 10)
        }

        var rewindConfiguration = rewindButton.configuration ?? .plain()
        rewindConfiguration.image = IOSAVPlayerControlStyle.sakuraSkipImage(seconds: 10, forward: false)
        rewindButton.configuration = rewindConfiguration
        var forwardConfiguration = forwardButton.configuration ?? .plain()
        forwardConfiguration.image = IOSAVPlayerControlStyle.sakuraSkipImage(seconds: 10, forward: true)
        forwardButton.configuration = forwardConfiguration

        // Centred serif title with smaller gold italic episode
        // subtitle beneath (2027-01-01 video). The combined
        // "Show  ·  S1 · E4" display title splits at the episode
        // marker; plain titles stay on one line.
        let displayTitle = title.isEmpty ? "Now Playing" : title
        if let marker = displayTitle.range(of: "  \u{00B7}  S") {
            titleLabel.text = String(displayTitle[..<marker.lowerBound])
            episodeSubtitleLabel.text = "S" + String(displayTitle[marker.upperBound...])
            episodeSubtitleLabel.isHidden = false
        } else {
            titleLabel.text = displayTitle
            episodeSubtitleLabel.text = nil
            episodeSubtitleLabel.isHidden = true
        }
        titleLabel.textColor = IOSAVPlayerControlStyle.cream
        titleLabel.font = IOSAVPlayerControlStyle.serifFont(size: 22, bold: true)
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.72
        titleLabel.accessibilityTraits = .header
        titleLabel.accessibilityLabel = displayTitle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        episodeSubtitleLabel.textColor = IOSAVPlayerControlStyle.gold.withAlphaComponent(0.95)
        episodeSubtitleLabel.font = UIFont(name: "Georgia-Italic", size: 13.5)
            ?? IOSAVPlayerControlStyle.serifFont(size: 13.5)
        episodeSubtitleLabel.textAlignment = .center
        episodeSubtitleLabel.numberOfLines = 1
        episodeSubtitleLabel.lineBreakMode = .byTruncatingTail
        episodeSubtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        [currentTimeLabel, durationLabel].forEach { timeLabel in
            timeLabel.textColor = IOSAVPlayerControlStyle.cream.withAlphaComponent(0.9)
            timeLabel.font = true
                ? IOSAVPlayerControlStyle.serifFont(size: 12)
                : .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            timeLabel.textAlignment = .center
            timeLabel.text = "00:00"
        }
        currentTimeLabel.accessibilityLabel = "Elapsed time"
        durationLabel.accessibilityLabel = "Time remaining"
        durationLabel.text = "-00:00"
        timelineSlider.minimumValue = 0
        timelineSlider.maximumValue = 1
        timelineSlider.minimumTrackTintColor = IOSAVPlayerControlStyle.gold
        timelineSlider.maximumTrackTintColor = UIColor(red: 0.16, green: 0.20, blue: 0.34, alpha: 0.85)
        // Resting small glass circle/gold dot; scrubbing grows
        // into a large glass bubble with the Pandora rabbit
        // (user order 2027-01-01, replaces the hourglass thumb).
        timelineSlider.setThumbImage(
            IOSAVPlayerControlStyle.pandoraThumbImage(diameter: 34, scrubbing: false), for: .normal
        )
        timelineSlider.setThumbImage(
            IOSAVPlayerControlStyle.pandoraThumbImage(diameter: 54, scrubbing: true), for: .highlighted
        )
        timelineSlider.accessibilityLabel = "Playback position"
        timelineSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onPlaybackIntentChange?()
            self.isScrubbing = true
            // Waiting-to-play is still playing intent: capturing
            // only .playing meant a scrub during buffering never
            // resumed afterwards.
            self.wasPlayingBeforeScrub = self.player?.timeControlStatus != .paused
            self.player?.pause()
            self.updateScrubTooltip()
            self.showTemporarily()
        }, for: .touchDown)
        timelineSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let position = Double(self.timelineSlider.value)
            self.currentTimeLabel.text = Self.formatTime(position)
            let duration = Double(self.timelineSlider.maximumValue)
            self.durationLabel.text = duration > 1
                ? "-" + Self.formatTime(max(duration - position, 0))
                : "--:--"
            self.updateScrubTooltip()
            self.showTemporarily()
        }, for: .valueChanged)
        timelineSlider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.finishScrubbing(at: Double(self.timelineSlider.value))
        }, for: [.touchUpInside, .touchUpOutside, .touchCancel])

        [topGradient, bottomGradient].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.alpha = 0
            $0.isHidden = true
            overlay.insertSubview($0, belowSubview: label)
        }

        // No top rail: close/lock/PiP/AirPlay are individual
        // circular dark-glass orbs (added below), title centred.
        topRail.effect = nil
        topRail.layer.borderWidth = 0
        topRail.layer.borderColor = nil
        // Approved design: no bottom rail — each bottom control
        // is its own circular liquid-glass orb (added below).
        controlRail.effect = nil
        controlRail.layer.borderWidth = 0
        controlRail.layer.borderColor = nil

        // Performance overlay: glass panel, top-left below the top bar.
        // Visible whenever its setting is on, controls shown or not.
        IOSAVPlayerControlStyle.applyGlass(to: performancePanel, cornerRadius: 16)
        performancePanel.translatesAutoresizingMaskIntoConstraints = false
        performancePanel.isHidden = true
        performancePanel.alpha = 0
        performancePanel.isUserInteractionEnabled = false
        performancePanel.accessibilityIdentifier = "AVPlayer.PerformancePanel"
        performanceLabel.translatesAutoresizingMaskIntoConstraints = false
        performanceLabel.numberOfLines = 0
        performanceLabel.accessibilityTraits = .staticText
        performancePanel.contentView.addSubview(performanceLabel)
        overlay.addSubview(performancePanel)
        topRail.translatesAutoresizingMaskIntoConstraints = false
        topRail.alpha = 0
        topRail.isHidden = true
        topRail.accessibilityIdentifier = "AVPlayer.TopControls"
        overlay.addSubview(topRail)

        let titleStack = UIStackView(arrangedSubviews: [titleLabel, episodeSubtitleLabel])
        titleStack.axis = .vertical
        titleStack.alignment = .center
        titleStack.spacing = 1
        let topStack = UIStackView(arrangedSubviews: [
            closeButton,
            playbackLockButton,
            titleStack,
            pictureInPictureButton,
            airPlayRoutePickerContainer
        ])
        topStack.translatesAutoresizingMaskIntoConstraints = false
        topStack.axis = .horizontal
        topStack.alignment = .center
        topStack.spacing = 6
        topStack.setCustomSpacing(12, after: playbackLockButton)
        topStack.setCustomSpacing(12, after: titleStack)
        topRail.contentView.addSubview(topStack)
        // Individual circular dark-glass orbs behind the top
        // controls (no rail), icons raised above glass on show.
        for control in [closeButton, playbackLockButton, pictureInPictureButton] as [UIView]
            + [airPlayRoutePickerContainer] {
            let orb = UIVisualEffectView(effect: nil)
            IOSAVPlayerControlStyle.applyGlass(to: orb, cornerRadius: 22)
            orb.translatesAutoresizingMaskIntoConstraints = false
            orb.isUserInteractionEnabled = false
            orb.layer.zPosition = -1
            topRail.contentView.insertSubview(orb, belowSubview: topStack)
            NSLayoutConstraint.activate([
                orb.centerXAnchor.constraint(equalTo: control.centerXAnchor),
                orb.centerYAnchor.constraint(equalTo: control.centerYAnchor),
                orb.widthAnchor.constraint(equalToConstant: 44),
                orb.heightAnchor.constraint(equalToConstant: 44)
            ])
        }

        transportContainer.translatesAutoresizingMaskIntoConstraints = false
        transportContainer.alpha = 0
        transportContainer.isHidden = true
        transportContainer.accessibilityIdentifier = "AVPlayer.TransportControls"
        overlay.addSubview(transportContainer)

        for (glass, radius) in [(rewindGlass, CGFloat(34)), (playPauseGlass, CGFloat(58)), (forwardGlass, CGFloat(34))] {
            IOSAVPlayerControlStyle.applyGlass(to: glass, cornerRadius: radius)
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.isUserInteractionEnabled = false
            glass.layer.zPosition = -1
            glass.isHidden = false
            transportContainer.addSubview(glass)
        }
        let transportStack = UIStackView(arrangedSubviews: [rewindButton, playPauseButton, forwardButton])
        transportStack.translatesAutoresizingMaskIntoConstraints = false
        transportStack.axis = .horizontal
        transportStack.alignment = .center
        transportStack.spacing = 34
        transportContainer.addSubview(transportStack)

        controlRail.translatesAutoresizingMaskIntoConstraints = false
        controlRail.alpha = 0
        controlRail.isHidden = true
        controlRail.accessibilityIdentifier = "AVPlayer.MediaControls"
        overlay.addSubview(controlRail)

        let timelineStack = UIStackView(arrangedSubviews: [currentTimeLabel, timelineSlider, durationLabel])
        timelineStack.axis = .horizontal
        timelineStack.alignment = .center
        timelineStack.spacing = 10
        timelineStack.translatesAutoresizingMaskIntoConstraints = false
        controlRail.contentView.addSubview(timelineStack)

        let trackStack = UIStackView(arrangedSubviews: [
            subtitleButton,
            servicesButton,
            speedButton,
            audioButton,
            performanceButton
        ])
        trackStack.translatesAutoresizingMaskIntoConstraints = false
        trackStack.axis = .horizontal
        trackStack.alignment = .center
        trackStack.distribution = .fillEqually
        trackStack.spacing = 6
        controlRail.contentView.addSubview(trackStack)

        for button in [subtitleButton, servicesButton,
                       speedButton, audioButton, performanceButton] {
            let orb = UIVisualEffectView(effect: nil)
            IOSAVPlayerControlStyle.applyGlass(to: orb, cornerRadius: 26)
            orb.translatesAutoresizingMaskIntoConstraints = false
            orb.isUserInteractionEnabled = false
            orb.layer.zPosition = -1
            controlRail.contentView.insertSubview(orb, belowSubview: trackStack)
            NSLayoutConstraint.activate([
                orb.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                orb.centerYAnchor.constraint(equalTo: button.topAnchor, constant: 26),
                orb.widthAnchor.constraint(equalToConstant: 52),
                orb.heightAnchor.constraint(equalToConstant: 52)
            ])
        }
        // Dark glass time-tooltip pill above the scrub thumb,
        // shown only while scrubbing (2027-01-01 video).
        scrubTooltipLabel.translatesAutoresizingMaskIntoConstraints = false
        scrubTooltipLabel.font = IOSAVPlayerControlStyle.serifFont(size: 12.5)
        scrubTooltipLabel.textColor = IOSAVPlayerControlStyle.cream
        scrubTooltipLabel.textAlignment = .center
        scrubTooltipLabel.backgroundColor = UIColor(red: 0.02, green: 0.03, blue: 0.10, alpha: 0.78)
        scrubTooltipLabel.layer.cornerRadius = 11
        scrubTooltipLabel.layer.cornerCurve = .continuous
        scrubTooltipLabel.layer.borderWidth = 0.8
        scrubTooltipLabel.layer.borderColor = IOSAVPlayerControlStyle.gold.withAlphaComponent(0.7).cgColor
        scrubTooltipLabel.clipsToBounds = true
        scrubTooltipLabel.isHidden = true
        scrubTooltipLabel.isUserInteractionEnabled = false
        controlRail.contentView.addSubview(scrubTooltipLabel)
        let tooltipCenter = scrubTooltipLabel.centerXAnchor.constraint(
            equalTo: timelineSlider.leadingAnchor
        )
        scrubTooltipCenterConstraint = tooltipCenter
        NSLayoutConstraint.activate([
            tooltipCenter,
            scrubTooltipLabel.bottomAnchor.constraint(
                equalTo: timelineSlider.topAnchor, constant: -30
            ),
            scrubTooltipLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 58),
            scrubTooltipLabel.heightAnchor.constraint(equalToConstant: 24)
        ])

        let bottomWidth = controlRail.widthAnchor.constraint(
            equalTo: overlay.safeAreaLayoutGuide.widthAnchor,
            constant: -48
        )
        let subtitleBottom = label.bottomAnchor.constraint(
            equalTo: overlay.safeAreaLayoutGuide.bottomAnchor,
            constant: Self.subtitleBottomConstant
        )
        subtitleBottomConstraint = subtitleBottom

        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            label.leadingAnchor.constraint(
                greaterThanOrEqualTo: overlay.safeAreaLayoutGuide.leadingAnchor,
                constant: 24
            ),
            label.trailingAnchor.constraint(
                lessThanOrEqualTo: overlay.safeAreaLayoutGuide.trailingAnchor,
                constant: -24
            ),
            subtitleBottom,
            label.widthAnchor.constraint(
                lessThanOrEqualTo: overlay.safeAreaLayoutGuide.widthAnchor,
                multiplier: 0.82
            ),
            topGradient.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            topGradient.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            topGradient.topAnchor.constraint(equalTo: overlay.topAnchor),
            topGradient.heightAnchor.constraint(equalToConstant: 150),
            bottomGradient.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            bottomGradient.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            bottomGradient.bottomAnchor.constraint(equalTo: overlay.bottomAnchor),
            bottomGradient.heightAnchor.constraint(equalToConstant: 170),
            topRail.leadingAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.leadingAnchor, constant: 18),
            topRail.trailingAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.trailingAnchor, constant: -18),
            topRail.topAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.topAnchor, constant: 8),
            topRail.heightAnchor.constraint(equalToConstant: 54),
            topStack.leadingAnchor.constraint(equalTo: topRail.contentView.leadingAnchor, constant: 5),
            topStack.trailingAnchor.constraint(equalTo: topRail.contentView.trailingAnchor, constant: -5),
            topStack.topAnchor.constraint(equalTo: topRail.contentView.topAnchor),
            topStack.bottomAnchor.constraint(equalTo: topRail.contentView.bottomAnchor),
            performancePanel.leadingAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.leadingAnchor, constant: 18),
            performancePanel.topAnchor.constraint(equalTo: topRail.bottomAnchor, constant: 10),
            performancePanel.widthAnchor.constraint(lessThanOrEqualToConstant: 248),
            performancePanel.trailingAnchor.constraint(lessThanOrEqualTo: overlay.safeAreaLayoutGuide.trailingAnchor, constant: -18),
            performanceLabel.leadingAnchor.constraint(equalTo: performancePanel.contentView.leadingAnchor, constant: 14),
            performanceLabel.trailingAnchor.constraint(equalTo: performancePanel.contentView.trailingAnchor, constant: -14),
            performanceLabel.topAnchor.constraint(equalTo: performancePanel.contentView.topAnchor, constant: 10),
            performanceLabel.bottomAnchor.constraint(equalTo: performancePanel.contentView.bottomAnchor, constant: -10),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            playbackLockButton.widthAnchor.constraint(equalToConstant: 44),
            playbackLockButton.heightAnchor.constraint(equalToConstant: 44),
            pictureInPictureButton.widthAnchor.constraint(equalToConstant: 44),
            pictureInPictureButton.heightAnchor.constraint(equalToConstant: 44),
            airPlayRoutePickerContainer.widthAnchor.constraint(equalToConstant: 44),
            airPlayRoutePickerContainer.heightAnchor.constraint(equalToConstant: 44),
            transportContainer.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            transportContainer.centerYAnchor.constraint(equalTo: overlay.centerYAnchor, constant: -4),
            transportContainer.heightAnchor.constraint(equalToConstant: 116),
            transportStack.leadingAnchor.constraint(equalTo: transportContainer.leadingAnchor),
            transportStack.trailingAnchor.constraint(equalTo: transportContainer.trailingAnchor),
            transportStack.topAnchor.constraint(equalTo: transportContainer.topAnchor),
            transportStack.bottomAnchor.constraint(equalTo: transportContainer.bottomAnchor),
            playPauseButton.widthAnchor.constraint(equalToConstant: 116),
            playPauseButton.heightAnchor.constraint(equalToConstant: 116),
            rewindButton.widthAnchor.constraint(equalToConstant: 68),
            rewindButton.heightAnchor.constraint(equalToConstant: 68),
            forwardButton.widthAnchor.constraint(equalToConstant: 68),
            forwardButton.heightAnchor.constraint(equalToConstant: 68),
            rewindGlass.centerXAnchor.constraint(equalTo: rewindButton.centerXAnchor),
            rewindGlass.centerYAnchor.constraint(equalTo: rewindButton.centerYAnchor),
            rewindGlass.widthAnchor.constraint(equalTo: rewindButton.widthAnchor),
            rewindGlass.heightAnchor.constraint(equalTo: rewindButton.heightAnchor),
            playPauseGlass.centerXAnchor.constraint(equalTo: playPauseButton.centerXAnchor),
            playPauseGlass.centerYAnchor.constraint(equalTo: playPauseButton.centerYAnchor),
            playPauseGlass.widthAnchor.constraint(equalTo: playPauseButton.widthAnchor),
            playPauseGlass.heightAnchor.constraint(equalTo: playPauseButton.heightAnchor),
            forwardGlass.centerXAnchor.constraint(equalTo: forwardButton.centerXAnchor),
            forwardGlass.centerYAnchor.constraint(equalTo: forwardButton.centerYAnchor),
            forwardGlass.widthAnchor.constraint(equalTo: forwardButton.widthAnchor),
            forwardGlass.heightAnchor.constraint(equalTo: forwardButton.heightAnchor),
            controlRail.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            controlRail.bottomAnchor.constraint(
                equalTo: overlay.safeAreaLayoutGuide.bottomAnchor,
                constant: -12
            ),
            controlRail.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            controlRail.trailingAnchor.constraint(lessThanOrEqualTo: overlay.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            bottomWidth,
            controlRail.heightAnchor.constraint(equalToConstant: 128),
            timelineStack.leadingAnchor.constraint(equalTo: controlRail.contentView.leadingAnchor, constant: 14),
            timelineStack.trailingAnchor.constraint(equalTo: controlRail.contentView.trailingAnchor, constant: -14),
            timelineStack.topAnchor.constraint(equalTo: controlRail.contentView.topAnchor, constant: 4),
            timelineStack.heightAnchor.constraint(equalToConstant: 38),
            trackStack.leadingAnchor.constraint(equalTo: controlRail.contentView.leadingAnchor, constant: 8),
            trackStack.trailingAnchor.constraint(equalTo: controlRail.contentView.trailingAnchor, constant: -8),
            trackStack.topAnchor.constraint(equalTo: timelineStack.bottomAnchor, constant: 2),
            trackStack.bottomAnchor.constraint(equalTo: controlRail.contentView.bottomAnchor, constant: -6),
            subtitleButton.heightAnchor.constraint(equalToConstant: 70),
            servicesButton.heightAnchor.constraint(equalToConstant: 70),
            speedButton.heightAnchor.constraint(equalToConstant: 70),
            audioButton.heightAnchor.constraint(equalToConstant: 70),
            performanceButton.heightAnchor.constraint(equalToConstant: 70),
            currentTimeLabel.widthAnchor.constraint(equalToConstant: 56),
            durationLabel.widthAnchor.constraint(equalToConstant: 56)
        ])
    }

    private func configureChromeButton(
        _ button: UIButton,
        imageName: String,
        label: String? = nil,
        accessibilityLabel: String,
        pointSize: CGFloat = 18,
        insideGlassBar: Bool = false,
        clearBackground: Bool = false,
        action: @escaping () -> Void
    ) {
        button.configuration = IOSAVPlayerControlStyle.configuration(
            imageName: imageName,
            title: label,
            pointSize: label == nil ? pointSize : 17,
            contentInsets: label == nil
                ? NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
                : NSDirectionalEdgeInsets(top: 7, leading: 4, bottom: 7, trailing: 4),
            imagePadding: label == nil ? 0 : 3,
            titlePointSize: 10.5,
            imagePlacement: label == nil ? .leading : .top,
            insideGlassBar: insideGlassBar || label != nil,
            clearBackground: clearBackground
        )
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.7
        button.titleLabel?.lineBreakMode = .byTruncatingTail
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = accessibilityLabel
        IOSAVPlayerControlStyle.applyShadow(to: button)
        button.addAction(UIAction { [weak self] _ in
            self?.showTemporarily()
            action()
        }, for: .primaryActionTriggered)
    }

    private func configureAirPlayRoutePicker() {

        airPlayRoutePickerContainer.translatesAutoresizingMaskIntoConstraints = false
        airPlayRoutePickerContainer.isAccessibilityElement = false
        // Glass orb is added behind it in configureOverlay.
        airPlayRoutePickerContainer.backgroundColor = .clear

        airPlayRoutePickerView.translatesAutoresizingMaskIntoConstraints = false
        airPlayRoutePickerView.tintColor = IOSAVPlayerControlStyle.gold
        airPlayRoutePickerView.activeTintColor = .white
        airPlayRoutePickerView.prioritizesVideoDevices = true
        airPlayRoutePickerView.accessibilityLabel = "AirPlay"
        airPlayRoutePickerView.accessibilityHint = "Choose an AirPlay device"
        airPlayRoutePickerView.accessibilityIdentifier = "AVPlayer.AirPlay"
        airPlayRoutePickerContainer.addSubview(airPlayRoutePickerView)
        NSLayoutConstraint.activate([
            airPlayRoutePickerView.leadingAnchor.constraint(equalTo: airPlayRoutePickerContainer.leadingAnchor),
            airPlayRoutePickerView.trailingAnchor.constraint(equalTo: airPlayRoutePickerContainer.trailingAnchor),
            airPlayRoutePickerView.topAnchor.constraint(equalTo: airPlayRoutePickerContainer.topAnchor),
            airPlayRoutePickerView.bottomAnchor.constraint(equalTo: airPlayRoutePickerContainer.bottomAnchor)
        ])
    }

    private func updateTransport(time: Double) {
        let duration = player?.currentItem?.duration.seconds ?? .nan
        let validDuration = duration.isFinite && duration > 0 ? duration : 0
        if !isScrubbing {
            timelineSlider.maximumValue = Float(max(validDuration, 1))
            timelineSlider.value = Float(min(max(time.isFinite ? time : 0, 0), max(validDuration, 1)))
            currentTimeLabel.text = Self.formatTime(time)
        }
        if !isScrubbing {
            durationLabel.text = validDuration > 0
                ? "-" + Self.formatTime(max(validDuration - max(time.isFinite ? time : 0, 0), 0))
                : "--:--"
        }
        timelineSlider.isEnabled = validDuration > 0
        // Respect the setting if it changed outside this player
        // (e.g. profile switch) without waiting for a toggle tap.
        if Settings.shared.mpvPerformanceOverlayEnabled != isPerformanceOverlayShown
            || performanceOverlaySuppressed {
            syncPerformanceOverlay()
        }

        let isPlaying = player?.timeControlStatus != .paused
        var configuration = playPauseButton.configuration ?? .plain()
        configuration.image = UIImage(systemName: isPlaying ? "pause.fill" : "play.fill")
        playPauseButton.configuration = configuration
        playPauseButton.accessibilityLabel = isPlaying ? "Pause" : "Play"
    }

    private func togglePlayback() {
        guard let player else { return }
        onPlaybackIntentChange?()
        let willPlay = player.timeControlStatus == .paused
        onUserPlayPauseIntent?(willPlay)
        if willPlay {
            player.playImmediately(atRate: selectedSpeed)
        } else {
            player.pause()
        }
        updateTransport(time: player.currentTime().seconds)
    }

    private func seek(by offset: Double) {
        guard let player else { return }
        onPlaybackIntentChange?()
        let current = player.currentTime().seconds
        guard current.isFinite else { return }
        let duration = player.currentItem?.duration.seconds ?? .nan
        let target = duration.isFinite && duration > 0
            ? min(max(current + offset, 0), duration)
            : max(current + offset, 0)
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: CMTime(seconds: 0.1, preferredTimescale: 600),
            toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600)
        )
        updateTransport(time: target)
    }

    private func updateScrubTooltip() {
        let duration = Double(timelineSlider.maximumValue)
        let fraction = duration > 0
            ? min(max(Double(timelineSlider.value) / duration, 0), 1)
            : 0
        scrubTooltipLabel.text = Self.formatTime(Double(timelineSlider.value))
        scrubTooltipLabel.isHidden = false
        scrubTooltipCenterConstraint?.constant = CGFloat(fraction) * timelineSlider.bounds.width
    }

    private func finishScrubbing(at position: Double) {
        scrubTooltipLabel.isHidden = true
        guard isScrubbing, let player else { return }
        onPlaybackIntentChange?()
        isScrubbing = false
        player.seek(
            to: CMTime(seconds: position, preferredTimescale: 600),
            toleranceBefore: CMTime(seconds: 0.1, preferredTimescale: 600),
            toleranceAfter: CMTime(seconds: 0.1, preferredTimescale: 600)
        ) { [weak self, weak player] _ in
            DispatchQueue.main.async {
                guard let self, let player else { return }
                if self.wasPlayingBeforeScrub {
                    player.play()
                }
                self.wasPlayingBeforeScrub = false
                self.showTemporarily()
            }
        }
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        guard let total = Int(exactly: seconds.rounded(.down)) else { return "--:--" }
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let remainder = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainder)
        }
        return String(format: "%02d:%02d", minutes, remainder)
    }

    private func configureMenuButton(
        _ button: UIButton,
        imageName: String,
        label: String? = nil,
        accessibilityLabel: String,
        accessibilityIdentifier: String
    ) {
        button.configuration = IOSAVPlayerControlStyle.configuration(
            imageName: imageName,
            title: label,
            pointSize: 17,
            contentInsets: label == nil
                ? NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
                : NSDirectionalEdgeInsets(top: 7, leading: 4, bottom: 7, trailing: 4),
            imagePadding: label == nil ? 0 : 3,
            titlePointSize: 10.5,
            imagePlacement: label == nil ? .leading : .top,
            insideGlassBar: label != nil
        )
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.7
        button.titleLabel?.lineBreakMode = .byTruncatingTail
        button.translatesAutoresizingMaskIntoConstraints = false
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityIdentifier = accessibilityIdentifier
        button.accessibilityTraits.insert(.button)
        button.isPointerInteractionEnabled = true
        IOSAVPlayerControlStyle.applyShadow(to: button)
        button.addAction(UIAction { [weak self] _ in
            self?.showTemporarily()
        }, for: .menuActionTriggered)
    }

    private func rebuildMenus() {
        rebuildSubtitleMenu()
        rebuildAudioMenu()
        rebuildSpeedMenu()
        updateButtonAppearance()
    }

    // Native UIMenu: system glass material on iOS 26. UIKit exposes
    // no serif/font styling for menu titles, so titles stay system.
    private func rebuildSpeedMenu() {
        let speeds: [Float] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
        let actions = speeds.map { speed in
            UIAction(
                title: Self.formatSpeed(speed),
                image: UIImage(systemName: "hare.fill"),
                state: abs(selectedSpeed - speed) < 0.01 ? .on : .off
            ) { [weak self] _ in
                self?.selectSpeed(speed)
            }
        }
        speedButton.menu = UIMenu(
            title: "Playback Speed",
            image: UIImage(systemName: "hare.fill"),
            children: actions
        )
        speedButton.accessibilityValue = Self.formatSpeed(selectedSpeed)
        // Live rate inside the orb, "Speed" caption beneath
        // (2027-01-01 video).
        var configuration = speedButton.configuration ?? .plain()
        configuration.image = nil
        configuration.title = Self.formatSpeed(selectedSpeed)
            .replacingOccurrences(of: "x", with: "\u{00D7}")
        configuration.subtitle = "Speed"
        configuration.imagePlacement = .top
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = IOSAVPlayerControlStyle.serifFont(size: 15, bold: true)
            attributes.foregroundColor = IOSAVPlayerControlStyle.cream
            return attributes
        }
        speedButton.configuration = configuration
    }

    private static func formatSpeed(_ speed: Float) -> String {
        var text = String(format: "%.2f", speed)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text += "0" }
        return text + "x"
    }

    private func selectSpeed(_ speed: Float) {
        selectedSpeed = speed
        onPlaybackIntentChange?()
        if #available(iOS 16.0, *) {
            player?.defaultRate = speed
        }
        if let player, player.timeControlStatus != .paused {
            player.rate = speed
        }
        rebuildSpeedMenu()
    }

    // MARK: - Performance overlay

    private func togglePerformanceOverlay() {
        Settings.shared.mpvPerformanceOverlayEnabled.toggle()
        syncPerformanceOverlay()
    }

    /// Panel visibility follows `mpvPerformanceOverlayEnabled`
    /// exactly (the same setting the MPV player toggles), whether
    /// or not the transport controls are currently shown.
    private func syncPerformanceOverlay() {
        let enabled = Settings.shared.mpvPerformanceOverlayEnabled
        let shouldShow = enabled && !performanceOverlaySuppressed
        if shouldShow == isPerformanceOverlayShown,
           performanceButton.isSelected == enabled {
            return
        }
        isPerformanceOverlayShown = shouldShow
        performanceButton.isSelected = enabled
        performanceButton.accessibilityValue = enabled ? "On" : "Off"
        updatePerformanceButtonAppearance(enabled: enabled)
        if shouldShow {
            performancePanel.isHidden = false
            refreshPerformanceOverlay()
            startPerformanceTimerIfNeeded()
            UIView.animate(withDuration: 0.2) {
                self.performancePanel.alpha = 1
            }
        } else {
            stopPerformanceTimer()
            UIView.animate(withDuration: 0.2) {
                self.performancePanel.alpha = 0
            } completion: { [weak self] _ in
                guard let self, !self.isPerformanceOverlayShown else { return }
                self.performancePanel.isHidden = true
            }
        }
    }

    private func updatePerformanceButtonAppearance(enabled: Bool) {
        var configuration = performanceButton.configuration ?? .plain()
        configuration.image = UIImage(systemName: "gauge.with.needle")
            ?? UIImage(systemName: "chart.xyaxis.line")
        // Bare icon on the glass rail; gold = on, dimmed = off.
        configuration.baseForegroundColor = enabled
            ? IOSAVPlayerControlStyle.gold
            : IOSAVPlayerControlStyle.cream.withAlphaComponent(0.55)
        configuration.background.strokeWidth = 0
        configuration.baseBackgroundColor = .clear
        performanceButton.configuration = configuration
    }

    private func startPerformanceTimerIfNeeded() {
        guard performanceTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshPerformanceOverlay()
        }
        performanceTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopPerformanceTimer() {
        performanceTimer?.invalidate()
        performanceTimer = nil
    }

    private func refreshPerformanceOverlay() {
        guard isPerformanceOverlayShown else {
            stopPerformanceTimer()
            return
        }
        loadPerformanceTrackInfoIfNeeded()
        performanceLabel.attributedText = performanceOverlayText()
    }

    /// Native size and Dolby Vision come from the video track;
    /// they are not in the access log. (No FPS or Stream rows in
    /// this overlay: removed at the user's request; AVPlayer's
    /// overlay never had a PiP row.)
    ///
    /// This must RETRY on every overlay refresh until real values
    /// land: at the first refresh an HLS item often has no tracks
    /// yet (or a track with no format descriptions), and the old
    /// load-once-per-item version then showed Dolby Vision as
    /// unknown for the whole stream.
    /// Good values are never overwritten by a later zero/empty read.
    private func loadPerformanceTrackInfoIfNeeded() {
        guard let item = player?.currentItem,
              !performanceTrackLoadInFlight else { return }
        if performanceTrackItem !== item {
            performanceTrackItem = item
            performanceNaturalSize = .zero
            performanceHasDolbyVision = nil
            performanceDolbyVisionProfile = nil
            performanceDolbyVisionCompatibilityID = nil
            performanceRangeText = nil
            performanceCodecName = nil
            performanceBitDepth = nil
        }
        // Synchronous scan first: once the item's tracks exist this
        // usually resolves Dolby Vision immediately, without
        // waiting for the async asset load below.
        scanPerformanceItemTracks(item)
        if performanceHasDolbyVision != nil,
           performanceNaturalSize.width > 0 {
            return
        }
        performanceTrackLoadInFlight = true
        Task { @MainActor [weak self, weak item] in
            guard let self, let item else { return }
            defer { self.performanceTrackLoadInFlight = false }
            // Prefer the item's enabled video track; fall back to
            // loading the asset's tracks (HLS variants may expose
            // the video track there before item.tracks is populated).
            var track = item.tracks.first(where: {
                $0.isEnabled && $0.assetTrack?.mediaType == .video
            })?.assetTrack ?? item.tracks.first(where: {
                $0.assetTrack?.mediaType == .video
            })?.assetTrack
            if track == nil {
                let assetTracks = try? await item.asset.load(.tracks)
                track = assetTracks?.first(where: { $0.mediaType == .video && $0.isEnabled })
                    ?? assetTracks?.first(where: { $0.mediaType == .video })
            }
            guard self.performanceTrackItem === item, let track else { return }
            let values = try? await track.load(
                .naturalSize,
                .preferredTransform,
                .formatDescriptions
            )
            guard self.performanceTrackItem === item else { return }
            if let (naturalSize, transform, formatDescriptions) = values {
                let transformed = naturalSize.applying(transform)
                let size = CGSize(
                    width: abs(transformed.width),
                    height: abs(transformed.height)
                )
                if size.width > 0, size.height > 0 {
                    self.performanceNaturalSize = size
                }
                if !formatDescriptions.isEmpty {
                    self.applyPerformanceVideoInfo(
                        Self.performanceVideoInfo(from: formatDescriptions)
                    )
                }
            }
            if !track.formatDescriptions.isEmpty {
                self.applyPerformanceVideoInfo(
                    Self.performanceVideoInfo(from: track.formatDescriptions)
                )
            }
            if self.isPerformanceOverlayShown {
                self.performanceLabel.attributedText = self.performanceOverlayText()
            }
        }
    }

    /// Fill any still-unknown overlay values from the item's
    /// current tracks (enabled video track first). Called on
    /// every refresh, so values appear as soon as AVFoundation
    /// exposes the track, and update on track/variant switches.
    private func scanPerformanceItemTracks(_ item: AVPlayerItem) {
        let videoTracks = item.tracks.compactMap { $0.assetTrack }
            .filter { $0.mediaType == .video }
        let ordered = videoTracks.filter(\.isEnabled) + videoTracks.filter { !$0.isEnabled }
        for track in ordered {
            if performanceNaturalSize.width <= 0 || performanceNaturalSize.height <= 0 {
                let transformed = track.naturalSize.applying(track.preferredTransform)
                let size = CGSize(
                    width: abs(transformed.width),
                    height: abs(transformed.height)
                )
                if size.width > 0, size.height > 0 {
                    performanceNaturalSize = size
                }
            }
            if !track.formatDescriptions.isEmpty {
                applyPerformanceVideoInfo(
                    Self.performanceVideoInfo(from: track.formatDescriptions)
                )
            }
            if performanceHasDolbyVision != nil,
               performanceNaturalSize.width > 0 {
                break
            }
        }
    }

    /// Real video facts from the track's format descriptions:
    /// Dolby Vision fourCCs (dvhe/dvh1/dvav/dva1) or a dvcC/dvvC
    /// configuration box (parsed for profile + compatibility ID,
    /// so "Profile 8.1" is only shown when really signalled),
    /// transfer function / primaries for HDR10 vs HLG vs SDR,
    /// codec fourCC and bits-per-component when exposed. Never
    /// from stream labels; plain HEVC is not Dolby Vision.
    private struct PerformanceVideoInfo {
        var hasDolbyVision = false
        var dolbyVisionProfile: Int?
        var dolbyVisionCompatibilityID: Int?
        var rangeText: String?
        var isBT2020 = false
        var codecName: String?
        var bitDepth: Int?
    }

    private func applyPerformanceVideoInfo(_ info: PerformanceVideoInfo?) {
        guard let info else { return }
        performanceHasDolbyVision = info.hasDolbyVision
        if info.hasDolbyVision {
            if let profile = info.dolbyVisionProfile {
                performanceDolbyVisionProfile = profile
            }
            if let compatibilityID = info.dolbyVisionCompatibilityID {
                performanceDolbyVisionCompatibilityID = compatibilityID
            }
        } else {
            performanceDolbyVisionProfile = nil
            performanceDolbyVisionCompatibilityID = nil
        }
        // Last-known-good retention: a transient read without
        // colour/codec metadata must not blank real values.
        if let rangeText = info.rangeText { performanceRangeText = rangeText }
        if let codecName = info.codecName { performanceCodecName = codecName }
        if let bitDepth = info.bitDepth { performanceBitDepth = bitDepth }
    }

    private static func performanceVideoInfo(from descriptions: [Any]) -> PerformanceVideoInfo? {
        guard !descriptions.isEmpty else { return nil }
        var info = PerformanceVideoInfo()
        for description in descriptions {
            // AVFoundation only puts CMFormatDescriptions in this
            // array; a conditional cast to a CoreFoundation type is
            // a compile error (always succeeds), so cast directly.
            let description = description as! CMFormatDescription
            let subtype = CMFormatDescriptionGetMediaSubType(description)
            let fourCC = String(bytes: [
                UInt8((subtype >> 24) & 0xff), UInt8((subtype >> 16) & 0xff),
                UInt8((subtype >> 8) & 0xff), UInt8(subtype & 0xff)
            ], encoding: .ascii)?.lowercased() ?? ""
            if ["dvhe", "dvh1", "dvav", "dva1"].contains(fourCC) {
                info.hasDolbyVision = true
            }
            if info.codecName == nil {
                switch fourCC {
                case "hevc", "hvc1", "hev1", "dvhe", "dvh1": info.codecName = "HEVC"
                case "avc1", "h264": info.codecName = "H.264"
                case "av01", "dvav", "dva1": info.codecName = "AV1"
                case "vp09": info.codecName = "VP9"
                default: break
                }
            }
            guard let extensions = CMFormatDescriptionGetExtensions(description) else { continue }
            collectPerformanceVideoInfo(from: extensions as NSDictionary, into: &info)
        }
        if info.rangeText == "HDR PQ", info.isBT2020 {
            info.rangeText = "HDR10"
        }
        return info
    }

    private static func collectPerformanceVideoInfo(
        from dictionary: NSDictionary,
        into info: inout PerformanceVideoInfo
    ) {
        for (key, value) in dictionary {
            let keyText = String(describing: key).lowercased()
            if keyText == "dvcc" || keyText == "dvvc" {
                info.hasDolbyVision = true
                if let data = value as? Data, data.count >= 5 {
                    // dvcC/dvvC: version(2 bytes), then
                    // profile(7 bits)+level(6 bits)+flags, then
                    // bl_signal_compatibility_id in the high nibble.
                    let profile = Int(data[2] >> 1)
                    let compatibilityID = Int(data[4] >> 4)
                    if profile > 0 { info.dolbyVisionProfile = profile }
                    info.dolbyVisionCompatibilityID = compatibilityID
                }
            } else if keyText.contains("transferfunction") {
                let transfer = String(describing: value).lowercased()
                if transfer.contains("hlg") {
                    info.rangeText = "HDR HLG"
                } else if transfer.contains("2084") || transfer.contains("pq") {
                    // Refined to HDR10 below if primaries are BT.2020.
                    if info.rangeText == nil { info.rangeText = "HDR PQ" }
                } else if transfer.contains("709") || transfer.contains("srgb")
                    || transfer.contains("601") || transfer.contains("gamma") {
                    if info.rangeText == nil { info.rangeText = "SDR" }
                }
            } else if keyText.contains("colorprimaries") {
                let primaries = String(describing: value).lowercased()
                if primaries.contains("2020") {
                    info.isBT2020 = true
                    if info.rangeText == "HDR PQ" { info.rangeText = "HDR10" }
                }
            } else if keyText.contains("bitspercomponent") {
                if let number = value as? NSNumber,
                   [8, 10, 12, 16].contains(number.intValue) {
                    info.bitDepth = number.intValue
                }
            }
            if let nested = value as? NSDictionary {
                collectPerformanceVideoInfo(from: nested, into: &info)
            } else if let array = value as? NSArray {
                for element in array {
                    if let nested = element as? NSDictionary {
                        collectPerformanceVideoInfo(from: nested, into: &info)
                    }
                }
            }
        }
    }

    private func performanceOverlayText() -> NSAttributedString {
        let item = player?.currentItem

        let presentation = item?.presentationSize ?? .zero
        let size = presentation.width > 0 && presentation.height > 0
            ? presentation
            : performanceNaturalSize
        let resolutionText = size.width > 0 && size.height > 0
            ? "\(Int(size.width.rounded()))\u{00D7}\(Int(size.height.rounded()))"
            : "\u{2014}"

        let cpuText = processCPUUsagePercent().map { String(format: "%.0f%%", $0) } ?? "n/a"
        let ramText = processMemoryFootprintBytes().map {
            String(format: "%.0f MB", Double($0) / 1_048_576.0)
        } ?? "n/a"
        let thermalText: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermalText = "Nominal"
        case .fair: thermalText = "Fair"
        case .serious: thermalText = "Serious"
        case .critical: thermalText = "Critical"
        @unknown default: thermalText = "Unknown"
        }
        let dolbyText: String
        switch performanceHasDolbyVision {
        case .some(true):
            let detectedLabel: String
            if let profileLabel = MPVDolbyVisionDetectionPolicy.profileLabel(
                profile: performanceDolbyVisionProfile,
                compatibilityID: performanceDolbyVisionCompatibilityID
            ) {
                detectedLabel = "Detected (\(profileLabel))"
            } else {
                detectedLabel = "Detected"
            }
            // AVPlayer really renders Profile 5/8 Dolby Vision;
            // a Profile 7 enhancement layer is ignored, leaving
            // the HDR10 base layer, so only that case is qualified.
            if let suffix = DolbyVisionOverlayWording.renderingSuffix(
                engine: .avPlayer,
                profile: performanceDolbyVisionProfile
            ) {
                dolbyText = detectedLabel + " \u{00B7} " + suffix
            } else {
                dolbyText = detectedLabel
            }
        case .some(false): dolbyText = "Not detected"
        case .none: dolbyText = "Stream inspection unavailable"
        }
        // Resolution lives only in the Resolution row; Video carries
        // range, codec and real bit depth when known. When Dolby
        // Vision is signalled the range names it first — e.g.
        // "Dolby Vision Profile 8.1 (HDR10 base)" — instead of
        // reading plain "HDR10" from the base layer's PQ/BT.2020
        // signalling next to a Detected DV row. Plain
        // HDR10/HLG/SDR only when no DV is present.
        var videoParts: [String] = []
        if let rangeText = DolbyVisionOverlayWording.videoRangeText(
            dolbyVisionDetected: performanceHasDolbyVision == true,
            profile: performanceDolbyVisionProfile,
            compatibilityID: performanceDolbyVisionCompatibilityID,
            baseRangeText: performanceRangeText
        ) {
            videoParts.append(rangeText)
        }
        if let performanceCodecName { videoParts.append(performanceCodecName) }
        if let performanceBitDepth { videoParts.append("\(performanceBitDepth)-bit") }
        let videoText = videoParts.isEmpty ? "\u{2014}" : videoParts.joined(separator: "  ")

        var rows: [(String, String)] = [
            ("Resolution", resolutionText),
            ("CPU", cpuText),
            ("RAM", ramText),
            ("Thermal", thermalText)
        ]
        // AVPlayer has no shader upscaling; system scaling only.
        // Say so instead of implying 4K upscaling is active.
        rows.append(("Upscale", "System scaling (AVPlayer)"))
        rows.append(("Video", videoText))
        rows.append(("Dolby Vision", dolbyText))

        let text = NSMutableAttributedString()
        text.append(NSAttributedString(
            string: "Performance\n",
            attributes: [
                .font: IOSAVPlayerControlStyle.serifFont(size: 13, bold: true),
                .foregroundColor: true
                    ? IOSAVPlayerControlStyle.gold
                    : UIColor.white
            ]
        ))
        for (index, row) in rows.enumerated() {
            if index > 0 {
                text.append(NSAttributedString(string: "\n"))
            }
            text.append(performanceOverlayRow(label: row.0, value: row.1))
        }
        performanceLabel.accessibilityLabel = "Playback performance"
        performanceLabel.accessibilityValue = rows
            .map { "\($0.0) \($0.1)" }
            .joined(separator: ", ")
        return text
    }

    private func processCPUUsagePercent() -> Double? {
#if canImport(Darwin)
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        let processTime = TimeInterval(usage.ru_utime.tv_sec)
            + TimeInterval(usage.ru_utime.tv_usec) / 1_000_000.0
            + TimeInterval(usage.ru_stime.tv_sec)
            + TimeInterval(usage.ru_stime.tv_usec) / 1_000_000.0
        let wallTime = CACurrentMediaTime()
        guard let previousProcessTime = lastCPUProcessTime,
              let previousWallTime = lastCPUWallTime else {
            lastCPUProcessTime = processTime
            lastCPUWallTime = wallTime
            lastCPUUsagePercent = 0
            return 0
        }
        let wallDelta = wallTime - previousWallTime
        let processDelta = processTime - previousProcessTime
        lastCPUProcessTime = processTime
        lastCPUWallTime = wallTime
        guard wallDelta > 0.05, processDelta >= 0 else {
            return lastCPUUsagePercent
        }
        let percent = min(max((processDelta / wallDelta) * 100.0, 0), 999)
        lastCPUUsagePercent = percent
        return percent
#else
        return nil
#endif
    }

    private func processMemoryFootprintBytes() -> UInt64? {
#if canImport(Darwin)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return UInt64(info.phys_footprint)
#else
        return nil
#endif
    }

    private func performanceOverlayRow(label: String, value: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: 96)]
        paragraph.lineSpacing = 3
        let row = NSMutableAttributedString(
            string: label + "\t",
            attributes: [
                .font: IOSAVPlayerControlStyle.serifFont(size: 12),
                .foregroundColor: true
                    ? IOSAVPlayerControlStyle.gold.withAlphaComponent(0.9)
                    : UIColor.white.withAlphaComponent(0.65),
                .paragraphStyle: paragraph
            ]
        )
        row.append(NSAttributedString(
            string: value,
            attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: IOSAVPlayerControlStyle.labelColor,
                .paragraphStyle: paragraph
            ]
        ))
        return row
    }

    private func rebuildSubtitleMenu() {
        let selectedEmbedded = selectedEmbeddedSubtitleOption()
        let forcedSubtitles = embeddedSubtitleGroup?.allowsEmptySelection == false
        var children: [UIMenuElement] = []

        let off = UIAction(
            title: forcedSubtitles ? "Off (Required by Stream)" : "Off",
            image: UIImage(systemName: "captions.bubble"),
            attributes: forcedSubtitles ? .disabled : [],
            state: selectedIndex == nil && selectedEmbedded == nil ? .on : .off
        ) { [weak self] _ in
            self?.disableFromMenu()
        }
        children.append(off)

        if let group = embeddedSubtitleGroup, !group.options.isEmpty {
            let embedded = group.options.map { option in
                UIAction(
                    title: option.displayName,
                    image: UIImage(systemName: "text.bubble"),
                    state: selectedEmbedded == option ? .on : .off
                ) { [weak self, weak option] _ in
                    guard let self, let option else { return }
                    self.selectEmbeddedSubtitle(option, in: group)
                }
            }
            children.append(UIMenu(
                title: "In Stream",
                image: UIImage(systemName: "play.rectangle"),
                options: .displayInline,
                children: embedded
            ))
        }

        if !candidates.isEmpty {
            let external = candidates.enumerated().map { index, candidate in
                UIAction(
                    title: candidate.title,
                    image: UIImage(systemName: "captions.bubble"),
                    attributes: forcedSubtitles ? .disabled : [],
                    state: selectedIndex == index ? .on : .off
                ) { [weak self] _ in
                    self?.loadCandidate(at: index, notify: true)
                }
            }
            children.append(UIMenu(
                title: forcedSubtitles ? "External (Unavailable with Required Captions)" : "External",
                image: UIImage(systemName: "link"),
                options: .displayInline,
                children: external
            ))
        }

        if embeddedSubtitleGroup?.options.isEmpty != false, candidates.isEmpty {
            let title = isLoadingMediaOptions ? "Loading subtitle tracks…" : "No subtitles available"
            children.append(UIAction(title: title, attributes: .disabled) { _ in })
        }
        subtitleButton.menu = UIMenu(
            title: "Subtitles",
            image: UIImage(systemName: "captions.bubble"),
            children: children
        )
    }

    private func rebuildAudioMenu() {
        guard let group = audioGroup, !group.options.isEmpty else {
            let title = isLoadingMediaOptions ? "Loading audio tracks…" : "No alternate audio tracks available"
            audioButton.menu = UIMenu(
                title: "Audio",
                image: UIImage(systemName: "speaker.wave.2"),
                children: [UIAction(title: title, attributes: .disabled) { _ in }]
            )
            return
        }

        let selected = player?.currentItem?
            .currentMediaSelection.selectedMediaOption(in: group)
        let tracks = group.options.enumerated().map { index, option in
            UIAction(
                title: audioTitle(option, index: index),
                image: UIImage(systemName: "waveform"),
                state: selected == option ? .on : .off
            ) { [weak self, weak option] _ in
                guard let self, let option else { return }
                self.selectAudio(option, in: group)
            }
        }
        audioButton.menu = UIMenu(
            title: "Audio",
            image: UIImage(systemName: "speaker.wave.2"),
            children: tracks
        )
    }

    private func audioTitle(_ option: AVMediaSelectionOption, index: Int) -> String {
        let subtype = AVPlayerMediaSelectionAdapter.mediaSubtype(of: option)
        // `mlpa` is TrueHD's MP4 sample-entry fourCC; label it
        // TrueHD, not "MLPA". AVFoundation exposes no TrueHD
        // Atmos profile here, so Atmos is never claimed for it.
        let codec = TrueHDAudioPolicy.isTrueHDCodec(subtype) ? "truehd" : subtype
        return TrueHDAudioPolicy.trackLabel(
            existingLabel: PlaybackAudioTrackLabel.title(
                id: index + 1,
                title: option.displayName,
                language: option.extendedLanguageTag ?? option.locale?.identifier ?? "",
                codec: codec,
                codecProfile: AVPlayerMediaSelectionAdapter.isDolbyAtmos(option)
                    ? "Dolby Atmos" : ""
            ),
            codec: codec,
            codecProfile: ""
        )
    }

    private func updateButtonAppearance() {
        var subtitleConfiguration = subtitleButton.configuration ?? .plain()
        let subtitlesSelected = selectedIndex != nil || selectedEmbeddedSubtitleOption() != nil
        subtitleConfiguration.image = UIImage(
            systemName: subtitlesSelected ? "captions.bubble.fill" : "captions.bubble"
        )
        subtitleConfiguration.baseForegroundColor = true
            ? (subtitlesSelected ? IOSAVPlayerControlStyle.cream : IOSAVPlayerControlStyle.gold)
            : (subtitlesSelected ? .systemBlue : .white)
        subtitleButton.configuration = subtitleConfiguration
        subtitleButton.accessibilityValue = subtitlesSelected ? "On" : "Off"

        var audioConfiguration = audioButton.configuration ?? .plain()
        audioConfiguration.image = UIImage(systemName: "speaker.wave.2")
        audioConfiguration.baseForegroundColor = IOSAVPlayerControlStyle.iconColor
        audioButton.configuration = audioConfiguration
        if let group = audioGroup,
           let selected = player?.currentItem?
            .currentMediaSelection.selectedMediaOption(in: group) {
            audioButton.accessibilityValue = audioTitle(selected, index: group.options.firstIndex(of: selected) ?? 0)
        } else {
            audioButton.accessibilityValue = "Default"
        }
    }

    private func selectedEmbeddedSubtitleOption() -> AVMediaSelectionOption? {
        guard selectedIndex == nil,
              let group = embeddedSubtitleGroup else { return nil }
        return player?.currentItem?
            .currentMediaSelection.selectedMediaOption(in: group)
    }

    private func selectEmbeddedSubtitle(_ option: AVMediaSelectionOption, in group: AVMediaSelectionGroup) {
        guard let item = player?.currentItem,
              embeddedSubtitleGroup === group,
              group.options.contains(option) else { return }
        clearExternalSelection()
        item.select(option, in: group)
        onEmbeddedSubtitleSelectionChanged?(option.extendedLanguageTag)
        rebuildMenus()
    }

    private func selectAudio(_ option: AVMediaSelectionOption, in group: AVMediaSelectionGroup) {
        guard let item = player?.currentItem,
              audioGroup === group,
              group.options.contains(option) else { return }
        if TrueHDAudioPolicy.isTrueHDCodec(
            AVPlayerMediaSelectionAdapter.mediaSubtype(of: option)
        ) {
            // AVPlayer cannot decode TrueHD; selecting it here
            // would go silent. Hand off to MPV, which decodes it.
            onAudioSelectionChanged?(option.extendedLanguageTag)
            onTrueHDAudioSelected?()
            return
        }
        item.select(option, in: group)
        onAudioSelectionChanged?(option.extendedLanguageTag)
        rebuildMenus()
    }

    private func disableFromMenu() {
        guard embeddedSubtitleGroup?.allowsEmptySelection != false else { return }
        clearExternalSelection()
        onSelectionChanged?(false, false)
        rebuildMenus()
    }

    private func failSelectedCandidate() {
        clearExternalSelection()
        onSelectionChanged?(false, true)
        rebuildMenus()
    }

    private func loadCandidate(at index: Int, notify: Bool) {
        guard candidates.indices.contains(index) else { return }
        guard PlaybackAttachedSubtitleAdmission.allows(
            sourceKind: subtitleSourceKind,
            sourceID: subtitleSourceID
        ) else {
            failSelectedCandidate()
            return
        }
        cancelLoads()
        cues = []
        label.isHidden = true
        selectedIndex = index
        rebuildMenus()
        if notify { onSelectionChanged?(true, false) }

        let candidate = candidates[index]
        if candidate.url.isFileURL {
            let generation = localLoadGeneration
            localLoadTask = Task { [weak self, url = candidate.url] in
                let data = await Task.detached(priority: .utility) { () -> Data? in
                    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
                          let fileSize = values.fileSize,
                          fileSize >= 0,
                          fileSize <= 4 * 1_024 * 1_024 else { return nil }
                    return try? Data(contentsOf: url, options: .mappedIfSafe)
                }.value
                guard let self,
                      !Task.isCancelled,
                      self.localLoadGeneration == generation,
                      self.selectedIndex == index else { return }
                self.localLoadTask = nil
                if let data {
                    self.accept(data: data)
                } else {
                    self.failSelectedCandidate()
                }
            }
            return
        }

        let download = TVBoundedSubtitleDownload(url: candidate.url, headers: candidate.headers)
        self.download = download
        download.start { [weak self, weak download] result in
            guard let self,
                  self.download === download,
                  self.selectedIndex == index else { return }
            self.download = nil
            switch result {
            case .success(let data):
                self.accept(data: data)
            case .failure:
                self.failSelectedCandidate()
            }
        }
    }

    private func accept(data: Data) {
        let parsed = TVExternalSubtitleParser.parse(data)
        guard !parsed.isEmpty else {
            failSelectedCandidate()
            return
        }
        cues = parsed
    }

    private func cancelLoads() {
        download?.cancel()
        download = nil
        localLoadTask?.cancel()
        localLoadTask = nil
        localLoadGeneration = UUID()
    }

    private func clearExternalSelection() {
        cancelLoads()
        selectedIndex = nil
        cues = []
        label.isHidden = true
    }

    private static func makeCandidates(
        subtitleURLs: [String],
        subtitleNames: [String]?,
        subtitleHeadersByURL: [String: [String: String]]?
    ) -> [Candidate] {
        var seen = Set<String>()
        var result: [Candidate] = []
        for (index, rawValue) in subtitleURLs.enumerated() where result.count < 100 {
            guard let url = URL(string: rawValue),
                  url.isFileURL || ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  seen.insert(url.absoluteString).inserted else { continue }
            let suppliedName = subtitleNames.flatMap { names in
                names.indices.contains(index) ? names[index].trimmingCharacters(in: .whitespacesAndNewlines) : nil
            }
            let title = suppliedName.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
                ?? "Subtitle \(result.count + 1)"
            let headers = subtitleHeadersByURL?[rawValue]
                ?? subtitleHeadersByURL?[url.absoluteString]
                ?? [:]
            result.append(Candidate(
                url: url,
                title: title,
                languageTag: inferredLanguageTag(from: title),
                headers: AVPlayerResourceLoader.sanitizedHTTPHeaders(headers)
            ))
        }
        return result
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
              let color = try? NSKeyedUnarchiver.unarchivedObject(ofClass: UIColor.self, from: data) else {
            return fallback
        }
        return color
    }

    private static var subtitleBottomConstant: CGFloat {
        PlayerSubtitleAppearance().overlayBottomConstant
    }
}
#endif

extension UIViewController {
    func topmostViewController() -> UIViewController {
        if let presented = self.presentedViewController {
            return presented.topmostViewController()
        }

        if let navigation = self as? UINavigationController {
            return navigation.visibleViewController?.topmostViewController() ?? navigation
        }

        if let tabBar = self as? UITabBarController {
            return tabBar.selectedViewController?.topmostViewController() ?? tabBar
        }

        if let splitView = self as? UISplitViewController {
            return splitView.viewControllers.last?.topmostViewController() ?? splitView
        }

        return self
    }
}

@MainActor
extension UIApplication {

    func lunaTopmostViewController(forSceneSessionIdentifier identifier: String?) -> UIViewController? {
        let foregroundScenes = connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let scene: UIWindowScene?
        if let identifier {
            scene = foregroundScenes.first {
                $0.session.persistentIdentifier == identifier
            }
        } else {
            scene = foregroundScenes.count == 1 ? foregroundScenes.first : nil
        }
        guard let scene else { return nil }
        let window = scene.windows.first(where: {
            $0.isKeyWindow && $0.rootViewController != nil
        }) ?? scene.windows.first(where: {
            !$0.isHidden
                && $0.alpha > 0
                && $0.windowLevel == .normal
                && $0.rootViewController != nil
        })
        return window?.rootViewController?.topmostViewController()
    }

    func lunaTopmostViewController() -> UIViewController? {
        let windowScenes = connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = windowScenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        let fallbackWindow = windowScenes
            .first(where: { $0.activationState == .foregroundActive })?
            .windows
            .first
            ?? windowScenes.first?.windows.first
        return (keyWindow ?? fallbackWindow)?.rootViewController?.topmostViewController()
    }
}
