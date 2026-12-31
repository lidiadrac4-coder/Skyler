import AVFoundation
import Combine
import Foundation
import UserNotifications
import UIKit

@_silgen_name("luna_pairing_prepare")
private func lunaPairingPrepare(
    _ name: UnsafePointer<CChar>, _ model: UnsafePointer<CChar>,
    _ existingPairingData: UnsafePointer<UInt8>?, _ existingPairingLength: Int,
    _ existingHostAltIRK: UnsafePointer<UInt8>?, _ existingHostAltIRKLength: Int,
    _ outState: UnsafeMutablePointer<OpaquePointer?>,
    _ outServiceID: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
    _ outTXTJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>,
    _ outPairingData: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
    _ outPairingLength: UnsafeMutablePointer<Int>,
    _ outHostAltIRK: UnsafeMutablePointer<UInt8>
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("luna_pairing_run_host")
private func lunaPairingRunHost(
    _ state: OpaquePointer, _ port: UInt16,
    _ readyCallback: (@convention(c) (UnsafePointer<CChar>?, UInt16, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void)?,
    _ pinCallback: (@convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void)?,
    _ context: UnsafeMutableRawPointer?, _ cancel: OpaquePointer,
    _ outPairingData: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
    _ outPairingLength: UnsafeMutablePointer<Int>,
    _ outPeerJSON: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("luna_pairing_cancel_new")
private func lunaPairingCancelNew() -> OpaquePointer
@_silgen_name("luna_pairing_cancel_signal")
private func lunaPairingCancelSignal(_ cancel: OpaquePointer)
@_silgen_name("luna_pairing_cancel_free")
private func lunaPairingCancelFree(_ cancel: OpaquePointer)
@_silgen_name("luna_pairing_state_free")
private func lunaPairingStateFree(_ state: OpaquePointer)
@_silgen_name("luna_pairing_string_free")
private func lunaPairingStringFree(_ value: UnsafeMutablePointer<CChar>)
@_silgen_name("luna_pairing_bytes_free")
private func lunaPairingBytesFree(_ data: UnsafeMutablePointer<UInt8>, _ length: Int)

private final class PairingCallbackContext: @unchecked Sendable {
    weak var owner: SideloadingPairingHost?
    init(owner: SideloadingPairingHost) { self.owner = owner }
}

@_cdecl("luna_sideloading_pairing_ready_callback")
private func lunaSideloadingPairingReadyCallback(
    _ serviceIDPointer: UnsafePointer<CChar>?, _ port: UInt16,
    _ txtJSONPointer: UnsafePointer<CChar>?, _ context: UnsafeMutableRawPointer?
) {
    guard let serviceIDPointer, let txtJSONPointer, let context,
          let serviceID = String(validatingUTF8: serviceIDPointer),
          let txtJSON = String(validatingUTF8: txtJSONPointer),
          let dictionary = try? JSONSerialization.jsonObject(with: Data(txtJSON.utf8)) as? [String: String] else { return }
    let records = dictionary.mapValues { Data($0.utf8) }
    let box = Unmanaged<PairingCallbackContext>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor in
        box.owner?.publishPairingService(identifier: serviceID, port: port, txtRecords: records)
    }
}

@_cdecl("luna_sideloading_pairing_pin_callback")
private func lunaSideloadingPairingPINCallback(
    _ pinPointer: UnsafePointer<CChar>?, _ context: UnsafeMutableRawPointer?
) {
    guard let pinPointer, let context,
          let pin = String(validatingUTF8: pinPointer) else { return }
    let box = Unmanaged<PairingCallbackContext>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor in box.owner?.receivedPairingPIN(pin.isEmpty ? nil : pin) }
}

/// iOS 27 device-initiated RemotePairing host. Rust owns the TCP listener and
/// pairing protocol; Swift advertises it through Bonjour and shows the PIN.
@MainActor
final class SideloadingPairingHost: NSObject, ObservableObject, @preconcurrency NetServiceDelegate {
    static let shared = SideloadingPairingHost()

    @Published private(set) var isPairing = false
    @Published private(set) var isPreparing = false
    @Published private(set) var status = "No on-device pairing file."
    @Published private(set) var pairingCode: String?
    @Published private(set) var pairedDeviceName: String?
    @Published private(set) var pairedDeviceModel: String?
    @Published private(set) var hasStoredPairingFile = false
    /// Any stored record, paired or merely prepared. Drives the Forget
    /// button so a stale unpaired identity can always be cleared.
    @Published private(set) var hasAnyStoredRecord = false

    private let hostName = "Pandora"
    private let hostModel = "Mac17,7"
    private var service: NetService?
    private var pairingState: OpaquePointer?
    private var cancelHandle: OpaquePointer?
    private var pairingContinuation: CheckedContinuation<PairedDeviceResult, Error>?
    private var callbackContext: PairingCallbackContext?
    private var audioKeepAlive: SideloadingAudioKeepAlive?
    private var userCancelled = false
    private var liveActivityStarted = false
    private var bonjourFailure: Int?

    private override init() { super.init() }

    func refreshStatus() async {
        do {
            let record = try await SideloadingPairingVault.shared.loadRemotePairingRecord()
            hasAnyStoredRecord = record != nil
            if let record, record.isPaired {
                hasStoredPairingFile = true
                pairedDeviceName = record.peerDeviceName
                pairedDeviceModel = record.peerDeviceModel
                status = record.peerDeviceName.map { "Paired with \($0). On-device pairing is ready." }
                    ?? "On-device pairing is ready for host \(record.hostIdentifier)."
            } else if record != nil {
                // Prepared-but-unpaired host identity (e.g. an interrupted
                // attempt): iOS does not trust/list Luna yet.
                hasStoredPairingFile = false
                status = "Pairing was not completed, so Pandora is not paired in iOS Settings. Create the pairing file again and finish pairing in iOS Settings."
            } else {
                hasStoredPairingFile = false
                status = "No on-device pairing file."
            }
        } catch { status = error.localizedDescription }
    }

    func generatePairingFile() async throws -> SideloadingRemotePairingRecord {
        guard !isPairing, !isPreparing else { throw PairingHostError.alreadyRunning }
        isPreparing = true
        defer { isPreparing = false }
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
        ) else { throw PairingHostError.requiresIOS27 }

        status = "Requesting Local Network permission…"
        let localNetwork = SideloadingLocalNetworkAuthorization()
        guard await localNetwork.request() else { throw PairingHostError.localNetworkDenied }

        liveActivityStarted = false
        if #available(iOS 16.1, *) {
            liveActivityStarted = await SideloadingPairingLiveActivity.shared.start()
        }
        if !liveActivityStarted {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            }
            let permission = await UNUserNotificationCenter.current().notificationSettings()
            guard permission.authorizationStatus == .authorized
                    || permission.authorizationStatus == .provisional
                    || permission.authorizationStatus == .ephemeral else {
                throw PairingHostError.notificationsRequired
            }
        }

        isPairing = true
        userCancelled = false
        bonjourFailure = nil
        pairingCode = nil
        pairedDeviceName = nil
        pairedDeviceModel = nil
        status = "Preparing secure on-device pairing…"

        var existing: SideloadingRemotePairingRecord?
        do {
            // Reuse the stored host identity (identifier, keys, altIRK)
            // across attempts, like SideInstaller: minting a fresh identity
            // every attempt means iOS sees a different host each time and
            // never settles on listing/trusting one. Persist the prepared
            // identity before running so it survives relaunch; status stays
            // truthfully 'not paired' until pair-setup verifies below. A
            // previously paired record is restored if this attempt fails.
            existing = try? await SideloadingPairingVault.shared.loadRemotePairingRecord()
            let prepared = try prepareHost(existing: existing ?? nil)
            _ = try? await SideloadingPairingVault.shared.storeRemotePairingRecord(
                pairingFileData: prepared.pairingFileData,
                hostAltIRK: prepared.hostAltIRK
            )
            hasAnyStoredRecord = true
            pairingState = prepared.state

            let audio = SideloadingAudioKeepAlive()
            try audio.start()
            audioKeepAlive = audio

            status = "Waiting for iOS Settings to pair with Pandora…"
            let paired = try await runPairingHost(state: prepared.state)
            audioKeepAlive?.stop()
            audioKeepAlive = nil
            service?.stop()
            service = nil

            // iOS returning a peer means pair-setup/pair-verify
            // completed and Settings lists Luna as paired. Accept
            // altIRK *or* peer UDID as evidence (not both are always
            // present); requiring both falsely reported not-paired.
            let candidate = try SideloadingRemotePairingRecord.parse(
                pairingFileData: paired.pairingFileData,
                hostAltIRK: prepared.hostAltIRK,
                peerDeviceUDID: paired.deviceUDID,
                peerDeviceName: paired.deviceName,
                peerDeviceModel: paired.deviceModel
            )
            guard candidate.isPaired else {
                throw PairingHostError.core("Pairing did not complete: iOS did not return a trusted peer record, so Pandora is not paired. Pair again and enter the code in iOS Settings.")
            }
            let saved = try await SideloadingPairingVault.shared.storeRemotePairingRecord(
                pairingFileData: paired.pairingFileData,
                hostAltIRK: prepared.hostAltIRK,
                peerDeviceUDID: paired.deviceUDID,
                peerDeviceName: paired.deviceName,
                peerDeviceModel: paired.deviceModel
            )
            pairedDeviceName = paired.deviceName
            pairedDeviceModel = paired.deviceModel
            hasStoredPairingFile = true
            hasAnyStoredRecord = true
            pairingCode = nil
            status = "Paired with \(paired.deviceName). The pairing file is saved securely on this iPhone."
            if liveActivityStarted {
                if #available(iOS 16.1, *) {
                    await SideloadingPairingLiveActivity.shared.finish(paired: true)
                }
                liveActivityStarted = false
            }
            releaseNativeRun()
            isPairing = false
            return saved
        } catch {
            if let existing, existing.isPaired {
                _ = try? await SideloadingPairingVault.shared.storeRemotePairingRecord(
                    pairingFileData: existing.pairingFileData,
                    hostAltIRK: existing.hostAltIRK,
                    peerDeviceUDID: existing.peerDeviceUDID,
                    peerDeviceName: existing.peerDeviceName,
                    peerDeviceModel: existing.peerDeviceModel
                )
                hasStoredPairingFile = true
            }
            if liveActivityStarted {
                if #available(iOS 16.1, *) {
                    await SideloadingPairingLiveActivity.shared.finish(paired: false)
                }
                liveActivityStarted = false
            }
            audioKeepAlive?.stop()
            audioKeepAlive = nil
            service?.stop()
            service = nil
            releaseNativeRun()
            isPairing = false
            pairingCode = nil
            status = error.localizedDescription
            throw error
        }
    }

    func cancelPairing() {
        guard isPairing else { return }
        userCancelled = true
        status = "Cancelling pairing…"
        service?.stop()
        service = nil
        if let cancelHandle { lunaPairingCancelSignal(cancelHandle) }
    }

    func forgetPairingFile() async throws {
        try await SideloadingPairingVault.shared.removeRemotePairingRecord()
        hasStoredPairingFile = false
        hasAnyStoredRecord = false
        status = "On-device pairing file removed from Keychain."
        pairedDeviceName = nil
        pairedDeviceModel = nil
    }

    fileprivate func publishPairingService(identifier: String, port: UInt16, txtRecords: [String: Data]) {
        guard isPairing else { return }
        service?.stop()
        let service = NetService(
            domain: "local.", type: "_remotepairing-pairable-host._tcp.",
            name: identifier, port: Int32(port)
        )
        service.delegate = self
        service.setTXTRecord(NetService.data(fromTXTRecord: txtRecords))
        self.service = service
        service.publish()
    }

    fileprivate func receivedPairingPIN(_ pin: String?) {
        pairingCode = pin
        if liveActivityStarted {
            if let pin, !pin.isEmpty {
                status = "Enter the pairing code shown in Pandora's Live Activity in iOS Settings."
                if #available(iOS 16.1, *) { Task { await SideloadingPairingLiveActivity.shared.show(code: pin) } } else { postPairingCodeNotification(pin) }
            } else {
                status = "The previous code was not accepted. Tap Pair with Pandora again in Settings to request a new code."
                if #available(iOS 16.1, *) { Task { await SideloadingPairingLiveActivity.shared.codeRefused() } } else { postPairingCodeNotification(nil) }
            }
            return
        }
        let content = UNMutableNotificationContent()
        content.sound = .default
        if let pin, !pin.isEmpty {
            status = "Enter the pairing code shown in the Pandora notification in iOS Settings."
            content.title = "Pandora pairing code"
            content.subtitle = pin
            content.body = "Type this into the prompt in Settings."
        } else {
            status = "The previous code was not accepted. Tap Pair with Pandora again in Settings to request a new code."
            content.title = "Pandora pairing code not accepted"
            content.subtitle = ""
            content.body = "Return to Settings, tap Pair with Pandora again, and enter the new code shown here."
        }
        let request = UNNotificationRequest(
            identifier: "luna.sideloading.pairing-code", content: content, trigger: nil
        )
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["luna.sideloading.pairing-code"])
        UNUserNotificationCenter.current().add(request)
    }

    private func postPairingCodeNotification(_ pin: String?) {
        let content = UNMutableNotificationContent()
        content.sound = .default
        if let pin, !pin.isEmpty {
            content.title = "Pandora pairing code"
            content.subtitle = pin
            content.body = "Type this into the prompt in Settings."
        } else {
            content.title = "Pandora pairing code not accepted"
            content.body = "Return to Settings, tap Pair with Pandora again, and enter the new code shown here."
        }
        let request = UNNotificationRequest(identifier: "luna.sideloading.pairing-code", content: content, trigger: nil)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["luna.sideloading.pairing-code"])
        UNUserNotificationCenter.current().add(request)
    }

    func netServiceDidPublish(_ sender: NetService) {
        status = "Pandora is visible in iOS Settings. Open Developer Mode → Pair with Pandora."
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        bonjourFailure = errorDict[NetService.errorCode]?.intValue ?? -1
        status = PairingHostError.bonjourPublish(bonjourFailure ?? -1).localizedDescription ?? "Bonjour failed."
        if let cancelHandle { lunaPairingCancelSignal(cancelHandle) }
    }

    private func prepareHost(existing: SideloadingRemotePairingRecord?) throws -> PreparedPairingHost {
        var state: OpaquePointer?
        var serviceID: UnsafeMutablePointer<CChar>?
        var txtJSON: UnsafeMutablePointer<CChar>?
        var pairingData: UnsafeMutablePointer<UInt8>?
        var pairingLength = 0
        var hostAltIRK = [UInt8](repeating: 0, count: 16)

        let existingData = existing?.pairingFileData ?? Data()
        let existingIRK = existing?.hostAltIRK ?? Data()
        let error: UnsafeMutablePointer<CChar>? = hostName.withCString { name in
            hostModel.withCString { model in
                existingData.withUnsafeBytes { dataBuffer in
                    existingIRK.withUnsafeBytes { irkBuffer in
                        lunaPairingPrepare(
                            name, model,
                            dataBuffer.bindMemory(to: UInt8.self).baseAddress, existingData.count,
                            irkBuffer.bindMemory(to: UInt8.self).baseAddress, existingIRK.count,
                            &state, &serviceID, &txtJSON, &pairingData, &pairingLength, &hostAltIRK
                        )
                    }
                }
            }
        }
        if let error {
            let message = String(cString: error)
            lunaPairingStringFree(error)
            throw PairingHostError.core(message)
        }
        guard let state, let pairingData else {
            if let serviceID { lunaPairingStringFree(serviceID) }
            if let txtJSON { lunaPairingStringFree(txtJSON) }
            throw PairingHostError.core("The pairing core returned an incomplete host identity.")
        }
        if let serviceID { lunaPairingStringFree(serviceID) }
        if let txtJSON { lunaPairingStringFree(txtJSON) }
        defer { lunaPairingBytesFree(pairingData, pairingLength) }
        return PreparedPairingHost(
            state: state,
            pairingFileData: Data(bytes: pairingData, count: pairingLength),
            hostAltIRK: Data(hostAltIRK)
        )
    }

    private func runPairingHost(state: OpaquePointer) async throws -> PairedDeviceResult {
        let cancel = lunaPairingCancelNew()
        cancelHandle = cancel
        if userCancelled { lunaPairingCancelSignal(cancel) }
        let context = PairingCallbackContext(owner: self)
        callbackContext = context
        let retainedContext = Unmanaged.passRetained(context).toOpaque()
        let stateAddress = UInt(bitPattern: state)
        let cancelAddress = UInt(bitPattern: cancel)
        let contextAddress = UInt(bitPattern: retainedContext)

        return try await withCheckedThrowingContinuation { continuation in
            pairingContinuation = continuation
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var pairingData: UnsafeMutablePointer<UInt8>?
                var pairingLength = 0
                var peerJSON: UnsafeMutablePointer<CChar>?
                let error = lunaPairingRunHost(
                    OpaquePointer(bitPattern: stateAddress)!,
                    0,
                    lunaSideloadingPairingReadyCallback,
                    lunaSideloadingPairingPINCallback,
                    UnsafeMutableRawPointer(bitPattern: contextAddress),
                    OpaquePointer(bitPattern: cancelAddress)!,
                    &pairingData, &pairingLength, &peerJSON
                )

                if let error {
                    let message = String(cString: error)
                    lunaPairingStringFree(error)
                    Unmanaged<PairingCallbackContext>.fromOpaque(retainedContext).release()
                    Task { @MainActor in
                        if message == "cancelled" && self?.userCancelled == true {
                            self?.finishPairing(.failure(CancellationError()))
                        } else if message == "cancelled", let code = self?.bonjourFailure {
                            self?.finishPairing(.failure(PairingHostError.bonjourPublish(code)))
                        } else {
                            self?.finishPairing(.failure(PairingHostError.core(message)))
                        }
                    }
                    return
                }

                let result: Result<PairedDeviceResult, Error>
                if let pairingData, let peerJSON {
                    let data = Data(bytes: pairingData, count: pairingLength)
                    lunaPairingBytesFree(pairingData, pairingLength)
                    let json = String(cString: peerJSON)
                    lunaPairingStringFree(peerJSON)
                    if let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String] {
                        result = .success(PairedDeviceResult(
                            pairingFileData: data,
                            deviceName: object["name"] ?? "iPhone",
                            deviceModel: object["model"] ?? "Apple device",
                            deviceUDID: object["udid"] ?? ""
                        ))
                    } else {
                        result = .failure(PairingHostError.core("The paired device identity could not be decoded."))
                    }
                } else {
                    result = .failure(PairingHostError.core("The pairing core returned no pairing record."))
                }
                Unmanaged<PairingCallbackContext>.fromOpaque(retainedContext).release()
                Task { @MainActor in self?.finishPairing(result) }
            }
        }
    }

    private func finishPairing(_ result: Result<PairedDeviceResult, Error>) {
        guard let continuation = pairingContinuation else { return }
        pairingContinuation = nil
        callbackContext = nil
        continuation.resume(with: result)
    }

    private func releaseNativeRun() {
        if let state = pairingState {
            lunaPairingStateFree(state)
            pairingState = nil
        }
        if let cancelHandle {
            lunaPairingCancelFree(cancelHandle)
            self.cancelHandle = nil
        }
        callbackContext = nil
    }
}

private struct PreparedPairingHost {
    let state: OpaquePointer
    let pairingFileData: Data
    let hostAltIRK: Data
}

private struct PairedDeviceResult {
    let pairingFileData: Data
    let deviceName: String
    let deviceModel: String
    let deviceUDID: String
}

private enum PairingHostError: LocalizedError {
    case alreadyRunning
    case requiresIOS27
    case localNetworkDenied
    case notificationsRequired
    case bonjourPublish(Int)
    case core(String)

    var errorDescription: String? {
        switch self {
        case .alreadyRunning: return "A pairing session is already running."
        case .requiresIOS27: return "Computer-free pairing requires iOS 27 or later. Import a compatible pairing file on earlier iOS versions."
        case .localNetworkDenied: return "Local Network permission is off. Enable it in Settings → Pandora → Local Network, then try again."
        case .notificationsRequired: return "Allow Pandora notifications so you can see the pairing code while iOS Settings is open."
        case .bonjourPublish(let code): return "Pandora could not advertise the pairing service on the local network (Bonjour error \(code)). Check Local Network permission and Wi-Fi."
        case .core(let message): return message
        }
    }
}

final class SideloadingAudioKeepAlive {
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var observers: [NSObjectProtocol] = []
    private var retry: Task<Void, Never>?
    private var running = false
    private var interrupted = false

    func start() throws {
        guard !running else { return }
        running = true
        guard play() else {
            running = false
            throw PairingHostError.core("iOS could not start the silent-audio pairing keep-alive.")
        }
        observeAudio()
    }

    func stop() {
        guard running else { return }
        running = false
        interrupted = false
        retry?.cancel()
        retry = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        silence()
        if player.engine != nil { engine.detach(player) }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
    }

    private func play() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let format = engine.outputNode.inputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { return false }
            if player.engine == nil { engine.attach(player) }
            engine.connect(player, to: engine.mainMixerNode, format: format)

            let frames = AVAudioFrameCount(format.sampleRate)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return false }
            buffer.frameLength = frames

            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            player.play()
            return true
        } catch {
            silence()
            return false
        }
    }

    private func silence() {
        if player.engine != nil { player.stop() }
        engine.stop()
    }

    private var isPlaying: Bool { engine.isRunning && player.isPlaying }

    private func restart(after reason: String, force: Bool = false) {
        guard running, !interrupted, force || !isPlaying else { return }
        retry?.cancel()
        retry = nil
        silence()
        if player.engine != nil { engine.detach(player) }
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        if play() { return }
        retry = Task { [weak self] in
            for delay in [0.5, 1.0, 2.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, self.running, !self.interrupted else { return }
                if self.play() { return }
            }
        }
    }

    private func observeAudio() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self else { return }
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                if type == AVAudioSession.InterruptionType.began.rawValue {
                    self.interrupted = true
                } else if type == AVAudioSession.InterruptionType.ended.rawValue {
                    self.interrupted = false
                    self.restart(after: "an audio interruption", force: true)
                }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restart(after: "an audio route change") }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restart(after: "an audio output change", force: true) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restart(after: "a media services reset", force: true) }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.interrupted = false
                self.restart(after: "Pandora was opened again", force: true)
            }
        })
    }
}
