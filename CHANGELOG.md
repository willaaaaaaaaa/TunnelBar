# Changelog

All notable changes to TunnelBar are documented here. This project follows Semantic Versioning 2.0.0; active architecture and distribution contracts live in `AGENTS.md` and `docs/design/`.

## [Unreleased]

### Added

- Optional `--sign-identity <id>` flag in `scripts/build_app.sh` (defaults to `-` for ad hoc signing; non-`-` values sign nested `TunnelBar_TunnelBar.bundle` and `TunnelBar.app` with `--options runtime --timestamp` for future Apple notarization).
- Post-release `update-homebrew-tap` job in `.github/workflows/release.yml` that renders `Casks/tunnelbar.rb` with `scripts/render_homebrew_cask.sh`, validates Ruby syntax with `ruby -c`, and commits and pushes updates to `<owner>/homebrew-tap` using a fine-grained `HOMEBREW_TAP_TOKEN` secret without persisted credentials (skips cleanly with a log notice when unset).
- Schema v3 domain model (`AppConfig.currentSchemaVersion = 3`) with `ForwardKind` (`.local`, `.dynamic`, and reserved `.remote`), `ForwardRule`, `TunnelConfig.group`, `TunnelConfig.rules`, `GlobalShortcut`, and `GlobalConfig.notifyOnTunnelEvents`, plus lossless v1/v2 flat-port decoding and one-time `0o600` symlink-safe `.v2.bak` backup before the first v3 save.
- Multi-rule `-L` and local dynamic SOCKS5 `-D` OpenSSH argument generation and validation (`InvalidConfigReason.emptyRules`, `InvalidConfigReason.unsupportedForwardType`, intra-tunnel and cross-tunnel duplicate local port detection, and localized `en` / `zh-Hans` messages).
- Single-pass multi-port `SocketReadinessProbe.isListening(pid:localPorts:)`, `PortInspector.isHealthy(pid:localPorts:)`, `PortInspector.preflightLocalPorts(_:excludingPIDs:)`, `PortInspector.detectPortShadowing(ports:excludingPIDs:)`, and `PortInspector.nextAvailableLocalPort(startingAfter:excluding:)`.
- Data-driven group batch controls (`connectGroup(_:)`, `disconnectGroup(_:)`, `canConnectGroup(_:)`, `canDisconnectGroup(_:)`) on `TunnelStore` with same-host 60ms stagger, plus multi-port `StderrClassifier.classify` and `.dynamic`-safe `detectRemoteTargetRefused`.
- Zero-nag SSH onboarding (`SSHConfigImporter` and `SSHImportSheet` in `TunnelsPane` / `TunnelEditView`) with a shell-aware `ssh` / `autossh` command paste parser supporting multiple `-L` and `-D` rules (including IPv6 bracketed targets, quoted `-i` paths, `-p`, `-l`, `user@host`, and `-o` options while rejecting `-R` and leading-dash target injection), an in-memory `~/.ssh/config` and `Include` glob `Host` alias scanner (depth `<= 4`, max 64 visited files, `(st_dev, st_ino)` cycle protection), and lazy single-alias `/usr/bin/ssh -G` preview with upfront `LocalForward` / `DynamicForward` collision warnings and alias-versus-detached-host import.
- Schema v3 multi-rule `ForwardRuleDraft` and `TunnelDraft.group` plumbing in `TunnelWorkspaceModel`, `TunnelsPane`, and `TunnelEditView` with intra-tunnel and sibling duplicate local-port validation, metadata-only `updateGroup(for:group:)` updates, `stageImportedTunnel` / `applyImport` helpers, multi-port duplication, and localized `en` / `zh-Hans` strings.

### Changed

- Updated `AGENTS.md` and `docs/design/architecture.md` for Schema v3, local `-D` SOCKS5 support, multi-rule forwarding, group batch controls, and `SSHConfigImporter` zero-nag import flows.
- Updated `docs/design/compatibility-and-distribution.md` to document automated Stage 1 Homebrew Tap updates and the `--sign-identity` signing hook.

## [1.0.0] - 2026-12-21

### Added

- Native macOS 14+ menu bar app (`LSUIElement`, no idle Dock icon) written in Swift 6 with zero external Swift package dependencies for managing OpenSSH local port-forwarding (`-L`) tunnels.
- Menu bar status controller (`StatusItemController`) with a 5-state vector arch icon, optional active-tunnel counter, vibrancy popover (`MenuBarPopoverView`) with deterministic inline-versus-scroll sizing (`inlineCardLimit = 5`), remote-port `TunnelServiceKind` service badges, live uptime and status chips, right-click card actions (Copy URL, Open in Browser, Copy SSH Command), and a status-bar right-click menu.
- Native `.preference` toolbar Settings window (`Tunnels`, `General`, `About`) with `840 x 700` initial content size, `760 x 560` content minimum, `setFrameAutosaveName` persistence, interactive `Local -> SSH -> Remote` topology bar (click Local to copy `127.0.0.1:<port>`), blank initial ports with deferred validation on staged drafts, live-tunnel edit staging (`Apply & Reconnect` or `Revert`), collapsible hardened SSH command preview and 64 KiB `stderr` log drawer, and Launch at Login (`SMAppService`).
- Dual SSH authentication (`SSHAuthMethod`) supporting Key Authentication (`ssh-agent`, `~/.ssh/config`, or an explicit identity file with `BatchMode=yes`) and Password Authentication (`NumberOfPasswordPrompts=1` with early self-executable `SSHAskPassHelper` backed by owner-only `0o600` `O_NOFOLLOW` `~/.tunnelbar/credentials.json` that rejects host-key prompts and scrubs passwords on delete or switch to key auth).
- Hardened `/usr/bin/ssh` execution (`ClearAllForwardings=no`, `PermitLocalCommand=no`, `ControlMaster=no`, `ControlPath=none`, `ControlPersist=no`, `ForkAfterAuthentication=no`, `RemoteCommand=none`, `RequestTTY=no`, `ExitOnForwardFailure=yes`, `--`), in-process Darwin `proc_pidfdinfo` port-conflict and shadowing inspection (`ProcessSocketInspector`), `KERN_PROCARGS2` argv-only orphan reclamation and `SIGKILL` marker guards, `getifaddrs` outbound-interface verification on network changes, monotonic `systemUptime` sleep reconnects, jittered backoff with 60-second stable-uptime reset, offline first-connect queuing, cross-chunk `open failed` warning detection with 90-second auto-expiry, and synchronous exit drain.
- Opt-in ICMP link-quality telemetry (`LinkQualityMonitor`, `PingOutputParser`, `LinkSignalBarsView`, `LinkSparklineView`) measuring RTT, jitter, rolling 30-packet loss, and 16-sample latency sparklines (`GlobalConfig.probeConnectionQuality`, default `false`, with per-tunnel overrides, `ssh -G` / `ProxyJump` target caching, and `.icmpBlocked` detection).
- Symlink-safe POSIX `0o600` atomic configuration persistence at `~/.tunnelbar/config.json` (schema v2) with one-time v1 `.v1.bak` migration, partial recovery, read-only protection on corrupt or newer-schema JSON, and `O_CLOEXEC | O_NOFOLLOW` single-instance `flock` handoff (`~/.tunnelbar/instance.lock`).
- Dictionary-backed live English (`en`), Simplified Chinese (`zh-Hans`), and Follow macOS UI switching via a 5-path `ResourceLocator` without restart.
- Opt-in GitHub Releases version checking (`UpdateChecker` and `AboutPane`, `GlobalConfig.autoCheckForUpdates` default `false`) with validated `github.com/willaaaaaaaaa/TunnelBar/` URLs, release notes summary, and one-click Homebrew upgrade command copy.
- Universal (`arm64` + `x86_64`) ad hoc signed `.app` packaging (`scripts/build_app.sh`), app icon generator (`scripts/generate_icon.swift`), sanitized screenshot capture (`scripts/capture_screenshots.sh`), Homebrew Cask template renderer (`scripts/render_homebrew_cask.sh`), offline XCTest coverage (77 tests across 10 suites), and GitHub Actions CI and Release workflows.

[Unreleased]: https://github.com/willaaaaaaaaa/TunnelBar/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/willaaaaaaaaa/TunnelBar/releases/tag/v1.0.0
