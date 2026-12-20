# Compatibility and distribution

This document owns the macOS platform baseline, local and CI build verification commands, GitHub Releases packaging, and Homebrew Cask distribution design for TunnelBar.

## Platform baseline and verification status

| Category | Status |
| --- | --- |
| Build target | macOS 14.0 (Sonoma) or later; Universal binary (`arm64` and `x86_64`); zero external Swift package dependencies. |
| Tested locally | Apple silicon (`arm64`), macOS 27.3 (Build 26C62), Swift 6.4.4 / Xcode.app. Ran 77 offline XCTests, Universal bundle build, `codesign --verify --strict`, `lipo`, and `xcrun vtool` checks. |
| Automated CI | Defined in [`.github/workflows/ci.yml`](../../.github/workflows/ci.yml) for `macos-15` (Apple silicon) and `macos-26-intel` (Intel); executes after first push to GitHub. |
| Open runtime checks | Interactive GUI use on an Intel Mac and on macOS 14 / 15; community reports via GitHub Issues are welcome. |

The macOS 14.0 floor comes strictly from `Package.swift` (`.macOS(.v14)`) and `LSMinimumSystemVersion` in `Info.plist`, required by `@Observable` and SwiftUI/AppKit APIs used in the app.

## Verify a build

Run these commands from the repository root on a Mac with full `Xcode.app`:

```sh
swift test
./scripts/build_app.sh --universal
app=dist/TunnelBar.app
bin="$app/Contents/MacOS/TunnelBar"
codesign --verify --strict --verbose=2 "$app"
lipo -archs "$bin"
xcrun vtool -arch arm64 -show-build "$bin"
xcrun vtool -arch x86_64 -show-build "$bin"
```

Expected results: `lipo -archs` prints `x86_64 arm64`, both `vtool` outputs report `minos 14.0`, and `codesign --verify --strict` succeeds.

## Prepare a release

1. Review entries under `## [Unreleased]` in `CHANGELOG.md`, consolidating duplicates and placing any breaking change first with a migration note.
2. Confirm `APP_VERSION` and `APP_BUILD` in [`scripts/build_app.sh`](../../scripts/build_app.sh) match the planned `X.Y.Z` release.
3. Rename or move the completed notes under `## [X.Y.Z] - YYYY-MM-DD` (keeping an empty `## [Unreleased]` heading above it and updating the bottom compare links), commit to `main`, and push the matching annotated or lightweight tag `vX.Y.Z`.

## Distributing a binary

Pushing a `vX.Y.Z` tag triggers [`.github/workflows/release.yml`](../../.github/workflows/release.yml) on `macos-15`:

1. Runs `swift test`.
2. Runs `./scripts/build_app.sh --universal` and asserts `CFBundleShortVersionString` in `dist/TunnelBar.app/Contents/Info.plist` matches `${GITHUB_REF_NAME#v}`.
3. Archives `dist/TunnelBar.app` into `TunnelBar-<version>-universal-macos.zip` using `ditto -c -k --sequesterRsrc --keepParent` and computes `TunnelBar-<version>-universal-macos.zip.sha256`.
4. Extracts the matching `## [X.Y.Z] - ...` section from `CHANGELOG.md`, appends signing disclosure and first-launch verification steps, and publishes a new GitHub Release.
5. Fails fast if a published release or leftover draft already exists for that tag (never passes `--clobber` or replaces published assets).

### First launch (ad hoc signed builds)

Until Apple Developer ID Application signing and notarization are configured via repository secrets, GitHub Release binaries are ad hoc signed:

1. Download `TunnelBar-<version>-universal-macos.zip` and `TunnelBar-<version>-universal-macos.zip.sha256` from [GitHub Releases](https://github.com/willaaaaaaaaa/TunnelBar/releases) into the same folder.
2. Verify the archive digest before opening:

```sh
shasum -a 256 -c TunnelBar-<version>-universal-macos.zip.sha256
```

3. Only after `shasum` prints `OK`, unzip the archive, move `TunnelBar.app` to `/Applications`, and open it.
4. If macOS blocks the first launch because it cannot verify the developer, open **System Settings → Privacy & Security**, click **Open Anyway**, and confirm **Open**.
5. If macOS reports that the app is damaged or contains malware, stop and do not open it. See [Apple's guide to safely opening apps](https://support.apple.com/en-us/102445).

## Homebrew Cask distribution

Because TunnelBar distributes a macOS `.app` bundle rather than a standalone CLI binary, Homebrew installs it as a **Cask** (`brew install --cask ...`), not a Formula.

### Artifact hosting

Host every versioned release archive and checksum file on **GitHub Releases** in `willaaaaaaaaa/TunnelBar` (`https://github.com/willaaaaaaaaa/TunnelBar/releases/download/v<version>/TunnelBar-<version>-universal-macos.zip`). GitHub Releases is free for public repositories, globally CDN-backed, version-immutable when combined with tag rulesets, and directly consumable by Homebrew Cask URLs and SHA-256 verification.

### Stage 1: Custom Homebrew Tap (available immediately)

1. Create a public GitHub repository named `willaaaaaaaaa/homebrew-tap` (Homebrew maps `<owner>/tap` automatically to `<owner>/homebrew-tap`).
2. After a `TunnelBar` GitHub Release finishes, render `Casks/tunnelbar.rb` from the published archive's SHA-256 using the bundled helper script:

```sh
./scripts/render_homebrew_cask.sh \
  --version 1.0.0 \
  --sha256 "$(awk '{print $1}' TunnelBar-1.0.0-universal-macos.zip.sha256)" \
  --output /path/to/homebrew-tap/Casks/tunnelbar.rb
```

3. Commit and push `Casks/tunnelbar.rb` to `willaaaaaaaaa/homebrew-tap`. Users then install and upgrade with:

```sh
brew install --cask willaaaaaaaaa/tap/tunnelbar
brew upgrade --cask willaaaaaaaaa/tap/tunnelbar
```

4. Optional CI automation: add a post-release job (or `repository_dispatch` trigger) in `.github/workflows/release.yml` using a fine-grained token scoped solely to `willaaaaaaaaa/homebrew-tap` (never `secrets: inherit`) to open a PR or commit the updated `Casks/tunnelbar.rb` automatically on every `v*` release.

### Stage 2: Official `Homebrew/homebrew-cask`

Once TunnelBar meets Homebrew's official Cask acceptance requirements, contributors can submit `Casks/t/tunnelbar.rb` to `Homebrew/homebrew-cask` so users install with `brew install --cask tunnelbar`:

- **Notability threshold**: Public repository with sustained usage (Homebrew currently checks notability thresholds such as >= 75 GitHub stars, >= 30 forks, or >= 30 watchers, plus stable tagged releases).
- **Apple Developer ID signing and notarization**: Official `homebrew/homebrew-cask` enforces Gatekeeper compatibility on Apple silicon and rejects new unsigned or ad hoc signed casks. Configure a `Developer ID Application` certificate and `notarytool` credentials in protected GitHub Release environment secrets, sign and staple `TunnelBar.app` before zipping, then render the Cask with `--notarized`.
