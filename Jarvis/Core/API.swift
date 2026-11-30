import Foundation

/// Where Jarvis lives (Info.plist JarvisBaseURL) and whether the app runs on demo data (UI tests / screenshots).
enum Config {
    /// The Jarvis server: chosen at sign-in (saved on the phone), or baked in at build time from the JARVIS_HOST secret.
    /// Never hard-coded in source.
    static var baseURL: URL {
        if let saved = Config.shared.string(forKey: "serverURL"), let u = URL(string: saved), u.host != nil { return u }
        if let s = Bundle.main.object(forInfoDictionaryKey: "JarvisBaseURL") as? String, let u = URL(string: s), let h = u.host, !h.isEmpty, !h.contains("$") { return u }
        return URL(string: "https://jarvis.invalid")!
    }
    static var hasServer: Bool { demo || baseURL.host != "jarvis.invalid" }
    static func setServer(_ raw: String) -> Bool {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), u.scheme == "https", let h = u.host, h.contains(".") else { return false }
        Config.shared.set("https://" + h + (u.port.map { ":\($0)" } ?? ""), forKey: "serverURL")
        return true
    }
    static let demo = ProcessInfo.processInfo.arguments.contains("-demo")
    /// Shared with the widgets / Control Center extension (same sign-in, same server).
    static let appGroup = "group.com.doc3321.jarvis"
    static let shared = UserDefaults(suiteName: appGroup) ?? .standard
    static let cookies: HTTPCookieStorage = HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier: appGroup)
}

struct APIError: LocalizedError, Sendable {
    let status: Int
    let code: String
    let message: String
    var errorDescription: String? { message }
    var isUnauthorized: Bool { status == 401 }
}

extension Notification.Name {
    /// Posted when the server says the session is gone; the app shows the sign-in screen.
    static let jarvisSignedOut = Notification.Name("jarvis.signedOut")
}

/// JSON over HTTPS with the owner's session cookie (persistent, 30 days; kept by HTTPCookieStorage across launches).
/// In demo mode every request is answered from bundled demo data, so screenshots never touch the real server.
final class API: Sendable {
    static let shared = API()

    let session: URLSession
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            if let date = API.parseDate(s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "bad date \(s)"))
        }
        return d
    }()

    static func parseDate(_ s: String) -> Date? {
        let f1 = ISO8601DateFormatter(); f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: s) { return d }
        let f2 = ISO8601DateFormatter(); f2.formatOptions = [.withInternetDateTime]
        if let d = f2.date(from: s) { return d }
        // .NET can emit 7 fractional digits; trim to milliseconds.
        if let dot = s.firstIndex(of: "."), let end = s[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let frac = s[s.index(after: dot)..<end].prefix(3)
            return f1.date(from: String(s[..<dot]) + "." + frac + String(s[end...]))
        }
        return nil
    }

    private init() {
        let c = URLSessionConfiguration.default
        c.httpCookieStorage = Config.cookies
        c.httpCookieAcceptPolicy = .always
        c.httpShouldSetCookies = true
        c.timeoutIntervalForRequest = 60
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        if Config.demo { c.protocolClasses = [DemoURLProtocol.self] }
        session = URLSession(configuration: c)
    }

    func url(_ path: String) -> URL { URL(string: path, relativeTo: Config.baseURL)!.absoluteURL }

    func request(_ method: String, _ path: String, body: (any Encodable & Sendable)? = nil) -> URLRequest {
        var r = URLRequest(url: url(path))
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("JarvisiOS/1", forHTTPHeaderField: "X-Jarvis-Client")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONEncoder().encode(AnyEncodable(body))
        }
        return r
    }

    @discardableResult
    func send(_ req: URLRequest) async throws -> Data {
        let (data, res) = try await session.data(for: req)
        let status = (res as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 {
            NotificationCenter.default.post(name: .jarvisSignedOut, object: nil)
            throw APIError(status: 401, code: "unauthorized", message: "Sign-in required")
        }
        guard (200..<300).contains(status) else {
            let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw APIError(status: status, code: j?["error"] as? String ?? "error", message: j?["message"] as? String ?? "Error \(status)")
        }
        return data
    }

    func get<T: Decodable & Sendable>(_ path: String, as: T.Type = T.self) async throws -> T {
        let data = try await send(request("GET", path))
        return try API.decoder.decode(T.self, from: data)
    }

    func post<T: Decodable & Sendable>(_ path: String, _ body: (any Encodable & Sendable)? = EmptyBody(), as: T.Type = T.self) async throws -> T {
        let data = try await send(request("POST", path, body: body))
        return try API.decoder.decode(T.self, from: data.isEmpty ? Data("{}".utf8) : data)
    }

    func post(_ path: String, _ body: (any Encodable & Sendable)? = EmptyBody()) async throws {
        try await send(request("POST", path, body: body))
    }

    func put(_ path: String, _ body: any Encodable & Sendable) async throws {
        try await send(request("PUT", path, body: body))
    }

    func patch(_ path: String, _ body: any Encodable & Sendable) async throws {
        try await send(request("PATCH", path, body: body))
    }

    /// For calls that legitimately take minutes (a full AI answer from Claude/ChatGPT, starting a hand-off).
    func postSlow<T: Decodable & Sendable>(_ path: String, _ body: any Encodable & Sendable, as: T.Type = T.self, timeout: TimeInterval = 600) async throws -> T {
        var r = request("POST", path, body: body)
        r.timeoutInterval = timeout
        let data = try await send(r)
        return try API.decoder.decode(T.self, from: data)
    }

    func delete(_ path: String) async throws {
        try await send(request("DELETE", path))
    }

    /// True when a session cookie for Jarvis exists (the server is still the judge: a 401 signs out).
    var hasSession: Bool {
        if Config.demo { return true }
        return (Config.cookies.cookies(for: Config.baseURL) ?? []).contains { $0.name == "jarvis_session" && ($0.expiresDate ?? .distantFuture) > Date() }
    }

    func signOutLocally() {
        for c in Config.cookies.cookies(for: Config.baseURL) ?? [] { Config.cookies.deleteCookie(c) }
    }
}

struct EmptyBody: Encodable, Sendable {}

struct AnyEncodable: Encodable {
    let value: any Encodable
    init(_ value: any Encodable) { self.value = value }
    func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
}

/// Untyped JSON for the few places that pass server payloads through (approval details, action payloads).
enum JSONValue: Codable, Sendable, Hashable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .null: try c.encodeNil()
        }
    }

    subscript(key: String) -> JSONValue? { if case .object(let o) = self { return o[key] }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
}
