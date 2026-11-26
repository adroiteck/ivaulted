import XCTest
@testable import VaultKit

final class VaultClientTests: XCTestCase {
    private let kv2 = KVMount(path: "secret/", version: 2)
    private let kv1 = KVMount(path: "legacy/", version: 1)

    private func client(token: String? = "s.test-token") throws -> VaultClient {
        try VaultClient(addressString: "https://vault.example.test:8200", token: token, session: StubURLProtocol.session())
    }

    // MARK: Address & request building

    func testRejectsInvalidAddresses() {
        for bad in ["", "vault.example.test", "ftp://vault.example.test", "https://"] {
            XCTAssertThrowsError(try VaultClient(addressString: bad, session: .shared), bad) { error in
                guard case VaultError.invalidAddress = error else { return XCTFail("\(bad): \(error)") }
            }
        }
    }

    func testRequestBuildingAddsV1PrefixHeadersAndEncodesPath() throws {
        let request = try client().makeRequest("GET", "secret/metadata/team a/x?y#z/", query: [URLQueryItem(name: "list", value: "true")])
        XCTAssertEqual(request.url?.absoluteString,
                       "https://vault.example.test:8200/v1/secret/metadata/team%20a/x%3Fy%23z/?list=true")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Vault-Token"), "s.test-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Vault-Request"), "true")
        XCTAssertEqual(request.httpMethod, "GET")
    }

    func testAddressWithPathPrefixIsPreserved() throws {
        let client = try VaultClient(addressString: "https://proxy.example.test/vault/", token: "t", session: .shared)
        let request = try client.makeRequest("GET", "sys/health", authenticated: false)
        XCTAssertEqual(request.url?.absoluteString, "https://proxy.example.test/vault/v1/sys/health")
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Vault-Token"))
    }

    func testAuthenticatedRequestWithoutTokenThrows() throws {
        XCTAssertThrowsError(try client(token: nil).makeRequest("GET", "auth/token/lookup-self")) { error in
            XCTAssertEqual(error as? VaultError, .notSignedIn)
        }
    }

    func testKVPaths() {
        XCTAssertEqual(VaultClient.listPath(mount: kv2, path: ""), "secret/metadata/")
        XCTAssertEqual(VaultClient.listPath(mount: kv2, path: "apps/"), "secret/metadata/apps/")
        XCTAssertEqual(VaultClient.readPath(mount: kv2, path: "/apps/db"), "secret/data/apps/db")
        XCTAssertEqual(VaultClient.listPath(mount: kv1, path: "apps/"), "legacy/apps/")
        XCTAssertEqual(VaultClient.readPath(mount: kv1, path: "apps/db"), "legacy/apps/db")
    }

    // MARK: Endpoints

    func testHealthDecodesAndSendsNoToken() async throws {
        StubURLProtocol.install { _ in
            .init(body: #"{"initialized":true,"sealed":false,"standby":true,"version":"1.19.5","cluster_name":"c1"}"#)
        }
        let health = try await client().health()
        XCTAssertEqual(health, HealthStatus(initialized: true, sealed: false, standby: true, version: "1.19.5", clusterName: "c1"))
        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Vault-Token"))
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertTrue(query.contains(URLQueryItem(name: "standbyok", value: "true")))
        XCTAssertTrue(query.contains(URLQueryItem(name: "sealedcode", value: "200")))
    }

    func testUserpassLogin() async throws {
        StubURLProtocol.install { _ in
            .init(body: #"{"auth":{"client_token":"hvs.NEW","policies":["default","dev"],"lease_duration":3600,"renewable":true}}"#)
        }
        let auth = try await client(token: nil).loginUserpass(username: "ce sar", password: "p@ss\"word", mount: "/corp-userpass/")
        XCTAssertEqual(auth.clientToken, "hvs.NEW")
        XCTAssertEqual(auth.policies, ["default", "dev"])
        XCTAssertEqual(auth.leaseDuration, 3600)

        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path(percentEncoded: true), "/v1/auth/corp-userpass/login/ce%20sar")
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Vault-Token"))
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String]
        XCTAssertEqual(body, ["password": "p@ss\"word"])
    }

    func testUserpassLoginDefaultsMount() async throws {
        StubURLProtocol.install { _ in .init(body: #"{"auth":{"client_token":"t"}}"#) }
        _ = try await client(token: nil).loginUserpass(username: "u", password: "p", mount: "")
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.path(), "/v1/auth/userpass/login/u")
    }

    func testLoginFailureSurfacesVaultErrors() async throws {
        StubURLProtocol.install { _ in .init(status: 400, body: #"{"errors":["invalid username or password"]}"#) }
        do {
            _ = try await client(token: nil).loginUserpass(username: "u", password: "wrong")
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? VaultError, .http(status: 400, messages: ["invalid username or password"]))
        }
    }

    func testLookupSelf() async throws {
        StubURLProtocol.install { _ in
            .init(body: #"{"data":{"display_name":"userpass-cesar","policies":["default"],"ttl":2764,"entity_id":"e-1"}}"#)
        }
        let info = try await client().lookupSelf()
        XCTAssertEqual(info, TokenInfo(displayName: "userpass-cesar", policies: ["default"], ttl: 2764, entityId: "e-1"))
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.path(), "/v1/auth/token/lookup-self")
    }

    func testListKVMountsFiltersAndDetectsVersion() async throws {
        StubURLProtocol.install { _ in
            .init(body: """
            {"data":{"auth":{"token/":{"type":"token"}},"secret":{
              "secret/":{"type":"kv","description":"key/value secret storage","options":{"version":"2"}},
              "legacy/":{"type":"kv","description":"","options":null},
              "old/":{"type":"generic","description":"generic"},
              "cubbyhole/":{"type":"cubbyhole","description":"per-token"},
              "pki/":{"type":"pki","description":""}
            }}}
            """)
        }
        let mounts = try await client().listKVMounts()
        XCTAssertEqual(mounts, [
            KVMount(path: "legacy/", version: 1),
            KVMount(path: "old/", version: 1, description: "generic"),
            KVMount(path: "secret/", version: 2, description: "key/value secret storage"),
        ])
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.path(), "/v1/sys/internal/ui/mounts")
    }

    func testPermissionDeniedMapsTo403Error() async throws {
        StubURLProtocol.install { _ in .init(status: 403, body: #"{"errors":["permission denied"]}"#) }
        do {
            _ = try await client().listKVMounts()
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? VaultError, .permissionDenied(["permission denied"]))
        }
    }

    func testListKV2UsesMetadataPathAndListQuery() async throws {
        StubURLProtocol.install { _ in .init(body: #"{"data":{"keys":["apps/","github-token","db"]}}"#) }
        let keys = try await client().list(mount: kv2, path: "team/")
        XCTAssertEqual(keys, ["apps/", "github-token", "db"])
        let url = try XCTUnwrap(StubURLProtocol.requests.first?.url)
        XCTAssertEqual(url.path(), "/v1/secret/metadata/team/")
        XCTAssertEqual(url.query(), "list=true")
    }

    func testListKV1UsesMountPath() async throws {
        StubURLProtocol.install { _ in .init(body: #"{"data":{"keys":["a"]}}"#) }
        _ = try await client().list(mount: kv1)
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.path(), "/v1/legacy/")
    }

    func testListNotFoundIsEmpty() async throws {
        StubURLProtocol.install { _ in .init(status: 404, body: #"{"errors":[]}"#) }
        let keys = try await client().list(mount: kv2, path: "empty/")
        XCTAssertEqual(keys, [])
    }

    func testReadKV2() async throws {
        StubURLProtocol.install { _ in
            .init(body: """
            {"data":{"data":{"username":"admin","password":"hunter2","port":5432,"tls":true,"extra":{"a":[1,"b"]}},
             "metadata":{"version":3,"created_time":"2026-11-01T00:00:00Z","deletion_time":"","destroyed":false}}}
            """)
        }
        let secret = try await client().read(mount: kv2, path: "apps/db")
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.path(), "/v1/secret/data/apps/db")
        XCTAssertEqual(secret.sortedFieldNames, ["extra", "password", "port", "tls", "username"])
        XCTAssertEqual(secret.fields["password"]?.displayString, "hunter2")
        XCTAssertEqual(secret.fields["port"]?.displayString, "5432")
        XCTAssertEqual(secret.fields["tls"]?.displayString, "true")
        XCTAssertEqual(secret.fields["extra"]?.displayString, #"{"a":[1,"b"]}"#)
        XCTAssertEqual(secret.version, 3)
        XCTAssertFalse(secret.isDeleted)
    }

    func testReadKV2DeletedVersion() async throws {
        StubURLProtocol.install { _ in
            .init(body: #"{"data":{"data":null,"metadata":{"version":4,"deletion_time":"2026-11-02T00:00:00Z","destroyed":false}}}"#)
        }
        let secret = try await client().read(mount: kv2, path: "gone")
        XCTAssertTrue(secret.isDeleted)
        XCTAssertTrue(secret.fields.isEmpty)
    }

    func testReadKV1() async throws {
        StubURLProtocol.install { _ in .init(body: #"{"data":{"api_key":"abc"},"lease_duration":2764800}"#) }
        let secret = try await client().read(mount: kv1, path: "svc")
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.path(), "/v1/legacy/svc")
        XCTAssertEqual(secret.fields, ["api_key": .string("abc")])
        XCTAssertNil(secret.version)
    }

    func testDecodingErrorDoesNotLeakBody() async throws {
        StubURLProtocol.install { _ in .init(body: #"{"data":{"unexpected":"super-secret-value"}}"#) }
        do {
            _ = try await client().list(mount: kv2)
            XCTFail("expected error")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("super-secret-value"))
            XCTAssertFalse(String(describing: error).contains("super-secret-value"))
        }
    }
}
