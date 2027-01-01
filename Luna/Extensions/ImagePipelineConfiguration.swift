import Foundation
#if canImport(Kingfisher)
import Kingfisher
enum KingfisherImageCacheConfigurator {
    private static var didConfigure = false
    private static let memoryCostLimit = 96 * 1024 * 1024
    private static let memoryCountLimit = 192

    static func configureIfNeeded() {
        guard !didConfigure else { return }
        didConfigure = true

#if os(macOS)
        if let directory = FileManager.default.lunaCachesDirectories.first {
            do {
                KingfisherManager.shared.cache = try ImageCache(name: "EclipseImages", cacheDirectoryURL: directory)
            } catch {
                KingfisherManager.shared.defaultOptions.append(.cacheMemoryOnly)
            }
            let shared = URLCache.shared
            URLCache.shared = URLCache(memoryCapacity: shared.memoryCapacity, diskCapacity: shared.diskCapacity,
                directory: directory.appendingPathComponent("Network", isDirectory: true))
        }
        let cache = KingfisherManager.shared.cache
#else
        let cache = ImageCache.default
#endif
        // Decode off the main thread for every Kingfisher load
        // (poster grids included), not just prefetches, so image
        // arrivals during a scroll never block a frame.
        if !KingfisherManager.shared.defaultOptions.contains(where: {
            if case .backgroundDecode = $0 { return true }
            return false
        }) {
            KingfisherManager.shared.defaultOptions.append(.backgroundDecode)
        }
        var memoryConfig = cache.memoryStorage.config
        memoryConfig.totalCostLimit = memoryCostLimit
        memoryConfig.countLimit = memoryCountLimit
        cache.memoryStorage.config = memoryConfig
    }

    /// Warm the cache for artwork about to scroll into view (episode
    /// stills, detail stills) so rows render instantly.
    static func prefetch(urlStrings: [String]) {
        let urls = urlStrings.compactMap { URL(string: $0) }
        guard !urls.isEmpty else { return }
        configureIfNeeded()
        ImagePrefetcher(urls: urls, options: [.backgroundDecode]).start()
    }
}
#endif
