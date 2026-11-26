import Network
import XCTest
@testable import VaultKit

/// Login request shapes, OIDC flow (with a real loopback listener) and per-server auth settings.
final class AuthMethodTests: XCTestCase {
    private func client(address: String = "https://vault.example.test:8200") throws -> VaultClient {
        try VaultClient(addressString: address, session: StubURLProtocol.session())
    }

    private func body(_ request: URLRequest?) throws -> [String: String] {
        let data = try XCTUnwrap(request?.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
    }

    private static let authOK = #"{"auth":{"client_token":"hvs.FROM-LOGIN","policies":["default"]}}"#

    /// Random high ports so tests never touch 8250/8251 (a real vault CLI login may be using them).
    private func randomPorts(_ count: Int) -> [UInt16] {
        let base = UInt16.random(in: 50_000...59_000)
        return (0..<count).map { base + UInt16($0) }
    }

    // MARK: - Request shapes

    func testAddressWithAndWithoutExplicitPort() throws {
        let with8200 = try client(address: "https://vault.example.test:8200").makeRequest("GET", "sys/health", authenticated: false)
        let without = try client(address: "https://vault.example.test").makeRequest("GET", "sys/health", authenticated: false)
        XCTAssertEqual(with8200.url?.absoluteString, "https://vault.example.test:8200/v1/sys/health")
        XCTAssertEqual(without.url?.absoluteString, "https://vault.example.test/v1/sys/health")
    }

    func testLDAPLoginRequestShape() async throws {
        StubURLProtocol.install { _ in .init(body: Self.authOK) }
        let auth = try await client().loginLDAP(username: "jdoe", password: "pw", mount: "corp/ldap")
        XCTAssertEqual(auth.clientToken, "hvs.FROM-LOGIN")
        let request = StubURLProtocol.requests.first
        XCTAssertEqual(request?.httpMethod, "POST")
        XCTAssertEqual(request?.url?.path(), "/v1/auth/corp/ldap/login/jdoe")
        XCTAssertNil(request?.value(forHTTPHeaderField: "X-Vault-Token"))
        XCTAssertEqual(try body(request), ["password": "pw"])
    }

    func testLDAPLoginDefaultMount() async throws {
        StubURLProtocol.install { _ in .init(body: Self.authOK) }
        _ = try await client().loginLDAP(username: "jdoe", password: "pw", mount: "")
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.path(), "/v1/auth/ldap/login/jdoe")
    }

    func testGitHubLoginRequestShape() async throws {
        StubURLProtocol.install { _ in .init(body: Self.authOK) }
        let auth = try await client().loginGitHub(personalAccessToken: "pat-value", mount: "github")
        XCTAssertEqual(auth.clientToken, "hvs.FROM-LOGIN")
        let request = StubURLProtocol.requests.first
        XCTAssertEqual(request?.httpMethod, "POST")
        XCTAssertEqual(request?.url?.path(), "/v1/auth/github/login")
        XCTAssertEqual(try body(request), ["token": "pat-value"])
    }

    func testGitHubCustomMount() async throws {
        StubURLProtocol.install { _ in .init(body: Self.authOK) }
        _ = try await client().loginGitHub(personalAccessToken: "p", mount: "/gh-org/")
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.path(), "/v1/auth/gh-org/login")
    }

    func testOIDCAuthURLRequestShape() async throws {
        StubURLProtocol.install { _ in
            .init(body: #"{"data":{"auth_url":"https://idp.example.test/authorize?client_id=c&state=ST-1&nonce=n"}}"#)
        }
        let url = try await client().oidcAuthURL(mount: "oidc", role: "vault-admin",
                                                 redirectURI: "http://localhost:8250/oidc/callback", clientNonce: "CN-1")
        XCTAssertEqual(url.host(), "idp.example.test")
        let request = StubURLProtocol.requests.first
        XCTAssertEqual(request?.httpMethod, "POST")
        XCTAssertEqual(request?.url?.path(), "/v1/auth/oidc/oidc/auth_url")
        XCTAssertNil(request?.value(forHTTPHeaderField: "X-Vault-Token"))
        XCTAssertEqual(try body(request), [
            "role": "vault-admin",
            "redirect_uri": "http://localhost:8250/oidc/callback",
            "client_nonce": "CN-1",
        ])
    }

    func testOIDCEmptyAuthURLMeansRedirectNotAllowed() async throws {
        for response in [#"{"data":{"auth_url":""}}"#, #"{"data":null}"#] {
            StubURLProtocol.install { _ in .init(body: response) }
            do {
                _ = try await client().oidcAuthURL(role: "", redirectURI: "http://localhost:8251/oidc/callback", clientNonce: "n")
                XCTFail("expected error for \(response)")
            } catch {
                XCTAssertEqual(error as? VaultError, .oidcRedirectNotAllowed("http://localhost:8251/oidc/callback"))
            }
        }
    }

    func testOIDCCallbackExchange() async throws {
        StubURLProtocol.install { _ in .init(body: Self.authOK) }
        let auth = try await client().oidcCallback(mount: "sso", state: "ST-1", code: "CODE-1", clientNonce: "CN-1")
        XCTAssertEqual(auth.clientToken, "hvs.FROM-LOGIN")
        let url = try XCTUnwrap(StubURLProtocol.requests.first?.url)
        XCTAssertEqual(StubURLProtocol.requests.first?.httpMethod, "GET")
        XCTAssertEqual(url.path(), "/v1/auth/sso/oidc/callback")
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query, ["state": "ST-1", "code": "CODE-1", "client_nonce": "CN-1"])
    }

    // MARK: - Full OIDC flow with a real loopback listener

    /// Stub Vault: auth_url returns a provider URL carrying `state`; callback returns a token.
    private func installOIDCVault(state: String) {
        StubURLProtocol.install { request in
            if request.url?.path().hasSuffix("/oidc/auth_url") == true {
                return .init(body: #"{"data":{"auth_url":"https://idp.example.test/authorize?client_id=c&state=\#(state)"}}"#)
            }
            return .init(body: Self.authOK)
        }
    }

    /// Plays the browser: follows the provider redirect back to the app's loopback URI.
    private static func browserRedirect(to redirectURI: String, query: String) async -> Bool {
        guard let url = URL(string: redirectURI + "?" + query) else { return false }
        let session = URLSession(configuration: .ephemeral)
        guard let (data, response) = try? await session.data(from: url) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
            && String(decoding: data, as: UTF8.self).contains("return to iVaulted")
    }

    func testOIDCFlowSucceedsAndSendsMatchingNonce() async throws {
        installOIDCVault(state: "STATE-OK")
        let opened = OpenedURLs()
        let auth = try await OIDCLogin.run(client: client(), mount: "oidc", role: "", ports: randomPorts(2),
                                           timeout: .seconds(10)) { url in
            await opened.add(url)
            let redirect = try? XCTUnwrap(StubURLProtocol.requests.first.flatMap { $0.httpBody })
                .flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: String] }?["redirect_uri"]
            Task { _ = await Self.browserRedirect(to: redirect ?? "", query: "code=CODE-9&state=STATE-OK") }
            return true
        }
        XCTAssertEqual(auth.clientToken, "hvs.FROM-LOGIN")
        let openedHost = await opened.urls.first?.host()
        XCTAssertEqual(openedHost, "idp.example.test")

        let requests = StubURLProtocol.requests
        XCTAssertEqual(requests.count, 2)
        let authURLBody = try body(requests[0])
        XCTAssertTrue(authURLBody["redirect_uri"]?.hasPrefix("http://localhost:") == true, "redirect must use host localhost")
        XCTAssertTrue(authURLBody["redirect_uri"]?.hasSuffix("/oidc/callback") == true)
        XCTAssertEqual(authURLBody["role"], "")
        let callbackQuery = Dictionary(uniqueKeysWithValues:
            (URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(callbackQuery["code"], "CODE-9")
        XCTAssertEqual(callbackQuery["state"], "STATE-OK")
        XCTAssertEqual(callbackQuery["client_nonce"], authURLBody["client_nonce"])
        XCTAssertFalse(authURLBody["client_nonce"]?.isEmpty ?? true)
    }

    func testOIDCStateMismatchIsRejected() async throws {
        installOIDCVault(state: "EXPECTED")
        do {
            _ = try await OIDCLogin.run(client: client(), mount: "oidc", role: "", ports: randomPorts(2), timeout: .seconds(10)) { _ in
                let redirect = (try? JSONSerialization.jsonObject(with: StubURLProtocol.requests.first?.httpBody ?? Data()) as? [String: String])?["redirect_uri"]
                Task { _ = await Self.browserRedirect(to: redirect ?? "", query: "code=C&state=FORGED") }
                return true
            }
            XCTFail("expected state mismatch")
        } catch {
            XCTAssertEqual(error as? VaultError, .oidcStateMismatch)
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 1, "the code must not be exchanged after a state mismatch")
    }

    func testOIDCProviderErrorIsReported() async throws {
        installOIDCVault(state: "S")
        do {
            _ = try await OIDCLogin.run(client: client(), mount: "oidc", role: "", ports: randomPorts(2), timeout: .seconds(10)) { _ in
                let redirect = (try? JSONSerialization.jsonObject(with: StubURLProtocol.requests.first?.httpBody ?? Data()) as? [String: String])?["redirect_uri"]
                Task { _ = await Self.browserRedirect(to: redirect ?? "", query: "error=access_denied&error_description=User%20cancelled&state=S") }
                return true
            }
            XCTFail("expected provider error")
        } catch {
            XCTAssertEqual(error as? VaultError, .oidcProviderError("User cancelled"))
        }
    }

    func testOIDCTimesOut() async throws {
        installOIDCVault(state: "S")
        do {
            _ = try await OIDCLogin.run(client: client(), mount: "oidc", role: "", ports: randomPorts(2),
                                        timeout: .milliseconds(300)) { _ in true }
            XCTFail("expected timeout")
        } catch {
            XCTAssertEqual(error as? VaultError, .oidcTimedOut)
        }
    }

    func testOIDCCancellationStopsWaiting() async throws {
        installOIDCVault(state: "S")
        let ports = randomPorts(2)
        let vault = try client()
        let task = Task {
            try await OIDCLogin.run(client: vault, mount: "oidc", role: "", ports: ports, timeout: .seconds(30)) { _ in true }
        }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        // The listener is released: the port can be bound again.
        let again = try await LoopbackCallbackServer.start(ports: ports)
        again.stop()
    }

    // MARK: - Loopback listener & port fallback

    func testFirstAvailableFallsBackToNextPort() async throws {
        let tried = Tried()
        let port = try await LoopbackCallbackServer.firstAvailable([8250, 8251]) { port -> UInt16 in
            await tried.add(port)
            if port == 8250 { throw NWError.posix(.EADDRINUSE) }
            return port
        }
        XCTAssertEqual(port, 8251)
        let attempts = await tried.ports
        XCTAssertEqual(attempts, [8250, 8251])
    }

    func testFirstAvailableThrowsWhenAllBusy() async throws {
        do {
            _ = try await LoopbackCallbackServer.firstAvailable([8250, 8251]) { _ -> UInt16 in throw NWError.posix(.EADDRINUSE) }
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? VaultError, .oidcNoFreePort([8250, 8251]))
        }
    }

    func testRealListenerFallsBackWhenPortBusy() async throws {
        let ports = randomPorts(2)
        let first = try await LoopbackCallbackServer.start(ports: ports)
        defer { first.stop() }
        XCTAssertEqual(first.port, ports[0])
        XCTAssertEqual(first.redirectURI, "http://localhost:\(ports[0])/oidc/callback")

        let second = try await LoopbackCallbackServer.start(ports: ports)
        defer { second.stop() }
        XCTAssertEqual(second.port, ports[1])

        do {
            let third = try await LoopbackCallbackServer.start(ports: ports)
            third.stop()
            XCTFail("both ports are busy")
        } catch {
            XCTAssertEqual(error as? VaultError, .oidcNoFreePort(ports))
        }
    }

    func testListenerAnswersOnLoopbackOnly() async throws {
        let server = try await LoopbackCallbackServer.start(ports: randomPorts(1))
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        for host in ["localhost", "127.0.0.1", "[::1]"] {
            let url = URL(string: "http://\(host):\(server.port)/not-the-callback")!
            let (_, response) = try await session.data(from: url)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404, host)
        }
        guard let lanAddress = Self.firstNonLoopbackIPv4() else {
            throw XCTSkip("No non-loopback IPv4 address on this machine")
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        do {
            _ = try await URLSession(configuration: configuration).data(from: URL(string: "http://\(lanAddress):\(server.port)/")!)
            XCTFail("listener must not be reachable on \(lanAddress)")
        } catch {
            // Expected: connection refused or timed out.
        }
    }

    // MARK: - Settings per server

    func testMountDefaultsAndOverrides() {
        var server = ServerConfig(address: "https://x.test")
        XCTAssertEqual(server.authMethod, .oidc)
        XCTAssertEqual(server.mount(for: .oidc), "oidc")
        XCTAssertEqual(server.mount(for: .userpass), "userpass")
        XCTAssertEqual(server.mount(for: .ldap), "ldap")
        XCTAssertEqual(server.mount(for: .github), "github")
        XCTAssertEqual(server.mount(for: .token), "")
        server.authMounts["oidc"] = "/entra/"
        server.authMounts["ldap"] = "  "
        XCTAssertEqual(server.mount(for: .oidc), "entra")
        XCTAssertEqual(server.mount(for: .ldap), "ldap")
    }

    func testLegacyServerConfigIsMigrated() throws {
        let legacy = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"","address":"https://v.test","authMethod":"userpass","authMount":"corp-up","username":"cesar"}"#
        let server = try JSONDecoder().decode(ServerConfig.self, from: Data(legacy.utf8))
        XCTAssertEqual(server.authMethod, .userpass)
        XCTAssertEqual(server.mount(for: .userpass), "corp-up")
        XCTAssertEqual(server.username(for: .userpass), "cesar")
        XCTAssertEqual(server.oidcRole, "")

        let roundTrip = try JSONDecoder().decode(ServerConfig.self, from: JSONEncoder().encode(server))
        XCTAssertEqual(roundTrip, server)
    }

    // MARK: - Helpers

    private static func firstNonLoopbackIPv4() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  (entry.ifa_flags & UInt32(IFF_LOOPBACK)) == 0, (entry.ifa_flags & UInt32(IFF_UP)) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        return nil
    }
}

private actor OpenedURLs {
    var urls: [URL] = []
    func add(_ url: URL) { urls.append(url) }
}

private actor Tried {
    var ports: [UInt16] = []
    func add(_ port: UInt16) { ports.append(port) }
}
