#if DEBUG
import Foundation

/// DEBUG ONLY. An in-memory Vault (one KV v2 mount at `secret/`) served over a URL protocol.
/// Used by the unit tests and by the app's demo mode (`-demo YES`) for screenshots without a real
/// server. Follows Vault's documented behaviour for the endpoints iVaulted uses. Never in Release builds.
public final class DemoVault: @unchecked Sendable {
    public struct Version {
        public var data: [String: JSONValue]
        public var created: Date
        public var deletionTime: Date?
        public var destroyed = false
    }

    public struct Entry {
        public var versions: [Int: Version] = [:]
        public var current = 0
        public var custom: [String: String] = [:]
        public var created = Date()
        public var updated = Date()
    }

    public struct Response {
        public var status: Int
        public var body: Data
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    /// Vault's POST metadata replaces `custom_metadata` (false) or merges into it (true).
    public let metadataMerges: Bool
    public var now: () -> Date = Date.init

    public init(metadataMerges: Bool = false) {
        self.metadataMerges = metadataMerges
    }

    // MARK: - Inspection & seeding

    public func entry(_ path: String) -> Entry? { lock.withLock { entries[path] } }
    public var paths: [String] { lock.withLock { entries.keys.sorted() } }

    public func seed(_ path: String, _ data: [String: JSONValue], custom: [String: String] = [:],
                     versions: Int = 1, created: Date? = nil) {
        lock.withLock {
            var entry = Entry()
            let start = created ?? now()
            for number in 1...max(versions, 1) {
                entry.versions[number] = Version(data: data, created: start.addingTimeInterval(Double(number - 1) * 86_400))
            }
            entry.current = max(versions, 1)
            entry.custom = custom
            entry.created = start
            entry.updated = start.addingTimeInterval(Double(max(versions, 1) - 1) * 86_400)
            entries[path] = entry
        }
    }

    // MARK: - Serving

    /// A URLSession whose requests are answered by `vault`.
    public static func session(for vault: DemoVault) -> URLSession {
        DemoURLProtocol.register(vault)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DemoURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    public func respond(to request: URLRequest) -> Response {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return .init(status: 400, body: Data()) }
        let path = components.percentEncodedPath.removingPercentEncoding ?? components.percentEncodedPath
        let method = request.httpMethod ?? "GET"
        switch (method, path) {
        case ("GET", "/v1/sys/internal/ui/mounts"):
            return json(["data": ["auth": [:] as [String: Any], "secret": [
                "secret/": ["type": "kv", "description": "Demo key/value store", "options": ["version": "2"]],
            ]]])
        case ("GET", "/v1/auth/token/lookup-self"):
            return json(["data": ["display_name": "demo", "policies": ["default", "demo"], "ttl": 3600]])
        case ("GET", "/v1/sys/health"):
            return json(["initialized": true, "sealed": false, "standby": false, "version": "1.19.5-demo"])
        default:
            break
        }
        let prefix = "/v1/secret/"
        guard path.hasPrefix(prefix) else { return .init(status: 404, body: Data(#"{"errors":[]}"#.utf8)) }
        let rest = path.dropFirst(prefix.count)
        guard let slash = rest.firstIndex(of: "/") else { return .init(status: 404, body: Data()) }
        let kind = String(rest[..<slash])
        let key = String(rest[rest.index(after: slash)...])
        let query = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]

        return lock.withLock {
            switch (method, kind) {
            case ("GET", "metadata") where query["list"] == "true": return list(key)
            case ("GET", "metadata"): return metadata(key)
            case ("POST", "metadata"): return writeMetadata(key, body)
            case ("DELETE", "metadata"):
                entries[key] = nil
                return noContent
            case ("GET", "data"): return read(key, version: query["version"].flatMap(Int.init))
            case ("POST", "data"): return write(key, body)
            case ("DELETE", "data"):
                guard var entry = entries[key], entry.current > 0 else { return noContent }
                entry.versions[entry.current]?.deletionTime = now()
                entries[key] = entry
                return noContent
            case ("POST", "undelete"), ("POST", "destroy"):
                guard var entry = entries[key] else { return noContent }
                for version in (body["versions"] as? [Int]) ?? [] where entry.versions[version] != nil {
                    if kind == "undelete" {
                        if entry.versions[version]?.destroyed == false { entry.versions[version]?.deletionTime = nil }
                    } else {
                        entry.versions[version]?.destroyed = true
                        entry.versions[version]?.data = [:]
                    }
                }
                entries[key] = entry
                return noContent
            default:
                return .init(status: 405, body: Data(#"{"errors":["unsupported"]}"#.utf8))
            }
        }
    }

    // MARK: - KV v2

    private var noContent: Response { .init(status: 204, body: Data()) }

    private func list(_ folder: String) -> Response {
        var keys = Set<String>()
        for path in entries.keys where path.hasPrefix(folder) {
            let rest = path.dropFirst(folder.count)
            if let slash = rest.firstIndex(of: "/") {
                keys.insert(String(rest[...slash]))
            } else {
                keys.insert(String(rest))
            }
        }
        guard !keys.isEmpty else { return .init(status: 404, body: Data(#"{"errors":[]}"#.utf8)) }
        return json(["data": ["keys": keys.sorted()]])
    }

    private func metadata(_ key: String) -> Response {
        guard let entry = entries[key] else { return .init(status: 404, body: Data(#"{"errors":[]}"#.utf8)) }
        var versions: [String: Any] = [:]
        for (number, version) in entry.versions {
            versions[String(number)] = [
                "created_time": Self.time(version.created),
                "deletion_time": version.deletionTime.map(Self.time) ?? "",
                "destroyed": version.destroyed,
            ]
        }
        return json(["data": [
            "current_version": entry.current,
            "created_time": Self.time(entry.created),
            "updated_time": Self.time(entry.updated),
            "custom_metadata": entry.custom.isEmpty ? NSNull() : entry.custom as Any,
            "versions": versions,
        ]])
    }

    private func writeMetadata(_ key: String, _ body: [String: Any]) -> Response {
        var entry = entries[key] ?? Entry()
        if let custom = body["custom_metadata"] as? [String: String] {
            if metadataMerges {
                entry.custom.merge(custom) { $1 }
            } else {
                entry.custom = custom
            }
        }
        entries[key] = entry
        return noContent
    }

    private func read(_ key: String, version: Int?) -> Response {
        guard let entry = entries[key], entry.current > 0 else { return .init(status: 404, body: Data(#"{"errors":[]}"#.utf8)) }
        let number = version ?? entry.current
        guard let stored = entry.versions[number] else { return .init(status: 404, body: Data(#"{"errors":[]}"#.utf8)) }
        let metadata: [String: Any] = [
            "version": number,
            "created_time": Self.time(stored.created),
            "deletion_time": stored.deletionTime.map(Self.time) ?? "",
            "destroyed": stored.destroyed,
        ]
        if stored.deletionTime != nil || stored.destroyed {
            return json(["data": ["data": NSNull(), "metadata": metadata]], status: 404)
        }
        let data = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(stored.data))) ?? [:]
        return json(["data": ["data": data, "metadata": metadata]])
    }

    private func write(_ key: String, _ body: [String: Any]) -> Response {
        var entry = entries[key] ?? Entry()
        if let options = body["options"] as? [String: Any], let cas = options["cas"] as? Int, cas != entry.current {
            return .init(status: 400, body: Data(#"{"errors":["check-and-set parameter did not match the current version"]}"#.utf8))
        }
        guard let raw = body["data"],
              let rawData = try? JSONSerialization.data(withJSONObject: raw),
              let data = try? JSONDecoder().decode([String: JSONValue].self, from: rawData) else {
            return .init(status: 400, body: Data(#"{"errors":["no data provided"]}"#.utf8))
        }
        entry.current += 1
        entry.versions[entry.current] = Version(data: data, created: now())
        entry.updated = now()
        entries[key] = entry
        return json(["data": ["version": entry.current, "created_time": Self.time(now()), "deletion_time": "", "destroyed": false]])
    }

    private func json(_ object: Any, status: Int = 200) -> Response {
        .init(status: status, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    /// Vault-style timestamp with nanoseconds.
    public static func time(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let base = formatter.string(from: date).dropLast() // drop "Z"
        let nanos = Int((date.timeIntervalSince1970.truncatingRemainder(dividingBy: 1)) * 1_000_000_000)
        return base + "." + String(format: "%09d", nanos) + "Z"
    }
}

/// Routes requests to the registered `DemoVault`.
final class DemoURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var vault: DemoVault?

    static func register(_ vault: DemoVault) {
        lock.withLock { self.vault = vault }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var request = self.request
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
            request.httpBody = data
        }
        let response = Self.lock.withLock { Self.vault }?.respond(to: request)
            ?? .init(status: 503, body: Data(#"{"errors":["no demo vault"]}"#.utf8))
        let http = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension DemoVault {
    /// Sample items for demo mode and screenshots. All values are fake.
    public static func sample() -> DemoVault {
        let vault = DemoVault()
        let start = Date().addingTimeInterval(-30 * 86_400)
        func item(_ key: String, _ type: ItemType, _ title: String, website: String = "",
                  _ data: [String: String], versions: Int = 1) {
            vault.seed("logins/\(key)", data.mapValues { .string($0) }, custom: [
                ItemMetadataKey.type: type.rawValue, ItemMetadataKey.title: title,
                ItemMetadataKey.website: website, ItemMetadataKey.deletedAt: "",
            ], versions: versions, created: start)
        }
        item("github-1a2b3c", .login, "GitHub", website: "github.com",
             ["username": "octo-demo", "password": "demo-password-github", "url": "https://github.com", "notes": "Work account"], versions: 3)
        item("mail-4d5e6f", .login, "Example Mail", website: "mail.example.com",
             ["username": "demo@example.com", "password": "demo-password-mail", "url": "https://mail.example.com"])
        item("bank-7a8b9c", .login, "Example Bank", website: "bank.example.org",
             ["username": "demo-user", "password": "demo-password-bank", "url": "https://bank.example.org"], versions: 2)
        item("router-0d1e2f", .login, "Home Router", website: "192.168.1.1",
             ["username": "admin", "password": "demo-password-router", "url": "http://192.168.1.1"])
        item("wifi-3a4b5c", .secureNote, "Wi-Fi Guest Network", ["notes": "SSID: Guest\nPassword: sunny-garden-maple"])
        item("stripe-6d7e8f", .apiKey, "Payments API (test)", website: "api.example.com",
             ["key_id": "demo-key-id", "api_key": "demo-api-key-not-real", "url": "https://api.example.com"])
        item("visa-9a0b1c", .card, "Travel Card", ["cardholder": "Demo User", "number": "4111 1111 1111 1111",
                                                     "expiry": "08/29", "cvv": "123"])
        item("deploy-2d3e4f", .sshKey, "Deploy Key", ["public_key": "ssh-ed25519 AAAAC3Nz…demo deploy@example",
                                                      "private_key": "-----BEGIN OPENSSH PRIVATE KEY-----\n(demo)\n-----END OPENSSH PRIVATE KEY-----"])
        item("me-5a6b7c", .identity, "Personal", ["first_name": "Demo", "last_name": "User", "email": "demo@example.com",
                                                  "phone": "+1 555 0100"])
        vault.seed("logins/legacy-db", ["DB_USER": .string("app"), "DB_PASSWORD": .string("demo-db-pass")],
                   custom: ["owner": "platform"], created: start)
        vault.seed("logins/old-forum-8c9d0e", ["username": .string("demo"), "password": .string("old")], custom: [
            ItemMetadataKey.type: ItemType.login.rawValue, ItemMetadataKey.title: "Old Forum",
            ItemMetadataKey.website: "forum.example.net",
            ItemMetadataKey.deletedAt: VaultTime.format(Date().addingTimeInterval(-3 * 86_400)),
            ItemMetadataKey.deletedVersion: "1",
        ], created: start)
        if var entry = vault.entry("logins/old-forum-8c9d0e") {
            entry.versions[1]?.deletionTime = Date().addingTimeInterval(-3 * 86_400)
            vault.lock.withLock { vault.entries["logins/old-forum-8c9d0e"] = entry }
        }
        return vault
    }
}
#endif
