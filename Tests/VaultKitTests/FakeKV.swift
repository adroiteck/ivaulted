import Foundation
@testable import VaultKit

/// An in-memory KV v2 mount at `secret/`, served through `StubURLProtocol`.
/// Implements the endpoints iVaulted uses, closely following Vault's documented behaviour.
final class FakeKV: @unchecked Sendable {
    struct Version {
        var data: [String: JSONValue]
        var created: Date
        var deletionTime: Date?
        var destroyed = false
    }

    struct Entry {
        var versions: [Int: Version] = [:]
        var current = 0
        var custom: [String: String] = [:]
        var created = Date()
        var updated = Date()
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    /// Vault's POST metadata replaces `custom_metadata` (false) or merges into it (true).
    let metadataMerges: Bool
    var now: () -> Date = Date.init

    init(metadataMerges: Bool = false) {
        self.metadataMerges = metadataMerges
    }

    func install() {
        StubURLProtocol.install { [self] request in handle(request) }
    }

    // MARK: - Test helpers

    func entry(_ path: String) -> Entry? { lock.withLock { entries[path] } }
    var paths: [String] { lock.withLock { entries.keys.sorted() } }

    func seed(_ path: String, _ data: [String: JSONValue], custom: [String: String] = [:]) {
        lock.withLock {
            var entry = Entry()
            entry.current = 1
            entry.versions[1] = Version(data: data, created: now())
            entry.custom = custom
            entries[path] = entry
        }
    }

    // MARK: - Routing

    private func handle(_ request: URLRequest) -> StubURLProtocol.Stub {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return .init(status: 400) }
        let path = components.percentEncodedPath.removingPercentEncoding ?? components.percentEncodedPath
        let prefix = "/v1/secret/"
        guard path.hasPrefix(prefix) else { return .init(status: 404, body: #"{"errors":[]}"#) }
        let rest = path.dropFirst(prefix.count)
        guard let slash = rest.firstIndex(of: "/") else { return .init(status: 404) }
        let kind = String(rest[..<slash])
        let key = String(rest[rest.index(after: slash)...])
        let query = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let method = request.httpMethod ?? "GET"

        return lock.withLock {
            switch (method, kind) {
            case ("GET", "metadata") where query["list"] == "true": return list(key)
            case ("GET", "metadata"): return metadata(key)
            case ("POST", "metadata"): return writeMetadata(key, body)
            case ("DELETE", "metadata"):
                entries[key] = nil
                return .init(status: 204, body: "")
            case ("GET", "data"): return read(key, version: query["version"].flatMap(Int.init))
            case ("POST", "data"): return write(key, body)
            case ("DELETE", "data"):
                guard var entry = entries[key], entry.current > 0 else { return .init(status: 204, body: "") }
                entry.versions[entry.current]?.deletionTime = now()
                entries[key] = entry
                return .init(status: 204, body: "")
            case ("POST", "undelete"), ("POST", "destroy"):
                guard var entry = entries[key] else { return .init(status: 204, body: "") }
                for version in (body["versions"] as? [Int]) ?? [] where entry.versions[version] != nil {
                    if kind == "undelete" {
                        if entry.versions[version]?.destroyed == false { entry.versions[version]?.deletionTime = nil }
                    } else {
                        entry.versions[version]?.destroyed = true
                        entry.versions[version]?.data = [:]
                    }
                }
                entries[key] = entry
                return .init(status: 204, body: "")
            default:
                return .init(status: 405, body: #"{"errors":["unsupported"]}"#)
            }
        }
    }

    private func list(_ folder: String) -> StubURLProtocol.Stub {
        var keys = Set<String>()
        for path in entries.keys where path.hasPrefix(folder) {
            let rest = path.dropFirst(folder.count)
            if let slash = rest.firstIndex(of: "/") {
                keys.insert(String(rest[...slash]))
            } else {
                keys.insert(String(rest))
            }
        }
        guard !keys.isEmpty else { return .init(status: 404, body: #"{"errors":[]}"#) }
        return json(["data": ["keys": keys.sorted()]])
    }

    private func metadata(_ key: String) -> StubURLProtocol.Stub {
        guard let entry = entries[key] else { return .init(status: 404, body: #"{"errors":[]}"#) }
        var versions: [String: Any] = [:]
        for (number, version) in entry.versions {
            versions[String(number)] = [
                "created_time": Self.time(version.created) + "",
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

    private func writeMetadata(_ key: String, _ body: [String: Any]) -> StubURLProtocol.Stub {
        var entry = entries[key] ?? Entry()
        if let custom = body["custom_metadata"] as? [String: String] {
            if metadataMerges {
                entry.custom.merge(custom) { $1 }
            } else {
                entry.custom = custom
            }
        }
        entries[key] = entry
        return .init(status: 204, body: "")
    }

    private func read(_ key: String, version: Int?) -> StubURLProtocol.Stub {
        guard let entry = entries[key], entry.current > 0 else { return .init(status: 404, body: #"{"errors":[]}"#) }
        let number = version ?? entry.current
        guard let stored = entry.versions[number] else { return .init(status: 404, body: #"{"errors":[]}"#) }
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

    private func write(_ key: String, _ body: [String: Any]) -> StubURLProtocol.Stub {
        var entry = entries[key] ?? Entry()
        if let options = body["options"] as? [String: Any], let cas = options["cas"] as? Int, cas != entry.current {
            return .init(status: 400, body: #"{"errors":["check-and-set parameter did not match the current version"]}"#)
        }
        guard let raw = body["data"],
              let data = try? JSONDecoder().decode([String: JSONValue].self,
                                                   from: JSONSerialization.data(withJSONObject: raw)) else {
            return .init(status: 400, body: #"{"errors":["no data provided"]}"#)
        }
        entry.current += 1
        entry.versions[entry.current] = Version(data: data, created: now())
        entry.updated = now()
        entries[key] = entry
        return json(["data": ["version": entry.current, "created_time": Self.time(now()), "deletion_time": "", "destroyed": false]])
    }

    private func json(_ object: Any, status: Int = 200) -> StubURLProtocol.Stub {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return .init(status: status, body: String(decoding: data, as: UTF8.self))
    }

    /// Vault-style timestamp with nanoseconds.
    static func time(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let base = formatter.string(from: date).dropLast() // drop "Z"
        let nanos = Int((date.timeIntervalSince1970.truncatingRemainder(dividingBy: 1)) * 1_000_000_000)
        return base + "." + String(format: "%09d", nanos) + "Z"
    }
}
