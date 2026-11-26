import AppKit
import Foundation
import Observation
import VaultKit

/// A folder in a KV mount: `path` is empty for the mount root, otherwise ends with `/`.
struct FolderRef: Hashable, Sendable {
    let mount: KVMount
    let path: String

    var name: String {
        path.isEmpty ? mount.displayName : String(path.dropLast().split(separator: "/").last ?? "")
    }
}

/// A secret within a folder.
struct SecretRef: Hashable, Sendable {
    let folder: FolderRef
    let key: String
    var fullPath: String { folder.path + key }
}

@MainActor
@Observable
final class AppModel {
    static let defaultAddress = ""

    enum Phase: Equatable {
        case restoring
        case signedOut
        case signedIn
    }

    private(set) var phase: Phase = .restoring
    private(set) var servers: ServerList
    private(set) var identity: TokenInfo?
    private(set) var mounts: [KVMount] = []
    /// True when mounts could not be listed and the default `secret/` mount is assumed.
    private(set) var usingFallbackMount = false
    private(set) var listings: [FolderRef: [String]] = [:]
    private(set) var secret: Secret?
    private(set) var isLoadingSecret = false

    var selectedFolder: FolderRef? {
        didSet {
            guard selectedFolder != oldValue else { return }
            selectedSecret = nil
            if let selectedFolder { Task { await loadListing(selectedFolder) } }
        }
    }

    var selectedSecret: SecretRef? {
        didSet {
            guard selectedSecret != oldValue else { return }
            secret = nil
            if let selectedSecret { Task { await loadSecret(selectedSecret) } }
        }
    }

    var errorMessage: String?
    var showSignIn = false

    private let store: ServerStore
    private let keychain: KeychainStore
    private var client: VaultClient?

    init(store: ServerStore = ServerStore(), keychain: KeychainStore = KeychainStore()) {
        self.store = store
        self.keychain = keychain
        self.servers = store.load()
    }

    var activeServer: ServerConfig? { servers.active }

    /// The config the sign-in sheet starts from.
    var draftServer: ServerConfig {
        activeServer ?? ServerConfig(address: Self.defaultAddress)
    }

    // MARK: - Session

    /// On launch: reuse a token from the Keychain if it is still valid.
    func restore() async {
        guard phase == .restoring else { return }
        guard let server = activeServer,
              let token = try? keychain.token(account: server.keychainAccount),
              let client = try? makeClient(for: server, token: token) else {
            phase = .signedOut
            showSignIn = true
            return
        }
        do {
            let info = try await client.lookupSelf()
            await finishSignIn(client: client, identity: info)
        } catch {
            try? keychain.deleteToken(account: server.keychainAccount)
            phase = .signedOut
            showSignIn = true
        }
    }

    /// Checks the server without credentials.
    func testConnection(_ server: ServerConfig) async throws -> HealthStatus {
        try await makeClient(for: server, token: nil).health()
    }

    /// Signs in with the server's selected method, then stores the token in the Keychain.
    /// `secret` is the password / personal access token / Vault token; unused for OIDC.
    func signIn(server: ServerConfig, secret: String) async throws {
        let anonymous = try makeClient(for: server, token: nil)
        let method = server.authMethod
        let mount = server.mount(for: method)
        let trimmedSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let token: String
        switch method {
        case .oidc:
            token = try await OIDCLogin.run(
                client: anonymous,
                mount: mount,
                role: server.oidcRole.trimmingCharacters(in: .whitespaces),
                openURL: { url in await MainActor.run { NSWorkspace.shared.open(url) } }
            ).clientToken
        case .userpass:
            token = try await anonymous.loginUserpass(username: server.username(for: .userpass), password: secret,
                                                      mount: mount).clientToken
        case .ldap:
            token = try await anonymous.loginLDAP(username: server.username(for: .ldap), password: secret,
                                                  mount: mount).clientToken
        case .github:
            token = try await anonymous.loginGitHub(personalAccessToken: trimmedSecret, mount: mount).clientToken
        case .token:
            token = trimmedSecret
        }
        let client = anonymous.withToken(token)
        let info = try await client.lookupSelf()

        if let previous = activeServer, previous.id != server.id {
            try? keychain.deleteToken(account: previous.keychainAccount)
        }
        try keychain.saveToken(token, account: server.keychainAccount)
        servers.upsertAndActivate(server)
        store.save(servers)
        await finishSignIn(client: client, identity: info)
    }

    func signOut() {
        if let server = activeServer {
            do {
                try keychain.deleteToken(account: server.keychainAccount)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        client = nil
        identity = nil
        mounts = []
        listings = [:]
        selectedFolder = nil
        secret = nil
        phase = .signedOut
        showSignIn = true
    }

    private func finishSignIn(client: VaultClient, identity: TokenInfo) async {
        self.client = client
        self.identity = identity
        phase = .signedIn
        showSignIn = false
        await reloadMounts()
    }

    private func makeClient(for server: ServerConfig, token: String?) throws -> VaultClient {
        let session = VaultClient.makeSession(caCertificates: server.caCertificates())
        return try VaultClient(addressString: server.address, token: token, session: session)
    }

    // MARK: - Browsing

    func reloadMounts() async {
        guard let client else { return }
        listings = [:]
        do {
            mounts = try await client.listKVMounts()
            usingFallbackMount = false
        } catch VaultError.permissionDenied {
            mounts = [KVMount(path: "secret/", version: 2)]
            usingFallbackMount = true
        } catch {
            errorMessage = error.localizedDescription
        }
        if let current = selectedFolder, mounts.contains(current.mount) {
            await loadListing(current)
        } else {
            selectedFolder = mounts.first.map { FolderRef(mount: $0, path: "") }
        }
    }

    func refresh() async {
        await reloadMounts()
        if let selectedSecret { await loadSecret(selectedSecret) }
    }

    @discardableResult
    func loadListing(_ folder: FolderRef) async -> [String] {
        guard let client else { return [] }
        do {
            let keys = try await client.list(mount: folder.mount, path: folder.path).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            listings[folder] = keys
            return keys
        } catch is CancellationError {
            return listings[folder] ?? []
        } catch {
            listings[folder] = []
            errorMessage = error.localizedDescription
            return []
        }
    }

    func subfolders(of folder: FolderRef) -> [FolderRef]? {
        listings[folder].map { keys in
            keys.filter { $0.hasSuffix("/") }.map { FolderRef(mount: folder.mount, path: folder.path + $0) }
        }
    }

    func secretKeys(in folder: FolderRef) -> [String]? {
        listings[folder]?.filter { !$0.hasSuffix("/") }
    }

    private func loadSecret(_ ref: SecretRef) async {
        guard let client else { return }
        isLoadingSecret = true
        defer { isLoadingSecret = false }
        do {
            let result = try await client.read(mount: ref.folder.mount, path: ref.fullPath)
            if selectedSecret == ref { secret = result }
        } catch is CancellationError {
        } catch {
            if selectedSecret == ref { errorMessage = error.localizedDescription }
        }
    }

    // MARK: - Clipboard

    private var clipboardClearTask: Task<Void, Never>?

    /// Copies a value and clears the clipboard after 60 s if it still holds that value.
    func copyToClipboard(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        let changeCount = pasteboard.changeCount
        clipboardClearTask?.cancel()
        clipboardClearTask = Task {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled, NSPasteboard.general.changeCount == changeCount else { return }
            NSPasteboard.general.clearContents()
        }
    }
}
