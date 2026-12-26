# Compatibility and distribution

This document owns the macOS platform baseline, local and CI build verification commands, GitHub Releases packaging, and Homebrew Cask distribution design for TunnelBar.

## Platform baseline and verification status

| Category | Status |
| --- | --- |
| Build target | macOS 14.0 (Sonoma) or later; Universal binary (`arm64` and `x86_64`); zero external Swift package dependencies. |
| Tested locally | Apple silicon (`arm64`), macOS 27.3 (Build 26C62), Swift 6.4.4 / Xcode.app. Ran 134 offline XCTests across 14 suites, Universal bundle build (`strip -x`), `codesign --verify --strict`, `lipo`, `xcrun vtool`, Homebrew Cask `ruby -c`, and Agent Skill checks. |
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
3. Archives `dist/TunnelBar.app` into `TunnelBar-<version>-universal-macos.zip` using `ditto -c -k --sequesterRsrc --keepParent`, computes `TunnelBar-<version>-universal-macos.zip.sha256`, and exports `version` and `sha256` as job outputs.
4. Extracts the matching `## [X.Y.Z] - ...` section from `CHANGELOG.md`, appends signing disclosure and first-launch verification steps, and publishes a new GitHub Release.
5. Fails fast if a published release or leftover draft already exists for that tag (never passes `--clobber` or replaces published assets).
6. Runs the post-release `update-homebrew-tap` job (`needs: release`, `permissions: contents: read` on `TunnelBar`). When the `HOMEBREW_TAP_TOKEN` secret is configured, it clones `<owner>/homebrew-tap` into a temporary directory without persisting credentials, renders `Casks/tunnelbar.rb` with `./scripts/render_homebrew_cask.sh`, verifies Ruby syntax with `ruby -c`, and commits and pushes to `main` if the file changed. When `HOMEBREW_TAP_TOKEN` is unset, it prints a notice and exits 0 without failing the release.

### Code signing hook (`--sign-identity`)

By default, `./scripts/build_app.sh` signs the nested `TunnelBar_TunnelBar.bundle` resource bundle and `TunnelBar.app` ad hoc with `codesign --force --sign -`. Passing `--sign-identity "<Developer ID Application: ...>"` signs both bundles with `codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY"` to prepare the bundle for Apple notarization while leaving default local and CI ad hoc builds unchanged. Passing `--sign-identity -` keeps ad hoc signing.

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

Because TunnelBar distributes a macOS `.app` bundle rather than a standalone CLI binary, Homebrew installs it as a **Cask** (`brew install --cask ...`), not a Formula. The rendered Cask also declares `binary "#{appdir}/TunnelBar.app/Contents/MacOS/TunnelBar", target: "tunnelbar"` so installing via Homebrew exposes the `tunnelbar` CLI on `PATH` automatically without adding a separate Formula or Dock icon flash.

`scripts/build_app.sh` bundles the canonical `skills/tunnelbar/SKILL.md` (and `skills/tunnelbar/evals/trigger_cases.json`) into `TunnelBar.app/Contents/Resources/skills/tunnelbar/` so every Homebrew Cask and GitHub Release ZIP ships an offline, version-matched copy of the Agent Skill. Users can install the companion skill either via community cross-agent installers (`npx skills add willaaaaaaaaa/TunnelBar` or `gh skill install willaaaaaaaaa/TunnelBar`) or offline directly from the installed app with `tunnelbar skill install` (plus `tunnelbar skill show` to emit the bundled `SKILL.md` verbatim).

For source builds installed via `./scripts/build_app.sh --release --run`, run `./scripts/install_cli_and_skill.sh` (`--help` lists `--only-cli`, `--only-skill`, `--bin-dir`, `--skill-dir`, and `--dry-run`) to atomically link `tunnelbar` onto `PATH` (`/opt/homebrew/bin` when writable, falling back to `~/.local/bin`) and install clean regular-file copies of `skills/tunnelbar` into detected local Agent skill directories (`~/.agents/skills`, `~/.claude/skills`, `~/.codex/skills`, `~/.gemini/config/skills`).

### Artifact hosting

Host every versioned release archive and checksum file on **GitHub Releases** in `willaaaaaaaaa/TunnelBar` (`https://github.com/willaaaaaaaaa/TunnelBar/releases/download/v<version>/TunnelBar-<version>-universal-macos.zip`). GitHub Releases is free for public repositories, globally CDN-backed, version-immutable when combined with tag rulesets, and directly consumable by Homebrew Cask URLs and SHA-256 verification.

### Stage 1: Custom Homebrew Tap (available immediately)

1. Create a public GitHub repository named `willaaaaaaaaa/homebrew-tap` with a `main` branch (Homebrew maps `<owner>/tap` automatically to `<owner>/homebrew-tap`).
2. To enable zero-cost automated Cask updates on every `v*` GitHub Release, create a fine-grained GitHub personal access token scoped solely to `Contents: Read and write` on `willaaaaaaaaa/homebrew-tap`, and store it in `willaaaaaaaaa/TunnelBar` as the `HOMEBREW_TAP_TOKEN` repository secret. The `update-homebrew-tap` job in [`.github/workflows/release.yml`](../../.github/workflows/release.yml) passes only `HOMEBREW_TAP_TOKEN` explicitly (never `secrets: inherit`), avoids persisted git credentials (`persist-credentials: false` and an in-memory GitHub-scoped credential helper), renders `Casks/tunnelbar.rb`, checks `ruby -c`, and pushes to `main` only when the rendered file changes. If `HOMEBREW_TAP_TOKEN` is unset, the job logs a notice and exits 0 cleanly.
3. To render or update `Casks/tunnelbar.rb` manually after a release (for example, before configuring `HOMEBREW_TAP_TOKEN`), run the bundled helper script:

```sh
./scripts/render_homebrew_cask.sh \
  --version 1.0.0 \
  --sha256 "$(awk '{print $1}' TunnelBar-1.0.0-universal-macos.zip.sha256)" \
  --output /path/to/homebrew-tap/Casks/tunnelbar.rb
```

4. Once `Casks/tunnelbar.rb` is on `main` in `willaaaaaaaaa/homebrew-tap`, users install and upgrade with:

```sh
brew install --cask willaaaaaaaaa/tap/tunnelbar
brew upgrade --cask willaaaaaaaaa/tap/tunnelbar
```

### Stage 2: Official `Homebrew/homebrew-cask`

Once TunnelBar meets Homebrew's official Cask acceptance requirements, contributors can submit `Casks/t/tunnelbar.rb` to `Homebrew/homebrew-cask` so users install with `brew install --cask tunnelbar`:

- **Notability threshold**: Public repository with sustained usage (Homebrew currently checks notability thresholds such as >= 75 GitHub stars, >= 30 forks, or >= 30 watchers, plus stable tagged releases).
- **Apple Developer ID signing and notarization**: Official `homebrew/homebrew-cask` enforces Gatekeeper compatibility on Apple silicon and rejects new unsigned or ad hoc signed casks. Configure a `Developer ID Application` certificate and `notarytool` credentials in protected GitHub Release environment secrets, build with `./scripts/build_app.sh --universal --sign-identity "<Developer ID Application: ...>"`, notarize and staple `TunnelBar.app` before zipping, then render the Cask with `--notarized`.
