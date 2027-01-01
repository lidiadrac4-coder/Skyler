//
//  Bundle.swift
//  Luna
//
//  Created by Dominic on 04.11.25.
//

import Foundation

extension Bundle {
    var appVersion: String {
        infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }
    var buildNumber: String {
        infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }
    var releaseVersion: String {
        let version = infoDictionary?["LunaReleaseVersion"] as? String
        let trimmedVersion = version?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedVersion = trimmedVersion,
           !trimmedVersion.isEmpty,
           !trimmedVersion.hasPrefix("$(") {
            return trimmedVersion
        }
        return appVersion
    }
    var distributionChannel: String {
        let channel = infoDictionary?["LunaDistributionChannel"] as? String
        let trimmedChannel = channel?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedChannel = trimmedChannel, !trimmedChannel.isEmpty {
            return trimmedChannel
        }
        return "GitHub"
    }

    var lunaSourceRevision: String? {
        gitRevision(forInfoKey: "LunaSourceRevision")
    }

    var mpvKitSourceRevision: String? {
        gitRevision(forInfoKey: "LunaMPVKitSourceRevision")
    }

    var lunaSourceURL: URL {
        sourceURL(
            repository: "https://github.com/lidiadrac4-coder/Skyler",
            revision: lunaSourceRevision
        )
    }

    var mpvKitSourceURL: URL {
        sourceURL(
            repository: "https://github.com/lidiadrac4-coder/MPVKit-S",
            revision: mpvKitSourceRevision
        )
    }

    private func gitRevision(forInfoKey key: String) -> String? {
        guard let rawValue = infoDictionary?[key] as? String else { return nil }
        let revision = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard revision.count == 40,
              revision.unicodeScalars.allSatisfy({
                  CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0)
              }) else {
            return nil
        }
        return revision.lowercased()
    }

    private func sourceURL(repository: String, revision: String?) -> URL {
        guard let revision,
              let revisionURL = URL(string: "\(repository)/tree/\(revision)") else {
            return URL(string: repository)!
        }
        return revisionURL
    }

    var isTestFlight: Bool {
        #if os(iOS) || os(tvOS)
        appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
        #else
        false
        #endif
    }
    var isAppleReviewedDistribution: Bool {
        let normalized = distributionChannel
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
        return normalized == "testflight" || normalized == "appstore" || isTestFlight
    }
    var usesGitHubReleaseUpdates: Bool {
        !isAppleReviewedDistribution
    }
    var allowsExternalDonationLinks: Bool {
        let configuredChannel = infoDictionary?["LunaDistributionChannel"] as? String
        switch configuredChannel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "github", "sideload", "sideloaded":
            return true
        default:
            return !isAppleReviewedDistribution
        }
    }

    var allowsSkyStreamPlugins: Bool {
        guard let configured = infoDictionary?["LunaSkyStreamPluginsEnabled"] else {
            return true
        }
        if let value = configured as? Bool {
            return value
        }
        if let value = configured as? NSNumber {
            return value.boolValue
        }
        if let value = configured as? String {
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["false", "no", "0"].contains(normalized) { return false }
            if ["true", "yes", "1"].contains(normalized) { return true }
        }
        return true
    }

    var allowsNuvioPlugins: Bool {
        guard let configured = infoDictionary?["LunaNuvioPluginsEnabled"] else {
            return true
        }
        if let value = configured as? Bool {
            return value
        }
        if let value = configured as? NSNumber {
            return value.boolValue
        }
        if let value = configured as? String {
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["false", "no", "0"].contains(normalized) { return false }
            if ["true", "yes", "1"].contains(normalized) { return true }
        }
        return true
    }
}

enum GitHubReleaseCheckOutcome: Equatable {
    case updateAvailable(version: String)
    case upToDate(version: String)
    case failed(message: String)
    case skipped
}

enum GitHubReleaseChecker {
    private static let owner = "lidiadrac4-coder"
    private static let repo = "Skyler"

    private static let autoCheckEnabledKey = "githubReleaseAutoCheckEnabled"
    private static let lastCheckTimestampKey = "githubReleaseLastCheckTimestamp"
    private static let updateAvailableKey = "githubReleaseUpdateAvailable"
    private static let latestVersionKey = "githubReleaseLatestVersion"
    private static let latestReleaseURLKey = "githubReleaseURL"
    private static let pendingPromptKey = "githubReleaseShowAlertPending"
    private static let lastPromptedVersionKey = "githubReleaseLastPromptedVersion"
    private static let latestIsSideloadKey = "githubReleaseLatestIsSideload"

    private static let autoCheckInterval: TimeInterval = 6 * 3600
    /// After a failed check, retry sooner than the normal interval but
    /// not on every foreground (GitHub's unauthenticated API is rate
    /// limited per IP).
    private static let failureRetryInterval: TimeInterval = 3600
    private static let etagKeyPrefix = "githubReleaseETag."
    private static let checkLock = NSLock()
    nonisolated(unsafe) private static var checkInFlight = false

    static var isGitHubReleaseUpdatesAvailable: Bool {
        Bundle.main.usesGitHubReleaseUpdates
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            autoCheckEnabledKey: true,
            updateAvailableKey: false,
            latestVersionKey: "",
            latestReleaseURLKey: "",
            pendingPromptKey: false,
            lastPromptedVersionKey: ""
        ])
        refreshCachedUpdateStateForCurrentVersion()
    }

    private static var isAutoCheckEnabled: Bool {
        UserDefaults.standard.bool(forKey: autoCheckEnabledKey)
    }

    private static var lastCheckDate: Date? {
        let timestamp = UserDefaults.standard.double(forKey: lastCheckTimestampKey)
        return timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : nil
    }

    static func checkForUpdatesIfNeeded() async {
        registerDefaults()
        guard isGitHubReleaseUpdatesAvailable else {
            clearCachedUpdateState()
            return
        }
        guard isAutoCheckEnabled else { return }

        if let lastCheckDate,
           Date().timeIntervalSince(lastCheckDate) < autoCheckInterval {
            return
        }

        await checkForUpdates(force: false)
    }

    @discardableResult
    static func checkForUpdates(force: Bool) async -> GitHubReleaseCheckOutcome {
        registerDefaults()
        guard isGitHubReleaseUpdatesAvailable else {
            clearCachedUpdateState()
            return .skipped
        }

        if !force && !isAutoCheckEnabled {
            return .skipped
        }

        // Launch, foreground and manual checks can overlap; one network
        // check at a time is enough and avoids burning the API quota.
        checkLock.lock()
        if checkInFlight {
            checkLock.unlock()
            return .skipped
        }
        checkInFlight = true
        checkLock.unlock()
        defer {
            checkLock.lock()
            checkInFlight = false
            checkLock.unlock()
        }

        do {
            let release = try await fetchLatestRelease()
            // The sideload build is a stable release under a fixed tag, so its
            // version is carried in the release notes ("Version: x.y.z")
            // and compared with the marketing version stamped into the IPA.
            let latestVersion = normalizedVersionString(from: release.sideloadVersion ?? release.tagName)
            let currentVersion = normalizedVersionString(from: release.sideloadVersion == nil
                ? Bundle.main.releaseVersion
                : Bundle.main.appVersion)
            let updateAvailable = isVersion(latestVersion, newerThan: currentVersion)

            UserDefaults.standard.set(updateAvailable, forKey: updateAvailableKey)
            UserDefaults.standard.set(release.sideloadVersion ?? release.tagName, forKey: latestVersionKey)
            UserDefaults.standard.set(release.htmlUrl, forKey: latestReleaseURLKey)
            UserDefaults.standard.set(release.sideloadVersion != nil, forKey: latestIsSideloadKey)

            if updateAvailable {
                let lastPromptedVersion = UserDefaults.standard.string(forKey: lastPromptedVersionKey) ?? ""
                if lastPromptedVersion != (release.sideloadVersion ?? release.tagName) {
                    UserDefaults.standard.set(true, forKey: pendingPromptKey)
                }
            } else {
                UserDefaults.standard.set(false, forKey: pendingPromptKey)
            }

            // Only a completed check earns the full auto-check interval;
            // stamping before the fetch meant one offline launch
            // suppressed update prompts for six hours.
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckTimestampKey)
            if updateAvailable {
                Logger.shared.log("Update available: currentRelease=\(Bundle.main.releaseVersion), appVersion=\(Bundle.main.appVersion), latest=\(release.tagName)", type: "Update")
                return .updateAvailable(version: release.sideloadVersion ?? release.tagName)
            }
            Logger.shared.log("App is up to date: currentRelease=\(Bundle.main.releaseVersion), appVersion=\(Bundle.main.appVersion), latest=\(release.tagName)", type: "Update")
            return .upToDate(version: Bundle.main.appVersion)
        } catch {
            // Retry in about an hour instead of waiting the full interval.
            let retryAt = Date().addingTimeInterval(failureRetryInterval - autoCheckInterval)
            UserDefaults.standard.set(retryAt.timeIntervalSince1970, forKey: lastCheckTimestampKey)
            Logger.shared.log("GitHub release check failed: \(error.localizedDescription)", type: "Update")
            return .failed(message: userFacingCheckFailure(error))
        }
    }

    private static func userFacingCheckFailure(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed:
                return "No connection. Pandora will check again later."
            case .timedOut:
                return "The update check timed out. Pandora will check again later."
            default:
                break
            }
        }
        return "Could not check for updates right now. Pandora will check again later."
    }

    static var shouldShowPendingUpdatePrompt: Bool {
        registerDefaults()
        guard isGitHubReleaseUpdatesAvailable else {
            clearCachedUpdateState()
            return false
        }

        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: pendingPromptKey),
              defaults.bool(forKey: updateAvailableKey) else {
            return false
        }

        let latestVersion = defaults.string(forKey: latestVersionKey) ?? ""
        let currentVersion = normalizedVersionString(from: currentVersionForCachedLatest())
        return isVersion(normalizedVersionString(from: latestVersion), newerThan: currentVersion)
    }

    /// Version the cached latest must be compared against. Sideload notes
    /// carry the marketing version stamped into the IPA; a full-release tag
    /// was compared against the release version. Comparing a cached
    /// full-release version against the marketing version (or vice versa)
    /// kept prompting for a build that was already installed.
    private static func currentVersionForCachedLatest() -> String {
        UserDefaults.standard.bool(forKey: latestIsSideloadKey)
            ? Bundle.main.appVersion
            : Bundle.main.releaseVersion
    }

    private static func fetchLatestRelease() async throws -> GitHubRelease {
        // The sideload build is published as a stable release under the
        // rolling `luna-sideload-latest` tag, so query it directly rather
        // than relying on GitHub's release ordering.
        if let sideload = try? await fetchReleaseWithRetry(path: "releases/tags/luna-sideload-latest"),
           sideload.sideloadVersion != nil {
            return sideload
        }
        return try await fetchReleaseWithRetry(path: "releases/latest")
    }

    private static func fetchReleaseWithRetry(path: String) async throws -> GitHubRelease {
        do {
            return try await fetchRelease(path: path)
        } catch {
            guard isTransient(error), !Task.isCancelled else { throw error }
            try await Task.sleep(nanoseconds: 2_000_000_000)
            return try await fetchRelease(path: path)
        }
    }

    private static func isTransient(_ error: Error) -> Bool {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed:
                return true
            default:
                return false
            }
        }
        if let httpError = error as? GitHubReleaseHTTPError {
            return (500...599).contains(httpError.statusCode)
        }
        return false
    }

    private static func fetchRelease(path: String, allowConditional: Bool = true) async throws -> GitHubRelease {
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/\(path)") else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // Conditional request: a 304 does not count against GitHub's
        // unauthenticated rate limit and means "same release as last
        // time", so the cached state below stays correct.
        let etagKey = etagKeyPrefix + path
        if allowConditional, let etag = UserDefaults.standard.string(forKey: etagKey), !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        let (data, response) = try await URLSession.custom.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        if httpResponse.statusCode == 304 {
            if let cached = cachedRelease() {
                return cached
            }
            // ETag survived but the cached version did not (e.g. state
            // cleared after an update): a bare 304 must not fail the
            // check or look like a version problem. Refetch plainly.
            UserDefaults.standard.removeObject(forKey: etagKey)
            return try await fetchRelease(path: path, allowConditional: false)
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw GitHubReleaseHTTPError(statusCode: httpResponse.statusCode)
        }
        if let etag = httpResponse.value(forHTTPHeaderField: "ETag") {
            UserDefaults.standard.set(etag, forKey: etagKey)
        }
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    /// Rebuilds the last known release from cached state for a 304.
    private static func cachedRelease() -> GitHubRelease? {
        let defaults = UserDefaults.standard
        let version = defaults.string(forKey: latestVersionKey) ?? ""
        guard !version.isEmpty else { return nil }
        let isSideloadVersion = defaults.bool(forKey: latestIsSideloadKey)
        return GitHubRelease(
            tagName: isSideloadVersion ? "luna-sideload-latest" : version,
            htmlUrl: defaults.string(forKey: latestReleaseURLKey) ?? "",
            body: isSideloadVersion ? "Version: \(version)" : nil
        )
    }

    private static func normalizedVersionString(from rawValue: String) -> String {
        rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "v", with: "", options: [.caseInsensitive, .anchored])
    }

    private static func versionComponents(from version: String) -> [Int] {
        var components: [Int] = []
        var currentNumber = ""

        for character in version {
            if character.isNumber {
                currentNumber.append(character)
            } else if !currentNumber.isEmpty {
                components.append(Int(currentNumber) ?? 0)
                currentNumber.removeAll(keepingCapacity: true)
            }
        }

        if !currentNumber.isEmpty {
            components.append(Int(currentNumber) ?? 0)
        }

        return components
    }

    private static func isVersion(_ left: String, newerThan right: String) -> Bool {
        let leftComponents = versionComponents(from: left)
        let rightComponents = versionComponents(from: right)

        guard !leftComponents.isEmpty else { return false }

        let maxCount = max(leftComponents.count, rightComponents.count)
        for index in 0..<maxCount {
            let l = index < leftComponents.count ? leftComponents[index] : 0
            let r = index < rightComponents.count ? rightComponents[index] : 0

            if l > r { return true }
            if l < r { return false }
        }

        return false
    }

    private static func refreshCachedUpdateStateForCurrentVersion() {
        guard isGitHubReleaseUpdatesAvailable else {
            clearCachedUpdateState()
            return
        }

        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: updateAvailableKey) || defaults.bool(forKey: pendingPromptKey) else {
            return
        }

        let latestVersion = normalizedVersionString(from: defaults.string(forKey: latestVersionKey) ?? "")
        let currentVersion = normalizedVersionString(from: currentVersionForCachedLatest())
        guard !latestVersion.isEmpty else {
            defaults.set(false, forKey: updateAvailableKey)
            defaults.set(false, forKey: pendingPromptKey)
            return
        }

        guard !isVersion(latestVersion, newerThan: currentVersion) else {
            return
        }

        defaults.set(false, forKey: updateAvailableKey)
        defaults.set(false, forKey: pendingPromptKey)
    }

    private static func clearCachedUpdateState() {
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: updateAvailableKey)
        defaults.set(false, forKey: pendingPromptKey)
        defaults.set("", forKey: latestVersionKey)
        defaults.set("", forKey: latestReleaseURLKey)
        defaults.set(false, forKey: latestIsSideloadKey)
    }

    static func consumePendingUpdatePrompt() {
        let latestVersion = UserDefaults.standard.string(forKey: latestVersionKey) ?? ""
        UserDefaults.standard.set(false, forKey: pendingPromptKey)

        if !latestVersion.isEmpty {
            UserDefaults.standard.set(latestVersion, forKey: lastPromptedVersionKey)
        }
    }
}

private struct GitHubRelease: Decodable {
    let tagName: String
    let htmlUrl: String
    let body: String?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlUrl = "html_url"
        case body
    }

    /// Version stamped into the sideload IPA, published in the
    /// `luna-sideload-latest` release notes as `Version: x.y.z`.
    var sideloadVersion: String? {
        guard tagName == "luna-sideload-latest", let body else { return nil }
        for line in body.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Version:") {
                let version = trimmed.dropFirst("Version:".count)
                    .trimmingCharacters(in: .whitespaces)
                // Only a dotted numeric version is trustworthy; a
                // malformed notes line must not suppress or fake prompts.
                if version.range(of: #"^\d+(\.\d+){1,3}$"#, options: .regularExpression) != nil {
                    return version
                }
            }
        }
        return nil
    }
}

private struct GitHubReleaseHTTPError: Error {
    let statusCode: Int
}
