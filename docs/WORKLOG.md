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
