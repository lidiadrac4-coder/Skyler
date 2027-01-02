import UIKit
import Libmpv
import AVFoundation
import CoreMedia
import CoreVideo
import Metal
#if LUNA_MPVKIT_MOLTENVK_INLINE_RENDERER && LUNA_MPVKIT_SAMPLE_BUFFER_PIP_BRIDGE
import MPVKitSampleBufferGPL
#endif

private func lunaPlaylistEntryID(from node: mpv_node) -> Int64? {
    guard node.format == MPV_FORMAT_NODE_MAP, let map = node.u.list,
          map.pointee.num > 0 else { return nil }
    for index in 0..<Int(map.pointee.num) {
        guard let key = map.pointee.keys[index],
              String(cString: key) == "playlist_entry_id" else { continue }
        let value = map.pointee.values[index]
        return value.format == MPV_FORMAT_INT64 ? value.u.int64 : nil
    }
    return nil
}

private func subtitlePerformanceModeActive(isMetalRenderer: Bool) -> Bool {
    guard isMetalRenderer, ExperimentalFeatureState.canUseExperimentalMPVPlayback else { return false }
    return ProfileSettingsStore.active.bool(forKey: ExperimentalFeatureState.mpvIgnoreSpecialSubtitleStylesKey)
}

private func experimentalSubtitleASSOverrideValue(isMetalRenderer: Bool, style: SubtitleStyle? = nil) -> String {
    if let style, PlayerSubtitleAppearance.overridesASSStyles(
        foregroundColor: style.foregroundColor,
        strokeColor: style.strokeColor,
        strokeWidth: style.strokeWidth,
        fontSize: style.fontSize,
        verticalOffset: style.verticalOffset,
        captionBackground: style.closedCaptionBackground
    ) {
        return "force"
    }
    guard isMetalRenderer,
          ExperimentalFeatureState.canUseExperimentalMPVPlayback else {
        return "yes"
    }

    return subtitlePerformanceModeActive(isMetalRenderer: isMetalRenderer) ? "force" : "no"
}

/// MPV options with TrueHD removed from `audio-spdif`
/// passthrough. An iOS app cannot bitstream TrueHD to a
/// receiver, and FFmpeg decodes TrueHD Atmos as its channel bed
/// without object rendering, so TrueHD must always be decoded to
/// PCM by FFmpeg's truehd/mlp decoder and output through the
/// normal multichannel/downmix path. The existing
/// `mpvTrueHDAtmosEnabled` setting can put `truehd` into the
/// passthrough list; that would hand an undecodable-by-the-AO
/// bitstream to avfoundation/audiounit instead of decoding it.
/// E-AC-3 (Atmos JOC) passthrough is preserved.
private func lunaMPVOptionsDecodingTrueHD(
    _ options: [String: String]
) -> [String: String] {
    var options = options
    if let passthrough = options["audio-spdif"] {
        options["audio-spdif"] =
            TrueHDAudioPolicy.passthroughCodecsWithoutTrueHD(passthrough)
    }
    return options
}

private func lunaApplyPreferredOutputChannels(log: (String) -> Void) {
    let session = AVAudioSession.sharedInstance()
    guard session.category == .playback else { return }
    if #available(iOS 15.0, *), session.supportsMultichannelContent != Settings.shared.mpvSurroundSoundEnabled {
        do {
            try session.setSupportsMultichannelContent(Settings.shared.mpvSurroundSoundEnabled)
        } catch {
            log("audio: multichannel content configuration failed: \(error)")
        }
    }
#if os(iOS)
    if #available(iOS 18.0, *) {
        log("audio: Apple renderingMode=\(String(describing: session.renderingMode)) supportedOutputLayouts=\(session.supportedOutputChannelLayouts.count)")
    }
#endif
    let maxChannels = session.maximumOutputNumberOfChannels
    guard let desired = PlaybackAudioOutputPolicy.preferredChannelCount(
        maximum: maxChannels, surroundEnabled: Settings.shared.mpvSurroundSoundEnabled
    ), desired != session.preferredOutputNumberOfChannels else { return }
    do {
        try session.setPreferredOutputNumberOfChannels(desired)
        let route = session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
        log("audio: preferred output channels=\(desired) (max=\(maxChannels) surround=\(Settings.shared.mpvSurroundSoundEnabled) route=\(route.isEmpty ? "none" : route))")
    } catch {
        log("audio: failed to set preferred output channels desired=\(desired) max=\(maxChannels): \(error)")
    }
}

private final class LunaAudioRouteWatcher {
    static let shared = LunaAudioRouteWatcher()
    private var token: NSObjectProtocol?
#if os(iOS)
    private var renderingModeToken: NSObjectProtocol?
#endif

    func ensureInstalled() {
        let session = AVAudioSession.sharedInstance()
        if token == nil {
            token = NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: session,
                queue: .main
            ) { _ in
                lunaApplyPreferredOutputChannels(log: { Logger.shared.log("[MPVAudio] \($0)", type: "MPV") })
            }
        }
#if os(iOS)
        if #available(iOS 18.0, *), renderingModeToken == nil {
            renderingModeToken = NotificationCenter.default.addObserver(
                forName: AVAudioSession.renderingModeChangeNotification,
                object: session,
                queue: .main
            ) { _ in
                lunaApplyPreferredOutputChannels(log: { Logger.shared.log("[MPVAudio] \($0)", type: "MPV") })
            }
        }
#endif
    }
}

enum PlayerRendererPictureInPictureError: Error {
    case preparationTimedOut
}

struct PlayerSubtitleTrackDiagnostic {
    let id: Int
    let displayName: String
    let sourceTitle: String?
    let language: String?
    let codec: String
    let external: Bool
    let defaultTrack: Bool?
    let forced: Bool?
    let selected: Bool

    var logDescription: String {
        "id=\(id) display=\(Self.field(displayName)) sourceTitle=\(Self.field(sourceTitle))"
            + " language=\(Self.field(language)) codec=\(Self.field(codec)) external=\(external)"
            + " default=\(defaultTrack.map(String.init) ?? "unavailable")"
            + " forced=\(forced.map(String.init) ?? "unavailable") selected=\(selected)"
    }

    static func field(_ value: String?) -> String {
        guard let value else { return "unavailable" }
        guard !value.isEmpty else { return "<empty>" }
        let redacted = Logger.redactedSensitiveMessage(value, maximumLength: 160)
        let cleaned = redacted.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) ? " " : String($0)
        }.joined()
        return "\"\(cleaned.replacingOccurrences(of: "\"", with: "'"))\""
    }
}

@MainActor
protocol PlayerRenderer: AnyObject {
    var isPausedState: Bool { get }
    var supportsBitmapSubtitleTracks: Bool { get }
    var prefersPictureInPictureLayerActivationBeforeStart: Bool { get }

    func getRenderingView() -> UIView
    func renderingLayoutDidChange(containerSize: CGSize)
    func start() throws
    func stop()
    func waitUntilStopped() async
    func load(url: URL, with preset: PlayerPreset, headers: [String: String]?)
    func reloadCurrentItem()
    func applyPreset(_ preset: PlayerPreset)
    func prepareInitialSeek(to seconds: Double?)
    func performanceOverlaySnapshot() -> String
    func beginForegroundUIStallRecovery(reason: String)

    func play()
    func pausePlayback()
    func togglePause()
    func seek(to seconds: Double)
    func seek(by seconds: Double)
    func setSpeed(_ speed: Double)
    func getSpeed() -> Double

    func getAudioTracksDetailed() -> [(Int, String, String)]
    func getAudioTracks() -> [(Int, String)]
    func getCurrentAudioTrackId() -> Int
    func setAudioTrack(id: Int)

    func getSubtitleTracks() -> [(Int, String)]
    func getSubtitleTracksDetailed() -> [(Int, String, String, Bool)]
    func getSubtitleTrackDiagnostics() -> [PlayerSubtitleTrackDiagnostic]
    func getCurrentSubtitleTrackId() -> Int
    func setSubtitleTrack(id: Int)
    func disableSubtitles()
    func refreshSubtitleOverlay()
    func loadExternalSubtitles(urls: [String], names: [String]?, enforce: Bool)
    func loadExternalSubtitles(urls: [String], names: [String]?, enforce: Bool, headersByURL: [String: [String: String]])
    func prefetchExternalSubtitles(urls: [String], headersByURL: [String: [String: String]], allowsCellularAccess: Bool)
    func isExternalSubtitleSelected(url: String) -> Bool?
    func applySubtitleStyle(_ style: SubtitleStyle)

    func applyAudioFilterChain(_ chain: String)

    func canStartSampleBufferPictureInPicture() -> Bool
    func preparePictureInPicture() async throws
    func prepareForPictureInPictureStart()
    func finishPictureInPicture()
    func finishPictureInPictureAndWait(restoringInlinePlayback: Bool) async -> Bool
    func primePictureInPictureFrames(reason: String)
    func setPictureInPictureSourcePreparedForAutomaticStart(_ prepared: Bool)
    @discardableResult
    func activatePictureInPictureLayer() -> Bool
    func isPictureInPicturePrimed() -> Bool
    func updatePictureInPictureRenderSize(_ size: CGSize)
    func waitForPictureInPictureTimelineUpdate() async
    func setPictureInPictureStopRequestHandler(_ handler: ((String) -> Void)?)
    func prioritizeAppExitPictureInPictureOverDecoderRecovery()
    func noteApplicationDidEnterBackground()
    func noteApplicationDidBecomeActive()
    func resumeForegroundRendering(reason: String)
    func recoverForegroundRendering(reason: String, completion: @escaping (Bool) -> Void)
    func pictureInPictureDebugSnapshot() -> String
}

extension PlayerRenderer {

    func getSubtitleTrackDiagnostics() -> [PlayerSubtitleTrackDiagnostic] {
        let selected = getCurrentSubtitleTrackId()
        return getSubtitleTracksDetailed().map {
            PlayerSubtitleTrackDiagnostic(
                id: $0.0, displayName: $0.1, sourceTitle: nil, language: nil,
                codec: $0.2, external: $0.3, defaultTrack: nil, forced: nil,
                selected: $0.0 == selected
            )
        }
    }

    func loadExternalSubtitles(urls: [String], names: [String]?, enforce: Bool, headersByURL: [String: [String: String]]) {
        loadExternalSubtitles(urls: urls, names: names, enforce: enforce)
    }

    func prefetchExternalSubtitles(urls: [String], headersByURL: [String: [String: String]], allowsCellularAccess: Bool) {}

    func isExternalSubtitleSelected(url: String) -> Bool? { nil }

    func applyAudioFilterChain(_ chain: String) {}

    func prioritizeAppExitPictureInPictureOverDecoderRecovery() {}
    func noteApplicationDidEnterBackground() {}
    func noteApplicationDidBecomeActive() {}
    func recoverForegroundRendering(reason: String, completion: @escaping (Bool) -> Void) {
        resumeForegroundRendering(reason: reason)
        completion(true)
    }

    func preparePictureInPicture() async throws {
        prepareForPictureInPictureStart()
        primePictureInPictureFrames(reason: "async-prepare")
        if isPictureInPicturePrimed() { return }

        try await Task.sleep(nanoseconds: 100_000_000)
        primePictureInPictureFrames(reason: "async-prepare-retry")
        let deadline = CACurrentMediaTime() + 0.9
        while !isPictureInPicturePrimed(), CACurrentMediaTime() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard isPictureInPicturePrimed() else {
            throw PlayerRendererPictureInPictureError.preparationTimedOut
        }
    }

    func updatePictureInPictureRenderSize(_ size: CGSize) { _ = size }

    func setPictureInPictureSourcePreparedForAutomaticStart(_ prepared: Bool) {
        _ = prepared
    }

    func waitForPictureInPictureTimelineUpdate() async {
        await Task.yield()
    }

    func waitUntilStopped() async {
        await Task.yield()
    }

    func finishPictureInPictureAndWait(restoringInlinePlayback: Bool) async -> Bool {
        _ = restoringInlinePlayback
        finishPictureInPicture()
        return false
    }

    func setPictureInPictureStopRequestHandler(_ handler: ((String) -> Void)?) {
        _ = handler
    }
}

struct SubtitleStyle {
    let foregroundColor: UIColor
    let strokeColor: UIColor
    let strokeWidth: CGFloat
    let fontSize: CGFloat
    let verticalOffset: CGFloat
    let isVisible: Bool

    var closedCaptionBackground: Bool = false
    var delaySeconds: Double = 0

    static let `default` = SubtitleStyle(
        foregroundColor: .white,
        strokeColor: .black,
        strokeWidth: 1.0,
        fontSize: 38.0,
        verticalOffset: -6.0,
        isVisible: false,
        closedCaptionBackground: false
    )
}

extension SubtitleStyle: Equatable {
    static func == (lhs: SubtitleStyle, rhs: SubtitleStyle) -> Bool {
        lhs.foregroundColor.isEqual(rhs.foregroundColor) &&
        lhs.strokeColor.isEqual(rhs.strokeColor) &&
        lhs.strokeWidth == rhs.strokeWidth &&
        lhs.fontSize == rhs.fontSize &&
        lhs.verticalOffset == rhs.verticalOffset &&
        lhs.isVisible == rhs.isVisible &&
        lhs.closedCaptionBackground == rhs.closedCaptionBackground &&
        lhs.delaySeconds == rhs.delaySeconds
    }
}

private func mpvSubtitlePosition(for verticalOffset: CGFloat) -> String {
    String(format: "%.2f", PlayerSubtitleAppearance.mpvPosition(for: verticalOffset))
}

private func sampleBufferBumpedSubtitleFontSize(_ fontSize: CGFloat) -> CGFloat {

    let ladder: [CGFloat] = [20, 24, 30, 34, 38, 42, 46]
    let bump = 4
    let nearestIndex = ladder.indices.min(by: {
        abs(ladder[$0] - fontSize) < abs(ladder[$1] - fontSize)
    }) ?? 0
    let targetIndex = nearestIndex + bump
    if targetIndex < ladder.count {
        return ladder[targetIndex]
    }

    return ladder[ladder.count - 1] + CGFloat(targetIndex - (ladder.count - 1)) * 4
}

protocol MPVNativeRendererDelegate: AnyObject {
    func renderer(_ renderer: PlayerRenderer, didUpdatePosition position: Double, duration: Double)
    func renderer(_ renderer: PlayerRenderer, didChangePause isPaused: Bool)
    func renderer(_ renderer: PlayerRenderer, didChangeLoading isLoading: Bool)
    func renderer(_ renderer: PlayerRenderer, didBecomeReadyToSeek: Bool)
    func renderer(_ renderer: PlayerRenderer, didFailWithError message: String)
    func rendererDidChangeTracks(_ renderer: PlayerRenderer)
    func rendererDidReachEnd(_ renderer: PlayerRenderer)
    func renderer(_ renderer: PlayerRenderer, subtitleTrackDidChange trackId: Int)
}

extension MPVNativeRendererDelegate {
    func rendererDidReachEnd(_ renderer: PlayerRenderer) {}
}

#if os(iOS)
#if LUNA_ENABLE_OPENGL_RENDERER
import GLKit
import OpenGLES
import Darwin

private typealias MPVOpenGLGetProcAddress = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?

private let lunaMPVOpenGLESHandle = dlopen("/System/Library/Frameworks/OpenGLES.framework/OpenGLES", RTLD_LAZY)
private let lunaGLBGRA = GLenum(0x80E1)
/// Sized internal format for the mpv render FBO. Passing unsized
/// GL_RGBA made libmpv_render create its texture with
/// glTexStorage2D(GL_RGBA), which is INVALID_ENUM on GLES3
/// ("after creating texture: OpenGL error INVALID_ENUM" on every
/// playback, user 2026-12-31). GL_RGBA8 is the sized equivalent
/// of the RGBA8888 drawable.
private let lunaGLRGBA8 = Int32(0x8058)
/// GL_RGBA8 is invalid on the GLES2 fallback context; keep the
/// unsized format there.
private func lunaMPVFBOInternalFormat(for context: EAGLContext) -> Int32 {
    context.api == .openGLES3 ? lunaGLRGBA8 : Int32(GL_RGBA)
}
private let lunaMPVPiPOpenGLFlipY: Int32 = 0

private let lunaMPVGetOpenGLProcAddress: MPVOpenGLGetProcAddress = { _, name in
    guard let name else { return nil }
    return dlsym(lunaMPVOpenGLESHandle, name)
}

private struct LunaMPVOpenGLInitParams {
    var get_proc_address: MPVOpenGLGetProcAddress?
    var get_proc_address_ctx: UnsafeMutableRawPointer?
    // Third C field (extra_exts); omitting it made mpv read
    // uninitialized memory past the struct.
    var extra_exts: UnsafePointer<CChar>? = nil
}

private struct LunaMPVOpenGLFBO {
    var fbo: Int32
    var w: Int32
    var h: Int32
    var internal_format: Int32
}

private final class MPVOpenGLView: GLKView {
    weak var renderer: MPVNativeRenderer?
    private var lastLayoutBoundsSize: CGSize = .zero

    override func draw(_ rect: CGRect) {
        renderer?.drawOpenGLFrame()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Rotation empty-screen guard (2027-01-02): the drawable
        // must be rebuilt/re-presented at the final bounds even
        // if the container's layout pass is missed or coalesced
        // away. The renderer coalesces intermediate sizes.
        let size = bounds.size
        guard size.width > 0, size.height > 0, size != lastLayoutBoundsSize else { return }
        lastLayoutBoundsSize = size
        renderer?.openGLViewBoundsDidChange(size)
    }
}



private final class MPVForegroundDisplayLinkTarget: NSObject {
    weak var renderer: MPVNativeRenderer?

    init(renderer: MPVNativeRenderer) {
        self.renderer = renderer
    }

    @MainActor @objc func displayLinkDidFire(_ link: CADisplayLink) {
        guard let renderer else {
            link.invalidate()
            return
        }
        renderer.handleForegroundDisplayLink(link)
    }
}

private final class MPVPiPBridge {
    private let displayLayer: AVSampleBufferDisplayLayer
    private var pixelBufferPool: CVPixelBufferPool?
    private var pixelBufferPoolAuxAttributes: CFDictionary?
    private var formatDescription: CMVideoFormatDescription?
    private var textureCache: CVOpenGLESTextureCache?
    private var poolWidth = 0
    private var poolHeight = 0
    private var didFlushForFormatChange = false
    private let maxBufferedFrames = 4
    private var lastLoggedRenderSize: CGSize = .zero
    private var enqueuedFrameCount = 0
    private var renderAttemptCount = 0
    private var renderSuccessCount = 0
    private var renderFailureCount = 0
    private var renderSkipCount = 0
    private var allocationFailureCount = 0
    private var textureFailureCount = 0
    private var framebufferFailureCount = 0
    private var lastRenderResult: Int32 = 0
    private var lastRenderSourceSize: CGSize = .zero
    private var lastRenderTargetSize: CGSize = .zero
    private var lastRenderTimestamp: CFTimeInterval = 0
    private var lastEnqueueTimestamp: CFTimeInterval = 0
    private var performanceWindowStart: CFTimeInterval = CACurrentMediaTime()
    private var performanceWindowEnqueuedCount = 0
    private var lastEnqueueFramesPerSecond: Double = 0

    init(displayLayer: AVSampleBufferDisplayLayer) {
        self.displayLayer = displayLayer
    }

    func reset(removingDisplayedImage: Bool) {
        let resetOnMain = { [weak self] in
            guard let self else { return }
            self.pixelBufferPool = nil
            self.pixelBufferPoolAuxAttributes = nil
            self.formatDescription = nil
            self.poolWidth = 0
            self.poolHeight = 0
            self.didFlushForFormatChange = false
            self.lastLoggedRenderSize = .zero
            self.resetDiagnosticCounters()
            self.enqueuedFrameCount = 0
            if let textureCache = self.textureCache {
                CVOpenGLESTextureCacheFlush(textureCache, 0)
                self.textureCache = nil
            }
            self.displayLayer.controlTimebase = nil
            if #available(iOS 18.0, *) {
                self.displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: removingDisplayedImage, completionHandler: nil)
            } else if removingDisplayedImage {
                self.displayLayer.flushAndRemoveImage()
            } else {
                self.displayLayer.flush()
            }
        }
        if Thread.isMainThread {
            resetOnMain()
        } else {
            DispatchQueue.main.async(execute: resetOnMain)
        }
    }

    func resetDiagnosticsForNewAttempt() {
        if Thread.isMainThread {
            resetDiagnosticCounters()
            enqueuedFrameCount = 0
        } else {
            DispatchQueue.main.sync {
                resetDiagnosticCounters()
                enqueuedFrameCount = 0
            }
        }
    }

    private func resetDiagnosticCounters() {
        renderAttemptCount = 0
        renderSuccessCount = 0
        renderFailureCount = 0
        renderSkipCount = 0
        allocationFailureCount = 0
        textureFailureCount = 0
        framebufferFailureCount = 0
        lastRenderResult = 0
        lastRenderSourceSize = .zero
        lastRenderTargetSize = .zero
        lastRenderTimestamp = 0
        lastEnqueueTimestamp = 0
        performanceWindowStart = CACurrentMediaTime()
        performanceWindowEnqueuedCount = 0
        lastEnqueueFramesPerSecond = 0
    }

    func waitForPendingRenders() {
    }

    func clearPrimedFrameState() {
        if Thread.isMainThread {
            enqueuedFrameCount = 0
        } else {
            DispatchQueue.main.sync { enqueuedFrameCount = 0 }
        }
    }

    func hasEnqueuedFrame() -> Bool {
        if Thread.isMainThread {
            return enqueuedFrameCount > 0
        }
        var result = false
        DispatchQueue.main.sync {
            result = enqueuedFrameCount > 0
        }
        return result
    }

    func renderOpenGL(
        context: OpaquePointer,
        glContext: EAGLContext,
        videoSize: CGSize,
        playbackPosition: Double,
        render: @escaping (inout LunaMPVOpenGLFBO, inout Int32) -> Int32
    ) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.renderOpenGL(context: context, glContext: glContext, videoSize: videoSize, playbackPosition: playbackPosition, render: render)
            }
            return
        }

        guard let targetSize = targetRenderSize(for: videoSize) else {
            renderSkipCount += 1
            if renderSkipCount <= 3 || renderSkipCount % 30 == 0 {
                Logger.shared.log("[MPVPiPBridge] OpenGL render skipped invalid source size=\(String(format: "%.0fx%.0f", videoSize.width, videoSize.height)) skips=\(renderSkipCount)", type: "MPV")
            }
            return
        }
        let width = Int(targetSize.width)
        let height = Int(targetSize.height)
        guard width > 0, height > 0 else {
            renderSkipCount += 1
            if renderSkipCount <= 3 || renderSkipCount % 30 == 0 {
                Logger.shared.log("[MPVPiPBridge] OpenGL render skipped invalid target size=\(width)x\(height) skips=\(renderSkipCount)", type: "MPV")
            }
            return
        }
        renderAttemptCount += 1
        lastRenderSourceSize = videoSize
        lastRenderTargetSize = targetSize
        lastRenderTimestamp = CACurrentMediaTime()
        if lastLoggedRenderSize != targetSize {
            lastLoggedRenderSize = targetSize
            Logger.shared.log("[MPVPiPBridge] OpenGL render target size=\(width)x\(height) source=\(String(format: "%.0fx%.0f", videoSize.width, videoSize.height)) flipY=\(lunaMPVPiPOpenGLFlipY)", type: "MPV")
        } else if renderAttemptCount <= 3 || renderAttemptCount % 60 == 0 {
            Logger.shared.log("[MPVPiPBridge] OpenGL render attempt count=\(renderAttemptCount) target=\(width)x\(height) source=\(String(format: "%.0fx%.0f", videoSize.width, videoSize.height)) flipY=\(lunaMPVPiPOpenGLFlipY)", type: "MPV")
        }

        if poolWidth != width || poolHeight != height {
            recreatePixelBufferPool(width: width, height: height)
        }

        guard let cache = ensureTextureCache(glContext: glContext) else { return }

        var pixelBuffer: CVPixelBuffer?
        var status: CVReturn = kCVReturnError
        if let pool = pixelBufferPool {
            status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
                kCFAllocatorDefault,
                pool,
                pixelBufferPoolAuxAttributes,
                &pixelBuffer
            )
        }

        if status != kCVReturnSuccess || pixelBuffer == nil {
            let attrs: [CFString: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferCGImageCompatibilityKey: kCFBooleanTrue!,
                kCVPixelBufferCGBitmapContextCompatibilityKey: kCFBooleanTrue!,
                kCVPixelBufferMetalCompatibilityKey: kCFBooleanTrue!,
                kCVPixelBufferOpenGLESCompatibilityKey: kCFBooleanTrue!,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA
            ]
            status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBuffer)
        }

        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            allocationFailureCount += 1
            Logger.shared.log("[MPVPiPBridge] failed to allocate OpenGL pixel buffer status=\(status)", type: "MPV")
            return
        }

        var texture: CVOpenGLESTexture?
        let textureStatus = CVOpenGLESTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            buffer,
            nil,
            GLenum(GL_TEXTURE_2D),
            // CVOpenGLESTextureCache expects the unsized GL_RGBA
            // internal format for BGRA pixel buffers; pairing the
            // sized GL_RGBA8 with GL_BGRA is an invalid enum
            // combination on GLES3 and left a stale INVALID_ENUM
            // that libmpv_render then reported as "after creating
            // texture" (repeat, user 2026-12-31 and 2027-01-01).
            // The mpv FBO declaration below keeps GL_RGBA8.
            GLint(GL_RGBA),
            GLsizei(width),
            GLsizei(height),
            lunaGLBGRA,
            GLenum(GL_UNSIGNED_BYTE),
            0,
            &texture
        )

        guard textureStatus == kCVReturnSuccess, let texture else {
            textureFailureCount += 1
            Logger.shared.log("[MPVPiPBridge] failed to create OpenGL texture status=\(textureStatus)", type: "MPV")
            return
        }

        EAGLContext.setCurrent(glContext)
        let textureTarget = CVOpenGLESTextureGetTarget(texture)
        let textureName = CVOpenGLESTextureGetName(texture)
        glBindTexture(textureTarget, textureName)
        glTexParameteri(textureTarget, GLenum(GL_TEXTURE_MIN_FILTER), GLint(GL_LINEAR))
        glTexParameteri(textureTarget, GLenum(GL_TEXTURE_MAG_FILTER), GLint(GL_LINEAR))
        glTexParameteri(textureTarget, GLenum(GL_TEXTURE_WRAP_S), GLint(GL_CLAMP_TO_EDGE))
        glTexParameteri(textureTarget, GLenum(GL_TEXTURE_WRAP_T), GLint(GL_CLAMP_TO_EDGE))

        var previousFramebuffer: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &previousFramebuffer)
        var previousViewport = [GLint](repeating: 0, count: 4)
        previousViewport.withUnsafeMutableBufferPointer { pointer in
            if let baseAddress = pointer.baseAddress {
                glGetIntegerv(GLenum(GL_VIEWPORT), baseAddress)
            }
        }

        var framebuffer = GLuint(0)
        glGenFramebuffers(1, &framebuffer)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), textureTarget, textureName, 0)

        let framebufferStatus = glCheckFramebufferStatus(GLenum(GL_FRAMEBUFFER))
        guard framebufferStatus == GLenum(GL_FRAMEBUFFER_COMPLETE) else {
            framebufferFailureCount += 1
            Logger.shared.log("[MPVPiPBridge] OpenGL framebuffer incomplete status=\(framebufferStatus)", type: "MPV")
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(previousFramebuffer))
            glDeleteFramebuffers(1, &framebuffer)
            EAGLContext.setCurrent(nil)
            return
        }

        glViewport(0, 0, GLsizei(width), GLsizei(height))
        var fbo = LunaMPVOpenGLFBO(
            fbo: Int32(framebuffer),
            w: Int32(width),
            h: Int32(height),
            internal_format: lunaMPVFBOInternalFormat(for: glContext)
        )
        var flipY = lunaMPVPiPOpenGLFlipY
        let renderResult = render(&fbo, &flipY)
        glFlush()
        glViewport(previousViewport[0], previousViewport[1], GLsizei(previousViewport[2]), GLsizei(previousViewport[3]))
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(previousFramebuffer))
        glDeleteFramebuffers(1, &framebuffer)
        CVOpenGLESTextureCacheFlush(cache, 0)
        EAGLContext.setCurrent(nil)

        lastRenderResult = renderResult
        guard renderResult >= 0 else {
            renderFailureCount += 1
            Logger.shared.log("[MPVPiPBridge] OpenGL PiP render failed \(renderResult)", type: "MPV")
            return
        }
        renderSuccessCount += 1
        enqueue(buffer: buffer, playbackPosition: playbackPosition)
    }

    private func targetRenderSize(for videoSize: CGSize) -> CGSize? {
        guard videoSize.width > 0, videoSize.height > 0 else { return nil }
        return CGSize(width: max(1, floor(videoSize.width)), height: max(1, floor(videoSize.height)))
    }

    private func recreatePixelBufferPool(width: Int, height: Int) {
        pixelBufferPool = nil
        formatDescription = nil
        poolWidth = width
        poolHeight = height

        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: kCFBooleanTrue!,
            kCVPixelBufferCGImageCompatibilityKey: kCFBooleanTrue!,
            kCVPixelBufferCGBitmapContextCompatibilityKey: kCFBooleanTrue!,
            kCVPixelBufferOpenGLESCompatibilityKey: kCFBooleanTrue!
        ]
        let poolAttrs: [CFString: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey: maxBufferedFrames
        ]
        let auxAttrs: [CFString: Any] = [
            kCVPixelBufferPoolAllocationThresholdKey: maxBufferedFrames
        ]

        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, attrs as CFDictionary, &pool)
        if status == kCVReturnSuccess {
            pixelBufferPool = pool
            pixelBufferPoolAuxAttributes = auxAttrs as CFDictionary
        } else {
            Logger.shared.log("[MPVPiPBridge] failed to create pixel buffer pool status=\(status)", type: "MPV")
        }
    }

    private func enqueue(buffer: CVPixelBuffer, playbackPosition: Double) {
        let needsFlush = updateFormatDescriptionIfNeeded(for: buffer)
        guard let description = formatDescription else { return }

        let mediaSeconds = playbackPosition.isFinite ? max(0, playbackPosition) : 0
        let presentationTime = CMTime(seconds: mediaSeconds, preferredTimescale: 1000)
        let frameDuration = CMTime(seconds: 1.0 / 24.0, preferredTimescale: 1000)
        var timing = CMSampleTimingInfo(duration: frameDuration, presentationTimeStamp: presentationTime, decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        let result = CMSampleBufferCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: description,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )

        guard result == noErr, let sampleBuffer else {
            Logger.shared.log("[MPVPiPBridge] failed to create sample buffer result=\(result)", type: "MPV")
            return
        }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let attachment = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                attachment,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        let enqueueOnMain = { [weak self] in
            guard let self else { return }
            if needsFlush {
                if #available(iOS 18.0, *) {
                    self.displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
                } else {
                    self.displayLayer.flushAndRemoveImage()
                }
                self.didFlushForFormatChange = true
            } else if self.didFlushForFormatChange {
                if #available(iOS 18.0, *) {
                    self.displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
                } else {
                    self.displayLayer.flush()
                }
                self.didFlushForFormatChange = false
            }

            if self.displayLayer.controlTimebase == nil {
                var timebase: CMTimebase?
                if CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase) == noErr, let timebase {
                    CMTimebaseSetTime(timebase, time: presentationTime)
                    CMTimebaseSetRate(timebase, rate: 1.0)
                    self.displayLayer.controlTimebase = timebase
                }
            } else if let timebase = self.displayLayer.controlTimebase {
                CMTimebaseSetTime(timebase, time: presentationTime)
                CMTimebaseSetRate(timebase, rate: 1.0)
            }

            if #available(iOS 18.0, *) {
                self.displayLayer.sampleBufferRenderer.enqueue(sampleBuffer)
            } else {
                self.displayLayer.enqueue(sampleBuffer)
            }
            self.enqueuedFrameCount += 1
            self.lastEnqueueTimestamp = CACurrentMediaTime()
            let elapsed = max(0, self.lastEnqueueTimestamp - self.performanceWindowStart)
            if elapsed >= 1.0 {
                self.lastEnqueueFramesPerSecond = Double(self.enqueuedFrameCount - self.performanceWindowEnqueuedCount) / elapsed
                self.performanceWindowStart = self.lastEnqueueTimestamp
                self.performanceWindowEnqueuedCount = self.enqueuedFrameCount
            }
            if self.enqueuedFrameCount <= 5 || self.enqueuedFrameCount % 60 == 0 {
                Logger.shared.log("[MPVPiPBridge] enqueued sample frame count=\(self.enqueuedFrameCount) pts=\(String(format: "%.2f", mediaSeconds)) layerReady=\(self.displayLayer.isReadyForMoreMediaData) status=\(self.layerStatusName(self.displayLayer.status))", type: "MPV")
            }
        }
        if Thread.isMainThread {
            enqueueOnMain()
        } else {
            DispatchQueue.main.async(execute: enqueueOnMain)
        }
    }

    private func ensureTextureCache(glContext: EAGLContext) -> CVOpenGLESTextureCache? {
        if let textureCache {
            return textureCache
        }
        var cache: CVOpenGLESTextureCache?
        let status = CVOpenGLESTextureCacheCreate(kCFAllocatorDefault, nil, glContext, nil, &cache)
        if status == kCVReturnSuccess, let cache {
            textureCache = cache
            return cache
        }
        textureFailureCount += 1
        Logger.shared.log("[MPVPiPBridge] failed to create OpenGL texture cache status=\(status)", type: "MPV")
        return nil
    }

    private func updateFormatDescriptionIfNeeded(for buffer: CVPixelBuffer) -> Bool {
        var needsFlush = false
        let width = Int32(CVPixelBufferGetWidth(buffer))
        let height = Int32(CVPixelBufferGetHeight(buffer))
        let pixelFormat = CVPixelBufferGetPixelFormatType(buffer)

        if let description = formatDescription {
            let dimensions = CMVideoFormatDescriptionGetDimensions(description)
            let currentFormat = CMFormatDescriptionGetMediaSubType(description)
            if dimensions.width == width, dimensions.height == height, currentFormat == pixelFormat {
                return false
            }
        }

        var newDescription: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            formatDescriptionOut: &newDescription
        )
        if status == noErr, let newDescription {
            formatDescription = newDescription
            needsFlush = true
        } else {
            Logger.shared.log("[MPVPiPBridge] failed to create format description status=\(status)", type: "MPV")
        }
        return needsFlush
    }

    func debugSnapshot() -> String {
        let collectSnapshot = {
            let nsError = self.displayLayer.error.map { $0 as NSError }
            let errorText = nsError.map { "\($0.domain)#\($0.code)" } ?? "nil"
            return "attempts=\(self.renderAttemptCount) ok=\(self.renderSuccessCount) failures=\(self.renderFailureCount) skips=\(self.renderSkipCount) allocFailures=\(self.allocationFailureCount) textureFailures=\(self.textureFailureCount) framebufferFailures=\(self.framebufferFailureCount) lastResult=\(self.lastRenderResult) source=\(String(format: "%.0fx%.0f", self.lastRenderSourceSize.width, self.lastRenderSourceSize.height)) target=\(String(format: "%.0fx%.0f", self.lastRenderTargetSize.width, self.lastRenderTargetSize.height)) lastRender=\(String(format: "%.2f", self.lastRenderTimestamp)) lastEnqueue=\(String(format: "%.2f", self.lastEnqueueTimestamp)) pipEnqueued=\(self.enqueuedFrameCount) ready=\(self.displayLayer.isReadyForMoreMediaData) status=\(self.layerStatusName(self.displayLayer.status)) error=\(errorText) pipHidden=\(self.displayLayer.isHidden) pipOpacity=\(String(format: "%.2f", self.displayLayer.opacity)) frame=\(String(format: "%.0fx%.0f", self.displayLayer.bounds.width, self.displayLayer.bounds.height)) timebase=\(self.displayLayer.controlTimebase != nil)"
        }
        if Thread.isMainThread {
            return collectSnapshot()
        }
        var snapshot = ""
        DispatchQueue.main.sync {
            snapshot = collectSnapshot()
        }
        return snapshot
    }

    func performanceSnapshot() -> String {
        let collectSnapshot = {
            let nsError = self.displayLayer.error.map { $0 as NSError }
            let errorText = nsError.map { "\($0.domain)#\($0.code)" } ?? "nil"
            let now = CACurrentMediaTime()
            let enqueueAge = self.lastEnqueueTimestamp > 0 ? now - self.lastEnqueueTimestamp : 0
            let frameHealth: String
            if self.enqueuedFrameCount == 0 {
                frameHealth = "waiting"
            } else if enqueueAge > 1.0 {
                frameHealth = "stale"
            } else if enqueueAge > 0.25 {
                frameHealth = "late"
            } else {
                frameHealth = "ok"
            }
            let missedFrames = self.renderFailureCount + self.renderSkipCount
            return "pipFPS=\(String(format: "%.1f", self.lastEnqueueFramesPerSecond)) frameAge=\(String(format: "%.2fs", enqueueAge)) health=\(frameHealth)\nenq=\(self.enqueuedFrameCount) ok=\(self.renderSuccessCount) missed=\(missedFrames) fail=\(self.renderFailureCount) skip=\(self.renderSkipCount)\ntexFail=\(self.textureFailureCount) fboFail=\(self.framebufferFailureCount) target=\(String(format: "%.0fx%.0f", self.lastRenderTargetSize.width, self.lastRenderTargetSize.height))\nlayer=\(self.layerStatusName(self.displayLayer.status)) ready=\(self.displayLayer.isReadyForMoreMediaData) err=\(errorText)"
        }
        if Thread.isMainThread {
            return collectSnapshot()
        }
        var snapshot = ""
        DispatchQueue.main.sync {
            snapshot = collectSnapshot()
        }
        return snapshot
    }

    private func layerStatusName(_ status: AVQueuedSampleBufferRenderingStatus) -> String {
        switch status {
        case .unknown: return "unknown"
        case .rendering: return "rendering"
        case .failed: return "failed"
        @unknown default: return "unknown"
        }
    }
}

final class MPVNativeRenderer: PlayerRenderer {
    enum RendererError: Error {
        case mpvCreationFailed
        case mpvInitialization(Int32)
        case renderContextCreation(Int32)
        case glContextCreationFailed
    }

    private enum RenderMode {
        case openGL
        case pictureInPicture
    }

    private struct MPVTrackInfo {
        let id: Int
        let type: String
        let title: String
        let sourceTitle: String
        let lang: String
        let codec: String
        /// FFmpeg codec profile string from track-list, e.g.
        /// "Dolby Digital Plus + Dolby Atmos" for E-AC-3 JOC.
        let codecProfile: String
        /// MPV track-list `dolby-vision-profile`/`-level` (mpv
        /// >= 0.39, from the demuxed DV configuration record);
        /// 0 when the track carries no Dolby Vision config.
        let dolbyVisionProfile: Int
        let dolbyVisionLevel: Int
        let external: Bool
        let defaultTrack: Bool
        let forced: Bool
        let selected: Bool
    }

    private let displayLayer: AVSampleBufferDisplayLayer
    private let glContext: EAGLContext?
    private let glView: MPVOpenGLView
    private let pipBridge: MPVPiPBridge
    private let eventQueue = DispatchQueue(label: "mpv.native.events", qos: .utility)
    private let stateQueue = DispatchQueue(label: "mpv.native.state", attributes: .concurrent)
    private let eventQueueGroup = DispatchGroup()
    private var foregroundDisplayLink: CADisplayLink?
    private var foregroundDisplayLinkTarget: MPVForegroundDisplayLinkTarget?
    private var pipRenderTimer: DispatchSourceTimer?

    private var mpv: OpaquePointer?
    private var renderContext: OpaquePointer?
    private var currentMode: RenderMode = .openGL
    private var openGLAPIType = Array("opengl\0".utf8CString)
    private var selectedRenderBackend = "uninitialized"
    private var openGLRenderParams = [mpv_render_param](repeating: mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil), count: 4)
    private var blockForTargetTime: Int32 = 0

    private var currentPreset: PlayerPreset?
    private var currentURL: URL?
    private var currentHeaders: [String: String]?
    private var pendingInitialSeek: Double?
    private var videoSize: CGSize = .zero
    // Last real values read from MPV properties for the performance
    // overlay; transient zero/nil reads during a video reconfigure
    // must not blank Resolution/Dolby Vision back to unknown.
    private var lastKnownOverlaySize: CGSize = .zero
    private var lastKnownOverlayCodec: String?
    private var lastKnownOverlayHardwareDecoder: String?
    private var lastKnownOverlayRangeText: String?
    private var lastKnownOverlayIsHDR = false
    private var lastKnownOverlayDolbyVisionProfile: Int?
    private var lastKnownOverlayBitDepth: Int?
    private var cachedDuration: Double = 0
    private var cachedPosition: Double = 0
    private var isPaused = true
    private var isLoading = false
    private var isPausedForCache = false
    /// Anime/animation content follows the anime upscaling
    /// setting; everything else follows TV & Movies.
    var contentIsAnimation = false {
        didSet {
            guard contentIsAnimation != oldValue, isRunning else { return }
            applyLegacyUpscaling()
        }
    }
    private var lastLegacyUpscalingSignature = ""
    private var hasLoggedFirstFrame = false

    private var isRunning = false
    private var isStopping = false
    private var isReadyToSeek = false
    private var isRenderScheduled = false
    private var forcedOpenGLRenderCount = 0
    private var forcedPiPRenderCount = 0
    private var lastForegroundRenderTime: CFTimeInterval = 0
    private var lastPiPRenderTime: CFTimeInterval = 0
    private let foregroundFrameInterval: CFTimeInterval
    private let foregroundFramesPerSecond: Int
    private let pipFrameInterval: CFTimeInterval = 1.0 / 24.0
    private var lastAppliedSubtitleStyle: SubtitleStyle = .default
    private var lastSubtitleViewportSize: CGSize = .zero
    private var playbackEndGeneration: Int?
    private var expectedPlaybackPlaylistEntryID: Int64?
    private var activePlaybackPlaylistEntryID: Int64?
    private var loadGeneration = 0
    private var isAwaitingFileLoadedForCurrentLoad = true
    private var currentLoadStartedAt: Date?
    private var lastProgressLogBucket = -1
    private var lastDurationLogValue: Double = -1
    private var lastTrackSummary = ""
    private var lastPlaybackErrorMessage: String?
    private var lastSlowOpenGLRenderLogAt: CFTimeInterval = 0
    private var hardwareDecodeFailureWindowStart: Date?
    private var hardwareDecodeFailureCount = 0
    private var selectedVideoTrackID: Int?
    private var pipTransitionID = 0
    private var pipRenderRequestCount = 0

    private var pipFrameUpdateRenderCount = 0
    private var pipForcedRenderCount = 0
    private var pipHeartbeatTick = 0
    private var lastRenderingLayoutSize: CGSize = .zero
    private var pendingLayoutWorkItem: DispatchWorkItem?
    private var pendingLayoutSize: CGSize = .zero
    /// A frame still has to be presented into the current
    /// drawable (rotation, PiP restore, target-size change).
    /// A deleted/recreated GLKView drawable is black until a
    /// frame is rendered into it, and a paused player produces
    /// no new mpv frame update, so this must survive until a
    /// render at the final drawable size actually succeeds --
    /// it is never consumed by a zero/stale-size attempt.
    private var needsFrameAtFinalSize = true
    private var framePresentRetryCount = 0
    private var lastPresentedDrawableSize: CGSize = .zero
    /// Literal-4K offscreen target (see desiredOffscreenRenderSize).
    private var offscreenFramebuffer: GLuint = 0
    private var offscreenTexture: GLuint = 0
    private var offscreenSize: CGSize = .zero
    /// nil = direct-to-panel rendering; .zero = no target seen yet
    /// (desiredOffscreenRenderSize returns nil for the panel path).
    private var lastOffscreenTargetSize: CGSize? = .zero
    private var lastActualRenderSize: CGSize = .zero
    private var offscreenUnavailableSignature = ""
    private var thermalStepDownLogged = false
    private var thermalObserver: NSObjectProtocol?
    /// Black-frame safety net (user repeat 2027-01-02: sound
    /// perfect, picture black with upscalers on). Every layer
    /// reported success while presenting black, so error-code
    /// fallbacks could never fire. Per-stream ladder:
    /// 0 = full pipeline, 1 = no neural shader,
    /// 2 = no literal-4K offscreen (direct to panel),
    /// 3 = cheap bilinear scalers. Reset on every load; the
    /// user's upscaling settings are never modified.
    private var blackFrameStepDownLevel = 0
    private var blackFrameSampleCount = 0
    private var blackFrameFirstSampleAt: TimeInterval = 0
    private var blackFrameFirstSamplePosition: Double = 0
    private var lastBlackFrameSampleAt: TimeInterval = 0
    /// Set once a non-black frame is confirmed at the current
    /// level; sampling then stops for this stream/level.
    private var blackFrameConfirmedVisible = false
    private var lastAppliedNeuralUpscaler: MPVNeuralUpscaler = .off

    weak var delegate: MPVNativeRendererDelegate?

    var isPausedState: Bool {
        isPaused
    }

    var currentTime: Double {
        cachedPosition
    }

    var duration: Double {
        cachedDuration
    }

    var supportsBitmapSubtitleTracks: Bool {
        true
    }

    var prefersPictureInPictureLayerActivationBeforeStart: Bool {
        true
    }

    private func logMPV(_ message: String) {
        Logger.shared.log("[MPVNativeRenderer] \(message)", type: "MPV")
    }

    init(displayLayer: AVSampleBufferDisplayLayer) {
        let context = EAGLContext(api: .openGLES3) ?? EAGLContext(api: .openGLES2)

        self.displayLayer = displayLayer
        self.glContext = context
        if let context {
            self.glView = MPVOpenGLView(frame: .zero, context: context)
        } else {
            self.glView = MPVOpenGLView(frame: .zero)
        }
        self.pipBridge = MPVPiPBridge(displayLayer: displayLayer)

        let screen = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first ?? UIScreen.main
        let nativeScale = screen.nativeScale > 0 ? screen.nativeScale : screen.scale
        let configuredFPS = Settings.shared.mpvForegroundFPS
        let targetFPS = max(1, min(screen.maximumFramesPerSecond, configuredFPS))
        self.foregroundFramesPerSecond = targetFPS
        self.foregroundFrameInterval = 1.0 / CFTimeInterval(targetFPS)

        glView.renderer = self
        glView.backgroundColor = .black
        glView.isOpaque = true
        glView.enableSetNeedsDisplay = false
        glView.drawableColorFormat = .RGBA8888
        glView.drawableDepthFormat = .format24
        glView.drawableStencilFormat = .format8
        glView.drawableMultisample = .multisampleNone
        glView.contentScaleFactor = nativeScale
        glView.layer.contentsScale = nativeScale
        glView.isUserInteractionEnabled = false

        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
        displayLayer.contentsScale = nativeScale
        displayLayer.isHidden = true
        displayLayer.opacity = 0.0
    }

    deinit {
        MainActor.assumeIsolated { stop() }
    }

    func getRenderingView() -> UIView {
        glView
    }

    func openGLViewBoundsDidChange(_ size: CGSize) {
        renderingLayoutDidChange(containerSize: size)
    }

    func renderingLayoutDidChange(containerSize: CGSize) {
        let updateLayout = { [weak self] in
            guard let self else { return }
            // Rotation fires layout for every intermediate animation
            // size. Deleting/recreating the GL drawable and drawing
            // synchronously inside those passes leaves mpv rendering
            // into a stale/zero-sized drawable (empty/black screen
            // after rotating to landscape, user 2027-01-02), and the
            // forced frame was consumed by that attempt. Coalesce an
            // aspect flip until the bounds are stable (checked, not
            // a fixed long delay), keep the old drawable on screen
            // meanwhile, then rebuild once at the real final bounds
            // and keep re-presenting until a frame lands there.
            // Playback/position are untouched.
            let last = self.lastRenderingLayoutSize
            let aspectFlipped = last.width > 0 && last.height > 0
                && containerSize.width > 0 && containerSize.height > 0
                && (last.width > last.height) != (containerSize.width > containerSize.height)
            if aspectFlipped || self.pendingLayoutWorkItem != nil {
                if aspectFlipped, self.pendingLayoutWorkItem == nil {
                    self.needsFrameAtFinalSize = true
                    self.framePresentRetryCount = 0
                    self.logMPV("rotation layout flip container=\(String(format: "%.0fx%.0f", containerSize.width, containerSize.height)) glBounds=\(String(format: "%.0fx%.0f", self.glView.bounds.width, self.glView.bounds.height)) drawable=\(self.glView.drawableWidth)x\(self.glView.drawableHeight) glHidden=\(self.glView.isHidden) glAlpha=\(String(format: "%.2f", self.glView.alpha)) paused=\(self.isPaused) mode=\(self.currentMode)")
                }
                self.pendingLayoutSize = containerSize
                self.pendingLayoutWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingLayoutWorkItem = nil
                    let bounds = self.glView.bounds.size
                    // Still moving (bounds differ from the last
                    // coalesced size): wait for stability instead
                    // of rebuilding at an intermediate size.
                    if bounds.width > 0, bounds.height > 0,
                       (abs(bounds.width - self.pendingLayoutSize.width) > 0.5
                        || abs(bounds.height - self.pendingLayoutSize.height) > 0.5) {
                        self.renderingLayoutDidChange(containerSize: bounds)
                        return
                    }
                    let finalSize = bounds.width > 0 ? bounds : self.pendingLayoutSize
                    self.lastRenderingLayoutSize = .zero
                    self.applyRenderingLayout(containerSize: finalSize)
                }
                self.pendingLayoutWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
                return
            }
            self.applyRenderingLayout(containerSize: containerSize)
        }
        if Thread.isMainThread {
            updateLayout()
        } else {
            DispatchQueue.main.async(execute: updateLayout)
        }
    }

    private func applyRenderingLayout(containerSize: CGSize) {
            let screen = glView.window?.screen ?? UIScreen.main
            let scale = screen.nativeScale > 0 ? screen.nativeScale : screen.scale
            glView.contentScaleFactor = scale
            glView.layer.contentsScale = scale
            displayLayer.contentsScale = scale
            displayLayer.frame = CGRect(origin: .zero, size: containerSize)
            if currentMode == .openGL {
                // The GL view is the visible surface; never inherit
                // a hidden/transparent state across rotation/PiP.
                glView.isHidden = false
                glView.alpha = 1.0
                displayLayer.isHidden = true
                displayLayer.opacity = 0.0
                displayLayer.zPosition = -1
            }

            guard containerSize.width > 0, containerSize.height > 0 else { return }
            let changed = abs(lastRenderingLayoutSize.width - containerSize.width) > 0.5
                || abs(lastRenderingLayoutSize.height - containerSize.height) > 0.5
            // Same size but no frame presented into this drawable
            // yet (black after rotation) must still re-present.
            guard changed || needsFrameAtFinalSize else { return }
            lastRenderingLayoutSize = containerSize
            guard isRunning else { return }
            needsFrameAtFinalSize = true
            framePresentRetryCount = 0
            refreshSubtitleStyleIfViewportChanged()
            if currentMode == .openGL {
                // Only delete the drawable when its pixel size no
                // longer matches the final bounds; deleting on
                // every layout pass blackens a good frame.
                let expected = expectedDrawablePixelSize(for: containerSize, scale: scale)
                let drawableMatches = glView.drawableWidth > 0 && glView.drawableHeight > 0
                    && abs(CGFloat(glView.drawableWidth) - expected.width) <= 2
                    && abs(CGFloat(glView.drawableHeight) - expected.height) <= 2
                if changed && !drawableMatches {
                    EAGLContext.setCurrent(glContext)
                    glView.deleteDrawable()
                    EAGLContext.setCurrent(nil)
                }
                glView.setNeedsDisplay()
                glView.display()
                requestRenderBurst(reason: "layout-change", count: 10, interval: 0.06)
            } else {
                renderPiPFrame(force: true, immediate: true)
            }
            logMPV("layout changed container=\(String(format: "%.0fx%.0f", containerSize.width, containerSize.height)) scale=\(String(format: "%.2f", scale)) drawable=\(glView.drawableWidth)x\(glView.drawableHeight) glHidden=\(glView.isHidden) mode=\(currentMode)")
    }

    private func expectedDrawablePixelSize(for size: CGSize, scale: CGFloat) -> CGSize {
        CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    func start() throws {
        guard !isRunning else {
            logMPV("start skipped because renderer is already running")
            return
        }
        logMPV("start requested")
        guard glContext != nil else {
            throw RendererError.glContextCreationFailed
        }
        guard let handle = mpv_create() else {
            logMPV("mpv_create failed")
            throw RendererError.mpvCreationFailed
        }
        mpv = handle

        setOption(name: "terminal", value: "no")
        // Verbose mpv logging only when the user logger is on;
        // error level stays (failure detection parses log lines).
        setOption(name: "msg-level", value: Logger.isEnabled ? "all=warn,cplayer=v,ffmpeg=v,demux=v,stream=v" : "all=error")
        setOption(name: "keep-open", value: "yes")
        setOption(name: "idle", value: "yes")
        setOption(name: "vo", value: "libmpv")
        setOption(name: "hwdec", value: "videotoolbox-copy")
        setOption(name: "hwdec-software-fallback", value: "no")
        setOption(name: "vd-lavc-dr", value: "no")
        setOption(name: "vd-lavc-software-fallback", value: "no")

        setOption(name: "ao", value: PlaybackAudioOutputPolicy.driverList)
        for (name, value) in lunaMPVOptionsDecodingTrueHD(
            MPVDolbyPlaybackSettings(defaults: ProfileSettingsStore.active).options
        ) {
            setOption(name: name, value: value)
        }
        setOption(name: "demuxer-thread", value: "yes")
        setOption(name: "cache", value: "yes")
        // Tell mpv this is OpenGL ES so it picks ES-valid texture
        // formats instead of desktop-GL assumptions.
        setOption(name: "opengl-es", value: "yes")
        setOption(name: "fbo-format", value: "rgba8")
        // 5s of cache before first frame made slow hosts feel
        // hung (15s load, user 2027-01-01); 2s still protects
        // against immediate rebuffering.
        setOption(name: "cache-pause-wait", value: "2")
        setOption(name: "demuxer-max-bytes", value: "80M")
        setOption(name: "demuxer-readahead-secs", value: "10")
        setOption(name: "video-sync", value: "audio")
        setOption(name: "video-timing-offset", value: "0.015")
        setOption(name: "framedrop", value: "vo")
        setOption(name: "interpolation", value: "no")
        setOption(name: "sub-auto", value: "fuzzy")
        setOption(name: "subs-fallback", value: "yes")
        setOption(name: "sub-ass-override", value: experimentalSubtitleASSOverrideValue(isMetalRenderer: false))
        setOption(name: "sub-use-margins", value: "yes")
        applySubtitleStyle(lastAppliedSubtitleStyle)

        let initStatus = mpv_initialize(handle)
        guard initStatus >= 0 else {
            logMPV("mpv_initialize failed status=\(initStatus)")
            mpv_destroy(handle)
            mpv = nil
            throw RendererError.mpvInitialization(initStatus)
        }

        isRunning = true
        currentMode = .openGL
        // The OpenGL view is the visible surface in this mode;
        // never inherit a hidden state from a previous PiP cycle.
        glView.isHidden = false
        glView.alpha = 1.0
        needsFrameAtFinalSize = true
        framePresentRetryCount = 0
        offscreenUnavailableSignature = ""
        if thermalObserver == nil {
            thermalObserver = NotificationCenter.default.addObserver(
                forName: ProcessInfo.thermalStateDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self, self.isRunning, !self.isStopping else { return }
                // Serious/critical steps the neural shader and the
                // literal-4K target down (and back up on recovery);
                // repaint so a paused frame reflects it too.
                self.logMPV("thermal state changed state=\(ProcessInfo.processInfo.thermalState.rawValue)")
                self.lastLegacyUpscalingSignature = ""
                self.applyLegacyUpscaling()
                self.needsFrameAtFinalSize = true
                self.requestRenderBurst(reason: "thermal-change", count: 3, interval: 0.06)
            }
        }
        mpv_request_log_messages(handle, Logger.isEnabled ? "v" : "error")
        do {
            try createOpenGLRenderContext()
            observeProperties()
            installWakeupHandler()
            ensureAudioSessionActive()
            applyLegacyUpscaling()
            logMPV("mpv version=\(getStringProperty(handle: handle, name: "mpv-version") ?? "unknown") vo=libmpv renderer=openGL-es")
            logMPV("start completed mode=openGL hwdec=videotoolbox-copy dr=no softwareFallback=no cachePauseWait=2s nativeScale=\(String(format: "%.2f", glView.contentScaleFactor))")
            scheduleRender()
        } catch {
            logMPV("start failed after mpv_initialize: \(error)")
            isRunning = false
            destroyRenderContext()
            mpv_destroy(handle)
            mpv = nil
            throw error
        }
    }

    func stop() {
        pendingLayoutWorkItem?.cancel()
        pendingLayoutWorkItem = nil
        if let thermalObserver {
            NotificationCenter.default.removeObserver(thermalObserver)
            self.thermalObserver = nil
        }
        if isStopping { return }
        if !isRunning, mpv == nil { return }
        loadGeneration += 1
        playbackEndGeneration = nil
        expectedPlaybackPlaylistEntryID = nil
        isAwaitingFileLoadedForCurrentLoad = true
        logMPV("stop requested running=\(isRunning) ready=\(isReadyToSeek) loading=\(isLoading) cached=\(String(format: "%.2f", cachedPosition))/\(String(format: "%.2f", cachedDuration))")
        isRunning = false
        isStopping = true
        stopForegroundDisplayLink(reason: "stop")
        stopPiPRenderLoop(reason: "stop")

        destroyRenderContext()
        pipBridge.reset(removingDisplayedImage: true)
        currentMode = .openGL

        var handleForShutdown: OpaquePointer?
        handleForShutdown = mpv
        if let handle = handleForShutdown {
            mpv_set_wakeup_callback(handle, nil, nil)
            command(handle, ["quit"])
            mpv_wakeup(handle)
        }

        eventQueueGroup.wait()

        if let handle = handleForShutdown {
            mpv_destroy(handle)
        }
        mpv = nil
        isReadyToSeek = false
        isPaused = true
        isLoading = false
        isPausedForCache = false
        cachedDuration = 0
        cachedPosition = 0
        currentLoadStartedAt = nil
        lastProgressLogBucket = -1
        lastDurationLogValue = -1
        lastTrackSummary = ""
        lastPlaybackErrorMessage = nil
        resetHardwareDecodeFailureTracking()
        updateVideoSize(width: 0, height: 0, allowZero: true)
        isStopping = false
        logMPV("stop completed")
    }

    func load(url: URL, with preset: PlayerPreset, headers: [String: String]? = nil) {
        hasLoggedFirstFrame = false
        blackFrameStepDownLevel = 0
        blackFrameSampleCount = 0
        blackFrameConfirmedVisible = false
        lastBlackFrameSampleAt = 0
        currentPreset = preset
        currentURL = url
        currentHeaders = headers
        cachedPosition = 0
        cachedDuration = 0
        updateVideoSize(width: 0, height: 0, allowZero: true)
        lastKnownOverlaySize = .zero
        lastKnownOverlayCodec = nil
        lastKnownOverlayHardwareDecoder = nil
        lastKnownOverlayRangeText = nil
        lastKnownOverlayIsHDR = false
        lastKnownOverlayDolbyVisionProfile = nil
        lastKnownOverlayBitDepth = nil
        isReadyToSeek = false
        loadGeneration += 1
        playbackEndGeneration = nil
        expectedPlaybackPlaylistEntryID = nil
        isAwaitingFileLoadedForCurrentLoad = true
        currentLoadStartedAt = Date()
        lastProgressLogBucket = -1
        lastDurationLogValue = -1
        lastTrackSummary = ""
        lastPlaybackErrorMessage = nil
        isPausedForCache = false
        resetHardwareDecodeFailureTracking()
        let generation = loadGeneration
        logMPV("load start gen=\(generation) target=\(describe(url: url)) preset=\(preset.id.rawValue) headerKeys=[\((headers ?? [:]).keys.sorted().joined(separator: ","))] pendingInitialSeek=\(pendingInitialSeek.map { String(format: "%.2f", $0) } ?? "nil")")
        setLoading(true)

        guard let handle = mpv else {
            logMPV("load aborted gen=\(generation): mpv handle is nil")
            setLoading(false)
            delegate?.renderer(self, didFailWithError: "MPV was not ready to load media")
            return
        }
        ensureAudioSessionActive()
        // A pause from the previous item/user pause must not carry
        // into a new autoplay load (mpv keeps the pause property
        // across loadfile replace): content appeared to start then
        // sit paused. Downloaded/local files must never
        // cache-pause either.
        isPaused = false
        setProperty(name: "pause", value: "no")
        setProperty(name: "cache-pause", value: url.isFileURL ? "no" : "yes")
        setProperty(name: "cache-pause-wait", value: url.isFileURL ? "0" : "5")

        apply(commands: preset.commands, on: handle)
        command(handle, ["stop"])
        updateHTTPHeaders(headers)
        applySubtitleStyle(lastAppliedSubtitleStyle)

        let target = url.isFileURL ? url.path : url.absoluteString
        let loadStatus = withCStringArray(["loadfile", target, "replace"]) { pointer in
            mpv_command_async(handle, UInt64(generation), pointer)
        }
        if loadStatus < 0 {
            logMPV("loadfile command failed gen=\(generation) status=\(loadStatus)")
            setLoading(false)
            delegate?.renderer(self, didFailWithError: "MPV rejected the media load command (\(loadStatus))")
            return
        }
        mpv_wakeup(handle)
        scheduleRender()
        scheduleLoadWatchdog(generation: generation, delay: 8)
        scheduleLoadWatchdog(generation: generation, delay: 20)
    }

    func reloadCurrentItem() {
        guard let url = currentURL, let preset = currentPreset else { return }
        load(url: url, with: preset, headers: currentHeaders)
    }

    func applyPreset(_ preset: PlayerPreset) {
        currentPreset = preset
        guard let handle = mpv else { return }
        apply(commands: preset.commands, on: handle)
    }

    func prepareInitialSeek(to seconds: Double?) {
        pendingInitialSeek = seconds.map { max(0, $0) }
    }

    func canStartSampleBufferPictureInPicture() -> Bool {
        true
    }

    func pictureInPictureDebugSnapshot() -> String {
        pipDebugSnapshot()
    }

    func performanceOverlaySnapshot() -> String {
        let size = currentVideoSize()
        let source = size.width > 0 && size.height > 0
            ? "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))" : "unknown"
        let upscaleLine: String
        if let render = legacyUpscaledRenderSize {
            upscaleLine = "upscaling YES source \(source) \u{2192} render \(Int(render.width))x\(Int(render.height))"
        } else if size.width > 0, size.height > 0 {
            upscaleLine = "upscaling NO source \(source)"
        } else {
            upscaleLine = "upscaling unavailable (source/render size pending)"
        }
        let pipSummary = pipBridge.performanceSnapshot()
        return "MPV \(currentMode) \(isPaused ? "paused" : "playing")\(isLoading ? " loading" : "")\npos \(String(format: "%.1f", cachedPosition))/\(String(format: "%.1f", cachedDuration))\nfg \(foregroundFramesPerSecond)fps target PiP 24fps target\nvideo \(source)\n\(upscaleLine)\nscaler \(legacyUpscalingSummary)\n\(pipSummary)"
    }

    /// Real overlay data straight from MPV properties, sampled on
    /// every overlay refresh (1s while visible), with fallbacks in
    /// order and last-known caching across reconfigures. Property
    /// names: video-params/w|h (coded size), dwidth/dheight
    /// (display size), video-params/gamma|primaries|sig-peak
    /// for HDR, the selected video track's codec
    /// (dvhe/dvh1/... for Dolby Vision) and
    /// hwdec-current. Nothing is fabricated: unknown stays nil/zero.
    /// Source bit depth from the real pixel format / codec
    /// profile only (p010/yuv420p10le = 10, "Main 10" = 10,
    /// yuv420p/nv12 = 8). Unknown formats return nil so the
    /// overlay shows no bit depth instead of inventing one.
    private static func bitDepth(pixelFormat: String, codecProfile: String?) -> Int? {
        let format = pixelFormat.lowercased()
        if format.contains("p016") || format.contains("16le") || format.contains("16be") { return 16 }
        if format.contains("p012") || format.contains("12le") || format.contains("12be") { return 12 }
        if format.contains("p010") || format.contains("10le") || format.contains("10be") { return 10 }
        if let codecProfile, codecProfile.lowercased().contains("main 10") { return 10 }
        if ["yuv420p", "yuvj420p", "nv12", "yuv422p", "yuv444p", "bgra", "rgba", "gray"]
            .contains(where: { format == $0 || format.hasPrefix($0 + "_") }) { return 8 }
        return nil
    }

    func currentPlaybackDiagnostics() -> MetalPlaybackDiagnostics? {
        guard let handle = mpv else { return nil }
        func intProperty(_ names: [String]) -> Int64 {
            for name in names {
                var value: Int64 = 0
                if getProperty(handle: handle, name: name, format: MPV_FORMAT_INT64, value: &value) >= 0,
                   value > 0 {
                    return value
                }
                if let text = getStringProperty(handle: handle, name: name),
                   let parsed = Int64(text.trimmingCharacters(in: .whitespaces)), parsed > 0 {
                    return parsed
                }
            }
            return 0
        }
        func doubleProperty(_ names: [String]) -> Double? {
            for name in names {
                var value = Double(0)
                if getProperty(handle: handle, name: name, format: MPV_FORMAT_DOUBLE, value: &value) >= 0,
                   value.isFinite, value > 0 {
                    return value
                }
                if let text = getStringProperty(handle: handle, name: name),
                   let parsed = Double(text.trimmingCharacters(in: .whitespaces)),
                   parsed.isFinite, parsed > 0 {
                    return parsed
                }
            }
            return nil
        }

        let width = intProperty(["video-params/w", "dwidth", "width"])
        let height = intProperty(["video-params/h", "dheight", "height"])
        if width > 0, height > 0 {
            lastKnownOverlaySize = CGSize(width: CGFloat(width), height: CGFloat(height))
        } else if videoSize.width > 0, videoSize.height > 0 {
            lastKnownOverlaySize = videoSize
        }
        let tracks = fetchTrackList()
        let selectedVideoTrack = tracks.first(where: { $0.type == "video" && $0.selected })
        let videoTrack = selectedVideoTrack
            ?? tracks.first(where: { $0.type == "video" })
        let selectedCodec = selectedVideoTrack?.codec
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let codec = [videoTrack?.codec, getStringProperty(handle: handle, name: "video-codec")]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        if !selectedCodec.isEmpty {
            // The selected track's codec is authoritative; a stale
            // codec from a previous track/load must not pair with
            // the current track's range or DV state.
            lastKnownOverlayCodec = selectedCodec
        } else if let codec {
            lastKnownOverlayCodec = codec
        }
        if let hwdec = getStringProperty(handle: handle, name: "hwdec-current")?
            .trimmingCharacters(in: .whitespacesAndNewlines), !hwdec.isEmpty {
            lastKnownOverlayHardwareDecoder = hwdec
        }

        let gamma = (getStringProperty(handle: handle, name: "video-params/gamma") ?? "").lowercased()
        let primaries = (getStringProperty(handle: handle, name: "video-params/primaries") ?? "").lowercased()
        let signalPeak = doubleProperty(["video-params/sig-peak"]) ?? 0
        if !gamma.isEmpty || !primaries.isEmpty || signalPeak > 0 {
            let isHDR = signalPeak > 1.0
                || gamma.contains("pq") || gamma.contains("2084") || gamma.contains("hlg")
                || primaries.contains("2020")
            lastKnownOverlayIsHDR = isHDR
            // Distinguish HLG from PQ/HDR10; unknown stays unknown
            // (em dash below) instead of a fabricated "SDR".
            if gamma.contains("hlg") {
                lastKnownOverlayRangeText = "HDR HLG"
            } else if gamma.contains("pq") || gamma.contains("2084") {
                lastKnownOverlayRangeText = primaries.contains("2020") ? "HDR10" : "HDR PQ"
            } else {
                lastKnownOverlayRangeText = isHDR ? "HDR" : "SDR"
            }
        }
        let pixelFormat = (getStringProperty(handle: handle, name: "video-params/pixelformat") ?? "").lowercased()
        if let bitDepth = Self.bitDepth(pixelFormat: pixelFormat, codecProfile: videoTrack?.codecProfile) {
            lastKnownOverlayBitDepth = bitDepth
        }
        // Dolby Vision from the *selected* video track's real DV
        // configuration (track-list dolby-vision-profile, profiles
        // 5/7/8 included) or a DV fourCC. An unselected alternate
        // DV track must not make the playing plain-HEVC track read
        // as Dolby Vision, and switching away from a DV track must
        // clear the retained profile instead of leaving a stale
        // "Detected" next to an HDR10 Video row. Plain HEVC with
        // neither is honestly "not detected"; no selected-track
        // data yet keeps the last known value for this load.
        let hasDolbyVision: Bool?
        if let selectedVideoTrack,
           selectedVideoTrack.dolbyVisionProfile > 0 || !selectedCodec.isEmpty {
            lastKnownOverlayDolbyVisionProfile =
                selectedVideoTrack.dolbyVisionProfile > 0
                ? selectedVideoTrack.dolbyVisionProfile : nil
            hasDolbyVision = selectedVideoTrack.dolbyVisionProfile > 0
                || MPVDolbyVisionDetectionPolicy
                    .codecIndicatesDolbyVision(selectedCodec)
        } else if lastKnownOverlayDolbyVisionProfile != nil
            || MPVDolbyVisionDetectionPolicy.codecIndicatesDolbyVision(lastKnownOverlayCodec) {
            hasDolbyVision = true
        } else if videoTrack != nil || lastKnownOverlayCodec != nil {
            hasDolbyVision = false
        } else {
            hasDolbyVision = nil
        }

        return MetalPlaybackDiagnostics(
            sourceSize: lastKnownOverlaySize,
            renderSize: lastKnownOverlaySize,
            isHDR: lastKnownOverlayIsHDR,
            dynamicRangeText: lastKnownOverlayRangeText ?? "\u{2014}",
            videoCodec: lastKnownOverlayCodec,
            videoHasDolbyVisionRPU: hasDolbyVision,
            highBitDepthActive: (lastKnownOverlayBitDepth ?? 8) > 8,
            subtitleCodec: tracks.first(where: { $0.type == "sub" && $0.selected })?.codec,
            hardwareDecoder: lastKnownOverlayHardwareDecoder,
            dolbyVisionProfile: lastKnownOverlayDolbyVisionProfile,
            bitDepth: lastKnownOverlayBitDepth
        )
    }

    func prepareForPictureInPictureStart() {
        guard isRunning, currentMode != .pictureInPicture else { return }
        pipTransitionID += 1
        pipRenderRequestCount = 0
        pipFrameUpdateRenderCount = 0
        pipForcedRenderCount = 0
        pipHeartbeatTick = 0
        logMPV("PiP prepare begin id=\(pipTransitionID) \(pipDebugSnapshot())")
        logMPV("switching to OpenGL sample-buffer PiP render path")
        rememberSelectedVideoTrack(reason: "enter-pip")
        stopForegroundDisplayLink(reason: "enter-pip")
        isRenderScheduled = false
        pipBridge.resetDiagnosticsForNewAttempt()
        currentMode = .pictureInPicture
        logMPV("PiP prepare entered OpenGL-backed mode id=\(pipTransitionID) \(pipDebugSnapshot())")
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning, !self.isStopping, self.currentMode == .pictureInPicture else { return }

            self.glView.isHidden = false
            self.displayLayer.isHidden = false
            self.displayLayer.opacity = 1.0
            self.displayLayer.zPosition = -1
        }
        refreshVideoState()
        restoreSelectedVideoTrack(reason: "enter-pip")
        refreshVideoState()
        renderPiPFrame(force: true, immediate: true)
        logMPV("PiP immediate prime complete id=\(pipTransitionID) primed=\(pipBridge.hasEnqueuedFrame()) \(pipDebugSnapshot())")
        startPiPRenderLoop(reason: "enter-pip")
        requestRenderBurst(reason: "enter-pip", count: 8, interval: 0.06)
    }

    func finishPictureInPicture() {
        guard isRunning else { return }
        guard currentMode != .openGL else {
            resumeForegroundRendering(reason: "finish-pip-already-openGL")
            return
        }
        logMPV("PiP finish begin id=\(pipTransitionID) \(pipDebugSnapshot())")
        logMPV("restoring OpenGL render path after PiP")
        stopPiPRenderLoop(reason: "finish-pip")
        isRenderScheduled = false
        pipBridge.reset(removingDisplayedImage: true)
        currentMode = .openGL
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning, !self.isStopping, self.currentMode == .openGL else { return }
            self.displayLayer.isHidden = true
            self.displayLayer.opacity = 0.0
            self.displayLayer.zPosition = -1
            self.glView.isHidden = false
            self.glView.alpha = 1.0
            self.needsFrameAtFinalSize = true
        }
        restoreSelectedVideoTrack(reason: "finish-pip")
        refreshVideoState()
        resumeForegroundRendering(reason: "finish-pip")
        logMPV("PiP finish restored OpenGL id=\(pipTransitionID) \(pipDebugSnapshot())")
        scheduleForegroundRestoreChecks(reason: "finish-pip")
    }

    func primePictureInPictureFrames(reason: String) {
        guard isRunning, currentMode == .pictureInPicture else { return }
        renderPiPFrame(force: true, immediate: true)
        logMPV("PiP prime requested reason=\(reason) primed=\(pipBridge.hasEnqueuedFrame()) \(pipDebugSnapshot())")
        requestRenderBurst(reason: "pip-prime-\(reason)", count: 6, interval: 0.06)
    }

    @discardableResult
    func activatePictureInPictureLayer() -> Bool {
        guard isRunning, currentMode == .pictureInPicture else { return false }
        logMPV("activating sample-buffer PiP layer \(pipDebugSnapshot())")
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning, !self.isStopping, self.currentMode == .pictureInPicture else { return }
            self.displayLayer.isHidden = false
            self.displayLayer.opacity = 1.0
            self.displayLayer.zPosition = 1
            self.glView.isHidden = true
            self.logMPV("sample-buffer PiP layer activated \(self.pipDebugSnapshot())")
        }
        requestRenderBurst(reason: "pip-layer-active", count: 4, interval: 0.06)
        return true
    }

    func isPictureInPicturePrimed() -> Bool {
        guard isRunning, currentMode == .pictureInPicture else { return false }
        return pipBridge.hasEnqueuedFrame()
    }

    func resumeForegroundRendering(reason: String) {
        guard isRunning else { return }
        guard currentMode == .openGL else {
            logMPV("foreground render recovery skipped reason=\(reason) mode=\(currentMode)")
            return
        }
        logMPV("foreground render recovery reason=\(reason) \(pipDebugSnapshot())")
        startForegroundDisplayLink(reason: reason)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning, !self.isStopping, self.currentMode == .openGL else { return }
            self.displayLayer.isHidden = true
            self.displayLayer.opacity = 0.0
            self.displayLayer.zPosition = -1
            self.glView.isHidden = false
            self.glView.alpha = 1.0
            self.needsFrameAtFinalSize = true
            self.framePresentRetryCount = 0
            self.glView.setNeedsLayout()
            EAGLContext.setCurrent(self.glContext)
            self.glView.deleteDrawable()
            EAGLContext.setCurrent(nil)
            self.glView.setNeedsDisplay()
            self.glView.display()
        }
        if let handle = mpv {
            mpv_wakeup(handle)
        }
        requestRenderBurst(reason: reason, count: 6, interval: 0.08)
    }

    func beginForegroundUIStallRecovery(reason: String) {
        guard isRunning, !isStopping, currentMode == .openGL else { return }
        logMPV("foreground UI recovery requested reason=\(reason)")
        if let handle = mpv {
            mpv_wakeup(handle)
        }
        scheduleRender(force: true)
    }

    private func isForegroundUIRenderSuppressed(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        _ = now
        if Thread.isMainThread, RunLoop.current.currentMode == .tracking {
            return true
        }
        return false
    }

    private func scheduleForegroundRestoreChecks(reason: String) {
        for delay in [0.25, 0.8, 1.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self,
                      self.isRunning,
                      !self.isStopping,
                      self.currentMode == .openGL else {
                    return
                }
                self.refreshVideoState()
                self.restoreSelectedVideoTrack(reason: "\(reason)-restore-check")
                self.logMPV("foreground restore check reason=\(reason) delay=\(String(format: "%.2f", delay)) \(self.pipDebugSnapshot())")
                self.requestRenderBurst(reason: "\(reason)-restore-check", count: 3, interval: 0.05)
            }
        }
    }

    private func pipDebugSnapshot() -> String {
        let size = currentVideoSize()
        let tracks = fetchTrackList()
        let videoCount = tracks.filter { $0.type == "video" }.count
        let selectedVideo = tracks.first(where: { $0.type == "video" && $0.selected })?.id ?? -1
        let subtitleCount = tracks.filter { $0.type == "sub" }.count
        let selectedSubtitle = tracks.first(where: { $0.type == "sub" && $0.selected })?.id ?? -1
        let trackPreview = tracks.prefix(6).map { track -> String in
            let selected = track.selected ? "*" : ""
            return "\(track.type)#\(track.id)\(selected):\(track.title)"
        }.joined(separator: "|")
        let vid = mpv.flatMap { getStringProperty(handle: $0, name: "vid") } ?? "nil"
        let sid = mpv.flatMap { getStringProperty(handle: $0, name: "sid") } ?? "nil"
        let subVisibility = mpv.flatMap { getStringProperty(handle: $0, name: "sub-visibility") } ?? "nil"
        let voConfigured = mpv.flatMap { getStringProperty(handle: $0, name: "vo-configured") } ?? "nil"
        let hwdec = mpv.flatMap { getStringProperty(handle: $0, name: "hwdec-current") } ?? "nil"
        return "mode=\(currentMode) renderer=\(selectedRenderBackend) running=\(isRunning) stopping=\(isStopping) context=\(renderContext != nil) paused=\(isPaused) loading=\(isLoading) ready=\(isReadyToSeek) pos=\(String(format: "%.2f", cachedPosition))/\(String(format: "%.2f", cachedDuration)) video=\(String(format: "%.0fx%.0f", size.width, size.height)) glHidden=\(glView.isHidden) glAlpha=\(String(format: "%.2f", glView.alpha)) glBounds=\(String(format: "%.0fx%.0f", glView.bounds.width, glView.bounds.height)) drawable=\(glView.drawableWidth)x\(glView.drawableHeight) vid=\(vid) sid=\(sid) subVisible=\(subVisibility) vo=\(voConfigured) hwdec=\(hwdec) tracksVideo=\(videoCount) selectedVideo=\(selectedVideo) tracksSub=\(subtitleCount) selectedSub=\(selectedSubtitle) selectedVideoMemory=\(selectedVideoTrackID.map(String.init) ?? "nil") trackPreview=\(trackPreview) bridge={\(pipBridge.debugSnapshot())}"
    }

    private func createOpenGLRenderContext() throws {
        guard let glContext else { throw RendererError.glContextCreationFailed }
        guard let handle = mpv else { return }
        logMPV("creating OpenGL render context with gpu-next preference")

        // The bundled mpv revision defaults the OpenGL render API to gpu-next.
        // Do not pass MPV_RENDER_PARAM_RENDERER here: the distributed MPVKit
        // headers may predate that enum even though the pinned mpv source supports it.
        var status: Int32 = 0
        performOnMainSync {
            EAGLContext.setCurrent(glContext)
            var initParams = LunaMPVOpenGLInitParams(
                get_proc_address: lunaMPVGetOpenGLProcAddress,
                get_proc_address_ctx: nil
            )
            var advanced: Int32 = 1
            status = openGLAPIType.withUnsafeMutableBufferPointer { apiPointer in
                withUnsafeMutablePointer(to: &initParams) { initPointer in
                    withUnsafeMutablePointer(to: &advanced) { advancedPointer in
                        var params = [
                            mpv_render_param(
                                type: MPV_RENDER_PARAM_API_TYPE,
                                data: UnsafeMutableRawPointer(apiPointer.baseAddress)
                            ),
                            mpv_render_param(
                                type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS,
                                data: UnsafeMutableRawPointer(initPointer)
                            ),
                            mpv_render_param(
                                type: MPV_RENDER_PARAM_ADVANCED_CONTROL,
                                data: UnsafeMutableRawPointer(advancedPointer)
                            ),
                            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
                        ]
                        return params.withUnsafeMutableBufferPointer { buffer -> Int32 in
                            guard let baseAddress = buffer.baseAddress else { return -1 }
                            return mpv_render_context_create(&renderContext, handle, baseAddress)
                        }
                    }
                }
            }
            EAGLContext.setCurrent(nil)
        }
        guard status >= 0, renderContext != nil else {
            logMPV("OpenGL gpu-next render context creation failed status=\(status)")
            throw RendererError.renderContextCreation(status)
        }
        selectedRenderBackend = "gpu-next"

        installRenderUpdateCallback()
        logMPV("OpenGL render context ready renderer=\(selectedRenderBackend) pacing=display-link-throttled renderBlockForTargetTime=\(blockForTargetTime)")
    }

    private func destroyRenderContext() {
        guard let context = renderContext else { return }
        logMPV("destroying render context mode=\(currentMode)")
        pipBridge.waitForPendingRenders()
        performOnMainSync {
            EAGLContext.setCurrent(glContext)
            mpv_render_context_set_update_callback(context, nil, nil)
            mpv_render_context_free(context)
            deleteOffscreenFramebuffer()
            lastOffscreenTargetSize = .zero
            lastActualRenderSize = .zero
            glView.deleteDrawable()
            EAGLContext.setCurrent(nil)
        }
        renderContext = nil
        isRenderScheduled = false
    }

    private func installRenderUpdateCallback() {
        guard let context = renderContext else { return }
        mpv_render_context_set_update_callback(context, { userdata in
            guard let userdata else { return }
            let instance = Unmanaged<MPVNativeRenderer>.fromOpaque(userdata).takeUnretainedValue()
            instance.scheduleRender()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    private func observeProperties() {
        guard let handle = mpv else { return }
        let properties: [(String, mpv_format)] = [
            ("dwidth", MPV_FORMAT_INT64),
            ("dheight", MPV_FORMAT_INT64),
            ("duration", MPV_FORMAT_DOUBLE),
            ("time-pos", MPV_FORMAT_DOUBLE),
            ("pause", MPV_FORMAT_FLAG),
            ("eof-reached", MPV_FORMAT_FLAG),
            ("paused-for-cache", MPV_FORMAT_FLAG),
            ("sid", MPV_FORMAT_NONE),
            ("aid", MPV_FORMAT_NONE),
            ("track-list", MPV_FORMAT_NONE)
        ]

        for (name, format) in properties {
            _ = name.withCString { pointer in
                mpv_observe_property(handle, 0, pointer, format)
            }
        }
        logMPV("observing properties \(properties.map { $0.0 }.joined(separator: ","))")
    }

    private func installWakeupHandler() {
        guard let handle = mpv else { return }
        mpv_set_wakeup_callback(handle, { userdata in
            guard let userdata else { return }
            let instance = Unmanaged<MPVNativeRenderer>.fromOpaque(userdata).takeUnretainedValue()
            instance.processEvents()
        }, Unmanaged.passUnretained(self).toOpaque())
        logMPV("wakeup handler installed")
    }

    private func startForegroundDisplayLink(reason: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.isRunning,
                  !self.isStopping,
                  self.currentMode == .openGL else {
                return
            }
            guard self.foregroundDisplayLink == nil else { return }
            let target = MPVForegroundDisplayLinkTarget(renderer: self)
            let link = CADisplayLink(target: target, selector: #selector(MPVForegroundDisplayLinkTarget.displayLinkDidFire(_:)))
            self.applyForegroundDisplayLinkFrameRate(link, fps: self.foregroundFramesPerSecond)
            link.add(to: .main, forMode: .default)
            self.foregroundDisplayLinkTarget = target
            self.foregroundDisplayLink = link
            self.logMPV("foreground display link started reason=\(reason) fps=\(self.foregroundFramesPerSecond)")
        }
    }

    private func applyForegroundDisplayLinkFrameRate(_ link: CADisplayLink, fps: Int) {
        let clampedFPS = max(1, fps)
        if #available(iOS 15.0, *) {
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: Float(min(24, clampedFPS)),
                maximum: Float(clampedFPS),
                preferred: Float(clampedFPS)
            )
        } else {
            link.preferredFramesPerSecond = clampedFPS
        }
    }

    private func stopForegroundDisplayLink(reason: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let link = self.foregroundDisplayLink else { return }
            link.invalidate()
            self.foregroundDisplayLink = nil
            self.foregroundDisplayLinkTarget = nil
            self.isRenderScheduled = false
            self.logMPV("foreground display link stopped reason=\(reason)")
        }
    }

    private func startPiPRenderLoop(reason: String) {
        let start = { [weak self] in
            guard let self,
                  self.isRunning,
                  !self.isStopping,
                  self.currentMode == .pictureInPicture,
                  self.pipRenderTimer == nil else {
                return
            }

            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now(), repeating: self.pipFrameInterval, leeway: .milliseconds(8))
            timer.setEventHandler { [weak self] in
                guard let self,
                      self.isRunning,
                      !self.isStopping,
                      self.currentMode == .pictureInPicture else {
                    self?.stopPiPRenderLoop(reason: "pip-loop-ended")
                    return
                }

                self.pipHeartbeatTick &+= 1
                if self.pipHeartbeatTick % 48 == 0 {
                    self.logMPV("PiP heartbeat paused=\(self.isPaused) frameUpdates=\(self.pipFrameUpdateRenderCount) forced=\(self.pipForcedRenderCount) \(self.pipBridge.performanceSnapshot())")
                }
                if !self.isPaused || self.forcedPiPRenderCount > 0 {
                    self.renderPiPFrame(force: true)
                }
            }
            self.pipRenderTimer = timer
            timer.resume()
            self.logMPV("PiP render loop started reason=\(reason) fps=24")
        }
        if Thread.isMainThread {
            start()
        } else {
            DispatchQueue.main.async(execute: start)
        }
    }

    private func stopPiPRenderLoop(reason: String) {
        let stop = { [weak self] in
            guard let self, let timer = self.pipRenderTimer else { return }
            timer.setEventHandler {}
            timer.cancel()
            self.pipRenderTimer = nil
            self.logMPV("PiP render loop stopped reason=\(reason)")
        }

        if Thread.isMainThread {
            stop()
        } else {
            DispatchQueue.main.sync(execute: stop)
        }
    }

    fileprivate func handleForegroundDisplayLink(_ link: CADisplayLink) {
        guard isRunning, !isStopping, currentMode == .openGL else {
            stopForegroundDisplayLink(reason: "not-openGL")
            return
        }
        guard !isForegroundUIRenderSuppressed() else { return }
        guard !isPaused || isLoading || forcedOpenGLRenderCount > 0 else { return }
        glView.display()
    }

    private func scheduleRender(force: Bool = false) {
        guard isRunning, !isStopping else { return }
        if force {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning, !self.isStopping else { return }
                switch self.currentMode {
                case .openGL:
                    self.forcedOpenGLRenderCount = max(self.forcedOpenGLRenderCount, 1)
                case .pictureInPicture:
                    self.forcedPiPRenderCount = max(self.forcedPiPRenderCount, 1)
                }
                self.scheduleRender()
            }
            return
        }
        switch currentMode {
        case .openGL:
            scheduleOpenGLRender()
        case .pictureInPicture:
            schedulePiPRender()
        }
    }

    private func requestRenderBurst(reason: String, count: Int, interval: CFTimeInterval) {
        guard count > 0 else { return }
        logMPV("render burst reason=\(reason) count=\(count) mode=\(currentMode)")
        for index in 0..<count {
            DispatchQueue.main.asyncAfter(deadline: .now() + (interval * Double(index))) { [weak self] in
                guard let self, self.isRunning, !self.isStopping else { return }
                if let handle = self.mpv {
                    mpv_wakeup(handle)
                }
                self.scheduleRender(force: true)
            }
        }
    }

    private func scheduleOpenGLRender() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning, !self.isStopping, self.currentMode == .openGL else { return }
            guard !self.isForegroundUIRenderSuppressed() || self.forcedOpenGLRenderCount > 0 else { return }
            guard !self.isRenderScheduled else { return }
            self.isRenderScheduled = true
            let now = CACurrentMediaTime()
            let delay = max(0, self.foregroundFrameInterval - (now - self.lastForegroundRenderTime))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                guard self.isRunning, !self.isStopping, self.currentMode == .openGL else {
                    self.isRenderScheduled = false
                    return
                }
                guard !self.isForegroundUIRenderSuppressed() || self.forcedOpenGLRenderCount > 0 else {
                    self.isRenderScheduled = false
                    return
                }
                self.isRenderScheduled = false
                self.glView.display()
            }
        }
    }

    private func schedulePiPRender() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning, !self.isStopping, self.currentMode == .pictureInPicture else { return }
            guard !self.isRenderScheduled else { return }
            self.isRenderScheduled = true
            let now = CACurrentMediaTime()
            let delay = max(0, self.pipFrameInterval - (now - self.lastPiPRenderTime))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                guard self.isRunning, !self.isStopping, self.currentMode == .pictureInPicture else {
                    self.isRenderScheduled = false
                    return
                }
                self.isRenderScheduled = false
                self.renderPiPFrame()
            }
        }
    }

    fileprivate func drawOpenGLFrame() {
        guard isRunning, !isStopping, currentMode == .openGL,
              let context = renderContext, let glContext else { return }
        guard glView.bounds.width > 0, glView.bounds.height > 0 else { return }
        guard !isForegroundUIRenderSuppressed() || forcedOpenGLRenderCount > 0
                || needsFrameAtFinalSize else { return }
        refreshSubtitleStyleIfViewportChanged()

        EAGLContext.setCurrent(glContext)
        glView.bindDrawable()

        // Rotation empty screen: after deleteDrawable / a bounds
        // change the drawable can still report zero or the old
        // portrait size for a pass. Rendering then consumed the
        // forced frame and reported a swap for a black drawable.
        // Rebind once; if it still does not match the final
        // bounds, retry shortly WITHOUT consuming the forced /
        // needs-frame state (bounded, then render at whatever
        // non-zero drawable exists rather than staying black).
        let scale = glView.contentScaleFactor > 0 ? glView.contentScaleFactor : glView.layer.contentsScale
        let expected = expectedDrawablePixelSize(for: glView.bounds.size, scale: scale)
        func drawableMatches() -> Bool {
            glView.drawableWidth > 0 && glView.drawableHeight > 0
                && abs(CGFloat(glView.drawableWidth) - expected.width) <= 2
                && abs(CGFloat(glView.drawableHeight) - expected.height) <= 2
        }
        if !drawableMatches() {
            glView.deleteDrawable()
            glView.bindDrawable()
        }
        if !drawableMatches() {
            if framePresentRetryCount < 40 {
                framePresentRetryCount += 1
                if framePresentRetryCount == 1 || framePresentRetryCount % 10 == 0 {
                    logMPV("drawable not ready bounds=\(String(format: "%.0fx%.0f", glView.bounds.width, glView.bounds.height)) expected=\(Int(expected.width))x\(Int(expected.height)) drawable=\(glView.drawableWidth)x\(glView.drawableHeight) glHidden=\(glView.isHidden) glAlpha=\(String(format: "%.2f", glView.alpha)) retry=\(framePresentRetryCount)")
                }
                EAGLContext.setCurrent(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    guard let self, self.isRunning, !self.isStopping,
                          self.currentMode == .openGL else { return }
                    self.glView.display()
                }
                return
            }
            if glView.drawableWidth <= 0 || glView.drawableHeight <= 0 {
                // Bounded retries exhausted at zero size; keep
                // needsFrameAtFinalSize for the next layout/burst
                // rather than spinning or presenting black.
                logMPV("drawable still zero after retries bounds=\(String(format: "%.0fx%.0f", glView.bounds.width, glView.bounds.height))")
                EAGLContext.setCurrent(nil)
                return
            }
            logMPV("drawable size mismatch accepted bounds=\(String(format: "%.0fx%.0f", glView.bounds.width, glView.bounds.height)) drawable=\(glView.drawableWidth)x\(glView.drawableHeight)")
        }

        lastForegroundRenderTime = CACurrentMediaTime()
        let updateFlags = UInt32(mpv_render_context_update(context))
        // A target-size change (source known, mode/thermal change,
        // rotation into/out of the 4K path) needs a repaint even
        // when paused and mpv reports no new frame.
        let offscreenTarget = desiredOffscreenRenderSize()
        let targetChanged = offscreenTarget != lastOffscreenTargetSize
        let shouldForceRender = forcedOpenGLRenderCount > 0
            || needsFrameAtFinalSize || targetChanged
            || !hasLoggedFirstFrame
        guard updateFlags & MPV_RENDER_UPDATE_FRAME.rawValue != 0 || shouldForceRender else {
            if updateFlags > 0 { scheduleRender() }
            return
        }
        if forcedOpenGLRenderCount > 0 {
            forcedOpenGLRenderCount -= 1
        }
        lastOffscreenTargetSize = offscreenTarget

        var drawableFramebuffer: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &drawableFramebuffer)
        let drawableWidth = glView.drawableWidth
        let drawableHeight = glView.drawableHeight
        var flipY: Int32 = 1
        var renderResult: Int32 = -1
        var renderedSize = CGSize.zero

        if let target = offscreenTarget,
           let offscreen = ensureOffscreenFramebuffer(size: target, glContext: glContext) {
            // Literal 4K: mpv (Lanczos + ArtCNN/FSR shader chain)
            // renders into the 3840x2160-box FBO, then a filtered
            // blit supersamples it down into the panel drawable,
            // aspect-fit/letterboxed. Same flipY as the drawable
            // path: both are GL FBOs and the blit copies rows
            // as-is, so orientation is preserved.
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), offscreen)
            glViewport(0, 0, GLsizei(Int(target.width)), GLsizei(Int(target.height)))
            var fbo = LunaMPVOpenGLFBO(
                fbo: Int32(offscreen),
                w: Int32(target.width),
                h: Int32(target.height),
                internal_format: lunaMPVFBOInternalFormat(for: glContext)
            )
            renderResult = renderOpenGLFrame(context: context, fbo: &fbo, flipY: &flipY, reportSwap: true)
            if renderResult < 0 {
                // Offscreen render failed: never present the
                // black drawable. Remember this size as
                // unavailable and fall through to direct panel
                // rendering in the same pass (empty-screen
                // repeat, 2027-01-02).
                offscreenUnavailableSignature = "\(Int(target.width))x\(Int(target.height))"
                logMPV("literal4K offscreen render failed result=\(renderResult) fallback=panel")
                renderResult = renderDirectToDrawable(
                    context: context,
                    drawableFramebuffer: drawableFramebuffer,
                    drawableWidth: drawableWidth,
                    drawableHeight: drawableHeight,
                    flipY: &flipY
                )
                if renderResult >= 0 {
                    renderedSize = aspectFitSize(
                        contentSize: currentVideoSize(),
                        in: CGSize(width: CGFloat(drawableWidth), height: CGFloat(drawableHeight))
                    )
                }
            } else {
                let dest = aspectFitRect(
                    contentSize: target,
                    in: CGSize(width: CGFloat(drawableWidth), height: CGFloat(drawableHeight))
                )
                // GL_READ_FRAMEBUFFER / GL_DRAW_FRAMEBUFFER /
                // GL_COLOR_BUFFER_BIT raw values (GLES3); the
                // offscreen path only runs on a GLES3 context.
                glBindFramebuffer(GLenum(0x8CA8), offscreen)
                glBindFramebuffer(GLenum(0x8CA9), GLuint(drawableFramebuffer))
                // mpv may leave scissor test / colour mask set
                // from its own passes; a blit clipped by a stale
                // scissor presents the cleared black drawable
                // with no GL error. Reset before clear+blit.
                glDisable(GLenum(GL_SCISSOR_TEST))
                glColorMask(GLboolean(GL_TRUE), GLboolean(GL_TRUE), GLboolean(GL_TRUE), GLboolean(GL_TRUE))
                glViewport(0, 0, GLsizei(drawableWidth), GLsizei(drawableHeight))
                glClearColor(0, 0, 0, 1)
                glClear(GLbitfield(0x4000))
                // Drain stale errors so the blit check below is
                // the blit's own, not mpv's.
                while glGetError() != GLenum(GL_NO_ERROR) {}
                glBlitFramebuffer(
                    0, 0, GLint(target.width), GLint(target.height),
                    GLint(dest.minX), GLint(dest.minY), GLint(dest.maxX), GLint(dest.maxY),
                    GLbitfield(0x4000), GLenum(GL_LINEAR)
                )
                glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(drawableFramebuffer))
                // A failed blit (GL error) leaves the cleared
                // black drawable on screen while mpv believes
                // the frame swapped. Check and fall back to a
                // direct render in the same pass instead.
                let blitError = glGetError()
                if blitError != GLenum(GL_NO_ERROR) {
                    offscreenUnavailableSignature = "\(Int(target.width))x\(Int(target.height))"
                    logMPV("literal4K blit failed glError=\(blitError) fallback=panel")
                    renderResult = renderDirectToDrawable(
                        context: context,
                        drawableFramebuffer: drawableFramebuffer,
                        drawableWidth: drawableWidth,
                        drawableHeight: drawableHeight,
                        flipY: &flipY
                    )
                    if renderResult >= 0 {
                        renderedSize = aspectFitSize(
                            contentSize: currentVideoSize(),
                            in: CGSize(width: CGFloat(drawableWidth), height: CGFloat(drawableHeight))
                        )
                    }
                } else {
                    renderedSize = target
                }
            }
        } else {
            renderResult = renderDirectToDrawable(
                context: context,
                drawableFramebuffer: drawableFramebuffer,
                drawableWidth: drawableWidth,
                drawableHeight: drawableHeight,
                flipY: &flipY
            )
            if renderResult >= 0 {
                renderedSize = aspectFitSize(
                    contentSize: currentVideoSize(),
                    in: CGSize(width: CGFloat(drawableWidth), height: CGFloat(drawableHeight))
                )
            }
        }

        if renderResult >= 0 {
            needsFrameAtFinalSize = false
            framePresentRetryCount = 0
            lastPresentedDrawableSize = CGSize(width: CGFloat(drawableWidth), height: CGFloat(drawableHeight))
            if renderedSize.width > 0, renderedSize.height > 0 {
                if lastActualRenderSize != renderedSize {
                    logMPV("render target actual=\(Int(renderedSize.width))x\(Int(renderedSize.height)) drawable=\(drawableWidth)x\(drawableHeight) src=\(Int(currentVideoSize().width))x\(Int(currentVideoSize().height)) offscreen=\(offscreenTarget != nil)")
                }
                lastActualRenderSize = renderedSize
            }
            if !hasLoggedFirstFrame {
                hasLoggedFirstFrame = true
                logMPV("first foreground frame rendered glHidden=\(glView.isHidden) drawable=\(drawableWidth)x\(drawableHeight)")
            }
            samplePresentedFrameForBlackness(
                drawableFramebuffer: drawableFramebuffer,
                drawableWidth: drawableWidth,
                drawableHeight: drawableHeight
            )
        } else {
            // Keep needsFrameAtFinalSize so a later burst retries
            // instead of leaving the recreated drawable black.
            needsFrameAtFinalSize = true
        }

        if updateFlags > 0 {
            scheduleRender()
        }
    }

    /// Direct-to-panel render: the fallback whenever the
    /// literal-4K offscreen path cannot present, and the normal
    /// path when upscaling to 4K is inactive. Caller has the GL
    /// context current and the drawable bound/validated.
    private func renderDirectToDrawable(
        context: OpaquePointer,
        drawableFramebuffer: GLint,
        drawableWidth: Int,
        drawableHeight: Int,
        flipY: inout Int32
    ) -> Int32 {
        guard let glContext else { return -1 }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(drawableFramebuffer))
        glViewport(0, 0, GLsizei(drawableWidth), GLsizei(drawableHeight))
        var fbo = LunaMPVOpenGLFBO(
            fbo: Int32(drawableFramebuffer),
            w: Int32(drawableWidth),
            h: Int32(drawableHeight),
            internal_format: lunaMPVFBOInternalFormat(for: glContext)
        )
        return renderOpenGLFrame(context: context, fbo: &fbo, flipY: &flipY, reportSwap: true)
    }

    /// Black-frame safety net: sample the presented drawable
    /// while audio/position advances. Sustained near-black
    /// with the upscaling pipeline active steps the pipeline
    /// down one level for this stream only (shader off, then
    /// direct-to-panel, then cheap scalers) instead of leaving
    /// a black picture with perfect sound. Caller has the GL
    /// context current and a frame was just rendered.
    private func samplePresentedFrameForBlackness(
        drawableFramebuffer: GLint,
        drawableWidth: Int,
        drawableHeight: Int
    ) {
        guard !blackFrameConfirmedVisible, blackFrameStepDownLevel < 3,
              !isPaused, cachedPosition > 0,
              drawableWidth > 64, drawableHeight > 64,
              lastAppliedNeuralUpscaler != .off
                || lastOffscreenTargetSize != nil
                || blackFrameStepDownLevel > 0 else { return }
        let now = CACurrentMediaTime()
        guard now - lastBlackFrameSampleAt >= 0.5 else { return }
        lastBlackFrameSampleAt = now

        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(drawableFramebuffer))
        glDisable(GLenum(GL_SCISSOR_TEST))
        // 8x5 grid over the middle 60% (letterbox bars excluded).
        var maxChannel = 0
        var sum = 0
        var samples = 0
        var pixel: [UInt8] = [0, 0, 0, 0]
        for row in 0..<5 {
            for column in 0..<8 {
                let x = Int(Double(drawableWidth) * (0.2 + 0.6 * Double(column) / 7.0))
                let y = Int(Double(drawableHeight) * (0.2 + 0.6 * Double(row) / 4.0))
                glReadPixels(GLint(x), GLint(y), 1, 1,
                             GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &pixel)
                let brightest = max(Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
                maxChannel = max(maxChannel, brightest)
                sum += brightest
                samples += 1
            }
        }
        guard samples > 0 else { return }
        let mean = Double(sum) / Double(samples)
        if maxChannel > 10 || mean > 4 {
            blackFrameConfirmedVisible = true
            blackFrameSampleCount = 0
            return
        }
        if blackFrameSampleCount == 0 {
            blackFrameFirstSampleAt = now
            blackFrameFirstSamplePosition = cachedPosition
        }
        blackFrameSampleCount += 1
        logMPV("black-frame sample count=\(blackFrameSampleCount) level=\(blackFrameStepDownLevel) max=\(maxChannel) mean=\(String(format: "%.1f", mean)) pos=\(String(format: "%.1f", cachedPosition))")
        guard blackFrameSampleCount >= 4,
              now - blackFrameFirstSampleAt >= 2.0,
              cachedPosition - blackFrameFirstSamplePosition >= 1.5 else { return }
        stepDownBlackFramePipeline(reason: "sustained-black")
    }

    private func stepDownBlackFramePipeline(reason: String) {
        guard blackFrameStepDownLevel < 3 else { return }
        blackFrameStepDownLevel += 1
        blackFrameSampleCount = 0
        blackFrameConfirmedVisible = false
        lastActualRenderSize = .zero
        lastLegacyUpscalingSignature = ""
        logMPV("black-frame step-down level=\(blackFrameStepDownLevel) reason=\(reason) neural=\(lastAppliedNeuralUpscaler.rawValue)")
        applyLegacyUpscaling()
        needsFrameAtFinalSize = true
        requestRenderBurst(reason: "black-frame-step-down", count: 3, interval: 0.06)
    }

    private func aspectFitSize(contentSize: CGSize, in container: CGSize) -> CGSize {
        guard contentSize.width > 0, contentSize.height > 0,
              container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / contentSize.width,
                        container.height / contentSize.height)
        return CGSize(width: (contentSize.width * scale).rounded(),
                      height: (contentSize.height * scale).rounded())
    }

    private func aspectFitRect(contentSize: CGSize, in container: CGSize) -> CGRect {
        let size = aspectFitSize(contentSize: contentSize, in: container)
        return CGRect(
            x: ((container.width - size.width) / 2).rounded(),
            y: ((container.height - size.height) / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }

    /// Literal 4K render target for the shipping OpenGL renderer.
    /// When the per-category mode is Upscale to 4K and the source
    /// is below 4K, mpv renders into an offscreen FBO aspect-fit
    /// inside a 3840x2160 box (3840x2160 for 16:9, 3840x1600 for
    /// 2.4:1, 2880x2160 for 4:3) and the result is blitted down
    /// to the panel -- supersampled, not panel-fit 2144x1206
    /// (user 2027-01-02). Inactive when: mode is not 4K, source
    /// is already >=4K (no double upscale), the drawable already
    /// reaches the target (external 4K display renders direct),
    /// GLES2 fallback, FBO allocation failed for this size, or
    /// thermal state is serious/critical (step-down, logged).
    /// HDR/DV keep the existing rgba8 FBO format and tone
    /// mapping; this changes size only.
    private func desiredOffscreenRenderSize() -> CGSize? {
        let mode = contentIsAnimation
            ? Settings.shared.mpvAnimeUpscalingMode
            : Settings.shared.mpvLiveUpscalingMode
        guard blackFrameStepDownLevel < 2 else { return nil }
        guard mode == .upscaleTo4K, glContext?.api == .openGLES3 else { return nil }
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical {
            if !thermalStepDownLogged {
                thermalStepDownLogged = true
                logMPV("upscaling thermal step-down thermal=\(thermal == .serious ? "serious" : "critical") literal4K=off neural=off")
            }
            return nil
        }
        thermalStepDownLogged = false
        let source = currentVideoSize()
        guard source.width > 0, source.height > 0 else { return nil }
        let scale = min(3840.0 / Double(source.width), 2160.0 / Double(source.height))
        guard scale > 1.01 else { return nil }
        var width = (Double(source.width) * scale).rounded()
        var height = (Double(source.height) * scale).rounded()
        if abs(width - 3840) <= 2 { width = 3840 }
        if abs(height - 2160) <= 2 { height = 2160 }
        width = min(3840, width)
        height = min(2160, height)
        let target = CGSize(width: width, height: height)
        // Panel/external drawable already at/above the target:
        // direct rendering is already literal 4K.
        if glView.drawableWidth > 0, glView.drawableHeight > 0 {
            let fitted = aspectFitSize(
                contentSize: source,
                in: CGSize(width: CGFloat(glView.drawableWidth),
                           height: CGFloat(glView.drawableHeight))
            )
            if fitted.width >= target.width - 2, fitted.height >= target.height - 2 {
                return nil
            }
        }
        let signature = "\(Int(target.width))x\(Int(target.height))"
        guard signature != offscreenUnavailableSignature else { return nil }
        return target
    }

    /// Create/reuse the offscreen RGBA8 FBO at `size`. Caller has
    /// the GL context current. Returns nil (and remembers the
    /// size so it is not retried every frame) on any failure;
    /// the caller then renders direct to the drawable.
    private func ensureOffscreenFramebuffer(size: CGSize, glContext: EAGLContext) -> GLuint? {
        _ = glContext
        if offscreenFramebuffer != 0, offscreenSize == size {
            return offscreenFramebuffer
        }
        deleteOffscreenFramebuffer()
        let width = Int(size.width)
        let height = Int(size.height)
        var maxTexture: GLint = 0
        var maxRenderbuffer: GLint = 0
        glGetIntegerv(GLenum(GL_MAX_TEXTURE_SIZE), &maxTexture)
        // GL_MAX_RENDERBUFFER_SIZE raw value (GLES3).
        glGetIntegerv(GLenum(0x84E8), &maxRenderbuffer)
        guard width > 0, height > 0,
              width <= Int(maxTexture), height <= Int(maxTexture),
              maxRenderbuffer == 0 || (width <= Int(maxRenderbuffer) && height <= Int(maxRenderbuffer))
        else {
            offscreenUnavailableSignature = "\(width)x\(height)"
            logMPV("literal4K FBO unavailable size=\(width)x\(height) maxTexture=\(maxTexture) maxRenderbuffer=\(maxRenderbuffer) fallback=panel")
            return nil
        }
        // Drain stale errors so the checks below are ours (the
        // INVALID_ENUM history must not be misattributed).
        while glGetError() != GLenum(GL_NO_ERROR) {}
        var texture: GLuint = 0
        glGenTextures(1, &texture)
        glBindTexture(GLenum(GL_TEXTURE_2D), texture)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MIN_FILTER), GLint(GL_LINEAR))
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MAG_FILTER), GLint(GL_LINEAR))
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_WRAP_S), GLint(GL_CLAMP_TO_EDGE))
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_WRAP_T), GLint(GL_CLAMP_TO_EDGE))
        // Sized GL_RGBA8 internal format on GLES3 (unsized
        // GL_RGBA here is the INVALID_ENUM from 92c4166).
        glTexImage2D(
            GLenum(GL_TEXTURE_2D), 0, lunaGLRGBA8,
            GLsizei(width), GLsizei(height), 0,
            GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), nil
        )
        var framebuffer: GLuint = 0
        glGenFramebuffers(1, &framebuffer)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glFramebufferTexture2D(
            GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0),
            GLenum(GL_TEXTURE_2D), texture, 0
        )
        let status = glCheckFramebufferStatus(GLenum(GL_FRAMEBUFFER))
        let error = glGetError()
        guard status == GLenum(GL_FRAMEBUFFER_COMPLETE), error == GLenum(GL_NO_ERROR) else {
            offscreenUnavailableSignature = "\(width)x\(height)"
            logMPV("literal4K FBO failed size=\(width)x\(height) status=\(status) glError=\(error) fallback=panel")
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), 0)
            glDeleteFramebuffers(1, &framebuffer)
            glDeleteTextures(1, &texture)
            return nil
        }
        offscreenFramebuffer = framebuffer
        offscreenTexture = texture
        offscreenSize = size
        logMPV("literal4K FBO ready size=\(width)x\(height) format=rgba8")
        return framebuffer
    }

    /// Caller must have the GL context current (or accept the
    /// objects being released with the context).
    private func deleteOffscreenFramebuffer() {
        if offscreenFramebuffer != 0 {
            glDeleteFramebuffers(1, &offscreenFramebuffer)
            offscreenFramebuffer = 0
        }
        if offscreenTexture != 0 {
            glDeleteTextures(1, &offscreenTexture)
            offscreenTexture = 0
        }
        offscreenSize = .zero
    }

    private func renderOpenGLFrame(
        context: OpaquePointer,
        fbo: inout LunaMPVOpenGLFBO,
        flipY: inout Int32,
        reportSwap: Bool
    ) -> Int32 {
        let startedAt = CACurrentMediaTime()
        let result = withUnsafeMutablePointer(to: &fbo) { fboPointer in
            withUnsafeMutablePointer(to: &flipY) { flipPointer in
                openGLRenderParams[0] = mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: UnsafeMutableRawPointer(fboPointer))
                openGLRenderParams[1] = mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: UnsafeMutableRawPointer(flipPointer))
                openGLRenderParams[2] = mpv_render_param(type: MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, data: UnsafeMutableRawPointer(&blockForTargetTime))
                openGLRenderParams[3] = mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
                return openGLRenderParams.withUnsafeMutableBufferPointer { buffer -> Int32 in
                    guard let baseAddress = buffer.baseAddress else { return -1 }
                    return mpv_render_context_render(context, baseAddress)
                }
            }
        }
        if result < 0 {
            logMPV("OpenGL render failed \(result)")
        } else if reportSwap {
            mpv_render_context_report_swap(context)
        }
        let elapsed = CACurrentMediaTime() - startedAt
        let now = CACurrentMediaTime()
        if elapsed > 0.018, now - lastSlowOpenGLRenderLogAt > 2.0 {
            lastSlowOpenGLRenderLogAt = now
            logMPV("OpenGL render slow elapsedMs=\(String(format: "%.1f", elapsed * 1000)) mode=\(currentMode) nonblocking=\(blockForTargetTime == 0)")
        }
        return result
    }

    private func renderPiPFrame(force: Bool = false, immediate: Bool = false) {
        guard isRunning, !isStopping, currentMode == .pictureInPicture,
              let context = renderContext, let glContext else {
            if currentMode == .pictureInPicture {
                logMPV("PiP render skipped running=\(isRunning) stopping=\(isStopping) context=\(renderContext != nil)")
            }
            return
        }
        lastPiPRenderTime = CACurrentMediaTime()
        EAGLContext.setCurrent(glContext)
        let updateFlags = UInt32(mpv_render_context_update(context))
        EAGLContext.setCurrent(nil)
        let shouldForceRender = force || forcedPiPRenderCount > 0
        if shouldForceRender {
            forcedPiPRenderCount = max(0, forcedPiPRenderCount - 1)
        }
        if updateFlags & MPV_RENDER_UPDATE_FRAME.rawValue != 0 || shouldForceRender {
            if updateFlags & MPV_RENDER_UPDATE_FRAME.rawValue != 0 {
                pipFrameUpdateRenderCount += 1
            } else {
                pipForcedRenderCount += 1
            }
            let renderSize = currentPiPRenderSize()
            pipRenderRequestCount += 1
            if pipRenderRequestCount <= 5 || pipRenderRequestCount % 60 == 0 {
                logMPV("PiP render frame request count=\(pipRenderRequestCount) frameUpdates=\(pipFrameUpdateRenderCount) forced=\(pipForcedRenderCount) immediate=\(immediate) force=\(force) flags=\(updateFlags) size=\(String(format: "%.0fx%.0f", renderSize.width, renderSize.height)) \(pipDebugSnapshot())")
            }
            pipBridge.renderOpenGL(context: context, glContext: glContext, videoSize: renderSize, playbackPosition: cachedPosition) { [weak self] fbo, flipY in
                guard let self else { return -1 }
                return self.renderOpenGLFrame(context: context, fbo: &fbo, flipY: &flipY, reportSwap: true)
            }
        } else if pipRenderRequestCount <= 3 {
            logMPV("PiP render no frame update flags=\(updateFlags) force=\(force) forcedCount=\(forcedPiPRenderCount)")
        }
        if updateFlags > 0 {
            scheduleRender()
        }
    }

    private func handleEvent(_ event: mpv_event) {
        switch event.event_id {
        case MPV_EVENT_COMMAND_REPLY:
            guard event.reply_userdata != 0,
                  let reply = event.data?.assumingMemoryBound(to: mpv_event_command.self).pointee else { return }
            let generation = event.reply_userdata
            let error = event.error
            let playlistEntryID = lunaPlaylistEntryID(from: reply.result)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning, !self.isStopping,
                      UInt64(self.loadGeneration) == generation else { return }
                guard error >= 0 else {
                    self.setLoading(false)
                    self.delegate?.renderer(self, didFailWithError: "MPV rejected the media load command (\(error))")
                    return
                }
                self.expectedPlaybackPlaylistEntryID = playlistEntryID
            }
        case MPV_EVENT_START_FILE:
            activePlaybackPlaylistEntryID = event.data?.assumingMemoryBound(to: mpv_event_start_file.self).pointee.playlist_entry_id
            logMPV("event start-file gen=\(loadGeneration)")
            cachedPosition = 0
            cachedDuration = 0
            setLoading(true)
        case MPV_EVENT_VIDEO_RECONFIG:
            logMPV("event video-reconfig")
            refreshVideoState()
        case MPV_EVENT_FILE_LOADED:
            logMPV("event file-loaded gen=\(loadGeneration)")
            handleFileLoaded()
        case MPV_EVENT_END_FILE:
            if let end = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee {
                if end.reason == MPV_END_FILE_REASON_REDIRECT {
                    let previousID = end.playlist_entry_id
                    let replacementID = end.playlist_insert_num_entries == 1 ? end.playlist_insert_id : nil
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.isRunning, !self.isStopping,
                              self.expectedPlaybackPlaylistEntryID == previousID else { return }
                        self.expectedPlaybackPlaylistEntryID = replacementID
                        self.playbackEndGeneration = nil
                    }
                    return
                }
                if end.reason == MPV_END_FILE_REASON_EOF {
                    notifyPlaybackEnd(playlistEntryID: end.playlist_entry_id)
                }
            }
            logMPV("event end-file gen=\(loadGeneration) ready=\(isReadyToSeek) loading=\(isLoading) pos=\(String(format: "%.2f", cachedPosition)) dur=\(String(format: "%.2f", cachedDuration))")
            if !isReadyToSeek {
                var capturedMessage = lastPlaybackErrorMessage
                if capturedMessage == nil,
                   let end = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee,
                   end.error < 0,
                   let errorString = mpv_error_string(end.error) {
                    capturedMessage = "MPV error \(end.error): \(String(cString: errorString))"
                }
                let message = capturedMessage ?? "MPV ended before playback became ready"
                setLoading(false)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.delegate?.renderer(self, didFailWithError: message)
                }
            }
        case MPV_EVENT_PROPERTY_CHANGE:
            if let property = event.data?.assumingMemoryBound(to: mpv_event_property.self).pointee,
               let namePointer = property.name {
                let name = String(cString: namePointer)
                if name == "eof-reached", property.format == MPV_FORMAT_FLAG, let data = property.data {
                    let playlistEntryID = activePlaybackPlaylistEntryID
                    if data.assumingMemoryBound(to: Int32.self).pointee != 0 {
                        notifyPlaybackEnd(playlistEntryID: playlistEntryID)
                    } else {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, let playlistEntryID,
                                  playlistEntryID == self.expectedPlaybackPlaylistEntryID else { return }
                            self.playbackEndGeneration = nil
                        }
                    }
                } else {
                    refreshProperty(named: name)
                }
            }
        case MPV_EVENT_SHUTDOWN:
            logMPV("event shutdown")
        case MPV_EVENT_LOG_MESSAGE:
            if let logPointer = event.data?.assumingMemoryBound(to: mpv_event_log_message.self) {
                let component = logPointer.pointee.prefix.map { String(cString: $0) } ?? "unknown"
                let text = logPointer.pointee.text.map { String(cString: $0) } ?? ""
                let level = logPointer.pointee.level.map { String(cString: $0) } ?? "info"
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let lower = trimmed.lowercased()
                    if component.hasPrefix("vo/gpu"),
                       (lower.contains("shader") || lower.contains("compute")
                        || lower.contains("components")),
                       (lower.contains("fail") || lower.contains("error")
                        || lower.contains("unsupported") || lower.contains("could not")) {
                        // Shader compile/link failure: mpv presents
                        // the unwritten hooked texture as black
                        // while reporting success. Drop the shader
                        // for this stream immediately.
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.isRunning, !self.isStopping,
                                  self.blackFrameStepDownLevel == 0 else { return }
                            self.stepDownBlackFramePipeline(reason: "shader-log")
                        }
                    }
                    if lower.contains("tls") {
                        lastPlaybackErrorMessage = trimmed
                    } else if lower.contains("http error")
                        || lower.contains("failed to open")
                        || lower.contains("error opening")
                        || lower.contains("connection")
                        || lower.contains("timed out")
                        || lower.contains("timeout")
                        || lower.contains("reset by peer")
                        || lower.contains("unreachable")
                        || lower.contains("recognize file")
                        || lower.contains("no video")
                        || lower.contains("no audio")
                        || lower.contains("could not open codec")
                        || lower.contains("decoder")
                        || lower.contains("i/o error") {
                        if let existing = lastPlaybackErrorMessage, existing.lowercased().contains("tls") {
                            lastPlaybackErrorMessage = "\(existing) \(trimmed)"
                        } else {
                            lastPlaybackErrorMessage = trimmed
                        }
                    }
                    logMPV("mpv[\(component)] \(level): \(trimmed)")
                    trackHardwareDecodeFailureIfNeeded(component: component, message: trimmed, lowercasedMessage: lower)
                }
            }
        default:
            break
        }
    }

    private func trackHardwareDecodeFailureIfNeeded(component: String, message: String, lowercasedMessage lower: String) {
        guard isRunning, !isStopping else { return }
        guard lower.contains("hardware accelerator failed to decode picture")
            || lower.contains("error while decoding frame (hardware decoding)")
            || lower.contains("vt decoder cb: output image buffer is null")
            || lower.contains("no frame decoded") else {
            return
        }

        let now = Date()
        if let start = hardwareDecodeFailureWindowStart, now.timeIntervalSince(start) <= 5.0 {
            hardwareDecodeFailureCount += 1
        } else {
            hardwareDecodeFailureWindowStart = now
            hardwareDecodeFailureCount = 1
        }

        if hardwareDecodeFailureCount == 1 || hardwareDecodeFailureCount == 6 {
            logMPV("hardware decode failure observed count=\(hardwareDecodeFailureCount) component=\(component) message=\(shortText(message, limit: 140))")
        }
    }

    private func resetHardwareDecodeFailureTracking() {
        hardwareDecodeFailureWindowStart = nil
        hardwareDecodeFailureCount = 0
    }

    private func handleFileLoaded() {
        isReadyToSeek = true
        isAwaitingFileLoadedForCurrentLoad = false
        setLoading(isPausedForCache)
        refreshVideoState()
        let elapsed = currentLoadStartedAt.map { String(format: "%.2f", Date().timeIntervalSince($0)) } ?? "nil"
        logMPV("file loaded gen=\(loadGeneration) elapsed=\(elapsed)s duration=\(String(format: "%.2f", cachedDuration)) position=\(String(format: "%.2f", cachedPosition))")
        if let handle = mpv {
            let activeAudioOutput = getStringProperty(handle: handle, name: "current-ao") ?? "unavailable"
            let activeAudioCodec = getStringProperty(handle: handle, name: "audio-codec-name") ?? "unavailable"
            let effectivePassthrough = lunaMPVOptionsDecodingTrueHD(
                MPVDolbyPlaybackSettings(defaults: ProfileSettingsStore.active).options
            )["audio-spdif"] ?? "off"
            let decodedChannels = getStringProperty(handle: handle, name: "audio-params/hr-channels") ?? "unavailable"
            let decodedSampleRate = getStringProperty(handle: handle, name: "audio-params/samplerate") ?? "unavailable"
            logMPV("[MPVAudio] codec=\(activeAudioCodec) activeAO=\(activeAudioOutput) effectiveSPDIF=\(effectivePassthrough.isEmpty ? "off" : effectivePassthrough) decodedChannels=\(decodedChannels) decodedSampleRate=\(decodedSampleRate) preferredOrder=\(PlaybackAudioOutputPolicy.driverList)")
        }
        logTrackSummaryIfChanged(reason: "file-loaded")
        startForegroundDisplayLink(reason: "file-loaded")
        if let initialSeek = pendingInitialSeek {
            logMPV("applying pending initial seek \(String(format: "%.2f", initialSeek))s")
            seek(to: initialSeek)
            pendingInitialSeek = nil
        }
        scheduleRender()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.renderer(self, didBecomeReadyToSeek: true)
            self.delegate?.rendererDidChangeTracks(self)
        }
    }

    private func processEvents() {
        eventQueueGroup.enter()
        let group = eventQueueGroup
        eventQueue.async { [weak self] in
            defer { group.leave() }
            guard let self else { return }
            while !self.isStopping {
                guard let handle = self.mpv else { return }
                guard let eventPointer = mpv_wait_event(handle, 0) else { return }
                let event = eventPointer.pointee
                if event.event_id == MPV_EVENT_NONE { break }
                self.handleEvent(event)
                if event.event_id == MPV_EVENT_SHUTDOWN { break }
            }
        }
    }

    private func refreshVideoState() {
        guard let handle = mpv else { return }
        var width: Int64 = 0
        var height: Int64 = 0
        getProperty(handle: handle, name: "dwidth", format: MPV_FORMAT_INT64, value: &width)
        getProperty(handle: handle, name: "dheight", format: MPV_FORMAT_INT64, value: &height)
        updateVideoSize(width: Int(width), height: Int(height))
        let cachedVideoSize = currentVideoSize()
        logMPV("video state width=\(width) height=\(height) cached=\(String(format: "%.0fx%.0f", cachedVideoSize.width, cachedVideoSize.height)) glBounds=\(String(format: "%.0fx%.0f", glView.bounds.width, glView.bounds.height)) drawable=\(glView.drawableWidth)x\(glView.drawableHeight)")
        applyLegacyUpscaling()
        if width <= 0 || height <= 0 {
            restoreSelectedVideoTrack(reason: "zero-video-size-\(currentMode)")
        }
        scheduleRender()
    }

    private func currentPiPRenderSize() -> CGSize {
        let videoSize = currentVideoSize()
        if videoSize.width > 0, videoSize.height > 0 {
            return videoSize
        }

        if glView.drawableWidth > 0, glView.drawableHeight > 0 {
            let drawableSize = CGSize(width: CGFloat(glView.drawableWidth), height: CGFloat(glView.drawableHeight))
            logMPV("PiP render using GL drawable fallback size=\(String(format: "%.0fx%.0f", drawableSize.width, drawableSize.height))")
            return drawableSize
        }

        let viewSize = glView.bounds.size
        if viewSize.width > 0, viewSize.height > 0 {
            logMPV("PiP render using GL bounds fallback size=\(String(format: "%.0fx%.0f", viewSize.width, viewSize.height))")
            return viewSize
        }

        let layerSize = displayLayer.bounds.size
        if layerSize.width > 0, layerSize.height > 0 {
            let fallbackScale = UIScreen.main.nativeScale > 0 ? UIScreen.main.nativeScale : UIScreen.main.scale
            let layerScale = displayLayer.contentsScale > 1 ? displayLayer.contentsScale : fallbackScale
            let scaledLayerSize = CGSize(width: layerSize.width * layerScale, height: layerSize.height * layerScale)
            logMPV("PiP render using displayLayer fallback size=\(String(format: "%.0fx%.0f", scaledLayerSize.width, scaledLayerSize.height)) scale=\(String(format: "%.2f", layerScale))")
            return scaledLayerSize
        }

        logMPV("PiP render using default fallback size=1920x1080")
        return CGSize(width: 1920, height: 1080)
    }

    private func notifyPlaybackEnd(playlistEntryID: Int64?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isStopping, self.isRunning,
                  self.isReadyToSeek, !self.isAwaitingFileLoadedForCurrentLoad,
                  let playlistEntryID, playlistEntryID == self.expectedPlaybackPlaylistEntryID,
                  self.playbackEndGeneration != self.loadGeneration,
                  let handle = self.mpv else { return }
            var playlistCount: Int64 = 0
            guard self.getProperty(handle: handle, name: "playlist-count", format: MPV_FORMAT_INT64, value: &playlistCount) >= 0,
                  playlistCount == 1 else { return }
            self.playbackEndGeneration = self.loadGeneration
            self.delegate?.rendererDidReachEnd(self)
        }
    }

    private func refreshProperty(named name: String) {
        guard let handle = mpv else { return }
        switch name {
        case "duration":
            var value = Double(0)
            if getProperty(handle: handle, name: name, format: MPV_FORMAT_DOUBLE, value: &value) >= 0 {
                cachedDuration = max(0, value)
                if cachedDuration > 0, abs(cachedDuration - lastDurationLogValue) > 5 {
                    lastDurationLogValue = cachedDuration
                    logMPV("duration updated \(String(format: "%.2f", cachedDuration))s")
                }
                publishProgress()
            }
        case "time-pos":
            var value = Double(0)
            if getProperty(handle: handle, name: name, format: MPV_FORMAT_DOUBLE, value: &value) >= 0 {
                cachedPosition = max(0, value)
                let bucket = Int(cachedPosition / 10.0)
                if bucket != lastProgressLogBucket {
                    lastProgressLogBucket = bucket
                    logMPV("progress position=\(String(format: "%.2f", cachedPosition)) duration=\(String(format: "%.2f", cachedDuration)) loading=\(isLoading) ready=\(isReadyToSeek) paused=\(isPaused)")
                }
                publishProgress()
            }
        case "dwidth", "dheight":
            refreshVideoState()
        case "pause":
            var flag: Int32 = 0
            if getProperty(handle: handle, name: name, format: MPV_FORMAT_FLAG, value: &flag) >= 0 {
                let newPaused = flag != 0
                if newPaused != isPaused {
                    isPaused = newPaused
                    logMPV("pause changed isPaused=\(newPaused)")
                    if newPaused {
                        stopForegroundDisplayLink(reason: "paused")
                    } else {
                        startForegroundDisplayLink(reason: "unpaused")
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.delegate?.renderer(self, didChangePause: newPaused)
                    }
                }
            }
        case "paused-for-cache":
            var flag: Int32 = 0
            if getProperty(handle: handle, name: name, format: MPV_FORMAT_FLAG, value: &flag) >= 0 {
                let newPausedForCache = flag != 0
                if newPausedForCache != isPausedForCache {
                    isPausedForCache = newPausedForCache
                    logMPV("cache buffering changed pausedForCache=\(newPausedForCache) \(cacheDiagnosticsSnapshot())")
                    if newPausedForCache {
                        setLoading(true)
                    } else if isReadyToSeek {
                        setLoading(false)
                    }
                }
            }
        case "sid":
            let current = getCurrentSubtitleTrackId()
            logMPV("subtitle track changed sid=\(current)")
            logTrackSummaryIfChanged(reason: "sid")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.renderer(self, subtitleTrackDidChange: current)
                self.delegate?.rendererDidChangeTracks(self)
            }
        case "aid", "track-list":
            logTrackSummaryIfChanged(reason: name)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.rendererDidChangeTracks(self)
            }
        default:
            break
        }
    }

    private func publishProgress() {
        guard !isAwaitingFileLoadedForCurrentLoad else { return }
        let position = cachedPosition
        let duration = cachedDuration
        let generation = loadGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.loadGeneration == generation,
                  !self.isAwaitingFileLoadedForCurrentLoad else { return }
            self.delegate?.renderer(self, didUpdatePosition: position, duration: duration)
        }
    }

    private func setLoading(_ loading: Bool) {
        guard isLoading != loading else { return }
        isLoading = loading
        logMPV("loading changed \(loading)")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.renderer(self, didChangeLoading: loading)
        }
    }

    private func updateVideoSize(width: Int, height: Int, allowZero: Bool = false) {
        guard (width > 0 && height > 0) || allowZero else { return }
        let size = CGSize(width: max(width, 0), height: max(height, 0))
        stateQueue.sync(flags: .barrier) {
            self.videoSize = size
        }
    }

    private func currentVideoSize() -> CGSize {
        stateQueue.sync { videoSize }
    }

    private func ensureAudioSessionActive() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormAudio)
            try session.setActive(true)
            lunaApplyPreferredOutputChannels(log: { [weak self] in self?.logMPV($0) })
            LunaAudioRouteWatcher.shared.ensureInstalled()
        } catch {
            logMPV("failed to activate AVAudioSession: \(error)")
        }
    }

    private func setOption(name: String, value: String) {
        guard let handle = mpv else { return }
        let status = value.withCString { valuePointer in
            name.withCString { namePointer in
                mpv_set_option_string(handle, namePointer, valuePointer)
            }
        }
        if status < 0 {
            logMPV("failed to set option \(name)=\(redactIfSensitive(name: name, value: value)) status=\(status)")
        }
    }

    private func setProperty(name: String, value: String) {
        guard let handle = mpv else { return }
        let status = value.withCString { valuePointer in
            name.withCString { namePointer in
                mpv_set_property_string(handle, namePointer, valuePointer)
            }
        }
        if status < 0 {
            logMPV("failed to set property \(name)=\(redactIfSensitive(name: name, value: value)) status=\(status)")
        }
    }

    /// Upscaling for the shipping OpenGL renderer (the gpu-next
    /// bridge is not compiled in): per-category target (anime /
    /// TV & movies, both default 4K), ArtCNN for animation and
    /// FSR for live action via the bundled licensed shaders,
    /// Lanczos scalers, deband, and additional enhancement
    /// (antiring + tuned deband). Upscale-to-4K renders into a
    /// literal 3840x2160-box offscreen FBO supersampled down to
    /// the panel (desiredOffscreenRenderSize); already-4K and
    /// HDR>1080p sources skip the shader; serious/critical
    /// thermal pressure steps down.
    var legacyUpscalingSummary: String {
        let mode = contentIsAnimation
            ? Settings.shared.mpvAnimeUpscalingMode
            : Settings.shared.mpvLiveUpscalingMode
        if mode == .off { return "Off" }
        let neural = legacyNeuralUpscaler(mode: mode)
        let category = contentIsAnimation ? "Anime" : "TV & Movies"
        var summary = neural == .off
            ? "\(category) \(mode.displayName) \u{00B7} Lanczos"
            : "\(category) \(mode.displayName) \u{00B7} \(neural.displayName)"
        if let render = legacyUpscaledRenderSize {
            summary += " \u{2192} \(Int(render.width))\u{00D7}\(Int(render.height))"
        }
        return summary
    }

    /// Actual render size for the overlay Resolution row: the
    /// last size a frame really rendered at (3840x2160-box FBO
    /// when literal 4K is active), else the desired 4K target,
    /// else the panel-fitted size. Never claims 4K the FBO did
    /// not reach; nil when not upscaling beyond the source.
    var legacyUpscaledRenderSize: CGSize? {
        let size = currentVideoSize()
        guard size.width > 0, size.height > 0 else { return nil }
        if lastActualRenderSize.width > size.width + 1,
           lastActualRenderSize.height > size.height + 1 {
            return lastActualRenderSize
        }
        if let target = desiredOffscreenRenderSize() {
            return target
        }
        guard glView.drawableWidth > 0, glView.drawableHeight > 0 else { return nil }
        let fitted = aspectFitSize(
            contentSize: size,
            in: CGSize(width: CGFloat(glView.drawableWidth),
                       height: CGFloat(glView.drawableHeight))
        )
        guard fitted.width > size.width + 1, fitted.height > size.height + 1 else { return nil }
        return fitted
    }

    private func legacyNeuralUpscaler(mode: MPVUpscalingMode) -> MPVNeuralUpscaler {
        if blackFrameStepDownLevel >= 1 { return .off }
        let size = currentVideoSize()
        if lastKnownOverlayIsHDR, size.height > 1080 { return .off }
        let thermal = ProcessInfo.processInfo.thermalState
        return MPVScalerPolicy.eligibleInlineNeuralUpscaler(
            selected: Settings.shared.mpvNeuralUpscaler,
            mode: mode,
            isAnimation: contentIsAnimation,
            supportsConvolutional: MPVUserShaderLibrary.supportsConvolutionalUpscalers,
            isLowHeat: false,
            isThermallyReduced: thermal == .serious || thermal == .critical,
            sourceHeight: Int(size.height.rounded())
        )
    }

    func applyLegacyUpscaling() {
        guard isRunning, let handle = mpv else { return }
        let mode = contentIsAnimation
            ? Settings.shared.mpvAnimeUpscalingMode
            : Settings.shared.mpvLiveUpscalingMode
        let size = currentVideoSize()
        let neural = legacyNeuralUpscaler(mode: mode)
        var scalers = MPVScalerPolicy.inlineScalers(
            mode: mode,
            neuralActive: neural != .off,
            isPad: UIDevice.current.userInterfaceIdiom == .pad,
            isLowHeat: false,
            sourceHeight: Int(size.height.rounded())
        )
        if blackFrameStepDownLevel >= 3 {
            scalers = MPVScalerSelection(scale: "bilinear", cscale: "bilinear", dscale: "mitchell", deband: "no", qualityScaling: false)
        }
        let thermal = ProcessInfo.processInfo.thermalState
        let enhancement = Settings.shared.mpvAdditionalUpscalingEnabled
            && scalers.qualityScaling
            && thermal != .serious && thermal != .critical
        let shaderPath = MPVUserShaderLibrary.shaderPath(for: neural)
        let signature = "\(blackFrameStepDownLevel)/\(mode.rawValue)/\(contentIsAnimation)/\(scalers.scale)/\(scalers.cscale)/\(scalers.deband)/\(enhancement)/\(shaderPath ?? "none")/\(Int(size.width.rounded()))x\(Int(size.height.rounded()))/\(thermal.rawValue)"
        guard signature != lastLegacyUpscalingSignature else { return }
        lastLegacyUpscalingSignature = signature
        lastAppliedNeuralUpscaler = neural
        // Pipeline changed: re-prove the picture is visible.
        blackFrameConfirmedVisible = false
        blackFrameSampleCount = 0
        let quality = scalers.qualityScaling ? "yes" : "no"
        setProperty(name: "scale", value: scalers.scale)
        setProperty(name: "cscale", value: scalers.cscale)
        setProperty(name: "dscale", value: scalers.dscale)
        setProperty(name: "deband", value: scalers.deband)
        setProperty(name: "sigmoid-upscaling", value: quality)
        setProperty(name: "correct-downscaling", value: quality)
        setProperty(name: "linear-downscaling", value: quality)
        setProperty(name: "scale-antiring", value: enhancement ? "0.8" : "0")
        setProperty(name: "cscale-antiring", value: enhancement ? "0.8" : "0")
        setProperty(name: "deband-iterations", value: enhancement ? "2" : "1")
        setProperty(name: "deband-threshold", value: enhancement ? "48" : "32")
        setProperty(name: "deband-range", value: enhancement ? "20" : "16")
        setProperty(name: "deband-grain", value: enhancement ? "8" : "0")
        if let shaderPath {
            command(handle, ["change-list", "glsl-shaders", "set", shaderPath])
        } else {
            command(handle, ["change-list", "glsl-shaders", "clr", ""])
        }
        let target = desiredOffscreenRenderSize()
        logMPV("upscaling category=\(contentIsAnimation ? "anime" : "live") mode=\(mode.rawValue) neural=\(neural.rawValue) scale=\(scalers.scale) cscale=\(scalers.cscale) deband=\(scalers.deband) enhance=\(enhancement) src=\(Int(size.width.rounded()))x\(Int(size.height.rounded())) renderTarget=\(target.map { "\(Int($0.width))x\(Int($0.height))" } ?? "panel") thermal=\(thermal.rawValue)")
        // Repaint at the new scaler/target even when paused.
        needsFrameAtFinalSize = true
        requestRenderBurst(reason: "upscaling-change", count: 3, interval: 0.06)
    }

    private func clearProperty(name: String) {
        guard let handle = mpv else { return }
        let status = name.withCString { namePointer in
            mpv_set_property(handle, namePointer, MPV_FORMAT_NONE, nil)
        }
        if status < 0 {
            logMPV("failed to clear property \(name) status=\(status)")
        }
    }

    private func updateHTTPHeaders(_ headers: [String: String]?) {
        guard let headers, !headers.isEmpty else {
            logMPV("clearing HTTP headers")
            clearProperty(name: "http-header-fields")
            return
        }

        let headerString = headers
            .filter { !$0.key.isEmpty && !$0.value.isEmpty }
            .map { key, value in "\(key): \(value)" }
            .joined(separator: "\r\n")

        if headerString.isEmpty {
            logMPV("HTTP header update had no usable values; clearing")
            clearProperty(name: "http-header-fields")
        } else {
            logMPV("applying MPV raw HTTP headers count=\(headers.count) keys=[\(headers.keys.sorted().joined(separator: ","))]")
            setProperty(name: "http-header-fields", value: headerString)
        }
    }

    private func apply(commands: [[String]], on handle: OpaquePointer) {
        for command in commands where !command.isEmpty {
            self.command(handle, command)
        }
    }

    @discardableResult
    private func command(_ handle: OpaquePointer, _ args: [String]) -> Int32 {
        guard !args.isEmpty else { return 0 }
        logMPV("command \(sanitizedCommand(args))")
        let status = withCStringArray(args) { pointer in
            mpv_command_async(handle, 0, pointer)
        }
        if status < 0 {
            logMPV("command failed status=\(status) command=\(sanitizedCommand(args))")
        }
        return status
    }

    private func getStringProperty(handle: OpaquePointer, name: String) -> String? {
        var result: String?
        name.withCString { pointer in
            if let cString = mpv_get_property_string(handle, pointer) {
                result = String(cString: cString)
                mpv_free(cString)
            }
        }
        return result
    }

    @discardableResult
    private func getProperty<T>(handle: OpaquePointer, name: String, format: mpv_format, value: inout T) -> Int32 {
        name.withCString { pointer in
            withUnsafeMutablePointer(to: &value) { mutablePointer in
                mpv_get_property(handle, pointer, format, mutablePointer)
            }
        }
    }

    private func scheduleLoadWatchdog(generation: Int, delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self,
                  self.isRunning,
                  !self.isStopping,
                  self.loadGeneration == generation,
                  self.isLoading,
                  !self.isReadyToSeek else {
                return
            }

            let elapsed = self.currentLoadStartedAt.map { String(format: "%.2f", Date().timeIntervalSince($0)) } ?? "nil"
            let videoSize = self.currentVideoSize()
            let coreIdle = self.mpv.flatMap { self.getStringProperty(handle: $0, name: "core-idle") } ?? "nil"
            let idleActive = self.mpv.flatMap { self.getStringProperty(handle: $0, name: "idle-active") } ?? "nil"
            let streamOpen = self.mpv.flatMap { self.getStringProperty(handle: $0, name: "stream-open-filename") } ?? "nil"
            let path = self.mpv.flatMap { self.getStringProperty(handle: $0, name: "path") } ?? "nil"
            let pausedForCache = self.mpv.flatMap { self.getStringProperty(handle: $0, name: "paused-for-cache") } ?? "nil"
            let cacheState = self.mpv.flatMap { self.getStringProperty(handle: $0, name: "cache-buffering-state") } ?? "nil"
            self.logMPV("startup watchdog gen=\(generation) delay=\(String(format: "%.0f", delay))s elapsed=\(elapsed)s loading=\(self.isLoading) ready=\(self.isReadyToSeek) paused=\(self.isPaused) pausedForCache=\(pausedForCache) cache=\(cacheState) pos=\(String(format: "%.2f", self.cachedPosition)) dur=\(String(format: "%.2f", self.cachedDuration)) video=\(String(format: "%.0fx%.0f", videoSize.width, videoSize.height)) glBounds=\(String(format: "%.0fx%.0f", self.glView.bounds.width, self.glView.bounds.height)) coreIdle=\(coreIdle) idleActive=\(idleActive) streamOpen=\(self.shortText(streamOpen, limit: 120)) path=\(self.shortText(path, limit: 120)) url=\(self.currentURL.map { self.describe(url: $0) } ?? "nil")")
            if let handle = self.mpv {
                mpv_wakeup(handle)
            }
            self.scheduleRender()
            if delay >= 8, coreIdle == "yes", idleActive == "yes" {
                self.logMPV("startup watchdog declaring stalled load gen=\(generation); mpv stayed idle after loadfile")
                self.setLoading(false)
                self.delegate?.renderer(self, didFailWithError: "MPV stayed idle after the stream was submitted")
            }
        }
    }

    private func rememberSelectedVideoTrack(reason: String) {
        let tracks = fetchTrackList()
        if let selected = tracks.first(where: { $0.type == "video" && $0.selected })?.id {
            selectedVideoTrackID = selected
            logMPV("remembered selected video track id=\(selected) reason=\(reason)")
            return
        }

        guard selectedVideoTrackID == nil,
              let fallback = tracks.first(where: { $0.type == "video" })?.id else {
            return
        }
        selectedVideoTrackID = fallback
        logMPV("remembered fallback video track id=\(fallback) reason=\(reason)")
    }

    private func restoreSelectedVideoTrack(reason: String) {
        guard mpv != nil else { return }
        let tracks = fetchTrackList()
        let videoTrackIDs = tracks.filter { $0.type == "video" }.map(\.id)
        guard !videoTrackIDs.isEmpty else { return }

        let target = selectedVideoTrackID.flatMap { videoTrackIDs.contains($0) ? $0 : nil } ?? videoTrackIDs[0]
        if tracks.contains(where: { $0.type == "video" && $0.id == target && $0.selected }) {
            return
        }

        selectedVideoTrackID = target
        logMPV("restoring video track id=\(target) reason=\(reason)")
        setProperty(name: "vid", value: "\(target)")
    }

    private func logTrackSummaryIfChanged(reason: String) {
        let tracks = fetchTrackList()
        let videoCount = tracks.filter { $0.type == "video" }.count
        let selectedVideo = tracks.first(where: { $0.type == "video" && $0.selected })?.id
        if let selectedVideo {
            selectedVideoTrackID = selectedVideo
        }
        let audioCount = tracks.filter { $0.type == "audio" }.count
        let subtitleCount = tracks.filter { $0.type == "sub" }.count
        let selectedAudio = tracks.first(where: { $0.type == "audio" && $0.selected })?.id ?? -1
        let selectedSubtitle = tracks.first(where: { $0.type == "sub" && $0.selected })?.id ?? -1
        let preview = tracks.prefix(8).map { track -> String in
            let selected = track.selected ? "*" : ""
            let codec = track.codec.isEmpty ? "unknown" : track.codec
            let flags = [
                track.external ? "external" : nil,
                track.defaultTrack ? "default" : nil,
                track.forced ? "forced" : nil
            ]
            .compactMap { $0 }
            .joined(separator: ",")
            let flagText = flags.isEmpty ? "" : "[\(flags)]"
            let profileText = track.codecProfile.isEmpty ? "" : "/\(track.codecProfile)"
            return "\(track.type)#\(track.id)\(selected):\(track.title){\(codec)\(profileText)}\(flagText)"
        }.joined(separator: "|")
        let summary = "video=\(videoCount) selectedVideo=\(selectedVideo ?? -1) audio=\(audioCount) selectedAudio=\(selectedAudio) subs=\(subtitleCount) selectedSub=\(selectedSubtitle) preview=\(preview)"
        guard summary != lastTrackSummary else { return }
        lastTrackSummary = summary
        logMPV("tracks changed reason=\(reason) \(summary)")
        if currentMode == .pictureInPicture, selectedVideo == nil {
            restoreSelectedVideoTrack(reason: "track-list-\(reason)")
        }
    }

    private func cacheDiagnosticsSnapshot() -> String {
        guard let handle = mpv else { return "mpv=nil" }
        let buffering = getStringProperty(handle: handle, name: "cache-buffering-state") ?? "nil"
        let duration = getStringProperty(handle: handle, name: "demuxer-cache-duration") ?? "nil"
        let speed = getStringProperty(handle: handle, name: "cache-speed") ?? "nil"
        let idle = getStringProperty(handle: handle, name: "demuxer-cache-idle") ?? "nil"
        return "cachePercent=\(buffering) cacheDuration=\(duration) cacheSpeed=\(speed) demuxerIdle=\(idle)"
    }

    private func describe(url: URL) -> String {
        if url.isFileURL {
            return "file://\(url.lastPathComponent)"
        }

        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return shortText(url.absoluteString, limit: 180)
        }
        if components.query != nil {
            components.query = "<query>"
        }
        return shortText(components.string ?? url.absoluteString, limit: 180)
    }

    private func sanitizedCommand(_ args: [String]) -> String {
        args.enumerated().map { index, arg in
            if index == 1, args.first == "loadfile", let url = URL(string: arg) {
                return describe(url: url)
            }
            if arg.contains("\r\n") || arg.localizedCaseInsensitiveContains("cookie:") || arg.localizedCaseInsensitiveContains("authorization:") {
                return "<redacted>"
            }
            return shortText(arg, limit: 120)
        }
        .joined(separator: " ")
    }

    private func redactIfSensitive(name: String, value: String) -> String {
        if name == "http-header-fields" {
            return "<\(value.components(separatedBy: "\r\n").count) headers>"
        }
        return shortText(value, limit: 120)
    }

    private func shortText(_ value: String, limit: Int) -> String {
        guard value.count > limit else { return value }
        return String(value.prefix(limit)) + "..."
    }

    @inline(__always)
    private func withCStringArray<R>(_ args: [String], body: (UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> R) -> R {
        var cStrings = [UnsafeMutablePointer<CChar>?]()
        cStrings.reserveCapacity(args.count + 1)
        for arg in args {
            cStrings.append(strdup(arg))
        }
        cStrings.append(nil)
        defer {
            for pointer in cStrings where pointer != nil {
                free(pointer)
            }
        }

        return cStrings.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buffer.count) { rebound in
                body(UnsafeMutablePointer(mutating: rebound))
            }
        }
    }

    private func fetchTrackList() -> [MPVTrackInfo] {
        guard let handle = mpv else { return [] }

        var node = mpv_node()
        let status = "track-list".withCString { pointer in
            mpv_get_property(handle, pointer, MPV_FORMAT_NODE, &node)
        }
        guard status >= 0 else { return [] }
        defer { mpv_free_node_contents(&node) }

        guard node.format == MPV_FORMAT_NODE_ARRAY, let list = node.u.list else { return [] }

        var tracks: [MPVTrackInfo] = []
        tracks.reserveCapacity(Int(list.pointee.num))

        for index in 0..<Int(list.pointee.num) {
            let item = list.pointee.values[index]
            guard item.format == MPV_FORMAT_NODE_MAP, let map = item.u.list else { continue }

            var id = -1
            var type = ""
            var title = ""
            var lang = ""
            var codec = ""
            var codecProfile = ""
            var dolbyVisionProfile = 0
            var dolbyVisionLevel = 0
            var audioChannelLayout = ""
            var audioChannelCount = 0
            var external = false
            var defaultTrack = false
            var forced = false
            var selected = false

            for entryIndex in 0..<Int(map.pointee.num) {
                guard let keyPointer = map.pointee.keys[entryIndex] else { continue }
                let key = String(cString: keyPointer)
                let value = map.pointee.values[entryIndex]

                switch key {
                case "id":
                    if value.format == MPV_FORMAT_INT64 {
                        id = Int(value.u.int64)
                    }
                case "type":
                    if value.format == MPV_FORMAT_STRING, let cString = value.u.string {
                        type = String(cString: cString)
                    }
                case "title":
                    if value.format == MPV_FORMAT_STRING, let cString = value.u.string {
                        title = String(cString: cString)
                    }
                case "lang":
                    if value.format == MPV_FORMAT_STRING, let cString = value.u.string {
                        lang = String(cString: cString)
                    }
                case "codec":
                    if value.format == MPV_FORMAT_STRING, let cString = value.u.string {
                        codec = String(cString: cString)
                    }
                case "codec-profile":
                    if value.format == MPV_FORMAT_STRING, let cString = value.u.string {
                        codecProfile = String(cString: cString)
                    }
                case "dolby-vision-profile":
                    if value.format == MPV_FORMAT_INT64 {
                        dolbyVisionProfile = Int(clamping: value.u.int64)
                    } else if value.format == MPV_FORMAT_STRING, let cString = value.u.string {
                        dolbyVisionProfile = Int(String(cString: cString)) ?? 0
                    }
                case "dolby-vision-level":
                    if value.format == MPV_FORMAT_INT64 {
                        dolbyVisionLevel = Int(clamping: value.u.int64)
                    } else if value.format == MPV_FORMAT_STRING, let cString = value.u.string {
                        dolbyVisionLevel = Int(String(cString: cString)) ?? 0
                    }
                case "demux-channels":
                    if value.format == MPV_FORMAT_STRING, let cString = value.u.string {
                        audioChannelLayout = String(cString: cString)
                    }
                case "demux-channel-count":
                    if value.format == MPV_FORMAT_INT64 {
                        audioChannelCount = Int(clamping: value.u.int64)
                    }
                case "external":
                    if value.format == MPV_FORMAT_FLAG {
                        external = value.u.flag != 0
                    }
                case "default":
                    if value.format == MPV_FORMAT_FLAG {
                        defaultTrack = value.u.flag != 0
                    }
                case "forced":
                    if value.format == MPV_FORMAT_FLAG {
                        forced = value.u.flag != 0
                    }
                case "selected":
                    if value.format == MPV_FORMAT_FLAG {
                        selected = value.u.flag != 0
                    }
                default:
                    break
                }
            }

            guard id >= 0, !type.isEmpty else { continue }
            tracks.append(MPVTrackInfo(
                id: id,
                type: type,
                title: type == "audio" ? TrueHDAudioPolicy.trackLabel(
                    existingLabel: PlaybackAudioTrackLabel.title(
                        id: id, title: title, language: lang, codec: codec,
                        channelLayout: audioChannelLayout, channelCount: audioChannelCount,
                        codecProfile: codecProfile
                    ),
                    codec: codec,
                    codecProfile: codecProfile
                ) : type == "sub" ? PlaybackSubtitleTrackLabel.title(
                    id: id, title: title, language: lang, isForced: forced, isExternal: external
                ) : displayTitle(title: title, lang: lang, fallbackId: id),
                sourceTitle: title,
                lang: lang,
                codec: codec,
                codecProfile: codecProfile,
                dolbyVisionProfile: dolbyVisionProfile,
                dolbyVisionLevel: dolbyVisionLevel,
                external: external,
                defaultTrack: defaultTrack,
                forced: forced,
                selected: selected
            ))
        }

        return tracks
    }

    private func displayTitle(title: String, lang: String, fallbackId: Int) -> String {
        if !title.isEmpty {
            if !lang.isEmpty {
                let lowerTitle = title.lowercased()
                let langName = languageName(for: lang)
                if !lowerTitle.contains(lang.lowercased()), !langName.isEmpty, !lowerTitle.contains(langName.lowercased()) {
                    return "\(title) (\(lang))"
                }
            }
            return title
        }

        if !lang.isEmpty {
            let langName = languageName(for: lang)
            return langName.isEmpty ? lang.uppercased() : langName
        }

        return "Track \(fallbackId)"
    }

    private func languageName(for code: String) -> String {
        switch code.lowercased() {
        case "jpn", "ja", "jp": return "Japanese"
        case "eng", "en", "us", "uk": return "English"
        case "spa", "es", "esp": return "Spanish"
        case "fre", "fra", "fr": return "French"
        case "ger", "deu", "de": return "German"
        case "ita", "it": return "Italian"
        case "por", "pt": return "Portuguese"
        case "rus", "ru": return "Russian"
        case "chi", "zho", "zh": return "Chinese"
        case "kor", "ko": return "Korean"
        default: return ""
        }
    }

    private func getTrackIdProperty(_ name: String) -> Int {
        guard let handle = mpv else { return -1 }
        if let value = getStringProperty(handle: handle, name: name) {
            let lower = value.lowercased()
            if lower == "no" || lower == "auto" {
                return -1
            }
            if let intValue = Int(value) {
                return intValue
            }
        }

        var id: Int64 = -1
        let status = getProperty(handle: handle, name: name, format: MPV_FORMAT_INT64, value: &id)
        return status >= 0 ? Int(id) : -1
    }

    func play() {
        logMPV("play requested")
        ensureAudioSessionActive()
        startForegroundDisplayLink(reason: "play")
        setProperty(name: "pause", value: "no")
        requestRenderBurst(reason: "play", count: 4, interval: 0.08)
    }

    func pausePlayback() {
        logMPV("pause requested")
        stopForegroundDisplayLink(reason: "pause-request")
        setProperty(name: "pause", value: "yes")
    }

    func togglePause() {
        isPaused ? play() : pausePlayback()
    }

    func seek(to seconds: Double) {
        guard let handle = mpv else { return }
        command(handle, ["seek", String(max(0, seconds)), "absolute", "exact"])
        requestRenderBurst(reason: "seek-absolute", count: 3, interval: 0.06)
    }

    func seek(by seconds: Double) {
        guard let handle = mpv else { return }
        command(handle, ["seek", String(seconds), "relative", "exact"])
        requestRenderBurst(reason: "seek-relative", count: 3, interval: 0.06)
    }

    func setSpeed(_ speed: Double) {
        let clampedSpeed = min(max(speed, 0.25), 3.0)
        logMPV("setSpeed requested=\(String(format: "%.2f", speed)) clamped=\(String(format: "%.2f", clampedSpeed))")
        setProperty(name: "speed", value: String(clampedSpeed))
        requestRenderBurst(reason: "speed-\(String(format: "%.2f", clampedSpeed))", count: 2, interval: 0.08)
    }

    func getSpeed() -> Double {
        guard let handle = mpv else { return 1.0 }
        var speed = Double(1.0)
        getProperty(handle: handle, name: "speed", format: MPV_FORMAT_DOUBLE, value: &speed)
        return speed
    }

    func getAudioTracksDetailed() -> [(Int, String, String)] {
        fetchTrackList()
            .filter { $0.type == "audio" }
            .map { ($0.id, $0.title, $0.lang) }
    }

    func getAudioTracks() -> [(Int, String)] {
        getAudioTracksDetailed().map { ($0.0, $0.1) }
    }

    func getCurrentAudioTrackId() -> Int {
        let id = getTrackIdProperty("aid")
        if id >= 0 { return id }
        return fetchTrackList().first(where: { $0.type == "audio" && $0.selected })?.id ?? -1
    }

    func setAudioTrack(id: Int) {
        logMPV("setAudioTrack id=\(id)")
        setProperty(name: "aid", value: String(id))
    }

    func applyAudioFilterChain(_ chain: String) {
        logMPV("applyAudioFilterChain \(chain.isEmpty ? "(cleared)" : chain)")
        setProperty(name: "af", value: chain)
    }

    func getSubtitleTracks() -> [(Int, String)] {
        fetchTrackList()
            .filter { $0.type == "sub" }
            .map { ($0.id, $0.title) }
    }

    func getSubtitleTracksDetailed() -> [(Int, String, String, Bool)] {
        fetchTrackList()
            .filter { $0.type == "sub" }
            .map { ($0.id, $0.title, $0.codec, $0.external) }
    }

    func getSubtitleTrackDiagnostics() -> [PlayerSubtitleTrackDiagnostic] {
        fetchTrackList().filter { $0.type == "sub" }.map {
            PlayerSubtitleTrackDiagnostic(
                id: $0.id, displayName: $0.title, sourceTitle: $0.sourceTitle,
                language: $0.lang, codec: $0.codec, external: $0.external,
                defaultTrack: $0.defaultTrack, forced: $0.forced, selected: $0.selected
            )
        }
    }

    func getCurrentSubtitleTrackId() -> Int {
        let id = getTrackIdProperty("sid")
        if id >= 0 { return id }
        return fetchTrackList().first(where: { $0.type == "sub" && $0.selected })?.id ?? -1
    }

    func setSubtitleTrack(id: Int) {
        logMPV("setSubtitleTrack id=\(id)")
        setProperty(name: "sid", value: String(id))
        setProperty(name: "sub-visibility", value: "yes")
    }

    func disableSubtitles() {
        logMPV("disableSubtitles requested")
        setProperty(name: "sid", value: "no")
        setProperty(name: "sub-visibility", value: "no")
    }

    func refreshSubtitleOverlay() {
        applySubtitleStyle(lastAppliedSubtitleStyle)
    }

    func loadExternalSubtitles(urls: [String], names: [String]? = nil, enforce: Bool = false) {
        guard let handle = mpv else { return }
        logMPV("loadExternalSubtitles count=\(urls.count) enforce=\(enforce)")
        for (index, url) in urls.enumerated() {
            guard !url.isEmpty else { continue }
            let fallbackName: String?
            if let names, index < names.count {
                fallbackName = names[index]
            } else {
                fallbackName = nil
            }
            let title = externalSubtitleTitle(urlString: url, fallbackName: fallbackName, fallbackIndex: index)
            let flag = enforce ? "select" : "auto"
            command(handle, ["sub-add", url, flag, title])
        }
    }

    private func externalSubtitleTitle(urlString: String, fallbackName: String?, fallbackIndex: Int) -> String {
        if let fallbackName, !fallbackName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return fallbackName
        }
        if let url = URL(string: urlString) {
            let filename = url.deletingPathExtension().lastPathComponent
            if !filename.isEmpty {
                return filename
            }
        }
        return "Subtitle \(fallbackIndex + 1)"
    }

    func applySubtitleStyle(_ style: SubtitleStyle) {
        lastAppliedSubtitleStyle = style
        logMPV("applySubtitleStyle visible=\(style.isVisible) font=\(String(format: "%.1f", style.fontSize)) stroke=\(String(format: "%.1f", style.strokeWidth)) offset=\(String(format: "%.1f", style.verticalOffset))")
        setProperty(name: "sub-delay", value: String(PlayerSubtitleTiming.sanitized(style.delaySeconds)))
        setProperty(name: "sub-visibility", value: style.isVisible ? "yes" : "no")
        setProperty(name: "sub-font-size", value: String(adjustedSubtitleFontSize(for: style)))
        setProperty(name: "sub-color", value: mpvColor(style.foregroundColor))
        setProperty(name: "sub-border-color", value: mpvColor(style.strokeColor))
        setProperty(name: "sub-border-size", value: String(format: "%.2f", max(0, min(style.strokeWidth * 1.5, 5.0))))
        setProperty(name: "sub-pos", value: mpvSubtitlePosition(for: style.verticalOffset))
        setProperty(name: "sub-margin-y", value: String(Int(PlayerSubtitleAppearance.mpvMargin(for: style.verticalOffset).rounded())))
        setProperty(name: "sub-ass-style-overrides", value: PlayerSubtitleAppearance.mpvASSMarginOverride(for: style.verticalOffset))
        setProperty(name: "sub-shadow-offset", value: "0")
        setProperty(name: "sub-ass-override", value: experimentalSubtitleASSOverrideValue(isMetalRenderer: false, style: style))
        setProperty(name: "sub-border-style", value: style.closedCaptionBackground ? "background-box" : "outline-and-shadow")
        setProperty(name: "sub-back-color", value: style.closedCaptionBackground ? "0.0/0.0/0.0/0.75" : "0.0/0.0/0.0/0.0")
    }

    private func refreshSubtitleStyleIfViewportChanged() {
        let size = glView.bounds.size
        guard abs(size.width - lastSubtitleViewportSize.width) > 0.5 ||
              abs(size.height - lastSubtitleViewportSize.height) > 0.5 else {
            return
        }
        lastSubtitleViewportSize = size
        applySubtitleStyle(lastAppliedSubtitleStyle)
    }

    private func adjustedSubtitleFontSize(for style: SubtitleStyle) -> Int {
        let baseSize = max(10, min(style.fontSize, 72))
        let viewport = glView.bounds.size
        guard viewport.width > viewport.height, viewport.height > 0 else {
            return Int(baseSize)
        }

        let multiplier = min(2.0, max(1.0, 720.0 / viewport.height))
        return Int(max(10, min(baseSize * multiplier, 72)))
    }

    private func mpvColor(_ color: UIColor) -> String {
        PlayerSubtitleAppearance.mpvColor(color)
    }
}

private func performOnMainSync(_ block: () -> Void) {
    if Thread.isMainThread {
        block()
    } else {
        DispatchQueue.main.sync(execute: block)
    }
}
#else

final class MPVNativeRenderer: PlayerRenderer {
    enum RendererError: Error { case unavailable }

    weak var delegate: MPVNativeRendererDelegate?

    init(displayLayer: AVSampleBufferDisplayLayer) { }
    var prefersPictureInPictureLayerActivationBeforeStart: Bool { false }
    func getRenderingView() -> UIView { UIView() }
    func renderingLayoutDidChange(containerSize: CGSize) { }
    func start() throws { throw RendererError.unavailable }
    func stop() { }
    func load(url: URL, with preset: PlayerPreset, headers: [String: String]?) { }
    func reloadCurrentItem() { }
    func applyPreset(_ preset: PlayerPreset) { }
    func prepareInitialSeek(to seconds: Double?) { }
    func beginForegroundUIStallRecovery(reason: String) { }
    func canStartSampleBufferPictureInPicture() -> Bool { false }
    func prepareForPictureInPictureStart() { }
    func finishPictureInPicture() { }
    func primePictureInPictureFrames(reason: String) { }
    func activatePictureInPictureLayer() -> Bool { false }
    func isPictureInPicturePrimed() -> Bool { false }
    func resumeForegroundRendering(reason: String) { }
    func pictureInPictureDebugSnapshot() -> String { "mpv unavailable" }
    func performanceOverlaySnapshot() -> String { "MPV unavailable" }
    func currentPlaybackDiagnostics() -> MetalPlaybackDiagnostics? { nil }
    func play() { }
    func pausePlayback() { }
    func togglePause() { }
    func seek(to seconds: Double) { }
    func seek(by seconds: Double) { }
    func setSpeed(_ speed: Double) { }
    func getSpeed() -> Double { 1.0 }
    func getAudioTracksDetailed() -> [(Int, String, String)] { [] }
    func getAudioTracks() -> [(Int, String)] { [] }
    func getCurrentAudioTrackId() -> Int { -1 }
    func setAudioTrack(id: Int) { }
    func getSubtitleTracks() -> [(Int, String)] { [] }
    func getSubtitleTracksDetailed() -> [(Int, String, String, Bool)] { [] }
    func getCurrentSubtitleTrackId() -> Int { -1 }
    func setSubtitleTrack(id: Int) { }
    func disableSubtitles() { }
    func refreshSubtitleOverlay() { }
    func loadExternalSubtitles(urls: [String], names: [String]? = nil, enforce: Bool = false) { }
    func applySubtitleStyle(_ style: SubtitleStyle) { }
    var isPausedState: Bool { true }
    var supportsBitmapSubtitleTracks: Bool { false }
    // Members PlayerViewController references unconditionally;
    // without them this stub branch does not compile.
    var contentIsAnimation = false
    var legacyUpscalingSummary: String { "Off" }
    var legacyUpscaledRenderSize: CGSize? { nil }
}
#endif

struct MetalPlaybackDiagnostics {
    /// Source video size from MPV metadata (0 when not yet known);
    /// never the drawable/window size.
    let sourceSize: CGSize
    let renderSize: CGSize
    let isHDR: Bool

    let dynamicRangeText: String

    let videoCodec: String?

    let videoHasDolbyVisionRPU: Bool?

    let highBitDepthActive: Bool

    let subtitleCodec: String?

    let hardwareDecoder: String?

    /// Real Dolby Vision profile (5/7/8...) when the renderer
    /// exposes it; nil when unknown. Compatibility ID is only set
    /// when parsed from a dvcC/dvvC box, so "8.1" is never guessed.
    var dolbyVisionProfile: Int? = nil
    var dolbyVisionCompatibilityID: Int? = nil
    /// Real source bit depth (8/10/12) when known; nil otherwise.
    /// The overlay must not claim "16-bit" for a 10-bit source.
    var bitDepth: Int? = nil
}

#if LUNA_MPVKIT_MOLTENVK_INLINE_RENDERER && LUNA_MPVKIT_SAMPLE_BUFFER_PIP_BRIDGE

final class MPVGPUInlineHostView: UIView {
    var onLayoutChange: ((CGRect) -> Void)?

    override class var layerClass: AnyClass {
        MPVGPUPlayerMetalLayer.self
    }

    var metalLayer: MPVGPUPlayerMetalLayer {
        layer as! MPVGPUPlayerMetalLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayoutChange?(bounds)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()

        onLayoutChange?(bounds)
    }
}

final class MPVGPUPlayerBridge: PlayerRenderer {
    static var unavailableReason: String? { MPVGPUPlayerRenderer.inlineGPUUnavailableReason }
    static var isAvailable: Bool { MPVGPUPlayerRenderer.isSupported }

    weak var delegate: MPVNativeRendererDelegate?

    private let gpuRenderer: MPVGPUPlayerRenderer
    private let hostView: MPVGPUInlineHostView
    private var currentPreset: PlayerPreset?
    private var currentURL: URL?
    private var currentHeaders: [String: String]?
    private var pendingInitialSeek: Double?
    private var lastAppliedSubtitleStyle: SubtitleStyle = .default
    private var isRunning = false
    private var isPaused = true
    private var isReadyToSeek = false
    private var isLoading = false
    private var isAwaitingReadyForCurrentLoad = true

    private var didLogFreshIPadStartupFence = false
    private var hasDeferredFreshIPadPlaybackState = false

    private var gpuLoadGeneration: UInt64 = 0
    private var hasObservedVideoReconfigureForCurrentLoad = false
    private var isPictureInPictureActive = false

    private var callbackGeneration: UInt64 = 0

    private var requiresHardwareDecoderRecoveryAfterBackground = false
    private var permitsHardwareDecoderRecoveryInForeground = false
    private var hardwareDecoderRecoveryTask: Task<Void, Never>?

    private var hardwareDecoderRecoveryPlaybackRetryPending = false
    private var hardwareDecoderRecoveryLateOutputWatchdogTask: Task<Void, Never>?
    private var hardwareDecoderRecoveryAttemptID: UInt64 = 0
    private var hardwareDecoderRecoverySynchronizationAttemptID: UInt64?
    private var hardwareDecoderOwnershipRetryCount = 0
    private enum HardwareDecoderRecoveryOutcome {
        case finished
        case deferredOwnership
        case deferredPlayback
        case waitingForOutput
    }
    private enum HardwareDecoderRecoveryProof {
        case videoToolbox(String)
        case outputWithoutVideoToolbox(String)
        case timedOut
        case cancelled
    }
    private var pendingHardwareDecoderRecoveryEpoch: UInt64?
    private var lastHardwareDecoderRecoveryOutputEpoch: UInt64?
    private var lastHardwareDecoderRecoveryObservedEpoch: UInt64?
    private var lastHardwareDecoderRecoveryObservedDecoder: String?
    private var hasHardwareDecoderRecoveryObservedDecoder = false
    private var suppressesHardwareDecoderRecoveryPauseCallbacks = false
    private var hardwareDecoderRecoveryCompletions: [(Bool) -> Void] = []
    private var playbackIntentGeneration: UInt64 = 0
    private var hardwareDecoderRecoverySuspensionGeneration: UInt64 = 0
    private struct HardwareDecoderRecoveryPlaybackSuspension {
        let shouldResume: Bool
        let playbackIntentGeneration: UInt64
        let suspensionGeneration: UInt64
        let callbackGeneration: UInt64
        let loadGeneration: UInt64
    }
    private var pictureInPictureStopRequestHandler: ((String) -> Void)?
    private var positionUpdateTimer: Timer?
    private var lastPositionUpdateAt: CFTimeInterval = 0
    private let positionUpdateInterval: CFTimeInterval = 0.5
    private var lastLoggedState = ""

    private var qualityProfile: MPVMetalSampleBufferQualityProfile

    private var renderScaleMultiplier: CGFloat = 1.0
    private var lastLoggedScalers = ""
    private var lastAppliedScalers = ""
    private var lastPolicyGeometry = ""

    private var lastRawDroppedFrameCount = 0
    private var lastRawDelayedFrameCount = 0
    private var totalDroppedFrameCount = 0
    private var totalDelayedFrameCount = 0
    private var loggedDroppedFrameTotal = 0
    private var loggedDelayedFrameTotal = 0
    private var lastFrameDeliveryLogAt: CFTimeInterval = 0
    private var lastInlineVODropDiagnosticAt: CFTimeInterval = 0
    private var lastEnrichedInlineHitchDiagnosticAt: CFTimeInterval = 0
    private let frameDeliveryLogInterval: CFTimeInterval = 5

    private var lastAppliedNeuralShaderSignature = ""

    var contentIsAnimation = false {
        didSet {
            guard contentIsAnimation != oldValue, isRunning else { return }
            applyGPUQualityScalers()
        }
    }

    private var lastAppliedDemuxerCacheProfile = ""

    private var lastUserShaderCommandAccepted = true

    private var lastLoggedDecode = ""

    private var lastKnownSourceHeight: Int = 0

    private var lastKnownSourceWidth: Int = 0
    // Last real overlay values from the diagnostics snapshot.
    // During a video reconfigure / track switch the snapshot can
    // transiently report 0 size, empty codec/hwdec and nil
    // Dolby Vision RPU; the overlay must keep showing the last
    // real values for this load instead of blanking to unknown.
    private var lastKnownOverlayCodec: String?
    private var lastKnownOverlayDolbyVisionRPU: Bool?
    private var lastKnownOverlayHardwareDecoder: String?
    private var lastKnownOverlayRangeText: String?
    private var lastKnownOverlayIsHDR = false
    private var videoReconfigureCount: Int = 0
    private var videoReconfigureSuppressedCount: Int = 0
    private static let videoReconfigureSlowThresholdMs: Double = 8.0

    private var hasConfirmedFreshPositionForCurrentLoad = false

    private var positionAtLoadStart: Double = 0

    private var lastHDRConfigurationSignature = ""

    private var lastHDRDisplayEnvironmentSignature = ""
    private var lastTrackListSignature = ""
    private var lastNotifiedSubtitleTrackId: Int?
    private var lastSubmittedInlineLayoutBounds: CGRect?
    private var lastSubmittedInlineLayoutScale: CGFloat = 0
    private var lastSubmittedInlineLayoutScreen: ObjectIdentifier?
    private var pendingInlineLayoutWorkItem: DispatchWorkItem?

    private var lastLoggedPictureInPictureDiagnosticsSignature = ""
    private var lastLoggedPictureInPicturePressureTotal = 0
    private var lastLoggedAudioRecoveryCount = 0
    var isPausedState: Bool { isPaused }
    var currentTime: Double { gpuRenderer.currentTime }
    var duration: Double { gpuRenderer.duration }
    var supportsBitmapSubtitleTracks: Bool { MPVRenderBackendSupport.metalBitmapSubtitlesAllowed }

    var prefersPictureInPictureLayerActivationBeforeStart: Bool { true }

    var activeQualityProfileName: String { qualityProfile.name }

    init(pictureInPictureDisplayLayer: AVSampleBufferDisplayLayer, qualityProfile: MPVMetalSampleBufferQualityProfile) {
        self.qualityProfile = qualityProfile
        self.renderScaleMultiplier = max(0.1, qualityProfile.renderScale)
        let hostView = MPVGPUInlineHostView(frame: .zero)
        self.hostView = hostView
        gpuRenderer = MPVGPUPlayerRenderer(
            inlineLayer: hostView.metalLayer,
            pictureInPictureDisplayLayer: pictureInPictureDisplayLayer,
            options: Self.makeOptions()
        )
        Logger.shared.log("[MPVGPUPlayerBridge] init \(qualityProfile.logDescription)", type: "MPV")
        hostView.backgroundColor = .black
        hostView.isUserInteractionEnabled = false
        hostView.onLayoutChange = { [weak self] bounds in
            guard let self else { return }
            self.submitInlineLayoutIfNeeded(bounds: bounds, reason: "display-layout")
        }
    }

    private func currentBaseContentsScale() -> CGFloat {
        let screen = hostView.window?.screen ?? UIScreen.main
        let scale = screen.nativeScale > 0 ? screen.nativeScale : screen.scale
        return scale > 0 ? scale : 2.0
    }

    private func effectiveContentsScale() -> CGFloat {
        max(0.5, currentBaseContentsScale() * effectiveRenderScaleMultiplier())
    }

    private func oneTierAboveHeight(_ height: Int) -> Int {
        for tier in [480, 720, 1080, 1440, 2160] where tier > height { return tier }
        return height
    }

    private func effectiveRenderScaleMultiplier() -> CGFloat {
        let base = renderScaleMultiplier
        let targetHeight: CGFloat
        switch resolvedUpscalingMode {
        case .oneLevelAlways:
            targetHeight = CGFloat(oneTierAboveHeight(lastKnownSourceHeight))
        case .upscaleTo4K:
            targetHeight = 2160
        case .off, .upscaleTo1080, .auto:
            return base
        }
        guard lastKnownSourceWidth > 0, lastKnownSourceHeight > 0 else {
            return base
        }
        let viewW = hostView.bounds.width
        let viewH = hostView.bounds.height
        guard viewW > 1, viewH > 1 else { return base }

        let srcAspect = CGFloat(lastKnownSourceWidth) / CGFloat(lastKnownSourceHeight)
        let videoDisplayHeightPoints = (viewW / viewH > srcAspect) ? viewH : viewW / srcAspect
        let nativeVideoDrawableHeight = videoDisplayHeightPoints * currentBaseContentsScale()
        guard nativeVideoDrawableHeight > 1 else { return base }

        return min(base, targetHeight / nativeVideoDrawableHeight)
    }

    private static func makeOptions() -> MPVGPUPlayerRendererOptions {
        var additionalOptions = makeAdditionalMPVOptions()
        var hardwareDecoding = "videotoolbox,videotoolbox-copy"
#if DEBUG && os(iOS) && targetEnvironment(simulator)
        if let override = additionalOptions["hwdec"] {
            hardwareDecoding = override
            if override == "no" {
                additionalOptions["hwdec-software-fallback"] = "yes"
            }
        }
#endif
        return MPVGPUPlayerRendererOptions(
            maximumPiPFrameSize: CGSize(width: 1280, height: 720),
            preferredPiPFramesPerSecond: 24,
            inlineProfile: "fast",
            hardwareDecoding: hardwareDecoding,

            enablesTargetColorspaceHint: false,
            pausesInlineRendererDuringPictureInPicture: true,
            pictureInPictureBackendPreference: .automatic,
            maximumInFlightPictureInPictureFrames: 3,

            pictureInPicturePreparationTimeout: 3,
            additionalMPVOptions: additionalOptions
        )
    }

    static func shaderCacheDirectory() -> String? {
        guard let caches = FileManager.default.lunaCachesDirectories.first else {
            return nil
        }
        let directory = caches.appendingPathComponent("mpv-shader-cache", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return directory.path
    }

    private static func makeAdditionalMPVOptions() -> [String: String] {
        var options = [
            "ao": PlaybackAudioOutputPolicy.driverList,

            "hwdec-software-fallback": "no",
            "demuxer-thread": "yes",
            "cache": "yes",
            "cache-pause-wait": "5",
            "demuxer-max-bytes": "80M",
            "demuxer-readahead-secs": "10",

            "vulkan-async-compute": "no",
            "vulkan-async-transfer": "no",
            "vulkan-queue-count": "1",
            "vulkan-swap-mode": "fifo"
        ]
        options.merge(lunaMPVOptionsDecodingTrueHD(
            MPVDolbyPlaybackSettings(defaults: ProfileSettingsStore.active).options
        )) { _, value in value }
        if let shaderCacheDir = shaderCacheDirectory() {
            options["gpu-shader-cache"] = "yes"
            options["gpu-shader-cache-dir"] = shaderCacheDir
        }
#if (DEBUG || LUNA_PERF_HARNESS) && os(iOS)
        let environment = ProcessInfo.processInfo.environment
        if let logFile = environment["LUNA_DEBUG_MPV_LOG_FILE"], !logFile.isEmpty {
            options["log-file"] = logFile
        }
        if let hwdec = environment["LUNA_DEBUG_HWDEC"], !hwdec.isEmpty {
            options["hwdec"] = hwdec
        }
#endif
        return options
    }

    func getRenderingView() -> UIView {
        hostView
    }

    func renderingLayoutDidChange(containerSize: CGSize) {
        let bounds = CGRect(origin: .zero, size: containerSize)
        let apply = { [weak self] in
            guard let self else { return }
            // Rotation delivers every intermediate animation size.
            // Submitting each one recreates the MoltenVK swapchain
            // repeatedly mid-transition (stretched/frozen frames,
            // and the final size can be swallowed by the bounds
            // guard). The GL renderer already coalesces this; the
            // GPU bridge — the renderer actually used on iPhone —
            // did not. Coalesce an aspect flip until the size is
            // stable, then submit the real final bounds once.
            // Playback state/position are untouched.
            let last = self.lastSubmittedInlineLayoutBounds?.size ?? .zero
            let aspectFlipped = last.width > 0 && last.height > 0
                && containerSize.width > 0 && containerSize.height > 0
                && (last.width > last.height) != (containerSize.width > containerSize.height)
            if aspectFlipped || self.pendingInlineLayoutWorkItem != nil {
                self.pendingInlineLayoutWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingInlineLayoutWorkItem = nil
                    let finalBounds = self.hostView.bounds.width > 0
                        ? self.hostView.bounds : bounds
                    self.submitInlineLayoutIfNeeded(
                        bounds: finalBounds,
                        reason: "container-layout-coalesced"
                    )
                }
                self.pendingInlineLayoutWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
                return
            }
            self.submitInlineLayoutIfNeeded(bounds: bounds, reason: "container-layout")
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    private func submitInlineLayoutIfNeeded(bounds: CGRect, reason: String) {
        let scale = effectiveContentsScale()
        let screenIdentifier = ObjectIdentifier(hostView.window?.screen ?? UIScreen.main)
        let boundsChanged = lastSubmittedInlineLayoutBounds != bounds
        let scaleChanged = abs(lastSubmittedInlineLayoutScale - scale) > 0.001
        let screenChanged = lastSubmittedInlineLayoutScreen != screenIdentifier
        guard boundsChanged || scaleChanged || screenChanged else { return }

        lastSubmittedInlineLayoutBounds = bounds
        lastSubmittedInlineLayoutScale = scale
        lastSubmittedInlineLayoutScreen = screenIdentifier
        gpuRenderer.updateInlineLayerLayout(bounds: bounds, contentsScale: scale)
        refreshHDRConfigurationForCurrentDisplayIfNeeded(reason: reason)
        reapplyGPUQualityScalersIfGeometryChanged()
    }

    private func reapplyGPUQualityScalersIfGeometryChanged() {
        guard isRunning else { return }
        let geometry = "\(hostView.bounds.size)|\(currentBaseContentsScale())|\(lastKnownSourceWidth)x\(lastKnownSourceHeight)"
        guard geometry != lastPolicyGeometry else { return }
        lastPolicyGeometry = geometry
        applyGPUQualityScalers()
    }

    private func reapplyInlineLayout() {
        let apply = { [weak self] in
            guard let self else { return }
            self.submitInlineLayoutIfNeeded(
                bounds: self.hostView.bounds,
                reason: "explicit-layout-reapply"
            )
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    /// Per-category upscaling target: anime and TV/movies are
    /// controlled separately (both default to 4K). Animation
    /// content follows the anime setting.
    var resolvedUpscalingMode: MPVUpscalingMode {
        contentIsAnimation
            ? Settings.shared.mpvAnimeUpscalingMode
            : Settings.shared.mpvLiveUpscalingMode
    }

    /// Thermal guard independent of the quality profile: under
    /// serious/critical thermal pressure the neural shader and
    /// additional enhancement step down even on manual Sharp.
    private var isThermallyPressured: Bool {
        let state = ProcessInfo.processInfo.thermalState
        return state == .serious || state == .critical
    }

    /// Render-target size the video is actually scaled to
    /// (aspect-fit inside the drawable), for truthful overlay
    /// Resolution. Capped by the panel; never claimed as 4K
    /// unless the drawable really is.
    var upscaledRenderSize: CGSize? {
        guard lastKnownSourceWidth > 0, lastKnownSourceHeight > 0,
              let scale = neuralOutputScale(), scale > 1.0 else { return nil }
        return CGSize(
            width: (Double(lastKnownSourceWidth) * scale).rounded(),
            height: (Double(lastKnownSourceHeight) * scale).rounded()
        )
    }

    private func resolvedUpscalingScalers() -> MPVScalerSelection {
        MPVScalerPolicy.inlineScalers(
            mode: resolvedUpscalingMode,
            neuralActive: eligibleNeuralUpscaler() != .off,
            isPad: UIDevice.current.userInterfaceIdiom == .pad,
            isLowHeat: qualityProfile.name == "Low Heat",
            sourceHeight: lastKnownSourceHeight
        )
    }

    private func eligibleNeuralUpscaler() -> MPVNeuralUpscaler {
        // HDR/Dolby Vision sources above 1080p keep their native
        // grade untouched by shader upscaling; sub-1080p HDR
        // still benefits. Already-4K sources are excluded by
        // the policy height guard.
        if lastKnownOverlayIsHDR, lastKnownSourceHeight > 1080 { return .off }
        return MPVScalerPolicy.eligibleInlineNeuralUpscaler(
            selected: Settings.shared.mpvNeuralUpscaler,
            mode: resolvedUpscalingMode,
            isAnimation: contentIsAnimation,
            supportsConvolutional: MPVUserShaderLibrary.supportsConvolutionalUpscalers,
            isLowHeat: qualityProfile.name == "Low Heat",
            isThermallyReduced: qualityProfile.isThermallyReduced || isThermallyPressured,
            sourceHeight: lastKnownSourceHeight
        )
    }

    private func resolvedNeuralUpscaler() -> MPVNeuralUpscaler {
        MPVScalerPolicy.inlineNeuralUpscaler(
            selected: Settings.shared.mpvNeuralUpscaler,
            mode: resolvedUpscalingMode,
            isAnimation: contentIsAnimation,
            supportsConvolutional: MPVUserShaderLibrary.supportsConvolutionalUpscalers,
            isLowHeat: qualityProfile.name == "Low Heat",
            isThermallyReduced: qualityProfile.isThermallyReduced || isThermallyPressured,
            sourceHeight: lastKnownSourceHeight,
            outputScale: neuralOutputScale()
        )
    }

    var activeUpscalingStatus: MPVUpscalingStatus {
        MPVScalerPolicy.status(
            mode: resolvedUpscalingMode,
            scalers: resolvedUpscalingScalers(),
            isLowHeat: qualityProfile.name == "Low Heat",
            sourceHeight: lastKnownSourceHeight
        )
    }

    var activeNeuralUpscalerStatus: MPVNeuralUpscalerStatus? {
        let selected = Settings.shared.mpvNeuralUpscaler
        let resolved = eligibleNeuralUpscaler()
        let concrete = MPVScalerPolicy.concreteUpscaler(
            selected: selected,
            isAnimation: contentIsAnimation,
            supportsConvolutional: MPVUserShaderLibrary.supportsConvolutionalUpscalers
        )
        return MPVScalerPolicy.neuralStatus(
            selected: selected,
            resolved: resolved,
            mode: resolvedUpscalingMode,
            shaderLoaded: MPVUserShaderLibrary.shaderPath(for: resolved) != nil,
            shaderListAccepted: lastUserShaderCommandAccepted,
            executionConfirmed: false,
            isSupported: MPVUserShaderLibrary.supportsUpscaler(concrete),
            isLowHeat: qualityProfile.name == "Low Heat",
            isThermallyReduced: qualityProfile.isThermallyReduced || isThermallyPressured,
            sourceHeight: lastKnownSourceHeight,
            outputScale: neuralOutputScale()
        )
    }

    private func neuralOutputScale(forContentsScale scale: CGFloat) -> Double? {
        guard lastKnownSourceWidth > 0, lastKnownSourceHeight > 0 else { return nil }
        let drawableWidth = hostView.bounds.width * scale
        let drawableHeight = hostView.bounds.height * scale
        guard drawableWidth > 1, drawableHeight > 1 else { return nil }
        return min(
            Double(drawableWidth) / Double(lastKnownSourceWidth),
            Double(drawableHeight) / Double(lastKnownSourceHeight)
        )
    }

    private func neuralOutputScale() -> Double? {
        neuralOutputScale(forContentsScale: effectiveContentsScale())
    }

    private func applyUserShaders() {
        let resolved = resolvedNeuralUpscaler()
        let neuralPath = MPVUserShaderLibrary.shaderPath(for: resolved)
        let signature = neuralPath ?? "none"
        guard signature != lastAppliedNeuralShaderSignature else { return }
        let commandStatus: Int32
        if let neuralPath {
            commandStatus = gpuRenderer.command(["change-list", "glsl-shaders", "set", neuralPath])
        } else {
            commandStatus = gpuRenderer.command(["change-list", "glsl-shaders", "clr", ""])
        }
        lastUserShaderCommandAccepted = commandStatus >= 0
        lastAppliedNeuralShaderSignature = signature
        if commandStatus < 0 {
            Logger.shared.log(
                "[MPVGPUPlayerBridge] gpu-next rejected user shader list status=\(commandStatus) neural=\(resolved.rawValue) shader=\(neuralPath.map { ($0 as NSString).lastPathComponent } ?? "none")",
                type: "MPV"
            )
        }
        Logger.shared.log(
            "[MPVGPUPlayerBridge] gpu-next upscale shader=\(resolved.rawValue) selected=\(Settings.shared.mpvNeuralUpscaler.rawValue) animation=\(contentIsAnimation) resource=\(neuralPath.map { ($0 as NSString).lastPathComponent } ?? "none") srcH=\(lastKnownSourceHeight) profile=\(qualityProfile.name)",
            type: "PlaybackTrace"
        )
    }

    private func refreshSourceVideoDimensions() {
        let d = gpuRenderer.diagnosticsSnapshot()
        let w = Int(d.videoWidth)
        let h = Int(d.videoHeight)
        if w > 0 { lastKnownSourceWidth = w }
        if h > 0 { lastKnownSourceHeight = h }
    }

    private func thermalStateName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private func accumulateFrameDeliveryCounters(_ d: MPVGPUPlayerRendererDiagnostics) {
        let rawDropped = d.droppedVideoFrameCount
        let rawDelayed = d.delayedVideoFrameCount
        totalDroppedFrameCount += rawDropped >= lastRawDroppedFrameCount
            ? rawDropped - lastRawDroppedFrameCount
            : rawDropped
        totalDelayedFrameCount += rawDelayed >= lastRawDelayedFrameCount
            ? rawDelayed - lastRawDelayedFrameCount
            : rawDelayed
        lastRawDroppedFrameCount = rawDropped
        lastRawDelayedFrameCount = rawDelayed
    }

    private func logFrameDeliveryIfNeeded(reason: String) {
        let isFinal = reason != "periodic"
        if !isFinal {
            let now = CACurrentMediaTime()
            guard now - lastFrameDeliveryLogAt >= frameDeliveryLogInterval else { return }
            lastFrameDeliveryLogAt = now
        }
        let d = gpuRenderer.frameDeliveryDiagnosticsSnapshot()
        accumulateFrameDeliveryCounters(d)
        let dropped = totalDroppedFrameCount
        let delayed = totalDelayedFrameCount
        let droppedDelta = dropped - loggedDroppedFrameTotal
        let delayedDelta = delayed - loggedDelayedFrameTotal
        if isFinal {
            guard dropped > 0 || delayed > 0 else { return }
        } else {
            guard droppedDelta > 0 || delayedDelta > 0 else { return }
        }
        loggedDroppedFrameTotal = dropped
        loggedDelayedFrameTotal = delayed
        let fields = [
            "reason=\(reason)",
            "dropped=\(dropped)",
            "droppedDelta=\(droppedDelta)",
            "delayed=\(delayed)",
            "delayedDelta=\(delayedDelta)",
            "pos=\(String(format: "%.2f", gpuRenderer.currentTime))",
            "speed=\(String(format: "%.2f", gpuRenderer.getSpeed()))",
            "sourceFps=\(String(format: "%.2f", d.estimatedFramesPerSecond))",
            "profile=\(qualityProfile.name)",
            "thermal=\(thermalStateName(ProcessInfo.processInfo.thermalState))"
        ]
        Logger.shared.log(
            "[MPVFrameDelivery] \(fields.joined(separator: " ")) \(renderGeometryDescription())",
            type: "PlaybackTrace"
        )
    }

    private func refreshSourceVideoDimensionsIfPending() {
        guard lastKnownSourceWidth <= 0 || lastKnownSourceHeight <= 0 else { return }
        let d = gpuRenderer.diagnosticsSnapshot()
        guard d.videoWidth > 0, d.videoHeight > 0 else { return }
        guard d.videoWidth != lastKnownSourceWidth || d.videoHeight != lastKnownSourceHeight else { return }
        lastKnownSourceWidth = d.videoWidth
        lastKnownSourceHeight = d.videoHeight
        applyGPUQualityScalers()
        reapplyInlineLayout()
        logDecodeEngagement()
    }

    private func applyGPUQualityScalers() {
        let s = resolvedUpscalingScalers()
        let qualityScaling = s.qualityScaling ? "yes" : "no"
        let enhancement = Settings.shared.mpvAdditionalUpscalingEnabled
            && s.qualityScaling && !isThermallyPressured
        let applied = "\(s.scale)/\(s.cscale)/\(s.dscale)/deband=\(s.deband)/quality=\(qualityScaling)/enhance=\(enhancement)"
        if applied != lastAppliedScalers {
            let statuses = [
                gpuRenderer.command(["set", "scale", s.scale]),
                gpuRenderer.command(["set", "cscale", s.cscale]),
                gpuRenderer.command(["set", "dscale", s.dscale]),
                gpuRenderer.command(["set", "deband", s.deband]),
                gpuRenderer.command(["set", "sigmoid-upscaling", qualityScaling]),
                gpuRenderer.command(["set", "correct-downscaling", qualityScaling]),
                gpuRenderer.command(["set", "linear-downscaling", qualityScaling]),
                // Additional enhancement: antiringing on luma/chroma
                // scalers plus tuned debanding. Values are the
                // conservative mpv-community defaults; disabled
                // enhancement restores mpv defaults (0 / 1 / 32 / 16 / 0).
                gpuRenderer.command(["set", "scale-antiring", enhancement ? "0.8" : "0"]),
                gpuRenderer.command(["set", "cscale-antiring", enhancement ? "0.8" : "0"]),
                gpuRenderer.command(["set", "deband-iterations", enhancement ? "2" : "1"]),
                gpuRenderer.command(["set", "deband-threshold", enhancement ? "48" : "32"]),
                gpuRenderer.command(["set", "deband-range", enhancement ? "20" : "16"]),
                gpuRenderer.command(["set", "deband-grain", enhancement ? "8" : "0"])
            ]
            if statuses.allSatisfy({ $0 >= 0 }) {
                lastAppliedScalers = applied
            }
        }

        applyUserShaders()
        let signature = "\(applied)/renderScale=\(String(format: "%.2f", renderScaleMultiplier))"
        if signature != lastLoggedScalers {
            lastLoggedScalers = signature
            Logger.shared.log("[MPVGPUPlayerBridge] gpu-next upscaling=\(resolvedUpscalingMode.rawValue) category=\(contentIsAnimation ? "anime" : "live") scalers=\(signature) \(renderGeometryDescription())", type: "PlaybackTrace")
        }
    }

    private func renderGeometryDescription() -> String {
        let bounds = hostView.bounds
        let baseScale = currentBaseContentsScale()
        let multiplier = effectiveRenderScaleMultiplier()
        let effectiveScale = effectiveContentsScale()
        let outputScale = neuralOutputScale(forContentsScale: effectiveScale)
        let eligible = eligibleNeuralUpscaler()
        let resolved = MPVScalerPolicy.reachesActivationThreshold(eligible, outputScale: outputScale) ? eligible : .off
        let fields = [
            "src=\(lastKnownSourceWidth)x\(lastKnownSourceHeight)",
            "bounds=\(Int(bounds.width.rounded()))x\(Int(bounds.height.rounded()))",
            "baseScale=\(String(format: "%.2f", Double(baseScale)))",
            "effectiveScale=\(String(format: "%.2f", Double(effectiveScale)))",
            "renderScale=\(String(format: "%.2f", Double(renderScaleMultiplier)))",
            "effectiveRenderScale=\(String(format: "%.3f", Double(multiplier)))",
            "thermallyReduced=\(qualityProfile.isThermallyReduced)",
            "outputScale=\(outputScale.map { String(format: "%.3f", $0) } ?? "unknown")",
            "neuralEligible=\(eligible.rawValue)",
            "neuralResolved=\(resolved.rawValue)"
        ]
        return fields.joined(separator: " ")
    }

    @discardableResult
    func updateQualityProfile(_ newProfile: MPVMetalSampleBufferQualityProfile) -> Bool {
        let changed = !qualityProfile.hasSameRenderSettings(as: newProfile)
        qualityProfile = newProfile
        renderScaleMultiplier = max(0.1, newProfile.renderScale)
        if changed {

            applyGPUQualityScalers()
            reapplyInlineLayout()
            Logger.shared.log("[MPVGPUPlayerBridge] live gpu-next profile update \(newProfile.logDescription) \(renderGeometryDescription())", type: "PlaybackTrace")
        }
        return changed
    }

    func start() throws {
        guard !isRunning else { return }
        callbackGeneration &+= 1
        let callbackGeneration = callbackGeneration
        gpuRenderer.onStateChange = { [weak self] state in
            DispatchQueue.main.async {
                guard let self, self.callbackGeneration == callbackGeneration else { return }
                self.handleState(state)
            }
        }
        gpuRenderer.onPlaybackEndForGeneration = { [weak self] generation in
            DispatchQueue.main.async {
                guard let self, self.isRunning,
                      self.callbackGeneration == callbackGeneration,
                      self.gpuLoadGeneration == generation else { return }
                self.delegate?.rendererDidReachEnd(self)
            }
        }
        gpuRenderer.onError = { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.callbackGeneration == callbackGeneration else { return }
                Logger.shared.log(
                    "[MPVGPUPlayerBridge] renderer error message=\(message) renderer={\(self.pictureInPictureDebugSnapshot())}",
                    type: "MPV"
                )
                self.delegate?.renderer(self, didFailWithError: message)
            }
        }
        gpuRenderer.onInlineHitchDiagnostic = { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.callbackGeneration == callbackGeneration else { return }
                if message.contains("[MPVKitVODrop]") {
                    let now = CACurrentMediaTime()
                    if self.lastInlineVODropDiagnosticAt > 0,
                       now - self.lastInlineVODropDiagnosticAt < self.frameDeliveryLogInterval {
                        return
                    }
                    self.lastInlineVODropDiagnosticAt = now
                    Logger.shared.log(
                        "[MPVGPUPlayerBridge] \(message)",
                        type: "PlaybackTrace"
                    )
                    return
                }
                let now = CACurrentMediaTime()
                if self.lastEnrichedInlineHitchDiagnosticAt > 0,
                   now - self.lastEnrichedInlineHitchDiagnosticAt < self.frameDeliveryLogInterval {
                    Logger.shared.log(
                        "[MPVGPUPlayerBridge] \(message)",
                        type: "PlaybackTrace"
                    )
                    return
                }
                self.lastEnrichedInlineHitchDiagnosticAt = now
                let diagnostics = self.gpuRenderer.diagnosticsSnapshot()
                Logger.shared.log(
                    "[MPVGPUPlayerBridge] \(message) mpv={\(self.gpuRenderer.playbackDiagnosticSnapshot())} audioRecoveries=\(diagnostics.audioRecoveryCount) renderer={\(self.pictureInPictureDebugSnapshot())}",
                    type: "PlaybackTrace"
                )
            }
        }
        gpuRenderer.onDiagnostics = { [weak self] diagnostics in
            DispatchQueue.main.async {
                guard let self, self.callbackGeneration == callbackGeneration else { return }
                self.logPictureInPictureDiagnosticsIfNeeded(diagnostics, reason: "callback")
                self.notifyTrackChangesIfNeeded(reason: "diagnostics")
            }
        }
        gpuRenderer.onPictureInPictureStopRequested = { [weak self] reason in
            guard let self,
                  self.callbackGeneration == callbackGeneration,
                  self.isRunning else { return }
            Logger.shared.log(
                "[MPVGPUPlayerBridge] MPVKit requested PiP stop reason=\(reason) renderer={\(self.pictureInPictureDebugSnapshot())}",
                type: "MPV"
            )
            self.pictureInPictureStopRequestHandler?(reason)
        }

        gpuRenderer.onVideoReconfigureForGeneration = { [weak self] generation in
            guard let self,
                  self.callbackGeneration == callbackGeneration,
                  generation == self.gpuLoadGeneration else { return }

            let reconfigureStartedAt = CFAbsoluteTimeGetCurrent()
            let previousWidth = self.lastKnownSourceWidth
            let previousHeight = self.lastKnownSourceHeight
            let reconfigurePosition = self.gpuRenderer.currentTime
            let isMidStream = self.hasObservedVideoReconfigureForCurrentLoad
            var phaseMarks: [(String, Double)] = []
            var phaseStartedAt = reconfigureStartedAt
            func markPhase(_ name: String) {
                let now = CFAbsoluteTimeGetCurrent()
                phaseMarks.append((name, (now - phaseStartedAt) * 1000.0))
                phaseStartedAt = now
            }

            self.refreshSourceVideoDimensions()
            markPhase("dimensions")
            self.applyGPUQualityScalers()
            markPhase("scalers")
            self.reapplyInlineLayout()
            markPhase("layout")
            self.applyHDRConfiguration(reason: "video-reconfigure")
            markPhase("hdr")
            self.logDecodeEngagement()
            markPhase("decodeLog")
            self.notifyTrackChangesIfNeeded(reason: "video-reconfigure")
            markPhase("tracks")

            self.hasObservedVideoReconfigureForCurrentLoad = true
            self.hasConfirmedFreshPositionForCurrentLoad = true
            self.completeFreshIPadStartupFenceIfNeeded(
                reason: "video-reconfigure",
                currentLoadConfirmed: true
            )
            markPhase("startupFence")
            self.scheduleHardwareDecoderRecoveryAfterForeground(
                reason: "video-reconfigure-ready"
            )
            markPhase("decoderRecovery")

            self.videoReconfigureCount += 1
            let totalMs = (CFAbsoluteTimeGetCurrent() - reconfigureStartedAt) * 1000.0
            let geometryChanged = previousWidth != self.lastKnownSourceWidth
                || previousHeight != self.lastKnownSourceHeight
            self.videoReconfigureSuppressedCount += 1
            let isNoteworthy = self.videoReconfigureCount <= 3
                || geometryChanged
                || totalMs >= Self.videoReconfigureSlowThresholdMs
            if isNoteworthy {
                let phaseSummary = phaseMarks
                    .map { "\($0.0)=\(String(format: "%.1f", $0.1))" }
                    .joined(separator: " ")
                let quiet = self.videoReconfigureSuppressedCount - 1
                let quietSummary = quiet > 0 ? " unloggedSince=\(quiet)" : ""
                self.videoReconfigureSuppressedCount = 0
                Logger.shared.log(
                    "[MPVGPUPlayerBridge] video-reconfigure n=\(self.videoReconfigureCount) midStream=\(isMidStream) pos=\(String(format: "%.2f", reconfigurePosition)) geometry=\(previousWidth)x\(previousHeight)->\(self.lastKnownSourceWidth)x\(self.lastKnownSourceHeight) changed=\(geometryChanged) totalMs=\(String(format: "%.1f", totalMs)) \(phaseSummary)\(quietSummary)",
                    type: "PlaybackTrace"
                )
            }
        }
        gpuRenderer.onHardwareDecoderRecoveryOutput = { [weak self] generation, epoch in
            guard let self,
                  self.callbackGeneration == callbackGeneration,
                  generation == self.gpuLoadGeneration else { return }
            self.lastHardwareDecoderRecoveryOutputEpoch = epoch
            guard self.hardwareDecoderRecoverySynchronizationAttemptID == nil else { return }
            let decoder = self.gpuRenderer.diagnosticsSnapshot().hardwareDecoder
            if self.pendingHardwareDecoderRecoveryEpoch == epoch,
               self.requiresHardwareDecoderRecoveryAfterBackground,
               self.permitsHardwareDecoderRecoveryInForeground,
               Self.isVideoToolboxDecoder(decoder),
               self.hardwareDecoderRecoveryTask == nil {
                self.scheduleHardwareDecoderRecoveryLateOutputWatchdog(
                    epoch: epoch,
                    reason: "accepted-track-reselection",
                    attemptID: self.hardwareDecoderRecoveryAttemptID,
                    expectedCallbackGeneration: self.callbackGeneration,
                    expectedLoadGeneration: self.gpuLoadGeneration,
                    delayNanoseconds: 0
                )
            } else if self.pendingHardwareDecoderRecoveryEpoch == epoch,
                      self.hardwareDecoderRecoveryTask == nil,
                      self.requiresHardwareDecoderRecoveryAfterBackground,
                      self.permitsHardwareDecoderRecoveryInForeground {
                self.finishPendingHardwareDecoderRecoveryAttempt()
                self.scheduleHardwareDecoderRecoveryAfterForeground(
                    reason: "late-output-without-videotoolbox"
                )
            }
        }
        gpuRenderer.onHardwareDecoderRecoveryObservation = { [weak self] generation, epoch, decoder in
            guard let self,
                  self.callbackGeneration == callbackGeneration,
                  generation == self.gpuLoadGeneration else { return }
            self.lastHardwareDecoderRecoveryObservedEpoch = epoch
            self.lastHardwareDecoderRecoveryObservedDecoder = decoder
            self.hasHardwareDecoderRecoveryObservedDecoder = true
        }

        ensureAudioSessionActive()
        do {
            try gpuRenderer.start()
            gpuRenderer.setVideoFilterChain(MPVDolbyPlaybackSettings(defaults: ProfileSettingsStore.active).videoFilterChain)
        } catch {
            Logger.shared.log(
                "[MPVGPUPlayerBridge] start failed error=\(error) renderer={\(pictureInPictureDebugSnapshot())}",
                type: "MPV"
            )
            throw error
        }

        applyGPUQualityScalers()
        reapplyInlineLayout()
        isRunning = true
        refreshHDRConfigurationForCurrentDisplayIfNeeded(reason: "start")
        startPositionUpdateTimer()
        Logger.shared.log(
            "[MPVGPUPlayerBridge] start completed callbackGeneration=\(callbackGeneration) renderer={\(pictureInPictureDebugSnapshot())}",
            type: "MPV"
        )
    }

    func stop() {
        pendingInlineLayoutWorkItem?.cancel()
        pendingInlineLayoutWorkItem = nil
        logFrameDeliveryIfNeeded(reason: "stop")
        Logger.shared.log(
            "[MPVGPUPlayerBridge] stop requested renderer={\(pictureInPictureDebugSnapshot())}",
            type: "MPV"
        )
        callbackGeneration &+= 1
        gpuLoadGeneration &+= 1
        cancelHardwareDecoderRecovery(
            resetRequirement: true,
            restoreSuspendedPlayback: false
        )
        gpuRenderer.stop()
        stopPositionUpdateTimer()
        gpuRenderer.onStateChange = nil
        gpuRenderer.onPlaybackEndForGeneration = nil
        gpuRenderer.onError = nil
        gpuRenderer.onInlineHitchDiagnostic = nil
        gpuRenderer.onDiagnostics = nil
        gpuRenderer.onPictureInPictureStopRequested = nil
        gpuRenderer.onVideoReconfigureForGeneration = nil
        gpuRenderer.onVideoOutputReconfigureForGeneration = nil
        gpuRenderer.onHardwareDecoderRecoveryOutput = nil
        gpuRenderer.onHardwareDecoderRecoveryObservation = nil
        isRunning = false
        isReadyToSeek = false
        isLoading = false
        isAwaitingReadyForCurrentLoad = true
        didLogFreshIPadStartupFence = false
        hasDeferredFreshIPadPlaybackState = false
        hasObservedVideoReconfigureForCurrentLoad = false
        videoReconfigureCount = 0
        videoReconfigureSuppressedCount = 0
        isPictureInPictureActive = false
        setInlineVideoHidden(false)
        setPictureInPictureVideoHidden(true)
        lastPositionUpdateAt = 0
        lastHDRConfigurationSignature = ""
        lastHDRDisplayEnvironmentSignature = ""
        lastTrackListSignature = ""
        lastNotifiedSubtitleTrackId = nil
        lastLoggedPictureInPictureDiagnosticsSignature = ""
        lastLoggedPictureInPicturePressureTotal = 0
        lastLoggedAudioRecoveryCount = 0

        lastAppliedDemuxerCacheProfile = ""
        lastSubmittedInlineLayoutBounds = nil
        lastSubmittedInlineLayoutScale = 0
        lastSubmittedInlineLayoutScreen = nil
    }

    func waitUntilStopped() async {
        await gpuRenderer.waitUntilStopped()
        Logger.shared.log(
            "[MPVGPUPlayerBridge] stop drained callbackGeneration=\(callbackGeneration) loadGeneration=\(gpuLoadGeneration)",
            type: "MPV"
        )
    }

    private struct DemuxerCacheProfile {
        let forwardBytes: String
        let backBytes: String

        let pauseWaitSeconds: String
        let name: String
    }

    private func demuxerCacheProfile(for url: URL) -> DemuxerCacheProfile {
        // Downloaded/local files never cache-pause: an underrun
        // read as "starts playing then just pauses" (2027-01-01).
        if url.isFileURL {
            return DemuxerCacheProfile(
                forwardBytes: "80MiB",
                backBytes: "50MiB",
                pauseWaitSeconds: "0",
                name: "local-file"
            )
        }
        let shared = DemuxerCacheProfile(
            forwardBytes: "80MiB",
            backBytes: "50MiB",
            pauseWaitSeconds: "5",
            name: "shared"
        )
        guard isPhysicalIPad else { return shared }

        let memoryGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        if memoryGB >= 6 {
            return DemuxerCacheProfile(
                forwardBytes: "256MiB",
                backBytes: "64MiB",
                pauseWaitSeconds: "2",
                name: "ipad-network-large"
            )
        }
        return DemuxerCacheProfile(
            forwardBytes: "160MiB",
            backBytes: "48MiB",
            pauseWaitSeconds: "2",
            name: "ipad-network-compact"
        )
    }

    private func applyDemuxerCacheProfile(for url: URL) {
        let profile = demuxerCacheProfile(for: url)
        guard profile.name != lastAppliedDemuxerCacheProfile else { return }
        lastAppliedDemuxerCacheProfile = profile.name
        _ = gpuRenderer.command(["set", "demuxer-max-bytes", profile.forwardBytes])
        _ = gpuRenderer.command(["set", "demuxer-max-back-bytes", profile.backBytes])
        _ = gpuRenderer.command(["set", "cache-pause-wait", profile.pauseWaitSeconds])
        _ = gpuRenderer.command(["set", "cache-pause", url.isFileURL ? "no" : "yes"])
        Logger.shared.log(
            "[MPVGPUPlayerBridge] demuxer cache profile=\(profile.name) forward=\(profile.forwardBytes) back=\(profile.backBytes) pauseWait=\(profile.pauseWaitSeconds)s local=\(url.isFileURL)",
            type: "MPV"
        )
    }

    func load(url: URL, with preset: PlayerPreset, headers: [String: String]?) {
        gpuLoadGeneration &+= 1
        let generation = gpuLoadGeneration

        completePendingForegroundRecoveryCallbacks(success: false)
        cancelHardwareDecoderRecovery(
            resetRequirement: false,
            restoreSuspendedPlayback: false
        )
        hardwareDecoderOwnershipRetryCount = 0
        setPictureInPictureSourcePreparedForAutomaticStart(false)
        currentURL = url
        currentPreset = preset
        currentHeaders = headers
        isReadyToSeek = false
        isLoading = true
        isAwaitingReadyForCurrentLoad = true
        didLogFreshIPadStartupFence = false
        hasDeferredFreshIPadPlaybackState = false
        hasObservedVideoReconfigureForCurrentLoad = false
        videoReconfigureCount = 0
        videoReconfigureSuppressedCount = 0

        hasConfirmedFreshPositionForCurrentLoad = false
        positionAtLoadStart = gpuRenderer.currentTime

        lastHDRConfigurationSignature = ""
        lastKnownSourceHeight = 0
        lastKnownSourceWidth = 0
        lastKnownOverlayCodec = nil
        lastKnownOverlayDolbyVisionRPU = nil
        lastKnownOverlayHardwareDecoder = nil
        lastKnownOverlayRangeText = nil
        lastKnownOverlayIsHDR = false

        lastAppliedNeuralShaderSignature = ""
        lastAppliedScalers = ""
        lastLoggedScalers = ""
        lastPolicyGeometry = ""
        lastUserShaderCommandAccepted = true
        lastRawDroppedFrameCount = 0
        lastRawDelayedFrameCount = 0
        totalDroppedFrameCount = 0
        totalDelayedFrameCount = 0
        loggedDroppedFrameTotal = 0
        loggedDelayedFrameTotal = 0
        lastFrameDeliveryLogAt = 0
        lastInlineVODropDiagnosticAt = 0
        lastEnrichedInlineHitchDiagnosticAt = 0
        lastLoggedDecode = ""
        lastTrackListSignature = ""
        lastNotifiedSubtitleTrackId = nil
        lastLoggedPictureInPictureDiagnosticsSignature = ""
        lastLoggedPictureInPicturePressureTotal = 0
        lastLoggedAudioRecoveryCount = 0
        applyPreset(preset)
        applyDemuxerCacheProfile(for: url)
        delegate?.renderer(self, didChangeLoading: true)
        // Autoplay load: bridge state must not stay stale-paused
        // until the external renderer's first state callback.
        isPaused = false
        gpuRenderer.load(url, headers: headers, generation: generation)
        gpuRenderer.play()
        applySubtitleStyle(lastAppliedSubtitleStyle)
    }

    func reloadCurrentItem() {
        guard let currentURL, let currentPreset else { return }
        load(url: currentURL, with: currentPreset, headers: currentHeaders)
    }

    func applyPreset(_ preset: PlayerPreset) {
        currentPreset = preset
        for command in preset.commands {
            _ = gpuRenderer.command(command)
        }
    }

    func prepareInitialSeek(to seconds: Double?) {
        pendingInitialSeek = seconds.map { max(0, $0) }
        if isReadyToSeek {
            applyPendingInitialSeekIfNeeded(reason: "prepare-ready")
        }
    }

    func performanceOverlaySnapshot() -> String {
        let d = gpuRenderer.diagnosticsSnapshot()

        let decode: String
        if d.hardwareDecoder.isEmpty {
            decode = "reconfiguring"
        } else if d.hardwareDecoder == "no" {
            decode = "HW unavailable"
        } else {
            decode = d.hardwareDecoder
        }

        let sourceWidth = lastKnownSourceWidth > 0 ? lastKnownSourceWidth : Int(d.videoWidth)
        let sourceHeight = lastKnownSourceHeight > 0 ? lastKnownSourceHeight : Int(d.videoHeight)
        let upscaleLine: String
        let scalerLine: String
        let neuralLine: String
        if sourceWidth > 0, sourceHeight > 0, hostView.bounds.width > 1, hostView.bounds.height > 1 {
            let aspect = CGFloat(sourceWidth) / CGFloat(sourceHeight)
            let viewAspect = hostView.bounds.width / hostView.bounds.height
            let contentWidth = viewAspect > aspect ? hostView.bounds.height * aspect : hostView.bounds.width
            let contentHeight = viewAspect > aspect ? hostView.bounds.height : hostView.bounds.width / aspect
            let scale = effectiveContentsScale()
            let outputWidth = max(1, Int((contentWidth * scale).rounded()))
            let outputHeight = max(1, Int((contentHeight * scale).rounded()))
            let active = outputWidth > sourceWidth + 1 && outputHeight > sourceHeight + 1
            upscaleLine = "upscaling \(active ? "YES" : "NO") source \(sourceWidth)x\(sourceHeight) → render \(outputWidth)x\(outputHeight)"
            let scalers = resolvedUpscalingScalers()
            scalerLine = "spatial scaler \(lastAppliedScalers.isEmpty ? "pending" : scalers.scale) (mode \(resolvedUpscalingMode.rawValue))"
            let neural = resolvedNeuralUpscaler()
            if neural == .off {
                neuralLine = "neural upscaler OFF"
            } else if !lastUserShaderCommandAccepted {
                neuralLine = "neural upscaler \(neural.displayName) rejected"
            } else if MPVUserShaderLibrary.shaderPath(for: neural) != nil {
                neuralLine = "neural upscaler \(neural.displayName) shader submitted (execution not independently confirmed)"
            } else {
                neuralLine = "neural upscaler \(neural.displayName) unavailable"
            }
        } else {
            upscaleLine = "upscaling unavailable (source/render size pending)"
            scalerLine = "spatial scaler pending"
            neuralLine = "neural upscaler pending"
        }
        return "MPV gpu-next \(isPaused ? "paused" : "playing")\(isLoading ? " loading" : "")\npos \(String(format: "%.1f", d.currentTime))/\(String(format: "%.1f", d.duration))\nmode \(d.presentationMode.rawValue) vo=\(d.inlineVideoOutput) api=\(d.inlineGPUAPI) ctx=\(d.inlineGPUContext)\ndecode=\(decode) pixfmt=\(d.videoPixelFormat.isEmpty ? "?" : d.videoPixelFormat)\n\(upscaleLine)\n\(scalerLine)\n\(neuralLine)"
    }

    private func logDecodeEngagement() {
        let d = gpuRenderer.diagnosticsSnapshot()
        let hwdec = d.hardwareDecoder.trimmingCharacters(in: .whitespacesAndNewlines)
        let signature = "\(hwdec.isEmpty ? "unavailable" : hwdec)|\(d.videoPixelFormat)"
        guard signature != lastLoggedDecode else { return }
        lastLoggedDecode = signature
        if hwdec.isEmpty {
            Logger.shared.log("[MPVGPUPlayerBridge] decode state unavailable during video reconfigure pixfmt=\(d.videoPixelFormat) src=\(lastKnownSourceWidth)x\(lastKnownSourceHeight) (hwdec-current was not exposed at this instant; this does not prove software decoding)", type: "MPV")
        } else if hwdec == "no" {
            Logger.shared.log("[MPVGPUPlayerBridge] hardware decode unavailable - hwdec-current=no pixfmt=\(d.videoPixelFormat) src=\(lastKnownSourceWidth)x\(lastKnownSourceHeight) (software fallback is disabled)", type: "MPV")
        } else {
            Logger.shared.log("[MPVGPUPlayerBridge] hardware decode hwdec-current=\(hwdec) pixfmt=\(d.videoPixelFormat) src=\(lastKnownSourceWidth)x\(lastKnownSourceHeight)", type: "MPV")
        }
    }

    func beginForegroundUIStallRecovery(reason: String) { _ = reason }

    func play() {
        playbackIntentGeneration &+= 1
        if requiresHardwareDecoderRecoveryAfterBackground {
            cancelHardwareDecoderRecovery(
                resetRequirement: false,
                restoreSuspendedPlayback: false
            )
        }
        suppressesHardwareDecoderRecoveryPauseCallbacks = false
        isPaused = false
        gpuRenderer.play()
        scheduleHardwareDecoderRecoveryAfterForeground(reason: "play-resumed")
        delegate?.renderer(self, didChangePause: false)
        emitPositionUpdate(force: true)
    }

    func pausePlayback() {
        playbackIntentGeneration &+= 1
        if requiresHardwareDecoderRecoveryAfterBackground {
            cancelHardwareDecoderRecovery(
                resetRequirement: false,
                restoreSuspendedPlayback: false
            )
        }
        suppressesHardwareDecoderRecoveryPauseCallbacks = false
        isPaused = true
        gpuRenderer.pause()
        delegate?.renderer(self, didChangePause: true)
        emitPositionUpdate(force: true)
    }

    func togglePause() {
        isPaused ? play() : pausePlayback()
    }

    func seek(to seconds: Double) {
        playbackIntentGeneration &+= 1
        cancelHardwareDecoderRecovery(
            resetRequirement: false,
            restoreSuspendedPlayback: true
        )
        gpuRenderer.seek(to: seconds)
        scheduleHardwareDecoderRecoveryAfterForeground(reason: "seek-requested")
        emitPositionUpdate(force: true)
    }

    func seek(by seconds: Double) {
        playbackIntentGeneration &+= 1
        cancelHardwareDecoderRecovery(
            resetRequirement: false,
            restoreSuspendedPlayback: true
        )
        gpuRenderer.seek(by: seconds)
        scheduleHardwareDecoderRecoveryAfterForeground(reason: "relative-seek-requested")
        emitPositionUpdate(force: true)
    }

    func setSpeed(_ speed: Double) {
        gpuRenderer.setSpeed(speed)
    }

    func getSpeed() -> Double {
        gpuRenderer.getSpeed()
    }

    func getAudioTracksDetailed() -> [(Int, String, String)] {
        gpuRenderer.audioTracks().map {
            ($0.id, TrueHDAudioPolicy.trackLabel(
                existingLabel: PlaybackAudioTrackLabel.title(
                    id: $0.id, title: $0.title, language: $0.language, codec: $0.codec,
                    channelLayout: $0.audioChannelLayout, channelCount: $0.audioChannelCount
                ),
                codec: $0.codec,
                codecProfile: ""
            ), $0.language)
        }
    }

    func getAudioTracks() -> [(Int, String)] {
        getAudioTracksDetailed().map { ($0.0, $0.1) }
    }

    func getCurrentAudioTrackId() -> Int {
        gpuRenderer.currentAudioTrackID()
    }

    func setAudioTrack(id: Int) {
        playbackIntentGeneration &+= 1
        cancelHardwareDecoderRecovery(
            resetRequirement: false,
            restoreSuspendedPlayback: true
        )
        gpuRenderer.setAudioTrack(id: id)
        scheduleHardwareDecoderRecoveryAfterForeground(reason: "audio-track-requested")

        delegate?.rendererDidChangeTracks(self)
    }

    func getSubtitleTracks() -> [(Int, String)] {
        getSubtitleTracksDetailed().map { ($0.0, $0.1) }
    }

    func getSubtitleTracksDetailed() -> [(Int, String, String, Bool)] {
        gpuRenderer.subtitleTracks().map {
            ($0.id, PlaybackSubtitleTrackLabel.title(
                id: $0.id, title: $0.sourceTitle, language: $0.language,
                isForced: $0.isForced, isExternal: $0.isExternal
            ), $0.codec, false)
        }
    }

    func getSubtitleTrackDiagnostics() -> [PlayerSubtitleTrackDiagnostic] {
        gpuRenderer.subtitleTracks().map {
            PlayerSubtitleTrackDiagnostic(
                id: $0.id, displayName: PlaybackSubtitleTrackLabel.title(
                    id: $0.id, title: $0.sourceTitle, language: $0.language,
                    isForced: $0.isForced, isExternal: $0.isExternal
                ), sourceTitle: $0.sourceTitle,
                language: $0.language, codec: $0.codec, external: $0.isExternal,
                defaultTrack: $0.isDefault, forced: $0.isForced, selected: $0.selected
            )
        }
    }

    func getCurrentSubtitleTrackId() -> Int {
        gpuRenderer.currentSubtitleTrackID()
    }

    func setSubtitleTrack(id: Int) {
        gpuRenderer.setSubtitleTrack(id: id)
        lastNotifiedSubtitleTrackId = id

        delegate?.renderer(self, subtitleTrackDidChange: id)
        delegate?.rendererDidChangeTracks(self)
    }

    func disableSubtitles() {
        gpuRenderer.disableSubtitles()
        lastNotifiedSubtitleTrackId = -1
        delegate?.renderer(self, subtitleTrackDidChange: -1)
    }

    func refreshSubtitleOverlay() {
        applySubtitleStyle(lastAppliedSubtitleStyle)
    }

    func loadExternalSubtitles(urls: [String], names: [String]?, enforce: Bool) {
        gpuRenderer.loadExternalSubtitles(urls: urls, names: names, selectFirst: enforce)
        delegate?.rendererDidChangeTracks(self)
    }

    func loadExternalSubtitles(urls: [String], names: [String]?, enforce: Bool, headersByURL: [String: [String: String]]) {
        gpuRenderer.loadExternalSubtitles(urls: urls, names: names, selectFirst: enforce, headersByURL: headersByURL)
        delegate?.rendererDidChangeTracks(self)
    }

    func prefetchExternalSubtitles(urls: [String], headersByURL: [String: [String: String]], allowsCellularAccess: Bool) {
        gpuRenderer.prefetchExternalSubtitles(urls: urls, headersByURL: headersByURL, allowsCellularAccess: allowsCellularAccess)
    }

    func isExternalSubtitleSelected(url: String) -> Bool? {
        gpuRenderer.currentExternalSubtitleURL() == url
    }

    func applySubtitleStyle(_ style: SubtitleStyle) {
        lastAppliedSubtitleStyle = style
        gpuRenderer.applySubtitleStyle(
            MPVMetalSampleBufferSubtitleStyle(
                foregroundColor: style.foregroundColor.cgColor,
                strokeColor: style.strokeColor.cgColor,
                strokeWidth: style.strokeWidth,
                fontSize: sampleBufferBumpedSubtitleFontSize(style.fontSize),
                isVisible: style.isVisible,
                position: PlayerSubtitleAppearance.mpvPosition(for: style.verticalOffset),
                verticalMargin: PlayerSubtitleAppearance.mpvMargin(for: style.verticalOffset),
                assOverride: experimentalSubtitleASSOverrideValue(isMetalRenderer: true, style: style),
                captionBackground: style.closedCaptionBackground,
                delaySeconds: PlayerSubtitleTiming.sanitized(style.delaySeconds)
            )
        )
        _ = gpuRenderer.command(["set", "sub-ass-vsfilter-blur-compat", subtitlePerformanceModeActive(isMetalRenderer: true) ? "no" : "yes"])
    }

    func applyAudioFilterChain(_ chain: String) {
        Logger.shared.log("[MPVGPUPlayerBridge] applyAudioFilterChain \(chain.isEmpty ? "(cleared)" : chain)", type: "MPV")

        gpuRenderer.setAudioFilterChain(chain)
    }

    func currentPlaybackDiagnostics() -> MetalPlaybackDiagnostics {
        let d = gpuRenderer.diagnosticsSnapshot()
        let transfer = d.videoTransferFunction.lowercased()
        let primaries = d.videoColorPrimaries.lowercased()
        // Only update the cached range when the snapshot actually
        // carries colour metadata; an empty transient snapshot must
        // not flip HDR back to a fabricated "SDR".
        if !transfer.isEmpty || !primaries.isEmpty || d.videoSignalPeak > 0 {
            let isHDR = d.videoSignalPeak > 1.0
                || transfer.contains("pq")
                || transfer.contains("2084")
                || transfer.contains("hlg")
                || primaries.contains("2020")
            lastKnownOverlayIsHDR = isHDR
            lastKnownOverlayRangeText = isHDR ? (transfer.contains("hlg") ? "HDR HLG" : "HDR PQ") : "SDR"
        }
        let isHDR = lastKnownOverlayIsHDR
        let rangeText = lastKnownOverlayRangeText ?? "\u{2014}"
        let pixelFormat = d.videoPixelFormat.lowercased()
        let highBitDepth = isHDR
            || pixelFormat.contains("10")
            || pixelFormat.contains("12")
            || pixelFormat.contains("16")
        if d.videoWidth > 0 { lastKnownSourceWidth = d.videoWidth }
        if d.videoHeight > 0 { lastKnownSourceHeight = d.videoHeight }
        let sourceSize: CGSize = (lastKnownSourceWidth > 0 && lastKnownSourceHeight > 0)
            ? CGSize(width: CGFloat(lastKnownSourceWidth), height: CGFloat(lastKnownSourceHeight))
            : .zero
        let renderSize: CGSize = sourceSize != .zero
            ? sourceSize
            : gpuRenderer.inlineLayer.drawableSize
        if let codec = d.videoCodec?.trimmingCharacters(in: .whitespacesAndNewlines),
           !codec.isEmpty {
            lastKnownOverlayCodec = codec
        }
        if let rpu = d.videoHasDolbyVisionRPU {
            lastKnownOverlayDolbyVisionRPU = rpu
        }
        let hardwareDecoder = d.hardwareDecoder.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hardwareDecoder.isEmpty {
            lastKnownOverlayHardwareDecoder = hardwareDecoder
        }
        // Do not query the live MPV track list from the UI's one-second
        // performance-overlay refresh. The track query can contend with the
        // playback core and stall video presentation on some devices.
        let subtitleCodec: String? = nil
        return MetalPlaybackDiagnostics(
            sourceSize: sourceSize,
            renderSize: renderSize,
            isHDR: isHDR,
            dynamicRangeText: rangeText,
            videoCodec: lastKnownOverlayCodec,
            videoHasDolbyVisionRPU: lastKnownOverlayDolbyVisionRPU,
            highBitDepthActive: highBitDepth,
            subtitleCodec: subtitleCodec,
            hardwareDecoder: lastKnownOverlayHardwareDecoder
        )
    }
    func canStartSampleBufferPictureInPicture() -> Bool {
        true
    }

    func preparePictureInPicture() async throws {
        Logger.shared.log(
            "[MPVGPUPlayerBridge] PiP prepare begin renderer={\(pictureInPictureDebugSnapshot())}",
            type: "MPV"
        )
        do {
            try await gpuRenderer.preparePictureInPicture()
        } catch {
            Logger.shared.log(
                "[MPVGPUPlayerBridge] PiP prepare failed error=\(error) renderer={\(pictureInPictureDebugSnapshot())}",
                type: "MPV"
            )
            throw error
        }
        let diagnostics = gpuRenderer.diagnosticsSnapshot()
        logPictureInPictureDiagnosticsIfNeeded(diagnostics, reason: "prepare-ready")
        Logger.shared.log(
            "[MPVGPUPlayerBridge] PiP prepare ready renderer={\(pictureInPictureDebugSnapshot())}",
            type: "MPV"
        )
    }

    func prepareForPictureInPictureStart() {
        requestLegacyPictureInPicturePreparation(reason: "prepare-pip")
    }

    func finishPictureInPicture() {
        Logger.shared.log(
            "[MPVGPUPlayerBridge] PiP legacy finish requested renderer={\(pictureInPictureDebugSnapshot())}",
            type: "MPV"
        )
        isPictureInPictureActive = false
        setInlineVideoHidden(false)
        gpuRenderer.endPictureInPicture(restoringInlinePlayback: true)
        setPictureInPictureVideoHidden(true)
        scheduleHardwareDecoderRecoveryAfterForeground(reason: "pip-legacy-finish")
    }

    func finishPictureInPictureAndWait(restoringInlinePlayback: Bool) async -> Bool {
        let expectedCallbackGeneration = callbackGeneration
        let expectedLoadGeneration = gpuLoadGeneration
        Logger.shared.log(
            "[MPVGPUPlayerBridge] PiP restore begin inline=\(restoringInlinePlayback) callbackGeneration=\(expectedCallbackGeneration) loadGeneration=\(expectedLoadGeneration) renderer={\(pictureInPictureDebugSnapshot())}",
            type: "MPV"
        )
        isPictureInPictureActive = false
        if restoringInlinePlayback {

            setInlineVideoHidden(false)
        }
        let restored = await gpuRenderer.endPictureInPictureAndWait(
            restoringInlinePlayback: restoringInlinePlayback
        )
        let callbackGenerationIsCurrent = callbackGeneration == expectedCallbackGeneration
        let loadGenerationIsCurrent = gpuLoadGeneration == expectedLoadGeneration

        let recoveryPermissionIsCurrent = !requiresHardwareDecoderRecoveryAfterBackground
            || permitsHardwareDecoderRecoveryInForeground
        let transitionIsCurrent = !Task.isCancelled
            && isRunning
            && callbackGenerationIsCurrent
            && loadGenerationIsCurrent
            && recoveryPermissionIsCurrent
        if transitionIsCurrent {

            setPictureInPictureVideoHidden(true)
        }
        let accepted = restored && transitionIsCurrent
        Logger.shared.log(
            "[MPVGPUPlayerBridge] PiP restore end nativeRestored=\(restored) accepted=\(accepted) running=\(isRunning) cancelled=\(Task.isCancelled) callbackCurrent=\(callbackGenerationIsCurrent) loadCurrent=\(loadGenerationIsCurrent) recoveryPermissionCurrent=\(recoveryPermissionIsCurrent) renderer={\(pictureInPictureDebugSnapshot())}",
            type: "MPV"
        )
        if restoringInlinePlayback, transitionIsCurrent {

            scheduleHardwareDecoderRecoveryAfterForeground(reason: "pip-restore-finished")
        }
        return accepted
    }

    private func setInlineVideoHidden(_ hidden: Bool) {
        let apply: () -> Void = { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.gpuRenderer.inlineLayer.isHidden = hidden
            CATransaction.commit()
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    private func setPictureInPictureVideoHidden(_ hidden: Bool) {
        let apply: () -> Void = { [weak self] in
            guard let self else { return }
            let layer = self.gpuRenderer.pictureInPictureDisplayLayer
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.isHidden = hidden
            layer.opacity = hidden ? 0 : 1
            layer.zPosition = hidden ? -1 : 1
            CATransaction.commit()
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    func setPictureInPictureSourcePreparedForAutomaticStart(_ prepared: Bool) {
        guard !isPictureInPictureActive else { return }
        let apply: () -> Void = { [weak self] in
            guard let self, !self.isPictureInPictureActive else { return }
            let layer = self.gpuRenderer.pictureInPictureDisplayLayer
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.isHidden = !prepared
            layer.opacity = prepared ? 1 : 0

            layer.zPosition = -1
            CATransaction.commit()
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    func primePictureInPictureFrames(reason: String) {
        requestLegacyPictureInPicturePreparation(reason: reason)
    }

    private func requestLegacyPictureInPicturePreparation(reason: String) {

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.preparePictureInPicture()
                Logger.shared.log(
                    "[MPVGPUPlayerBridge] legacy PiP request ready reason=\(reason) \(self.pictureInPictureDebugSnapshot())",
                    type: "MPV"
                )
            } catch {
                Logger.shared.log(
                    "[MPVGPUPlayerBridge] legacy PiP request failed reason=\(reason) error=\(error)",
                    type: "MPV"
                )
            }
        }
    }

    @discardableResult
    func activatePictureInPictureLayer() -> Bool {

        guard !isPictureInPictureActive else { return true }
        setPictureInPictureVideoHidden(false)
        gpuRenderer.beginPictureInPicture()
        let diagnostics = gpuRenderer.diagnosticsSnapshot()
        guard case .active = diagnostics.pictureInPictureState else {

            isPictureInPictureActive = false
            setInlineVideoHidden(false)
            setPictureInPictureVideoHidden(true)
            let state = String(describing: diagnostics.pictureInPictureState)
            Logger.shared.log(
                "[MPVGPUPlayerBridge] PiP activation rejected nativeState=\(state) renderer={\(pictureInPictureDebugSnapshot())}",
                type: "MPV"
            )
            pictureInPictureStopRequestHandler?("native-activation-not-active-\(state)")
            return false
        }
        isPictureInPictureActive = true
        setInlineVideoHidden(true)
        Logger.shared.log(
            "[MPVGPUPlayerBridge] PiP activate renderer={\(pictureInPictureDebugSnapshot())}",
            type: "MPV"
        )
        return true
    }

    func isPictureInPicturePrimed() -> Bool {
        switch gpuRenderer.diagnosticsSnapshot().pictureInPictureState {
        case .ready, .active:
            return true
        default:
            return false
        }
    }

    func updatePictureInPictureRenderSize(_ size: CGSize) {
        gpuRenderer.updatePictureInPictureRenderSize(size)
    }

    func waitForPictureInPictureTimelineUpdate() async {
        await gpuRenderer.waitForPictureInPictureTimelineUpdate()
    }

    func setPictureInPictureStopRequestHandler(_ handler: ((String) -> Void)?) {
        pictureInPictureStopRequestHandler = handler
    }

    func prioritizeAppExitPictureInPictureOverDecoderRecovery() {
        guard isRunning else { return }
        permitsHardwareDecoderRecoveryInForeground = false
        cancelHardwareDecoderRecovery(
            resetRequirement: false,
            restoreSuspendedPlayback: true
        )
        gpuRenderer.yieldHardwareDecoderRecoveryToPictureInPicture()
        Logger.shared.log(
            "[MPVGPUPlayerBridge] app-exit PiP took track ownership from foreground decoder recovery",
            type: "MPV"
        )
    }

    func noteApplicationDidEnterBackground() {
        guard isRunning, currentURL != nil else { return }
        let wasAlreadyArmed = requiresHardwareDecoderRecoveryAfterBackground
        if !hardwareDecoderRecoveryCompletions.isEmpty {
            completePendingForegroundRecoveryCallbacks(success: false)
        }
        cancelHardwareDecoderRecovery(
            resetRequirement: false,
            restoreSuspendedPlayback: true
        )
        hardwareDecoderOwnershipRetryCount = 0
        requiresHardwareDecoderRecoveryAfterBackground = true
        permitsHardwareDecoderRecoveryInForeground = false
        if !wasAlreadyArmed {
            Logger.shared.log(
                "[MPVGPUPlayerBridge] armed hardware-only decoder recovery after background loadGeneration=\(gpuLoadGeneration)",
                type: "MPV"
            )
        }
    }

    func noteApplicationDidBecomeActive() {
        guard isRunning else { return }
        permitsHardwareDecoderRecoveryInForeground = true
    }

    func resumeForegroundRendering(reason: String) {
        guard isRunning else { return }
        recoverForegroundRendering(reason: reason) { _ in }
    }

    func recoverForegroundRendering(reason: String, completion: @escaping (Bool) -> Void) {
        guard isRunning, currentURL != nil else {
            completion(false)
            return
        }
        ensureAudioSessionActive()
        reapplyInlineLayout()
        noteApplicationDidBecomeActive()
        guard !isPictureInPictureActive else {
            Logger.shared.log(
                "[MPVGPUPlayerBridge] foreground recovery deferred until PiP returns inline reason=\(reason)",
                type: "MPV"
            )
            hardwareDecoderRecoveryCompletions.append(completion)
            return
        }
        guard requiresHardwareDecoderRecoveryAfterBackground else {
            completion(true)
            return
        }
        hardwareDecoderRecoveryCompletions.append(completion)
        scheduleHardwareDecoderRecoveryAfterForeground(reason: reason)
    }

    private func cancelHardwareDecoderRecovery(
        resetRequirement: Bool,
        restoreSuspendedPlayback: Bool
    ) {
        invalidateHardwareDecoderRecoveryPlaybackSuspension(
            restoringPlayback: restoreSuspendedPlayback
        )
        hardwareDecoderRecoveryAttemptID &+= 1
        hardwareDecoderRecoverySynchronizationAttemptID = nil
        hardwareDecoderRecoveryTask?.cancel()
        hardwareDecoderRecoveryTask = nil
        hardwareDecoderRecoveryPlaybackRetryPending = false
        finishPendingHardwareDecoderRecoveryAttempt()
        if resetRequirement {
            requiresHardwareDecoderRecoveryAfterBackground = false
            permitsHardwareDecoderRecoveryInForeground = false
            hardwareDecoderOwnershipRetryCount = 0
            completePendingForegroundRecoveryCallbacks(success: false)
        }
    }

    private func scheduleHardwareDecoderRecoveryAfterForeground(reason: String) {
        guard isRunning,
              currentURL != nil,
              requiresHardwareDecoderRecoveryAfterBackground,
              permitsHardwareDecoderRecoveryInForeground,
              !isPictureInPictureActive,
              hardwareDecoderRecoveryTask == nil,
              hardwareDecoderRecoveryLateOutputWatchdogTask == nil,
              pendingHardwareDecoderRecoveryEpoch == nil else {
            return
        }

        hardwareDecoderRecoveryAttemptID &+= 1
        hardwareDecoderRecoveryPlaybackRetryPending = false
        let attemptID = hardwareDecoderRecoveryAttemptID
        let expectedCallbackGeneration = callbackGeneration
        let expectedLoadGeneration = gpuLoadGeneration
        Logger.shared.log(
            "[MPVGPUPlayerBridge] hardware-only foreground recovery scheduled reason=\(reason) callbackGeneration=\(expectedCallbackGeneration) loadGeneration=\(expectedLoadGeneration)",
            type: "MPV"
        )
        hardwareDecoderRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.performHardwareDecoderRecovery(
                reason: reason,
                attemptID: attemptID,
                expectedCallbackGeneration: expectedCallbackGeneration,
                expectedLoadGeneration: expectedLoadGeneration
            )
            guard self.hardwareDecoderRecoveryAttemptID == attemptID else { return }
            if case .deferredOwnership = outcome {
                guard self.hardwareDecoderOwnershipRetryCount < 30,
                      self.hardwareDecoderRecoveryContextIsCurrent(
                    attemptID: attemptID,
                    expectedCallbackGeneration: expectedCallbackGeneration,
                    expectedLoadGeneration: expectedLoadGeneration
                ) else {
                    self.hardwareDecoderRecoveryTask = nil
                    Logger.shared.log(
                        "[MPVGPUPlayerBridge] foreground recovery ownership did not settle within the bounded retry window reason=\(reason)",
                        type: "MPV"
                    )
                    self.completePendingForegroundRecoveryCallbacks(success: false)
                    return
                }
                self.hardwareDecoderOwnershipRetryCount += 1
                do {
                    try await Task.sleep(nanoseconds: 100_000_000)
                } catch {
                    return
                }
                guard self.hardwareDecoderRecoveryContextIsCurrent(
                    attemptID: attemptID,
                    expectedCallbackGeneration: expectedCallbackGeneration,
                    expectedLoadGeneration: expectedLoadGeneration
                ) else { return }
                self.hardwareDecoderRecoveryTask = nil
                self.scheduleHardwareDecoderRecoveryAfterForeground(
                    reason: "\(reason)-ownership-retry"
                )
                return
            }
            self.hardwareDecoderRecoveryTask = nil
            if self.hardwareDecoderRecoveryPlaybackRetryPending,
               !self.isPaused,
               !self.isLoading {
                self.scheduleHardwareDecoderRecoveryAfterForeground(
                    reason: "\(reason)-playback-ready"
                )
            }

        }
    }

    private func noteHardwareDecoderRecoveryPlaybackReady(reason: String) {
        guard requiresHardwareDecoderRecoveryAfterBackground,
              permitsHardwareDecoderRecoveryInForeground else { return }
        hardwareDecoderRecoveryPlaybackRetryPending = true
        scheduleHardwareDecoderRecoveryAfterForeground(reason: reason)
    }

    private func performHardwareDecoderRecovery(
        reason: String,
        attemptID: UInt64,
        expectedCallbackGeneration: UInt64,
        expectedLoadGeneration: UInt64
    ) async -> HardwareDecoderRecoveryOutcome {
#if DEBUG && os(iOS) && targetEnvironment(simulator)
        let allowsSoftwareDecoding = ProcessInfo.processInfo.environment["LUNA_DEBUG_HWDEC"] == "no"
#else
        let allowsSoftwareDecoding = false
#endif
        let validation = await gpuRenderer.validateForegroundVideoAfterSystemResume(
            allowsSoftwareDecoding: allowsSoftwareDecoding
        )
        guard hardwareDecoderRecoveryContextIsCurrent(
            attemptID: attemptID,
            expectedCallbackGeneration: expectedCallbackGeneration,
            expectedLoadGeneration: expectedLoadGeneration
        ) else { return .finished }
        switch validation {
        case .healthy(let decoder):
            completeHardwareDecoderRecovery(
                decoder: decoder,
                path: "non-destructive-inline-validation",
                reason: reason
            )
            return .finished
        case .playbackDeferred(let decoder):
            Logger.shared.log(
                "[MPVGPUPlayerBridge] foreground decoder validation deferred until playback resumes decoder=\(decoder) reason=\(reason)",
                type: "MPV"
            )
            return .deferredPlayback
        case .transitionBusy:
            Logger.shared.log(
                "[MPVGPUPlayerBridge] foreground validation deferred while PiP/load owns video reason=\(reason)",
                type: "MPV"
            )
            return .deferredOwnership
        case .decoderUnavailable(let decoder):
            Logger.shared.log(
                "[MPVGPUPlayerBridge] foreground validation found no active VideoToolbox decoder current=\(decoder.isEmpty ? "empty" : decoder) reason=\(reason)",
                type: "MPV"
            )
        case .timelineUnhealthy(let decoder):
            Logger.shared.log(
                "[MPVGPUPlayerBridge] foreground audio/video timeline validation failed decoder=\(decoder) reason=\(reason); reconstructing and resynchronizing playback",
                type: "MPV"
            )
        case .inlinePresentationTimedOut(let decoder):
            Logger.shared.log(
                "[MPVGPUPlayerBridge] foreground inline validation timed out decoder=\(decoder) reason=\(reason)",
                type: "MPV"
            )
        case .unavailable:
            Logger.shared.log(
                "[MPVGPUPlayerBridge] foreground inline validation unavailable; using bounded hardware-only recovery reason=\(reason)",
                type: "MPV"
            )
        }

        guard !isPaused, !isLoading else {
            Logger.shared.log(
                "[MPVGPUPlayerBridge] destructive decoder recovery deferred paused=\(isPaused) loading=\(isLoading) reason=\(reason)",
                type: "MPV"
            )
            return .deferredPlayback
        }

        let suspendedPlayback = suspendPlaybackForHardwareDecoderRecoveryIfNeeded()
        defer { resumePlaybackAfterHardwareDecoderRecoveryIfNeeded(suspendedPlayback) }

        let configuredOrderSubmission = await submitHardwareDecoderRecovery(
            strategy: .configuredOrder,
            label: "direct-first",
            attemptID: attemptID,
            expectedCallbackGeneration: expectedCallbackGeneration,
            expectedLoadGeneration: expectedLoadGeneration
        )
        let configuredOrderEpoch: UInt64
        switch configuredOrderSubmission {
        case .accepted(let epoch):
            configuredOrderEpoch = epoch
            beginPendingHardwareDecoderRecoveryAttempt(epoch: epoch)
        case .transitionBusy:
            guard hardwareDecoderRecoveryContextIsCurrent(
                attemptID: attemptID,
                expectedCallbackGeneration: expectedCallbackGeneration,
                expectedLoadGeneration: expectedLoadGeneration
            ) else { return .finished }
            Logger.shared.log(
                "[MPVGPUPlayerBridge] hardware-only foreground recovery deferred reason=\(reason): load or PiP ownership did not settle",
                type: "MPV"
            )
            return .deferredOwnership
        case .unavailable:
            guard hardwareDecoderRecoveryContextIsCurrent(
                attemptID: attemptID,
                expectedCallbackGeneration: expectedCallbackGeneration,
                expectedLoadGeneration: expectedLoadGeneration
            ) else { return .finished }
            failHardwareDecoderRecovery(
                reason: reason,
                detail: "no selected video track or configured VideoToolbox path was available"
            )
            return .finished
        case .commandFailed:
            guard hardwareDecoderRecoveryContextIsCurrent(
                attemptID: attemptID,
                expectedCallbackGeneration: expectedCallbackGeneration,
                expectedLoadGeneration: expectedLoadGeneration
            ) else { return .finished }
            failHardwareDecoderRecovery(
                reason: reason,
                detail: "mpv rejected the direct-first decoder reconstruction"
            )
            return .finished
        case .cancelled:
            return .finished
        }

        switch await awaitVideoToolboxProof(
            for: configuredOrderEpoch,
            attemptID: attemptID,
            expectedCallbackGeneration: expectedCallbackGeneration,
            expectedLoadGeneration: expectedLoadGeneration
        ) {
        case .videoToolbox(let decoder):
            if await synchronizeHardwareDecoderRecovery(
                epoch: configuredOrderEpoch,
                reason: reason,
                attemptID: attemptID,
                expectedCallbackGeneration: expectedCallbackGeneration,
                expectedLoadGeneration: expectedLoadGeneration
            ) {
                completeHardwareDecoderRecovery(decoder: decoder, path: "direct-first-synchronized", reason: reason)
            }
            return .finished
        case .timedOut:

            Logger.shared.log(
                "[MPVGPUPlayerBridge] direct VideoToolbox recovery awaiting decoded output; copy path not forced reason=\(reason)",
                type: "MPV"
            )
            scheduleHardwareDecoderRecoveryLateOutputWatchdog(
                epoch: configuredOrderEpoch,
                reason: reason,
                attemptID: attemptID,
                expectedCallbackGeneration: expectedCallbackGeneration,
                expectedLoadGeneration: expectedLoadGeneration
            )
            return .waitingForOutput
        case .cancelled:
            finishPendingHardwareDecoderRecoveryAttempt()
            return .finished
        case .outputWithoutVideoToolbox(let decoder):
            finishPendingHardwareDecoderRecoveryAttempt()
            Logger.shared.log(
                "[MPVGPUPlayerBridge] direct VideoToolbox recovery output used hwdec-current=\(decoder.isEmpty ? "empty" : decoder); trying hardware copy path once reason=\(reason)",
                type: "MPV"
            )
        }

        let copySubmission = await submitHardwareDecoderRecovery(
            strategy: .copyOnly,
            label: "copy-only",
            attemptID: attemptID,
            expectedCallbackGeneration: expectedCallbackGeneration,
            expectedLoadGeneration: expectedLoadGeneration
        )
        let copyEpoch: UInt64
        switch copySubmission {
        case .accepted(let epoch):
            copyEpoch = epoch
            beginPendingHardwareDecoderRecoveryAttempt(epoch: epoch)
        case .transitionBusy:
            guard hardwareDecoderRecoveryContextIsCurrent(
                attemptID: attemptID,
                expectedCallbackGeneration: expectedCallbackGeneration,
                expectedLoadGeneration: expectedLoadGeneration
            ) else { return .finished }
            Logger.shared.log(
                "[MPVGPUPlayerBridge] copy-path recovery deferred because PiP or loading reclaimed video ownership reason=\(reason)",
                type: "MPV"
            )
            return .deferredOwnership
        case .unavailable:
            guard hardwareDecoderRecoveryContextIsCurrent(
                attemptID: attemptID,
                expectedCallbackGeneration: expectedCallbackGeneration,
                expectedLoadGeneration: expectedLoadGeneration
            ) else { return .finished }
            failHardwareDecoderRecovery(
                reason: reason,
                detail: "the configured decoder list does not contain a VideoToolbox copy path"
            )
            return .finished
        case .commandFailed:
            guard hardwareDecoderRecoveryContextIsCurrent(
                attemptID: attemptID,
                expectedCallbackGeneration: expectedCallbackGeneration,
                expectedLoadGeneration: expectedLoadGeneration
            ) else { return .finished }
            failHardwareDecoderRecovery(
                reason: reason,
                detail: "mpv rejected the copy-path decoder reconstruction"
            )
            return .finished
        case .cancelled:
            return .finished
        }

        switch await awaitVideoToolboxProof(
            for: copyEpoch,
            attemptID: attemptID,
            expectedCallbackGeneration: expectedCallbackGeneration,
            expectedLoadGeneration: expectedLoadGeneration
        ) {
        case .videoToolbox(let decoder):
            if await synchronizeHardwareDecoderRecovery(
                epoch: copyEpoch,
                reason: reason,
                attemptID: attemptID,
                expectedCallbackGeneration: expectedCallbackGeneration,
                expectedLoadGeneration: expectedLoadGeneration
            ) {
                completeHardwareDecoderRecovery(decoder: decoder, path: "copy-only-synchronized", reason: reason)
            }
            return .finished
        case .outputWithoutVideoToolbox(let decoder):
            failHardwareDecoderRecovery(
                reason: reason,
                detail: "the copy path produced output without VideoToolbox (hwdec-current=\(decoder.isEmpty ? "empty" : decoder))"
            )
            return .finished
        case .timedOut:
            let decoder = gpuRenderer.diagnosticsSnapshot().hardwareDecoder
            failHardwareDecoderRecovery(
                reason: reason,
                detail: "neither VideoToolbox path produced decoded output (hwdec-current=\(decoder.isEmpty ? "empty" : decoder))"
            )
            return .finished
        case .cancelled:
            finishPendingHardwareDecoderRecoveryAttempt()
            return .finished
        }
    }

    private func submitHardwareDecoderRecovery(
        strategy: MPVGPUPlayerHardwareDecoderRecoveryStrategy,
        label: String,
        attemptID: UInt64,
        expectedCallbackGeneration: UInt64,
        expectedLoadGeneration: UInt64
    ) async -> MPVGPUPlayerHardwareDecoderRecoverySubmission {

        guard hardwareDecoderRecoveryContextIsCurrent(
            attemptID: attemptID,
            expectedCallbackGeneration: expectedCallbackGeneration,
            expectedLoadGeneration: expectedLoadGeneration
        ) else { return .cancelled }
        let submission = await gpuRenderer.recreateHardwareDecoderAfterSystemResume(
            strategy: strategy
        )
        if case .accepted(let epoch) = submission {
            Logger.shared.log(
                "[MPVGPUPlayerBridge] submitted hardware decoder track reconstruction path=\(label) epoch=\(epoch)",
                type: "MPV"
            )
        }
        return submission
    }

    private func awaitVideoToolboxProof(
        for epoch: UInt64,
        attemptID: UInt64,
        expectedCallbackGeneration: UInt64,
        expectedLoadGeneration: UInt64
    ) async -> HardwareDecoderRecoveryProof {

        var decoderObservedWithoutVideoToolbox: String?
        for _ in 0..<60 {
            guard hardwareDecoderRecoveryContextIsCurrent(
                attemptID: attemptID,
                expectedCallbackGeneration: expectedCallbackGeneration,
                expectedLoadGeneration: expectedLoadGeneration
            ) else { return .cancelled }
            if hasHardwareDecoderRecoveryObservedDecoder,
               lastHardwareDecoderRecoveryObservedEpoch == epoch {
                let decoder = lastHardwareDecoderRecoveryObservedDecoder ?? ""
                if Self.isVideoToolboxDecoder(decoder) {
                    return .videoToolbox(decoder)
                }

                decoderObservedWithoutVideoToolbox = decoder
            } else if lastHardwareDecoderRecoveryOutputEpoch == epoch {
                let decoder = gpuRenderer.diagnosticsSnapshot().hardwareDecoder
                if Self.isVideoToolboxDecoder(decoder) {
                    return .videoToolbox(decoder)
                }
                decoderObservedWithoutVideoToolbox = decoder
            }
            do {
                try await Task.sleep(nanoseconds: 50_000_000)
            } catch {
                return .cancelled
            }
        }

        guard hardwareDecoderRecoveryContextIsCurrent(
            attemptID: attemptID,
            expectedCallbackGeneration: expectedCallbackGeneration,
            expectedLoadGeneration: expectedLoadGeneration
        ) else { return .cancelled }
        if hasHardwareDecoderRecoveryObservedDecoder,
           lastHardwareDecoderRecoveryObservedEpoch == epoch {
            let decoder = lastHardwareDecoderRecoveryObservedDecoder ?? ""
            if Self.isVideoToolboxDecoder(decoder) {
                return .videoToolbox(decoder)
            }
            decoderObservedWithoutVideoToolbox = decoder
        } else if lastHardwareDecoderRecoveryOutputEpoch == epoch {
            let decoder = gpuRenderer.diagnosticsSnapshot().hardwareDecoder
            if Self.isVideoToolboxDecoder(decoder) {
                return .videoToolbox(decoder)
            }
            decoderObservedWithoutVideoToolbox = decoder
        }
        if let decoderObservedWithoutVideoToolbox {
            return .outputWithoutVideoToolbox(decoderObservedWithoutVideoToolbox)
        }
        return .timedOut
    }

    private func scheduleHardwareDecoderRecoveryLateOutputWatchdog(
        epoch: UInt64,
        reason: String,
        attemptID: UInt64,
        expectedCallbackGeneration: UInt64,
        expectedLoadGeneration: UInt64,
        delayNanoseconds: UInt64 = 5_000_000_000
    ) {
        hardwareDecoderRecoveryLateOutputWatchdogTask?.cancel()
        hardwareDecoderRecoveryLateOutputWatchdogTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard let self else { return }
            self.hardwareDecoderRecoveryLateOutputWatchdogTask = nil
            guard self.pendingHardwareDecoderRecoveryEpoch == epoch,
                  self.hardwareDecoderRecoveryContextIsCurrent(
                    attemptID: attemptID,
                    expectedCallbackGeneration: expectedCallbackGeneration,
                    expectedLoadGeneration: expectedLoadGeneration
                  ) else { return }

            if self.lastHardwareDecoderRecoveryOutputEpoch == epoch {
                let decoder = self.gpuRenderer.diagnosticsSnapshot().hardwareDecoder
                if Self.isVideoToolboxDecoder(decoder) {
                    let suspension = self.suspendPlaybackForHardwareDecoderRecoveryIfNeeded()
                    defer { self.resumePlaybackAfterHardwareDecoderRecoveryIfNeeded(suspension) }
                    if await self.synchronizeHardwareDecoderRecovery(
                        epoch: epoch,
                        reason: reason,
                        attemptID: attemptID,
                        expectedCallbackGeneration: expectedCallbackGeneration,
                        expectedLoadGeneration: expectedLoadGeneration
                    ) {
                        self.completeHardwareDecoderRecovery(
                            decoder: decoder,
                            path: "direct-first-late-output-synchronized",
                            reason: reason
                        )
                    }
                } else {
                    self.finishPendingHardwareDecoderRecoveryAttempt()
                    self.scheduleHardwareDecoderRecoveryAfterForeground(
                        reason: "\(reason)-late-output-without-videotoolbox"
                    )
                }
                return
            }

            if self.isPaused {

                self.finishPendingHardwareDecoderRecoveryAttempt()
                Logger.shared.log(
                    "[MPVGPUPlayerBridge] hardware-only recovery deferred until playback resumes because the bounded proof window ended while paused reason=\(reason)",
                    type: "MPV"
                )
                return
            }

            self.failHardwareDecoderRecovery(
                reason: reason,
                detail: "the direct path produced no decoded output within the bounded recovery window"
            )
        }
    }

    private func hardwareDecoderRecoveryContextIsCurrent(
        attemptID: UInt64,
        expectedCallbackGeneration: UInt64,
        expectedLoadGeneration: UInt64
    ) -> Bool {
        hardwareDecoderRecoveryAttemptID == attemptID
            && callbackGeneration == expectedCallbackGeneration
            && gpuLoadGeneration == expectedLoadGeneration
            && isRunning
            && currentURL != nil
            && requiresHardwareDecoderRecoveryAfterBackground
            && permitsHardwareDecoderRecoveryInForeground
    }

    private static func isVideoToolboxDecoder(_ decoder: String) -> Bool {
        switch decoder.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "videotoolbox", "videotoolbox-copy":
            return true
        default:
            return false
        }
    }

    private func synchronizeHardwareDecoderRecovery(
        epoch: UInt64,
        reason: String,
        attemptID: UInt64,
        expectedCallbackGeneration: UInt64,
        expectedLoadGeneration: UInt64
    ) async -> Bool {
        guard hardwareDecoderRecoverySynchronizationAttemptID == nil,
              hardwareDecoderRecoveryContextIsCurrent(
            attemptID: attemptID,
            expectedCallbackGeneration: expectedCallbackGeneration,
            expectedLoadGeneration: expectedLoadGeneration
        ) else { return false }
        hardwareDecoderRecoverySynchronizationAttemptID = attemptID
        defer {
            if hardwareDecoderRecoverySynchronizationAttemptID == attemptID {
                hardwareDecoderRecoverySynchronizationAttemptID = nil
            }
        }
        let expectedIntentGeneration = playbackIntentGeneration
        let synchronized = await gpuRenderer.synchronizeHardwareDecoderRecoveryAfterSystemResume(
            epoch: epoch
        )
        guard hardwareDecoderRecoveryContextIsCurrent(
            attemptID: attemptID,
            expectedCallbackGeneration: expectedCallbackGeneration,
            expectedLoadGeneration: expectedLoadGeneration
        ), playbackIntentGeneration == expectedIntentGeneration else { return false }
        guard synchronized else {
            failHardwareDecoderRecovery(
                reason: reason,
                detail: "the reconstructed decoder could not restore a common audio/video timeline",
                playbackError: "Playback could not resynchronize after returning to the app. Playback was paused."
            )
            return false
        }
        return true
    }

    private func completeHardwareDecoderRecovery(decoder: String, path: String, reason: String) {
        finishPendingHardwareDecoderRecoveryAttempt()
        requiresHardwareDecoderRecoveryAfterBackground = false
        permitsHardwareDecoderRecoveryInForeground = false
        hardwareDecoderOwnershipRetryCount = 0
        lastLoggedDecode = ""
        Logger.shared.log(
            "[MPVGPUPlayerBridge] hardware-only foreground recovery confirmed decoder=\(decoder) path=\(path) reason=\(reason)",
            type: "MPV"
        )
        logDecodeEngagement()
        completePendingForegroundRecoveryCallbacks(success: true)
    }

    private func failHardwareDecoderRecovery(reason: String, detail: String, playbackError: String? = nil) {
        finishPendingHardwareDecoderRecoveryAttempt()

        requiresHardwareDecoderRecoveryAfterBackground = false
        permitsHardwareDecoderRecoveryInForeground = false
        hardwareDecoderOwnershipRetryCount = 0
        Logger.shared.log(
            "[MPVGPUPlayerBridge] hardware-only foreground recovery failed reason=\(reason) detail=\(detail); software fallback remains disabled",
            type: "MPV"
        )
        if !isPaused {
            pausePlayback()
        }
        delegate?.renderer(
            self,
            didFailWithError: playbackError ?? "Hardware decoder unavailable after returning to the app. Playback was paused because software decoding is disabled."
        )
        completePendingForegroundRecoveryCallbacks(success: false)
    }

    private func beginPendingHardwareDecoderRecoveryAttempt(epoch: UInt64) {
        pendingHardwareDecoderRecoveryEpoch = epoch
        lastHardwareDecoderRecoveryOutputEpoch = nil
        lastHardwareDecoderRecoveryObservedEpoch = nil
        lastHardwareDecoderRecoveryObservedDecoder = nil
        hasHardwareDecoderRecoveryObservedDecoder = false
    }

    private func finishPendingHardwareDecoderRecoveryAttempt() {
        hardwareDecoderRecoveryLateOutputWatchdogTask?.cancel()
        hardwareDecoderRecoveryLateOutputWatchdogTask = nil
        let epoch = pendingHardwareDecoderRecoveryEpoch
        pendingHardwareDecoderRecoveryEpoch = nil
        lastHardwareDecoderRecoveryOutputEpoch = nil
        lastHardwareDecoderRecoveryObservedEpoch = nil
        lastHardwareDecoderRecoveryObservedDecoder = nil
        hasHardwareDecoderRecoveryObservedDecoder = false
        if let epoch {
            _ = gpuRenderer.finishHardwareDecoderRecoveryAttempt(epoch: epoch)
        }
    }

    private func completePendingForegroundRecoveryCallbacks(success: Bool) {
        guard !hardwareDecoderRecoveryCompletions.isEmpty else { return }
        let completions = hardwareDecoderRecoveryCompletions
        hardwareDecoderRecoveryCompletions.removeAll(keepingCapacity: true)
        completions.forEach { $0(success) }
    }

    private func suspendPlaybackForHardwareDecoderRecoveryIfNeeded()
        -> HardwareDecoderRecoveryPlaybackSuspension {
        hardwareDecoderRecoverySuspensionGeneration &+= 1
        let suspension = HardwareDecoderRecoveryPlaybackSuspension(
            shouldResume: !isPaused,
            playbackIntentGeneration: playbackIntentGeneration,
            suspensionGeneration: hardwareDecoderRecoverySuspensionGeneration,
            callbackGeneration: callbackGeneration,
            loadGeneration: gpuLoadGeneration
        )
        guard suspension.shouldResume else { return suspension }

        suppressesHardwareDecoderRecoveryPauseCallbacks = true
        gpuRenderer.pause(preservingHardwareDecoderRecovery: true)
        return suspension
    }

    private func resumePlaybackAfterHardwareDecoderRecoveryIfNeeded(
        _ suspension: HardwareDecoderRecoveryPlaybackSuspension
    ) {
        guard suspension.shouldResume else { return }

        guard suspension.suspensionGeneration == hardwareDecoderRecoverySuspensionGeneration else {
            return
        }
        guard suspension.playbackIntentGeneration == playbackIntentGeneration,
              suspension.callbackGeneration == callbackGeneration,
              suspension.loadGeneration == gpuLoadGeneration,
              isRunning else {
            suppressesHardwareDecoderRecoveryPauseCallbacks = false
            return
        }

        gpuRenderer.play(preservingHardwareDecoderRecovery: true)
        let expectedIntentGeneration = suspension.playbackIntentGeneration
        let expectedSuspensionGeneration = suspension.suspensionGeneration
        let expectedCallbackGeneration = suspension.callbackGeneration
        let expectedLoadGeneration = suspension.loadGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self,
                  self.playbackIntentGeneration == expectedIntentGeneration,
                  self.hardwareDecoderRecoverySuspensionGeneration == expectedSuspensionGeneration,
                  self.callbackGeneration == expectedCallbackGeneration,
                  self.gpuLoadGeneration == expectedLoadGeneration,
                  self.isRunning else { return }
            self.suppressesHardwareDecoderRecoveryPauseCallbacks = false
        }
    }

    private func invalidateHardwareDecoderRecoveryPlaybackSuspension(
        restoringPlayback: Bool
    ) {
        hardwareDecoderRecoverySuspensionGeneration &+= 1
        guard suppressesHardwareDecoderRecoveryPauseCallbacks else { return }
        if restoringPlayback, !isPaused, isRunning {
            gpuRenderer.play()
            let expectedIntentGeneration = playbackIntentGeneration
            let expectedSuspensionGeneration = hardwareDecoderRecoverySuspensionGeneration
            let expectedCallbackGeneration = callbackGeneration
            let expectedLoadGeneration = gpuLoadGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self,
                      self.playbackIntentGeneration == expectedIntentGeneration,
                      self.hardwareDecoderRecoverySuspensionGeneration == expectedSuspensionGeneration,
                      self.callbackGeneration == expectedCallbackGeneration,
                      self.gpuLoadGeneration == expectedLoadGeneration,
                      self.isRunning else { return }
                self.suppressesHardwareDecoderRecoveryPauseCallbacks = false
            }
        } else {
            suppressesHardwareDecoderRecoveryPauseCallbacks = false
        }
    }

    func applyHDRConfiguration(reason: String) {
        guard isRunning else { return }
        let diagnostics = gpuRenderer.diagnosticsSnapshot()
        let gamma = diagnostics.videoTransferFunction.lowercased()
        let primaries = diagnostics.videoColorPrimaries.lowercased()
        let isHDRSource = diagnostics.videoSignalPeak > 1.0
            || gamma == "pq" || gamma == "hlg" || gamma == "st2084"
            || primaries == "bt.2020"

        let mode = Settings.shared.mpvHDRMode
        let wantsPassthrough: Bool
        switch mode {
        case .sdr:
            wantsPassthrough = false
        case .hdr:
            wantsPassthrough = isHDRSource
        case .auto:
            wantsPassthrough = isHDRSource && displaySupportsEDR()
        }

        let signature = "\(mode.rawValue)|\(gamma)|\(primaries)|\(wantsPassthrough)"
        guard signature != lastHDRConfigurationSignature else { return }
        lastHDRConfigurationSignature = signature

        _ = gpuRenderer.command(["set", "target-colorspace-hint", wantsPassthrough ? "yes" : "no"])
        let layer = gpuRenderer.inlineLayer
        let applyEDR = {
            if #available(iOS 16.0, *) { layer.wantsExtendedDynamicRangeContent = wantsPassthrough }
        }
        if Thread.isMainThread { applyEDR() } else { DispatchQueue.main.async(execute: applyEDR) }

        Logger.shared.log("[MPVGPUPlayerBridge] HDR config reason=\(reason) mode=\(mode.rawValue) gamma=\(gamma.isEmpty ? "nil" : gamma) primaries=\(primaries.isEmpty ? "nil" : primaries) hdrSource=\(isHDRSource) passthrough=\(wantsPassthrough)", type: "MPV")
    }

    private func refreshHDRConfigurationForCurrentDisplayIfNeeded(reason: String) {
        guard isRunning else { return }
        let screen = currentDisplayScreen()
        let supportsEDR: Bool
        if #available(iOS 16.0, *) {
            supportsEDR = screen.potentialEDRHeadroom > 1.0
        } else {
            supportsEDR = false
        }
        let signature = "\(ObjectIdentifier(screen))|\(screen.traitCollection.displayGamut.rawValue)|\(supportsEDR)"
        guard signature != lastHDRDisplayEnvironmentSignature else { return }
        lastHDRDisplayEnvironmentSignature = signature

        lastHDRConfigurationSignature = ""
        applyHDRConfiguration(reason: reason)
    }

    private func currentDisplayScreen() -> UIScreen {
        hostView.window?.screen
            ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
            ?? UIScreen.main
    }

    private func displaySupportsEDR() -> Bool {
        guard #available(iOS 16.0, *) else { return false }
        return currentDisplayScreen().potentialEDRHeadroom > 1.0
    }

    private func ensureAudioSessionActive() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormAudio)
            try session.setActive(true)
            lunaApplyPreferredOutputChannels(log: { Logger.shared.log("[MPVGPUPlayerBridge] \($0)", type: "MPV") })
            LunaAudioRouteWatcher.shared.ensureInstalled()
        } catch {
            Logger.shared.log("[MPVGPUPlayerBridge] failed to activate AVAudioSession: \(error)", type: "MPV")
        }
    }

    func pictureInPictureDebugSnapshot() -> String {
        let d = gpuRenderer.diagnosticsSnapshot()
        let layer = gpuRenderer.pictureInPictureDisplayLayer
        let frameCount = d.pictureInPictureEnqueuedFrameCount
        let selectedBackend = d.selectedPictureInPictureBackend?.rawValue ?? "unselected"
        let fallbackReason = sanitizedPictureInPictureDiagnosticText(d.pictureInPictureFallbackReason)
        let backend = sanitizedPictureInPictureDiagnosticText(d.backendDescription)
        let codec = d.videoCodec.isEmpty ? "unresolved" : d.videoCodec
        let pixelFormat = d.videoPixelFormat.isEmpty ? "unresolved" : d.videoPixelFormat
        let hardwareDecoder = d.hardwareDecoder.isEmpty ? "unresolved" : d.hardwareDecoder
        return "mode=gpu-next-inline presentation=\(d.presentationMode.rawValue) vo=\(d.inlineVideoOutput) api=\(d.inlineGPUAPI) ctx=\(d.inlineGPUContext) backend={\(backend)} decode={codec=\(codec) hw=\(hardwareDecoder) pixel=\(pixelFormat) size=\(d.videoWidth)x\(d.videoHeight)} running=\(isRunning) paused=\(isPaused) loading=\(isLoading) ready=\(isReadyToSeek) pip=\(isPictureInPictureActive) pipState=\(pictureInPictureStateDescription(d.pictureInPictureState)) preference=\(d.pictureInPictureBackendPreference.rawValue) selected=\(selectedBackend) fallback=\(fallbackReason) instances=\(d.activeMPVInstanceCount) generation=\(d.pictureInPicturePreparationGeneration) prepareMs=\(String(format: "%.1f", d.pictureInPicturePreparationLatency * 1_000)) pos=\(String(format: "%.2f", d.currentTime))/\(String(format: "%.2f", d.duration)) pipFrames=\(frameCount) schedulerCoalesced=\(d.schedulerCoalescedRequestCount) backpressureDrops=\(d.backpressureDropCount) poolDrops=\(d.poolExhaustionDropCount) staleDrops=\(d.staleGenerationDropCount) inFlight=\(d.inFlightGPUFrameCount) gpuMs=\(String(format: "%.2f", d.lastGPULatencyMilliseconds)) epoch=\(d.timelineEpoch) rate=\(String(format: "%.2f", d.timelineRate)) pipResize=\(d.pictureInPictureResizeRequestCount)/\(d.pictureInPictureResizeApplicationCount)/\(d.pictureInPictureResizeCoalescedCount) inlineResize=\(d.inlineResizeRequestCount)/\(d.inlineResizeApplicationCount)/\(d.inlineResizeCoalescedCount) audioRecoveries=\(d.audioRecoveryCount) sourceLayer={hidden=\(layer.isHidden) opacity=\(String(format: "%.2f", layer.opacity)) status=\(layer.status.rawValue) ready=\(layer.isReadyForMoreMediaData) timebase=\(layer.controlTimebase != nil)}"
    }

    private func logPictureInPictureDiagnosticsIfNeeded(
        _ diagnostics: MPVGPUPlayerRendererDiagnostics,
        reason: String
    ) {
        let selectedBackend = diagnostics.selectedPictureInPictureBackend?.rawValue ?? "unselected"
        let fallbackReason = sanitizedPictureInPictureDiagnosticText(
            diagnostics.pictureInPictureFallbackReason
        )
        let transitionSignature = [
            pictureInPictureStateDescription(diagnostics.pictureInPictureState),
            diagnostics.pictureInPictureBackendPreference.rawValue,
            selectedBackend,
            fallbackReason,
            String(diagnostics.activeMPVInstanceCount)
        ].joined(separator: "|")
        let pressureTotal = diagnostics.backpressureDropCount
            + diagnostics.poolExhaustionDropCount
            + diagnostics.staleGenerationDropCount
        let transitionChanged = transitionSignature != lastLoggedPictureInPictureDiagnosticsSignature
        let pressureDelta = pressureTotal - lastLoggedPictureInPicturePressureTotal
        let pressureMilestone = pressureTotal != lastLoggedPictureInPicturePressureTotal
            && (pressureTotal <= 3 || pressureDelta >= 60 || pressureDelta < 0)
        let audioRecoveryChanged = diagnostics.audioRecoveryCount != lastLoggedAudioRecoveryCount
        guard transitionChanged || pressureMilestone || audioRecoveryChanged else { return }

        lastLoggedPictureInPictureDiagnosticsSignature = transitionSignature
        lastLoggedPictureInPicturePressureTotal = pressureTotal
        lastLoggedAudioRecoveryCount = diagnostics.audioRecoveryCount
        Logger.shared.log(
            "[MPVGPUPlayerBridge] PiP diagnostics reason=\(reason) state=\(pictureInPictureStateDescription(diagnostics.pictureInPictureState)) preference=\(diagnostics.pictureInPictureBackendPreference.rawValue) selected=\(selectedBackend) fallback=\(fallbackReason) instances=\(diagnostics.activeMPVInstanceCount) generation=\(diagnostics.pictureInPicturePreparationGeneration) prepareMs=\(String(format: "%.1f", diagnostics.pictureInPicturePreparationLatency * 1_000)) frames=\(diagnostics.pictureInPictureEnqueuedFrameCount) schedulerCoalesced=\(diagnostics.schedulerCoalescedRequestCount) backpressureDrops=\(diagnostics.backpressureDropCount) poolDrops=\(diagnostics.poolExhaustionDropCount) staleDrops=\(diagnostics.staleGenerationDropCount) inFlight=\(diagnostics.inFlightGPUFrameCount) gpuMs=\(String(format: "%.2f", diagnostics.lastGPULatencyMilliseconds)) epoch=\(diagnostics.timelineEpoch) rate=\(String(format: "%.2f", diagnostics.timelineRate)) pipResize=\(diagnostics.pictureInPictureResizeRequestCount)/\(diagnostics.pictureInPictureResizeApplicationCount)/\(diagnostics.pictureInPictureResizeCoalescedCount) audioRecoveries=\(diagnostics.audioRecoveryCount)",
            type: "MPV"
        )
    }

    private func pictureInPictureStateDescription(_ state: MPVPictureInPictureState) -> String {
        switch state {
        case .idle:
            return "idle"
        case .preparing(let generation):
            return "preparing(\(generation))"
        case .ready(let generation):
            return "ready(\(generation))"
        case .active(let generation):
            return "active(\(generation))"
        case .restoring(let generation):
            return "restoring(\(generation))"
        case .failed(let generation, let reason):
            return "failed(\(generation),\(sanitizedPictureInPictureDiagnosticText(reason)))"
        }
    }

    private func sanitizedPictureInPictureDiagnosticText(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "none" }
        return text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    private func startPositionUpdateTimer() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.startPositionUpdateTimer() }
            return
        }
        positionUpdateTimer?.invalidate()
        let timer = Timer(timeInterval: positionUpdateInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.emitPositionUpdate(force: false)
            }
        }
        positionUpdateTimer = timer
        RunLoop.main.add(timer, forMode: .default)
        emitPositionUpdate(force: true)
    }

    private func stopPositionUpdateTimer() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.stopPositionUpdateTimer() }
            return
        }
        positionUpdateTimer?.invalidate()
        positionUpdateTimer = nil
    }

    private func emitPositionUpdate(force: Bool) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.emitPositionUpdate(force: force) }
            return
        }
        guard isRunning else { return }
        refreshSourceVideoDimensionsIfPending()
        logFrameDeliveryIfNeeded(reason: "periodic")
        if shouldFenceFreshIPadStartup {
            let freshPosition = gpuRenderer.currentTime
            if freshPosition.isFinite,
               freshPosition > 0.01,
               abs(freshPosition - positionAtLoadStart) > 0.01 {
                hasConfirmedFreshPositionForCurrentLoad = true
                completeFreshIPadStartupFenceIfNeeded(
                    reason: "fresh-position",
                    currentLoadConfirmed: true
                )
            }
        }
        guard !isAwaitingReadyForCurrentLoad else { return }

        if pendingInitialSeek != nil, gpuRenderer.duration > 0 {
            applyPendingInitialSeekIfNeeded(reason: "duration-known")
            return
        }

        if !hasConfirmedFreshPositionForCurrentLoad {
            if gpuRenderer.currentTime != positionAtLoadStart {
                hasConfirmedFreshPositionForCurrentLoad = true
            } else {
                return
            }
        }
        let now = CACurrentMediaTime()
        guard force || now - lastPositionUpdateAt >= positionUpdateInterval else { return }
        lastPositionUpdateAt = now
        delegate?.renderer(self, didUpdatePosition: gpuRenderer.currentTime, duration: gpuRenderer.duration)
    }

    private func applyPendingInitialSeekIfNeeded(reason: String) {
        guard let initialSeek = pendingInitialSeek else { return }
        if initialSeek > 0, !(gpuRenderer.duration > 0) {
            Logger.shared.log("[MPVGPUPlayerBridge] deferring pending initial seek \(String(format: "%.2f", initialSeek))s reason=\(reason) durationUnknown", type: "MPV")
            return
        }
        pendingInitialSeek = nil
        Logger.shared.log("[MPVGPUPlayerBridge] applying pending initial seek \(String(format: "%.2f", initialSeek))s reason=\(reason)", type: "MPV")
        gpuRenderer.seek(to: initialSeek)
        emitPositionUpdate(force: true)
    }

    private func markReadyIfNeeded(reason: String) {
        guard !isReadyToSeek else { return }
        isReadyToSeek = true
        isAwaitingReadyForCurrentLoad = false
        applyPendingInitialSeekIfNeeded(reason: reason)
        delegate?.renderer(self, didBecomeReadyToSeek: true)
        notifyTrackChangesIfNeeded(reason: "ready-\(reason)")
    }

    private var isPhysicalIPad: Bool {
#if targetEnvironment(simulator)
        return false
#else
        return UIDevice.current.userInterfaceIdiom == .pad
#endif
    }

    private var shouldFenceFreshIPadStartup: Bool {
        isPhysicalIPad
            && currentURL != nil
            && pendingInitialSeek == nil
            && isAwaitingReadyForCurrentLoad
    }

    private func deferFreshIPadStartupIfNeeded(state: String) -> Bool {
        guard shouldFenceFreshIPadStartup else { return false }
        isLoading = true
        hasDeferredFreshIPadPlaybackState = true
        delegate?.renderer(self, didChangeLoading: true)
        if !didLogFreshIPadStartupFence {
            didLogFreshIPadStartupFence = true
            Logger.shared.log(
                "[MPVGPUPlayerBridge] deferring fresh iPad 0:00 startup state=\(state) until current-load video reconfigure or clock movement",
                type: "MPV"
            )
        }

        if hasObservedVideoReconfigureForCurrentLoad {
            completeFreshIPadStartupFenceIfNeeded(
                reason: "video-reconfigure-observed",
                currentLoadConfirmed: true
            )
        }
        return true
    }

    private func completeFreshIPadStartupFenceIfNeeded(
        reason: String,
        currentLoadConfirmed: Bool
    ) {
        guard isPhysicalIPad,
              currentURL != nil,
              pendingInitialSeek == nil,
              hasDeferredFreshIPadPlaybackState,
              currentLoadConfirmed,
              isAwaitingReadyForCurrentLoad else { return }
        Logger.shared.log(
            "[MPVGPUPlayerBridge] completing fresh iPad 0:00 startup fence reason=\(reason)",
            type: "MPV"
        )
        isLoading = false
        hasDeferredFreshIPadPlaybackState = false
        delegate?.renderer(self, didChangeLoading: false)
        delegate?.renderer(self, didChangePause: isPaused)
        markReadyIfNeeded(reason: reason)
    }

    private func notifyTrackChangesIfNeeded(reason: String) {
        let audioTracks = gpuRenderer.audioTracks()
        let subtitleTracks = gpuRenderer.subtitleTracks()
        let selectedAudio = audioTracks.first(where: { $0.selected })?.id ?? gpuRenderer.currentAudioTrackID()
        let selectedSubtitle = subtitleTracks.first(where: { $0.selected })?.id ?? gpuRenderer.currentSubtitleTrackID()
        let audioSignature = audioTracks
            .map { "\($0.id):\($0.title):\($0.language):\($0.codec):\($0.audioChannelLayout):\($0.audioChannelCount):\($0.selected)" }
            .joined(separator: "|")
        let subtitleSignature = subtitleTracks
            .map { "\($0.id):\($0.title):\($0.language):\($0.codec):\($0.selected)" }
            .joined(separator: "|")
        let signature = "audio=\(selectedAudio)[\(audioSignature)]|sub=\(selectedSubtitle)[\(subtitleSignature)]"

        guard signature != lastTrackListSignature else { return }
        lastTrackListSignature = signature

        guard !audioTracks.isEmpty || !subtitleTracks.isEmpty else { return }
        Logger.shared.log("[MPVGPUPlayerBridge] tracks changed reason=\(reason) audio=\(audioTracks.count) selectedAudio=\(selectedAudio) subs=\(subtitleTracks.count) selectedSub=\(selectedSubtitle)", type: "MPV")

        let previousSubtitleTrackId = lastNotifiedSubtitleTrackId
        if selectedSubtitle != previousSubtitleTrackId {
            lastNotifiedSubtitleTrackId = selectedSubtitle
            if selectedSubtitle >= 0 || previousSubtitleTrackId != nil {
                delegate?.renderer(self, subtitleTrackDidChange: selectedSubtitle)
            }
        }
        delegate?.rendererDidChangeTracks(self)
    }

    private func handleState(_ state: MPVGPUPlayerRendererState) {
        let label = "\(state)"
        if label != lastLoggedState {
            lastLoggedState = label
            Logger.shared.log("[MPVGPUPlayerBridge] state=\(label)", type: "MPV")
        }
        if suppressesHardwareDecoderRecoveryPauseCallbacks {
            switch state {
            case .paused:

                return
            case .playing:
                suppressesHardwareDecoderRecoveryPauseCallbacks = false
                isPaused = false
                isLoading = false
                delegate?.renderer(self, didChangeLoading: false)
                markReadyIfNeeded(reason: "hardware-decoder-recovery-resumed")
                noteHardwareDecoderRecoveryPlaybackReady(
                    reason: "hardware-decoder-recovery-state-playing"
                )
                return
            default:
                break
            }
        }
        switch state {
        case .starting, .loading:
            isLoading = true
            delegate?.renderer(self, didChangeLoading: true)
        case .playing:
            isPaused = false
            if deferFreshIPadStartupIfNeeded(state: "playing") { return }
            isLoading = false
            delegate?.renderer(self, didChangeLoading: false)
            delegate?.renderer(self, didChangePause: false)
            markReadyIfNeeded(reason: "playing")
            noteHardwareDecoderRecoveryPlaybackReady(reason: "state-playing")
        case .paused:
            isPaused = true
            if deferFreshIPadStartupIfNeeded(state: "paused") {
                return
            }
            isLoading = false
            delegate?.renderer(self, didChangeLoading: false)
            delegate?.renderer(self, didChangePause: true)

            if currentURL != nil { markReadyIfNeeded(reason: "paused") }
        case .pictureInPicture:
            isLoading = false
            delegate?.renderer(self, didChangeLoading: false)
        case .ready:
            isLoading = false
            delegate?.renderer(self, didChangeLoading: false)
        case .failed(let message):
            delegate?.renderer(self, didFailWithError: message)
        case .idle, .stopping, .stopped:
            break
        }
    }
}
#endif

#if LUNA_MPVKIT_MOLTENVK_INLINE_RENDERER && LUNA_MPVKIT_SAMPLE_BUFFER_PIP_BRIDGE
struct MPVMetalSampleBufferQualityProfile: Equatable {
    let name: String
    let maximumFrameSize: CGSize
    let preferredPiPFramesPerSecond: Int

    let allowsHighBitDepthHDR: Bool

    let renderScale: CGFloat
    let isAutomatic: Bool
    let reason: String

    private static let fullQualityMaximumFrameSize = CGSize(width: 3840, height: 2160)

    var logDescription: String {
        let sizeText = "\(Int(maximumFrameSize.width))x\(Int(maximumFrameSize.height))"
        let scaleText = String(format: "%.2f", renderScale)
        return "profile=\(name) maxFrame=\(sizeText) renderScale=\(scaleText) pipCap=\(preferredPiPFramesPerSecond) highBitDepthHDR=\(allowsHighBitDepthHDR) automatic=\(isAutomatic) reason=\(reason)"
    }

    var isThermallyReduced: Bool {
        isAutomatic && renderScale < 0.999
    }

    func hasSameRenderSettings(as other: MPVMetalSampleBufferQualityProfile) -> Bool {
        maximumFrameSize == other.maximumFrameSize
            && preferredPiPFramesPerSecond == other.preferredPiPFramesPerSecond
            && allowsHighBitDepthHDR == other.allowsHighBitDepthHDR
            && isAutomatic == other.isAutomatic
            && abs(renderScale - other.renderScale) < 0.001
    }

    static func sharp(reason: String, isAutomatic: Bool = false) -> MPVMetalSampleBufferQualityProfile {
        MPVMetalSampleBufferQualityProfile(
            name: "Sharp",
            maximumFrameSize: fullQualityMaximumFrameSize,
            preferredPiPFramesPerSecond: 30,
            allowsHighBitDepthHDR: true,
            renderScale: 1.0,
            isAutomatic: isAutomatic,
            reason: reason
        )
    }

    static func balanced(reason: String, isAutomatic: Bool = false) -> MPVMetalSampleBufferQualityProfile {
        MPVMetalSampleBufferQualityProfile(
            name: "Balanced",
            maximumFrameSize: CGSize(width: 2560, height: 1440),
            preferredPiPFramesPerSecond: 30,
            allowsHighBitDepthHDR: true,
            renderScale: 0.82,
            isAutomatic: isAutomatic,
            reason: reason
        )
    }

    static func lowHeat(reason: String, isAutomatic: Bool = false) -> MPVMetalSampleBufferQualityProfile {
        MPVMetalSampleBufferQualityProfile(
            name: "Low Heat",
            maximumFrameSize: CGSize(width: 1600, height: 900),
            preferredPiPFramesPerSecond: 24,
            allowsHighBitDepthHDR: false,
            renderScale: 0.62,
            isAutomatic: isAutomatic,
            reason: reason
        )
    }

}

final class MPVSampleBufferPiPBridge: PlayerRenderer {
    enum RendererError: Error {
        case sampleBufferUnavailable
    }

    static var isAvailable: Bool {
        MPVMetalSampleBufferRenderer.isSupported
    }

    weak var delegate: MPVNativeRendererDelegate?

    private let displayLayer: AVSampleBufferDisplayLayer
    private let sampleRenderer: MPVMetalSampleBufferRenderer
    private var qualityProfile: MPVMetalSampleBufferQualityProfile

    private var isInteractiveRenderThrottleActive = false
    private static let interactiveThrottleFPS = 30
    private let placeholderView = UIView(frame: .zero)
    private var currentPreset: PlayerPreset?
    private var currentURL: URL?
    private var currentHeaders: [String: String]?
    private var pendingInitialSeek: Double?
    private var lastAppliedSubtitleStyle: SubtitleStyle = .default
    private var isRunning = false
    private var isPaused = true
    private var isReadyToSeek = false
    private var isLoading = false
    private var isAwaitingReadyForCurrentLoad = true
    private var sampleBufferLoadGeneration = 0
    private var sampleBufferNativeLoadGeneration: UInt64?

    private var callbackGeneration: UInt64 = 0
    private var didLogFreshIPadStartupFence = false
    private var hasDeferredFreshIPadPlaybackState = false
    private var positionUpdateTimer: Timer?
    private var lastPositionUpdateAt: CFTimeInterval = 0
    private let positionUpdateInterval: CFTimeInterval = 0.5
    private var lastLoggedSampleBufferState = ""
    // Last real overlay values for this load (see GPU bridge).
    // This renderer's diagnostics expose no codec or Dolby
    // Vision RPU field, so Resolution is the last real frame
    // size; codec/RPU stay nil (truly unknown here).
    private var lastKnownOverlayFrameSize: CGSize = .zero
    private var lastKnownOverlayRangeText: String?
    private var lastKnownOverlayIsHDR = false
    private var lastLoggedDiagnosticsFrameCount = 0
    private var lastLoggedDiagnosticsFailures = 0
    private var lastSubtitleTrackSignature = ""
    private var lastNotifiedSubtitleTrackID: Int?

    var isPausedState: Bool { isPaused }
    var currentTime: Double { sampleRenderer.currentTime }
    var duration: Double { sampleRenderer.duration }

    var activeQualityProfileName: String { qualityProfile.name }
    var supportsBitmapSubtitleTracks: Bool {
        MPVRenderBackendSupport.metalBitmapSubtitlesAllowed
    }
    var prefersPictureInPictureLayerActivationBeforeStart: Bool { false }

    init(displayLayer: AVSampleBufferDisplayLayer, qualityProfile: MPVMetalSampleBufferQualityProfile) {
        self.displayLayer = displayLayer
        self.qualityProfile = qualityProfile
        let screen = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first ?? UIScreen.main
        let nativeScale = screen.nativeScale > 0 ? screen.nativeScale : screen.scale
        let configuration = Self.sampleBufferConfiguration(for: qualityProfile, screen: screen)
        let targetFPS = configuration.targetFPS
        let pipFramesPerSecond = configuration.pipFramesPerSecond
        let options = configuration.options
        self.sampleRenderer = MPVMetalSampleBufferRenderer(displayLayer: displayLayer, options: options)
        Logger.shared.log("[MPVSampleBufferPiPBridge] configured sample-buffer fps=\(targetFPS) pipFPS=\(pipFramesPerSecond) \(qualityProfile.logDescription)", type: "MPV")
        placeholderView.backgroundColor = .clear
        placeholderView.isUserInteractionEnabled = false
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
        displayLayer.contentsScale = nativeScale
    }

    func getRenderingView() -> UIView {

        if displayLayer.superlayer !== placeholderView.layer {
            displayLayer.removeFromSuperlayer()
            displayLayer.frame = placeholderView.bounds
            displayLayer.zPosition = 0
            placeholderView.layer.addSublayer(displayLayer)
        }
        displayLayer.isHidden = false
        displayLayer.opacity = 1.0
        return placeholderView
    }

    func renderingLayoutDidChange(containerSize: CGSize) {
        let updateLayout = { [weak self] in
            guard let self else { return }
            let screen = self.placeholderView.window?.screen ?? UIScreen.main
            let scale = screen.nativeScale > 0 ? screen.nativeScale : screen.scale
            self.displayLayer.contentsScale = scale
            self.displayLayer.frame = CGRect(origin: .zero, size: containerSize)
            if self.isRunning {
                self.sampleRenderer.primeFrames(reason: "layout-change", count: 2)
            }
        }
        if Thread.isMainThread {
            updateLayout()
        } else {
            DispatchQueue.main.async(execute: updateLayout)
        }
    }

    func start() throws {
        guard !isRunning else { return }
        callbackGeneration &+= 1
        let callbackGeneration = callbackGeneration
        sampleRenderer.onStateChange = { [weak self] state in
            DispatchQueue.main.async {
                guard let self, self.callbackGeneration == callbackGeneration else { return }
                self.handleSampleBufferState(state)
            }
        }
        sampleRenderer.onPlaybackEndForGeneration = { [weak self] generation in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isRunning,
                      self.callbackGeneration == callbackGeneration,
                      self.sampleBufferNativeLoadGeneration == generation else { return }
                self.delegate?.rendererDidReachEnd(self)
            }
        }
        sampleRenderer.onError = { [weak self] message in
            DispatchQueue.main.async {
                guard let self, self.callbackGeneration == callbackGeneration else { return }
                self.delegate?.renderer(self, didFailWithError: message)
            }
        }
        sampleRenderer.onDiagnostics = { [weak self] diagnostics in
            guard let self else { return }
            let generation = self.sampleBufferLoadGeneration
            DispatchQueue.main.async {
                guard self.callbackGeneration == callbackGeneration,
                      self.sampleBufferLoadGeneration == generation else { return }
                self.logDiagnosticsIfNeeded(diagnostics)
                self.notifySubtitleTrackChangesIfNeeded()
                let liveDiagnostics = self.sampleRenderer.diagnosticsSnapshot()
                self.completeFreshIPadStartupFenceIfNeeded(
                    reason: "first-frame",
                    currentLoadConfirmed: liveDiagnostics.frameCount > 0
                )
            }
        }
        try sampleRenderer.start()
        for (name, value) in lunaMPVOptionsDecodingTrueHD(
            MPVDolbyPlaybackSettings(defaults: ProfileSettingsStore.active).options
        ) {
            _ = sampleRenderer.command(["set", name, value])
        }
        isRunning = true
        startPositionUpdateTimer()
    }

    func stop() {
        callbackGeneration &+= 1
        sampleRenderer.stop()
        stopPositionUpdateTimer()
        sampleRenderer.onStateChange = nil
        sampleRenderer.onPlaybackEndForGeneration = nil
        sampleRenderer.onError = nil
        sampleRenderer.onDiagnostics = nil
        isRunning = false
        isReadyToSeek = false
        isLoading = false
        isAwaitingReadyForCurrentLoad = true
        sampleBufferLoadGeneration += 1
        sampleBufferNativeLoadGeneration = nil
        lastSubtitleTrackSignature = ""
        lastNotifiedSubtitleTrackID = nil
        didLogFreshIPadStartupFence = false
        hasDeferredFreshIPadPlaybackState = false
        lastPositionUpdateAt = 0
        lastLoggedSampleBufferState = ""
        lastLoggedDiagnosticsFrameCount = 0
        lastLoggedDiagnosticsFailures = 0
    }

    func waitUntilStopped() async {
        await sampleRenderer.waitUntilStopped()
    }

    func load(url: URL, with preset: PlayerPreset, headers: [String: String]?) {
        currentURL = url
        currentPreset = preset
        currentHeaders = headers
        sampleBufferLoadGeneration += 1
        sampleBufferNativeLoadGeneration = nil
        lastSubtitleTrackSignature = ""
        lastNotifiedSubtitleTrackID = nil
        lastKnownOverlayFrameSize = .zero
        lastKnownOverlayRangeText = nil
        lastKnownOverlayIsHDR = false
        applyPreset(preset)
        isReadyToSeek = false
        isLoading = true
        isAwaitingReadyForCurrentLoad = true
        didLogFreshIPadStartupFence = false
        hasDeferredFreshIPadPlaybackState = false
        delegate?.renderer(self, didChangeLoading: true)
        isPaused = false
        sampleRenderer.load(url, headers: headers)
        sampleBufferNativeLoadGeneration = sampleRenderer.currentLoadGeneration
        sampleRenderer.play()
    }

    func reloadCurrentItem() {
        guard let currentURL, let currentPreset else { return }
        load(url: currentURL, with: currentPreset, headers: currentHeaders)
    }

    func applyPreset(_ preset: PlayerPreset) {
        currentPreset = preset
        for command in preset.commands {
            _ = sampleRenderer.command(command)
        }
    }

    func prepareInitialSeek(to seconds: Double?) {
        pendingInitialSeek = seconds.map { max(0, $0) }
        if isReadyToSeek {
            applyPendingInitialSeekIfNeeded(reason: "prepare-ready")
        }
    }

    func performanceOverlaySnapshot() -> String {
        let snapshot = sampleRenderer.diagnosticsSnapshot()
        return "MPV sample-buffer-pip \(isPaused ? "paused" : "playing")\(isLoading ? " loading" : "") \(qualityProfile.name)\npos \(String(format: "%.1f", sampleRenderer.currentTime))/\(String(format: "%.1f", sampleRenderer.duration))\nframes \(snapshot.frameCount) attempts \(snapshot.renderAttemptCount) failures \(snapshot.renderFailureCount)\nlayer \(snapshot.displayLayerStatus) ready=\(snapshot.displayLayerReadyForMoreMediaData) moltenVKProbe=\(snapshot.metalCompatibilityProbeSucceeded)\nbackend \(snapshot.presentationBackend.rawValue) api=\(snapshot.renderAPI) source=\(snapshot.sourcePixelFormatDescription) pixel=\(snapshot.pixelFormatDescription) hdr=\(snapshot.hdrMetadataApplied) highBitDepth=\(snapshot.highBitDepthRenderingActive) highBitDepthFailures=\(snapshot.highBitDepthRenderingFailureCount) moltenVKFrames=\(snapshot.metalPresentationFrameCount) moltenVKFailures=\(snapshot.metalPresentationFailureCount)"
    }

#if LUNA_MPVKIT_METAL_LIVE_QUALITY_RECONFIGURE
    @discardableResult
    func updateSampleBufferQualityProfile(_ newProfile: MPVMetalSampleBufferQualityProfile) -> Bool {
        guard !qualityProfile.hasSameRenderSettings(as: newProfile) else {
            qualityProfile = newProfile
            return false
        }
        let screen = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first ?? UIScreen.main
        let configuration = Self.sampleBufferConfiguration(for: newProfile, screen: screen)
        qualityProfile = newProfile
        var options = configuration.options

        if isInteractiveRenderThrottleActive {
            options.preferredFramesPerSecond = min(options.preferredFramesPerSecond, Self.interactiveThrottleFPS)
        }
        sampleRenderer.updateOptions(options)
        Logger.shared.log("[MPVSampleBufferPiPBridge] live sample-buffer profile update fps=\(options.preferredFramesPerSecond) pipFPS=\(configuration.pipFramesPerSecond) throttled=\(isInteractiveRenderThrottleActive) \(newProfile.logDescription)", type: "MPV")
        return true
    }
#endif

    func play() {
        isPaused = false
        sampleRenderer.play()
        delegate?.renderer(self, didChangePause: false)
        emitPositionUpdate(force: true)
    }

    func pausePlayback() {
        isPaused = true
        sampleRenderer.pause()
        delegate?.renderer(self, didChangePause: true)
        emitPositionUpdate(force: true)
    }

    func togglePause() {
        isPaused ? play() : pausePlayback()
    }

    func seek(to seconds: Double) {
        sampleRenderer.seek(to: seconds)
        emitPositionUpdate(force: true)
    }

    func seek(by seconds: Double) {
        sampleRenderer.seek(by: seconds)
        emitPositionUpdate(force: true)
    }

    func setSpeed(_ speed: Double) {
        sampleRenderer.setSpeed(speed)
    }

    func getSpeed() -> Double {
        sampleRenderer.getSpeed()
    }

    func setAudioMuted(_ muted: Bool) {
        _ = sampleRenderer.command(["set", "mute", muted ? "yes" : "no"])
    }

    func getAudioTracksDetailed() -> [(Int, String, String)] {
        sampleRenderer.audioTracks().map {
            ($0.id, TrueHDAudioPolicy.trackLabel(
                existingLabel: PlaybackAudioTrackLabel.title(
                    id: $0.id, title: $0.title, language: $0.language, codec: $0.codec,
                    channelLayout: $0.audioChannelLayout, channelCount: $0.audioChannelCount
                ),
                codec: $0.codec,
                codecProfile: ""
            ), $0.language)
        }
    }

    func getAudioTracks() -> [(Int, String)] {
        getAudioTracksDetailed().map { ($0.0, $0.1) }
    }

    func getCurrentAudioTrackId() -> Int {
        sampleRenderer.currentAudioTrackID()
    }

    func setAudioTrack(id: Int) {
        sampleRenderer.setAudioTrack(id: id)
        delegate?.rendererDidChangeTracks(self)
    }

    func getSubtitleTracks() -> [(Int, String)] {
        getSubtitleTracksDetailed().map { ($0.0, $0.1) }
    }

    func getSubtitleTracksDetailed() -> [(Int, String, String, Bool)] {
        sampleRenderer.subtitleTracks().map {
            ($0.id, PlaybackSubtitleTrackLabel.title(
                id: $0.id, title: $0.sourceTitle, language: $0.language,
                isForced: $0.isForced, isExternal: $0.isExternal
            ), $0.codec, false)
        }
    }

    func getSubtitleTrackDiagnostics() -> [PlayerSubtitleTrackDiagnostic] {
        sampleRenderer.subtitleTracks().map {
            PlayerSubtitleTrackDiagnostic(
                id: $0.id, displayName: PlaybackSubtitleTrackLabel.title(
                    id: $0.id, title: $0.sourceTitle, language: $0.language,
                    isForced: $0.isForced, isExternal: $0.isExternal
                ), sourceTitle: $0.sourceTitle,
                language: $0.language, codec: $0.codec, external: $0.isExternal,
                defaultTrack: $0.isDefault, forced: $0.isForced, selected: $0.selected
            )
        }
    }

    func getCurrentSubtitleTrackId() -> Int {
        sampleRenderer.currentSubtitleTrackID()
    }

    func setSubtitleTrack(id: Int) {
        sampleRenderer.setSubtitleTrack(id: id)
        delegate?.renderer(self, subtitleTrackDidChange: id)
        delegate?.rendererDidChangeTracks(self)
    }

    func disableSubtitles() {
        sampleRenderer.disableSubtitles()
        delegate?.renderer(self, subtitleTrackDidChange: -1)
    }

    func refreshSubtitleOverlay() {
        applySubtitleStyle(lastAppliedSubtitleStyle)
    }

    private func notifySubtitleTrackChangesIfNeeded() {
        let tracks = sampleRenderer.subtitleTracks()
        let selected = sampleRenderer.currentSubtitleTrackID()
        let audioSignature = sampleRenderer.audioTracks().map {
            "\($0.id):\($0.title):\($0.language):\($0.codec):\($0.audioChannelLayout):\($0.audioChannelCount):\($0.selected)"
        }.joined(separator: "|")
        let signature = "audio=\(audioSignature)|sub=\(selected)|" + tracks.map {
            "\($0.id):\($0.title):\($0.language):\($0.codec):\($0.selected)"
        }.joined(separator: "|")
        guard signature != lastSubtitleTrackSignature else { return }
        lastSubtitleTrackSignature = signature
        if selected != lastNotifiedSubtitleTrackID {
            let previous = lastNotifiedSubtitleTrackID
            lastNotifiedSubtitleTrackID = selected
            if selected >= 0 || previous != nil {
                delegate?.renderer(self, subtitleTrackDidChange: selected)
            }
        }
        delegate?.rendererDidChangeTracks(self)
    }

    func loadExternalSubtitles(urls: [String], names: [String]?, enforce: Bool) {
        sampleRenderer.loadExternalSubtitles(urls: urls, names: names, selectFirst: enforce)
        delegate?.rendererDidChangeTracks(self)
    }

    func loadExternalSubtitles(urls: [String], names: [String]?, enforce: Bool, headersByURL: [String: [String: String]]) {
        sampleRenderer.loadExternalSubtitles(urls: urls, names: names, selectFirst: enforce, headersByURL: headersByURL)
        delegate?.rendererDidChangeTracks(self)
    }

    func prefetchExternalSubtitles(urls: [String], headersByURL: [String: [String: String]], allowsCellularAccess: Bool) {
        sampleRenderer.prefetchExternalSubtitles(urls: urls, headersByURL: headersByURL, allowsCellularAccess: allowsCellularAccess)
    }

    func isExternalSubtitleSelected(url: String) -> Bool? {
        sampleRenderer.currentExternalSubtitleURL() == url
    }

    func applySubtitleStyle(_ style: SubtitleStyle) {
        lastAppliedSubtitleStyle = style
        sampleRenderer.applySubtitleStyle(
            MPVMetalSampleBufferSubtitleStyle(
                foregroundColor: style.foregroundColor.cgColor,
                strokeColor: style.strokeColor.cgColor,
                strokeWidth: style.strokeWidth,
                fontSize: sampleBufferBumpedSubtitleFontSize(style.fontSize),
                isVisible: style.isVisible,
                position: PlayerSubtitleAppearance.mpvPosition(for: style.verticalOffset),
                verticalMargin: PlayerSubtitleAppearance.mpvMargin(for: style.verticalOffset),
                assOverride: experimentalSubtitleASSOverrideValue(isMetalRenderer: true, style: style),
                captionBackground: style.closedCaptionBackground,
                delaySeconds: PlayerSubtitleTiming.sanitized(style.delaySeconds)
            )
        )

        _ = sampleRenderer.command(["set", "sub-ass-vsfilter-blur-compat", subtitlePerformanceModeActive(isMetalRenderer: true) ? "no" : "yes"])
    }

    func applyAudioFilterChain(_ chain: String) {
        Logger.shared.log("[MPVSampleBufferPiPBridge] applyAudioFilterChain \(chain.isEmpty ? "(cleared)" : chain)", type: "MPV")
        _ = sampleRenderer.command(["set", "af", chain])
    }

    func currentPlaybackDiagnostics() -> MetalPlaybackDiagnostics {
        let diag = sampleRenderer.diagnosticsSnapshot()
        let transfer = diag.videoTransferFunction.lowercased()
        let primaries = diag.videoColorPrimaries.lowercased()
        if !transfer.isEmpty || !primaries.isEmpty || diag.videoSignalPeak > 0 {
            let isHDR = diag.videoSignalPeak > 1.0
                || transfer.contains("pq")
                || transfer.contains("2084")
                || transfer.contains("hlg")
                || primaries.contains("2020")
            lastKnownOverlayIsHDR = isHDR
            lastKnownOverlayRangeText = isHDR ? (transfer.contains("hlg") ? "HDR HLG" : "HDR PQ") : "SDR"
        }
        if diag.lastFrameSize.width > 0, diag.lastFrameSize.height > 0 {
            lastKnownOverlayFrameSize = diag.lastFrameSize
        }
        // Keep diagnostics snapshots non-invasive; subtitle track enumeration
        // is handled by the player's normal track-refresh path.
        let subtitleCodec: String? = nil
        return MetalPlaybackDiagnostics(
            sourceSize: lastKnownOverlayFrameSize,
            renderSize: lastKnownOverlayFrameSize,
            isHDR: lastKnownOverlayIsHDR,
            dynamicRangeText: lastKnownOverlayRangeText ?? "\u{2014}",
            videoCodec: nil,
            videoHasDolbyVisionRPU: nil,
            highBitDepthActive: diag.highBitDepthRenderingActive,
            subtitleCodec: subtitleCodec,
            hardwareDecoder: nil
        )
    }
    func canStartSampleBufferPictureInPicture() -> Bool {
        true
    }

    func prepareForPictureInPictureStart() {
        displayLayer.isHidden = false
        displayLayer.opacity = 1.0
        sampleRenderer.primeFrames(reason: "enter-pip", count: 8)
    }

    func finishPictureInPicture() {
        exposePictureInPictureLayerInline()
    }

    func finishPictureInPictureAndWait(restoringInlinePlayback: Bool) async -> Bool {
        let expectedCallbackGeneration = callbackGeneration
        let expectedLoadGeneration = sampleBufferLoadGeneration
        if restoringInlinePlayback {

            exposePictureInPictureLayerInline()
        }
        let restored = await sampleRenderer.waitForTimelineUpdate(requiringCurrentFrame: true)
        guard restored,
              isRunning,
              callbackGeneration == expectedCallbackGeneration,
              sampleBufferLoadGeneration == expectedLoadGeneration else {
            return false
        }
        return true
    }

    private func exposePictureInPictureLayerInline() {
        displayLayer.isHidden = false
        displayLayer.opacity = 1.0
        displayLayer.zPosition = 0
    }

    func primePictureInPictureFrames(reason: String) {
        sampleRenderer.primeFrames(reason: reason, count: 6)
    }

    @discardableResult
    func activatePictureInPictureLayer() -> Bool {
        displayLayer.isHidden = false
        displayLayer.opacity = 1.0
        displayLayer.zPosition = 1
        sampleRenderer.primeFrames(reason: "activate-pip", count: 4)
        return isPictureInPicturePrimed()
    }

    func isPictureInPicturePrimed() -> Bool {
        sampleRenderer.diagnosticsSnapshot().frameCount > 0
    }

    func waitForPictureInPictureTimelineUpdate() async {
        _ = await sampleRenderer.waitForTimelineUpdate(requiringCurrentFrame: true)
    }

    func resumeForegroundRendering(reason: String) {
        _ = reason
        exposePictureInPictureLayerInline()
    }

    func pictureInPictureDebugSnapshot() -> String {
        let snapshot = sampleRenderer.diagnosticsSnapshot()
        return "mode=sample-buffer-pip backend=\(snapshot.presentationBackend.rawValue) api=\(snapshot.renderAPI) source=\(snapshot.sourcePixelFormatDescription) pixel=\(snapshot.pixelFormatDescription) hdr=\(snapshot.hdrMetadataApplied) highBitDepth=\(snapshot.highBitDepthRenderingActive) highBitDepthFailures=\(snapshot.highBitDepthRenderingFailureCount) primaries=\(snapshot.videoColorPrimaries.isEmpty ? "unknown" : snapshot.videoColorPrimaries) transfer=\(snapshot.videoTransferFunction.isEmpty ? "unknown" : snapshot.videoTransferFunction) sigPeak=\(String(format: "%.2f", snapshot.videoSignalPeak)) running=\(isRunning) paused=\(isPaused) loading=\(isLoading) ready=\(isReadyToSeek) pos=\(String(format: "%.2f", sampleRenderer.currentTime))/\(String(format: "%.2f", sampleRenderer.duration)) frames=\(snapshot.frameCount) attempts=\(snapshot.renderAttemptCount) failures=\(snapshot.renderFailureCount) moltenVKFrames=\(snapshot.metalPresentationFrameCount) moltenVKFailures=\(snapshot.metalPresentationFailureCount) layer=\(snapshot.displayLayerStatus) moltenVKProbe=\(snapshot.metalCompatibilityProbeSucceeded)"
    }

    func beginForegroundUIStallRecovery(reason: String) {
        _ = reason
    }

    func setInteractiveRenderThrottle(_ throttled: Bool) {
        guard isInteractiveRenderThrottleActive != throttled else { return }
        isInteractiveRenderThrottleActive = throttled
        let screen = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first ?? UIScreen.main
        var options = Self.sampleBufferConfiguration(for: qualityProfile, screen: screen).options
        if throttled {
            options.preferredFramesPerSecond = min(options.preferredFramesPerSecond, Self.interactiveThrottleFPS)
        }
        sampleRenderer.updateOptions(options)
    }

    private static func sampleBufferConfiguration(
        for qualityProfile: MPVMetalSampleBufferQualityProfile,
        screen: UIScreen
    ) -> (options: MPVMetalSampleBufferRendererOptions, targetFPS: Int, pipFramesPerSecond: Int) {
        let configuredFPS = Settings.shared.mpvForegroundFPS
        let targetFPS = max(1, min(screen.maximumFramesPerSecond, configuredFPS))
        let pipFramesPerSecond = min(targetFPS, qualityProfile.preferredPiPFramesPerSecond)
        let options = MPVMetalSampleBufferRendererOptions(
            maximumFrameSize: qualityProfile.maximumFrameSize,
            preferredFramesPerSecond: targetFPS,
            preferredPiPFramesPerSecond: pipFramesPerSecond,
            prefersHighBitDepthRendering: qualityProfile.allowsHighBitDepthHDR
        )
        return (options, targetFPS, pipFramesPerSecond)
    }

    private func startPositionUpdateTimer() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.startPositionUpdateTimer()
            }
            return
        }
        positionUpdateTimer?.invalidate()
        let timer = Timer(timeInterval: positionUpdateInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.emitPositionUpdate(force: false)
            }
        }
        positionUpdateTimer = timer
        RunLoop.main.add(timer, forMode: .default)
        emitPositionUpdate(force: true)
    }

    private func stopPositionUpdateTimer() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.stopPositionUpdateTimer()
            }
            return
        }
        positionUpdateTimer?.invalidate()
        positionUpdateTimer = nil
    }

    private func emitPositionUpdate(force: Bool) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.emitPositionUpdate(force: force)
            }
            return
        }
        guard isRunning else { return }
        if shouldFenceFreshIPadStartup {
            let freshPosition = sampleRenderer.currentTime
            completeFreshIPadStartupFenceIfNeeded(
                reason: "fresh-position",
                currentLoadConfirmed: freshPosition.isFinite && freshPosition > 0.01
            )
        }
        guard !isAwaitingReadyForCurrentLoad else { return }

        if pendingInitialSeek != nil, sampleRenderer.duration > 0 {
            applyPendingInitialSeekIfNeeded(reason: "duration-known")
            return
        }
        let now = CACurrentMediaTime()
        guard force || now - lastPositionUpdateAt >= positionUpdateInterval else { return }
        lastPositionUpdateAt = now
        delegate?.renderer(self, didUpdatePosition: sampleRenderer.currentTime, duration: sampleRenderer.duration)
    }

    private func applyPendingInitialSeekIfNeeded(reason: String) {
        guard let initialSeek = pendingInitialSeek else { return }

        if initialSeek > 0, !(sampleRenderer.duration > 0) {
            Logger.shared.log("[MPVSampleBufferPiPBridge] deferring pending initial seek \(String(format: "%.2f", initialSeek))s reason=\(reason) durationUnknown", type: "MPV")
            return
        }
        pendingInitialSeek = nil
        Logger.shared.log("[MPVSampleBufferPiPBridge] applying pending initial seek \(String(format: "%.2f", initialSeek))s reason=\(reason)", type: "MPV")
        sampleRenderer.seek(to: initialSeek)
        emitPositionUpdate(force: true)
    }

    private var isPhysicalIPad: Bool {
#if targetEnvironment(simulator)
        return false
#else
        return UIDevice.current.userInterfaceIdiom == .pad
#endif
    }

    private var shouldFenceFreshIPadStartup: Bool {
        isPhysicalIPad
            && currentURL != nil
            && pendingInitialSeek == nil
            && isAwaitingReadyForCurrentLoad
    }

    private func deferFreshIPadStartupIfNeeded(state: String) -> Bool {
        guard shouldFenceFreshIPadStartup else { return false }
        isLoading = true
        hasDeferredFreshIPadPlaybackState = true
        delegate?.renderer(self, didChangeLoading: true)
        if !didLogFreshIPadStartupFence {
            didLogFreshIPadStartupFence = true
            Logger.shared.log(
                "[MPVSampleBufferPiPBridge] deferring fresh iPad 0:00 startup state=\(state) until first current-load frame or clock movement",
                type: "MPV"
            )
        }
        return true
    }

    private func completeFreshIPadStartupFenceIfNeeded(
        reason: String,
        currentLoadConfirmed: Bool
    ) {
        guard shouldFenceFreshIPadStartup,
              hasDeferredFreshIPadPlaybackState,
              currentLoadConfirmed else { return }
        Logger.shared.log(
            "[MPVSampleBufferPiPBridge] completing fresh iPad 0:00 startup fence reason=\(reason)",
            type: "MPV"
        )
        isLoading = false
        hasDeferredFreshIPadPlaybackState = false
        delegate?.renderer(self, didChangeLoading: false)
        delegate?.renderer(self, didChangePause: isPaused)
        isReadyToSeek = true
        isAwaitingReadyForCurrentLoad = false
        applyPendingInitialSeekIfNeeded(reason: reason)
        delegate?.renderer(self, didBecomeReadyToSeek: true)
    }

    private func handleSampleBufferState(_ state: MPVMetalSampleBufferRendererState) {
        logStateIfNeeded(state)
        switch state {
        case .loading, .starting:
            isLoading = true
            delegate?.renderer(self, didChangeLoading: true)
        case .playing:
            isPaused = false
            if deferFreshIPadStartupIfNeeded(state: "playing") { return }
            isLoading = false
            delegate?.renderer(self, didChangeLoading: false)
            delegate?.renderer(self, didChangePause: false)
            if !isReadyToSeek {
                isReadyToSeek = true
                isAwaitingReadyForCurrentLoad = false
                applyPendingInitialSeekIfNeeded(reason: "playing")
                delegate?.renderer(self, didBecomeReadyToSeek: true)
            }
        case .paused:
            isPaused = true
            if deferFreshIPadStartupIfNeeded(state: "paused") { return }
            isLoading = false
            delegate?.renderer(self, didChangeLoading: false)
            delegate?.renderer(self, didChangePause: true)

            if currentURL != nil, !isReadyToSeek {
                isReadyToSeek = true
                isAwaitingReadyForCurrentLoad = false
                applyPendingInitialSeekIfNeeded(reason: "paused")
                delegate?.renderer(self, didBecomeReadyToSeek: true)
            }
        case .ready:
            if deferFreshIPadStartupIfNeeded(state: "ready") { return }
            isLoading = false
            delegate?.renderer(self, didChangeLoading: false)
            if currentURL != nil, !isReadyToSeek {
                isReadyToSeek = true
                isAwaitingReadyForCurrentLoad = false
                applyPendingInitialSeekIfNeeded(reason: "ready")
                delegate?.renderer(self, didBecomeReadyToSeek: true)
            }
        case .failed(let message):
            isLoading = false
            delegate?.renderer(self, didChangeLoading: false)
            delegate?.renderer(self, didFailWithError: message)
        case .idle, .stopping, .stopped:
            break
        }
    }

    private func logStateIfNeeded(_ state: MPVMetalSampleBufferRendererState) {
        let label: String
        switch state {
        case .idle: label = "idle"
        case .starting: label = "starting"
        case .loading: label = "loading"
        case .ready: label = "ready"
        case .playing: label = "playing"
        case .paused: label = "paused"
        case .stopping: label = "stopping"
        case .stopped: label = "stopped"
        case .failed(let message): label = "failed:\(message)"
        }
        guard label != lastLoggedSampleBufferState else { return }
        lastLoggedSampleBufferState = label
        Logger.shared.log("[MPVSampleBufferPiPBridge] state=\(label) pos=\(String(format: "%.2f", sampleRenderer.currentTime))/\(String(format: "%.2f", sampleRenderer.duration)) layer={\(pictureInPictureDebugSnapshot())}", type: "MPV")
    }

    private func logDiagnosticsIfNeeded(_ diagnostics: MPVMetalSampleBufferRendererDiagnostics) {
        let totalFailures = diagnostics.renderFailureCount + diagnostics.allocationFailureCount + diagnostics.enqueueFailureCount
        let shouldLogFrame = diagnostics.frameCount <= 3 && diagnostics.frameCount != lastLoggedDiagnosticsFrameCount
        let shouldLogMilestone = diagnostics.frameCount >= lastLoggedDiagnosticsFrameCount + 120
        let shouldLogFailure = totalFailures != lastLoggedDiagnosticsFailures
        guard shouldLogFrame || shouldLogMilestone || shouldLogFailure else { return }
        lastLoggedDiagnosticsFrameCount = diagnostics.frameCount
        lastLoggedDiagnosticsFailures = totalFailures
        Logger.shared.log(
            "[MPVSampleBufferPiPBridge] diagnostics backend=\(diagnostics.presentationBackend.rawValue) api=\(diagnostics.renderAPI) source=\(diagnostics.sourcePixelFormatDescription) pixel=\(diagnostics.pixelFormatDescription) hdr=\(diagnostics.hdrMetadataApplied) highBitDepth=\(diagnostics.highBitDepthRenderingActive) highBitDepthFail=\(diagnostics.highBitDepthRenderingFailureCount) primaries=\(diagnostics.videoColorPrimaries.isEmpty ? "unknown" : diagnostics.videoColorPrimaries) transfer=\(diagnostics.videoTransferFunction.isEmpty ? "unknown" : diagnostics.videoTransferFunction) sigPeak=\(String(format: "%.2f", diagnostics.videoSignalPeak)) moltenVKFrames=\(diagnostics.metalPresentationFrameCount) moltenVKFail=\(diagnostics.metalPresentationFailureCount) frames=\(diagnostics.frameCount) attempts=\(diagnostics.renderAttemptCount) renderFail=\(diagnostics.renderFailureCount) allocFail=\(diagnostics.allocationFailureCount) enqueueFail=\(diagnostics.enqueueFailureCount) lastStatus=\(diagnostics.lastRenderStatus) size=\(String(format: "%.0fx%.0f", diagnostics.lastFrameSize.width, diagnostics.lastFrameSize.height)) layer=\(diagnostics.displayLayerStatus) ready=\(diagnostics.displayLayerReadyForMoreMediaData) moltenVKProbe=\(diagnostics.metalCompatibilityProbeSucceeded)",
            type: "MPV"
        )
    }
}
#endif
#endif
