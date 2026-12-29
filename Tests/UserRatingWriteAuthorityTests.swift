import Foundation
import XCTest
@testable import Luna

#if os(iOS)
final class UserRatingWriteAuthorityTests: XCTestCase {
    func testUserRatingWriteAuthorityRejectsSameProfileRestoreAndABACompletion() throws {
        let profileA = UUID()
        let profileB = UUID()
        let destinationA = URL(fileURLWithPath: "/tmp/UserRatings-A.json")
        let captured = UserRatingManager.StoreWriteAuthority(
            profileID: profileA,
            generation: 41,
            destination: destinationA,
            sequence: 7
        )

        XCTAssertFalse(UserRatingManager.storeWriteAuthorityIsCurrent(
            captured,
            currentProfileID: profileA,
            currentGeneration: UserRatingManager.generationAfterAuthoritativeChange(41),
            currentDestination: destinationA,
            currentSequence: 8
        ), "A same-profile authoritative restore must revoke the older write")
        XCTAssertFalse(UserRatingManager.storeWriteAuthorityIsCurrent(
            captured,
            currentProfileID: profileB,
            currentGeneration: 42,
            currentDestination: URL(fileURLWithPath: "/tmp/UserRatings-B.json"),
            currentSequence: 8
        ))
        XCTAssertFalse(UserRatingManager.storeWriteAuthorityIsCurrent(
            captured,
            currentProfileID: profileA,
            currentGeneration: 43,
            currentDestination: destinationA,
            currentSequence: 9
        ), "Returning A after A→B→A must not revive work captured from the first A activation")
        XCTAssertEqual(UserRatingManager.generationAfterAuthoritativeChange(.max), 0)

        let active = ProfileManager.shared.activeProfileID
        XCTAssertTrue(UserRatingManager.notificationBelongsToActiveProfile(Notification(
            name: .userRatingDataDidChange,
            userInfo: [UserRatingManager.notificationProfileIDKey: active]
        )))
        XCTAssertFalse(UserRatingManager.notificationBelongsToActiveProfile(Notification(
            name: .userRatingDataDidChange,
            userInfo: [UserRatingManager.notificationProfileIDKey: UUID()]
        )), "A completed A write must not schedule B's sync after an A→B switch")
    }

    func testAccountIsolationPreservationFailureLeavesOldBytesAndAuthorityPending() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let oldProgress = Data("old-progress-bytes".utf8)
        let progressURL = directory.appendingPathComponent("ProgressData.json")
        try oldProgress.write(to: progressURL)
        XCTAssertThrowsError(try ProgressManager.persistAuthoritativeRestoreData(
            Data("new-progress-bytes".utf8),
            to: progressURL
        ) {
            throw CocoaError(.fileWriteNoPermission)
        })
        XCTAssertEqual(try Data(contentsOf: progressURL), oldProgress)

        let rawProgress = Data(repeating: 0x7a, count: 64 * 1_024)
        let unreadableProgressURL = directory.appendingPathComponent("ProgressData-unreadable.json")
        let quarantinedProgressURL = directory.appendingPathComponent("ProgressData-quarantined.json")
        try rawProgress.write(to: unreadableProgressURL)
        XCTAssertThrowsError(try BoundedLocalStoreReader.read(
            from: unreadableProgressURL,
            maximumBytes: 32
        ))
        XCTAssertThrowsError(try ProgressManager.persistAuthoritativeRestoreData(
            Data("replacement".utf8),
            to: unreadableProgressURL,
            write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        ) {
            try FileManager.default.moveItem(
                at: unreadableProgressURL,
                to: quarantinedProgressURL
            )
        })
        XCTAssertFalse(FileManager.default.fileExists(atPath: unreadableProgressURL.path))
        XCTAssertEqual(
            try BoundedLocalStoreReader.read(
                from: quarantinedProgressURL,
                maximumBytes: rawProgress.count
            ),
            rawProgress,
            "A failed replacement must leave the exact unreadable source quarantined without copying it back into authority"
        )

        let oldRatings = Data("old-rating-bytes".utf8)
        let ratingsURL = directory.appendingPathComponent("UserRatings.json")
        try oldRatings.write(to: ratingsURL)
        XCTAssertThrowsError(try UserRatingManager.persistAuthoritativeStoreData(
            Data("new-rating-bytes".utf8),
            to: ratingsURL,
            storeRequiresQuarantine: true,
            quarantine: { _ in false }
        ))
        XCTAssertEqual(try Data(contentsOf: ratingsURL), oldRatings)

        XCTAssertFalse(MediaStateAccountNeutralIsolationPersistencePolicy.isDurablyComplete(
            progressCleared: false,
            ratingsCleared: true,
            sourcesCleared: true
        ))
        XCTAssertFalse(MediaStateAccountNeutralIsolationPersistencePolicy.isDurablyComplete(
            progressCleared: true,
            ratingsCleared: false,
            sourcesCleared: true
        ))
        XCTAssertTrue(MediaStateAccountNeutralIsolationPersistencePolicy.isDurablyComplete(
            progressCleared: true,
            ratingsCleared: true,
            sourcesCleared: true
        ))
    }

    func testLocalJSONStoreCapsStayFiniteAndNonzero() {
        XCTAssertGreaterThan(ProgressPersistencePolicy.maximumPersistedStoreBytes, 0)
        XCTAssertGreaterThan(UserRatingManager.maximumPersistedStoreBytes, 0)
        XCTAssertGreaterThan(UpNextResolutionCache.maximumPersistedStoreBytes, 0)
        XCTAssertTrue(BackupData.sanitizedUserRatings([String(Int.max): 8]).isEmpty)
        XCTAssertTrue(BackupData.sanitizedUserRatingNotes([String(Int.min): "hostile"]).isEmpty)
    }
}
#endif
