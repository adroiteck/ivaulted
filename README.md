# iVaulted

A native macOS password manager for HashiCorp Vault.

iVaulted is a SwiftUI app that puts a 1Password-style interface on top of a
HashiCorp Vault server: browse, search, copy and edit the secrets you already
keep in Vault, without the CLI or the web UI.

> **Status:** early development. Sign in (OIDC, userpass, LDAP, GitHub or token); create and edit
> logins, secure notes, API keys, cards, SSH keys and identities stored in Vault KV v2; version history;
> Recycle Bin; password generator; Touch ID lock; menu bar quick search (⌥⌘Space).

## Requirements

- macOS 26.0 or later
- Xcode with the macOS 26 SDK or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Building

```bash
xcodegen generate
xcodebuild -project iVaulted.xcodeproj -scheme iVaulted -destination platform=macOS -derivedDataPath build build
xcodebuild -project iVaulted.xcodeproj -scheme iVaulted -destination platform=macOS -derivedDataPath build test
open build/Build/Products/Debug/iVaulted.app
```

`iVaulted.xcodeproj` is generated from `project.yml` and is not committed. Signing settings live in
`Config/Signing.xcconfig`.

## Security notes

- The Vault token is stored in the macOS Keychain; passwords are never stored.
- Server settings (address, auth mount, username, optional CA certificate) live in UserDefaults.
- Copied values are cleared from the clipboard after 60 seconds.
- Servers with a private CA: add the CA certificate under **Advanced** in the sign-in sheet.
- OIDC sign-in works like `vault login -method=oidc`: iVaulted listens on `http://localhost:8250/oidc/callback`
  (8251 if 8250 is busy, loopback only) while you sign in in your browser. The Vault OIDC role must allow
  that redirect URI (`allowed_redirect_uris`).

## iCloud sync (optional)

iVaulted can sync its settings and server profiles (never tokens or secrets) through iCloud
key-value storage. Apple only allows this for apps signed with a Developer Team, so the default
ad-hoc build shows sync as unavailable. To enable it:

1. In your Apple Developer account, create an App ID for `com.ivaulted.app` (or your own bundle ID)
   with the **iCloud** capability (key-value storage).
2. `cp Config/Local.xcconfig.example Config/Local.xcconfig` and put your Team ID in it
   (`Local.xcconfig` is git-ignored).
3. `xcodegen generate`, open the project in Xcode once so it creates the provisioning profile, then build.

## Trademarks

iVaulted is an independent open source project. It is **not affiliated with,
endorsed by, or sponsored by HashiCorp**. It is compatible with HashiCorp Vault.
"HashiCorp" and "Vault" are trademarks of HashiCorp, Inc.

## License

[MIT](LICENSE)
