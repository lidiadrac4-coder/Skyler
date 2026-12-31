import Combine
import CoreData
import CoreFoundation
import CryptoKit
import Foundation
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

final class MediaStateCaptureMutationClock: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0

    var revision: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    func advance() {
        lock.lock()
        generation &+= 1
        lock.unlock()
    }
}

struct MediaStateAutomaticCaptureState: Sendable {
    private(set) var generation: UInt64 = 0
    private(set) var needsRetry = false

    mutating func invalidate(hasWorker: Bool) {
        generation &+= 1
        if hasWorker { needsRetry = true }
    }

    mutating func request() {
        needsRetry = true
    }

    mutating func begin() {
        needsRetry = false
    }

    func shouldSchedule(isAllowed: Bool, hasWorker: Bool) -> Bool {
        needsRetry && isAllowed && !hasWorker
    }

    static func pendingNamesForStaging(
        in archive: MediaStateLocalArchive,
        isDurable: Bool,
        archiveRevision: UInt64,
        durableRevision: UInt64
    ) -> Set<String> {
        guard isDurable, archiveRevision == durableRevision else { return [] }
        return archive.pendingLocalRecordNames
    }
}

struct MediaStateAccountNeutralIsolationPersistencePolicy {
    static func isDurablyComplete(
        progressCleared: Bool,
        ratingsCleared: Bool,
        sourcesCleared: Bool
    ) -> Bool {
        progressCleared
            && ratingsCleared
            && sourcesCleared
    }
}

struct MediaStatePlaybackLeaseSnapshot: Equatable, Sendable {
    let generation: UInt64
    let isActive: Bool
}

enum MediaStatePlaybackLease {
    private static let lock = NSLock()
    private static var counter = MediaStatePlaybackLeaseCounter()
    private static var generation: UInt64 = 0

    static var isActive: Bool {
        snapshot.isActive
    }

    static var snapshot: MediaStatePlaybackLeaseSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return MediaStatePlaybackLeaseSnapshot(
            generation: generation,
            isActive: counter.activeSessionCount > 0
        )
    }

    static func begin() {
        lock.lock()
        generation &+= 1
        counter.begin()
        lock.unlock()
    }

    static func end() {
        lock.lock()
        let didEndFinalSession = counter.end()
        lock.unlock()
        if didEndFinalSession {
            NotificationCenter.default.post(name: .mediaStatePlaybackLeaseDidEnd, object: nil)
        }
    }
}

enum MediaStatePlaybackLeaseLifecyclePolicy {
    static func shouldBegin(hasFinalizedPlayback: Bool, hasBegunLease: Bool) -> Bool {
        !hasFinalizedPlayback && !hasBegunLease
    }

    static func shouldEnd(hasBegunLease: Bool, hasEndedLease: Bool) -> Bool {
        hasBegunLease && !hasEndedLease
    }

    static func allowsAutomaticSynchronization(isPlaybackLeaseActive: Bool) -> Bool {
        !isPlaybackLeaseActive
    }

    static func automaticSynchronizationAuthorityIsCurrent(
        starting: MediaStatePlaybackLeaseSnapshot,
        current: MediaStatePlaybackLeaseSnapshot
    ) -> Bool {
        !starting.isActive && starting == current
    }
}

enum MediaStateAccountBoundaryRecoveryGate {
    private static let maximumManifestBytes = 64 * 1024

    private struct PreparationAuthority: Decodable {
        let schemaVersion: Int
        let transactionID: UUID
        let state: String
    }

    private static var manifestURL: URL? {
#if os(iOS) || os(macOS)
        guard let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        return applicationSupport
            .appendingPathComponent("Luna", isDirectory: true)
            .appendingPathComponent("CloudSyncRestoreRecovery.manifest.json")
#else
        return nil
#endif
    }

    static var isBlockingSync: Bool {
#if os(iOS) || os(macOS)
        if UserDefaults.standard.bool(forKey: "experimentalCloudRestorePendingV1") {
            return true
        }
        guard let manifestURL else {

            return true
        }
        return FileManager.default.fileExists(atPath: manifestURL.path)
#else
        return false
#endif
    }

    static func authorizesPreparation(transactionID: UUID) -> Bool {
#if os(iOS) || os(macOS)
        guard let manifestURL,
              let handle = try? FileHandle(forReadingFrom: manifestURL) else {
            return false
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maximumManifestBytes + 1),
              data.count <= maximumManifestBytes,
              let authority = try? JSONDecoder().decode(
                  PreparationAuthority.self,
                  from: data
              ) else {
            return false
        }
        return authority.schemaVersion == 2
            && authority.transactionID == transactionID
            && authority.state == "preparing"
#else
        return false
#endif
    }
}




enum MediaStateSyncRequestBackoffPolicy {
    static let maximumServerDelay: TimeInterval = 7 * 24 * 60 * 60

    static func boundedServerDelay(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return min(max(value, 1), maximumServerDelay)
    }

    static func retryDelay(
        serverSuggested: TimeInterval?,
        consecutiveFailureCount: Int,
        fallbackBase: TimeInterval,
        fallbackMaximum: TimeInterval,
        jitterFraction: Double
    ) -> TimeInterval {
        if let serverDelay = boundedServerDelay(serverSuggested) {
            return serverDelay
        }
        let safeBase = fallbackBase.isFinite ? max(0.1, fallbackBase) : 60
        let safeMaximum = fallbackMaximum.isFinite
            ? max(safeBase, fallbackMaximum)
            : max(safeBase, 3_600)
        let exponent = min(max(consecutiveFailureCount - 1, 0), 10)
        let exponential = min(safeMaximum, safeBase * pow(2, Double(exponent)))
        let safeJitter = jitterFraction.isFinite ? min(max(jitterFraction, 0), 1) : 0
        return min(safeMaximum, exponential + exponential * 0.2 * safeJitter)
    }

    static func revisionConflictDelay(
        attempt: Int,
        jitterFraction: Double = Double.random(in: 0...1)
    ) -> TimeInterval {
        retryDelay(
            serverSuggested: nil,
            consecutiveFailureCount: attempt + 1,
            fallbackBase: 0.5,
            fallbackMaximum: 4,
            jitterFraction: jitterFraction
        )
    }

    static func persistedRetryDate(timestamp: TimeInterval, now: Date) -> Date? {
        let nowTimestamp = now.timeIntervalSince1970
        guard timestamp.isFinite,
              nowTimestamp.isFinite,
              timestamp > 0,
              timestamp <= nowTimestamp + maximumServerDelay else {
            return nil
        }
        return Date(timeIntervalSince1970: timestamp)
    }

    static func shouldClear(retryNotBefore: Date?, now: Date) -> Bool {
        guard let retryNotBefore else { return true }
        guard retryNotBefore.timeIntervalSince1970.isFinite else { return true }
        return retryNotBefore <= now
    }

    static func laterDeadline(
        existing: Date?,
        proposed: Date,
        now: Date
    ) -> Date {
        let existingFuture = existing.flatMap {
            $0.timeIntervalSince1970.isFinite && $0 > now ? $0 : nil
        }
        guard proposed.timeIntervalSince1970.isFinite else {
            return existingFuture ?? now
        }
        return max(existingFuture ?? proposed, proposed)
    }
}

struct MediaStateSyncSingleFlightGate {
    private(set) var isActive = false

    mutating func begin() -> Bool {
        guard !isActive else { return false }
        isActive = true
        return true
    }

    mutating func reset() {
        isActive = false
    }
}






enum MediaStateLocalCapturePolicy {
    /// Local changes are captured into the canonical archive only while the
    /// OneDrive remote transport is active; otherwise managers are the
    /// local source of truth and no archive capture runs.
    static func capturesLocalChanges(isRemoteTransportModeActive: Bool) -> Bool {
        isRemoteTransportModeActive
    }
}

enum MediaStateServicesSettingSyncPolicy {
    static func participatesInGlobalSync(sharesServices: Bool) -> Bool {
        sharesServices
    }
}

enum MediaStateSkyStreamScopePolicy {
    static func profileIDs(
        from profileIDs: [UUID],
        sharesServices: Bool
    ) -> [UUID] {
        guard !sharesServices else { return [ProfileManager.defaultProfileID] }
        var seen = Set<UUID>()
        return profileIDs.filter { seen.insert($0).inserted }
    }

    static func recordName(for profileID: UUID) -> String {
        MediaStateRecordName.make(
            kind: .skyStreamMetadata,
            identifier: "safe-cloud-v1",
            profileID: profileID
        )
    }
}

enum MediaStateInvalidLocalDomainPolicy {
    static func shouldPreserveLocalDomain(
        invalidRecordNames: Set<String>,
        domainKinds: Set<MediaStateKind>,
        profileID: UUID
    ) -> Bool {
        invalidRecordNames.contains { recordName in
            guard let kind = MediaStateRecordName.kind(from: recordName),
                  domainKinds.contains(kind) else { return false }
            return MediaStateRecordName.profileID(from: recordName) == profileID
        }
    }
}







enum MediaStateSyncBootstrap {
    static func startIfAvailable() {
        guard !MediaStateAccountBoundaryRecoveryGate.isBlockingSync else { return }
        if #available(iOS 17.0, tvOS 17.0, *) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    MediaStateSyncManager.shared.start()
                }
            } else {
                Task { @MainActor in
                    MediaStateSyncManager.shared.start()
                }
            }
        }
    }

    @MainActor
    static var manualRestoreCanPropagate: Bool {
#if os(iOS) || os(macOS)
        if #available(iOS 17.0, *) {
            return MediaStateSyncManager.shared.restoreCanPropagateToOtherDevices
        }
#endif
        return false
    }

    @MainActor
    @discardableResult
    static func adoptRemoteSettingsAfterEnablingSync() -> Bool {
        if #available(iOS 17.0, tvOS 17.0, *) {
            return MediaStateSyncManager.shared.adoptRemoteSettingsAfterEnablingSync()
        }
        return true
    }

    @MainActor
    @discardableResult
    static func publishLocalSettingsAfterEnablingSync() -> Bool {
        if #available(iOS 17.0, tvOS 17.0, *) {
            return MediaStateSyncManager.shared.publishLocalSettingsAfterEnablingSync()
        }
        return true
    }

    static func syncOnActivation() {
        guard !MediaStateAccountBoundaryRecoveryGate.isBlockingSync,
              MediaStatePlaybackLeaseLifecyclePolicy.allowsAutomaticSynchronization(
                isPlaybackLeaseActive: MediaStatePlaybackLease.isActive
              ) else { return }
#if os(iOS) || os(macOS)
        if #available(iOS 17.0, *) {
            Task { @MainActor in
                MediaStateRemoteTransportCoordinator.shared.syncEnabledProviders(
                    reason: "activation"
                )
            }
        }
#endif
    }

    static func resumeAfterAccountBoundaryRecovery() {
        guard !MediaStateAccountBoundaryRecoveryGate.isBlockingSync else { return }
        startIfAvailable()
        syncOnActivation()
    }
}

private struct MediaStateRemoteAccountBoundaryRecoverySidecar: Codable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let transactionID: UUID
    let archive: MediaStateLocalArchive

    init(transactionID: UUID, archive: MediaStateLocalArchive) {
        schemaVersion = Self.currentSchemaVersion
        self.transactionID = transactionID
        self.archive = archive
    }
}


private enum MediaStateLocalArchiveLoadResult {
    case missing
    case loaded(MediaStateLocalArchive)
    case unavailable(String)
}

@available(iOS 17.0, tvOS 17.0, *)
@MainActor
final class MediaStateSyncManager: NSObject, ObservableObject {
    static let shared = MediaStateSyncManager()

    @Published private(set) var phase: MediaStateSyncPhase = .idle
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var lastErrorMessage: String?

    nonisolated private static let maximumArchiveBytes = 256 * 1_024 * 1_024
    private static let maximumAccountBoundaryRecoveryBytes =
        maximumArchiveBytes + (8 * 1_024 * 1_024)

    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var archive: MediaStateLocalArchive {
        didSet {
            archiveRevision &+= 1
            isArchiveStateDurable = false
        }
    }
    private var archiveRevision: UInt64 = 0
    private var durableArchiveRevision: UInt64 = 0
    private var automaticCaptureState = MediaStateAutomaticCaptureState()
    private let localCaptureMutationClock = MediaStateCaptureMutationClock()
    private var automaticCaptureWorker: Task<PreparedAutomaticCapture, Error>?
    private var automaticCaptureWorkerID: UUID?

    private var isArchiveStateDurable = true

    private var isLocalArchiveUnavailable = false
    private var localArchiveUnavailableDetail = "Media state storage is temporarily unavailable."
    private var started = false
    private var accountPreparationGeneration = 0 {
        didSet { invalidateAutomaticCapture() }
    }
    private var suppressedDefaultRecordNames: Set<String> = [] {
        didSet { invalidateAutomaticCapture() }
    }
    private var lastAppliedSkyStreamPayloadHashes: [String: String] = [:]
    private var inFlightSkyStreamPayloadHashes: [String: String] = [:]
    private var lastSkyStreamMetadataEncodingFailure: String?
    private var isApplyingRemoteState = false {
        didSet { invalidateAutomaticCapture() }
    }
    private var hasDeferredRemoteApply = false

    private var isWholeSnapshotRestoreInProgress = false {
        didSet { invalidateAutomaticCapture() }
    }
    private var isPreparedRecoverySyncSuspended = false {
        didSet { invalidateAutomaticCapture() }
    }
    private var preparedRecoverySuspensionTransactionID: UUID?
    private var isPreparedRecoverySyncBlocked: Bool {
        isLocalArchiveUnavailable
            || isPreparedRecoverySyncSuspended
            || MediaStateAccountBoundaryRecoveryGate.isBlockingSync
    }
    private var isRemoteTransportModeActive = false {
        didSet { invalidateAutomaticCapture() }
    }
    private var captureTask: Task<Void, Never>?
    private var hasPlaybackDeferredLocalCapture = false
    private var skyStreamRestoreTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var observersInstalled = false

    private override init() {
        switch Self.loadArchive() {
        case .missing:
            archive = .empty
            if FileManager.default.fileExists(atPath: Self.accountBoundaryRecoveryURL.path) {
                isLocalArchiveUnavailable = true
                isArchiveStateDurable = false
                localArchiveUnavailableDetail =
                    "A sync recovery point from an interrupted account change is waiting to be restored."
            }
        case .loaded(let loadedArchive):
            archive = loadedArchive
        case .unavailable(let detail):
            archive = .empty
            isLocalArchiveUnavailable = true
            isArchiveStateDurable = false
            localArchiveUnavailableDetail = detail
        }
        super.init()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        decoder.dateDecodingStrategy = .millisecondsSince1970
        configureDeferredStateFromLoadedArchive()
        if isLocalArchiveUnavailable {
            phase = .localOnly(localArchiveUnavailableDetail)
            lastErrorMessage = localArchiveUnavailableDetail
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        captureTask?.cancel()
        skyStreamRestoreTask?.cancel()
    }

    private func configureDeferredStateFromLoadedArchive() {
        hasDeferredRemoteApply = !archive.deferredApplyManagerPayloadHashes.isEmpty
    }

    @discardableResult
    private func retryUnavailableLocalArchiveIfPossible() -> Bool {
        guard isLocalArchiveUnavailable else { return true }
        switch Self.loadArchive() {
        case .loaded(let loadedArchive):
            archive = loadedArchive
            isLocalArchiveUnavailable = false
            isArchiveStateDurable = true
            localArchiveUnavailableDetail = ""
            configureDeferredStateFromLoadedArchive()
            phase = .idle
            lastErrorMessage = nil
            return true
        case .missing:
            if installRetainedAccountBoundarySidecarArchive() {
                return true
            }

            localArchiveUnavailableDetail =
                "Existing media state became unavailable. Pandora will not replace it automatically."
        case .unavailable(let detail):
            localArchiveUnavailableDetail = detail
        }
        phase = .localOnly(localArchiveUnavailableDetail)
        lastErrorMessage = localArchiveUnavailableDetail
        return false
    }

    private func decodedRetainedAccountBoundarySidecar() -> MediaStateRemoteAccountBoundaryRecoverySidecar? {
        guard let data = try? Self.boundedLocalData(
                at: Self.accountBoundaryRecoveryURL,
                maximumBytes: Self.maximumAccountBoundaryRecoveryBytes
              ),
              let sidecar = Self.decodeAccountBoundaryRecoverySidecar(data) else {
            return nil
        }
        return sidecar
    }

    private func installRetainedAccountBoundarySidecarArchive() -> Bool {
        guard !MediaStatePlaybackLease.isActive,
              let sidecar = decodedRetainedAccountBoundarySidecar() else {
            return false
        }
        captureTask?.cancel()
        captureTask = nil
        let previousArchive = archive
        let previousDetail = localArchiveUnavailableDetail
        archive = sidecar.archive
        isLocalArchiveUnavailable = false
        isArchiveStateDurable = true
        localArchiveUnavailableDetail = ""
        guard persistArchive() else {
            archive = previousArchive
            isLocalArchiveUnavailable = true
            isArchiveStateDurable = false
            localArchiveUnavailableDetail = previousDetail
            phase = .localOnly(localArchiveUnavailableDetail)
            lastErrorMessage = localArchiveUnavailableDetail
            return false
        }
        configureDeferredStateFromLoadedArchive()
        applyArchiveToManagers(allowsConfirmedEmptyRoster: true)
        archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
        persistArchive()
        phase = .idle
        lastErrorMessage = nil
        Logger.shared.log(
            "MediaStateSync: installed the retained account-boundary recovery point as the canonical archive",
            type: "CloudSync"
        )
        return true
    }

    func recoverRetainedAccountBoundaryArchiveAfterUserConfirmation() -> Bool {
        guard !MediaStatePlaybackLease.isActive else { return false }
        if retryUnavailableLocalArchiveIfPossible() {
            return completeRemoteAccountBoundaryArchiveRecovery(transactionID: nil)
        }
        guard isLocalArchiveUnavailable,
              decodedRetainedAccountBoundarySidecar() != nil else {
            return false
        }
        let quarantineURL = Self.archiveURL.appendingPathExtension("quarantined")
        let quarantinedExistingArchive: Bool
        if FileManager.default.fileExists(atPath: Self.archiveURL.path) {
            try? FileManager.default.removeItem(at: quarantineURL)
            guard (try? FileManager.default.moveItem(
                at: Self.archiveURL,
                to: quarantineURL
            )) != nil else {
                return false
            }
            quarantinedExistingArchive = true
        } else {
            quarantinedExistingArchive = false
        }
        guard installRetainedAccountBoundarySidecarArchive() else {
            if quarantinedExistingArchive {
                try? FileManager.default.moveItem(at: quarantineURL, to: Self.archiveURL)
            }
            return false
        }
        return completeRemoteAccountBoundaryArchiveRecovery(transactionID: nil)
    }

    var isCanonicalStateUnavailableForSnapshotWrites: Bool {
        isLocalArchiveUnavailable || isRetainingAccountBoundaryRecovery
    }

    var isRetainingAccountBoundaryRecovery: Bool {
        FileManager.default.fileExists(atPath: Self.accountBoundaryRecoveryURL.path)
    }

    var canonicalArchiveUnavailabilityDetail: String? {
        isLocalArchiveUnavailable ? localArchiveUnavailableDetail : nil
    }

    var userActionAccountGeneration: Int {
        accountPreparationGeneration
    }









    func start() {
        if isLocalArchiveUnavailable {
            installObservers()
            guard retryUnavailableLocalArchiveIfPossible() else { return }
        }
        guard !started else { return }
        started = true
        installObservers()
        if !isRemoteTransportModeActive {
            phase = .localOnly("Media state stays on this device until OneDrive sync is enabled.")
        }
    }

    func syncNow() {
        guard !isPreparedRecoverySyncBlocked else { return }
        if isLocalArchiveUnavailable {
            start()
            return
        }
#if os(iOS) || os(macOS)
        prepareForRemoteTransports()
        MediaStateRemoteTransportCoordinator.shared.syncEnabledProviders(reason: "manual")
#endif
    }

    private func queueRecordSaves(_ names: [String]) {
        guard !isPreparedRecoverySyncBlocked else { return }
        let uniqueNames = Set(names)
        guard !uniqueNames.isEmpty else { return }
        archive.pendingLocalRecordNames.formUnion(uniqueNames)
        guard persistArchive() else { return }
#if os(iOS) || os(macOS)
        if isRemoteTransportModeActive {
            MediaStateRemoteTransportCoordinator.shared.scheduleDeferredSync(reason: "local-change")
        }
#endif
    }

    func prepareForRemoteTransports() {
        if isLocalArchiveUnavailable {
            installObservers()
            guard retryUnavailableLocalArchiveIfPossible() else { return }
        }
        guard !isPreparedRecoverySyncBlocked else { return }
        guard !isRemoteTransportModeActive else { return }
        isRemoteTransportModeActive = true
        if !started {
            started = true
            installObservers()
        }
        if archive.lastLocalRecordNames.isEmpty {

            archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
            persistArchive()
        }
    }

    func envelopesForRemoteTransport(
        allowsPreparedRecoveryTransaction: Bool = false
    ) -> [String: MediaStateEnvelope] {
        guard !isLocalArchiveUnavailable,
              allowsPreparedRecoveryTransaction || !isPreparedRecoverySyncBlocked else {
            Logger.shared.log(
                "MediaStateSync: refused archive materialization during prepared recovery",
                type: "CloudSync"
            )
            return [:]
        }

        if !isPreparedRecoverySyncBlocked {
            flushPendingCapture()
        }
        return archive.records
    }

    @discardableResult
    func replaceMediaStateForRemoteAccountBoundary(
        with remote: [String: MediaStateEnvelope],
        rejecting rejectedRemote: [String: MediaStateEnvelope] = [:],
        queuesRemoteChanges: Bool = true
    ) -> Bool {
        guard !isLocalArchiveUnavailable,
              !MediaStatePlaybackLease.isActive,
              !isWholeSnapshotRestoreInProgress,
              let authoritative = MediaStateAccountBoundaryAuthority.replacing(
                existing: archive.records,
                selected: remote,
                rejected: rejectedRemote
              ) else {
            Logger.shared.log(
                "MediaStateSync: refused authoritative account-boundary replacement",
                type: "Error"
            )
            return false
        }

        let previousArchive = archive
        MediaStateAccountPlaybackBoundary.notifyWillChangeUser(sender: self)
        captureTask?.cancel()
        captureTask = nil
        archive.records = authoritative
        applyArchiveToManagers(allowsConfirmedEmptyRoster: true)
        archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
        var capturePersisted = false
        let corrections = captureAndQueueLocalChanges(
            queueChanges: false,
            forPreparedRecoveryTransaction: true,
            persistenceResult: { capturePersisted = $0 }
        )
        guard capturePersisted else {
            _ = restoreArchiveAfterFailedAccountBoundaryMutation(previousArchive)
            return false
        }
        let changedNames = Array(Set(authoritative.keys).union(corrections))
        archive.pendingLocalRecordNames.formUnion(changedNames)
        guard persistArchive() else {
            _ = restoreArchiveAfterFailedAccountBoundaryMutation(previousArchive)
            return false
        }
        if queuesRemoteChanges {
            queueRecordSaves(changedNames)
        }
        return true
    }

    @discardableResult
    func finalizeMediaStateRemoteAccountBoundary() -> Bool {
        guard !isLocalArchiveUnavailable else { return false }
        let names = Array(archive.records.keys)
        archive.pendingLocalRecordNames.formUnion(names)
        guard persistArchive() else { return false }

        if !isPreparedRecoverySyncBlocked {
            queueRecordSaves(names)
#if os(iOS) || os(macOS)
            MediaStateRemoteTransportCoordinator.shared.scheduleDeferredSync(
                reason: "account-boundary-resolved"
            )
#endif
        }
        return true
    }

    @discardableResult
    func suspendMediaStateSyncForPreparedRecovery(transactionID: UUID) -> Bool {
        guard MediaStateAccountBoundaryRecoveryGate.authorizesPreparation(
            transactionID: transactionID
        ) else {
            return false
        }
        if isPreparedRecoverySyncSuspended {
            guard preparedRecoverySuspensionTransactionID == transactionID else {
                return false
            }
            return true
        }
        captureTask?.cancel()
        captureTask = nil
        var capturePersisted = false
        _ = captureAndQueueLocalChanges(
            queueChanges: false,
            forPreparedRecoveryTransaction: true,
            persistenceResult: { capturePersisted = $0 }
        )
        guard capturePersisted else {
            Logger.shared.log(
                "MediaStateSync: failed to capture state before prepared recovery suspension",
                type: "Error"
            )
            return false
        }
        return suspendPreparedRecoverySync(transactionID: transactionID)
    }

    @discardableResult
    func completeMediaStateSyncPreparedRecovery(transactionID: UUID) -> Bool {
        guard preparedRecoverySuspensionMatches(transactionID) else {
            Logger.shared.log(
                "MediaStateSync: refused to release recovery suspension for another transaction",
                type: "Error"
            )
            return false
        }
        guard detachSyncForPreparedRecoveryCleanup(transactionID: transactionID) else {
            return false
        }
        clearPreparedRecoverySyncSuspension()
        return true
    }

    private func suspendPreparedRecoverySync(transactionID: UUID) -> Bool {
        detachSyncForPreparedRecoveryCleanup(transactionID: transactionID)
    }

    private func detachSyncForPreparedRecoveryCleanup(transactionID: UUID?) -> Bool {
        if isPreparedRecoverySyncSuspended {
            if let activeTransactionID = preparedRecoverySuspensionTransactionID,
               let transactionID,
               activeTransactionID != transactionID {
                return false
            }
            return true
        }

        isPreparedRecoverySyncSuspended = true
        preparedRecoverySuspensionTransactionID = transactionID
        accountPreparationGeneration &+= 1
        skyStreamRestoreTask?.cancel()
        skyStreamRestoreTask = nil
#if os(iOS) || os(macOS)
        MediaStateRemoteTransportCoordinator.shared.invalidateActiveSyncPasses()
#endif


        return true
    }



    private func recordMediaStateSyncFailure(_ detail: String) {
        let message = "Media state sync is paused until local state can be made durable."
        phase = .localOnly(message)
        lastErrorMessage = message
        Logger.shared.log(
            "MediaStateSync: sync remains blocked (\(detail))",
            type: "Error"
        )
    }

    private func preparedRecoverySuspensionMatches(_ transactionID: UUID) -> Bool {
        guard let activeTransactionID = preparedRecoverySuspensionTransactionID else {
            return true
        }
        return activeTransactionID == transactionID
    }

    private func clearPreparedRecoverySyncSuspension() {
        isPreparedRecoverySyncSuspended = false
        preparedRecoverySuspensionTransactionID = nil
    }

    func prepareRemoteAccountBoundaryArchiveRecovery(transactionID: UUID) -> Bool {
        guard !isLocalArchiveUnavailable else {
            Logger.shared.log(
                "MediaStateSync: refused account-boundary recovery preparation while canonical state is unavailable or still isolated",
                type: "Error"
            )
            return false
        }
        guard MediaStateAccountBoundaryRecoveryGate.authorizesPreparation(
            transactionID: transactionID
        ) else {
            Logger.shared.log(
                "MediaStateSync: refused account-boundary preparation without matching durable authority",
                type: "Error"
            )
            return false
        }
        guard preparedRecoverySuspensionMatches(transactionID) else {
            Logger.shared.log(
                "MediaStateSync: refused to prepare recovery over another suspended transaction",
                type: "Error"
            )
            return false
        }
        if FileManager.default.fileExists(atPath: Self.accountBoundaryRecoveryURL.path) {
            guard let existingData = try? Self.boundedLocalData(
                    at: Self.accountBoundaryRecoveryURL,
                    maximumBytes: Self.maximumAccountBoundaryRecoveryBytes
                  ),
                  let existing = Self.decodeAccountBoundaryRecoverySidecar(existingData),
                  existing.transactionID == transactionID else {
                Logger.shared.log(
                    "MediaStateSync: refused to overwrite another account-boundary recovery artifact",
                    type: "Error"
                )
                return false
            }

            return suspendPreparedRecoverySync(transactionID: transactionID)
        }
        do {

            captureTask?.cancel()
            captureTask = nil
            var capturePersisted = false
            _ = captureAndQueueLocalChanges(
                queueChanges: false,
                forPreparedRecoveryTransaction: true,
                persistenceResult: { capturePersisted = $0 }
            )
            guard capturePersisted else {
                Logger.shared.log(
                    "MediaStateSync: failed to capture the account-boundary archive recovery",
                    type: "Error"
                )
                return false
            }
            try Self.ensureStorageDirectory()
            let data = try encoder.encode(
                MediaStateRemoteAccountBoundaryRecoverySidecar(
                    transactionID: transactionID,
                    archive: archive
                )
            )
            guard data.count <= Self.maximumAccountBoundaryRecoveryBytes else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try data.write(
                to: Self.accountBoundaryRecoveryURL,
                options: [.atomic, .completeFileProtection]
            )
            return suspendPreparedRecoverySync(transactionID: transactionID)
        } catch {
            Logger.shared.log(
                "MediaStateSync: failed to persist account-boundary archive recovery: \(error.localizedDescription)",
                type: "Error"
            )
            return false
        }
    }

    @discardableResult
    func restoreRemoteAccountBoundaryArchiveRecovery(transactionID: UUID) -> Bool {
        guard !isLocalArchiveUnavailable,
              preparedRecoverySuspensionMatches(transactionID),
              let data = try? Self.boundedLocalData(
                at: Self.accountBoundaryRecoveryURL,
                maximumBytes: Self.maximumAccountBoundaryRecoveryBytes
              ),
              let sidecar = Self.decodeAccountBoundaryRecoverySidecar(data),
              sidecar.transactionID == transactionID else {
            Logger.shared.log(
                "MediaStateSync: account-boundary archive recovery is missing, invalid, or owned by another transaction",
                type: "Error"
            )
            return false
        }
        captureTask?.cancel()
        captureTask = nil
        archive = sidecar.archive
        applyArchiveToManagers(allowsConfirmedEmptyRoster: true)
        archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
        guard persistArchive() else {
            Logger.shared.log(
                "MediaStateSync: restored account-boundary archive could not be persisted",
                type: "Error"
            )
            return false
        }
        return true
    }

    @discardableResult
    func completeRemoteAccountBoundaryArchiveRecovery(transactionID: UUID?) -> Bool {
        if isLocalArchiveUnavailable {
            retryUnavailableLocalArchiveIfPossible()
        }
        guard !isLocalArchiveUnavailable else {
            Logger.shared.log(
                "MediaStateSync: retained account-boundary recovery while canonical state is unavailable",
                type: "Error"
            )
            return false
        }
        if let transactionID,
           !preparedRecoverySuspensionMatches(transactionID) {
            Logger.shared.log(
                "MediaStateSync: refused recovery cleanup for another suspended transaction",
                type: "Error"
            )
            return false
        }
        guard FileManager.default.fileExists(atPath: Self.accountBoundaryRecoveryURL.path) else {

            let hasScopedPreparingAuthority = transactionID.map {
                MediaStateAccountBoundaryRecoveryGate.authorizesPreparation(
                    transactionID: $0
                )
            } ?? false
            guard isPreparedRecoverySyncSuspended || hasScopedPreparingAuthority else {
                return true
            }
            guard detachSyncForPreparedRecoveryCleanup(
                transactionID: transactionID
            ) else {
                return false
            }
            clearPreparedRecoverySyncSuspension()
            return true
        }
        if let transactionID {
            guard let data = try? Self.boundedLocalData(
                    at: Self.accountBoundaryRecoveryURL,
                    maximumBytes: Self.maximumAccountBoundaryRecoveryBytes
                  ),
                  let sidecar = Self.decodeAccountBoundaryRecoverySidecar(data),
                  sidecar.transactionID == transactionID else {
                Logger.shared.log(
                    "MediaStateSync: refused to remove account-boundary recovery owned by another transaction",
                    type: "Error"
                )
                return false
            }
        }
        guard detachSyncForPreparedRecoveryCleanup(
            transactionID: transactionID
        ) else {
            return false
        }
        do {
            try FileManager.default.removeItem(at: Self.accountBoundaryRecoveryURL)
            clearPreparedRecoverySyncSuspension()
            return true
        } catch {
            Logger.shared.log(
                "MediaStateSync: failed to remove account-boundary archive recovery: \(error.localizedDescription)",
                type: "Error"
            )
            return false
        }
    }

    @discardableResult
    private func restoreArchiveAfterFailedAccountBoundaryMutation(
        _ previousArchive: MediaStateLocalArchive
    ) -> Bool {
        archive = previousArchive
        applyArchiveToManagers(allowsConfirmedEmptyRoster: true)
        archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
        let persisted = persistArchive()
        if !persisted {
            Logger.shared.log(
                "MediaStateSync: failed to persist account-boundary archive rollback",
                type: "Error"
            )
        }
        return persisted
    }

    func performConfirmedRemoteAccountBoundaryRestore(
        with remote: [String: MediaStateEnvelope],
        restore: () async -> Bool,
        commit: @MainActor (Set<UUID>) -> Bool
    ) async -> Bool {
        guard !MediaStatePlaybackLease.isActive,
              !isWholeSnapshotRestoreInProgress else { return false }

        let outgoingProfileIDs = Set(ProfileManager.shared.profiles.map(\.id))
        let previousArchive = archive
        guard replaceMediaStateForRemoteAccountBoundary(
            with: remote,
            queuesRemoteChanges: false
        ) else {
            return false
        }

        isWholeSnapshotRestoreInProgress = true
        defer {
            isWholeSnapshotRestoreInProgress = false
        }

        guard replaceLoadedStateWithAccountNeutralState(
            schedulesSourceManagerReload: false
        ), await reloadSourceManagersAfterAccountBoundary() else {
            _ = restoreArchiveAfterFailedAccountBoundaryMutation(previousArchive)
            return false
        }
        applyArchiveToManagers(allowsConfirmedEmptyRoster: true)
        archive.lastLocalRecordNames = buildLocalSnapshot().recordNames

        guard await restore() else {
            _ = restoreArchiveAfterFailedAccountBoundaryMutation(previousArchive)
            return false
        }

        applyArchiveToManagers(allowsConfirmedEmptyRoster: true)
        archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
        var capturePersisted = false
        _ = captureAndQueueLocalChanges(
            queueChanges: false,
            forPreparedRecoveryTransaction: true,
            persistenceResult: { capturePersisted = $0 }
        )
        guard capturePersisted, persistArchive() else {
            _ = restoreArchiveAfterFailedAccountBoundaryMutation(previousArchive)
            return false
        }
        guard commit(outgoingProfileIDs) else {
            _ = restoreArchiveAfterFailedAccountBoundaryMutation(previousArchive)
            return false
        }
        return true
    }

    func performConfirmedRemoteAccountBoundaryWithoutLegacySnapshot(
        with remote: [String: MediaStateEnvelope],
        commit: @MainActor (Set<UUID>) -> Bool
    ) async -> Bool {
        guard !MediaStatePlaybackLease.isActive,
              !isWholeSnapshotRestoreInProgress else { return false }

        let outgoingProfileIDs = Set(ProfileManager.shared.profiles.map(\.id))
        let previousArchive = archive
        guard replaceMediaStateForRemoteAccountBoundary(
                with: remote,
                queuesRemoteChanges: false
              ) else {
            return false
        }

        isWholeSnapshotRestoreInProgress = true
        defer {
            isWholeSnapshotRestoreInProgress = false
        }
        guard replaceLoadedStateWithAccountNeutralState(
            schedulesSourceManagerReload: false
        ), await reloadSourceManagersAfterAccountBoundary() else {
            _ = restoreArchiveAfterFailedAccountBoundaryMutation(previousArchive)
            return false
        }
        applyArchiveToManagers(allowsConfirmedEmptyRoster: true)
        archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
        var capturePersisted = false
        _ = captureAndQueueLocalChanges(
            queueChanges: false,
            forPreparedRecoveryTransaction: true,
            persistenceResult: { capturePersisted = $0 }
        )
        guard capturePersisted, persistArchive() else {
            _ = restoreArchiveAfterFailedAccountBoundaryMutation(previousArchive)
            return false
        }
        guard commit(outgoingProfileIDs) else {
            _ = restoreArchiveAfterFailedAccountBoundaryMutation(previousArchive)
            return false
        }
        return true
    }

    @discardableResult
    func applyRemoteTransportMerge(
        from remote: [String: MediaStateEnvelope]
    ) -> MediaStateEnvelopeReconciler.Result? {
        guard !isPreparedRecoverySyncBlocked else {
            Logger.shared.log(
                "MediaStateSync: deferred remote envelope merge during prepared recovery",
                type: "CloudSync"
            )
            return nil
        }
        guard !isWholeSnapshotRestoreInProgress else {
            Logger.shared.log(
                "MediaStateSync: deferred remote envelope merge during whole-snapshot restore",
                type: "CloudSync"
            )
            return nil
        }
        guard !MediaStatePlaybackLease.isActive else {
            Logger.shared.log(
                "MediaStateSync: refused to apply a remote transport merge while playback holds the media-state lease",
                type: "CloudSync"
            )
            return nil
        }
        if let reason = MediaStateEnvelopeValidator.aggregateRejectionReason(
            for: remote,
            isLocalArchive: false
        ) {
            Logger.shared.log(
                "MediaStateSync: refused an oversized remote envelope bundle (\(reason))",
                type: "Error"
            )
            return nil
        }
        let usableRemote = MediaStateEnvelopeValidator.structurallyValidRemoteRecords(remote)
        if !usableRemote.droppedRecordNames.isEmpty {
            Logger.shared.log(
                "MediaStateSync: dropped \(usableRemote.droppedRecordNames.count) invalid record(s) from the remote envelope bundle and kept the remaining \(usableRemote.records.count)",
                type: "Error"
            )
        }
        if let overflow = MediaStateEnvelopeValidator.rosterOverflowDescription(in: usableRemote.records) {
            Logger.shared.log(
                "MediaStateSync: remote envelope bundle carries \(overflow); merged it and left the cap to the roster merge",
                type: "Error"
            )
        }

        flushPendingCapture()


        let rebased = MediaStateEnvelopeReconciler.reconcile(
            local: archive.records,
            remote: usableRemote.records
        )
        guard rebased.localDidChange || hasDeferredRemoteApply
                || !archive.deferredApplyManagerPayloadHashes.isEmpty else {
            return rebased
        }

        archive.records = rebased.merged
        archive.pendingLocalRecordNames.formUnion(rebased.namesChangedLocally)
        guard applyArchiveToManagers() else {
            hasDeferredRemoteApply = true
            Logger.shared.log(
                "MediaStateSync: retained the merged archive until its manager values can be applied",
                type: "Error"
            )
            return nil
        }

        archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
        let correctiveNames = captureAndQueueLocalChanges(queueChanges: false)
        guard persistArchive() else {
            hasDeferredRemoteApply = true
            Logger.shared.log(
                "MediaStateSync: retained a remote transport merge for retry because corrective capture could not be made durable",
                type: "Error"
            )
            return nil
        }

        hasDeferredRemoteApply = false
        queueRecordSaves(Array(archive.pendingLocalRecordNames.union(correctiveNames)))

        return MediaStateEnvelopeReconciler.reconcile(
            local: archive.records,
            remote: usableRemote.records
        )
    }


    func resetLocalCacheWithoutDeletingRemoteState() {
        guard !isPreparedRecoverySyncBlocked else {
            Logger.shared.log(
                "MediaStateSync: refused local cache reset during prepared recovery",
                type: "CloudSync"
            )
            return
        }
        let preservedSuppressedPayloadHashes = archive.suppressedLocalRecordPayloadHashes
        captureTask?.cancel()
        captureTask = nil
        skyStreamRestoreTask?.cancel()
        skyStreamRestoreTask = nil
        lastAppliedSkyStreamPayloadHashes = [:]
        inFlightSkyStreamPayloadHashes = [:]
        archive = .empty
        archive.suppressedLocalRecordPayloadHashes = preservedSuppressedPayloadHashes
        suppressedDefaultRecordNames = []
        hasDeferredRemoteApply = false
        guard persistArchive() else {
            recordMediaStateSyncFailure("local cache reset could not be persisted")
            return
        }
        phase = .localOnly("Local sync cache was reset. OneDrive will refetch media state when sync next runs.")
        syncNow()
    }

#if os(iOS) || os(macOS)

    func performLegacySnapshotRestorePreservingMediaState(
        _ restore: () async -> Bool
    ) async -> Bool {
        guard !isLocalArchiveUnavailable,
              !isWholeSnapshotRestoreInProgress else { return false }
        isWholeSnapshotRestoreInProgress = true
        defer {
            isWholeSnapshotRestoreInProgress = false
        }
        captureTask?.cancel()
        let preservedMediaState = buildLocalSnapshot().records
        let authoritativeCloudRecords = archive.records
        let preservedDeferredApplyHashes = archive.deferredApplyManagerPayloadHashes
        let succeeded = await restore()
        guard succeeded else { return false }

        archive.records = Self.repairedArchiveRecords(preservedMediaState)
        let managersRestored = applyArchiveToManagers(persistsIncomingAuthority: false)
        archive.records = authoritativeCloudRecords
        archive.deferredApplyManagerPayloadHashes = preservedDeferredApplyHashes
        guard managersRestored else {
            hasDeferredRemoteApply = true
            _ = markManagerValuesAwaitingDeferredApply()
            return false
        }
        archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
        guard persistArchive() else { return false }
        syncNow()
        return true
    }

    var restoreCanPropagateToOtherDevices: Bool {
        !isLocalArchiveUnavailable
            && !isPreparedRecoverySyncBlocked
            && isRemoteTransportModeActive
    }

    var canPerformProtectedSnapshotRestore: Bool {
        !isLocalArchiveUnavailable
            && !isWholeSnapshotRestoreInProgress
    }

    func performAuthoritativeSnapshotRestore(
        _ restore: () async -> Bool
    ) async -> Bool {
        guard !isWholeSnapshotRestoreInProgress else { return false }
        guard !isLocalArchiveUnavailable,
              !isWholeSnapshotRestoreInProgress else { return await restore() }
        captureTask?.cancel()
        isWholeSnapshotRestoreInProgress = true
        let succeeded = await restore()
        guard succeeded else {
            archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
            persistArchive()
            isWholeSnapshotRestoreInProgress = false
            Logger.shared.log(
                "MediaStateSync: rebased the local record baseline after a failed authoritative restore so a partial restore cannot propagate deletions",
                type: "CloudSync"
            )
            return false
        }
        isWholeSnapshotRestoreInProgress = false
        _ = captureAndQueueLocalChanges()
        persistArchive()
        syncNow()
        return true
    }

#endif

    private var canResolveSettingsSyncDirection: Bool {
        !isLocalArchiveUnavailable
            && !isWholeSnapshotRestoreInProgress
            && !isPreparedRecoverySyncBlocked
            && !isApplyingRemoteState
    }

    @discardableResult
    func adoptRemoteSettingsAfterEnablingSync() -> Bool {
        guard ProfileManager.shared.activeProfile?.isKidsProfile != true,
              canResolveSettingsSyncDirection else { return false }
        LunaSettingsSyncPreference.isEnabled = true
        captureTask?.cancel()
        applySettingRecords()
        archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
        persistArchive()
        syncNow()
        return true
    }

    @discardableResult
    func publishLocalSettingsAfterEnablingSync() -> Bool {
        guard ProfileManager.shared.activeProfile?.isKidsProfile != true,
              canResolveSettingsSyncDirection,
              MediaStateLocalCapturePolicy.capturesLocalChanges(isRemoteTransportModeActive: isRemoteTransportModeActive) else { return false }
        LunaSettingsSyncPreference.isEnabled = true
        captureTask?.cancel()
        _ = captureAndQueueLocalChanges()
        persistArchive()
        syncNow()
        return true
    }








    private func installObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            .progressDataDidChange,
            .libraryDataDidChange,
            .userRatingDataDidChange,
            .catalogDataDidChange,
            .skyStreamMetadataDidChange,
            NSManagedObjectContext.didSaveObjectsNotification,
            UserDefaults.didChangeNotification
        ]

        let mutationClock = localCaptureMutationClock
        for name in names + [.activeProfileDidChange, .profileListDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { _ in
                mutationClock.advance()
            })
        }

        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard UserRatingManager.notificationBelongsToActiveProfile(notification) else {
                    return
                }
                MainActor.assumeIsolated {
                    self?.scheduleLocalCapture()
                }
            })
        }

#if canImport(UIKit)

        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushPendingCapture()
            }
        })
        observers.append(center.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isLocalArchiveUnavailable else { return }
                self.start()
            }
        })
#endif

#if os(macOS)
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.flushPendingCapture()
            }
        })
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isLocalArchiveUnavailable { self.start() }
            }
        })
#endif

        observers.append(center.addObserver(
            forName: .mediaStatePlaybackLeaseDidEnd,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      MediaStatePlaybackLeaseLifecyclePolicy.allowsAutomaticSynchronization(
                        isPlaybackLeaseActive: MediaStatePlaybackLease.isActive
                      ) else { return }
                self.finishDeferredRemoteApplyIfPossible(queueChanges: false)
                if self.hasPlaybackDeferredLocalCapture {
                    self.flushPendingCapture(queueChanges: false)
                }
                guard !self.isPreparedRecoverySyncBlocked,
                      !self.hasPlaybackDeferredLocalCapture else { return }
#if os(iOS) || os(macOS)
                guard self.isRemoteTransportModeActive,
                      !self.hasPlaybackDeferredLocalCapture else { return }
                MediaStateRemoteTransportCoordinator.shared.resumeAfterPlaybackLease(
                    reason: "playback-lease-released"
                )
#endif
            }
        })
    }


    private func finishDeferredRemoteApplyIfPossible(queueChanges: Bool = true) {
        guard !isPreparedRecoverySyncBlocked,
              hasDeferredRemoteApply,
              !MediaStatePlaybackLease.isActive else { return }
        if isRemoteTransportModeActive {
            flushPendingCapture(queueChanges: queueChanges)
        }
        guard applyArchiveToManagers() else { return }
        hasDeferredRemoteApply = false
        archive.lastLocalRecordNames = buildLocalSnapshot().recordNames
        _ = captureAndQueueLocalChanges(queueChanges: queueChanges)
        _ = persistArchive()
    }

    struct AutomaticCaptureVersion: Equatable, Sendable {
        let generation: UInt64
        let archiveRevision: UInt64
        let notificationRevision: UInt64
        let accountGeneration: Int
        let libraryRevision: UInt64
        let ratingRevision: UInt64
        let rosterGeneration: UInt64
        let activeProfileID: UUID
        let playbackLease: MediaStatePlaybackLeaseSnapshot
    }

    struct CaptureProfileInput: Sendable {
        let profileID: UUID
        let library: [CapturedLibraryCollection]?
        let ratings: CapturedRatings?
    }

    indirect enum CapturedPropertyListValue: Equatable, Sendable {
        case string(String)
        case data(Data)
        case date(UInt64)
        case boolean(Bool)
        case integer(Int64)
        case unsignedInteger(UInt64)
        case float(UInt32)
        case real(UInt64)
        case array([CapturedPropertyListValue])
        case dictionary([String: CapturedPropertyListValue])

        init?(_ value: Any) {
            switch value {
            case let value as String: self = .string(value)
            case let value as Data: self = .data(value)
            case let value as Date: self = .date(value.timeIntervalSinceReferenceDate.bitPattern)
            case let value as NSNumber:
                if CFGetTypeID(value) == CFBooleanGetTypeID() {
                    self = .boolean(value.boolValue)
                } else {
                    switch String(cString: value.objCType) {
                    case "f": self = .float(value.floatValue.bitPattern)
                    case "d": self = .real(value.doubleValue.bitPattern)
                    case "Q": self = .unsignedInteger(value.uint64Value)
                    default: self = .integer(value.int64Value)
                    }
                }
            case let value as [Any]:
                var captured: [CapturedPropertyListValue] = []
                captured.reserveCapacity(value.count)
                for element in value {
                    guard let element = Self(element) else { return nil }
                    captured.append(element)
                }
                self = .array(captured)
            case let value as [String: Any]:
                var captured: [String: CapturedPropertyListValue] = [:]
                for (key, element) in value {
                    guard let element = Self(element) else { return nil }
                    captured[key] = element
                }
                self = .dictionary(captured)
            default: return nil
            }
        }

        var value: Any {
            switch self {
            case .string(let value): return value
            case .data(let value): return value
            case .date(let value): return Date(timeIntervalSinceReferenceDate: Double(bitPattern: value))
            case .boolean(let value): return NSNumber(value: value)
            case .integer(let value): return NSNumber(value: value)
            case .unsignedInteger(let value): return NSNumber(value: value)
            case .float(let value): return NSNumber(value: Float(bitPattern: value))
            case .real(let value): return NSNumber(value: Double(bitPattern: value))
            case .array(let value): return value.map(\.value)
            case .dictionary(let value): return value.mapValues(\.value)
            }
        }

        func isWireEquivalent(to other: Self) -> Bool {
            switch (self, other) {
            case (.float(let left), .real(let right)):
                return Double(Float(bitPattern: left)).bitPattern == right
            case (.real(let left), .float(let right)):
                return left == Double(Float(bitPattern: right)).bitPattern
            case (.array(let left), .array(let right)):
                return left.count == right.count && zip(left, right).allSatisfy { $0.isWireEquivalent(to: $1) }
            case (.dictionary(let left), .dictionary(let right)):
                return left.count == right.count && left.allSatisfy { key, value in
                    right[key].map { value.isWireEquivalent(to: $0) } ?? false
                }
            default: return self == other
            }
        }
    }

    struct CapturedSetting: Equatable, Sendable {
        let key: String
        let scope: MediaStateSettingScope
        let value: CapturedPropertyListValue
    }

    enum CapturedNuvioMetadata: Sendable {
        case unavailable
        case persisted(Data?)

        init(persistedValue: Any?) {
            guard let persistedValue else {
#if os(tvOS)
                self = .unavailable
#else
                self = .persisted(nil)
#endif
                return
            }
            guard let data = persistedValue as? Data else {
                self = .unavailable
                return
            }
            self = .persisted(data)
        }

        var preparedData: Data? {
            switch self {
            case .unavailable: return nil
            case .persisted(let data):
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS) || os(tvOS)
                return PluginCloudConfiguration.nuvioMetadataForMediaState(persistedValue: data)
#else
                return nil
#endif
            }
        }
    }

    struct CapturedAutomaticServiceSources: Sendable {
        let sources: CapturedServiceSources?
        let nuvio: CapturedNuvioMetadata
    }

    enum CapturedSkyStreamMetadata: Sendable {
        case unavailable
        case pending(Data)
        case persisted(Data?)
        case opaque(Data)
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS) || os(tvOS)
        case active(SkyStreamPluginManager.PrivateCloudMetadataCapture)
#endif
    }

    enum SkyStreamEncodingOutcome: Sendable {
        case unchanged
        case success
        case failure(String)
    }

    struct AutomaticCaptureInput: Sendable {
        let version: AutomaticCaptureVersion
        let now: Date
        let initialSnapshot: LocalSnapshot
        let profiles: [CaptureProfileInput]
        let progress: ProgressManager.MediaStateSnapshot
        let settings: [String: CapturedSetting]
        var profileRecords: [Profile] = []
        var serviceSources: [UUID: CapturedAutomaticServiceSources] = [:]
        var skyStream: [UUID: CapturedSkyStreamMetadata] = [:]
        let archive: MediaStateLocalArchive
        let suppressedDefaultRecordNames: Set<String>
        let defaultRecordNames: Set<String>
        let tombstoneAuthority: CaptureTombstoneAuthority
    }

    struct PreparedAutomaticCapture: Sendable {
        let reconciled: ReconciledLocalCapture
        let data: Data
        var skyStreamEncodingOutcomes: [SkyStreamEncodingOutcome] = []
    }

    private func automaticCaptureVersion() -> AutomaticCaptureVersion {
        AutomaticCaptureVersion(
            generation: automaticCaptureState.generation,
            archiveRevision: archiveRevision,
            notificationRevision: localCaptureMutationClock.revision,
            accountGeneration: accountPreparationGeneration,
            libraryRevision: LibraryManager.shared.mediaStateRevision,
            ratingRevision: UserRatingManager.shared.mediaStateRevision,
            rosterGeneration: ProfileManager.shared.rosterGeneration,
            activeProfileID: ProfileManager.shared.activeProfileID,
            playbackLease: MediaStatePlaybackLease.snapshot
        )
    }

    private var allowsAutomaticLocalCapture: Bool {
        !isPreparedRecoverySyncBlocked
            && MediaStateLocalCapturePolicy.capturesLocalChanges(isRemoteTransportModeActive: isRemoteTransportModeActive)
            && !isApplyingRemoteState
            && !isWholeSnapshotRestoreInProgress
            && !MediaStatePlaybackLease.isActive
    }

    private func invalidateAutomaticCapture(reschedule: Bool = true) {
        automaticCaptureState.invalidate(hasWorker: automaticCaptureWorker != nil)
        automaticCaptureWorker?.cancel()
        if reschedule, automaticCaptureState.shouldSchedule(
            isAllowed: allowsAutomaticLocalCapture,
            hasWorker: automaticCaptureWorker != nil
        ) {
            scheduleLocalCapture()
        }
    }

    private func captureSettings(profileIDs: [UUID]) -> [String: CapturedSetting] {
        var settings: [String: CapturedSetting] = [:]
        captureSettingValues(to: &settings, profileID: nil)
        for profileID in profileIDs {
            captureSettingValues(to: &settings, profileID: profileID)
        }
        return settings
    }

    private func makeAutomaticCaptureInput() -> AutomaticCaptureInput {
        let version = automaticCaptureVersion()
        let now = Date()
        var snapshot = LocalSnapshot()
        var profiles: [CaptureProfileInput] = []
        var profileRecords: [Profile] = []
        var serviceSources: [UUID: CapturedAutomaticServiceSources] = [:]
        var skyStream: [UUID: CapturedSkyStreamMetadata] = [:]
        if let authoritativeProfiles = ProfileManager.shared.profilesForMediaStateSync {
            profileRecords = authoritativeProfiles
            for profile in authoritativeProfiles {
                let library = LibraryManager.shared.collections(forProfile: profile.id)
                    .map { $0.map(CapturedLibraryCollection.init) }
                let ratings = UserRatingManager.shared.ratingsAndNotes(forProfile: profile.id)
                    .map { CapturedRatings(ratings: $0.ratings, notes: $0.notes, legacyAttachments: $0.legacyAttachments) }
                profiles.append(CaptureProfileInput(
                    profileID: profile.id,
                    library: library,
                    ratings: ratings,
                ))
                if !ProfileSettingsStore.sharesServices || profile.id == ProfileManager.defaultProfileID {
                    serviceSources[profile.id] = CapturedAutomaticServiceSources(
                        sources: capturedServiceSources(forProfile: profile.id, includeNuvioMetadata: false),
                        nuvio: capturedRawNuvioMetadata(forProfile: profile.id)
                    )
                }
            }
            for profileID in MediaStateSkyStreamScopePolicy.profileIDs(
                from: authoritativeProfiles.map(\.id),
                sharesServices: ProfileSettingsStore.sharesServices
            ) {
                skyStream[profileID] = capturedSkyStreamMetadata(forProfile: profileID)
            }
        } else {
            snapshot.unreadableRecordNames.formUnion(archive.lastLocalRecordNames.filter { name in
                guard let kind = MediaStateRecordName.kind(from: name) else { return false }
                return kind == .profile || kind.isProfileScoped
            })
        }
        let profileIDs = profiles.map(\.profileID)
        return AutomaticCaptureInput(
            version: version,
            now: now,
            initialSnapshot: snapshot,
            profiles: profiles,
            progress: ProgressManager.shared.captureForMediaStateSync(profileIDs: profileIDs),
            settings: captureSettings(profileIDs: profileIDs),
            profileRecords: profileRecords,
            serviceSources: serviceSources,
            skyStream: skyStream,
            archive: archive,
            suppressedDefaultRecordNames: suppressedDefaultRecordNames,
            defaultRecordNames: defaultRecordNamesForInitialMigration(),
            tombstoneAuthority: captureTombstoneAuthority()
        )
    }

    nonisolated static func prepareAutomaticCapture(_ input: AutomaticCaptureInput) throws -> PreparedAutomaticCapture {
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        var snapshot = input.initialSnapshot
        addProfileRecords(input.profileRecords, to: &snapshot.records)
        addCapturedSettingRecords(input.settings, to: &snapshot.records, priorRecords: input.archive.records)
        for (profileID, inputSources) in input.serviceSources {
            try Task.checkCancellation()
            let name = MediaStateRecordName.make(
                kind: .setting, identifier: MediaStateServiceSourcesPayload.settingKey, profileID: profileID
            )
            let captured = inputSources.sources.map {
                CapturedServiceSources(services: $0.services, addons: $0.addons, nuvioPluginsData: inputSources.nuvio.preparedData)
            }
            if !addCapturedServiceSourcesRecord(captured, existing: input.archive.records[name], to: &snapshot.records, profileID: profileID),
               input.archive.lastLocalRecordNames.contains(name) {
                snapshot.unreadableRecordNames.insert(name)
            }
        }
        var skyStreamEncodingOutcomes: [SkyStreamEncodingOutcome] = []
        for (profileID, capture) in input.skyStream {
            try Task.checkCancellation()
            let name = MediaStateSkyStreamScopePolicy.recordName(for: profileID)
            let (payload, outcome) = preparedSkyStreamMetadata(capture)
            skyStreamEncodingOutcomes.append(outcome)
            if let payload {
                snapshot.records[name] = MediaStateEnvelope(
                    recordName: name, kind: .skyStreamMetadata, payload: payload, modifiedAt: .distantPast
                )
            } else if let existing = input.archive.records[name], !existing.isDeleted,
                      let metadata = try? SkyStreamMediaStateDocument.decodeMetadataOnly(existing.payload),
                      let canonical = try? SkyStreamMediaStateDocument.encodeMetadataOnly(metadata) {
                var retained = existing
                retained.payload = canonical
                snapshot.records[name] = retained
            } else if input.archive.lastLocalRecordNames.contains(name) {
                snapshot.unreadableRecordNames.insert(name)
            }
        }
        for profile in input.profiles {
            try Task.checkCancellation()
            let libraryCaptured = profile.library.map {
                addLibraryRecords($0, to: &snapshot.records, profileID: profile.profileID, encoder: encoder)
            } ?? false
            preserveUnreadableCapture(
                libraryCaptured,
                kinds: [.libraryCollection, .libraryMembership],
                profileID: profile.profileID,
                priorNames: input.archive.lastLocalRecordNames,
                snapshot: &snapshot
            )
            let progressCaptured = input.progress.profiles[profile.profileID].map {
                let progress = ProgressPersistencePolicy.sanitizedResult(
                    $0,
                    preservingDeviceLocalReferences: true,
                    now: input.now
                ).value
                return addProgressRecords(progress, to: &snapshot.records, profileID: profile.profileID, encoder: encoder)
            } ?? false
            preserveUnreadableCapture(
                progressCaptured,
                kinds: [.movieProgress, .episodeProgress, .showMetadata, .hiddenUpNext],
                profileID: profile.profileID,
                priorNames: input.archive.lastLocalRecordNames,
                snapshot: &snapshot
            )
            let ratingsCaptured = profile.ratings.map {
                addRatingRecords($0, to: &snapshot.records, profileID: profile.profileID, encoder: encoder)
            } ?? false
            preserveUnreadableCapture(
                ratingsCaptured,
                kinds: [.rating],
                profileID: profile.profileID,
                priorNames: input.archive.lastLocalRecordNames,
                snapshot: &snapshot
            )
        }
        guard var reconciled = reconcileLocalCapture(
            snapshot: snapshot,
            archive: input.archive,
            now: input.now,
            suppressedDefaultRecordNames: input.suppressedDefaultRecordNames,
            defaultRecordNames: input.defaultRecordNames,
            tombstoneAuthority: input.tombstoneAuthority,
            cancellable: true
        ) else { throw CancellationError() }
        try Task.checkCancellation()
        let data = try encoder.encode(reconciled.archive)
        guard data.count <= Self.maximumArchiveBytes else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try Task.checkCancellation()
        return PreparedAutomaticCapture(reconciled: reconciled, data: data, skyStreamEncodingOutcomes: skyStreamEncodingOutcomes)
    }

    nonisolated private static func preserveUnreadableCapture(
        _ wasCaptured: Bool,
        kinds: Set<MediaStateKind>,
        profileID: UUID,
        priorNames: Set<String>,
        snapshot: inout LocalSnapshot
    ) {
        guard !wasCaptured else { return }
        snapshot.unreadableRecordNames.formUnion(priorNames.filter { name in
            guard let kind = MediaStateRecordName.kind(from: name), kinds.contains(kind) else { return false }
            return MediaStateRecordName.profileID(from: name) == profileID
        })
    }

    private func beginAutomaticLocalCapture() {
        captureTask = nil
        guard allowsAutomaticLocalCapture else {
            if MediaStatePlaybackLease.isActive { hasPlaybackDeferredLocalCapture = true }
            return
        }
        guard automaticCaptureWorker == nil else {
            automaticCaptureState.request()
            return
        }
        automaticCaptureState.begin()
        let input = makeAutomaticCaptureInput()
        guard input.version == automaticCaptureVersion(),
              ProgressManager.shared.mediaStateSnapshotIsCurrent(input.progress) else {
            scheduleLocalCapture()
            return
        }
        let workerID = UUID()
        let worker = Task.detached(priority: .utility) {
            try Self.prepareAutomaticCapture(input)
        }
        automaticCaptureWorkerID = workerID
        automaticCaptureWorker = worker
        Task { [weak self] in
            let result = await worker.result
            guard let self, self.automaticCaptureWorkerID == workerID else { return }
            self.automaticCaptureWorker = nil
            self.automaticCaptureWorkerID = nil
            switch result {
            case .success(let prepared):
                guard self.allowsAutomaticLocalCapture,
                      input.version == self.automaticCaptureVersion(),
                      ProgressManager.shared.mediaStateSnapshotIsCurrent(input.progress),
                      Date() >= input.now,
                      input.settings == self.captureSettings(profileIDs: input.profiles.map(\.profileID)),
                      input.version == self.automaticCaptureVersion() else {
                    if self.allowsAutomaticLocalCapture { self.scheduleLocalCapture() }
                    else if MediaStatePlaybackLease.isActive { self.hasPlaybackDeferredLocalCapture = true }
                    return
                }
                for outcome in prepared.skyStreamEncodingOutcomes {
                    self.applySkyStreamEncodingOutcome(outcome)
                }
                self.archive = prepared.reconciled.archive
                self.suppressedDefaultRecordNames = prepared.reconciled.suppressedDefaultRecordNames
                guard self.persistPreparedArchive(prepared.data) else {
                    self.automaticCaptureState.request()
                    return
                }
                self.stageDurableLocalCapture()
            case .failure(let error):
                if !(error is CancellationError) {
                    self.automaticCaptureState.request()
                    Logger.shared.log("MediaStateSync: failed to prepare local capture: \(error.localizedDescription)", type: "CloudSync")
                    return
                }
            }
            if self.automaticCaptureState.shouldSchedule(
                isAllowed: self.allowsAutomaticLocalCapture,
                hasWorker: self.automaticCaptureWorker != nil
            ) {
                self.scheduleLocalCapture()
            }
        }
    }

    private func stageDurableLocalCapture() {
        guard isArchiveStateDurable, durableArchiveRevision == archiveRevision,
              !isPreparedRecoverySyncBlocked else { return }
        let names = MediaStateAutomaticCaptureState.pendingNamesForStaging(
            in: archive,
            isDurable: isArchiveStateDurable,
            archiveRevision: archiveRevision,
            durableRevision: durableArchiveRevision
        )
        guard !names.isEmpty else { return }
#if os(iOS) || os(macOS)
        if isRemoteTransportModeActive {
            MediaStateRemoteTransportCoordinator.shared.scheduleDeferredSync(reason: "local-change")
        }
#endif
    }

    private func scheduleLocalCapture() {
        invalidateAutomaticCapture(reschedule: false)
        automaticCaptureState.request()
        guard !isPreparedRecoverySyncBlocked,
              MediaStateLocalCapturePolicy.capturesLocalChanges(isRemoteTransportModeActive: isRemoteTransportModeActive),
              !isApplyingRemoteState,
              !isWholeSnapshotRestoreInProgress else { return }
        guard MediaStatePlaybackLeaseLifecyclePolicy.allowsAutomaticSynchronization(
            isPlaybackLeaseActive: MediaStatePlaybackLease.isActive
        ) else {
            captureTask?.cancel()
            captureTask = nil
            hasPlaybackDeferredLocalCapture = true
            return
        }
        captureTask?.cancel()
        captureTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_250_000_000)
            guard !Task.isCancelled, let self else { return }
            guard MediaStatePlaybackLeaseLifecyclePolicy.allowsAutomaticSynchronization(
                    isPlaybackLeaseActive: MediaStatePlaybackLease.isActive
                  ) else {
                self.hasPlaybackDeferredLocalCapture = true
                return
            }
            self.beginAutomaticLocalCapture()
        }
    }

    #if os(macOS)
    func flushForMacTermination() -> Bool {
        captureTask?.cancel()
        captureTask = nil
        guard started else { return true }
        guard !isApplyingRemoteState, !isWholeSnapshotRestoreInProgress else { return false }
        guard !isLocalArchiveUnavailable else { return true }
        var persisted = false
        captureAndQueueLocalChanges(queueChanges: false) { persisted = $0 }
        if persisted { hasPlaybackDeferredLocalCapture = false }
        if persisted { return true }
        return !MediaStateLocalCapturePolicy.capturesLocalChanges(isRemoteTransportModeActive: isRemoteTransportModeActive)
            && !hasPlaybackDeferredLocalCapture
    }
    #endif

    private func flushPendingCapture(queueChanges: Bool = true) {
        captureTask?.cancel()
        captureTask = nil
        captureAndQueueLocalChanges(queueChanges: queueChanges) { [weak self] persisted in
            if persisted {
                self?.hasPlaybackDeferredLocalCapture = false
            }
        }
    }

    @discardableResult
    private func captureAndQueueLocalChanges(
        queueChanges: Bool = true,
        forPreparedRecoveryTransaction: Bool = false,
        persistenceResult: ((Bool) -> Void)? = nil
    ) -> [String] {
        invalidateAutomaticCapture(reschedule: false)
        guard !isLocalArchiveUnavailable,
              (!isPreparedRecoverySyncBlocked || forPreparedRecoveryTransaction),
              (MediaStateLocalCapturePolicy.capturesLocalChanges(isRemoteTransportModeActive: isRemoteTransportModeActive)
                || forPreparedRecoveryTransaction),
              !isApplyingRemoteState,
              (!isWholeSnapshotRestoreInProgress || forPreparedRecoveryTransaction) else {
            persistenceResult?(false)
            return []
        }
        let now = Date()
        let snapshot = buildLocalSnapshot()
        guard let reconciled = Self.reconcileLocalCapture(
            snapshot: snapshot,
            archive: archive,
            now: now,
            suppressedDefaultRecordNames: suppressedDefaultRecordNames,
            defaultRecordNames: defaultRecordNamesForInitialMigration(in: snapshot.records),
            tombstoneAuthority: captureTombstoneAuthority()
        ) else {
            persistenceResult?(false)
            return []
        }
        archive = reconciled.archive
        suppressedDefaultRecordNames = reconciled.suppressedDefaultRecordNames
        let pendingNames = reconciled.pendingNames
        let persisted = persistArchive()
        persistenceResult?(persisted)
        guard persisted else { return pendingNames }
        automaticCaptureState.begin()
        if queueChanges {
            queueRecordSaves(pendingNames)
        }
#if os(iOS) || os(macOS)
        if queueChanges, !pendingNames.isEmpty, isRemoteTransportModeActive {
            MediaStateRemoteTransportCoordinator.shared.scheduleDeferredSync(reason: "local-change")
        }
#endif
        return pendingNames
    }

    struct ReconciledLocalCapture: Sendable {
        var archive: MediaStateLocalArchive
        let suppressedDefaultRecordNames: Set<String>
        let pendingNames: [String]
    }

    nonisolated static func reconcileLocalCapture(
        snapshot: LocalSnapshot,
        archive sourceArchive: MediaStateLocalArchive,
        now: Date,
        suppressedDefaultRecordNames sourceSuppressedNames: Set<String>,
        defaultRecordNames: Set<String>,
        tombstoneAuthority: CaptureTombstoneAuthority,
        cancellable: Bool = false
    ) -> ReconciledLocalCapture? {
        var archive = sourceArchive
        var suppressedDefaultRecordNames = sourceSuppressedNames
        var current = snapshot.records
        var invalidLocalRecordNames = Set<String>()
        for (recordName, envelope) in Array(current) {
            if cancellable && Task.isCancelled { return nil }

            var validationCandidate = envelope
            if !validationCandidate.isDeleted {
                validationCandidate.modifiedAt = now
            }
            if let reason = MediaStateEnvelopeValidator.rejectionReason(
                for: validationCandidate,
                dictionaryKey: recordName,
                isLocalArchive: true
            ) {
                current.removeValue(forKey: recordName)
                invalidLocalRecordNames.insert(recordName)
                Logger.shared.log(
                    "MediaStateSync: omitted invalid local record \(recordName) (\(reason))",
                    type: "Error"
                )
            }
        }
        let currentlyDefaultRecordNames = defaultRecordNames.intersection(current.keys)
        var pendingNames: [String] = []

        for (recordName, candidate) in current {
            if cancellable && Task.isCancelled { return nil }
            if candidate.isDeleted {
                guard tombstoneAuthority.allows(recordName, kind: candidate.kind) else { continue }
                if let existing = archive.records[recordName] {
                    var resolved = existing.merged(with: candidate)
                            guard resolved != existing else { continue }
                    resolved.revision = MediaStateEnvelope.nextRevision(after: existing.revision)
                    archive.records[recordName] = resolved
                } else {
                    archive.records[recordName] = candidate
                }
                archive.suppressedLocalRecordPayloadHashes.removeValue(forKey: recordName)
                archive.deferredApplyManagerPayloadHashes.removeValue(forKey: recordName)
                pendingNames.append(recordName)
                continue
            }
            if let suppressedHash = archive.suppressedLocalRecordPayloadHashes[recordName] {
                guard Self.payloadSHA256(candidate.payload) != suppressedHash else {
                    continue
                }
                archive.suppressedLocalRecordPayloadHashes.removeValue(forKey: recordName)
            }
            if let deferredApplyHash = archive.deferredApplyManagerPayloadHashes[recordName] {
                guard Self.payloadSHA256(candidate.payload) != deferredApplyHash else {
                    continue
                }
                if deferredApplyHash != Self.payloadSHA256(Data()) {
                    archive.deferredApplyManagerPayloadHashes.removeValue(forKey: recordName)
                }
            }
            if let existing = archive.records[recordName] {
                if existing.isDeleted,
                   MediaStateLocalMigrationPolicy.shouldSuppressTombstoneResurrection(
                       named: recordName,
                       currentDefaultRecordNames: currentlyDefaultRecordNames
                   ) {
                    continue
                }
                guard existing.payload != candidate.payload ||
                        existing.isDeleted ||
                        existing.isCompleted != candidate.isCompleted ||
                        existing.settingScope != candidate.settingScope else {
                    continue
                }
                var changed = candidate
                changed.modifiedAt = now
                changed.revision = MediaStateEnvelope.nextRevision(after: existing.revision)
                let isExplicitReset = Self.progressWasExplicitlyReset(from: existing, to: candidate)
                changed.isExplicitReset = isExplicitReset
                if isExplicitReset {
                    changed.resetAt = now
                } else if candidate.isCompleted {
                    changed.resetAt = nil
                } else {
                    changed.resetAt = (existing.resetAt
                        ?? (existing.isExplicitReset ? existing.modifiedAt : nil))
                        .map { min($0, now) }
                }
                if let reason = MediaStateEnvelopeValidator.rejectionReason(
                    for: changed,
                    dictionaryKey: recordName,
                    isLocalArchive: true
                ) {
                    Logger.shared.log(
                        "MediaStateSync: omitted invalid captured record \(recordName) (\(reason))",
                        type: "Error"
                    )
                    continue
                }
                archive.records[recordName] = changed
            } else {
                if MediaStateLocalMigrationPolicy.shouldSuppressNewRecord(
                    named: recordName,
                    suppressedDefaultRecordNames: suppressedDefaultRecordNames,
                    currentDefaultRecordNames: currentlyDefaultRecordNames
                ) {
                    continue
                }
                suppressedDefaultRecordNames.remove(recordName)
                var added = candidate
                added.modifiedAt = now
                archive.records[recordName] = added
            }
            pendingNames.append(recordName)
        }

        let removedNames = archive.lastLocalRecordNames
            .subtracting(Set(current.keys))
            .subtracting(snapshot.unreadableRecordNames)
            .subtracting(invalidLocalRecordNames)
        for recordName in removedNames {
            if cancellable && Task.isCancelled { return nil }
            guard let existing = archive.records[recordName] else { continue }
            guard tombstoneAuthority.allows(recordName, kind: existing.kind) else { continue }
            archive.records[recordName] = existing.tombstone(at: now)
            pendingNames.append(recordName)
        }

        archive.lastLocalRecordNames = Set(current.keys)
            .union(snapshot.unreadableRecordNames)
            .union(invalidLocalRecordNames)
        archive.pendingLocalRecordNames.formUnion(pendingNames)
        return ReconciledLocalCapture(
            archive: archive,
            suppressedDefaultRecordNames: suppressedDefaultRecordNames,
            pendingNames: pendingNames
        )
    }

    nonisolated private static func progressWasExplicitlyReset(from existing: MediaStateEnvelope, to candidate: MediaStateEnvelope) -> Bool {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard existing.kind == .movieProgress || existing.kind == .episodeProgress else { return false }
        guard !candidate.isCompleted else { return false }

        if existing.kind == .movieProgress,
           let old = try? decoder.decode(MovieProgressEntry.self, from: existing.payload),
           let new = try? decoder.decode(MovieProgressEntry.self, from: candidate.payload) {
            return (old.isWatched || old.currentTime > 0) && new.currentTime == 0 && !new.isWatched
        }
        if existing.kind == .episodeProgress,
           let old = try? decoder.decode(EpisodeProgressEntry.self, from: existing.payload),
           let new = try? decoder.decode(EpisodeProgressEntry.self, from: candidate.payload) {
            return (old.isWatched || old.currentTime > 0) && new.currentTime == 0 && !new.isWatched
        }
        return false
    }



    struct LocalSnapshot: Sendable {
        var records: [String: MediaStateEnvelope] = [:]
        var unreadableRecordNames: Set<String> = []

        var recordNames: Set<String> {
            Set(records.keys).union(unreadableRecordNames)
        }
    }

    nonisolated private static let progressDomainKinds: Set<MediaStateKind> = [
        .movieProgress, .episodeProgress, .showMetadata, .hiddenUpNext
    ]

    private static let ratingDomainKinds: Set<MediaStateKind> = [.rating]

    private static let libraryDomainKinds: Set<MediaStateKind> = [
        .libraryCollection, .libraryMembership
    ]

    private func recordNames(
        ofKinds kinds: Set<MediaStateKind>,
        ofProfile profileID: UUID,
        in names: Set<String>
    ) -> Set<String> {
        names.filter { name in
            guard let kind = MediaStateRecordName.kind(from: name),
                  kinds.contains(kind) else { return false }
            return MediaStateRecordName.profileID(from: name) == profileID
        }
    }

    private func preserveIfUnreadable(
        _ didCapture: Bool,
        kinds: Set<MediaStateKind>,
        domain: String,
        profileID: UUID,
        into snapshot: inout LocalSnapshot
    ) {
        guard !didCapture else { return }
        let preserved = recordNames(
            ofKinds: kinds,
            ofProfile: profileID,
            in: archive.lastLocalRecordNames
        )
        snapshot.unreadableRecordNames.formUnion(preserved)
        Logger.shared.log(
            "MediaStateSync: refused to snapshot unreadable \(domain) for profile \(profileID); preserving \(preserved.count) record names",
            type: "CloudSync"
        )
    }

    private func buildLocalSnapshot() -> LocalSnapshot {
        var snapshot = LocalSnapshot()
        guard let authoritativeProfiles = ProfileManager.shared.profilesForMediaStateSync else {

            let preserved = archive.lastLocalRecordNames.filter { name in
                guard let kind = MediaStateRecordName.kind(from: name) else { return false }
                return kind == .profile || kind.isProfileScoped
            }
            snapshot.unreadableRecordNames.formUnion(preserved)
            addSettingRecords(to: &snapshot.records, profileID: nil)
            Logger.shared.log(
                "MediaStateSync: refused to snapshot an unreadable profile roster; preserving \(preserved.count) profile-owned record names",
                type: "CloudSync"
            )
            return snapshot
        }

        Self.addProfileRecords(authoritativeProfiles, to: &snapshot.records)
        for profile in authoritativeProfiles {

            preserveIfUnreadable(
                addLibraryRecords(to: &snapshot.records, profileID: profile.id),
                kinds: Self.libraryDomainKinds,
                domain: "library",
                profileID: profile.id,
                into: &snapshot
            )
            preserveIfUnreadable(
                addProgressRecords(to: &snapshot.records, profileID: profile.id),
                kinds: Self.progressDomainKinds,
                domain: "progress",
                profileID: profile.id,
                into: &snapshot
            )
            preserveIfUnreadable(
                addRatingRecords(to: &snapshot.records, profileID: profile.id),
                kinds: Self.ratingDomainKinds,
                domain: "ratings",
                profileID: profile.id,
                into: &snapshot
            )
            if !ProfileSettingsStore.sharesServices
                || profile.id == ProfileManager.defaultProfileID {
                let capturedSources = addServiceSourcesRecord(
                    to: &snapshot.records,
                    profileID: profile.id
                )
                if !capturedSources {
                    let name = MediaStateRecordName.make(
                        kind: .setting,
                        identifier: MediaStateServiceSourcesPayload.settingKey,
                        profileID: profile.id
                    )
                    if archive.lastLocalRecordNames.contains(name) {
                        snapshot.unreadableRecordNames.insert(name)
                    }
                    Logger.shared.log(
                        "MediaStateSync: refused to snapshot unreadable service sources for profile \(profile.id)",
                        type: "CloudSync"
                    )
                }
            }
            addSettingRecords(to: &snapshot.records, profileID: profile.id)
        }

        for profileID in MediaStateSkyStreamScopePolicy.profileIDs(
            from: authoritativeProfiles.map(\.id),
            sharesServices: ProfileSettingsStore.sharesServices
        ) {
            guard !addSkyStreamMetadataRecord(
                to: &snapshot.records,
                profileID: profileID
            ) else { continue }
            let recordName = MediaStateSkyStreamScopePolicy.recordName(for: profileID)
            if archive.lastLocalRecordNames.contains(recordName) {
                snapshot.unreadableRecordNames.insert(recordName)
            }
            Logger.shared.log(
                "MediaStateSync: refused to snapshot unreadable SkyStream metadata for profile \(profileID)",
                type: "CloudSync"
            )
        }
        addSettingRecords(to: &snapshot.records, profileID: nil)
        return snapshot
    }

    struct CaptureTombstoneAuthority: Sendable {
        let profileIDs: Set<UUID>
        let locallyDeletedProfileIDs: Set<UUID>
        let enabledSettingKeys: Set<String>

        func allows(_ recordName: String, kind: MediaStateKind) -> Bool {
            let owner: UUID?
            switch kind {
            case .profile:
                owner = MediaStateRecordName.identifier(from: recordName).flatMap(UUID.init(uuidString:))
            case _ where kind.isProfileScoped:
                owner = MediaStateRecordName.profileID(from: recordName)
            default:
                return true
            }
            guard let owner else { return true }
            guard profileIDs.contains(owner) else {
                return locallyDeletedProfileIDs.contains(owner)
            }
            if kind == .setting {
                guard let key = MediaStateRecordName.identifier(from: recordName) else { return false }
                return key == MediaStateServiceSourcesPayload.settingKey
                    || enabledSettingKeys.contains(key)
                    || MediaStateSettingRegistry.isLegacyReaderKey(key)
                    || MediaStateSettingRegistry.isLegacyDroppableKey(key)
            }
            return true
        }
    }

    private func captureTombstoneAuthority() -> CaptureTombstoneAuthority {
        let localSelections = MangayomiMediaLocalSelectionSnapshot(store: ProfileSettingsStore.services)
        let keys = MediaStateSettingRegistry.allKeys.filter { key in
            guard LunaSettingsSyncPreference.isEnabled,
                  MediaStateSettingRegistry.scope(for: key)?.appliesToCurrentPlatform == true else { return false }
            if MangayomiMediaLocalSelectionSnapshot.keys.contains(key), localSelections.sourceIDs == nil { return false }
            return LunaSettingsRegistry.scope(for: key) != .services
                || MediaStateServicesSettingSyncPolicy.participatesInGlobalSync(
                    sharesServices: ProfileSettingsStore.sharesServices
                )
        }
        return CaptureTombstoneAuthority(
            profileIDs: Set(ProfileManager.shared.profiles.map(\.id)),
            locallyDeletedProfileIDs: ProfileManager.shared.locallyDeletedProfileIDs,
            enabledSettingKeys: Set(keys)
        )
    }

    private func defaultRecordNamesForInitialMigration(
        in snapshot: [String: MediaStateEnvelope]? = nil
    ) -> Set<String> {
        var result: Set<String> = []

        for profile in ProfileManager.shared.profiles {

            let collections = LibraryManager.shared.collections(forProfile: profile.id) ?? []
            if let bookmarksIndex = collections.firstIndex(where: {
                $0.name.caseInsensitiveCompare("Bookmarks") == .orderedSame
            }) {
                let bookmarks = collections[bookmarksIndex]
                let isPristineDefault = bookmarksIndex == 0 &&
                    bookmarks.items.isEmpty &&
                    bookmarks.description == "Your bookmarked items"
                if isPristineDefault {
                    let name = MediaStateRecordName.make(
                        kind: .libraryCollection,
                        identifier: "bookmarks",
                        profileID: profile.id
                    )
                    if snapshot == nil || snapshot?[name] != nil {
                        result.insert(name)
                    }
                }
            }

        }

        let persistentSettingKeys: Set<String>
        if let bundleIdentifier = Bundle.main.bundleIdentifier,
           let persistentDomain = UserDefaults.standard.persistentDomain(forName: bundleIdentifier) {
            persistentSettingKeys = Set(persistentDomain.keys)
        } else {

            persistentSettingKeys = []
        }

        for key in MediaStateSettingRegistry.allKeys {
            guard key != MediaStateServiceSourcesPayload.settingKey else { continue }
            let storageScope = LunaSettingsRegistry.scope(for: key)
            guard storageScope == .profile else {
                if storageScope == .services,
                   !MediaStateServicesSettingSyncPolicy.participatesInGlobalSync(
                       sharesServices: ProfileSettingsStore.sharesServices
                   ) {
                    continue
                }
                let hasExplicitValue = persistentSettingKeys.contains(key)
                guard !hasExplicitValue else { continue }
                let name = MediaStateRecordName.make(kind: .setting, identifier: key)
                if snapshot == nil || snapshot?[name] != nil { result.insert(name) }
                continue
            }
            for profile in ProfileManager.shared.profiles {
                let hasExplicitValue = profile.id == ProfileManager.defaultProfileID
                    ? persistentSettingKeys.contains(key)
                    : ProfileSettingsStore.shared.hasExplicitValue(forKey: key, profile: profile.id)
                guard !hasExplicitValue else { continue }
                let name = MediaStateRecordName.make(
                    kind: .setting,
                    identifier: key,
                    profileID: profile.id
                )
                if snapshot == nil || snapshot?[name] != nil { result.insert(name) }
            }
        }

        return result
    }

    private struct LibraryCollectionPayload: Codable, Sendable {
        let id: UUID
        let key: String
        let name: String
        let description: String?
        let order: Int
    }

    private struct LibraryMembershipPayload: Codable, Sendable {
        let collectionKey: String
        let item: LibraryItem

        let order: Int?

        init(collectionKey: String, item: LibraryItem, order: Int? = nil) {
            self.collectionKey = collectionKey
            self.item = item
            self.order = order
        }
    }

    private struct DecodedLibraryMembership {
        let envelope: MediaStateEnvelope
        let payload: LibraryMembershipPayload
    }

    private struct RatingPayload: Codable, Sendable {
        let tmdbID: Int
        let isMovie: Bool?
        let seasonNumber: Int?
        let aniListID: Int?
        let malID: Int?
        let rating: Double?
        let note: String?
    }

    private struct BooleanPayload: Codable, Sendable {
        let value: Bool
    }

    nonisolated private static func addProfileRecords(
        _ profiles: [Profile],
        to result: inout [String: MediaStateEnvelope]
    ) {
        for profile in profiles {
            guard let data = MediaStateEnvelope.stableProfileData(profile) else { continue }
            guard data.count <= MediaStateEnvelope.maximumPayloadBytes else {
                Logger.shared.log(
                    "MediaStateSync: profile record skipped because its payload is too large id=\(profile.id)",
                    type: "CloudSync"
                )
                continue
            }
            let name = MediaStateRecordName.make(
                kind: .profile,
                identifier: profile.id.uuidString.lowercased()
            )
            result[name] = MediaStateEnvelope(
                recordName: name,
                kind: .profile,
                payload: data,
                modifiedAt: .distantPast
            )
        }
    }

    struct CapturedLibraryCollection: Sendable {
        let id: UUID
        let key: String
        let name: String
        let description: String?
        let items: [LibraryItem]
        let createdAt: Date

        init(_ collection: LibraryCollection) {
            id = collection.id
            key = collection.name.caseInsensitiveCompare("Bookmarks") == .orderedSame
                ? "bookmarks" : collection.id.uuidString.lowercased()
            name = collection.name
            description = collection.description
            items = collection.items
            createdAt = collection.createdAt
        }
    }

    @discardableResult
    private func addLibraryRecords(to result: inout [String: MediaStateEnvelope], profileID: UUID) -> Bool {
        guard let collections = LibraryManager.shared.collections(forProfile: profileID) else { return false }
        return Self.addLibraryRecords(
            collections.map(CapturedLibraryCollection.init),
            to: &result,
            profileID: profileID,
            encoder: encoder
        )
    }

    @discardableResult
    nonisolated private static func addLibraryRecords(
        _ storedCollections: [CapturedLibraryCollection],
        to result: inout [String: MediaStateEnvelope],
        profileID: UUID,
        encoder: JSONEncoder
    ) -> Bool {
        var capturedEveryItem = true
        for (order, collection) in storedCollections.enumerated() {
            let collectionKey = collection.key
            let payload = LibraryCollectionPayload(
                id: collection.id,
                key: collectionKey,
                name: collection.name,
                description: collection.description,
                order: order
            )
            guard let data = try? encoder.encode(payload) else {
                capturedEveryItem = false
                continue
            }
            let name = MediaStateRecordName.make(
                kind: .libraryCollection,
                identifier: collectionKey,
                profileID: profileID
            )
            result[name] = MediaStateEnvelope(
                recordName: name,
                kind: .libraryCollection,
                payload: data,
                modifiedAt: max(collection.createdAt, collection.items.map(\.dateAdded).max() ?? collection.createdAt)
            )

            for (itemOrder, item) in collection.items.enumerated() {
                guard let sanitizedResult = item.searchResult.sanitizedForPersistence else {
                    capturedEveryItem = false
                    continue
                }
                let sanitizedItem = LibraryItem(
                    searchResult: sanitizedResult,
                    dateAdded: item.dateAdded
                )
                let membership = LibraryMembershipPayload(
                    collectionKey: collectionKey,
                    item: sanitizedItem,
                    order: itemOrder
                )
                guard let itemData = try? encoder.encode(membership) else {
                    capturedEveryItem = false
                    continue
                }
                let itemName = MediaStateRecordName.make(
                    kind: .libraryMembership,

                    identifier: "\(collectionKey):\(sanitizedResult.stableIdentity)",
                    profileID: profileID
                )
                result[itemName] = MediaStateEnvelope(
                    recordName: itemName,
                    kind: .libraryMembership,
                    payload: itemData,
                    modifiedAt: item.dateAdded
                )
            }
        }
        return capturedEveryItem
    }

    @discardableResult
    private func addProgressRecords(to result: inout [String: MediaStateEnvelope], profileID: UUID) -> Bool {
        guard let progress = ProgressManager.shared.progressData(forProfile: profileID) else { return false }
        return Self.addProgressRecords(progress, to: &result, profileID: profileID, encoder: encoder)
    }

    @discardableResult
    nonisolated private static func addProgressRecords(
        _ progress: ProgressData,
        to result: inout [String: MediaStateEnvelope],
        profileID: UUID,
        encoder: JSONEncoder
    ) -> Bool {
        for movie in progress.movieProgress {
            var sanitizedMovie = movie
            sanitizedMovie.lastHref = nil
            sanitizedMovie.lastContentReference = nil
            guard let data = try? encoder.encode(sanitizedMovie) else { continue }
            let name = MediaStateRecordName.make(
                kind: .movieProgress,
                identifier: String(sanitizedMovie.id),
                profileID: profileID
            )
            result[name] = MediaStateEnvelope(
                recordName: name,
                kind: .movieProgress,
                payload: data,
                modifiedAt: sanitizedMovie.lastUpdated,
                isCompleted: sanitizedMovie.isWatched || sanitizedMovie.progress >= 0.85
            )
        }
        for episode in progress.episodeProgress {
            var sanitizedEpisode = episode
            sanitizedEpisode.lastHref = nil
            sanitizedEpisode.lastContentReference = nil
            guard let data = try? encoder.encode(sanitizedEpisode) else { continue }
            let name = MediaStateRecordName.make(
                kind: .episodeProgress,
                identifier: sanitizedEpisode.id,
                profileID: profileID
            )
            result[name] = MediaStateEnvelope(
                recordName: name,
                kind: .episodeProgress,
                payload: data,
                modifiedAt: sanitizedEpisode.lastUpdated,
                isCompleted: sanitizedEpisode.isWatched || sanitizedEpisode.progress >= 0.85
            )
        }
        for (showID, metadata) in progress.showMetadata {
            guard let data = try? encoder.encode(metadata) else { continue }
            let name = MediaStateRecordName.make(
                kind: .showMetadata,
                identifier: String(showID),
                profileID: profileID
            )
            result[name] = MediaStateEnvelope(
                recordName: name,
                kind: .showMetadata,
                payload: data,
                modifiedAt: .distantPast
            )
        }
        for showID in progress.hiddenUpNextShowIds {
            guard let data = try? encoder.encode(BooleanPayload(value: true)) else { continue }
            let name = MediaStateRecordName.make(
                kind: .hiddenUpNext,
                identifier: String(showID),
                profileID: profileID
            )
            result[name] = MediaStateEnvelope(
                recordName: name,
                kind: .hiddenUpNext,
                payload: data,
                modifiedAt: .distantPast
            )
        }
        return true
    }

    struct CapturedRatings: Sendable {
        let ratings: [String: Double]
        let notes: [String: String]
        var legacyAttachments: [String: UserRatingManager.LegacyAttachmentReceipt] = [:]
    }

    @discardableResult
    private func addRatingRecords(to result: inout [String: MediaStateEnvelope], profileID: UUID) -> Bool {
        guard let store = UserRatingManager.shared.ratingsAndNotes(forProfile: profileID) else { return false }
        return Self.addRatingRecords(
            CapturedRatings(ratings: store.ratings, notes: store.notes, legacyAttachments: store.legacyAttachments),
            to: &result,
            profileID: profileID,
            encoder: encoder
        )
    }

    @discardableResult
    nonisolated static func addRatingRecords(
        _ store: CapturedRatings,
        to result: inout [String: MediaStateEnvelope],
        profileID: UUID,
        encoder: JSONEncoder
    ) -> Bool {
        guard UserRatingManager.sanitizedLegacyAttachments(store.legacyAttachments, trustedLocal: true) == store.legacyAttachments else {
            return false
        }
        var captured: [String: MediaStateEnvelope] = [:]
        let ratings = store.ratings
        let notes = store.notes
        let identifiers = Set(ratings.keys).union(notes.keys)
        for identifier in identifiers {
            guard let identity = UserRatingManager.identity(for: identifier) else { continue }
            let payload = RatingPayload(tmdbID: identity.tmdbID, isMovie: identity.isMovie, seasonNumber: identity.seasonNumber, aniListID: identity.aniListID, malID: identity.malID, rating: ratings[identifier], note: notes[identifier])
            guard let data = try? encoder.encode(payload) else { continue }
            let name = MediaStateRecordName.make(kind: .rating, identifier: identifier, profileID: profileID)
            captured[name] = MediaStateEnvelope(
                recordName: name,
                kind: .rating,
                payload: data,
                modifiedAt: .distantPast
            )
        }
        for (identifier, receipt) in store.legacyAttachments {
            guard ratings[identifier] == nil, notes[identifier] == nil else { continue }
            let name = MediaStateRecordName.make(kind: .rating, identifier: identifier, profileID: profileID)
            let envelope = MediaStateEnvelope(
                recordName: name, kind: .rating, payload: Data(),
                modifiedAt: receipt.attachedAt, deletedAt: receipt.attachedAt
            )
            guard MediaStateEnvelopeValidator.rejectionReason(
                for: envelope, dictionaryKey: name, isLocalArchive: true
            ) == nil else { return false }
            captured[name] = envelope
        }
        result.merge(captured, uniquingKeysWith: { _, incoming in incoming })
        return true
    }

    private func addSettingRecords(
        to result: inout [String: MediaStateEnvelope],
        profileID: UUID?
    ) {
        var settings: [String: CapturedSetting] = [:]
        captureSettingValues(to: &settings, profileID: profileID)
        Self.addCapturedSettingRecords(settings, to: &result, priorRecords: archive.records)
    }

    nonisolated static func addCapturedSettingRecords(
        _ settings: [String: CapturedSetting],
        to result: inout [String: MediaStateEnvelope],
        priorRecords: [String: MediaStateEnvelope] = [:]
    ) {
        for (name, setting) in settings {
            let value = MediaStateSettingValueValidator.capturableLocalValue(
                setting.value.value, forKey: setting.key
            )
            let data: Data
            if let previous = priorRecords[name], !previous.isDeleted,
               previous.payload.count <= MediaStateEnvelope.maximumPayloadBytes,
               let previousValue = try? PropertyListSerialization.propertyList(from: previous.payload, options: [], format: nil),
               let previousCapture = CapturedPropertyListValue(previousValue),
               let currentCapture = CapturedPropertyListValue(value),
               currentCapture.isWireEquivalent(to: previousCapture) {
                data = previous.payload
            } else {
                guard let encoded = encodedPropertyList(for: value) else { continue }
                data = encoded
            }
            result[name] = MediaStateEnvelope(
                recordName: name, kind: .setting, payload: data,
                modifiedAt: .distantPast, settingScope: setting.scope
            )
        }
    }

    private func captureSettingValues(
        to result: inout [String: CapturedSetting],
        profileID: UUID?
    ) {
        guard LunaSettingsSyncPreference.isEnabled else { return }
        let localSelections = MangayomiMediaLocalSelectionSnapshot(store: ProfileSettingsStore.services)
        for key in MediaStateSettingRegistry.allKeys.sorted() {
            guard key != MediaStateServiceSourcesPayload.settingKey else { continue }
            guard let platformScope = MediaStateSettingRegistry.scope(for: key),
                  platformScope.appliesToCurrentPlatform else {
                continue
            }
            let storageScope = LunaSettingsRegistry.scope(for: key)
            let defaults: UserDefaults
            switch (storageScope, profileID) {
            case (.profile, let owner?):
                defaults = ProfileSettingsStore.shared.store(for: owner)
            case (.profile, nil):

                continue
            case (_, .some):

                continue
            case (.services, nil):
                guard MediaStateServicesSettingSyncPolicy.participatesInGlobalSync(
                    sharesServices: ProfileSettingsStore.sharesServices
                ) else {
                    continue
                }
                defaults = ProfileSettingsStore.shared.store(for: ProfileManager.defaultProfileID)
            case (.device, nil):
                defaults = ProfileSettingsStore.device
            }
            let name = MediaStateRecordName.make(
                kind: .setting,
                identifier: key,
                profileID: storageScope == .profile ? profileID : nil
            )
            guard let rawValue = defaults.object(forKey: key),
                  let value = localSelections.cloudValue(
                    rawValue, forKey: key,
                    preservesAbsentSelection: archive.records[name].map(\.isDeleted) ?? true
                  ),
                  let captured = CapturedPropertyListValue(value) else {
                continue
            }
            result[name] = CapturedSetting(key: key, scope: platformScope, value: captured)
        }
    }

    @discardableResult
    private func addServiceSourcesRecord(
        to result: inout [String: MediaStateEnvelope],
        profileID: UUID
    ) -> Bool {
        let name = MediaStateRecordName.make(
            kind: .setting, identifier: MediaStateServiceSourcesPayload.settingKey, profileID: profileID
        )
        return Self.addCapturedServiceSourcesRecord(
            capturedServiceSources(forProfile: profileID), existing: archive.records[name],
            to: &result, profileID: profileID
        )
    }

    nonisolated static func addCapturedServiceSourcesRecord(
        _ captured: CapturedServiceSources?,
        existing: MediaStateEnvelope?,
        to result: inout [String: MediaStateEnvelope],
        profileID: UUID
    ) -> Bool {
        guard let captured else { return false }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard var payload = MediaStateServiceSourcesPayload.captured(
            services: captured.services,
            stremioAddons: captured.addons,
            nuvioPluginsData: captured.nuvioPluginsData
        ) else { return false }
        let name = MediaStateRecordName.make(
            kind: .setting,
            identifier: MediaStateServiceSourcesPayload.settingKey,
            profileID: profileID
        )
        if payload.nuvioPluginsData == nil,
           let existing, !existing.isDeleted,
           let existingData = MediaStateSettingValueValidator.validatedValue(
               from: existing.payload,
               forKey: MediaStateServiceSourcesPayload.settingKey
           ) as? Data,
           let existingPayload = try? decoder.decode(
               MediaStateServiceSourcesPayload.self,
               from: existingData
           ) {
            payload.nuvioPluginsData = existingPayload.nuvioPluginsData
        }
        guard let canonical = MediaStateServiceSourcesPayload.canonicalData(payload),
              let data = encodedPropertyList(for: canonical),
              data.count <= MediaStateEnvelope.maximumPayloadBytes else {
            return false
        }
        result[name] = MediaStateEnvelope(
            recordName: name,
            kind: .setting,
            payload: data,
            modifiedAt: .distantPast,
            settingScope: .shared
        )
        return true
    }

    struct CapturedServiceSources: Sendable {
        let services: [MediaStateServiceSource]
        let addons: [MediaStateStremioAddon]
        let nuvioPluginsData: Data?
    }

    private func capturedServiceSources(forProfile profileID: UUID, includeNuvioMetadata: Bool = true) -> CapturedServiceSources? {
        if !FileManager.default.fileExists(atPath: ServiceStoreScope.storeURL(for: profileID).path) {
            return CapturedServiceSources(
                services: [],
                addons: [],
                nuvioPluginsData: includeNuvioMetadata ? capturedNuvioMetadata(forProfile: profileID) : nil
            )
        }
        typealias Captured = ([MediaStateServiceSource], [MediaStateStremioAddon])
        guard let captured = ServiceStoreScope.withReadOnlyStore(
            forProfile: profileID,
            { context -> Result<Captured, Error> in
                Result {
                    let serviceRequest = NSFetchRequest<NSManagedObject>(entityName: "ServiceEntity")
                    var serviceRowsWereComplete = true
                    let serviceEntities = try context.fetch(serviceRequest)
                    let services = serviceEntities.compactMap {
                        entity -> MediaStateServiceSource? in
                        guard let id = entity.value(forKey: "id") as? UUID else {
                            serviceRowsWereComplete = false
                            return nil
                        }
                        return MediaStateServiceSource(
                            id: id,
                            url: entity.value(forKey: "url") as? String ?? "",
                            jsonMetadata: entity.value(forKey: "jsonMetadata") as? String ?? "",
                            jsScript: entity.value(forKey: "jsScript") as? String ?? "",
                            isActive: entity.value(forKey: "isActive") as? Bool ?? true,
                            sortIndex: entity.value(forKey: "sortIndex") as? Int64 ?? 0
                        )
                    }

                    let addonRequest = NSFetchRequest<NSManagedObject>(entityName: "StremioAddonEntity")
                    var addonRowsWereComplete = true
                    let addonEntities = try context.fetch(addonRequest)
                    let addons = addonEntities.compactMap {
                        entity -> MediaStateStremioAddon? in
                        guard let id = entity.value(forKey: "id") as? UUID else {
                            addonRowsWereComplete = false
                            return nil
                        }
                        let persistedURL = entity.value(forKey: "configuredURL") as? String ?? ""
                        return MediaStateStremioAddon(
                            id: id,
                            configuredURL: StremioConfiguredURLVault.resolve(
                                addonID: id,
                                persistedURL: persistedURL,
                                profileID: profileID
                            ),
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
                    return (services, addons)
                }
            }
        ), case .success(let values) = captured else {
            return nil
        }

        return CapturedServiceSources(
            services: values.0,
            addons: values.1,
            nuvioPluginsData: includeNuvioMetadata ? capturedNuvioMetadata(forProfile: profileID) : nil
        )
    }

    private func capturedRawNuvioMetadata(forProfile profileID: UUID) -> CapturedNuvioMetadata {
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS) || os(tvOS)
        let settingsStore = ProfileSettingsStore.sharesServices
            ? UserDefaults.standard
            : ProfileSettingsStore.shared.store(for: profileID)
        return CapturedNuvioMetadata(
            persistedValue: settingsStore.object(forKey: "nuvioPluginsState.v2")
        )
#else
        return .unavailable
#endif
    }

    private func capturedNuvioMetadata(forProfile profileID: UUID) -> Data? {
        capturedRawNuvioMetadata(forProfile: profileID).preparedData
    }

    @discardableResult
    private func addSkyStreamMetadataRecord(
        to result: inout [String: MediaStateEnvelope],
        profileID: UUID
    ) -> Bool {
        let recordName = MediaStateSkyStreamScopePolicy.recordName(for: profileID)
        if let data = localSkyStreamMetadataPayload(forProfile: profileID) {
            result[recordName] = MediaStateEnvelope(
                recordName: recordName,
                kind: .skyStreamMetadata,
                payload: data,
                modifiedAt: .distantPast
            )
            return true
        }

        if let existing = archive.records[recordName],
           !existing.isDeleted,
           let snapshot = try? SkyStreamMediaStateDocument.decodeMetadataOnly(existing.payload),
           let canonical = try? SkyStreamMediaStateDocument.encodeMetadataOnly(snapshot) {
            var retained = existing
            retained.payload = canonical
            result[recordName] = retained
            return true
        }
        return false
    }

    private func localSkyStreamMetadataPayload(forProfile profileID: UUID) -> Data? {
        let (payload, outcome) = Self.preparedSkyStreamMetadata(capturedSkyStreamMetadata(forProfile: profileID))
        applySkyStreamEncodingOutcome(outcome)
        return payload
    }

    private func capturedSkyStreamMetadata(forProfile profileID: UUID) -> CapturedSkyStreamMetadata {
        let settings = ProfileSettingsStore.sharesServices
            ? UserDefaults.standard
            : ProfileSettingsStore.shared.store(for: profileID)
        if let pendingValue = settings.object(forKey: SkyStreamPluginManager.pendingSafeCloudSnapshotKey) {
            guard let data = pendingValue as? Data, data.count <= 50_000_000 else { return .unavailable }
            return .pending(data)
        }
#if os(tvOS)
        if profileID == ProfileManager.defaultProfileID,
           SkyStreamPluginManager.legacyOpaqueMetadataIsPendingMigration {
            return .unavailable
        }
#endif
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS) || os(tvOS)
        guard PlatformCapabilities.current.supportsSkyStreamPlugins else { return .unavailable }
        let targetStoreURL = ServiceStoreScope.storeURL(for: profileID).standardizedFileURL
        if targetStoreURL == ServiceStoreScope.activeStoreURL.standardizedFileURL {
            guard let capture = SkyStreamPluginManager.shared.privateCloudMetadataCapture() else { return .unavailable }
            return .active(capture)
        }
        guard FileManager.default.fileExists(atPath: targetStoreURL.path) else { return .persisted(nil) }
        let captured = ServiceStoreScope.withReadOnlyStore(forProfile: profileID) { context -> Result<Data?, Error> in
            Result {
                let request = NSFetchRequest<NSManagedObject>(entityName: "SkyStreamStateEntity")
                request.predicate = NSPredicate(format: "id == %@", SkyStreamStateEntity.singletonID)
                request.fetchLimit = 1
                guard let entity = try context.fetch(request).first else { return nil }
                guard let json = entity.value(forKey: "jsonState") as? String,
                      let data = json.data(using: .utf8), data.count <= 8 * 1_024 * 1_024 else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return data
            }
        }
        guard case .success(let data)? = captured else { return .unavailable }
        return .persisted(data)
#else
        guard profileID == ProfileManager.defaultProfileID,
              let data = SkyStreamPluginManager.shared.opaqueMediaStateSnapshotDataWithoutValidation() else { return .unavailable }
        return .opaque(data)
#endif
    }

    nonisolated static func preparedSkyStreamMetadata(
        _ capture: CapturedSkyStreamMetadata
    ) -> (Data?, SkyStreamEncodingOutcome) {
        let snapshot: SkyStreamBackupSnapshot?
        switch capture {
        case .unavailable: return (nil, .unchanged)
        case .pending(let data):
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            snapshot = try? decoder.decode(SkyStreamBackupSnapshot.self, from: data)
        case .persisted(let data):
            if let data {
                snapshot = SkyStreamPluginManager.completePrivateCloudMetadataSnapshot(fromPersistedStateData: data)
            } else {
                snapshot = SkyStreamBackupSnapshot(
                    repositories: [], plugins: [], createdAt: Date(timeIntervalSince1970: 0),
                    isSafeCloudSnapshot: true, privateCloudConfigurationIsComplete: true
                )
            }
        case .opaque(let data):
            snapshot = try? SkyStreamMediaStateDocument.decodeMetadataOnly(data)
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS) || os(tvOS)
        case .active(let capture):
            snapshot = SkyStreamPluginManager.materializePrivateCloudMetadataCapture(capture)
#endif
        }
        guard let snapshot else { return (nil, .unchanged) }
#if os(iOS) || os(macOS) || os(tvOS)
        guard let safe = PluginCloudConfiguration.skyStreamSnapshotForExperimentalCloudSync(snapshot) else { return (nil, .unchanged) }
#else
        let safe = snapshot
#endif
        do {
            return (try SkyStreamMediaStateDocument.encodeMetadataOnly(safe), .success)
        } catch {
            return (nil, .failure(String(reflecting: error)))
        }
    }

    private func applySkyStreamEncodingOutcome(_ outcome: SkyStreamEncodingOutcome) {
        switch outcome {
        case .unchanged: break
        case .success: lastSkyStreamMetadataEncodingFailure = nil
        case .failure(let failure):
            guard lastSkyStreamMetadataEncodingFailure != failure else { return }
            lastSkyStreamMetadataEncodingFailure = failure
            Logger.shared.log(
                "SkyStream sync metadata capture omitted; prior account record retained error=\(failure)",
                type: "CloudSync"
            )
        }
    }

    private func canonicalSkyStreamMetadataPayload(
        _ snapshot: SkyStreamBackupSnapshot
    ) -> Data? {
#if os(iOS) || os(macOS) || os(tvOS)
        guard let safeSnapshot = PluginCloudConfiguration.skyStreamSnapshotForExperimentalCloudSync(
            snapshot
        ) else { return nil }
#else
        let safeSnapshot = snapshot
#endif
        do {
            let canonical = try SkyStreamMediaStateDocument.encodeMetadataOnly(safeSnapshot)
            lastSkyStreamMetadataEncodingFailure = nil
            return canonical
        } catch {
            logSkyStreamMetadataEncodingFailureOnce(error)
            return nil
        }
    }

    private func logSkyStreamMetadataEncodingFailureOnce(_ error: Error) {
        let failure = String(reflecting: error)
        guard failure != lastSkyStreamMetadataEncodingFailure else { return }
        lastSkyStreamMetadataEncodingFailure = failure
        Logger.shared.log(
            "SkyStream sync metadata capture omitted; prior account record retained error=\(failure)",
            type: "CloudSync"
        )
    }

    @discardableResult

    nonisolated static func mergedArchiveValueMovedOffManagerValue(
        merged: MediaStateEnvelope,
        managerValue: MediaStateEnvelope
    ) -> Bool {
        merged.payload != managerValue.payload
            || merged.isDeleted
            || merged.isCompleted != managerValue.isCompleted
            || merged.settingScope != managerValue.settingScope
    }

    nonisolated static func managerPayloadHashesAwaitingApply(
        managerValues: [String: MediaStateEnvelope],
        archive sourceArchive: MediaStateLocalArchive
    ) -> [String: String] {
        var additions: [String: String] = [:]
        for (recordName, managerValue) in managerValues {
            guard sourceArchive.deferredApplyManagerPayloadHashes[recordName] == nil,
                  let merged = sourceArchive.records[recordName],
                  Self.mergedArchiveValueMovedOffManagerValue(
                    merged: merged,
                    managerValue: managerValue
                  ) else { continue }
            additions[recordName] = Self.payloadSHA256(managerValue.payload)
        }
        let absentHash = Self.payloadSHA256(Data())
        func absentDomain(_ record: MediaStateEnvelope) -> String {
            "\(MediaStateRecordName.profileID(from: record.recordName))|\(record.kind.rawValue)"
        }
        var absentDomains = Set(sourceArchive.deferredApplyManagerPayloadHashes.compactMap { name, hash -> String? in
            guard hash == absentHash, let record = sourceArchive.records[name] else { return nil }
            return absentDomain(record)
        })
        for record in sourceArchive.records.values {
            guard !record.isDeleted,
                  Self.progressDomainKinds.contains(record.kind) || record.kind == .rating,
                  managerValues[record.recordName] == nil,
                  sourceArchive.deferredApplyManagerPayloadHashes[record.recordName] == nil,
                  absentDomains.insert(absentDomain(record)).inserted else { continue }
            additions[record.recordName] = absentHash
        }
        return additions
    }

    @discardableResult
    private func markManagerValuesAwaitingDeferredApply(
        _ capturedValues: [String: MediaStateEnvelope]? = nil,
        persistsIncomingAuthority: Bool = true
    ) -> Bool {
        let managerValues = capturedValues ?? buildLocalSnapshot().records
        let additions = Self.managerPayloadHashesAwaitingApply(managerValues: managerValues, archive: archive)
        guard !additions.isEmpty else { return !persistsIncomingAuthority || persistArchive() }
        guard archive.deferredApplyManagerPayloadHashes.count + additions.count
                <= MediaStateLocalArchive.maximumDeferredApplyManagerPayloadHashes else {
            Logger.shared.log(
                "MediaStateSync: refused to mark \(additions.count) playback-deferred records; the deferral map would exceed its ceiling",
                type: "Error"
            )
            return false
        }
        archive.deferredApplyManagerPayloadHashes.merge(additions) { existing, _ in existing }
        return !persistsIncomingAuthority || persistArchive()
    }

    @discardableResult





    private func invalidLocalProgressRecordNames(in managerValues: [String: MediaStateEnvelope]) -> Set<String> {
        let validationClock = Date()
        return Set(managerValues.compactMap { recordName, envelope in
            guard Self.progressDomainKinds.contains(envelope.kind) else { return nil }
            var candidate = envelope
            candidate.modifiedAt = validationClock
            return MediaStateEnvelopeValidator.rejectionReason(
                for: candidate,
                dictionaryKey: recordName,
                isLocalArchive: true
            ) == nil ? nil : recordName
        })
    }

    @discardableResult
    private func applyArchiveToManagers(
        allowsConfirmedEmptyRoster: Bool = false,
        persistsIncomingAuthority: Bool = true
    ) -> Bool {
        guard !isLocalArchiveUnavailable else {
            Logger.shared.log(
                "MediaStateSync: refused archive apply while canonical state is unavailable",
                type: "Error"
            )
            return false
        }
        if let reason = MediaStateEnvelopeValidator.rejectionReason(
            for: archive.records,
            isLocalArchive: true
        ) {
            Logger.shared.log(
                "MediaStateSync: refused to apply an invalid archive (\(reason))",
                type: "Error"
            )
            return false
        }
        let managerValues = buildLocalSnapshot().records
        guard markManagerValuesAwaitingDeferredApply(
            managerValues, persistsIncomingAuthority: persistsIncomingAuthority
        ) else { return false }
        let invalidLocalProgressRecordNames = invalidLocalProgressRecordNames(in: managerValues)
        var failedDomains: [UUID: Set<MediaStateKind>] = [:]
        isApplyingRemoteState = true
        defer { isApplyingRemoteState = false }

        applyProfileRecords(allowsConfirmedEmptyRoster: allowsConfirmedEmptyRoster)
        for profileID in profileIDsPresentInArchive() {
            applyLibraryRecords(forProfile: profileID)
            if MediaStateInvalidLocalDomainPolicy.shouldPreserveLocalDomain(
                invalidRecordNames: invalidLocalProgressRecordNames,
                domainKinds: Self.progressDomainKinds,
                profileID: profileID
            ) {
                Logger.shared.log(
                    "MediaStateSync: preserved local progress for profile \(profileID) because it contains a record that cannot be represented safely",
                    type: "Error"
                )
            } else if !applyProgressRecords(forProfile: profileID) {
                failedDomains[profileID, default: []].formUnion(Self.progressDomainKinds)
            }
            if !applyRatingRecords(forProfile: profileID) {
                failedDomains[profileID, default: []].insert(.rating)
            }
        }
        let serviceSourcesApplied = applyServiceSourcesRecords()
        applySettingRecords()
        applySkyStreamMetadataRecords()
        archive.deferredApplyManagerPayloadHashes = archive.deferredApplyManagerPayloadHashes.filter { name, _ in
            guard let kind = archive.records[name]?.kind else { return false }
            if !serviceSourcesApplied, kind == .setting,
               MediaStateRecordName.identifier(from: name) == MediaStateServiceSourcesPayload.settingKey {
                return true
            }
            return failedDomains[MediaStateRecordName.profileID(from: name)]?.contains(kind) == true
        }
        guard !persistsIncomingAuthority || persistArchive() else { return false }
        NotificationCenter.default.post(name: .mediaStateDidRestore, object: self)
        return failedDomains.isEmpty && serviceSourcesApplied
    }

    private func profileIDsPresentInArchive() -> [UUID] {
        var ids = ProfileManager.shared.profiles.map(\.id)
        let known = Set(ids)

        let deletedOwners = Set(
            archive.records.values
                .filter { $0.kind == .profile && $0.isDeleted }
                .compactMap { MediaStateRecordName.identifier(from: $0.recordName) }
                .compactMap(UUID.init(uuidString:))
        )
        for envelope in archive.records.values where envelope.kind.isProfileScoped {

            guard !envelope.isDeleted else { continue }
            let owner = MediaStateRecordName.profileID(from: envelope.recordName)
            if !known.contains(owner), !ids.contains(owner), !deletedOwners.contains(owner) {
                ids.append(owner)
            }
        }
        return ids
    }

    private func applyProfileRecords(allowsConfirmedEmptyRoster: Bool = false) {

        guard archive.records.values.contains(where: { $0.kind == .profile }) else { return }

        let liveProfileRecords = activeRecords(of: .profile)
        guard !liveProfileRecords.isEmpty else {
            if allowsConfirmedEmptyRoster {
                ProfileManager.shared.replaceProfilesForMediaState(
                    [],
                    allowsEmptyRosterForConfirmedAccountBoundary: true,
                    preservingDeviceLocalSourceConfiguration: true
                )
                return
            }
            Logger.shared.log(
                "MediaStateSync: every profile record in the archive is a tombstone; kept the local roster rather than collapsing it to a fresh default",
                type: "CloudSync"
            )
            return
        }
        let localProfiles = Dictionary(
            ProfileManager.shared.profiles.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var resolved: [Profile] = []

        for envelope in liveProfileRecords {
            if let profile = try? decoder.decode(Profile.self, from: envelope.payload) {

                resolved.append(localProfiles[profile.id]?.applyingSyncedRecord(profile) ?? profile)
                continue
            }

            guard let owner = MediaStateRecordName.identifier(from: envelope.recordName)
                .flatMap(UUID.init(uuidString:)) else {

                Logger.shared.log(
                    "MediaStateSync: profile record \(envelope.recordName) did not decode and names no profile; skipped the roster merge rather than risk deleting one",
                    type: "CloudSync"
                )
                return
            }

            if let local = localProfiles[owner] {
                Logger.shared.log(
                    "MediaStateSync: profile record \(envelope.recordName) did not decode; kept the local profile instead of reading it as a deletion",
                    type: "CloudSync"
                )
                resolved.append(local)
            } else {
                Logger.shared.log(
                    "MediaStateSync: profile record \(envelope.recordName) did not decode and is unknown to this device; left it out of the roster",
                    type: "CloudSync"
                )
            }
        }

        ProfileManager.shared.replaceProfilesForMediaState(
            resolved,
            preservingDeviceLocalSourceConfiguration: allowsConfirmedEmptyRoster
        )
    }

    private func activeRecords(of kind: MediaStateKind) -> [MediaStateEnvelope] {
        archive.records.values.filter {
            $0.kind == kind && !$0.isDeleted && $0.settingScope.appliesToCurrentPlatform
        }
    }

    private func activeRecords(of kind: MediaStateKind, forProfile profileID: UUID) -> [MediaStateEnvelope] {
        activeRecords(of: kind).filter {
            MediaStateRecordName.profileID(from: $0.recordName) == profileID
        }
    }

    private func recordsOwned(by profileID: UUID) -> [MediaStateEnvelope] {
        archive.records.values.filter {
            $0.kind.isProfileScoped &&
                MediaStateRecordName.profileID(from: $0.recordName) == profileID
        }
    }

    private func applyLibraryRecords(forProfile profileID: UUID) {
        let allRecords = recordsOwned(by: profileID)
        guard MediaStateLibraryRestorePolicy.hasCollectionDefinitionHistory(in: allRecords) else {
            return
        }

        let definitions = activeRecords(of: .libraryCollection, forProfile: profileID).compactMap {
            try? decoder.decode(LibraryCollectionPayload.self, from: $0.payload)
        }

        let memberships = activeRecords(of: .libraryMembership, forProfile: profileID).compactMap {
            envelope -> DecodedLibraryMembership? in
            guard let payload = try? decoder.decode(
                LibraryMembershipPayload.self,
                from: envelope.payload
            ) else { return nil }
            return DecodedLibraryMembership(envelope: envelope, payload: payload)
        }
        var membershipsByCollection: [String: [String: DecodedLibraryMembership]] = [:]
        for membership in memberships {
            let collectionKey = membership.payload.collectionKey
            let stableIdentity = membership.payload.item.searchResult.stableIdentity
            if let current = membershipsByCollection[collectionKey]?[stableIdentity],
               !prefersLibraryMembership(membership, over: current) {
                continue
            }
            membershipsByCollection[collectionKey, default: [:]][stableIdentity] = membership
        }

        let collections = definitions.sorted { $0.order < $1.order }.map { definition in
            LibraryCollection(
                id: definition.id,
                name: definition.name,

                items: (membershipsByCollection[definition.key].map { Array($0.values) } ?? [])
                    .sorted { lhs, rhs in
                        switch (lhs.payload.order, rhs.payload.order) {
                        case let (l?, r?):
                            if l != r { return l < r }
                        case (_?, nil):
                            return true
                        case (nil, _?):
                            return false
                        case (nil, nil):
                            break
                        }
                        if lhs.payload.item.dateAdded != rhs.payload.item.dateAdded {
                            return lhs.payload.item.dateAdded < rhs.payload.item.dateAdded
                        }
                        return lhs.payload.item.searchResult.stableIdentity <
                            rhs.payload.item.searchResult.stableIdentity
                    }
                    .map(\.payload.item),
                description: definition.description
            )
        }
        LibraryManager.shared.replaceCollectionsForMediaState(collections, forProfile: profileID)
    }

    private func prefersLibraryMembership(
        _ candidate: DecodedLibraryMembership,
        over current: DecodedLibraryMembership
    ) -> Bool {
        if candidate.envelope.modifiedAt != current.envelope.modifiedAt {
            return candidate.envelope.modifiedAt > current.envelope.modifiedAt
        }
        if candidate.envelope.revision != current.envelope.revision {
            return candidate.envelope.revision > current.envelope.revision
        }
        let expectedIdentifier = "\(candidate.payload.collectionKey):\(candidate.payload.item.searchResult.stableIdentity)"
        let candidateIsTyped = MediaStateRecordName.identifier(
            from: candidate.envelope.recordName
        ) == expectedIdentifier
        let currentIsTyped = MediaStateRecordName.identifier(
            from: current.envelope.recordName
        ) == expectedIdentifier
        if candidateIsTyped != currentIsTyped { return candidateIsTyped }
        return candidate.envelope.recordName > current.envelope.recordName
    }

    private func applyProgressRecords(forProfile profileID: UUID) -> Bool {

        guard let currentProgress = ProgressManager.shared.progressData(forProfile: profileID) else {
            Logger.shared.log(
                "MediaStateSync: refused to apply progress records for profile \(profileID) because the local store could not be read",
                type: "CloudSync"
            )
            return true
        }

        guard MediaStateProgressRestorePolicy.hasWatchHistory(in: recordsOwned(by: profileID)) else {
            let localEntryCount = currentProgress.movieProgress.count
                + currentProgress.episodeProgress.count
            if localEntryCount > 0 {
                Logger.shared.log(
                    "MediaStateSync: refused to apply progress records with no watch history over \(localEntryCount) local entries for profile \(profileID)",
                    type: "CloudSync"
                )
            }
            return true
        }
        let currentMovies = Dictionary(
            currentProgress.movieProgress.map { ($0.id, $0) },
            uniquingKeysWith: { current, candidate in
                candidate.lastUpdated >= current.lastUpdated ? candidate : current
            }
        )
        let currentEpisodes = Dictionary(
            currentProgress.episodeProgress.map { ($0.id, $0) },
            uniquingKeysWith: { current, candidate in
                candidate.lastUpdated >= current.lastUpdated ? candidate : current
            }
        )
        var progress = ProgressData()
        progress.movieProgress = activeRecords(of: .movieProgress, forProfile: profileID).compactMap {
            try? decoder.decode(MovieProgressEntry.self, from: $0.payload)
        }.map { incoming in
            var merged = incoming
            merged.lastHref = currentMovies[incoming.id]?.lastHref
            merged.lastServiceId = currentMovies[incoming.id]?.lastServiceId ?? incoming.lastServiceId
            merged.lastSourceId = currentMovies[incoming.id]?.lastSourceId ?? incoming.lastSourceId
            merged.lastContentReference = currentMovies[incoming.id]?.lastContentReference
            return merged
        }
        progress.episodeProgress = activeRecords(of: .episodeProgress, forProfile: profileID).compactMap {
            try? decoder.decode(EpisodeProgressEntry.self, from: $0.payload)
        }.map { incoming in
            var merged = incoming
            merged.lastHref = currentEpisodes[incoming.id]?.lastHref
            merged.lastServiceId = currentEpisodes[incoming.id]?.lastServiceId ?? incoming.lastServiceId
            merged.lastSourceId = currentEpisodes[incoming.id]?.lastSourceId ?? incoming.lastSourceId
            merged.lastContentReference = currentEpisodes[incoming.id]?.lastContentReference
            return merged
        }
        progress.showMetadata = Dictionary(
            activeRecords(of: .showMetadata, forProfile: profileID).compactMap { envelope in
                guard let value = try? decoder.decode(ShowMetadata.self, from: envelope.payload) else { return nil }
                return (value.showId, value)
            },
            uniquingKeysWith: { _, candidate in candidate }
        )
        progress.hiddenUpNextShowIds = Set(activeRecords(of: .hiddenUpNext, forProfile: profileID).compactMap { envelope in
            MediaStateRecordName.identifier(from: envelope.recordName).flatMap(Int.init)
        })
        return ProgressManager.shared.applyRestoredProgressData(progress, forProfile: profileID)
    }

    private func applyRatingRecords(forProfile profileID: UUID) -> Bool {

        guard let localStore = UserRatingManager.shared.ratingsAndNotes(forProfile: profileID) else {
            Logger.shared.log(
                "MediaStateSync: skipped rating restore for profile \(profileID); local store is unreadable",
                type: "CloudSync"
            )
            return true
        }

        guard MediaStateRatingRestorePolicy.hasRatingHistory(in: recordsOwned(by: profileID)) else {
            let localEntryCount = Set(localStore.ratings.keys).union(localStore.notes.keys).count
            if localEntryCount > 0 {
                Logger.shared.log(
                    "MediaStateSync: refused to apply rating records with no rating history over \(localEntryCount) local entries for profile \(profileID)",
                    type: "CloudSync"
                )
            }
            return true
        }

        guard let store = Self.ratingStore(from: recordsOwned(by: profileID), forProfile: profileID) else { return false }
        return UserRatingManager.shared.restoreRatingsAndNotes(
            ratings: store.ratings,
            notes: store.notes,
            legacyAttachments: store.legacyAttachments,
            forProfile: profileID
        )
    }

    nonisolated static func ratingStore(from records: [MediaStateEnvelope], forProfile profileID: UUID) -> CapturedRatings? {
        var ratings: [String: Double] = [:]
        var notes: [String: String] = [:]
        var legacyAttachments: [String: UserRatingManager.LegacyAttachmentReceipt] = [:]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        for envelope in records where envelope.kind == .rating && MediaStateRecordName.profileID(from: envelope.recordName) == profileID {
            guard let identifier = MediaStateRecordName.identifier(from: envelope.recordName),
                  let identity = UserRatingManager.identity(for: identifier),
                  identifier == UserRatingManager.storageKey(
                    tmdbID: identity.tmdbID, isMovie: identity.isMovie, seasonNumber: identity.seasonNumber,
                    aniListID: identity.aniListID, malID: identity.malID
                  ) else { return nil }
            guard MediaStateEnvelopeValidator.rejectionReason(
                for: envelope, dictionaryKey: envelope.recordName, isLocalArchive: true
            ) == nil else { return nil }
            if envelope.isDeleted {
                if identity.isMovie == nil, let deletedAt = envelope.deletedAt {
                    legacyAttachments[identifier] = UserRatingManager.LegacyAttachmentReceipt(
                        destinationKey: nil, attachedAt: deletedAt, rating: nil, note: ""
                    )
                }
                continue
            }
            guard let value = try? decoder.decode(RatingPayload.self, from: envelope.payload) else { return nil }
            let key = UserRatingManager.storageKey(tmdbID: value.tmdbID, isMovie: value.isMovie, seasonNumber: value.seasonNumber, aniListID: value.aniListID, malID: value.malID)
            ratings[key] = value.rating
            notes[key] = value.note
        }
        guard UserRatingManager.sanitizedLegacyAttachments(legacyAttachments, trustedLocal: true) == legacyAttachments else { return nil }
        return CapturedRatings(ratings: ratings, notes: notes, legacyAttachments: legacyAttachments)
    }

    private func applySettingRecords() {
        guard LunaSettingsSyncPreference.isEnabled else { return }
        let localSelections = MangayomiMediaLocalSelectionSnapshot(store: ProfileSettingsStore.services)
        defer { localSelections.restore() }
#if os(iOS) || os(macOS)

        let notificationStore = ProfileSettingsStore.active
        let previousNotificationSubscriptions = notificationStore.string(
            forKey: LocalNotificationManager.subscriptionsStorageKey
        )
        let previousEpisodeReminders = notificationStore.string(
            forKey: LocalNotificationManager.episodeRemindersStorageKey
        )
#endif
        let liveProfileIDs = Set(ProfileManager.shared.profiles.map(\.id))
        MediaStateSettingRestorePolicy.apply(
            records: archive.records.values.filter { envelope in
                guard envelope.kind == .setting,
                      let key = MediaStateRecordName.identifier(from: envelope.recordName) else {
                    return false
                }
                guard key != MediaStateServiceSourcesPayload.settingKey else { return false }
                if LunaSettingsRegistry.scope(for: key) == .services,
                   !MediaStateServicesSettingSyncPolicy.participatesInGlobalSync(
                       sharesServices: ProfileSettingsStore.sharesServices
                   ) {
                    return false
                }
                guard LunaSettingsRegistry.scope(for: key) == .profile else { return true }
                return liveProfileIDs.contains(
                    MediaStateRecordName.profileID(from: envelope.recordName)
                )
            }
        ) { key, owner in
            switch LunaSettingsRegistry.scope(for: key) {
            case .profile:
                return ProfileSettingsStore.shared.store(for: owner)
            case .services:
                return ProfileSettingsStore.shared.store(for: ProfileManager.defaultProfileID)
            case .device:
                return ProfileSettingsStore.device
            }
        }
        LunaTheme.shared.reloadForActiveProfile()
        AlgorithmManager.shared.reloadForActiveProfile()
        Settings.current?.reloadForActiveProfile()
#if os(iOS) || os(macOS)
        reloadLocalNotificationSelectionsIfNeeded(
            previousSubscriptions: previousNotificationSubscriptions,
            previousEpisodeReminders: previousEpisodeReminders
        )
#endif
    }

    private func applyServiceSourcesRecords() -> Bool {
        var allApplied = true
        let targetProfileIDs = ProfileSettingsStore.sharesServices
            ? [ProfileManager.defaultProfileID]
            : ProfileManager.shared.profiles.map(\.id)
        for profileID in targetProfileIDs {
            let name = MediaStateRecordName.make(
                kind: .setting,
                identifier: MediaStateServiceSourcesPayload.settingKey,
                profileID: profileID
            )
            guard let envelope = archive.records[name], !envelope.isDeleted,
                  let encoded = MediaStateSettingValueValidator.validatedValue(
                      from: envelope.payload,
                      forKey: MediaStateServiceSourcesPayload.settingKey
                  ) as? Data,
                  let payload = try? decoder.decode(
                      MediaStateServiceSourcesPayload.self,
                      from: encoded
                  ), payload.isCanonicalAndCloudSafe else {
                continue
            }
            if !applyServiceSources(payload, forProfile: profileID) { allApplied = false }
        }
        return allApplied
    }

    private func applyServiceSources(
        _ incoming: MediaStateServiceSourcesPayload,
        forProfile profileID: UUID
    ) -> Bool {
        guard incoming.isCanonicalAndCloudSafe,
              let current = capturedServiceSources(forProfile: profileID) else {
            return false
        }
        var comparableCurrent = MediaStateServiceSourcesPayload.sanitized(
            services: current.services,
            stremioAddons: current.addons,
            nuvioPluginsData: current.nuvioPluginsData
        )
        if incoming.nuvioPluginsData == nil {
            comparableCurrent.nuvioPluginsData = nil
        }
        guard comparableCurrent != incoming else {
#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS) || os(tvOS)
            return applyNuvioMetadata(incoming.nuvioPluginsData, forProfile: profileID)
#else
            return true
#endif
        }

        let services = MediaStateServiceSourcesPayload.mergedServices(
            current: current.services,
            incoming: incoming.services
        )
        let addons = MediaStateServiceSourcesPayload.mergedStremioAddons(
            current: current.addons,
            incoming: incoming.stremioAddons
        )
        ServiceStoreScope.replaceSources(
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
            forProfile: profileID
        )

#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS) || os(tvOS)
        return applyNuvioMetadata(incoming.nuvioPluginsData, forProfile: profileID)
#else
        return true
#endif
    }

#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS) || os(tvOS)
    private func applyNuvioMetadata(_ data: Data?, forProfile profileID: UUID) -> Bool {
        guard data != nil else { return true }
        guard let data,
              let incoming = try? decoder.decode(NuvioStoredPluginsState.self, from: data) else {
            return false
        }
        guard let safeIncoming = PluginCloudConfiguration.nuvioStateForExperimentalCloudSync(incoming) else {
            Logger.shared.log(
                "MediaStateSync: refused incomplete Nuvio metadata for profile \(profileID)",
                type: "Error"
            )
            return false
        }
        let canonicalEncoder = JSONEncoder()
        canonicalEncoder.outputFormatting = [.sortedKeys]
        guard let canonicalIncoming = try? canonicalEncoder.encode(safeIncoming),
              canonicalIncoming == data else {
            Logger.shared.log(
                "MediaStateSync: refused non-canonical Nuvio metadata for profile \(profileID)",
                type: "Error"
            )
            return false
        }

        let settingsStore = ProfileSettingsStore.sharesServices
            ? UserDefaults.standard
            : ProfileSettingsStore.shared.store(for: profileID)
        let current = settingsStore.data(forKey: "nuvioPluginsState.v2").flatMap {
            try? decoder.decode(NuvioStoredPluginsState.self, from: $0)
        } ?? NuvioStoredPluginsState()
        let merged = PluginCloudConfiguration.nuvioRestorePlanForExperimentalCloudSync(
            incoming: safeIncoming,
            current: current
        ).state

        guard let encoded = try? encoder.encode(merged) else { return false }
        settingsStore.set(encoded, forKey: "nuvioPluginsState.v2")

        let targetsActiveStore = ServiceStoreScope.storeURL(for: profileID).standardizedFileURL
            == ServiceStoreScope.activeStoreURL.standardizedFileURL
        if targetsActiveStore, PlatformCapabilities.current.supportsNuvioPlugins,
           NuvioPluginManager.shared.state != merged || NuvioPluginManager.shared.storedStateIsUnreadable {
            let expectedScopeGeneration = ServiceStoreScope.generation
            guard NuvioPluginManager.shared.reloadCommittedStateAfterSync(
                expectedScopeGeneration: expectedScopeGeneration
            ) else { return false }
        }
        return true
    }
#endif

    private func applySkyStreamMetadataRecords() {
        guard archive.records.values.contains(where: { $0.kind == .skyStreamMetadata }) else {
            return
        }
        let profileIDs = MediaStateSkyStreamScopePolicy.profileIDs(
            from: ProfileManager.shared.profiles.map(\.id),
            sharesServices: ProfileSettingsStore.sharesServices
        )
        for profileID in profileIDs {
            applySkyStreamMetadataRecord(forProfile: profileID)
        }
    }

    private func applySkyStreamMetadataRecord(forProfile profileID: UUID) {
        let recordName = MediaStateSkyStreamScopePolicy.recordName(for: profileID)
        guard let envelope = archive.records[recordName],
              !envelope.isDeleted,
              let snapshot = try? SkyStreamMediaStateDocument.decodeMetadataOnly(envelope.payload),
              let canonicalData = canonicalSkyStreamMetadataPayload(snapshot) else {
            return
        }
        let payloadHash = Self.payloadSHA256(canonicalData)
        guard lastAppliedSkyStreamPayloadHashes[recordName] != payloadHash,
              inFlightSkyStreamPayloadHashes[recordName] != payloadHash else { return }

#if (os(iOS) && !targetEnvironment(macCatalyst)) || os(macOS) || os(tvOS)
        guard PlatformCapabilities.current.supportsSkyStreamPlugins else {
            lastAppliedSkyStreamPayloadHashes[recordName] = payloadHash
            return
        }
        let settings = ProfileSettingsStore.sharesServices
            ? UserDefaults.standard
            : ProfileSettingsStore.shared.store(for: profileID)
        let pendingKey = SkyStreamPluginManager.pendingSafeCloudSnapshotKey
        if settings.object(forKey: pendingKey) == nil,
           localSkyStreamMetadataPayload(forProfile: profileID) == canonicalData {
            lastAppliedSkyStreamPayloadHashes[recordName] = payloadHash
            return
        }
        guard let pendingData = pendingSkyStreamSnapshotData(snapshot) else { return }
        settings.set(pendingData, forKey: pendingKey)
        guard settings.synchronize(),
              settings.data(forKey: pendingKey) == pendingData else {
            Logger.shared.log(
                "SkyStream sync metadata staging failed for profile \(profileID)",
                type: "CloudSync"
            )
            return
        }

        let targetsActiveStore = ServiceStoreScope.storeURL(for: profileID).standardizedFileURL
            == ServiceStoreScope.activeStoreURL.standardizedFileURL
        guard targetsActiveStore else {
            lastAppliedSkyStreamPayloadHashes[recordName] = payloadHash
            return
        }
        let scopeAuthority = SkyStreamServiceScopeAuthority.capture()
        let generation = accountPreparationGeneration
        skyStreamRestoreTask?.cancel()
        inFlightSkyStreamPayloadHashes[recordName] = payloadHash
        skyStreamRestoreTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.inFlightSkyStreamPayloadHashes[recordName] == payloadHash {
                    self.inFlightSkyStreamPayloadHashes.removeValue(forKey: recordName)
                }
            }
            let manager = SkyStreamPluginManager.shared
            var attemptsRemaining = 600
            while !manager.isLoaded,
                  attemptsRemaining > 0,
                  !Task.isCancelled,
                  scopeAuthority.isCurrent {
                attemptsRemaining -= 1
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard !Task.isCancelled,
                  manager.isLoaded,
                  scopeAuthority.isCurrent,
                  generation == self.accountPreparationGeneration else { return }
            do {
                var retryIndex = 0
                while true {
                    guard !Task.isCancelled,
                          scopeAuthority.isCurrent,
                          generation == self.accountPreparationGeneration,
                          self.inFlightSkyStreamPayloadHashes[recordName] == payloadHash else {
                        return
                    }
                    let result = try await manager.restoreSafeCloudSnapshot(
                        snapshot,
                        expectedScopeAuthority: scopeAuthority
                    )
                    guard !Task.isCancelled,
                          scopeAuthority.isCurrent,
                          generation == self.accountPreparationGeneration,
                          self.inFlightSkyStreamPayloadHashes[recordName] == payloadHash else {
                        return
                    }
                    if result.isComplete {
                        settings.removeObject(forKey: pendingKey)
                        guard settings.synchronize(), settings.object(forKey: pendingKey) == nil else {
                            Logger.shared.log(
                                "SkyStream sync metadata completion could not clear its pending marker for profile \(profileID)",
                                type: "CloudSync"
                            )
                            return
                        }
                        self.lastAppliedSkyStreamPayloadHashes[recordName] = payloadHash
                        return
                    }
                    guard retryIndex < 2 else {
                        Logger.shared.log(
                            "SkyStream sync metadata restore remains partial unresolvedCount=\(result.unresolvedPackageIDs.count)",
                            type: "CloudSync"
                        )
                        return
                    }
                    let delays: [UInt64] = [2_000_000_000, 5_000_000_000]
                    let delay = delays[retryIndex]
                    retryIndex += 1
                    try await Task.sleep(nanoseconds: delay)
                }
            } catch {
                guard !Task.isCancelled else { return }
                Logger.shared.log(
                    "SkyStream sync metadata restore failed errorType=\(String(reflecting: type(of: error)))",
                    type: "CloudSync"
                )
            }
        }
#else
        if profileID == ProfileManager.defaultProfileID {
            do {
                try SkyStreamPluginManager.shared.preserveOpaqueMediaStateSnapshotData(canonicalData)
            } catch {
                Logger.shared.log("SkyStream metadata preservation failed", type: "CloudSync")
                return
            }
        }
        lastAppliedSkyStreamPayloadHashes[recordName] = payloadHash
#endif
    }

    private func pendingSkyStreamSnapshotData(
        _ snapshot: SkyStreamBackupSnapshot
    ) -> Data? {
#if os(iOS) || os(macOS) || os(tvOS)
        guard let safeSnapshot = PluginCloudConfiguration.skyStreamSnapshotForExperimentalCloudSync(
            snapshot
        ) else {
            return nil
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(safeSnapshot), data.count <= 50_000_000 else {
            return nil
        }
        return data
#else
        return try? SkyStreamMediaStateDocument.encodeMetadataOnly(snapshot)
#endif
    }


    nonisolated private static func payloadSHA256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func mediaCollectionKey(_ collection: LibraryCollection) -> String {
        collection.name.caseInsensitiveCompare("Bookmarks") == .orderedSame
            ? "bookmarks"
            : collection.id.uuidString.lowercased()
    }

    nonisolated private static func encodedPropertyList(for value: Any) -> Data? {
        guard PropertyListSerialization.propertyList(value, isValidFor: .binary) else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }

    private func propertyListValue(from data: Data) -> Any? {
        try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    }







    @discardableResult
    private func replaceLoadedStateWithAccountNeutralState(
        schedulesSourceManagerReload: Bool = true,
        outgoingProfileIDsOverride: Set<UUID>? = nil
    ) -> Bool {
        let localSelections = MangayomiMediaLocalSelectionSnapshot(store: .standard)
        defer {
            if localSelections.sourceIDs != nil { localSelections.restore() }
        }
        let wasApplyingRemoteState = isApplyingRemoteState
        isApplyingRemoteState = true
        defer { isApplyingRemoteState = wasApplyingRemoteState }

        let outgoingProfileIDs = Array(
            outgoingProfileIDsOverride
                ?? Set(ProfileManager.shared.profiles.map(\.id))
        )

        ProfileManager.shared.replaceProfilesForMediaState(
            [ProfileManager.makeDefaultProfile()],
            preservingDeviceLocalSourceConfiguration: true
        )
        for profileID in outgoingProfileIDs where profileID != ProfileManager.defaultProfileID {

            ProfileSettingsStore.shared.discardStore(
                forProfile: profileID,
                preservingKeys: ProfileSettingsStore.deviceLocalSourceConfigurationKeys
            )
            for store in ProfileScopedStoreRegistry.all {
                store.discardStore(forProfile: profileID)
            }
#if os(iOS) || os(macOS)
            LocalNotificationManager.shared.discardStore(forProfile: profileID)
#endif
        }

        let clearedSources = replaceActiveSourcesWithAccountNeutralState(
            outgoingProfileIDs: Set(outgoingProfileIDs)
        )

        LibraryManager.shared.replaceCollectionsForMediaState([])
        let progressCleared = ProgressManager.shared.replaceProgressDataForRestore(
            ProgressData(),
            expectedProfileID: ProfileManager.defaultProfileID
        )
        let ratingsCleared = UserRatingManager.shared.restoreRatingsAndNotes(
            ratings: [:],
            notes: [:],
            legacyAttachments: [:],
            forProfile: ProfileManager.defaultProfileID
        )

#if os(iOS) || os(macOS)
        let previousNotificationSubscriptions = ProfileSettingsStore
            .store(for: LocalNotificationManager.subscriptionsStorageKey)
            .string(forKey: LocalNotificationManager.subscriptionsStorageKey)
        let previousEpisodeReminders = ProfileSettingsStore
            .store(for: LocalNotificationManager.episodeRemindersStorageKey)
            .string(forKey: LocalNotificationManager.episodeRemindersStorageKey)
#endif
        for key in MediaStateSettingRegistry.allKeys {

            let defaults = ProfileSettingsStore.store(for: key)
            guard let scope = MediaStateSettingRegistry.scope(for: key),
                  scope.appliesToCurrentPlatform else {
                continue
            }
            defaults.removeObject(forKey: key)
        }
        LunaTheme.shared.reloadForActiveProfile()
#if (!os(iOS) && !os(macOS) && !os(tvOS)) || targetEnvironment(macCatalyst)

        SkyStreamPluginManager.shared.clearOpaqueMediaStateSnapshotData()
#endif
#if os(iOS) || os(macOS)
        reloadLocalNotificationSelectionsIfNeeded(
            previousSubscriptions: previousNotificationSubscriptions,
            previousEpisodeReminders: previousEpisodeReminders
        )
#endif
        if schedulesSourceManagerReload {
            Task { @MainActor in
                guard await self.reloadSourceManagersAfterAccountBoundary() else {
                    Logger.shared.log(
                        "MediaStateSync: source managers did not reload after account-neutral isolation; they reload on the next launch",
                        type: "Error"
                    )
                    return
                }
            }
        }
        archive.deferredApplyManagerPayloadHashes.removeAll()
        NotificationCenter.default.post(name: .mediaStateDidRestore, object: self)
        let isolationIsDurablyComplete = MediaStateAccountNeutralIsolationPersistencePolicy
            .isDurablyComplete(
                progressCleared: progressCleared,
                ratingsCleared: ratingsCleared,
                sourcesCleared: clearedSources
            )
        if !isolationIsDurablyComplete {
            Logger.shared.log(
                "MediaStateSync: account-neutral isolation remains pending because at least one local store could not be durably cleared",
                type: "Error"
            )
        }
        return isolationIsDurablyComplete
    }

    private func replaceActiveSourcesWithAccountNeutralState(
        outgoingProfileIDs: Set<UUID>
    ) -> Bool {
#if os(iOS) || os(macOS)
        return BackupManager.shared.replaceActiveSourcesWithAccountNeutralState(
            outgoingProfileIDs: outgoingProfileIDs
        )
#else
        _ = outgoingProfileIDs
        ServiceStoreScope.willChangeActiveProfile()
        let expectedServicesGeneration = ServiceStoreScope.generation
        let retiredLegacySkyStream = SkyStreamPluginManager
            .retireLegacyTVMediaStateSnapshotForAccountBoundary()
        let serviceStore = ServiceStore.shared
        TVServiceSettingVault.removeAllAccountsForAccountBoundary()
        StremioConfiguredURLVault.removeAllAccountsForAccountBoundary()

        let clearedServices = serviceStore.removeAllServicesForAccountBoundary()
        let clearedAddons = StremioAddonStore.shared.removeAll()
        let clearedSkyStream = serviceStore.clearSkyStreamStateDataForAccountBoundary()

        let defaults = ProfileSettingsStore.services
        for key in defaults.dictionaryRepresentation().keys
            where LunaSettingsRegistry.scope(for: key) == .services
                && !ProfileSettingsStore.deviceLocalSourceConfigurationKeys.contains(key) {
            defaults.removeObject(forKey: key)
        }

        MangayomiMediaManager.shared.reload()
        ServiceManager.shared.loadServicesFromCloud()
        StremioAddonManager.shared.loadAddons()
        SourceHealthStore.shared.reloadPersistedStateAfterRestore()
        let clearedNuvio = NuvioPluginManager.shared.reloadCommittedStateAfterSync(
            expectedScopeGeneration: expectedServicesGeneration
        )
        return clearedServices && clearedAddons && clearedSkyStream
            && retiredLegacySkyStream && clearedNuvio
#endif
    }

    private func reloadSourceManagersAfterAccountBoundary() async -> Bool {
#if os(iOS) || os(macOS)
        return await BackupManager.shared.reloadSourceManagersAfterAccountBoundary()
#else
        let expectedProfileID = ProfileManager.shared.activeProfileID
        let expectedServicesGeneration = ServiceStoreScope.generation
        let expectedRosterGeneration = ProfileManager.shared.rosterGeneration

        MangayomiMediaManager.shared.reload()
        ServiceManager.shared.loadServicesFromCloud()
        StremioAddonManager.shared.loadAddons()
        SourceHealthStore.shared.reloadPersistedStateAfterRestore()
        await SkyStreamPluginManager.shared.reloadPersistedStateAfterRestore()
        guard ServiceStoreScope.isCurrent(expectedServicesGeneration),
              NuvioPluginManager.shared.reloadCommittedStateAfterSync(
                expectedScopeGeneration: expectedServicesGeneration
              ) else { return false }

        return ProfileManager.shared.activeProfileID == expectedProfileID
            && ServiceStoreScope.isCurrent(expectedServicesGeneration)
            && ProfileManager.shared.rosterGeneration == expectedRosterGeneration
#endif
    }

#if os(iOS) || os(macOS)
    private func reloadLocalNotificationSelectionsIfNeeded(
        previousSubscriptions: String?,
        previousEpisodeReminders: String?
    ) {
        let subscriptionsChanged = previousSubscriptions != ProfileSettingsStore.active.string(
            forKey: LocalNotificationManager.subscriptionsStorageKey
        )
        let remindersChanged = previousEpisodeReminders != ProfileSettingsStore.active.string(
            forKey: LocalNotificationManager.episodeRemindersStorageKey
        )
        guard subscriptionsChanged || remindersChanged else { return }

        Task { @MainActor in
            await LocalNotificationManager.shared.reloadPersistedSelectionsAfterRestore()
        }
    }
#endif




    @discardableResult
    private func persistArchive() -> Bool {
        guard !isLocalArchiveUnavailable else { return persistPreparedArchive(nil) }
        return persistPreparedArchive(nil)
    }

    @discardableResult
    private func persistPreparedArchive(_ preparedData: Data?) -> Bool {
        guard !isLocalArchiveUnavailable else {
            Logger.shared.log(
                "MediaStateSync: refused to overwrite an existing unavailable media-state archive",
                type: "Error"
            )
            return false
        }

        isArchiveStateDurable = false
        do {
            try Self.ensureStorageDirectory()
            let data = try preparedData ?? encoder.encode(archive)
            guard data.count <= Self.maximumArchiveBytes else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try data.write(to: Self.archiveURL, options: .atomic)
            isArchiveStateDurable = true
            durableArchiveRevision = archiveRevision
            return true
        } catch {
            Logger.shared.log("Failed to persist media state cache: \(error.localizedDescription)", type: "CloudSync")

            return false
        }
    }



    private static var storageDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MediaStateSync", isDirectory: true)
    }

    private static var archiveURL: URL {
        storageDirectory.appendingPathComponent("records.json")
    }

    private static var accountBoundaryRecoveryURL: URL {
        storageDirectory.appendingPathComponent("account-boundary-recovery.json")
    }


    private static func ensureStorageDirectory() throws {
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
    }

    private static func boundedLocalData(
        at url: URL,
        maximumBytes: Int
    ) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true,
              (values.fileSize ?? 0) <= maximumBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: maximumBytes + 1),
              data.count <= maximumBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return data
    }

    private static func loadArchive() -> MediaStateLocalArchiveLoadResult {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: archiveURL.path)
        } catch let error as CocoaError
            where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            return .unavailable(
                "Existing media state could not be inspected. Pandora will retry without replacing it."
            )
        }

        do {
            let data = try boundedLocalData(
                at: archiveURL,
                maximumBytes: maximumArchiveBytes
            )
            guard let value = decodeArchive(data) else {
                return .unavailable(
                    "Existing media state is invalid or incompatible. Pandora will not overwrite it."
                )
            }
            return .loaded(value)
        } catch {
            return .unavailable(
                "Existing media state is protected or temporarily unreadable. Pandora will retry when data becomes available."
            )
        }
    }


    private static func repairedArchiveRecords(
        _ records: [String: MediaStateEnvelope]
    ) -> [String: MediaStateEnvelope] {
        var repaired = records
        for (recordName, envelope) in records {
            // Silently prune settings from removed features from the local
            // archive: they are expected in old archives, not corruption,
            // and must not be applied or re-exported.
            if MediaStateSettingRegistry.isLegacyDroppableRecord(
                recordName: recordName,
                envelope: envelope
            ) {
                repaired.removeValue(forKey: recordName)
                continue
            }
            let candidate = MediaStateEnvelopeValidator.normalizingImplausibleClocks(
                of: MediaStateArchiveMigration.repaired(envelope)
            )
            if let reason = MediaStateEnvelopeValidator.rejectionReason(
                for: candidate,
                dictionaryKey: recordName,
                isLocalArchive: true
            ) {
                repaired.removeValue(forKey: recordName)
                Logger.shared.log(
                    "MediaStateSync: dropped invalid archived record \(recordName) (\(reason))",
                    type: "Error"
                )
            } else {
                repaired[recordName] = candidate
            }
        }
        if repaired.values.lazy.filter({ $0.kind == .profile && !$0.isDeleted }).count
            > ProfileManager.maximumProfiles {

            Logger.shared.log(
                "MediaStateSync: archived roster exceeds \(ProfileManager.maximumProfiles) live profiles; loaded it and left the cap to the roster merge",
                type: "Error"
            )
        }
        return repaired
    }

    private static func decodeArchive(_ data: Data) -> MediaStateLocalArchive? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard var archive = try? decoder.decode(MediaStateLocalArchive.self, from: data) else {
            return nil
        }
        archive.records = repairedArchiveRecords(archive.records)
        return archive
    }

    private static func decodeAccountBoundaryRecoverySidecar(
        _ data: Data
    ) -> MediaStateRemoteAccountBoundaryRecoverySidecar? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        guard let sidecar = try? decoder.decode(
            MediaStateRemoteAccountBoundaryRecoverySidecar.self,
            from: data
        ), sidecar.schemaVersion == MediaStateRemoteAccountBoundaryRecoverySidecar.currentSchemaVersion else {
            return nil
        }
        var archive = sidecar.archive
        archive.records = repairedArchiveRecords(archive.records)
        return MediaStateRemoteAccountBoundaryRecoverySidecar(
            transactionID: sidecar.transactionID,
            archive: archive
        )
    }
}
