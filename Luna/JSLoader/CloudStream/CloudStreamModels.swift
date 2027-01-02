import Foundation

// CloudStream plugin support, integrated (user 2027-01-02:
// "remove the option to configure cloudstream bridge and
// integrate it yourself"). No bridge, no user setup.
//
// A CloudStream plugin (.cs3) is a zip containing classes.dex:
// compiled Kotlin/Android bytecode. iOS has no ART/Dalvik
// runtime, so a .cs3 can never run inside Pandora. Instead
// CloudStreamEngine is a native Swift port of the CloudStream
// provider/extractor structure keyed by plugin internalName.
// Repository import + enable/disable use the real CloudStream
// formats; supported plugins yield real streams/subtitles
// with zero configuration, unsupported plugins are labelled
// "Not Supported Yet" and yield nothing. See BRIDGE.md.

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
    /// .cs3 download URL from plugins.json. Pandora never
    /// downloads or executes it; kept for identity/update
    /// detection of the imported plugin record.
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
    // Older installs persisted a bridgeURLString here; the
    // synthesized decoder ignores unknown keys, so repositories
    // and plugins survive and the bridge URL is dropped.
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

// MARK: - Integrated engine results

struct CloudStreamSubtitle: Hashable {
    var name: String?
    var url: String
    var headers: [String: String]?
}

struct CloudStreamStream {
    var name: String?
    var url: String
    var quality: String?
    var headers: [String: String]?
    var subtitles: [CloudStreamSubtitle]?
}

enum CloudStreamError: LocalizedError {
    case invalidRepositoryURL
    case repositoryFetchFailed(String)
    case noPluginsFound

    var errorDescription: String? {
        switch self {
        case .invalidRepositoryURL:
            return "That repository URL could not be read."
        case .repositoryFetchFailed(let detail):
            return "The repository could not be loaded. \(detail)"
        case .noPluginsFound:
            return "No CloudStream plugins were found at that URL."
        }
    }
}
