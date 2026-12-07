#if os(iOS)
import Foundation
import Security
import CryptoKit
#if SWIFT_PACKAGE
import FrameCore
#endif

enum SecureStore {
    static func read(_ key: String) throws -> Data? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Frame.sessions",
            kSecAttrAccount as String: key, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne
        ] as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw FrameError.server("Unable to read your secure session. Unlock your device and try again.") }
        return result as? Data
    }
    static func write(_ data: Data?, key: String) throws {
        let query = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Frame.sessions", kSecAttrAccount as String: key] as CFDictionary
        guard let data else {
            let status = SecItemDelete(query)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw FrameError.server("Unable to remove your secure session.") }
            return
        }
        let changes = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary
        let status = SecItemUpdate(query, changes)
        if status == errSecItemNotFound {
            let status = SecItemAdd([
                kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Frame.sessions", kSecAttrAccount as String: key,
                kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ] as CFDictionary, nil)
            guard status == errSecSuccess else { throw FrameError.server("Unable to save your secure session.") }
        } else if status != errSecSuccess { throw FrameError.server("Unable to update your secure session.") }
    }
}

struct SavedCookie: Codable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expires: Date?
    let secure: Bool
    let httpOnly: Bool
    init(_ cookie: HTTPCookie) {
        name = cookie.name; value = cookie.value; domain = cookie.domain; path = cookie.path
        expires = cookie.expiresDate; secure = cookie.isSecure; httpOnly = cookie.isHTTPOnly
    }
    var cookie: HTTPCookie? {
        if let expires, expires <= Date() { return nil }
        var p: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: domain, .path: path,
            .secure: secure ? "TRUE" : "FALSE", HTTPCookiePropertyKey(rawValue: "HttpOnly"): httpOnly ? "TRUE" : "FALSE"]
        if let expires { p[.expires] = expires }
        return HTTPCookie(properties: p)
    }
}

struct ServerConfiguration: Equatable {
    let origin: URL
    let relay: URL
    var key: String {
        SHA256.hash(data: Data((origin.absoluteString + "|" + relay.absoluteString).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    init(origin: String, relay: String) throws {
        func parse(_ text: String) throws -> URL {
            guard let u = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), u.scheme == "https",
                  let host = u.host, !host.isEmpty, u.user == nil, u.password == nil,
                  u.query == nil, u.fragment == nil, u.path.isEmpty || u.path == "/"
            else { throw FrameError.insecureOrigin }
            var c = URLComponents(url: u, resolvingAgainstBaseURL: false)!
            c.path = ""; c.host = host.lowercased()
            if c.port == 443 { c.port = nil }
            guard let result = c.url else { throw FrameError.insecureOrigin }
            return result
        }
        self.origin = try parse(origin); self.relay = try parse(relay)
    }
    static let demo = try! ServerConfiguration(origin: "https://demo.frame.invalid", relay: "https://media.frame.invalid")
    static var saved: ServerConfiguration {
        (try? ServerConfiguration(origin: UserDefaults.standard.string(forKey: "frameOrigin") ?? "https://frame.jordanlindsay.com.au",
                                  relay: UserDefaults.standard.string(forKey: "relayOrigin") ?? "https://relay.frame.jordanlindsay.com.au"))
        ?? (try! ServerConfiguration(origin: "https://frame.jordanlindsay.com.au", relay: "https://relay.frame.jordanlindsay.com.au"))
    }
}

// Refuse redirects for authenticated API traffic. Access login is handled separately in WKWebView.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor
final class FrameAPI {
    let configuration: ServerConfiguration
    let cookieStorage: HTTPCookieStorage
    private let redirectDelegate = NoRedirects()
    private let session: URLSession
    private(set) var account: Account?
    var selectedProfileID: String?

    init(configuration: ServerConfiguration) {
        self.configuration = configuration
        let config = URLSessionConfiguration.ephemeral
        cookieStorage = config.httpCookieStorage!
        config.timeoutIntervalForRequest = 40
        config.timeoutIntervalForResource = 90
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
    }
    var isDemo: Bool { configuration == .demo }
    func createDemoAccount() throws {
        account = try JSONDecoder().decode(Account.self, from: Data(#"{"id":"demo","username":"Guest"}"#.utf8))
    }
    func restore() throws {
        if let data = try SecureStore.read(configuration.key + ".cookies") {
            for saved in try JSONDecoder().decode([SavedCookie].self, from: data) {
                if let cookie = saved.cookie, isFirstParty(cookie) { cookieStorage.setCookie(cookie) }
            }
        }
        if let data = try SecureStore.read(configuration.key + ".account") { account = try JSONDecoder().decode(Account.self, from: data) }
    }
    private func isFirstParty(_ cookie: HTTPCookie) -> Bool {
        let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
        return [configuration.origin.host!, configuration.relay.host!].contains { $0 == domain || $0.hasSuffix("." + domain) }
    }
    func importAccessCookies(_ cookies: [HTTPCookie], for target: URL) throws {
        let accepted = Set(["CF_Authorization", "CF_AppSession", "cf_clearance", "__cf_bm"])
        for cookie in cookies where accepted.contains(cookie.name) && isFirstParty(cookie) {
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if target.host == domain || target.host?.hasSuffix("." + domain) == true { cookieStorage.setCookie(cookie) }
        }
        try saveCookies()
    }
    func cookies(for url: URL) -> [HTTPCookie] { cookieStorage.cookies(for: url) ?? [] }
    func relayAssetCookies() -> [HTTPCookie] {
        // Frame account cookies never leave the application API host.
        cookies(for: configuration.relay).filter { $0.name != "frame_account_session" }
    }
    func saveCookies() throws {
        try SecureStore.write(JSONEncoder().encode((cookieStorage.cookies ?? []).filter(isFirstParty).map(SavedCookie.init)), key: configuration.key + ".cookies")
    }
    func setAccount(_ account: Account) throws {
        try SecureStore.write(JSONEncoder().encode(account), key: configuration.key + ".account")
        self.account = account
    }
    func clearLocalSession() throws {
        try SecureStore.write(nil, key: configuration.key + ".cookies")
        try SecureStore.write(nil, key: configuration.key + ".account")
        for cookie in cookieStorage.cookies ?? [] { cookieStorage.deleteCookie(cookie) }
        account = nil
    }
    func request<T: Decodable>(_ path: String, method: String = "GET", body: [String: Any]? = nil, type: T.Type = T.self) async throws -> T {
        let url = configuration.origin.appendingPathComponent(path)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(configuration.origin.absoluteString, forHTTPHeaderField: "Origin")
        }
        if let account { request.setValue(account.id, forHTTPHeaderField: "X-Frame-Account") }
        let (data, response) = try await session.data(for: request)
        try saveCookies()
        guard let http = response as? HTTPURLResponse else { throw FrameError.invalidResponse }
        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if (300..<400).contains(http.statusCode) || contentType.contains("text/html") { throw FrameError.accessRequired }
        guard data.count <= 6 * 1024 * 1024 else { throw FrameError.invalidResponse }
        if http.statusCode == 401 { throw FrameError.loginRequired }
        if http.statusCode == 409 { throw FrameError.conflict }
        guard (200..<300).contains(http.statusCode) else {
            let error = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw FrameError.server(error?["error"] as? String ?? "The server could not complete this request (\(http.statusCode)).")
        }
        guard contentType.contains("application/json") else { throw FrameError.invalidResponse }
        return try JSONDecoder().decode(T.self, from: data)
    }
    func checkSession() async throws -> Account {
        let reply: SessionReply = try await request("api/session")
        guard reply.authenticated, let user = reply.user else { throw FrameError.loginRequired }
        try setAccount(user)
        return user
    }
    func checkRelayAccess() async throws {
        var request = URLRequest(url: configuration.relay.appendingPathComponent("healthz"))
        request.httpShouldHandleCookies = false
        request.setValue(HTTPCookie.requestHeaderFields(with: relayAssetCookies())["Cookie"], forHTTPHeaderField: "Cookie")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw FrameError.invalidResponse }
        if (300..<400).contains(http.statusCode) || http.statusCode == 403 || http.value(forHTTPHeaderField: "Content-Type")?.contains("text/html") == true {
            throw FrameError.accessRequired
        }
        guard http.statusCode == 200, data.count < 32_768,
              http.value(forHTTPHeaderField: "Content-Type")?.contains("application/json") == true else {
            throw FrameError.server("The media proxy is unavailable. Check the relay and try again.")
        }
    }
    func login(username: String, password: String) async throws -> Account {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let params: PasswordParameters = try await request("api/auth/parameters", method: "POST", body: ["username": username])
        guard params.scheme == "client-pbkdf2-sha256", params.iterations == 600_000,
              params.salt.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil,
              !password.isEmpty, password.utf8.count <= 1024 else { throw FrameError.invalidResponse }
        let credential = try await Task.detached(priority: .userInitiated) {
            try Credential.derive(password: password, salt: params.salt, iterations: params.iterations)
        }.value
        let reply: LoginReply = try await request("api/login", method: "POST", body: ["username": username, "credential": credential])
        try setAccount(reply.user)
        return reply.user
    }
    func movies(query: String = "", page: Int = 1) async throws -> MoviePage {
        var c = URLComponents()
        c.queryItems = [.init(name: "page", value: String(page)), .init(name: "language", value: "en-AU")]
        if !query.isEmpty { c.queryItems!.append(.init(name: "query", value: query)) }
        // query belongs in URLComponents, not appendingPathComponent's path argument.
        let path = query.isEmpty ? "api/catalogue/tmdb/movie/popular" : "api/catalogue/tmdb/search/movie"
        return try await requestURL(configuration.origin.appendingPathComponent(path).appending(queryItems: c.queryItems!))
    }
    func requestURL<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url); request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let account { request.setValue(account.id, forHTTPHeaderField: "X-Frame-Account") }
        let (data, response) = try await session.data(for: request)
        try saveCookies()
        guard let http = response as? HTTPURLResponse else { throw FrameError.invalidResponse }
        if (300..<400).contains(http.statusCode) || http.value(forHTTPHeaderField: "Content-Type")?.contains("text/html") == true { throw FrameError.accessRequired }
        if http.statusCode == 401 { throw FrameError.loginRequired }
        guard http.statusCode == 200, data.count <= 6 * 1024 * 1024 else { throw FrameError.server("The catalogue is unavailable. Try again.") }
        return try JSONDecoder().decode(T.self, from: data)
    }
    func ticket(for movie: Movie) async throws -> PlaybackTicket {
        if isDemo { return try DemoCatalogue.ticket(movie) }
        let ticket: PlaybackTicket = try await request("api/playback-ticket", method: "POST", body: ["id": movie.id, "type": movie.mediaType, "season": movie.season, "episode": movie.episode])
        try ticket.validate(relay: configuration.relay, expectedSource: movie.source)
        return ticket
    }
    func relayData(_ url: URL, maximum: Int = 512 * 1024) async throws -> Data {
        guard PlaybackTicket.isRelayURL(url, relay: configuration.relay, path: "/v1/subtitle") else { throw FrameError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        let cookie = HTTPCookie.requestHeaderFields(with: relayAssetCookies())["Cookie"]
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw FrameError.invalidResponse }
        if (300..<400).contains(http.statusCode) || http.value(forHTTPHeaderField: "Content-Type")?.contains("text/html") == true { throw FrameError.accessRequired }
        guard http.statusCode == 200, data.count <= maximum else { throw FrameError.server("This subtitle could not be downloaded.") }
        return data
    }
    func image(_ path: String) async throws -> Data {
        if isDemo, path.hasPrefix("frame-art:"), let bytes = DemoCatalogue.artwork(path) { return bytes }
        let imagePath: String
        if path.range(of: #"^/media/image/(?:tmdb|movy|anilist3|anilist4)/[A-Za-z0-9_./%-]+$"#,options:.regularExpression) != nil, !path.contains("..") {
            imagePath = String(path.dropFirst())
        } else if path.hasPrefix("/img/"), !path.contains("..") {
            imagePath = "media/image/movy" + path
        } else if let source=URL(string:path), source.scheme == "https", source.host == "image.tmdb.org", source.path.hasPrefix("/t/p/") {
            imagePath = "media/image/tmdb" + source.path
        } else if let source=URL(string:path), source.scheme == "https", source.host == "www.movy.sx", source.path.hasPrefix("/img/") {
            imagePath = "media/image/movy" + source.path
        } else if let source = URL(string: path), let host = source.host, source.scheme == "https", ["s3.anilist.co", "s4.anilist.co"].contains(host) {
            imagePath = "media/image/" + (host == "s3.anilist.co" ? "anilist3" : "anilist4") + source.path
        } else {
            guard path.range(of: "^/[A-Za-z0-9_-]+\\.(jpg|jpeg|png|webp)$", options: .regularExpression) != nil else { throw FrameError.invalidResponse }
            imagePath = "media/image/tmdb/t/p/w780" + path
        }
        let url = configuration.origin.appendingPathComponent(imagePath)
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("image/") == true,
              data.count <= 6 * 1024 * 1024 else { throw FrameError.invalidResponse }
        return data
    }
}

#endif
