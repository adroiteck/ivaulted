import Foundation

public enum AuthMethod: String, Codable, Sendable, CaseIterable, Identifiable {
    case userpass
    case token

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .userpass: return "Username & Password"
        case .token: return "Token"
        }
    }
}

/// One Vault server. Contains no credentials: tokens live in the Keychain, passwords are never stored.
public struct ServerConfig: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var name: String
    public var address: String
    public var authMethod: AuthMethod
    /// Auth mount path for userpass, e.g. `userpass`.
    public var authMount: String
    public var username: String
    /// Optional PEM bundle of extra trusted CA certificates (public certificates only).
    public var caCertificatePEM: String?

    public init(id: UUID = UUID(), name: String = "", address: String, authMethod: AuthMethod = .userpass,
                authMount: String = "userpass", username: String = "", caCertificatePEM: String? = nil) {
        self.id = id
        self.name = name
        self.address = address
        self.authMethod = authMethod
        self.authMount = authMount
        self.username = username
        self.caCertificatePEM = caCertificatePEM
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
