import Foundation

/// Ways to sign in to Vault.
public enum AuthMethod: String, Codable, Sendable, CaseIterable, Identifiable {
    case oidc
    case userpass
    case ldap
    case github
    case token

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .oidc: return "OIDC"
        case .userpass: return "Userpass"
        case .ldap: return "LDAP"
        case .github: return "GitHub"
        case .token: return "Token"
        }
    }

    public var longLabel: String {
        switch self {
        case .oidc: return "OIDC (single sign-on)"
        case .userpass: return "Username & password"
        case .ldap: return "LDAP"
        case .github: return "GitHub personal access token"
        case .token: return "Vault token"
        }
    }

    public var systemImage: String {
        switch self {
        case .oidc: return "globe"
        case .userpass: return "person"
        case .ldap: return "building.2"
        case .github: return "chevron.left.forwardslash.chevron.right"
        case .token: return "key"
        }
    }

    /// Default auth mount path; `nil` for methods that have no mount.
    public var defaultMount: String? {
        switch self {
        case .oidc: return "oidc"
        case .userpass: return "userpass"
        case .ldap: return "ldap"
        case .github: return "github"
        case .token: return nil
        }
    }

    /// Whether the method takes a username + password.
    public var usesUsername: Bool { self == .userpass || self == .ldap }
}

/// One Vault server. Contains no credentials: tokens live in the Keychain, passwords are never stored.
public struct ServerConfig: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var address: String
    /// Last-used sign-in method.
    public var authMethod: AuthMethod
    /// Custom mount path per method (raw value → path). Missing means the method's default.
    public var authMounts: [String: String]
    /// Username per method (userpass, ldap).
    public var usernames: [String: String]
    /// OIDC role; empty uses the server's default role.
    public var oidcRole: String
    /// Optional PEM bundle of extra trusted CA certificates (public certificates only).
    public var caCertificatePEM: String?

    public init(id: UUID = UUID(), name: String = "", address: String, authMethod: AuthMethod = .oidc,
                authMounts: [String: String] = [:], usernames: [String: String] = [:], oidcRole: String = "",
                caCertificatePEM: String? = nil) {
        self.id = id
        self.name = name
        self.address = address
        self.authMethod = authMethod
        self.authMounts = authMounts
        self.usernames = usernames
        self.oidcRole = oidcRole
        self.caCertificatePEM = caCertificatePEM
    }

    // Backward compatible with the first format (`authMount` + `username` for a single method).
    private enum CodingKeys: String, CodingKey {
        case id, name, address, authMethod, authMounts, usernames, oidcRole, caCertificatePEM
        case legacyAuthMount = "authMount"
        case legacyUsername = "username"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        address = try c.decode(String.self, forKey: .address)
        let method = (try? c.decodeIfPresent(AuthMethod.self, forKey: .authMethod)) ?? .oidc
        authMethod = method
        authMounts = try c.decodeIfPresent([String: String].self, forKey: .authMounts) ?? [:]
        usernames = try c.decodeIfPresent([String: String].self, forKey: .usernames) ?? [:]
        oidcRole = try c.decodeIfPresent(String.self, forKey: .oidcRole) ?? ""
        caCertificatePEM = try c.decodeIfPresent(String.self, forKey: .caCertificatePEM)
        if let legacy = try c.decodeIfPresent(String.self, forKey: .legacyAuthMount), authMounts[method.rawValue] == nil,
           !legacy.isEmpty, legacy != method.defaultMount {
            authMounts[method.rawValue] = legacy
        }
        if let legacy = try c.decodeIfPresent(String.self, forKey: .legacyUsername), !legacy.isEmpty,
           usernames[method.rawValue] == nil {
            usernames[method.rawValue] = legacy
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(address, forKey: .address)
        try c.encode(authMethod, forKey: .authMethod)
        try c.encode(authMounts, forKey: .authMounts)
        try c.encode(usernames, forKey: .usernames)
        try c.encode(oidcRole, forKey: .oidcRole)
        try c.encodeIfPresent(caCertificatePEM, forKey: .caCertificatePEM)
    }

    /// Mount path for `method`, falling back to its default.
    public func mount(for method: AuthMethod) -> String {
        let custom = authMounts[method.rawValue]?.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if let custom, !custom.isEmpty { return custom }
        return method.defaultMount ?? ""
    }

    public func username(for method: AuthMethod) -> String {
        usernames[method.rawValue] ?? ""
    }

    /// Keychain account for this server's token.
    public var keychainAccount: String { id.uuidString }

    public var displayName: String {
        if !name.isEmpty { return name }
        return URL(string: address)?.host() ?? address
    }

    public func caCertificates() -> [Data] {
        guard let pem = caCertificatePEM, !pem.isEmpty else { return [] }
        return (try? Certificates.derCertificates(from: Data(pem.utf8))) ?? []
    }
}

/// Saved servers. Designed for several servers; one is active at a time.
public struct ServerList: Codable, Sendable, Equatable {
    public var servers: [ServerConfig]
    public var activeID: UUID?

    public init(servers: [ServerConfig] = [], activeID: UUID? = nil) {
        self.servers = servers
        self.activeID = activeID
    }

    public var active: ServerConfig? {
        guard let activeID else { return nil }
        return servers.first { $0.id == activeID }
    }

    /// Inserts or replaces `server` and makes it active.
    public mutating func upsertAndActivate(_ server: ServerConfig) {
        if let index = servers.firstIndex(where: { $0.id == server.id }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        activeID = server.id
    }
}

/// Persists the `ServerList` in UserDefaults as JSON.
public struct ServerStore {
    public static let defaultsKey = "servers.v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> ServerList {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let list = try? JSONDecoder().decode(ServerList.self, from: data) else {
            return ServerList()
        }
        return list
    }

    public func save(_ list: ServerList) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
