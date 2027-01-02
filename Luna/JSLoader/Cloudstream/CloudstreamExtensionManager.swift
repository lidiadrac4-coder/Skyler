import Combine
import Foundation
import SwiftUI

// CloudStream repositories are metadata catalogues. Their .cs3 payloads are
// Android/Kotlin plugins and must be executed by a compatible remote runner.
struct CloudstreamRepositoryManifest: Decodable {
    let name: String
    let description: String?
    let pluginLists: [String]

    enum CodingKeys: String, CodingKey { case name, description, pluginLists }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "CloudStream Repository"
        description = try c.decodeIfPresent(String.self, forKey: .description)
        pluginLists = try c.decode([String].self, forKey: .pluginLists)
    }
}

struct CloudstreamExtensionDescriptor: Decodable, Identifiable, Hashable {
    let name: String
    let internalName: String
    let version: String
    let status: Int?
    let fileHash: String?
    let authors: [String]?
    let description: String?
    let language: String?
    let iconUrl: String?
    let url: String
    let tvTypes: [String]?

    var id: String { internalName }

    enum CodingKeys: String, CodingKey {
        case name, internalName, version, status, fileHash, authors, description, language, iconUrl, url, tvTypes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        internalName = try c.decode(String.self, forKey: .internalName)
        if let textVersion = try? c.decode(String.self, forKey: .version) {
            version = textVersion
        } else if let numericVersion = try? c.decode(Int.self, forKey: .version) {
            version = String(numericVersion)
        } else {
            version = "Unknown"
        }
        status = try c.decodeIfPresent(Int.self, forKey: .status)
        fileHash = try c.decodeIfPresent(String.self, forKey: .fileHash)
        authors = try c.decodeIfPresent([String].self, forKey: .authors)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        iconUrl = try c.decodeIfPresent(String.self, forKey: .iconUrl)
        url = try c.decode(String.self, forKey: .url)
        tvTypes = try c.decodeIfPresent([String].self, forKey: .tvTypes)
    }
}

struct CloudstreamInstalledRepository: Codable, Identifiable, Hashable {
    let id: String
    let url: String
    var name: String
    var description: String?
    var extensionCount: Int
    var lastRefreshed: Date?
}

@MainActor
final class CloudstreamExtensionManager: ObservableObject {
    static let shared = CloudstreamExtensionManager()

    @Published private(set) var repositories: [CloudstreamInstalledRepository] = []
    @Published private(set) var extensions: [String: [CloudstreamExtensionDescriptor]] = [:]
    @Published private(set) var isLoading = false
    @Published var bridgeURL: String {
        didSet { UserDefaults.standard.set(bridgeURL, forKey: Self.bridgeURLKey) }
    }
    @Published var errorMessage: String?

    private static let repositoriesKey = "cloudstream.repositories.v1"
    private static let bridgeURLKey = "cloudstream.bridgeURL.v1"
    private let maximumDocumentBytes = 2 * 1024 * 1024
    private let session: URLSession

    private init() {
        bridgeURL = UserDefaults.standard.string(forKey: Self.bridgeURLKey) ?? ""
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        session = URLSession(configuration: config)
        if let data = UserDefaults.standard.data(forKey: Self.repositoriesKey),
           let saved = try? JSONDecoder().decode([CloudstreamInstalledRepository].self, from: data) {
            repositories = saved
        }
        Task { await refreshAll() }
    }

    func addRepository(_ rawValue: String) async {
        do {
            let url = try Self.validatedHTTPSURL(rawValue)
            guard !repositories.contains(where: { $0.url == url.absoluteString }) else {
                throw CloudstreamError.duplicateRepository
            }
            let manifest: CloudstreamRepositoryManifest = try await decodeJSON(
                from: url,
                as: CloudstreamRepositoryManifest.self
            )
            guard !manifest.pluginLists.isEmpty, manifest.pluginLists.count <= 100 else {
                throw CloudstreamError.invalidManifest
            }
            let repository = CloudstreamInstalledRepository(
                id: UUID().uuidString,
                url: url.absoluteString,
                name: String(manifest.name.prefix(120)),
                description: manifest.description.map { String($0.prefix(500)) },
                extensionCount: 0,
                lastRefreshed: nil
            )
            repositories.append(repository)
            persist()
            await refresh(repositoryID: repository.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func refreshAll() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        for repository in repositories {
            await refresh(repositoryID: repository.id)
        }
    }

    func refresh(repositoryID: String) async {
        guard let index = repositories.firstIndex(where: { $0.id == repositoryID }) else { return }
        do {
            let sourceURL = try Self.validatedHTTPSURL(repositories[index].url)
            let manifest: CloudstreamRepositoryManifest = try await decodeJSON(
                from: sourceURL,
                as: CloudstreamRepositoryManifest.self
            )
            var found: [CloudstreamExtensionDescriptor] = []
            for listURL in manifest.pluginLists.prefix(100) {
                let resolved = URL(string: listURL, relativeTo: sourceURL)?.absoluteURL
                guard let resolved, resolved.scheme?.lowercased() == "https" else {
                    throw CloudstreamError.invalidManifest
                }
                let listData = try await boundedData(from: resolved)
                let rows = try JSONDecoder().decode([CloudstreamExtensionDescriptor].self, from: listData)
                found.append(contentsOf: rows.prefix(500))
                if found.count >= 1000 { break }
            }
            extensions[repositoryID] = Array(Dictionary(
                found.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            ).values).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            repositories[index].name = manifest.name
            repositories[index].description = manifest.description
            repositories[index].extensionCount = extensions[repositoryID]?.count ?? 0
            repositories[index].lastRefreshed = Date()
            persist()
        } catch {
            errorMessage = "\(repositories[index].name): \(error.localizedDescription)"
        }
    }

    func remove(repositoryID: String) {
        repositories.removeAll { $0.id == repositoryID }
        extensions.removeValue(forKey: repositoryID)
        persist()
    }

    func checkBridge() async -> String {
        do {
            let base = try Self.validatedHTTPSURL(bridgeURL)
            let candidates = [
                base.appendingPathComponent("api/cloudstream/health"),
                base.appendingPathComponent("v1/health")
            ]
            for healthURL in candidates {
                guard let (data, response) = try? await session.data(from: healthURL),
                      let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode) else { continue }
                let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                if object?["cloudstream"] as? Bool == true {
                    return "CloudStream bridge connected"
                }
            }
            throw CloudstreamError.incompatibleBridge
        } catch {
            return error.localizedDescription
        }
    }

    private func decodeJSON<T: Decodable>(from url: URL, as type: T.Type) async throws -> T {
        try JSONDecoder().decode(type, from: boundedData(from: url))
    }

    private func boundedData(from url: URL) async throws -> Data {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil else {
            throw CloudstreamError.invalidURL
        }
        var request = URLRequest(url: url)
        request.setValue("Skyler/CloudStream", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CloudstreamError.downloadFailed
        }
        guard data.count <= maximumDocumentBytes else { throw CloudstreamError.documentTooLarge }
        return data
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(repositories) {
            UserDefaults.standard.set(data, forKey: Self.repositoriesKey)
        }
    }

    private static func validatedHTTPSURL(_ raw: String) throws -> URL {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value),
              url.scheme?.lowercased() == "https",
              url.host != nil,
              url.user == nil,
              url.password == nil else {
            throw CloudstreamError.invalidURL
        }
        return url
    }
}

private enum CloudstreamError: LocalizedError {
    case invalidURL, downloadFailed, documentTooLarge, invalidManifest
    case duplicateRepository, bridgeUnavailable, incompatibleBridge

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Repository and bridge URLs must be valid HTTPS URLs."
        case .downloadFailed: return "CloudStream repository could not be downloaded."
        case .documentTooLarge: return "CloudStream repository document exceeds the 2 MB safety limit."
        case .invalidManifest: return "This URL is not a supported CloudStream repository manifest."
        case .duplicateRepository: return "This CloudStream repository is already installed."
        case .bridgeUnavailable: return "CloudStream bridge is unavailable."
        case .incompatibleBridge: return "The configured server is reachable but does not expose the Skyler CloudStream bridge API."
        }
    }
}

struct CloudstreamExtensionManagerView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var manager = CloudstreamExtensionManager.shared
    @State private var repositoryURL = ""
    @State private var bridgeStatus: String?

    var body: some View {
        NavigationStack {
            List {
                Section("CloudStream compatibility") {
                    Text("CloudStream extensions are Kotlin/Android plugins. Skyler uses a remote CloudStream runner for execution; iOS does not load .cs3 APKs as JavaScript.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    TextField("CloudStream bridge HTTPS URL", text: $manager.bridgeURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Check bridge connection") {
                        Task { bridgeStatus = await manager.checkBridge() }
                    }
                    if let bridgeStatus { Text(bridgeStatus).font(.caption).foregroundStyle(.secondary) }
                }
                Section("Add repository") {
                    TextField("CloudStream repository URL", text: $repositoryURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Add CloudStream repository") {
                        let value = repositoryURL
                        repositoryURL = ""
                        Task { await manager.addRepository(value) }
                    }
                    .disabled(repositoryURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Refresh all repositories") {
                        Task { await manager.refreshAll() }
                    }
                }
                ForEach(manager.repositories) { repository in
                    Section {
                        if let rows = manager.extensions[repository.id] {
                            ForEach(rows) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(item.name).font(.headline)
                                        Spacer()
                                        Text("v\(item.version)").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text(item.description ?? item.internalName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(3)
                                    if let status = item.status, status != 1 {
                                        Text(status == 0 ? "Disabled by repository" : "Repository status: \(status)")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                    HStack {
                                        if let language = item.language { Text(language) }
                                        if let types = item.tvTypes, !types.isEmpty { Text(types.joined(separator: " · ")) }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 3)
                            }
                        } else {
                            Text("No extensions loaded yet.")
                                .foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("Refresh") { Task { await manager.refresh(repositoryID: repository.id) } }
                            Spacer()
                            Button("Remove", role: .destructive) { manager.remove(repositoryID: repository.id) }
                        }
                    } header: {
                        Text("\(repository.name) · \(repository.extensionCount)")
                    } footer: {
                        Text(repository.url)
                    }
                }
                if let error = manager.errorMessage {
                    Section("Repository error") { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("CloudStream Extensions")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
