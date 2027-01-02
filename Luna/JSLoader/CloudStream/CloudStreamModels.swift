import Foundation

// CloudStream plugin support.
//
// A CloudStream plugin (.cs3) is a zip containing classes.dex: compiled
// Kotlin/Android bytecode implementing MainAPI / SubtitleAPI. iOS has no
// ART/Dalvik runtime and App Store rules forbid executing downloaded
// native/bytecode payloads, so a .cs3 can never run inside Pandora.
// Pandora therefore supports the two parts that genuinely work on iOS:
//
//  1. Repository import and plugin management using the real CloudStream
//     repository format (repo.json -> pluginLists -> plugins.json), so the
//     user can browse, enable and disable real CloudStream plugins.
//  2. Stream and subtitle retrieval through a user-run CloudStream bridge
//     (see BRIDGE.md next to this file): a small server the user controls
//     that runs the actual .cs3 plugins (e.g. on Android/desktop) and
//     answers Pandora's JSON requests. Streams and subtitles returned by
//     the bridge play in Pandora exactly like SkyStream/Nuvio results.
//
// Without a configured bridge, enabled plugins are listed honestly as
// "Bridge Required" and no streams are claimed.

struct CloudStreamRepositoryRecord: Codable, Identifiable, Hashable {
    /// Normalised repository URL string; also the identity.
    let id: String
    var name: String
    var urlString: String
    var addedAt: Date
}

struct CloudStreamPluginRecord: Codable, Identifiable, Hashable {
    /// "<repositoryURL>|<internalName>"
    let id: String
    var internalName: String
    var name: String
    var version: Int
    /// .cs3 download URL from plugins.json. Pandora never downloads or
    /// executes it; it is passed to the bridge so the bridge can load the
    /// exact plugin the user enabled.
    var pluginURLString: String
    var language: String?
    var status: Int?
    var tvTypes: [String]
    var repositoryURLString: String
    var isEnabled: Bool

    var displayName: String { name.isEmpty ? internalName : name }

    /// CloudStream status codes: 0 Down, 1 OK, 2 Slow, 3 Beta only.
    var statusLabel: String? {
        switch status {
        case 0: return "Down"
        case 2: return "Slow"
        case 3: return "Beta"
        default: return nil
        }
    }
}

struct CloudStreamPersistedState: Codable {
    var repositories: [CloudStreamRepositoryRecord] = []
    var plugins: [CloudStreamPluginRecord] = []
    var bridgeURLString: String = ""
}

// MARK: - Repository wire formats (real CloudStream formats)

/// repo.json
struct CloudStreamRepoManifest: Decodable {
    var name: String?
    var pluginLists: [String]?
}

/// One entry of plugins.json.
struct CloudStreamPluginManifestEntry: Decodable {
    var name: String?
    var internalName: String?
    var version: Int?
    var url: String?
    var status: Int?
    var language: String?
    var tvTypes: [String]?

    enum CodingKeys: String, CodingKey {
        case name, internalName, version, url, status, language, tvTypes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        internalName = try container.decodeIfPresent(String.self, forKey: .internalName)
        // Some repositories publish version/status as strings.
        if let intValue = try? container.decodeIfPresent(Int.self, forKey: .version) {
            version = intValue
        } else if let stringValue = try? container.decodeIfPresent(String.self, forKey: .version) {
            version = Int(stringValue)
        } else {
            version = nil
        }
        url = try container.decodeIfPresent(String.self, forKey: .url)
        if let intValue = try? container.decodeIfPresent(Int.self, forKey: .status) {
            status = intValue
        } else if let stringValue = try? container.decodeIfPresent(String.self, forKey: .status) {
            status = Int(stringValue)
        } else {
            status = nil
        }
        language = try container.decodeIfPresent(String.self, forKey: .language)
        tvTypes = try container.decodeIfPresent([String].self, forKey: .tvTypes)
    }
}

// MARK: - Bridge protocol (see BRIDGE.md)

struct CloudStreamBridgeRequest: Encodable {
    var plugin: String
    var pluginUrl: String
    var title: String
    var year: Int?
    var tmdbId: Int?
    var imdbId: String?
    var mediaType: String
    var season: Int?
    var episode: Int?
}

struct CloudStreamBridgeSubtitle: Decodable, Hashable {
    var name: String?
    var url: String
    var headers: [String: String]?
}

struct CloudStreamBridgeStream: Decodable {
    var name: String?
    var url: String
    var quality: String?
    var headers: [String: String]?
    var subtitles: [CloudStreamBridgeSubtitle]?
}

struct CloudStreamBridgeStreamsResponse: Decodable {
    var streams: [CloudStreamBridgeStream]?
}

struct CloudStreamBridgeSubtitlesResponse: Decodable {
    var subtitles: [CloudStreamBridgeSubtitle]?
}

struct CloudStreamBridgeHealthResponse: Decodable {
    var ok: Bool?
    var name: String?
    var plugins: [String]?
}

enum CloudStreamError: LocalizedError {
    case invalidRepositoryURL
    case repositoryFetchFailed(String)
    case noPluginsFound
    case bridgeNotConfigured
    case bridgeUnreachable(String)

    var errorDescription: String? {
        switch self {
        case .invalidRepositoryURL:
            return "That repository URL could not be read."
        case .repositoryFetchFailed(let detail):
            return "The repository could not be loaded. \(detail)"
        case .noPluginsFound:
            return "No CloudStream plugins were found at that URL."
        case .bridgeNotConfigured:
            return "No CloudStream bridge is configured."
        case .bridgeUnreachable(let detail):
            return "The CloudStream bridge could not be reached. \(detail)"
        }
    }
}
