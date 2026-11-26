import XCTest
@testable import VaultKit

/// Opt-in, credential-free check against a real server (only `sys/health`).
/// Run with: TEST_RUNNER_IVAULTED_LIVE_ADDRESS=https://vault:8200 TEST_RUNNER_IVAULTED_LIVE_CA_FILE=/path/ca.pem xcodebuild test …
final class LiveServerTests: XCTestCase {
    func testHealthOverCustomCA() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["IVAULTED_LIVE_ADDRESS"], !address.isEmpty else {
            throw XCTSkip("IVAULTED_LIVE_ADDRESS not set")
        }
        var certificates: [Data] = []
        if let caFile = env["IVAULTED_LIVE_CA_FILE"], !caFile.isEmpty {
            certificates = try Certificates.derCertificates(from: Data(contentsOf: URL(filePath: caFile)))
        }
        let client = try VaultClient(addressString: address, session: VaultClient.makeSession(caCertificates: certificates))
        let health = try await client.health()
        XCTAssertTrue(health.initialized)
        XCTAssertFalse(health.sealed)
        print("Live health: version=\(health.version) sealed=\(health.sealed) standby=\(health.standby.map(String.init(describing:)) ?? "nil")")

        if !certificates.isEmpty {
            // Without the CA the same server must be rejected.
            let untrusted = try VaultClient(addressString: address, session: VaultClient.makeSession())
            do {
                _ = try await untrusted.health()
                XCTFail("expected TLS failure without the custom CA")
            } catch {
                XCTAssertEqual(error as? VaultError, .untrustedCertificate)
            }
        }
    }
}
