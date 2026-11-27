import Foundation

/// One version of a KV v2 secret, from its metadata.
public struct SecretVersion: Sendable, Equatable, Identifiable {
    public let version: Int
    public let createdTime: Date?
    public let deletionTime: Date?
    public let destroyed: Bool

    public var id: Int { version }
    public var isDeleted: Bool { deletionTime != nil }
    public var isReadable: Bool { !destroyed && deletionTime == nil }

    public init(version: Int, createdTime: Date?, deletionTime: Date?, destroyed: Bool) {
        self.version = version
        self.createdTime = createdTime
        self.deletionTime = deletionTime
        self.destroyed = destroyed
    }
}

/// `GET /<mount>/metadata/<path>` for a KV v2 secret. Contains no secret values.
public struct SecretMetadata: Sendable, Equatable {
    public let currentVersion: Int
    public let createdTime: Date?
    public let updatedTime: Date?
    public let customMetadata: [String: String]
    /// Newest first.
    public let versions: [SecretVersion]

    public var current: SecretVersion? { versions.first { $0.version == currentVersion } }

    public init(currentVersion: Int, createdTime: Date?, updatedTime: Date?,
                customMetadata: [String: String], versions: [SecretVersion]) {
        self.currentVersion = currentVersion
        self.createdTime = createdTime
        self.updatedTime = updatedTime
        self.customMetadata = customMetadata
        self.versions = versions
    }
}

// MARK: - Wire types

struct MetadataWire: Decodable {
    let currentVersion: Int?
    let createdTime: String?
    let updatedTime: String?
    let customMetadata: [String: String]?
    let versions: [String: VersionWire]?
}

struct VersionWire: Decodable {
    let createdTime: String?
    let deletionTime: String?
    let destroyed: Bool?
}

struct WriteDataBody: Encodable {
    struct Options: Encodable { let cas: Int }
    let data: [String: JSONValue]
    let options: Options?
}

struct WriteResultWire: Decodable {
    let version: Int
}

struct CustomMetadataBody: Encodable {
    let customMetadata: [String: String]
    enum CodingKeys: String, CodingKey { case customMetadata = "custom_metadata" }
}

struct VersionsBody: Encodable {
    let versions: [Int]
}

enum VaultTime {
    /// Vault timestamps are RFC 3339 with up to nanosecond fractions; empty means "not set".
    static func parse(_ value: String?) -> Date? {
        guard var value, !value.isEmpty else { return nil }
        // ISO8601DateFormatter handles at most millisecond fractions: trim longer ones.
        if let dot = value.firstIndex(of: "."), let end = value[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let fraction = value[value.index(after: dot)..<end]
            if fraction.count > 3 {
                value.replaceSubrange(dot..<end, with: "." + fraction.prefix(3))
            }
        }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

extension VaultClient {
    private func requireV2(_ mount: KVMount) throws {
        guard mount.version == 2 else {
            throw VaultError.http(status: 400, messages: ["This action needs a KV version 2 mount; \(mount.path) is version 1."])
        }
    }

    private static func path(_ mount: KVMount, _ segment: String, _ path: String) -> String {
        "\(mount.path)\(segment)/\(trimLeadingSlashes(path))"
    }

    /// `GET /<mount>/metadata/<path>`.
    public func metadata(mount: KVMount, path: String) async throws -> SecretMetadata {
        try requireV2(mount)
        let request = try makeRequest("GET", Self.path(mount, "metadata", path))
        let envelope: DataEnvelope<MetadataWire> = try await send(request)
        let wire = envelope.data
        let versions = (wire.versions ?? [:]).compactMap { key, value -> SecretVersion? in
            guard let number = Int(key) else { return nil }
            return SecretVersion(version: number, createdTime: VaultTime.parse(value.createdTime),
                                 deletionTime: VaultTime.parse(value.deletionTime), destroyed: value.destroyed ?? false)
        }.sorted { $0.version > $1.version }
        return SecretMetadata(currentVersion: wire.currentVersion ?? versions.first?.version ?? 0,
                              createdTime: VaultTime.parse(wire.createdTime),
                              updatedTime: VaultTime.parse(wire.updatedTime),
                              customMetadata: wire.customMetadata ?? [:],
                              versions: versions)
    }

    /// `POST /<mount>/data/<path>`. `cas: 0` only writes if the secret does not exist yet;
    /// `cas: n` only if the current version is `n`. Returns the new version number.
    @discardableResult
    public func writeData(mount: KVMount, path: String, data: [String: JSONValue], cas: Int?) async throws -> Int {
        try requireV2(mount)
        let request = try makeRequest("POST", Self.path(mount, "data", path),
                                      body: WriteDataBody(data: data, options: cas.map { .init(cas: $0) }))
        let envelope: DataEnvelope<WriteResultWire> = try await send(request)
        return envelope.data.version
    }

    /// `POST /<mount>/metadata/<path>` with `custom_metadata` (the full map is always sent).
    public func writeCustomMetadata(mount: KVMount, path: String, _ customMetadata: [String: String]) async throws {
        try requireV2(mount)
        let request = try makeRequest("POST", Self.path(mount, "metadata", path),
                                      body: CustomMetadataBody(customMetadata: customMetadata))
        try await sendVoid(request)
    }

    /// `DELETE /<mount>/data/<path>` — soft-deletes the latest version (recoverable with undelete).
    public func deleteLatestVersion(mount: KVMount, path: String) async throws {
        try requireV2(mount)
        try await sendVoid(makeRequest("DELETE", Self.path(mount, "data", path)))
    }

    /// `POST /<mount>/undelete/<path>`.
    public func undelete(mount: KVMount, path: String, versions: [Int]) async throws {
        try requireV2(mount)
        try await sendVoid(makeRequest("POST", Self.path(mount, "undelete", path), body: VersionsBody(versions: versions)))
    }

    /// `POST /<mount>/destroy/<path>` — permanently removes the data of those versions.
    public func destroy(mount: KVMount, path: String, versions: [Int]) async throws {
        try requireV2(mount)
        try await sendVoid(makeRequest("POST", Self.path(mount, "destroy", path), body: VersionsBody(versions: versions)))
    }

    /// `DELETE /<mount>/metadata/<path>` — permanently deletes every version and the metadata.
    public func deleteAllVersions(mount: KVMount, path: String) async throws {
        try requireV2(mount)
        try await sendVoid(makeRequest("DELETE", Self.path(mount, "metadata", path)))
    }
}
