# iVaulted

A native macOS password manager for HashiCorp Vault.

iVaulted is a SwiftUI app that puts a 1Password-style interface on top of a
HashiCorp Vault server: browse, search, copy and edit the secrets you already
keep in Vault, without the CLI or the web UI.

> **Status:** early development. Sign in (OIDC, userpass, LDAP, GitHub or token); create and edit
> logins, secure notes, API keys, cards, SSH keys and identities stored in Vault KV v2; version history;
> Recycle Bin; password generator; Touch ID or YubiKey lock; menu bar quick search (⌥⌘Space).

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

## YubiKey unlock (optional)

iVaulted can unlock with a YubiKey touch instead of (or as an alternative to) Touch ID. It uses the
YubiKey's PIV smart-card application through macOS's built-in smart-card support: a random key is
encrypted to the YubiKey's P-256 key in slot 9d (ECIES: ECDH + HKDF-SHA256 + AES-GCM), and unlocking
needs the YubiKey to perform ECDH, which with the settings below requires a touch but no PIN.
Requires a YubiKey 5 series (PIV) and [YubiKey Manager](https://developers.yubico.com/yubikey-manager/) (`ykman`).

> **Warning:** these commands **overwrite PIV slot 9d** (Key Management). Any key already in 9d —
> for example one used to decrypt S/MIME email — is destroyed and cannot be recovered. Check first with
> `ykman piv info`.

```bash
# 1. Check what is in slot 9d now
ykman piv info

# 2. (Recommended if never done) change the default PIN, PUK and management key
ykman piv access change-pin
ykman piv access change-puk
ykman piv access change-management-key --generate --protect

# 3. Generate a P-256 key in slot 9d: no PIN, touch always required
ykman piv keys generate --algorithm eccp256 --pin-policy never --touch-policy always 9d ivaulted-9d-public.pem

# 4. Add a self-signed certificate so macOS exposes the key (touch the YubiKey when it blinks)
ykman piv certificates generate --subject "CN=iVaulted unlock" --valid-days 3650 9d ivaulted-9d-public.pem

# 5. The public key file is not needed any more
rm ivaulted-9d-public.pem
```

`ykman` asks for the management key and PIN where needed. Then, with the YubiKey inserted, open
iVaulted ▸ Settings ▸ Security, click **Enrol…** and touch the key, and choose **YubiKey** or
**Touch ID or YubiKey** as the unlock method. The enrolment is stored in this Mac's Keychain and
is never synced.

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
