# Worklog

## 2026-11-26 — repo bootstrap

- Environment: macOS 27.2.1 (26B131), Swift 6.4.2, gh 2.103.3 (account `adroiteck`).
  **Xcode is not installed** (only Command Line Tools; SDKs 26, 26.5, 27, 27.2).
- Name: originally "Keyhold"; dropped because two existing password managers use it
  (AnahatM/Keyhold, danielbbarcelos/keyhold). Owner chose "ivault".
  `adroiteck/ivault` is free; `ixieanais/ivault` (self-hosted password manager) exists.
- Location: `apps/iVault` (per `dev/CLAUDE.md`: new projects never at top level).
- Installed XcodeGen 2.49.0 via Homebrew.
- Added README (non-affiliation notice), MIT LICENSE, .gitignore, CLAUDE.md, project.yml,
  and a placeholder NavigationSplitView sidebar/detail app.
- `xcodegen generate`: succeeded.
- `xcodebuild ... build`: **not run successfully** — fails because the active developer
  directory is Command Line Tools. A `swiftc` compile with the CLT SDK also fails:
  `@State`/`#Preview` macro plugins ship only with Xcode.
- GitHub repo: **not created yet** — waiting on a verified build and owner confirmation.

## 2026-11-26 — rename to iVaulted, publish

- Owner decisions: name **iVaulted** (repo `ivaulted`), location `apps/` approved,
  GitHub owner `adroiteck` approved, owner will install Xcode.
- Name check: `gh search repos ivaulted` returned no results; `adroiteck/ivaulted` was free.
- Renamed `apps/iVault` → `apps/iVaulted`, target/product/App struct → iVaulted,
  bundle id → `com.ivaulted.app`. Regenerated with XcodeGen.
- Earlier entry above refers to the previous name "iVault" (kept for history).
- Build was pending Xcode install (resolved in next entry).

## 2026-11-26 — first successful build

- Owner installed Xcode 27.2 (27B52); active developer dir `/Applications/Xcode.app/Contents/Developer`.
- `xcodegen generate` + `xcodebuild -scheme iVaulted -configuration Debug CODE_SIGNING_ALLOWED=NO build`:
  **BUILD SUCCEEDED** (no compiler warnings; one benign AppIntents metadata notice).
- Output `iVaulted.app`: arm64, bundle id `com.ivaulted.app`, LSMinimumSystemVersion 26.0, SDK macosx27.2.
- Launched the app; process started and quit cleanly.

## 2026-11-26 — Vault sign-in and KV browsing

- Server check (no credentials) against the dev Vault: reachable, initialized, unsealed, v1.19.5.
  Its TLS certificate chains to a private CA that macOS does not trust by default, so the app
  gained per-server custom CA support. KV mounts cannot be discovered without a token.
- Built `VaultKit` framework: `VaultClient` (health, userpass login, the lookup-self endpoint,
  `sys/internal/ui/mounts`, KV v1/v2 list + read), `KeychainStore` (service com.ivaulted.app),
  `ServerStore` (multi-server list in UserDefaults, no credentials), per-server custom CA trust
  (`Certificates`, `CustomCATrustDelegate`; system roots stay trusted, hostname still checked).
- App: sign-in sheet (userpass or token, auth mount, CA certificate, Test Connection, Liquid Glass),
  three-column browser (mounts/folders sidebar with lazy loading, filterable secret list, detail
  with masked values, reveal, copy with 60 s clipboard clear), sign out clears the Keychain token,
  falls back to `secret/` if the token cannot list mounts.
- Signing: ad-hoc so the sandbox entitlements (network client, user-selected read-only) apply.
- `xcodebuild test`: **24 tests, 0 failures** (23 stubbed unit tests + 1 opt-in live credential-free
  TLS/health test; it confirmed the dev server verifies with its CA and is rejected without it). `xcodebuild build`: BUILD SUCCEEDED, no warnings.
- App launched; sign-in sheet shows with the address prefilled. Not signed in (owner's step).

## 2026-11-26 — remove internal hostname

- Owner decision: no internal hostnames in the public repo. The sign-in address now starts
  empty (placeholder `https://vault.example.com:8200`); the opt-in live test takes its address
  and CA from `IVAULTED_LIVE_ADDRESS` / `IVAULTED_LIVE_CA_FILE` and skips when unset.
- Saved server settings on existing installs are untouched (they live in UserDefaults, not git).
- The hostname remains in earlier commits; history was not rewritten.

## 2026-11-26 — sign-in methods and OIDC

- Investigated the dev server's auth (read-only, no token): no auth mounts are listed to
  unauthenticated clients; the OIDC mount accepts `http://localhost:8250/oidc/callback`
  (any localhost port) but rejects `127.0.0.1` and custom URL schemes.
- Sign-in sheet: Liquid Glass method picker — OIDC (default), Userpass, LDAP, GitHub, Token.
  Each method has its own mount path under Advanced; the last-used method, mounts, usernames and
  OIDC role are remembered per server (UserDefaults, never secrets). Old saved configs migrate.
- `VaultClient`: `loginLDAP`, `loginGitHub`, `oidcAuthURL`, `oidcCallback`.
- OIDC browser flow (`OIDCLogin`, `LoopbackCallbackServer`): loopback-only listener on 8250 → 8251,
  `auth_url` with a client nonce, browser opened via NSWorkspace, `state` verified before the code
  is exchanged, confirmation page in the browser, 3-minute timeout, Cancel button. Added the
  `network.server` entitlement. Codes, states and tokens are never logged.
- Tests: 43 executed, 0 failures, 1 skipped (env-gated live test). New coverage: each login's
  request shape, auth_url request, empty auth_url, callback exchange, full flow over a real
  loopback listener, state mismatch (code not exchanged), provider error, timeout, cancellation,
  port fallback (simulated and real), loopback-only reachability, settings migration.

## 2026-11-27 — Step 2, phase 1: items, editing, versions, Recycle Bin

- Items live in KV v2 (default `secret/` mount, `logins/` folder; changeable in settings).
  Type, title and website host are stored in `custom_metadata` (`ivaulted-type`, `ivaulted-title`,
  `ivaulted-website`), so lists load from metadata without reading secret values. Keys written by
  other tools are preserved. Secrets without an iVaulted type open in a key/value editor.
- Types: Login, Secure Note, API Key, Card, SSH Key, Identity, each with its own fields; custom fields allowed.
- Create (check-and-set 0, never overwrites), edit (check-and-set on the current version, so a
  concurrent change is reported instead of lost), version history with masked preview and
  "restore as new version".
- Recycle Bin: soft delete (metadata `ivaulted-deleted-at` / `ivaulted-deleted-version` written first,
  then `DELETE data`), restore (undelete), permanent delete (`DELETE metadata`, separate confirmation),
  automatic pruning after 30 days (only items iVaulted deleted). "Not deleted" is an empty value, which
  works whether Vault replaces or merges `custom_metadata` on POST (the docs do not say).
- Copying marks the pasteboard entry as concealed so clipboard managers skip it.
- Tests: 58 executed, 0 failures, 1 skipped (env-gated live test). The lifecycle runs against an
  in-memory KV v2 fake in both custom_metadata modes. No live writes: the owner's session token
  was not used.

## 2026-11-27 — Step 2, phase 2: password generator

- `PasswordGenerator`: passwords (8–64, numbers / symbols / avoid look-alikes; at least one of each
  enabled class, shuffled) and passphrases (3–10 words, separator, capitalize, add a number) from
  `SystemRandomNumberGenerator`. Own 1,959-word list (MIT), checked by tests.
- Strength: exact entropy for generated values; an estimate for typed passwords (character pool,
  discounted for repeats/sequences, common passwords rated very weak).
- UI: generator popover on password fields in the editor ("Use This Password"), strength meter under
  them, and a standalone window (View ▸ Password Generator…, ⇧⌘G). Options persist in settings.
- Tests: 68 executed, 0 failures, 1 skipped (env-gated live test).

## 2026-11-27 — Step 2, phase 3: lock and Touch ID

- iVaulted starts locked when a saved session exists, locks after 5 minutes of system-wide
  inactivity (configurable, 0 = never), on sleep / display sleep / screen lock / user switch
  (configurable), and on demand (⌘L).
- Locking drops the Vault client, the token in memory and everything loaded from Vault; the token
  stays in the Keychain. Unlock uses LocalAuthentication `deviceOwnerAuthentication` (Touch ID,
  falling back to the Mac password), then re-checks the token with Vault.
- Keychain presence check reads attributes only (no token read) while locked.
- Verified: after launch the app showed the lock screen and the system unlock prompt
  (`coreautha` running); no Vault requests before unlocking.
- Tests: 72 executed, 0 failures, 1 skipped (env-gated live test).

## 2026-11-27 — Step 2, phase 4: menu bar, quick search, Settings

- Menu bar item (toggle in Settings): Quick Search, Open iVaulted, Password Generator, Lock/Unlock,
  Settings, Quit. The main window is now a single `Window` scene.
- Global shortcut via Carbon `RegisterEventHotKey` (works in the sandbox, no Accessibility permission),
  default ⌥⌘Space, recordable in Settings. A standalone check confirmed macOS accepts the
  registration (status 0). Note: ⌥⌘Space is also macOS's default "Finder search window" shortcut,
  which may take the key press first; Settings explains how to change either one.
- Quick search panel: floating, non-activating Liquid Glass panel; ranked search over the save
  folder (title, word prefix, website, key; Recycle Bin excluded); ↩ copies the password-like field,
  ⌘↩ the username-like field; works when locked by offering unlock.
- Settings window (⌘,): save mount/folder, Recycle Bin retention, require unlock, auto-lock time,
  lock on sleep, clipboard clear time, menu bar icon, quick search shortcut, generator defaults.
- Tests: 76 executed, 0 failures, 1 skipped (env-gated live test).

## 2026-11-27 — Step 2, phase 5: iCloud sync of settings and server profiles

- `SettingsSync` (last-writer-wins per document, ties go to the remote copy) syncs two documents
  through iCloud key-value storage: settings and server profiles. The active server stays per Mac.
  Never synced: tokens, passwords, secret values (tests pin the exact field lists that may be written).
- iCloud key-value storage needs the `com.apple.developer.ubiquity-kvstore-identifier` entitlement,
  which requires a Team ID and provisioning profile; ad-hoc builds claiming it are killed at launch.
  So the default build does not claim it, and the app checks at runtime whether it is entitled
  (`SecTaskCopyValueForEntitlement`) and signed in to iCloud; Settings ▸ Sync shows the status.
- Signing moved to `Config/Signing.xcconfig` (ad-hoc default). An optional git-ignored
  `Config/Local.xcconfig` (see `.example`) switches to Team signing, hardened runtime and
  `iVaulted-iCloud.entitlements`. Verified with `-showBuildSettings` using a temporary override
  (removed afterwards); the default ad-hoc build's entitlements are unchanged.
- Tests: 82 executed, 0 failures, 1 skipped (env-gated live test). Sync tested with an in-memory store
  shared by two simulated Macs. Real iCloud sync is untested until the app is Team-signed.

## 2026-11-27 — Step 2, phase 7: Liquid Glass polish

- Item icons: website items get a monogram badge (colour derived from the site, stable across launches)
  with a small type glyph in the corner; other items show their type symbol in the type's colour.
  No favicons are fetched, so no third party learns which sites are stored.
- Sidebar symbols tinted per type; list rows larger with a "KV" chip for secrets created outside iVaulted.
- Detail: Liquid Glass header card (icon, title, type chip, website), hover-interactive glass field rows,
  "open in browser" for website fields, footer with version, modified time and path; Recycle Bin banner
  with its actions on their own row.
- DEBUG-only demo mode (`-demo YES`, plus `-demoSelect <title>`, `-demoSidebar <type|recycle>`,
  `-demoQuickSearch YES`): the real code paths run against `DemoVault`, an in-memory KV v2 with fake
  sample items, in a separate preferences domain; no Keychain, no iCloud, no lock. Verified excluded
  from Release builds (no demo symbols/strings in VaultKit; only the always-false `isDemo` flag in the app).
  The tests' fake KV now wraps `DemoVault`.
- Visual check: screenshots of the app window in demo mode (main view and Recycle Bin). The screen locked
  before the final banner tweak could be captured; in-app rendering cannot draw glass, so that last
  layout change still needs a look.
- Tests: 83 executed, 0 failures, 1 skipped (env-gated live test).

## 2026-11-27 — Step 2, phase 6: YubiKey unlock (PIV + touch)

- Owner decision: smart card (PIV) with touch.
- Checked in the installed SDK (MacOSX27.2): ECDH with a token key is `SecKeyCopyKeyExchangeResult`
  (there is no `SecKeyCreateSharedSecret`) with `kSecKeyAlgorithmECDHKeyExchangeStandard`; smart-card keys are
  in the `kSecAttrAccessGroupToken` keychain group (no keychain-access-groups entitlement needed, but the
  query must name it); `TKTokenWatcher` reports insertions/removals. The `SmartCardServices(7)` man page
  requires `com.apple.security.smartcard` for sandboxed clients.
- The built-in PIV driver (`com.apple.CryptoTokenKit.pivtoken`) implements
  `tokenSession:performKeyExchangeWithPublicKey:…` and `canPerformKeyExchange`, and populates a
  `keyManagement` identity, so the **ECDH path on slot 9d** is used (no signature fallback needed).
  Not yet verified with hardware: no YubiKey was inserted (`security list-smartcards`: "No smartcards
  found"; `ykman list`: empty).
- Design: enrolment wraps a random 32-byte key to the card's P-256 public key with ECIES (ephemeral P-256,
  ECDH, HKDF-SHA256 with the ephemeral key as salt and the recipient key in info, AES-GCM), proves a round
  trip through the card (touch) before saving, and stores the blob, the public-key hash and a verifier in the
  Keychain. Unlock finds the enrolled key, runs ECDH on the card (touch), unwraps and compares. Fails closed;
  clear errors for no key, wrong key, PIN required, touch not detected, cancelled. The Vault token stays in
  the Keychain as before.
- Unlock method (Touch ID / YubiKey / either) is device-local and never synced; YubiKey options are disabled
  until enrolled. Lock screen shows one button per allowed factor and "Touch your YubiKey" while waiting.
- ykman flags verified with `ykman piv keys generate --help` / `certificates generate --help` (ykman 5.9.2);
  setup commands are in the README. No ykman command that changes a key was run.
- Tests: 93 executed, 0 failures, 1 skipped (env-gated live test). ECIES and enrol/verify are tested with
  software P-256 keys standing in for the card (same SecKey ECDH call). The real card path is untested.
