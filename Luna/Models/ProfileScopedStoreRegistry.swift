import Foundation

protocol ProfileScopedStore: AnyObject {

    func flushPendingWrites(forProfile outgoing: UUID)

    func switchProfile(to profileID: UUID)

    func discardStore(forProfile profileID: UUID)
}

extension ProfileScopedStore {

    func flushPendingWrites(forProfile outgoing: UUID) {}
}

extension ProgressManager: ProfileScopedStore {}
extension LibraryManager: ProfileScopedStore {}
extension UserRatingManager: ProfileScopedStore {}
extension UpNextResolutionCache: ProfileScopedStore {}

final class ServiceStoreScopeReclaimer: ProfileScopedStore {
    static let shared = ServiceStoreScopeReclaimer()
    private init() {}

    func switchProfile(to profileID: UUID) {

    }

    func discardStore(forProfile profileID: UUID) {
        ServiceStoreScope.discardStore(forProfile: profileID)
    }
}

extension ServiceStoreScopeReclaimer {}


enum ProfileScopedStoreRegistry {

    static var all: [ProfileScopedStore] {
        var stores: [ProfileScopedStore] = [
            ProgressManager.shared,
            LibraryManager.shared,
            UserRatingManager.shared,
            UpNextResolutionCache.shared,
            ServiceStoreScopeReclaimer.shared
        ]
        return stores
    }
}
