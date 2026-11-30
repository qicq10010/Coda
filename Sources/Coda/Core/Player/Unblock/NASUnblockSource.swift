import Foundation

/// The user's own NAS library, served by `Extras/nas-receiver`: when a track
/// will not play on its own platform (no copyright, VIP preview), the same
/// recording is looked up on the NAS and streamed from there. It goes first,
/// ahead of imported scripts, because a file you saved yourself is the surest copy.
struct NASUnblockSource: UnblockSource {
    let id = AudioSourceID.nas

    struct Config: Sendable {
        let base: URL
        let token: String
    }

    /// Read from the same settings the "save to NAS" screen writes.
    static func config() -> Config? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "settings.nasPlayback") as? Bool ?? true else { return nil }
        var text = (defaults.string(forKey: "settings.nasServerURL") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), url.host != nil else { return nil }
        let token = (defaults.string(forKey: "settings.nasToken") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Config(base: url, token: token)
    }

    func isAvailable() async -> Bool { Self.config() != nil }
    func isSignedIn() async -> Bool { false }

    struct Song: Decodable, Sendable {
        let title: String
        let artists: [String]
        let album: String
        let durationMS: Int
        let size: Int
        let ext: String
        let path: String
    }

    private struct Reply: Decodable { let songs: [Song] }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }()

    func resolve(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream? {
        guard let config = Self.config() else { return nil }
        guard let song = try await Self.match(query, config: config) else { throw UnblockMiss.noMatch }
        guard let stream = Self.stream(song, query: query, config: config) else {
            throw UnblockMiss.noStream(String(localized: "NAS 地址格式不对"))
        }
        return stream
    }

    func qualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption] {
        guard let stream = try await resolve(query, quality: .lossless), let served = stream.quality else { return [] }
        return [.init(quality: served, title: stream.title ?? AudioQualityOption.unifiedTitle(quality: served))]
    }

    /// The best library hit for the query, judged by the same matcher as the platforms.
    static func match(_ query: UnblockQuery, config: Config) async throws -> Song? {
        var components = URLComponents(url: config.base.appendingPathComponent("api/search"), resolvingAgainstBaseURL: false)
        components?.percentEncodedQueryItems = [
            .init(name: "title", value: encode(query.title)),
            .init(name: "artist", value: encode(query.artists.first ?? "")),
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        if !config.token.isEmpty { request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw UnblockMiss.noStream(String(localized: "NAS 令牌不正确")) }
        guard status == 200 else { throw UnblockMiss.noStream(String(localized: "NAS 返回 \(status)")) }
        let songs = try JSONDecoder().decode(Reply.self, from: data).songs
        let candidates = songs.map {
            // Without readable tags the duration is unknown; let title and artist decide.
            UnblockCandidate(title: $0.title, artist: $0.artists.joined(separator: "/"), album: $0.album,
                             durationMS: $0.durationMS > 0 ? $0.durationMS : query.durationMS, payload: $0)
        }
        return AudioSourceTrackMatcher.best(query, in: candidates)
    }

    /// A streaming URL; the player cannot send headers, so the token rides in the query.
    static func stream(_ song: Song, query: UnblockQuery, config: Config) -> UnblockStream? {
        var components = URLComponents(url: config.base.appendingPathComponent("api/file"), resolvingAgainstBaseURL: false)
        var items: [URLQueryItem] = [.init(name: "path", value: encode(song.path))]
        if !config.token.isEmpty { items.append(.init(name: "token", value: encode(config.token))) }
        components?.percentEncodedQueryItems = items
        guard let url = components?.url else { return nil }
        let durationMS = song.durationMS > 0 ? song.durationMS : query.durationMS
        let seconds = Double(durationMS) / 1000
        let bitrate = seconds > 0 ? Double(song.size) * 8 / seconds : nil
        let served: AudioQuality? = song.ext == "flac" || song.ext == "wav"
            ? .lossless
            : AudioQualityCheck.lossyTier(bitrate: bitrate.map { $0 * 0.95 })
        let title = served.map {
            AudioQualityOption.unifiedTitle(quality: $0, bitrate: bitrate, estimated: true)
        }
        return UnblockStream(url: url, quality: served, bitrate: bitrate.map { Int($0) }, title: title)
    }

    /// Strict query encoding: "+" would otherwise reach the server as a space.
    private static func encode(_ text: String) -> String {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&=?/#"))
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
