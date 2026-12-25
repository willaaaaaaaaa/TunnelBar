# TunnelBar

Native macOS 14.0+ menu bar app (`LSUIElement`, no idle Dock icon) in Swift 6 for managing OpenSSH local port-forwarding (`-L`) and local dynamic SOCKS5 (`-D`) tunnels; remote forwarding (`-R`), macOS system proxy edits, interactive MFA/OTP prompts, embedded SSH libraries, and non-macOS platforms are out of scope.

- **Stack and layout**: Swift 6.0 (`Package.swift`, Apple frameworks only, zero external deps). `Sources/TunnelBar/` splits into `App/` (`@main`, `AppDelegate`), `Models/` (`AppConfig` v3, `ForwardRule`, `GlobalShortcut`, `SSHAuthMethod`), `Core/` (`AppIdentity`, `InstanceLock`, `ConfigStore`, `CredentialStore`, `SSHAskPassHelper`, `SSHCommandBuilder`, `PortInspector`, `LinkQualityMonitor`, `StderrRingBuffer`/`StderrClassifier`, `TunnelStore`, `NetworkWakeMonitor`, `LaunchAtLoginManager`, `Localizer`, `UpdateChecker`), and `UI/` (`StatusItemController`, `MenuBarPopoverView`, `SettingsWindowController`, `TunnelsPane`, `TunnelEditView`, `GeneralPane`, `AboutPane`, `TunnelWorkspaceModel`); tests live in `Tests/TunnelBarTests/`.
- **Config and runtime**: User state stays at `~/.tunnelbar/config.json` (`0o700` dir, `0o600` symlink-safe atomic writes), `~/.tunnelbar/credentials.json` (`0o600` `O_NOFOLLOW` saved passwords, never stored in `config.json`), and `~/.tunnelbar/instance.lock` (`O_CLOEXEC | O_NOFOLLOW` `0o600` `flock`). `AppLanguage` defaults to `"en"` (`en`, `zh-Hans`, `system`) via a 5-path `ResourceLocator` (no `Bundle.module`).
- **Entry and docs**: Root `AGENTS.md` (`CLAUDE.md -> AGENTS.md`) is the sole instruction file; canonical owners override summaries. `README.md` (EN) and `README.zh-CN.md` (zh-Hans) cover users; `AGENTS.md`, `CHANGELOG.md`, `SECURITY.md`, `CONTRIBUTING.md`, and `docs/design/` are English-only.

## Business and access boundaries

### Never

- **Unsafe SSH or process actions**: Never bypass `SSHCommandBuilder` hardening (`PermitLocalCommand=no`, `ClearAllForwardings=no`, `BatchMode=yes` for key auth or `NumberOfPasswordPrompts=1` + self-executable `SSH_ASKPASS` for password auth, `--`), pass passwords via CLI `argv`, `Process.environment`, or `config.json`, or signal a PID without matching `uid`, `ppid == 1`, and the `KERN_PROCARGS2` argv-only `SetEnv=TUNNELBAR_TUNNEL_ID=<UUID>` marker.
- **Config safety**: Never overwrite corrupt or newer-schema `~/.tunnelbar/config.json` automatically; preserve symlinks and `0o600` mode on `config.json` saves, and enforce `O_NOFOLLOW` `0o600` owner-only checks on `~/.tunnelbar/credentials.json`.
- **Identity and release traps**: Keep `AppIdentity.bundleIdentifier` ([`AppIdentity.swift`](Sources/TunnelBar/Core/AppIdentity.swift)) synced with `BUNDLE_ID` in [`scripts/build_app.sh`](scripts/build_app.sh). Keep `## [X.Y.Z] - YYYY-MM-DD` in `CHANGELOG.md` for [`.github/workflows/release.yml`](.github/workflows/release.yml) and never overwrite published tags.
- **Generated assets and secrets**: Do not hand-edit `assets/AppIcon.png` (edit [`scripts/generate_icon.swift`](scripts/generate_icon.swift) and rerun) or `assets/screenshots/*.png` (rerun `./scripts/capture_screenshots.sh`). Never commit secrets, keys, private hostnames, personal paths, `~/.tunnelbar/config.json`, or `~/.tunnelbar/credentials.json`.

### Ask first

In headless or CI runs, any item here halts execution and emits a concrete proposal or blocked report.

- New features or changes to `AppConfig` schema, SSH hardening flags, orphan reclamation rules, or signing policy (update `docs/design/` first).
- Raising the macOS 14.0 floor, changing `AppIdentity.bundleIdentifier`, or adding external Swift package dependencies.

## Task-to-owner routing

Read the matching owner before designing, editing, or reviewing:

| Scope or trigger | Owner |
| --- | --- |
| App lifecycle, state machine, SSH hardening, config I/O, l10n (`Sources/TunnelBar/**`) | [Architecture](docs/design/architecture.md) |
| Platform floor, Universal builds, Releases, Homebrew Cask (`scripts/**`, `.github/workflows/**`) | [Compatibility and distribution](docs/design/compatibility-and-distribution.md) |

## Commands

Run from repository root (`--help` prints options; `swift test` requires full `Xcode.app`):

| Task | Command |
| --- | --- |
| Unit tests (targeted / full) | `swift test --filter LocalizationParityTests` · `swift test` |
| Debug / Universal release bundle | `./scripts/build_app.sh` · `./scripts/build_app.sh --universal` |
| Install to `/Applications` and launch | `./scripts/build_app.sh --release --run` |
| Regenerate icon / screenshots | `swift scripts/generate_icon.swift --output assets/AppIcon.png` · `./scripts/capture_screenshots.sh` |
| Render Homebrew Cask template | `./scripts/render_homebrew_cask.sh --version 1.0.0 --sha256 <64-hex>` |
| Diff hygiene | `git diff --check` |

- **Tests**: Offline XCTest suites in `Tests/TunnelBarTests/` run without reading `~/.tunnelbar/config.json` or `~/.tunnelbar/credentials.json` or spawning live SSH/ping; skipped or 0-test runs do not count as passing.

## Definition of done

- **Parity and cleanup**: Update affected tests, [`en.lproj/Localizable.strings`](Sources/TunnelBar/Resources/en.lproj/Localizable.strings) and [`zh-Hans.lproj/Localizable.strings`](Sources/TunnelBar/Resources/zh-Hans.lproj/Localizable.strings), [`CHANGELOG.md`](CHANGELOG.md), [`README.md`](README.md) and [`README.zh-CN.md`](README.zh-CN.md) (plus `assets/screenshots/` when UI changes), and `docs/design/` together; delete integrated `.scratch/` notes.
- **Verification evidence**: Run `swift test` and `git diff --check`; run `./scripts/build_app.sh --universal` when packaging or `Info.plist` changes. Report offline tests, local app checks, CI checks, and unverified environments separately.
