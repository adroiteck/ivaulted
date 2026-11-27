import Foundation

/// Minimal async HashiCorp Vault HTTP API client.
///
/// Never logs tokens, passwords or secret values.
public struct VaultClient: Sendable {
    public let address: URL
    public let token: String?
    let session: URLSession

    public init(address: URL, token: String? = nil, session: URLSession) {
        self.address = address
        self.token = token
        self.session = session
    }

    /// Parses a user-entered address such as `https://vault.example.com:8200`.
    public init(addressString: String, token: String? = nil, session: URLSession) throws {
        let trimmed = addressString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host() != nil else {
            throw VaultError.invalidAddress(trimmed)
        }
        self.init(address: url, token: token, session: session)
    }

    /// A URLSession for one server. `caCertificates` (DER) are trusted in addition to the system roots.
    public static func makeSession(caCertificates: [Data] = []) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        if caCertificates.isEmpty {
            return URLSession(configuration: configuration)
        }
        return URLSession(configuration: configuration,
                          delegate: CustomCATrustDelegate(derCertificates: caCertificates),
                          delegateQueue: nil)
    }

    public func withToken(_ token: String?) -> VaultClient {
        VaultClient(address: address, token: token, session: session)
    }

    // MARK: - Endpoints

    /// `GET /v1/sys/health`. Query flags make every node state return 200 so the body is always readable.
    public func health() async throws -> HealthStatus {
        let request = try makeRequest("GET", "sys/health", query: [
            URLQueryItem(name: "standbyok", value: "true"),
            URLQueryItem(name: "perfstandbyok", value: "true"),
            URLQueryItem(name: "sealedcode", value: "200"),
            URLQueryItem(name: "uninitcode", value: "200"),
        ], authenticated: false)
        return try await send(request)
    }

    /// `POST /v1/auth/<mount>/login/<username>` (userpass).
    public func loginUserpass(username: String, password: String, mount: String = "userpass") async throws -> AuthInfo {
        let mountPath = Self.trimSlashes(mount.isEmpty ? "userpass" : mount)
        let request = try makeRequest("POST", "auth/\(Self.encodePath(mountPath))/login/\(Self.encodeSegment(username))",
                                      body: UserpassLoginBody(password: password),
                                      authenticated: false, pathIsEncoded: true)
        let envelope: AuthEnvelope = try await send(request)
        return envelope.auth
    }

    /// `POST /v1/auth/<mount>/login/<username>` (LDAP).
    public func loginLDAP(username: String, password: String, mount: String = "ldap") async throws -> AuthInfo {
        let mountPath = Self.trimSlashes(mount.isEmpty ? "ldap" : mount)
        let request = try makeRequest("POST", "auth/\(Self.encodePath(mountPath))/login/\(Self.encodeSegment(username))",
                                      body: UserpassLoginBody(password: password),
                                      authenticated: false, pathIsEncoded: true)
        let envelope: AuthEnvelope = try await send(request)
        return envelope.auth
    }

    /// `POST /v1/auth/<mount>/login` with a GitHub personal access token.
    public func loginGitHub(personalAccessToken: String, mount: String = "github") async throws -> AuthInfo {
        let mountPath = Self.trimSlashes(mount.isEmpty ? "github" : mount)
        let request = try makeRequest("POST", "auth/\(mountPath)/login",
                                      body: GitHubLoginBody(token: personalAccessToken),
                                      authenticated: false)
        let envelope: AuthEnvelope = try await send(request)
        return envelope.auth
    }

    /// `POST /v1/auth/<mount>/oidc/auth_url`. Returns the identity-provider URL to open in a browser.
    /// An empty `role` uses the mount's default role.
    public func oidcAuthURL(mount: String = "oidc", role: String, redirectURI: String, clientNonce: String) async throws -> URL {
        let mountPath = Self.trimSlashes(mount.isEmpty ? "oidc" : mount)
        let request = try makeRequest("POST", "auth/\(mountPath)/oidc/auth_url",
                                      body: OIDCAuthURLBody(role: role, redirectUri: redirectURI, clientNonce: clientNonce),
                                      authenticated: false)
        let envelope: OIDCAuthURLEnvelope = try await send(request)
        guard let raw = envelope.data?.authUrl, !raw.isEmpty, let url = URL(string: raw) else {
            throw VaultError.oidcRedirectNotAllowed(redirectURI)
        }
        return url
    }

    /// `GET /v1/auth/<mount>/oidc/callback` — exchanges the provider's code for a Vault token.
    public func oidcCallback(mount: String = "oidc", state: String, code: String, clientNonce: String) async throws -> AuthInfo {
        let mountPath = Self.trimSlashes(mount.isEmpty ? "oidc" : mount)
        let request = try makeRequest("GET", "auth/\(mountPath)/oidc/callback", query: [
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "client_nonce", value: clientNonce),
        ], authenticated: false)
        let envelope: AuthEnvelope = try await send(request)
        return envelope.auth
    }

    /// `GET /v1/auth/token/lookup-self`.
    public func lookupSelf() async throws -> TokenInfo {
        let request = try makeRequest("GET", "auth/token/lookup-self")
        let envelope: DataEnvelope<TokenInfo> = try await send(request)
        return envelope.data
    }

    /// KV mounts visible to the token, via `GET /v1/sys/internal/ui/mounts` (works for normal user tokens).
    public func listKVMounts() async throws -> [KVMount] {
        let request = try makeRequest("GET", "sys/internal/ui/mounts")
        let envelope: DataEnvelope<MountsData> = try await send(request)
        return envelope.data.secret.compactMap { path, info -> KVMount? in
            switch info.type {
            case "kv":
                let version: Int
                if case .string(let value)? = info.options?["version"], value == "2" { version = 2 } else { version = 1 }
                return KVMount(path: path, version: version, description: info.description ?? "")
            case "generic":
                return KVMount(path: path, version: 1, description: info.description ?? "")
            default:
                return nil
            }
        }
        .sorted { $0.path < $1.path }
    }

    /// Lists keys under `path` (empty for the mount root). Folder keys end with `/`.
    /// Vault answers 404 for an empty or missing folder; that is returned as an empty list.
    public func list(mount: KVMount, path: String = "") async throws -> [String] {
        let request = try makeRequest("GET", Self.listPath(mount: mount, path: path),
                                      query: [URLQueryItem(name: "list", value: "true")])
        do {
            let envelope: DataEnvelope<ListData> = try await send(request)
            return envelope.data.keys
        } catch VaultError.notFound {
            return []
        }
    }

    /// Reads a secret: the latest version, or `version` (KV v2 only).
    public func read(mount: KVMount, path: String, version: Int? = nil) async throws -> Secret {
        let query = (mount.version == 2 ? version : nil).map { [URLQueryItem(name: "version", value: String($0))] } ?? []
        let request = try makeRequest("GET", Self.readPath(mount: mount, path: path), query: query)
        if mount.version == 2 {
            let envelope: DataEnvelope<KV2ReadData> = try await send(request)
            let metadata = envelope.data.metadata
            let deleted = (metadata?.destroyed ?? false) || !(metadata?.deletionTime ?? "").isEmpty
            return Secret(mount: mount, path: path, fields: envelope.data.data ?? [:],
                          version: metadata?.version, createdTime: metadata?.createdTime,
                          isDeleted: deleted || envelope.data.data == nil)
        } else {
            let envelope: DataEnvelope<[String: JSONValue]> = try await send(request)
            return Secret(mount: mount, path: path, fields: envelope.data,
                          version: nil, createdTime: nil, isDeleted: false)
        }
    }

    // MARK: - Request building (internal for tests)

    static func listPath(mount: KVMount, path: String) -> String {
        let folder = trimLeadingSlashes(path)
        return mount.version == 2 ? "\(mount.path)metadata/\(folder)" : "\(mount.path)\(folder)"
    }

    static func readPath(mount: KVMount, path: String) -> String {
        let key = trimLeadingSlashes(path)
        return mount.version == 2 ? "\(mount.path)data/\(key)" : "\(mount.path)\(key)"
    }

    func makeRequest(
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable & Sendable)? = nil,
        authenticated: Bool = true,
        pathIsEncoded: Bool = false
    ) throws -> URLRequest {
        guard var components = URLComponents(url: address, resolvingAgainstBaseURL: false) else {
            throw VaultError.invalidAddress(address.absoluteString)
        }
        let basePath = components.percentEncodedPath.hasSuffix("/")
            ? String(components.percentEncodedPath.dropLast())
            : components.percentEncodedPath
        let apiPath = pathIsEncoded ? path : Self.encodePath(path)
        components.percentEncodedPath = basePath + "/v1/" + apiPath
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw VaultError.invalidAddress(address.absoluteString) }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("true", forHTTPHeaderField: "X-Vault-Request")
        if authenticated {
            guard let token, !token.isEmpty else { throw VaultError.notSignedIn }
            request.setValue(token, forHTTPHeaderField: "X-Vault-Token")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return request
    }

    func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data = try await perform(request)
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(T.self, from: data)
        } catch {
            // Do not include the body: it may contain secret values.
            throw VaultError.decoding(String(describing: T.self))
        }
    }

    /// For endpoints that answer 204 No Content.
    func sendVoid(_ request: URLRequest) async throws {
        _ = try await perform(request)
    }

    /// Transport + status mapping; returns the body of a 2xx response.
    private func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            if Task.isCancelled { throw CancellationError() }
            switch error.code {
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                 .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .secureConnectionFailed:
                throw VaultError.untrustedCertificate
            case .cancelled where request.url?.scheme == "https":
                // Our trust delegate cancels the challenge when the custom-CA evaluation fails.
                throw VaultError.untrustedCertificate
            default:
                throw VaultError.transport(error.localizedDescription)
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw VaultError.transport("No HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let messages = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.errors ?? []
            switch http.statusCode {
            case 403: throw VaultError.permissionDenied(messages)
            case 404: throw VaultError.notFound
            default: throw VaultError.http(status: http.statusCode, messages: messages)
            }
        }
        return data
    }

    // MARK: - Path helpers

    private static let segmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/;")
        return set
    }()

    static func encodeSegment(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? segment
    }

    /// Percent-encodes each `/`-separated segment, keeping the separators (and a trailing slash).
    static func encodePath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false)
            .map { encodeSegment(String($0)) }
            .joined(separator: "/")
    }

    static func trimSlashes(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func trimLeadingSlashes(_ value: String) -> String {
        String(value.drop(while: { $0 == "/" }))
    }
}
