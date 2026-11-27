import Foundation
@testable import VaultKit

/// Test wrapper: serves a `DemoVault` (in-memory KV v2) through `StubURLProtocol`.
final class FakeKV: @unchecked Sendable {
    let vault: DemoVault

    init(metadataMerges: Bool = false) {
        vault = DemoVault(metadataMerges: metadataMerges)
    }

    func install() {
        let vault = self.vault
        StubURLProtocol.install { request in
            let response = vault.respond(to: request)
            return .init(status: response.status, body: String(decoding: response.body, as: UTF8.self))
        }
    }

    func entry(_ path: String) -> DemoVault.Entry? { vault.entry(path) }
    var paths: [String] { vault.paths }

    func seed(_ path: String, _ data: [String: JSONValue], custom: [String: String] = [:]) {
        vault.seed(path, data, custom: custom)
    }
}
