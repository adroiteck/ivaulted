# iVaulted

A native macOS password manager for HashiCorp Vault.

iVaulted is a SwiftUI app that puts a 1Password-style interface on top of a
HashiCorp Vault server: browse, search, copy and edit the secrets you already
keep in Vault, without the CLI or the web UI.

> **Status:** early scaffold. Nothing talks to Vault yet.

## Requirements

- macOS 26.0 or later
- Xcode with the macOS 26 SDK or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Building

```bash
xcodegen generate
xcodebuild -project iVaulted.xcodeproj -scheme iVaulted -configuration Debug CODE_SIGNING_ALLOWED=NO build
```

`iVaulted.xcodeproj` is generated from `project.yml` and is not committed.

## Trademarks

iVaulted is an independent open source project. It is **not affiliated with,
endorsed by, or sponsored by HashiCorp**. It is compatible with HashiCorp Vault.
"HashiCorp" and "Vault" are trademarks of HashiCorp, Inc.

## License

[MIT](LICENSE)
