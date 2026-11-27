import AppKit
import CryptoTokenKit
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

/// What the sidebar shows.
enum SidebarItem: Hashable {
    /// Every item in the save folder that is not in the Recycle Bin.
    case allItems
    case type(ItemType)
    case recycleBin
    /// Any folder of any KV mount.
    case folder(FolderRef)
}

@MainActor
@Observable
final class AppModel {
    static let defaultAddress = ""

    enum Phase: Equatable {
        case restoring
        case signedOut
        case signedIn
        /// Signed in, but nothing is loaded until the user unlocks with Touch ID / Mac password.
        case locked
    }

    private(set) var phase: Phase = .restoring
    private(set) var servers: ServerList
    private(set) var identity: TokenInfo?
    private(set) var mounts: [KVMount] = []
    /// True when mounts could not be listed and the default `secret/` mount is assumed.
    private(set) var usingFallbackMount = false
    /// Raw key listings (folders end with `/`), for the sidebar tree.
    private(set) var listings: [FolderRef: [String]] = [:]
    /// Item summaries (metadata only) per folder.
    private(set) var items: [FolderRef: [ItemSummary]] = [:]
    private(set) var loadingFolders: Set<FolderRef> = []
    /// The selected item's data (current version).
    private(set) var secret: Secret?
    private(set) var isLoadingSecret = false

    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            settingsStore.save(settings)
            if !applyingRemoteSync && !isDemo { sync.noteLocalSettingsChange(settings) }
            if settings.quickSearchShortcut != oldValue.quickSearchShortcut
                || settings.quickSearchEnabled != oldValue.quickSearchEnabled {
                updateHotKey()
            }
        }
    }

    /// iCloud key-value sync of settings and server profiles (no secrets), when this build allows it.
    let sync = SyncController()
    private var applyingRemoteSync = false

    /// Why the quick search shortcut could not be registered, if it could not.
    private(set) var hotKeyError: String?
    private var hotKey: GlobalHotKey?
    private var quickSearch: QuickSearchController?

    var sidebarSelection: SidebarItem? = .allItems {
        didSet {
            guard sidebarSelection != oldValue else { return }
            selectedItemID = nil
            Task { await loadCurrentFolder() }
        }
    }

    var selectedItemID: ItemSummary.ID? {
        didSet {
            guard selectedItemID != oldValue else { return }
            secret = nil
            if let item = selectedItem { Task { await loadSecret(item) } }
        }
    }

    var errorMessage: String?
    var showSignIn = false
    /// Shown on the lock screen after a failed unlock.
    var unlockError: String?
    private(set) var isUnlocking = false

    let authenticator: any UserAuthenticator

    // MARK: YubiKey (device-local: the enrolment lives in this Mac's Keychain and is never synced)
    private static let unlockMethodKey = "unlock.method.v1"
    let yubiKey: YubiKeyUnlocker
    private(set) var yubiKeyEnrolment: YubiKeyEnrolment?
    /// The enrolled YubiKey is inserted (updated when smart cards come and go).
    private(set) var enrolledYubiKeyPresent = false
    /// The card is waiting for a touch.
    private(set) var waitingForYubiKeyTouch = false
    private var tokenWatcher: TKTokenWatcher?

    var unlockMethod: UnlockMethod {
        didSet { UserDefaults.standard.set(unlockMethod.rawValue, forKey: Self.unlockMethodKey) }
    }

    var unlockFactors: [UnlockPolicy.Factor] {
        UnlockPolicy.factors(for: unlockMethod, yubiKeyEnrolled: yubiKeyEnrolment != nil)
    }
    private var lockMonitor: LockMonitor?

    private let store: ServerStore
    private let settingsStore: SettingsStore
    private let keychain: KeychainStore
    private var client: VaultClient?

    init(store: ServerStore = ServerStore(), settingsStore: SettingsStore = SettingsStore(),
         keychain: KeychainStore = KeychainStore(), authenticator: any UserAuthenticator = DeviceOwnerAuthenticator(),
         isDemo: Bool = false) {
        self.isDemo = isDemo
        // Demo mode passes its own Keychain service, so a real enrolment is never touched.
        yubiKey = YubiKeyUnlocker(store: KeychainEnrolmentStore(keychain: keychain))
        unlockMethod = isDemo ? .touchID
            : UserDefaults.standard.string(forKey: Self.unlockMethodKey).flatMap(UnlockMethod.init(rawValue:)) ?? .touchID
        self.store = store
        self.settingsStore = settingsStore
        self.keychain = keychain
        self.authenticator = authenticator
        servers = store.load()
        settings = settingsStore.load()
    }

    var activeServer: ServerConfig? { servers.active }

    /// The config the sign-in sheet starts from.
    var draftServer: ServerConfig {
        activeServer ?? ServerConfig(address: Self.defaultAddress)
    }

    private var service: ItemService? { client.map(ItemService.init(client:)) }

    // MARK: - Session

    /// DEBUG demo mode (`-demo YES`): sample data from an in-memory vault, no Keychain, no iCloud, no lock.
    let isDemo: Bool

    /// On launch: lock if a session exists (and unlock is required), otherwise reuse the saved token.
    func restore() async {
        guard phase == .restoring else { return }
        #if DEBUG
        if isDemo {
            await startDemo()
            return
        }
        #endif
        startLockMonitor()
        startServices()
        startTokenWatcher()
        if let server = activeServer, (try? keychain.hasToken(account: server.keychainAccount)) == true,
           AutoLockPolicy.shouldLock(.launch, settings: settings) {
            phase = .locked
            return
        }
        await restoreSession()
    }

    /// Global shortcut + quick search panel, set up once at launch.
    func startServices() {
        guard hotKey == nil else { return }
        hotKey = GlobalHotKey()
        quickSearch = QuickSearchController(model: self)
        updateHotKey()
        sync.start(currentSettings: { [unowned self] in settings },
                   currentServers: { [unowned self] in servers.servers },
                   apply: { [weak self] settings, servers in self?.applyRemote(settings: settings, servers: servers) })
    }

    /// Applies newer settings / server profiles from another Mac. The active server stays this Mac's choice.
    private func applyRemote(settings remoteSettings: AppSettings?, servers remoteServers: [ServerConfig]?) {
        applyingRemoteSync = true
        defer { applyingRemoteSync = false }
        if let remoteSettings { settings = remoteSettings }
        if let remoteServers {
            var merged = remoteServers
            if let active = activeServer, !merged.contains(where: { $0.id == active.id }) {
                merged.append(active)
            }
            servers = ServerList(servers: merged, activeID: servers.activeID)
            store.save(servers)
        }
    }

    private func updateHotKey() {
        guard let hotKey else { return }
        if settings.quickSearchEnabled {
            hotKeyError = hotKey.register(settings.quickSearchShortcut) { [weak self] in self?.toggleQuickSearch() }
        } else {
            hotKey.unregister()
            hotKeyError = nil
        }
    }

    func toggleQuickSearch() {
        quickSearch?.toggle()
    }

    func showQuickSearch() {
        quickSearch?.show()
    }

    /// Makes sure the save folder is loaded when the panel opens.
    func quickSearchDidShow() {
        guard phase == .signedIn, items[saveFolder] == nil else { return }
        Task { await loadItems(saveFolder) }
    }

    func quickSearchResults(_ query: String) -> [ItemSummary] {
        QuickSearch.rank(items[saveFolder] ?? [], query: query)
    }

    /// Reads `item` and copies its password-like (or username-like) field. Returns what was copied.
    func quickCopy(_ which: QuickCopy, from item: ItemSummary) async -> String? {
        guard let service else { return nil }
        do {
            let secret = try await service.read(item)
            guard let (label, value) = QuickSearch.value(in: secret, type: item.type, wantSecret: which == .secret) else {
                errorMessage = "“\(item.title)” has no \(which == .secret ? "password" : "username") to copy."
                return nil
            }
            copyToClipboard(value)
            return label
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Reads the saved token and checks it with Vault.
    private func restoreSession() async {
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
        sync.noteLocalServersChange(servers.servers)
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
        clearSession()
        phase = .signedOut
        showSignIn = true
    }

    // MARK: - Lock

    private func startLockMonitor() {
        guard lockMonitor == nil else { return }
        let monitor = LockMonitor { [weak self] trigger in self?.handleLockTrigger(trigger) }
        monitor.start()
        lockMonitor = monitor
    }

    var canLock: Bool { phase == .signedIn && settings.requireUnlock }

    func handleLockTrigger(_ trigger: LockTrigger) {
        guard phase == .signedIn, AutoLockPolicy.shouldLock(trigger, settings: settings) else { return }
        if trigger == .idle,
           !AutoLockPolicy.isIdleTimeoutReached(idleSeconds: LockMonitor.systemIdleSeconds, settings: settings) {
            return
        }
        lockNow()
    }

    /// Drops the Vault client, token and everything loaded from Vault. The token stays in the Keychain.
    func lockNow() {
        guard phase == .signedIn else { return }
        clearSession()
        showSignIn = false
        unlockError = nil
        phase = .locked
    }

    /// Unlocks with `factor`, or the best available one. Fails closed: no allowed factor, no unlock.
    func unlock(using factor: UnlockPolicy.Factor? = nil) async {
        guard phase == .locked, !isUnlocking else { return }
        refreshYubiKeyState()
        let available = unlockFactors
        let chosen = factor ?? UnlockPolicy.automaticFactor(for: unlockMethod, yubiKeyEnrolled: yubiKeyEnrolment != nil,
                                                            enrolledCardPresent: enrolledYubiKeyPresent)
        guard let chosen, available.contains(chosen) else {
            unlockError = YubiKeyError.notEnrolled.localizedDescription
                + " Or sign out and sign in again to reset iVaulted on this Mac."
            return
        }
        isUnlocking = true
        defer {
            isUnlocking = false
            waitingForYubiKeyTouch = false
        }
        unlockError = nil
        do {
            switch chosen {
            case .touchID:
                try await authenticator.authenticate(reason: "unlock your Vault items")
            case .yubiKey:
                waitingForYubiKeyTouch = true
                let unlocker = yubiKey
                try await Task.detached(priority: .userInitiated) { try unlocker.verify() }.value
            }
        } catch is CancellationError {
            return
        } catch {
            unlockError = error.localizedDescription
            return
        }
        phase = .restoring
        await restoreSession()
    }

    // MARK: - YubiKey enrolment

    /// Re-reads the enrolment and whether the enrolled key is inserted (no card operation).
    func refreshYubiKeyState() {
        yubiKeyEnrolment = yubiKey.enrolment()
        enrolledYubiKeyPresent = yubiKeyEnrolment != nil && yubiKey.isEnrolledKeyPresent()
        if yubiKeyEnrolment == nil && unlockMethod == .yubiKey { unlockMethod = .touchID }
    }

    /// Watches smart card insertion/removal so the lock screen and Settings stay current.
    func startTokenWatcher() {
        guard tokenWatcher == nil else { return }
        let watcher = TKTokenWatcher()
        watcher.setInsertionHandler { [weak self, weak watcher] tokenID in
            Task { @MainActor in
                self?.refreshYubiKeyState()
                watcher?.addRemovalHandler({ _ in
                    Task { @MainActor in self?.refreshYubiKeyState() }
                }, forTokenID: tokenID)
            }
        }
        tokenWatcher = watcher
        refreshYubiKeyState()
    }

    /// Enrols the inserted YubiKey (needs a touch to confirm). Throws a readable error.
    func enrolYubiKey() async throws {
        waitingForYubiKeyTouch = true
        defer { waitingForYubiKeyTouch = false }
        let unlocker = yubiKey
        _ = try await Task.detached(priority: .userInitiated) { try unlocker.enrol() }.value
        refreshYubiKeyState()
    }

    func removeYubiKey() throws {
        try yubiKey.removeEnrolment()
        if unlockMethod != .touchID { unlockMethod = .touchID }
        refreshYubiKeyState()
    }

    /// Forgets everything loaded from Vault (used by sign out and lock).
    func clearSession(keepClient: Bool = false) {
        if !keepClient {
            client = nil
            identity = nil
        }
        mounts = []
        listings = [:]
        items = [:]
        selectedItemID = nil
        secret = nil
    }

    private func finishSignIn(client: VaultClient, identity: TokenInfo) async {
        self.client = client
        self.identity = identity
        phase = .signedIn
        showSignIn = false
        await reloadMounts()
        await pruneRecycleBin()
    }

    private func makeClient(for server: ServerConfig, token: String?) throws -> VaultClient {
        let session = VaultClient.makeSession(caCertificates: server.caCertificates())
        return try VaultClient(addressString: server.address, token: token, session: session)
    }

    // MARK: - Folders

    /// Where new items are saved (from Settings).
    var saveFolder: FolderRef {
        let mountPath = settings.normalizedSaveMount
        let mount = mounts.first { $0.path == mountPath } ?? KVMount(path: mountPath, version: 2)
        return FolderRef(mount: mount, path: settings.normalizedSaveFolder)
    }

    /// The folder whose items the list shows for the current sidebar selection.
    var currentFolder: FolderRef? {
        switch sidebarSelection {
        case .allItems, .type, .recycleBin: return saveFolder
        case .folder(let folder): return folder
        case nil: return nil
        }
    }

    /// Items for the current sidebar selection (unfiltered by search), or `nil` while loading.
    var currentItems: [ItemSummary]? {
        guard let folder = currentFolder, let all = items[folder] else { return nil }
        switch sidebarSelection {
        case .allItems: return all.filter { !$0.isInRecycleBin }
        case .type(let type): return all.filter { !$0.isInRecycleBin && $0.type == type }
        case .recycleBin: return all.filter(\.isInRecycleBin)
        case .folder: return all
        case nil: return nil
        }
    }

    var selectedItem: ItemSummary? {
        guard let selectedItemID, let folder = currentFolder else { return nil }
        return items[folder]?.first { $0.id == selectedItemID }
    }

    var recycleBinCount: Int {
        items[saveFolder]?.filter(\.isInRecycleBin).count ?? 0
    }

    func count(of type: ItemType) -> Int {
        items[saveFolder]?.filter { !$0.isInRecycleBin && $0.type == type }.count ?? 0
    }

    func reloadMounts() async {
        guard let client else { return }
        listings = [:]
        items = [:]
        do {
            mounts = try await client.listKVMounts()
            usingFallbackMount = false
        } catch VaultError.permissionDenied {
            mounts = [KVMount(path: "secret/", version: 2)]
            usingFallbackMount = true
        } catch {
            errorMessage = error.localizedDescription
        }
        if case .folder(let folder) = sidebarSelection, !mounts.contains(folder.mount) {
            sidebarSelection = .allItems
        }
        await loadItems(saveFolder)
        await loadCurrentFolder()
    }

    func refresh() async {
        await reloadMounts()
        if let item = selectedItem { await loadSecret(item) }
    }

    func loadCurrentFolder() async {
        guard let folder = currentFolder else { return }
        await loadItems(folder)
    }

    /// Loads item summaries (metadata only) for `folder`.
    func loadItems(_ folder: FolderRef) async {
        guard let service, !loadingFolders.contains(folder) else { return }
        loadingFolders.insert(folder)
        defer { loadingFolders.remove(folder) }
        do {
            let summaries = try await service.summaries(mount: folder.mount, folder: folder.path)
            items[folder] = summaries.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        } catch is CancellationError {
        } catch {
            items[folder] = []
            errorMessage = error.localizedDescription
        }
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

    private func loadSecret(_ item: ItemSummary) async {
        guard let service else { return }
        if item.isCurrentVersionDeleted {
            secret = nil
            return
        }
        isLoadingSecret = true
        defer { isLoadingSecret = false }
        do {
            let result = try await service.read(item)
            if selectedItemID == item.id { secret = result }
        } catch is CancellationError {
        } catch {
            if selectedItemID == item.id { errorMessage = error.localizedDescription }
        }
    }

    // MARK: - Item actions

    private func requireService() throws -> ItemService {
        guard let service else { throw VaultError.notSignedIn }
        return service
    }

    /// Reloads the folders an item lives in and keeps it selected.
    private func didChange(_ summary: ItemSummary?, in folder: FolderRef) async {
        await loadItems(folder)
        if let current = currentFolder, current != folder {
            await loadItems(current)
        }
        if let summary {
            selectedItemID = nil
            selectedItemID = summary.id
        }
    }

    private func folder(of item: ItemSummary) -> FolderRef {
        let parent = item.path.split(separator: "/").dropLast().joined(separator: "/")
        let mount = mounts.first { $0.path == item.mount.path } ?? item.mount
        return FolderRef(mount: mount, path: parent.isEmpty ? "" : parent + "/")
    }

    func createItem(_ draft: ItemDraft) async throws {
        let folder = saveFolder
        let summary = try await requireService().create(draft, mount: folder.mount, folder: folder.path)
        if case .folder = sidebarSelection { sidebarSelection = .allItems }
        if case .recycleBin = sidebarSelection { sidebarSelection = .allItems }
        await didChange(summary, in: folder)
        listings[folder] = nil
    }

    func updateItem(_ item: ItemSummary, with draft: ItemDraft) async throws {
        let summary = try await requireService().update(item, with: draft)
        await didChange(summary, in: folder(of: item))
    }

    func moveToRecycleBin(_ item: ItemSummary) async {
        do {
            try await requireService().moveToRecycleBin(item)
            selectedItemID = nil
            await didChange(nil, in: folder(of: item))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restoreFromRecycleBin(_ item: ItemSummary) async {
        do {
            try await requireService().restoreFromRecycleBin(item)
            selectedItemID = nil
            await didChange(nil, in: folder(of: item))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deletePermanently(_ item: ItemSummary) async {
        do {
            try await requireService().deletePermanently(item)
            selectedItemID = nil
            let folder = folder(of: item)
            listings[folder] = nil
            await didChange(nil, in: folder)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func versions(of item: ItemSummary) async throws -> [SecretVersion] {
        try await requireService().versions(item)
    }

    func read(_ item: ItemSummary, version: Int) async throws -> Secret {
        try await requireService().read(item, version: version)
    }

    func restoreVersion(_ item: ItemSummary, version: Int) async throws {
        let summary = try await requireService().restoreVersion(item, version: version)
        await didChange(summary, in: folder(of: item))
    }

    /// Permanently deletes Recycle Bin items older than the configured retention.
    func pruneRecycleBin() async {
        guard let service, settings.recycleBinRetentionDays > 0 else { return }
        let folder = saveFolder
        do {
            let pruned = try await service.pruneRecycleBin(mount: folder.mount, folder: folder.path,
                                                           olderThanDays: settings.recycleBinRetentionDays)
            if !pruned.isEmpty { await loadItems(folder) }
        } catch VaultError.notFound {
        } catch {
            // Pruning is best effort; the Recycle Bin still works without it.
        }
    }

    // MARK: - Clipboard

    private var clipboardClearTask: Task<Void, Never>?

    /// Copies a value and clears the clipboard after the configured delay if it still holds that value.
    func copyToClipboard(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
        // Ask clipboard managers not to keep a history entry of the secret.
        pasteboard.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let changeCount = pasteboard.changeCount
        let delay = max(settings.clipboardClearSeconds, 5)
        clipboardClearTask?.cancel()
        clipboardClearTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, NSPasteboard.general.changeCount == changeCount else { return }
            NSPasteboard.general.clearContents()
        }
    }
}

#if DEBUG
extension AppModel {
    /// A model for demo mode: its own preferences domain and Keychain service, so nothing real is touched.
    static func makeForLaunch() -> AppModel {
        guard UserDefaults.standard.bool(forKey: "demo"), let defaults = UserDefaults(suiteName: "com.ivaulted.demo") else {
            return AppModel()
        }
        defaults.removePersistentDomain(forName: "com.ivaulted.demo")
        return AppModel(store: ServerStore(defaults: defaults), settingsStore: SettingsStore(defaults: defaults),
                        keychain: KeychainStore(service: "com.ivaulted.demo"), isDemo: true)
    }

    fileprivate func startDemo() async {
        hotKey = GlobalHotKey()
        quickSearch = QuickSearchController(model: self)
        updateHotKey()
        let vault = DemoVault.sample()
        guard let client = try? VaultClient(addressString: "https://vault.demo.invalid:8200", token: "demo",
                                            session: DemoVault.session(for: vault)),
              let identity = try? await client.lookupSelf() else { return }
        servers = ServerList(servers: [ServerConfig(name: "Demo Vault", address: "https://vault.demo.invalid:8200")])
        servers.activeID = servers.servers.first?.id
        await finishSignIn(client: client, identity: identity)
        let defaults = UserDefaults.standard
        if let section = defaults.string(forKey: "demoSidebar") {
            switch section {
            case "recycle": sidebarSelection = .recycleBin
            case let raw: if let type = ItemType(rawValue: raw) { sidebarSelection = .type(type) }
            }
            await loadCurrentFolder()
        }
        if let title = defaults.string(forKey: "demoSelect") {
            selectedItemID = currentItems?.first { $0.title == title }?.id
        }
        if defaults.bool(forKey: "demoQuickSearch") { showQuickSearch() }
    }

}
#else
extension AppModel {
    static func makeForLaunch() -> AppModel { AppModel() }
}
#endif
