import Foundation

// Integrated CloudStream engine (user 2027-01-02: "remove the
// option to configure cloudstream bridge and integrate it
// yourself"). No bridge, no user setup of any kind.
//
// A .cs3 plugin is Android DEX bytecode and can never execute
// inside iOS Pandora, so this engine is a native Swift port of
// the CloudStream provider/extractor structure, keyed by plugin
// internalName: enabling a supported plugin is the only step,
// exactly like CloudStream itself. Extraction runs from the
// phone, so IP-bound stream tokens stay valid.
//
// Supported in v1 (everything else is labelled
// "Not Supported Yet" in Services and yields no streams):
//  - Aggregator plugins (StreamPlay / Ultima / SuperStream /
//    VidSrc / MultiMovies): VidSrc-family TMDB-ID embed chain.
//  - AllAnime / AllManga: AllAnime GraphQL API (English
//    sub/dub), wixmp direct links + extractor hosts.
//  - Cuevana / Cuevana3: Spanish site search + embed list.
//  - Subtitle plugins: OpenSubtitles v3 by TMDB/IMDb ID
//    (Spanish + English first), merged into every stream.
// Shared extractor library: StreamWish/HGCloud and
// VidHide/FileMoon families (packed-JS unpack), DoodStream,
// MixDrop, StreamTape, Voe, VidStack, Mp4Upload, OkRu,
// SibNet, PixelDrain. MegaCloud/Rabbitstream/Vidplay
// (encrypted sources, rotating keys) and AnimePahe/Kwik
// (DDoS-Guard) are not ported.

enum CloudStreamEngine {

    // Pure URL validation stays nonisolated because provider parsing runs
    // outside the main actor and must not depend on UI-owned manager state.
    private static func isPlayableHTTPURL(_ value: String) -> Bool {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        return url.host?.isEmpty == false
    }

    // MARK: - Support registry

    private static let aggregatorNames: Set<String> = [
        "streamplay", "ultima", "superstream", "vidsrc",
        "vidsrcto", "multimovies"
    ]
    private static let allAnimeNames: Set<String> = ["allanime", "allmanga"]
    private static let cuevanaNames: Set<String> = [
        "cuevana", "cuevana3", "cuevana3pro", "cuevana3io"
    ]

    static func normalizedName(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func isSubtitlePlugin(_ plugin: CloudStreamPluginRecord) -> Bool {
        if plugin.tvTypes.contains(where: { $0.lowercased() == "subtitle" }) {
            return true
        }
        let name = normalizedName(plugin.internalName)
        return name.contains("opensubtitles") || name.contains("subtitle")
    }

    static func isSupported(_ plugin: CloudStreamPluginRecord) -> Bool {
        if isSubtitlePlugin(plugin) { return true }
        let name = normalizedName(plugin.internalName)
        return aggregatorNames.contains(name)
            || allAnimeNames.contains(name)
            || cuevanaNames.contains(name)
    }

    // MARK: - Streams

    static func fetchStreams(
        plugin: CloudStreamPluginRecord,
        title: String,
        year: Int?,
        tmdbId: Int?,
        imdbId: String?,
        isMovie: Bool,
        season: Int?,
        episode: Int?
    ) async -> [CloudStreamStream] {
        let name = normalizedName(plugin.internalName)
        var streams: [CloudStreamStream] = []
        if aggregatorNames.contains(name) {
            streams = await vidSrcStreams(
                tmdbId: tmdbId, isMovie: isMovie,
                season: season, episode: episode
            )
        } else if allAnimeNames.contains(name) {
            streams = await allAnimeStreams(
                title: title, year: year, isMovie: isMovie, episode: episode
            )
        } else if cuevanaNames.contains(name) {
            streams = await cuevanaStreams(
                title: title, year: year, isMovie: isMovie,
                season: season, episode: episode
            )
        }
        var seen = Set<String>()
        streams = streams.filter {
            isPlayableHTTPURL($0.url) && seen.insert($0.url).inserted
        }
        Logger.shared.log(
            "CloudStream integrated plugin=\(plugin.internalName) streams=\(streams.count)",
            type: "Plugin"
        )
        return streams
    }

    // MARK: - Subtitles

    /// OpenSubtitles v3 (already integrated for Stremio) by
    /// TMDB/IMDb ID. Spanish first, then English, matching the
    /// catalogue languages; other languages follow.
    static func fetchSubtitles(
        tmdbId: Int?,
        imdbId: String?,
        isMovie: Bool,
        season: Int?,
        episode: Int?
    ) async -> [CloudStreamSubtitle] {
        guard tmdbId != nil || imdbId != nil else { return [] }
        let results = (try? await StremioClient.shared.fetchOpenSubtitlesV3(
            tmdbId: tmdbId ?? 0,
            imdbId: imdbId,
            type: isMovie ? "movie" : "series",
            season: isMovie ? nil : season,
            episode: isMovie ? nil : episode
        )) ?? []
        let subtitles = results.compactMap { subtitle -> CloudStreamSubtitle? in
            guard let url = subtitle.url,
                  isPlayableHTTPURL(url) else { return nil }
            let language = (subtitle.lang ?? "").lowercased()
            let label: String
            switch language {
            case "spa", "es", "spanish": label = "Spanish"
            case "eng", "en", "english": label = "English"
            default:
                label = subtitle.name ?? subtitle.title
                    ?? (language.isEmpty ? "Subtitle" : language.uppercased())
            }
            return CloudStreamSubtitle(name: label, url: url, headers: nil)
        }
        func rank(_ subtitle: CloudStreamSubtitle) -> Int {
            switch subtitle.name {
            case "Spanish": return 0
            case "English": return 1
            default: return 2
            }
        }
        var seen = Set<String>()
        return subtitles
            .sorted { rank($0) < rank($1) }
            .filter { seen.insert($0.url).inserted }
            .prefix(40)
            .map { $0 }
    }

    // MARK: - HTTP helpers

    static func fetchString(
        _ urlString: String,
        referer: String? = nil,
        timeout: TimeInterval = 20
    ) async -> String? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue(URLSession.randomUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(
            "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8",
            forHTTPHeaderField: "Accept"
        )
        if let referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<400).contains(http.statusCode),
              data.count < 8_000_000 else { return nil }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
    }

    static func postJSON(
        _ urlString: String,
        body: [String: Any],
        referer: String? = nil
    ) async -> [String: Any]? {
        guard let url = URL(string: urlString),
              let payload = try? JSONSerialization.data(withJSONObject: body) else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.httpBody = payload
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(URLSession.randomUserAgent, forHTTPHeaderField: "User-Agent")
        if let referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              data.count < 8_000_000,
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else { return nil }
        return dictionary
    }

    /// All capture-group-1 matches (or whole matches when the
    /// pattern has no group).
    static func matches(_ pattern: String, in text: String) -> [String] {
        guard let expression = try? NSRegularExpression(
            pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.matches(in: text, range: range).compactMap { match in
            let group = match.numberOfRanges > 1 ? 1 : 0
            guard let matchRange = Range(match.range(at: group), in: text) else {
                return nil
            }
            return String(text[matchRange])
        }
    }

    static func firstMatch(_ pattern: String, in text: String) -> String? {
        matches(pattern, in: text).first
    }

    static func unescape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#038;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Direct HLS/MP4 URLs mentioned in a page, as a fallback
    /// for every provider/extractor.
    static func directMediaURLs(in page: String) -> [String] {
        let pattern = #"(https?:[^\"'\\\s<>]+?\.(?:m3u8|mp4)(?:\?[^\"'\\\s<>]*)?)"#
        var seen = Set<String>()
        return matches(pattern, in: page)
            .map(unescape)
            .filter { seen.insert($0).inserted }
    }
}

// MARK: - Providers

extension CloudStreamEngine {

    /// VidSrc-family aggregator: TMDB-ID embed page -> rcp ->
    /// prorcp player page -> HLS + caption tracks. Stream
    /// labels name the real source (VidSrc), never fake plugin
    /// branding.
    static func vidSrcStreams(
        tmdbId: Int?,
        isMovie: Bool,
        season: Int?,
        episode: Int?
    ) async -> [CloudStreamStream] {
        guard let tmdbId, tmdbId > 0 else { return [] }
        let path: String
        if isMovie {
            path = "/embed/movie?tmdb=\(tmdbId)"
        } else {
            path = "/embed/tv?tmdb=\(tmdbId)&season=\(season ?? 1)&episode=\(episode ?? 1)"
        }
        for host in ["vidsrc.me", "vidsrc.xyz", "vidsrc.net"] {
            let embedURL = "https://\(host)\(path)"
            guard let embedPage = await fetchString(embedURL) else { continue }
            let streams = await vidSrcChain(
                page: embedPage, pageURL: embedURL, depth: 0
            )
            if !streams.isEmpty { return streams }
        }
        return []
    }

    private static func vidSrcChain(
        page: String,
        pageURL: String,
        depth: Int
    ) async -> [CloudStreamStream] {
        // Player page reached: HLS file + Playerjs subtitles.
        let media = directMediaURLs(in: page)
        if !media.isEmpty {
            var subtitles: [CloudStreamSubtitle] = []
            // Playerjs: subtitle:"[English]https://...vtt,[Spanish]..."
            if let subtitleField = firstMatch(#"subtitle\s*:\s*"([^"]+)""#, in: page) {
                for entry in subtitleField.split(separator: ",") {
                    let parts = entry.split(separator: "]", maxSplits: 1)
                    if parts.count == 2 {
                        let label = parts[0].replacingOccurrences(of: "[", with: "")
                        let url = unescape(String(parts[1]))
                        if isPlayableSubtitleURL(url) {
                            subtitles.append(CloudStreamSubtitle(
                                name: label.isEmpty ? "Subtitle" : label,
                                url: url, headers: nil
                            ))
                        }
                    }
                }
            }
            // tracks:[{file:"...vtt",label:"English"}]
            for track in matches(#"\{[^{}]*?file\s*:\s*"([^"]+\.(?:vtt|srt)[^"]*)"[^{}]*?\}"#, in: page) {
                let url = unescape(track)
                if isPlayableSubtitleURL(url) {
                    subtitles.append(CloudStreamSubtitle(
                        name: "Subtitle", url: url, headers: nil
                    ))
                }
            }
            let origin = URL(string: pageURL).flatMap { url -> String? in
                guard let scheme = url.scheme, let host = url.host else { return nil }
                return "\(scheme)://\(host)/"
            }
            return media.map { url in
                CloudStreamStream(
                    name: "VidSrc",
                    url: url,
                    quality: nil,
                    headers: origin.map { ["Referer": $0] },
                    subtitles: subtitles.isEmpty ? nil : subtitles
                )
            }
        }
        guard depth < 4 else { return [] }
        // Follow the embed iframe (rcp -> prorcp).
        let iframeSources = matches(#"<iframe[^>]+src\s*=\s*["']([^"']+)["']"#, in: page)
            .map(unescape)
        for source in iframeSources {
            let absolute = absoluteURL(source, relativeTo: pageURL)
            guard let absolute, absolute != pageURL,
                  let nextPage = await fetchString(absolute, referer: pageURL) else {
                continue
            }
            let streams = await vidSrcChain(
                page: nextPage, pageURL: absolute, depth: depth + 1
            )
            if !streams.isEmpty { return streams }
        }
        return []
    }

    static func isPlayableSubtitleURL(_ value: String) -> Bool {
        isPlayableHTTPURL(value)
    }

    static func absoluteURL(_ value: String, relativeTo base: String) -> String? {
        var candidate = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.hasPrefix("//") { candidate = "https:" + candidate }
        if let url = URL(string: candidate), url.host != nil {
            return url.absoluteString
        }
        guard let baseURL = URL(string: base),
              let resolved = URL(string: candidate, relativeTo: baseURL) else {
            return nil
        }
        return resolved.absoluteURL.absoluteString
    }

    /// AllAnime GraphQL API. English sub + dub; source URLs are
    /// XOR-0x38 hex, clock links resolve to wixmp direct media,
    /// other hosts go through the extractor library.
    static func allAnimeStreams(
        title: String,
        year: Int?,
        isMovie: Bool,
        episode: Int?
    ) async -> [CloudStreamStream] {
        let api = "https://api.allanime.day/api"
        let searchQuery = """
        query($search:SearchInput $limit:Int $page:Int $translationType:VaildTranslationTypeEnumType $countryOrigin:VaildCountryOriginEnumType){shows(search:$search limit:$limit page:$page translationType:$translationType countryOrigin:$countryOrigin){edges{_id name englishName availableEpisodes}}}
        """
        var streams: [CloudStreamStream] = []
        for translation in ["sub", "dub"] {
            guard let search = await postJSON(api, body: [
                "query": searchQuery,
                "variables": [
                    "search": [
                        "query": title,
                        "allowAdult": false,
                        "allowUnknown": false
                    ],
                    "limit": 10,
                    "page": 1,
                    "translationType": translation,
                    "countryOrigin": "ALL"
                ]
            ], referer: "https://allanime.day/"),
                  let data = search["data"] as? [String: Any],
                  let shows = data["shows"] as? [String: Any],
                  let edges = shows["edges"] as? [[String: Any]],
                  let show = bestAllAnimeShow(edges, title: title),
                  let showId = show["_id"] as? String else { continue }

            let episodeQuery = """
            query($showId:String! $translationType:VaildTranslationTypeEnumType! $episodeString:String!){episode(showId:$showId translationType:$translationType episodeString:$episodeString){sourceUrls}}
            """
            guard let episodeResponse = await postJSON(api, body: [
                "query": episodeQuery,
                "variables": [
                    "showId": showId,
                    "translationType": translation,
                    "episodeString": isMovie ? "1" : String(episode ?? 1)
                ]
            ], referer: "https://allanime.day/"),
                  let episodeData = episodeResponse["data"] as? [String: Any],
                  let episodeObject = episodeData["episode"] as? [String: Any],
                  let sourceUrls = episodeObject["sourceUrls"] as? [[String: Any]] else {
                continue
            }
            for source in sourceUrls {
                guard let rawURL = source["sourceUrl"] as? String else { continue }
                let sourceName = source["sourceName"] as? String ?? "AllAnime"
                let decoded = decodeAllAnimeSourceURL(rawURL)
                let label = "AllAnime \(translation == "dub" ? "Dub" : "Sub") · \(sourceName)"
                if decoded.contains("/clock") {
                    streams.append(contentsOf: await allAnimeClockStreams(
                        decoded, label: label
                    ))
                } else if isPlayableHTTPURL(decoded) {
                    let extracted = await extractStreams(from: decoded, label: label)
                    if extracted.isEmpty {
                        streams.append(CloudStreamStream(
                            name: label, url: decoded, quality: nil,
                            headers: ["Referer": "https://allanime.day/"],
                            subtitles: nil
                        ))
                    } else {
                        streams.append(contentsOf: extracted)
                    }
                }
            }
        }
        return streams
    }

    private static func bestAllAnimeShow(
        _ edges: [[String: Any]],
        title: String
    ) -> [String: Any]? {
        let wanted = normalizedName(title)
        func score(_ edge: [String: Any]) -> Int {
            let names = [edge["englishName"] as? String, edge["name"] as? String]
                .compactMap { $0 }
                .map(normalizedName)
            if names.contains(wanted) { return 3 }
            if names.contains(where: { $0.hasPrefix(wanted) || wanted.hasPrefix($0) }) {
                return 2
            }
            if names.contains(where: { $0.contains(wanted) || wanted.contains($0) }) {
                return 1
            }
            return 0
        }
        return edges.max { score($0) < score($1) }
            .flatMap { score($0) > 0 ? $0 : edges.first }
    }

    private static func decodeAllAnimeSourceURL(_ raw: String) -> String {
        guard raw.hasPrefix("--") else { return raw }
        let hex = String(raw.dropFirst(2))
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex)
                ?? hex.endIndex
            guard next > index,
                  let byte = UInt8(hex[index..<next], radix: 16) else { break }
            bytes.append(byte ^ 0x38)
            index = next
        }
        return String(bytes: bytes, encoding: .utf8) ?? raw
    }

    private static func allAnimeClockStreams(
        _ decodedPath: String,
        label: String
    ) async -> [CloudStreamStream] {
        var path = decodedPath
        if path.hasPrefix("/apivtwo/clock?") {
            path = "/apivtwo/clock.json?" + String(path.dropFirst("/apivtwo/clock?".count))
        } else if path.contains("/clock?") {
            path = path.replacingOccurrences(of: "/clock?", with: "/clock.json?")
        }
        let url = path.hasPrefix("http") ? path : "https://allanime.day" + path
        let page = await fetchString(url, referer: "https://allanime.day/") ?? ""
        guard let data = page.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any],
              let links = dictionary["links"] as? [[String: Any]] else {
            return directMediaURLs(in: page).map {
                CloudStreamStream(
                    name: label, url: $0, quality: nil,
                    headers: ["Referer": "https://allanime.day/"], subtitles: nil
                )
            }
        }
        return links.compactMap { link in
            guard let linkURL = link["link"] as? String,
                  isPlayableHTTPURL(linkURL) else { return nil }
            let quality = (link["resolutionStr"] as? String)
                ?? (link["resolutionStr"] as? Int).map(String.init)
            return CloudStreamStream(
                name: label, url: linkURL, quality: quality,
                headers: ["Referer": "https://allanime.day/"], subtitles: nil
            )
        }
    }

    /// Cuevana3-class Spanish provider: site search by title,
    /// title page embed list, shared extractor library.
    /// Isolated so site rot degrades to "no streams".
    static func cuevanaStreams(
        title: String,
        year: Int?,
        isMovie: Bool,
        season: Int?,
        episode: Int?
    ) async -> [CloudStreamStream] {
        let query = title.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed
        ) ?? title
        for base in ["https://cuevana3.io", "https://cuevana3.ch", "https://cuevana3.me"] {
            guard let searchPage = await fetchString("\(base)/?s=\(query)") else {
                continue
            }
            let resultPaths = matches(
                #"href\s*=\s*["']([^"']*/(?:pelicula|serie)/[^"']+)["']"#,
                in: searchPage
            )
            guard let resultPath = resultPaths.first,
                  let titleURL = absoluteURL(unescape(resultPath), relativeTo: base),
                  var titlePage = await fetchString(titleURL, referer: base) else {
                continue
            }
            var pageURL = titleURL
            if !isMovie, let season, let episode {
                let episodePatterns = [
                    "\(season)x\(episode)",
                    "temporada-\(season)-episodio-\(episode)",
                    "temporada-\(season)/episodio-\(episode)"
                ]
                let episodeLinks = matches(#"href\s*=\s*["']([^"']+)["']"#, in: titlePage)
                if let episodeLink = episodeLinks.first(where: { link in
                    episodePatterns.contains { link.lowercased().contains($0) }
                }), let episodeURL = absoluteURL(unescape(episodeLink), relativeTo: base),
                   let episodePage = await fetchString(episodeURL, referer: titleURL) {
                    titlePage = episodePage
                    pageURL = episodeURL
                }
            }
            var embedURLs: [String] = []
            for pattern in [
                #"data-src\s*=\s*["']([^"']+)["']"#,
                #"<iframe[^>]+src\s*=\s*["']([^"']+)["']"#,
                #"href\s*=\s*["']([^"']*/video/[^"']+)["']"#
            ] {
                for candidate in matches(pattern, in: titlePage) {
                    if let absolute = absoluteURL(unescape(candidate), relativeTo: base),
                       !embedURLs.contains(absolute) {
                        embedURLs.append(absolute)
                    }
                }
            }
            var streams: [CloudStreamStream] = []
            for embedURL in embedURLs.prefix(10) {
                var target = embedURL
                if embedURL.contains("/video/"),
                   let videoPage = await fetchString(embedURL, referer: pageURL),
                   let iframe = firstMatch(
                       #"<iframe[^>]+src\s*=\s*["']([^"']+)["']"#, in: videoPage
                   ),
                   let absolute = absoluteURL(unescape(iframe), relativeTo: base) {
                    target = absolute
                }
                let extracted = await extractStreams(
                    from: target, label: "Cuevana", referer: pageURL
                )
                streams.append(contentsOf: extracted)
                if streams.count >= 20 { break }
            }
            if !streams.isEmpty { return streams }
        }
        return []
    }
}

// MARK: - Extractor library

extension CloudStreamEngine {

    /// Dispatch by embed host, mirroring CloudStream's
    /// loadExtractor registry. Unknown hosts fall back to
    /// direct-media scanning of the embed page.
    static func extractStreams(
        from embedURL: String,
        label: String,
        referer: String? = nil
    ) async -> [CloudStreamStream] {
        let lower = embedURL.lowercased()
        let host = URL(string: embedURL)?.host?.lowercased() ?? ""

        if lower.contains(".m3u8") || lower.contains(".mp4") {
            return [CloudStreamStream(
                name: label, url: embedURL, quality: nil,
                headers: referer.map { ["Referer": $0] }, subtitles: nil
            )]
        }
        if host.contains("pixeldrain") {
            if let id = embedURL.split(separator: "/").last {
                return [CloudStreamStream(
                    name: "\(label) · PixelDrain",
                    url: "https://pixeldrain.com/api/file/\(id)?download",
                    quality: nil, headers: nil, subtitles: nil
                )]
            }
            return []
        }
        guard let page = await fetchString(embedURL, referer: referer) else {
            return []
        }
        let origin = URL(string: embedURL).flatMap { url -> String? in
            guard let scheme = url.scheme, let host = url.host else { return nil }
            return "\(scheme)://\(host)/"
        }
        func streams(
            _ urls: [String],
            name: String,
            subtitles: [CloudStreamSubtitle] = []
        ) -> [CloudStreamStream] {
            var seen = Set<String>()
            return urls.map(unescape)
                .filter { seen.insert($0).inserted }
                .map {
                    CloudStreamStream(
                        name: name, url: $0, quality: nil,
                        headers: origin.map { ["Referer": $0] },
                        subtitles: subtitles.isEmpty ? nil : subtitles
                    )
                }
        }

        // DoodStream: /pass_md5/<path>/<token> then token URL.
        if host.contains("dood") || lower.contains("/pass_md5/") {
            if let passPath = firstMatch(#"(/pass_md5/[^\"']+)"#, in: page),
               let base = origin,
               let tokenBody = await fetchString(
                   String(base.dropLast()) + passPath, referer: embedURL
               ) {
                let token = passPath.split(separator: "/").last.map(String.init) ?? ""
                let random = String((0..<10).map { _ in
                    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
                        .randomElement() ?? "a"
                })
                let expiry = Int(Date().timeIntervalSince1970 * 1000)
                let url = tokenBody.trimmingCharacters(in: .whitespacesAndNewlines)
                    + random + "?token=\(token)&expiry=\(expiry)"
                return streams([url], name: "\(label) · DoodStream")
            }
        }

        // StreamTape: assembled get_video URL in page JS.
        if host.contains("streamtape") {
            if let assembled = firstMatch(
                #"get_video\?id=[^\"']+"#, in: page
            ) {
                let cleaned = assembled
                    .replacingOccurrences(of: "' + '", with: "")
                    .replacingOccurrences(of: "\" + \"", with: "")
                return streams(
                    ["https://streamtape.com/\(cleaned)"],
                    name: "\(label) · StreamTape"
                )
            }
        }

        // OkRu: data-options JSON with videos array.
        if host.contains("ok.ru") {
            let urls = matches(#"\"url\"\s*:\s*\"(https?:[^\"]+)\""#, in: unescape(page))
            if !urls.isEmpty { return streams(urls, name: "\(label) · OkRu") }
        }

        // SibNet: player.src([{src:"/v/...mp4"}])
        if host.contains("sibnet") {
            let paths = matches(#"src\s*:\s*\[?\s*\{\s*src\s*:\s*[\"']([^\"']+)[\"']"#, in: page)
            let urls = paths.compactMap { absoluteURL($0, relativeTo: embedURL) }
            if !urls.isEmpty { return streams(urls, name: "\(label) · SibNet") }
        }

        // VidStack: /api/v1/video?id=<id> JSON sources.
        if host.contains("vidstack") {
            if let id = URL(string: embedURL)?.pathComponents.last,
               let apiPage = await fetchString(
                   "https://\(host)/api/v1/video?id=\(id)", referer: embedURL
               ) {
                let urls = directMediaURLs(in: apiPage)
                if !urls.isEmpty { return streams(urls, name: "\(label) · VidStack") }
            }
        }

        // Voe: layered-obfuscated JSON config.
        if host.contains("voe") {
            if let decoded = decodeVoePage(page) {
                let urls = directMediaURLs(in: decoded)
                if !urls.isEmpty { return streams(urls, name: "\(label) · Voe") }
            }
        }

        // Packed-JS families: StreamWish/HGCloud, VidHide,
        // FileMoon, MixDrop, Mp4Upload and mirrors. Unpack,
        // then read file:/sources:/MDCore.wurl + caption tracks.
        let unpacked = unpackPackedJS(page) ?? page
        var subtitles: [CloudStreamSubtitle] = []
        for track in matches(
            #"\{[^{}]*?file\s*:\s*\"([^\"]+\.(?:vtt|srt)[^\"]*)\"[^{}]*?label\s*:\s*\"([^\"]*)\""#,
            in: unpacked
        ) {
            let url = unescape(track)
            if isPlayableSubtitleURL(url) {
                subtitles.append(CloudStreamSubtitle(
                    name: "Subtitle", url: url, headers: nil
                ))
            }
        }
        var urls: [String] = []
        urls.append(contentsOf: matches(
            #"(?:file|src|source)\s*:\s*\"(https?:[^\"]+?\.(?:m3u8|mp4)[^\"]*)\""#,
            in: unpacked
        ))
        if let wurl = firstMatch(#"MDCore\.wurl\s*=\s*\"([^\"]+)\""#, in: unpacked) {
            urls.append(wurl.hasPrefix("//") ? "https:" + wurl : wurl)
        }
        urls.append(contentsOf: directMediaURLs(in: unpacked))
        if !urls.isEmpty {
            let family: String
            if host.contains("mixdrop") { family = "MixDrop" }
            else if host.contains("mp4upload") { family = "Mp4Upload" }
            else if host.contains("filemoon") { family = "FileMoon" }
            else if host.contains("vidhide") || host.contains("vidhidepro") { family = "VidHide" }
            else if host.contains("streamwish") || host.contains("hgcloud")
                        || host.contains("wish") { family = "StreamWish" }
            else { family = host }
            return streams(urls, name: "\(label) · \(family)", subtitles: subtitles)
        }
        return []
    }

    /// Dean Edwards P.A.C.K.E.R. unpack:
    /// eval(function(p,a,c,k,e,d){...}('payload',radix,count,'words'.split('|')))
    static func unpackPackedJS(_ page: String) -> String? {
        guard let expression = try? NSRegularExpression(
            pattern: #"eval\(function\(p,a,c,k,e,d\)\{.*?\}\('(.*?)',(\d+),(\d+),'(.*?)'\.split\('\|'\)"#,
            options: [.dotMatchesLineSeparators]
        ), let match = expression.firstMatch(
            in: page, range: NSRange(page.startIndex..<page.endIndex, in: page)
        ), match.numberOfRanges > 4 else { return nil }
        func group(_ index: Int) -> String? {
            guard let range = Range(match.range(at: index), in: page) else { return nil }
            return String(page[range])
        }
        guard var payload = group(1),
              let radix = group(2).flatMap(Int.init),
              let words = group(4)?.split(separator: "|", omittingEmptySubsequences: false)
        else { return nil }
        payload = payload
            .replacingOccurrences(of: "\\'", with: "'")
            .replacingOccurrences(of: "\\\\", with: "\\")
        func encode(_ value: Int, radix: Int) -> String {
            let digits = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
            guard radix > 1, radix <= digits.count else { return String(value) }
            if value == 0 { return "0" }
            var result = ""
            var remaining = value
            while remaining > 0 {
                result = String(digits[remaining % radix]) + result
                remaining /= radix
            }
            return result
        }
        // Replace longest tokens first to avoid partial clobber.
        let replacements = words.enumerated()
            .filter { !$0.element.isEmpty }
            .map { (token: encode($0.offset, radix: radix), word: String($0.element)) }
            .sorted { $0.token.count > $1.token.count }
        for replacement in replacements {
            guard let tokenExpression = try? NSRegularExpression(
                pattern: "\\b\(NSRegularExpression.escapedPattern(for: replacement.token))\\b"
            ) else { continue }
            payload = tokenExpression.stringByReplacingMatches(
                in: payload,
                range: NSRange(payload.startIndex..<payload.endIndex, in: payload),
                withTemplate: NSRegularExpression.escapedTemplate(for: replacement.word)
            )
        }
        return payload
    }

    /// Voe config decode: ROT13, pattern strip, base64,
    /// char shift -3, reverse, base64.
    static func decodeVoePage(_ page: String) -> String? {
        guard let encoded = firstMatch(
            #"<script type=\"application/json\">\[\"([^\"]+)\"\]</script>"#, in: page
        ) ?? firstMatch(#"var\s+config\s*=\s*\{[^}]*?\"hls\"\s*:\s*\"([^\"]+)\""#, in: page)
        else { return nil }
        if encoded.hasPrefix("http") { return encoded }
        let rot13 = String(encoded.map { character -> Character in
            guard let ascii = character.asciiValue else { return character }
            switch ascii {
            case 65...90:
                return Character(UnicodeScalar(65 + (ascii - 65 + 13) % 26))
            case 97...122:
                return Character(UnicodeScalar(97 + (ascii - 97 + 13) % 26))
            default:
                return character
            }
        })
        var stripped = rot13
        for pattern in ["@$", "^^", "~@", "%?", "*~", "!!", "#&"] {
            stripped = stripped.replacingOccurrences(of: pattern, with: "")
        }
        guard let firstData = Data(base64Encoded: stripped),
              let firstText = String(data: firstData, encoding: .utf8) else {
            return nil
        }
        let shifted = String(firstText.map { character -> Character in
            guard let ascii = character.asciiValue, ascii > 3 else { return character }
            return Character(UnicodeScalar(ascii - 3))
        })
        let reversed = String(shifted.reversed())
        guard let secondData = Data(base64Encoded: reversed) else { return nil }
        return String(data: secondData, encoding: .utf8)
    }
}
