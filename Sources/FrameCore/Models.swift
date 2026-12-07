import Foundation

public struct Movie: Codable, Identifiable, Hashable {
    public var id: Int
    public var title: String
    public var overview: String?
    public var poster_path: String?
    public var release_date: String?
    public var vote_average: Double?
    public var mediaType: String = "movie"
    public var season: Int = 1
    public var episode: Int = 1
    public var backdrop_path: String?
    public var genres: [String] = []
    public var runtime: Int?
    public var episodeCount: Int?
    public var cast: [String] = []
    public var certification: String?
    public var episodeTitle: String?
    public var year: String { String((release_date ?? "").prefix(4)) }
    public var key: String { "\(mediaType):\(id)" }
    public var playbackKey: String { "\(key):\(season):\(episode)" }
    public var source: String { mediaType == "movie" ? key : mediaType == "anime" ? "\(key):\(episode)" : playbackKey }
    public var displayTitle: String { mediaType == "movie" ? title : "\(title) · S\(season) E\(episode)" }
    public var heroArtwork: Movie {var m=self;if let backdrop_path {m.poster_path=backdrop_path};return m}
    public init(id: Int, title: String, type: String = "movie", overview: String? = nil, poster: String? = nil) {
        self.id = id; self.title = title; mediaType = type; self.overview = overview; poster_path = poster
    }
    public init(from decoder: Decoder) throws {
        let d = try [String: JSONValue](from: decoder)
        guard let id = d["id"]?.int, id > 0 else { throw FrameError.invalidResponse }
        self.id = id; title = d["title"]?.string ?? d["name"]?.string ?? "Untitled"
        overview = d["overview"]?.string ?? d["description"]?.string
        poster_path = d["poster_path"]?.string ?? d["poster"]?.string
        release_date = d["release_date"]?.string ?? d["first_air_date"]?.string ?? d["year"]?.string
        vote_average = d["vote_average"]?.double ?? d["rating"]?.double
        mediaType = d["mediaType"]?.string ?? d["media_type"]?.string ?? d["type"]?.string ?? "movie"
        season = max(1, d["season"]?.int ?? 1); episode = max(1, d["episode"]?.int ?? 1)
        backdrop_path = d["backdrop_path"]?.string ?? d["backdrop"]?.string
        genres = d["genres"]?.array?.compactMap { $0.string ?? $0.object?["name"]?.string } ?? []
        runtime = d["runtime"]?.int; episodeCount = d["episodeCount"]?.int ?? d["number_of_episodes"]?.int
        cast = d["cast"]?.array?.compactMap(\.string) ?? []
        certification = d["certification"]?.string
        episodeTitle = d["episodeTitle"]?.string
    }
}

public struct MoviePage: Decodable {
    public let results: [Movie]; public let total_pages: Int?
    public init(results: [Movie], pages: Int?) { self.results = results; total_pages = pages }
}
public struct Account: Codable, Equatable { public let id: String; public let username: String }
public struct SessionReply: Decodable { public let authenticated: Bool; public let user: Account? }
public struct LoginReply: Decodable { public let user: Account }
public struct PasswordParameters: Decodable {
    public let salt: String
    public let scheme: String
    public let iterations: Int
}

public struct PlaybackTicket: Decodable {
    public struct Variant: Decodable, Identifiable {
        public let id: String
        public let label: String
        public let proxyUrl: URL
    }
    public struct Subtitle: Codable, Identifiable {
        public let id: String
        public let label: String
        public let lang: String
        public let url: URL
    }
    public let source: String
    public let format: String
    public let proxyUrl: URL
    public let variants: [Variant]
    public let subtitles: [Subtitle]
    public struct DownloadPolicy: Decodable {
        public let allowed: Bool
        public var expiresAt: Double?
        public var requiresPersistentKey: Bool?
        public var permitsClearOffline: Bool {
            allowed && requiresPersistentKey != true && (expiresAt.map { $0 > Date().timeIntervalSince1970 } ?? true)
        }
    }
    public struct Interval: Codable {
        public let start: Double
        public let end: Double
        public func contains(_ seconds: Double) -> Bool { start >= 0 && start <= seconds && seconds < end }
    }
    public let download: DownloadPolicy?
    public let intro: Interval?
    public let recap: Interval?
    public let expiresAt: Double

    public func validate(relay: URL, movieID: Int, now: Date = Date()) throws {
        try validate(relay: relay, expectedSource: "movie:\(movieID)", now: now)
    }
    public func validate(relay: URL, expectedSource: String, now: Date = Date()) throws {
        guard source == expectedSource, ["mp4", "hls"].contains(format),
              expiresAt > now.timeIntervalSince1970 + 15, variants.count <= 8, subtitles.count <= 12,
              Self.isRelayURL(proxyUrl, relay: relay, path: "/v1/stream") else { throw FrameError.invalidResponse }
        let ticket = URLComponents(url: proxyUrl, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "ticket" }?.value
        guard let ticket, !ticket.isEmpty else { throw FrameError.invalidResponse }
        guard Set(variants.map(\.id)).count == variants.count, Set(subtitles.map(\.id)).count == subtitles.count else { throw FrameError.invalidResponse }
        for (url, path) in variants.map({ ($0.proxyUrl, "/v1/stream") }) + subtitles.map({ ($0.url, "/v1/subtitle") }) {
            guard Self.isRelayURL(url, relay: relay, path: path),
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "ticket" })?.value == ticket
            else { throw FrameError.invalidResponse }
        }
    }

    public static func isRelayURL(_ url: URL, relay: URL, path: String) -> Bool {
        url.scheme == "https" && url.host == relay.host && (url.port ?? 443) == (relay.port ?? 443)
        && url.user == nil && url.password == nil && url.fragment == nil && url.path == path
    }

    public var sortedVariants: [Variant] {
        variants.sorted { Self.height($0.label) > Self.height($1.label) }
    }
    public static func height(_ label: String) -> Int {
        let digits = label.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return digits.first(where: { $0 >= 144 && $0 <= 8640 }) ?? (label.lowercased().contains("4k") ? 2160 : 0)
    }
}

public enum FrameError: LocalizedError {
    case accessRequired, loginRequired, invalidResponse, server(String), missingDownload, insecureOrigin, conflict
    public var errorDescription: String? {
        switch self {
        case .accessRequired: return "Your Cloudflare Access session needs to be renewed. Open Connect to sign in."
        case .loginRequired: return "Your Frame session has expired. Sign in again."
        case .invalidResponse: return "The server returned an unsupported response."
        case .server(let message): return message
        case .missingDownload: return "This movie is no longer stored on this device. Download it again."
        case .insecureOrigin: return "Enter an HTTPS server address without a path, username, or password."
        case .conflict: return "Your profile changed on another device. Sync again to merge changes."
        }
    }
}

public struct CaptionCue: Equatable {
    public let start: Double
    public let end: Double
    public let text: String
}

public enum WebVTT {
    public static func parse(_ input: String) -> [CaptionCue] {
        let normalized = input.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return normalized.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.components(separatedBy: "\n")
            guard let index = lines.firstIndex(where: { $0.contains("-->") }), index + 1 < lines.count else { return nil }
            let sides = lines[index].components(separatedBy: "-->")
            guard sides.count == 2, let start = time(sides[0]), let end = time(sides[1]), end > start else { return nil }
            let text = lines[(index + 1)...].joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&nbsp;", with: " ")
            return CaptionCue(start: start, end: end, text: text)
        }.sorted { $0.start < $1.start }
    }
    static func time(_ raw: String) -> Double? {
        guard let token = raw.split(whereSeparator: \.isWhitespace).first else { return nil }
        let components = token.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        let values = components.compactMap { Double($0) }
        guard values.count == components.count, (2...3).contains(values.count), values.allSatisfy({ $0.isFinite && $0 >= 0 }), values.last! < 60, values[values.count - 2] < 60 else { return nil }
        return values.reduce(0) { $0 * 60 + $1 }
    }
}
