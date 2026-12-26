# TunnelBar

> Native macOS 14+ menu bar manager for OpenSSH `-L` port forwards and `-D` SOCKS5 proxies, built in Swift 6 with zero external dependencies, self-healing reconnects, and a bundled CLI and Agent Skill.

**English** · [简体中文](README.zh-CN.md) · [Quickstart](#quickstart) · [Why TunnelBar](#why-tunnelbar) · [Highlights](#highlights) · [Coding agents and CLI](#coding-agents-and-cli) · [Install](#install) · [Security](#security-and-privacy) · [Releases](https://github.com/willaaaaaaaaa/TunnelBar/releases) · [Changelog](CHANGELOG.md)

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-0a0a0c?style=flat-square)](docs/design/compatibility-and-distribution.md)
[![Universal arm64 | x86_64](https://img.shields.io/badge/Universal-arm64_%7C_x86__64-1f2937?style=flat-square)](docs/design/compatibility-and-distribution.md)
[![Swift 6.0](https://img.shields.io/badge/Swift-6.0-f05138?style=flat-square)](Package.swift)
[![0 Dependencies](https://img.shields.io/badge/dependencies-0-16a34a?style=flat-square)](Package.swift)
[![Engine /usr/bin/ssh](https://img.shields.io/badge/engine-%2Fusr%2Fbin%2Fssh-0284c7?style=flat-square)](docs/design/architecture.md)
[![Agent Skill v2.0](https://img.shields.io/badge/Agent_Skill-v2.0-0d9488?style=flat-square)](skills/tunnelbar/SKILL.md)
[![License MIT](https://img.shields.io/badge/license-MIT-2563eb?style=flat-square)](LICENSE)

<p align="center">
  <img src="assets/screenshots/hero.png" alt="TunnelBar hero banner showing live latency card for vLLM &amp; Jupyter layered behind the Dark Mode menu bar popover with AI Lab, Homelab, and Use :8124 port-conflict recovery" width="888" />
</p>

**Scope and non-goals.** TunnelBar manages local `-L` port forwards and local `-D` SOCKS5 proxies on macOS 14.0+ (`LSUIElement`, no idle Dock icon) via `/usr/bin/ssh`, using key and `ssh-agent` authentication or isolated `0o600` `SSH_ASKPASS` password authentication. Remote `-R` forwarding, macOS system proxy edits, interactive MFA or OTP terminal prompts, embedded third-party SSH libraries, and Linux or Windows builds are out of scope.

## Quickstart

Install TunnelBar on macOS 14.0+ with Homebrew (which links `tunnelbar` onto `PATH`) and install its bundled Agent Skill:

```sh
brew install --cask willaaaaaaaaa/tap/tunnelbar
tunnelbar skill install   # or: npx skills add willaaaaaaaaa/TunnelBar
```

Release binaries are currently ad hoc signed. See [GitHub Releases ZIP](#download-from-github-releases) for SHA-256 verification and first-launch Gatekeeper steps, or [Build from source](#build-from-source) with Xcode.

## Why TunnelBar

| Situation | Raw terminal `ssh -N` | TunnelBar |
| --- | --- | --- |
| **Wi-Fi switch or laptop sleep** | Zombie socket hangs without notice. | Watches `NWPathMonitor` and `getifaddrs` outbound interfaces, pauses backoff while offline without burning retries, and reconnects after sleep meets or exceeds `ServerAliveInterval`. |
| **Local port already in use** | Exits with a generic bind failure. | Names the exact owning process and PID in-process via Darwin `proc_pidfdinfo` and offers one-click **Use :`<freePort>`** recovery. |
| **Multi-port and SOCKS5 workflows** | Scatters forwards across separate terminal tabs. | Combines multiple `-L` and `-D` rules in one `/usr/bin/ssh` session with single-pass all-port readiness probing, collapsible groups, and one-click port copy pills. |
| **Crash or force-quit cleanup** | Leaves orphaned background `ssh` processes running. | Drains process groups on quit and reclaims only `ppid == 1` `/usr/bin/ssh` processes matching your UID and `KERN_PROCARGS2` argv UUID marker. |
| **Coding agents and test scripts** | Agents spawn raw `ssh`, guess sleep delays, or risk reading secrets. | Exposes owner-only `0o600` `~/.tunnelbar/control.sock` (`LOCAL_PEERCRED`) and a bundled Agent Skill for silent launch, `--wait` readiness, sanitized diagnostics, and `--dry-run` key-auth CRUD. |

## Highlights

### Menu bar control in Light and Dark Mode

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/popover-dark.png" />
    <img src="assets/screenshots/popover.png" alt="TunnelBar menu bar popover showing AI Lab and Homelab groups, multi-rule port copy pills, live latency bars, and one-click Use :8124 port-conflict recovery" width="400" />
  </picture>
</p>

- **Glanceable menu bar popover (`LSUIElement`, no Dock icon).** Toggle single tunnels or collapsible groups in one click, copy local endpoints from port pills, and render automatically in Light or Dark Mode to match your macOS appearance.
- **Full keyboard control and global hotkey.** Navigate by keyboard (`↑`/`↓`, `Space`, `Return`/`⌘C`, `⌘O`, `⌘E`, `⌘N`, `⌘F`, `Esc`), or bind an optional permission-free Carbon global shortcut in **Settings -> General**.

### Topology view, live latency, and multi-rule sessions

<p align="center">
  <img src="assets/screenshots/settings.png" alt="TunnelBar Settings Tunnels workspace showing vLLM &amp; Jupyter in AI Lab with the Optical Mint-Cyan conduit to ml@h100.lab.example:2222, 18 ms live RTT sparkline, and multi-rule :8000 and :8888 local forwards" width="840" />
</p>

- **Unified topology and latency card.** Displays `Local -> SSH -> Target` hops with clickable copy endpoints, handshake pulses, and hop-specific fault targeting. The latency band tracks 16-sample RTT, jitter, and rolling 30-packet loss when enabled globally or per tunnel.
- **Multi-rule `-L` and `-D` in one session.** Packs multiple local port forwards and dynamic SOCKS5 proxies into a single `/usr/bin/ssh` process. Darwin `proc_pidfdinfo` confirms every listening socket in one pass without sending synthetic TCP probe connections.
- **Zero-nag import.** Paste a full `ssh -L` or `ssh -D` command or import hosts from `~/.ssh/config` (`Include` globs supported). TunnelBar runs lazy `ssh -G` forward-collision previews upfront and never reads your clipboard passively.
- **Tactile workspace and persistent drag-and-drop.** Data-driven collapsible groups stay flat when ungrouped, and drag-and-drop reorders tunnels and groups in the sidebar without interrupting live SSH sessions.
- **Native bilingual macOS integration.** Switch live without restarting between English, Simplified Chinese (`zh-Hans`), and Follow macOS. Enable Launch at Login (`SMAppService`), opt-in 3-second-coalesced failure and recovery notifications, or opt-in GitHub Releases update checks.

### One-click conflict recovery and hardened diagnostics

<p align="center">
  <img src="assets/screenshots/diagnostics.png" alt="TunnelBar diagnostics view for ClickHouse Edge in Homelab showing clickhouse-local PID 51904 port conflict, one-click Use :8124 recovery, left-hop red conduit targeting, hardened SSH command preview, and fault-tinted stderr logs" width="840" />
</p>

- **Instant port-conflict recovery.** Identifies the colliding process name and PID in-process via Darwin `proc_pidfdinfo`. Click **Use :8124** (or the next free port) to rebind and reconnect automatically.
- **Dual authentication without `fail2ban` loops.** Pick **Key Authentication** (`BatchMode=yes`, `ssh-agent` via `launchctl`, and `~/.ssh/config`) or **Password Authentication** (`NumberOfPasswordPrompts=1` with self-executable `SSH_ASKPASS` reading `0o600` `O_NOFOLLOW` `credentials.json`). Invalid passwords fail once instead of triggering retry lockouts.
- **Remote-target refusal and shadowing warnings.** Detects live `open failed` remote-port refusals and `0.0.0.0` local port shadowing even while the SSH transport stays connected.
- **Tonal recessed `stderr` log drawer.** Retains the latest 64 KiB of SSH stderr in a circular buffer with per-line fault tinting. Copy the hardened `/usr/bin/ssh` command in one click with the internal ownership marker and secrets omitted.

## Coding agents and CLI

`tunnelbar` runs over `~/.tunnelbar/control.sock` (`0o600`, Darwin `LOCAL_PEERCRED` peer-UID check) in ~5 ms before `NSApplication` initializes, so it never flashes a Dock icon. Offline `tunnelbar skill` commands read the skill bundled inside `TunnelBar.app` without starting the GUI.

### Install the Agent Skill

**Offline from `TunnelBar.app`.** Needs zero Node.js and no repository clone. Every packaged `TunnelBar.app` ships the version-matched [`skills/tunnelbar/SKILL.md`](skills/tunnelbar/SKILL.md) inside `Contents/Resources/skills/tunnelbar/`:

```sh
tunnelbar skill install
tunnelbar skill show      # print bundled SKILL.md (or use in repo AGENTS.md)
```

`tunnelbar skill install` detects existing `~/.agents/skills`, `~/.claude/skills`, `~/.codex/skills`, and `~/.gemini/config/skills` directories, writes clean regular-file copies, and supports `--skill-dir <dir>`, `--dry-run`, and `--json`.

**Community cross-agent installers.** Install directly from GitHub for Claude Code, Codex, Cursor, Antigravity, and OpenCode:

```sh
npx skills add willaaaaaaaaa/TunnelBar
gh skill install willaaaaaaaaa/TunnelBar
```

**Source builds.** Run `./scripts/install_cli_and_skill.sh` (`--help` lists `--dry-run`, `--only-cli`, `--only-skill`, `--bin-dir`, and `--skill-dir`) to link `tunnelbar` onto `PATH` and install [`skills/tunnelbar/SKILL.md`](skills/tunnelbar/SKILL.md) from your checkout.

### What you can ask your agent

| Natural-language prompt | What TunnelBar runs safely |
| --- | --- |
| "Connect `AI Lab` before an API test and clean up after." | Runs `launch --wait` if stopped, captures a `list --json` baseline, runs `connect --group 'AI Lab' --wait --json`, and disconnects only newly opened tunnels afterward. |
| "Diagnose why `ClickHouse Edge` failed." | Runs `status --diagnostics --json -- 'ClickHouse Edge'` and returns `local_port_in_use` PID and process details, `linkQuality`, and home-redacted `recentStderr`. |
| "Add, move, or remove a key-auth forward." | Previews changes with `add --from-ssh '...' --dry-run --json`, `update --dry-run`, or `delete --dry-run`, requires five-item confirmation on destructive or live changes, and reads back state. |

### CLI reference

```sh
tunnelbar launch --wait --json
tunnelbar list --json
tunnelbar connect --group 'AI Lab' --wait --timeout 20 --json
tunnelbar status --diagnostics --json -- 'ClickHouse Edge'
tunnelbar add --from-ssh 'ssh -L 9000:127.0.0.1:9000 bastion.staging.example' --name 'Staging API' --group 'QA Sandbox' --dry-run --json
tunnelbar update --group 'Homelab' --dry-run --json -- 'Staging API'
tunnelbar delete --dry-run --json -- 'Staging API'
tunnelbar disconnect --json -- 'vLLM & Jupyter'
tunnelbar skill install --dry-run
```

Every config mutation supports `--dry-run` and routes through the running app as the single `ConfigStore` writer under `read_only_config` protection. The CLI rejects `--password` and `-R`, and keeps passwords and private key paths out of arguments, environment variables, and IPC responses.

## Install

### Homebrew

Install and upgrade TunnelBar from `willaaaaaaaaa/homebrew-tap`:

```sh
brew install --cask willaaaaaaaaa/tap/tunnelbar
brew upgrade --cask willaaaaaaaaa/tap/tunnelbar
```

The Cask downloads the Universal binary archive from GitHub Releases, verifies its SHA-256 digest, and symlinks `tunnelbar` onto `PATH`. See [compatibility and distribution](docs/design/compatibility-and-distribution.md#homebrew-cask-distribution) for tap automation and official `Homebrew/homebrew-cask` plans.

### Download from GitHub Releases

Requires macOS 14.0 (Sonoma) or newer on Apple silicon or Intel Macs.

1. Download `TunnelBar-<version>-universal-macos.zip` and `TunnelBar-<version>-universal-macos.zip.sha256` from [GitHub Releases](https://github.com/willaaaaaaaaa/TunnelBar/releases) into the same folder.
2. Verify the SHA-256 checksum before extracting:

```sh
shasum -a 256 -c TunnelBar-<version>-universal-macos.zip.sha256
```

3. After `shasum` prints `OK`, unzip the archive, drag `TunnelBar.app` into `/Applications`, and launch it.

> **First launch (ad hoc signed releases).** Release builds are currently ad hoc signed and not notarized by Apple. If macOS blocks the first launch because it cannot verify the developer, open **System Settings -> Privacy & Security**, click **Open Anyway**, and confirm **Open**. If macOS reports that the app is damaged or contains malware, stop and do not open it. See [Apple's guide to safely opening apps](https://support.apple.com/en-us/102445).

### Build from source

Requires macOS 14.0+ and full `Xcode.app` (Swift 6.0+). Running `swift test` requires Xcode's bundled XCTest framework rather than Command Line Tools alone.

```sh
git clone https://github.com/willaaaaaaaaa/TunnelBar.git
cd TunnelBar
swift test
./scripts/build_app.sh --release --run
./scripts/install_cli_and_skill.sh
```

Build a Universal (`arm64` and `x86_64`) app bundle at `dist/TunnelBar.app` without modifying `/Applications`:

```sh
./scripts/build_app.sh --universal
```

Run `./scripts/build_app.sh --help` for all build, signing, version, and install flags.

## Common topologies

| Group | Forwarding topology | What TunnelBar handles |
| --- | --- | --- |
| **`AI Lab`** (`vLLM & Jupyter`) | `127.0.0.1:8000,8888 -> h100.lab.example:2222 -> 127.0.0.1:8000,8888` (`-L` multi-rule) | Single `/usr/bin/ssh` session with atomic all-port readiness, 16-sample RTT sparkline, wake reconnect after sleep, and instant `open failed` alerts when a remote worker stops. |
| **`Homelab`** (`ClickHouse Edge`, `Forgejo Git`) | `127.0.0.1:8123 -> nas.home.example -> 127.0.0.1:8123` · `:3080 -> git.home.example -> :3000` | Identifies the colliding local process and PID via Darwin `proc_pidfdinfo`, offers one-click **Use :8124** recovery, and isolates optional password auth in `0o600` `credentials.json`. |
| **`Edge Proxy`** (`Lab SOCKS5`) | `SOCKS5 127.0.0.1:1080 -> jump.lab.example` (`-D`) | Exposes a per-app SOCKS5 endpoint for browsers or `curl --proxy socks5h://127.0.0.1:1080` without editing macOS system proxy settings, and inherits `~/.ssh/config` and `ProxyJump`. |
| **`QA Sandbox`** (agent-driven tests) | `tunnelbar connect --group 'QA Sandbox' --wait --json` | Wakes TunnelBar over `~/.tunnelbar/control.sock`, waits for socket readiness, handles structured failure JSON, and disconnects temporary tunnels after tests finish. |

## Security and privacy

- **Zero telemetry and zero unasked background traffic.** By default, TunnelBar sends zero background network requests. External packets leave your Mac only for `/usr/bin/ssh` tunnels you start, optional ICMP latency probes you enable (`probeConnectionQuality`, default `false`), or GitHub Releases update checks you trigger or opt into (`autoCheckForUpdates`, default `false`).
- **Isolated `0o600` files and symlink-safe persistence.** Tunnel definitions live in `~/.tunnelbar/config.json` inside a `0o700` directory with `0o600` atomic `O_EXCL`, `fsync`, and `rename` writes that preserve dotfile symlinks, write a one-time `.v2.bak` migration backup, and keep corrupt or newer-schema JSON read-only. Optional SSH passwords never enter `config.json`, CLI `argv`, or `Process.environment`. Saved passwords live in owner-only `0o600` `O_NOFOLLOW` `~/.tunnelbar/credentials.json` and are scrubbed immediately when a tunnel switches to key auth or is deleted.
- **Hardened `/usr/bin/ssh` invocation.** Every tunnel runs `/usr/bin/ssh -n -N` with `-L 127.0.0.1:<local>:<remoteBind>:<remote>` or `-D 127.0.0.1:<local>` rules plus `ClearAllForwardings=no`, `PermitLocalCommand=no`, `ControlMaster=no`, `ControlPath=none`, `ControlPersist=no`, `ForkAfterAuthentication=no`, `RemoteCommand=none`, `RequestTTY=no`, `ExitOnForwardFailure=yes`, and `--` before the target host to prevent option injection. TunnelBar's early self-executable `SSH_ASKPASS` mode rejects host-key and yes-or-no prompts so credentials are never echoed to non-password prompts.
- **Owner-only Unix-socket IPC (`~/.tunnelbar/control.sock`).** The CLI talks over an owner-only `0o600` Unix domain socket inside `0o700` `~/.tunnelbar/`. The server verifies peer effective UID on every connection with Darwin `LOCAL_PEERCRED` and enforces a 16 KiB frame cap. Requests cover status, diagnostics, connect, disconnect, and `--dry-run`-previewed key-auth CRUD (`add`, `update`, `delete`), and reject `--password`, `-R`, and read-only config writes without disclosing passwords or private key paths.
- **Argv-only orphan reclamation and single-instance lock.** Orphan cleanup parses Darwin `KERN_PROCARGS2` strictly up to `argc` (never inspecting process environment blocks) and verifies `uid`, `ppid == 1`, `/usr/bin/ssh`, and `SetEnv=TUNNELBAR_TUNNEL_ID=<UUID>` before `SIGTERM` and again before `SIGKILL`. An exclusive `O_CLOEXEC | O_NOFOLLOW` `flock` on `~/.tunnelbar/instance.lock` hands duplicate launches back to the running instance.
- **No macOS privacy permissions required by default.** TunnelBar never requests Accessibility, Input Monitoring, Screen Recording, Full Disk Access, browser cookie or Keychain access, or root helper privileges. The optional global popover shortcut uses Carbon `RegisterEventHotKey` with zero extra permissions. Enabling **Launch at Login** registers a user-level login item via `SMAppService`, and enabling **Notify on Failure & Recovery** (`notifyOnTunnelEvents`, default `false`) requests notification permission only when you enable it in **Settings -> General**.

## Supported platforms and verification

| Category | Status |
| --- | --- |
| Build target | macOS 14.0 (Sonoma) or later, Universal binary (`arm64` and `x86_64`), zero external Swift package dependencies. |
| Tested locally | Apple silicon (`arm64`), macOS 27.3 (Build 26C62), Swift 6.4.4 / Xcode.app (130 offline XCTests across 14 suites, Light and Dark snapshot and contrast verification, Universal bundle build, `codesign --verify --strict`, `lipo`, `xcrun vtool`, Homebrew Cask `ruby -c`, and Agent Skill validation). |
| Automated CI | GitHub Actions workflow targeting `macos-15` (Apple silicon) and `macos-26-intel` (Intel), running on push and pull requests. |
| Open runtime checks | Interactive GUI sessions on Intel Macs and on macOS 14 and 15. Issue reports from those environments are welcome. |
| Interface | English (default), Simplified Chinese (`zh-Hans`), and Follow macOS. |

## Docs

- [Architecture and state machine](docs/design/architecture.md)
- [Compatibility, releases, and Homebrew Cask](docs/design/compatibility-and-distribution.md)
- [Bundled coding-agent skill](skills/tunnelbar/SKILL.md)
- [Repository boundaries and commands](AGENTS.md)
- [Pull request workflow and review policy](CONTRIBUTING.md)
- [Private vulnerability reporting](SECURITY.md)
- [Release history](CHANGELOG.md)

## License

TunnelBar is released under the [MIT License](LICENSE). The license covers the source code, generated [app icon](assets/AppIcon.png), and project-owned UI screenshots in `assets/screenshots/`.
