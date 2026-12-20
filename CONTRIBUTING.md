# Contributing to TunnelBar

Thank you for contributing to TunnelBar.

## Prerequisites

- macOS 14.0 (Sonoma) or later.
- Full `Xcode.app` with Swift 6.0 or later (`swift test` requires XCTest from Xcode, not Command Line Tools alone).

## Local workflow

1. Clone the repository and run the offline test suite from the repository root:

```sh
swift test
```

2. Build a local app bundle in `dist/TunnelBar.app` without modifying `/Applications`:

```sh
./scripts/build_app.sh
```

3. For packaging or release changes, verify a Universal release build (`arm64` + `x86_64`):

```sh
./scripts/build_app.sh --universal
```

## Pull request expectations

- Keep pull requests focused on one change and update affected unit tests under `Tests/TunnelBarTests/`.
- Update both `Sources/TunnelBar/Resources/en.lproj/Localizable.strings` and `Sources/TunnelBar/Resources/zh-Hans.lproj/Localizable.strings` whenever user-facing strings change. `LocalizationParityTests` enforces 1:1 key, placeholder, and source-reference parity.
- Update `CHANGELOG.md` under `## [Unreleased]` for user-visible features, fixes, or platform-support changes.
- Update `README.md` and `README.zh-CN.md` (and regenerate `assets/screenshots/` via `./scripts/capture_screenshots.sh` if UI layout changes).
- Never commit private SSH hostnames, internal IPs, keys, `~/.tunnelbar/config.json` files, or machine-specific home paths.

## Review accountability

Every contributor is personally responsible for verifying every line submitted in a pull request, regardless of what editors or AI tools assisted during drafting. AI tools MUST NOT add legal `Signed-off-by:` DCO lines.

## Security issues

Do not open public issues for suspected security vulnerabilities. Follow [SECURITY.md](SECURITY.md).
