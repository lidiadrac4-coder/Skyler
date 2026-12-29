import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct SideloadingPairingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        enum Stage: Codable, Hashable, Sendable {
            case waiting
            case code(String)
            case refused
            case paired
        }

        var stage: Stage
        var title: String
        var detail: String
    }
}
