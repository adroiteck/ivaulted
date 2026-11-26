import Foundation

/// `GET /v1/sys/health`
public struct HealthStatus: Sendable, Decodable, Equatable {
    public let initialized: Bool
    public let sealed: Bool
    public let standby: Bool?
    public let version: String
    public let clusterName: String?
}

/// The `auth` block returned by a login endpoint.
public struct AuthInfo: Sendable, Decodable, Equatable {
    public let clientToken: String
    public let policies: [String]?
    public let leaseDuration: Int?
    public let renewable: Bool?
}

/// `GET /v1/auth/token/lookup-self` → `data`
public struct TokenInfo: Sendable, Decodable, Equatable {
    public let displayName: String?
    public let policies: [String]?
    public let ttl: Int?
    public let entityId: String?

    public init(displayName: String?, policies: [String]?, ttl: Int?, entityId: String?) {
        self.displayName = displayName
        self.policies = policies
        self.ttl = ttl
        self.entityId = entityId
    }
}

/// A KV secrets engine mount, e.g. `secret/` (v2) or `kv1/` (v1).
public struct KVMount: Sendable, Hashable, Identifiable, Codable {
    /// Mount path including the trailing slash, e.g. `secret/`.
    public let path: String
    /// KV engine version: 1 or 2.
    public let version: Int
    public let description: String

    public var id: String { path }
    public var displayName: String { path.hasSuffix("/") ? String(path.dropLast()) : path }

    public init(path: String, version: Int, description: String = "") {
        self.path = path.hasSuffix("/") ? path : path + "/"
        self.version = version
        self.description = description
    }
}

/// A secret read from a KV mount.
public struct Secret: Sendable, Equatable {
    public let mount: KVMount
    /// Path within the mount, without the mount prefix.
    public let path: String
    public let fields: [String: JSONValue]
    /// KV v2 only.
    public let version: Int?
    /// KV v2 only, RFC 3339.
    public let createdTime: String?
    /// KV v2: the latest version is deleted (soft) or destroyed.
    public let isDeleted: Bool

    public var sortedFieldNames: [String] { fields.keys.sorted() }
}

// MARK: - Wire types (internal)

struct DataEnvelope<T: Decodable>: Decodable {
    let data: T
}

struct AuthEnvelope: Decodable {
    let auth: AuthInfo
}

struct ErrorEnvelope: Decodable {
    let errors: [String]?
}

struct ListData: Decodable {
    let keys: [String]
}

struct MountsData: Decodable {
    let secret: [String: MountInfo]
}

struct MountInfo: Decodable {
    let type: String
    let description: String?
    let options: [String: JSONValue]?
}

struct KV2ReadData: Decodable {
    let data: [String: JSONValue]?
    let metadata: KV2Metadata?
}

struct KV2Metadata: Decodable {
    let version: Int?
    let createdTime: String?
    let deletionTime: String?
    let destroyed: Bool?
}

struct UserpassLoginBody: Encodable {
    let password: String
}

struct GitHubLoginBody: Encodable {
    let token: String
}

struct OIDCAuthURLBody: Encodable {
    let role: String
    let redirectUri: String
    let clientNonce: String

    enum CodingKeys: String, CodingKey {
        case role
        case redirectUri = "redirect_uri"
        case clientNonce = "client_nonce"
    }
}

struct OIDCAuthURLEnvelope: Decodable {
    let data: OIDCAuthURLData?
}

struct OIDCAuthURLData: Decodable {
    let authUrl: String?
}
