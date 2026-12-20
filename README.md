# TunnelBar — May your SSH tunnels never silently die.

> Every `ssh -L` port forward, visible and self-healing in your macOS menu bar.

**English** · [简体中文](README.zh-CN.md) · [Install](#install) · [Features](#features) · [Security & Privacy](#security-and-privacy) · [Build from source](#build-from-source) · [Releases](https://github.com/willaaaaaaaaa/TunnelBar/releases) · [Changelog](CHANGELOG.md)

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-0a0a0c?style=flat-square)](docs/design/compatibility-and-distribution.md)
[![Universal Binary](https://img.shields.io/badge/arch-arm64_%7C_x86__64-1f2937?style=flat-square)](docs/design/compatibility-and-distribution.md)
[![Swift 6.0](https://img.shields.io/badge/Swift-6.0-f05138?style=flat-square)](Package.swift)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-16a34a?style=flat-square)](Package.swift)
[![OpenSSH Native](https://img.shields.io/badge/engine-%2Fusr%2Fbin%2Fssh-0284c7?style=flat-square)](docs/design/architecture.md)
[![License: MIT](https://img.shields.io/badge/license-MIT-2563eb?style=flat-square)](LICENSE)

<p align="left">
  <img src="assets/AppIcon.png" alt="TunnelBar app icon" width="84" />
</p>

Tiny native macOS 14+ menu bar app (`LSUIElement`, no idle Dock icon) written in Swift 6 with zero external dependencies that **keeps OpenSSH local port forwards (`ssh -L`) visible, diagnosable, and automatically recovered**. TunnelBar drives macOS's built-in `/usr/bin/ssh`, inherits your `~/.ssh/config`, `ProxyJump`, and `ssh-agent` keys out of the box, and heals dropped tunnels across Wi-Fi switches, VPN reconnects, and laptop sleep.

**Scope & non-goals.** TunnelBar focuses strictly on local port forwarding (`-L`) on macOS using OpenSSH key/`ssh-agent` authentication or isolated `SSH_ASKPASS` password authentication. Remote port forwarding (`-R`), dynamic SOCKS proxies (`-D`), interactive MFA/OTP prompts, bundled third-party SSH stacks, and Linux/Windows builds are out of scope.

<p align="left">
  <img src="assets/screenshots/popover.png" alt="TunnelBar active in the macOS menu bar with its vibrancy popover showing connected tunnels, live latency chips, uptimes, and inline local port-conflict PID diagnostics" width="476" />
</p>

## Why

- **No more silent zombie tunnels.** A terminal tab running `ssh -N -L` often looks alive long after laptop sleep or a Wi-Fi switch kills its socket — TunnelBar watches path reachability (`NWPathMonitor`) and outbound socket interfaces (`getifaddrs`), pauses backoff while offline without burning retry attempts, and reconnects proactively after sleep exceeds `ServerAliveInterval`.
- **Zero buried terminal tabs.** Every tunnel's status, `:local → remote` mapping, optional latency chip, and live uptime sits one click away in the menu bar — toggle single forwards, **Connect All**, or right-click any card to copy `http://127.0.0.1:<port>`, open it in your browser, or copy the hardened `ssh` command.
- **Exact failure reasons, not silent exit codes.** A per-tunnel 64 KiB circular `stderr` buffer and classifier separate transient network drops from configuration errors — naming the exact owning process and PID on local port conflicts (inspected in-process via Darwin `proc_pidfdinfo`), `~/.ssh/config` forward conflicts, auth failures, and host-key mismatches.
- **Clean exits, zero leaked orphans.** Quitting drains and terminates TunnelBar's own SSH process groups cleanly; recovering from a force-quit or crash reclaims only `ppid == 1` `/usr/bin/ssh` processes owned by your UID carrying TunnelBar's `KERN_PROCARGS2` argv UUID marker, never touching unrelated SSH sessions.
- **Reuses your OpenSSH trust boundary.** No embedded third-party SSH library — TunnelBar invokes `/usr/bin/ssh` with hardened flags, resolves `SSH_AUTH_SOCK` via `launchctl` so Apple Keychain keys and `~/.ssh/config` aliases work immediately, and isolates optional saved passwords in `0o600` `O_NOFOLLOW` `~/.tunnelbar/credentials.json`.

## Install

### Download from GitHub Releases

Requires macOS 14.0 (Sonoma) or newer (Universal binary for Apple silicon and Intel Macs).

1. Download `TunnelBar-<version>-universal-macos.zip` and `TunnelBar-<version>-universal-macos.zip.sha256` from [GitHub Releases](https://github.com/willaaaaaaaaa/TunnelBar/releases) into the same folder.
2. Verify the SHA-256 checksum before extracting:

```sh
shasum -a 256 -c TunnelBar-<version>-universal-macos.zip.sha256
```

3. After `shasum` prints `OK`, unzip the archive, drag `TunnelBar.app` into `/Applications`, and launch it.

> **First launch (ad hoc signed releases).** Release builds are currently ad hoc signed and not notarized by Apple. If macOS blocks the first launch because it cannot verify the developer, open **System Settings → Privacy & Security**, click **Open Anyway**, and confirm **Open**. If macOS reports that the app is damaged or contains malware, stop and do not open it. See [Apple's guide to safely opening apps](https://support.apple.com/en-us/102445).

### Homebrew

Install and upgrade TunnelBar via the custom Homebrew Tap (`willaaaaaaaaa/homebrew-tap`):

```sh
brew install --cask willaaaaaaaaa/tap/tunnelbar
brew upgrade --cask willaaaaaaaaa/tap/tunnelbar
```

The Cask downloads the Universal binary archive from GitHub Releases and verifies its SHA-256 digest. Maintainers render updates with `./scripts/render_homebrew_cask.sh`. See [compatibility and distribution](docs/design/compatibility-and-distribution.md#homebrew-cask-distribution) for tap maintenance and the path to official `Homebrew/homebrew-cask`.

### Build from source

Requires macOS 14.0+ and full `Xcode.app` (Swift 6.0+; `swift test` requires Xcode's bundled XCTest framework rather than Command Line Tools alone).

```sh
git clone https://github.com/willaaaaaaaaa/TunnelBar.git
cd TunnelBar
swift test
./scripts/build_app.sh --release --run
```

Build a Universal (`arm64` + `x86_64`) app bundle into `dist/TunnelBar.app` without modifying `/Applications`:

```sh
./scripts/build_app.sh --universal
```

Run `./scripts/build_app.sh --help` for all build, version, and install flags.

### macOS first run

- Load your SSH key into `ssh-agent` if using key authentication (for example `ssh-add --apple-use-keychain ~/.ssh/id_ed25519`), or select **Password Authentication** per tunnel.
- Click the TunnelBar arch icon in your menu bar and choose `+` (**New Tunnel**) or open **Settings…** (`⌘,`).
- Enter a tunnel name, SSH host (or `~/.ssh/config` alias), authentication credentials, local port, and remote port, then save and toggle it on.
- Right-click any connected card in the popover to copy `http://127.0.0.1:<localPort>` or open it in your browser; optionally turn on **Probe connection latency & packet loss** in **Settings → General** (or override per tunnel).

## Features

- **5-state menu bar icon & vibrancy popover.** Distinct empty, connected, pending, failed, and idle vector icons with an optional active-tunnel counter, semantic remote-port service badges (`database`, `cache`, `web`, `devServer`, `remoteShell`), deterministic card sizing that never clips header or footer actions, and right-click context menus.
- **Opt-in live link-quality telemetry.** Measure round-trip latency, jitter, and rolling 30-packet loss (`Settings → General` or per-tunnel override) using `ssh -G` / `ProxyJump` first-hop resolution, 5s visible / 25s background ICMP probing, ping-blocked firewall detection (`.icmpBlocked`), compact menu-bar signal chips, and a 4-column telemetry card with a 16-sample RTT sparkline.
- **Interactive `Local → SSH → Remote` topology & draft staging.** Click the **Local** node to copy `127.0.0.1:<port>`, validate duplicate local ports across all saved tunnels before saving, duplicate existing tunnels, and stage edits safely on live connections (**Apply & Reconnect** or **Revert**).
- **Dual authentication without secret leaks.** Switch per tunnel between **Key Authentication** (`ssh-agent`, `~/.ssh/config`, or explicit identity file with `BatchMode=yes`) and **Password Authentication** (`NumberOfPasswordPrompts=1` + self-executable `SSH_ASKPASS` backed by `0o600` `credentials.json`, failing once on bad credentials instead of triggering `fail2ban` lockouts).
- **Socket-level readiness & live `stderr` diagnostics.** Confirms listening sockets via Darwin `proc_pidfdinfo` without sending synthetic TCP probe connections to your remote service, surfaces live `open failed` remote-target refusal and port-shadowing warnings, and provides a one-click hardened `/usr/bin/ssh` command preview alongside a 64 KiB circular `stderr` log drawer.
- **Native Settings workspace, instant bilingual UI & update checks.** Native `.preference` toolbar (`Tunnels`, `General`, `About`) with live restart-free switching between English (`en`), Simplified Chinese (`zh-Hans`), and Follow macOS, Launch at Login (`SMAppService`), and opt-in GitHub Releases update checks with one-click Homebrew upgrade command copy.

<p align="left">
  <img src="assets/screenshots/settings.png" alt="TunnelBar Settings Tunnels workspace showing a connected Postgres tunnel with live RTT, jitter, packet-loss telemetry, 16-sample latency sparkline, clickable port topology, and Key Authentication" width="840" />
</p>

<p align="left">
  <img src="assets/screenshots/diagnostics.png" alt="TunnelBar Settings Tunnels workspace showing Password Authentication, local port-conflict PID identification, hardened OpenSSH command preview, and the auto-expanded stderr log drawer" width="840" />
</p>

## Common scenarios

| Scenario | Forwarding topology | What TunnelBar handles |
| --- | --- | --- |
| Private databases behind a bastion | `127.0.0.1:15432 -> db.example.com:2222 -> 127.0.0.1:5432` | Auto-connect on launch, live RTT sparkline, and proactive wake reconnect after laptop sleep. |
| Staging web apps, Grafana, Kibana, or internal admin UIs | `127.0.0.1:8080 -> staging-jump -> 127.0.0.1:8080` | `~/.ssh/config` alias inheritance plus right-click **Copy URL** and **Open in Browser** from the menu bar. |
| Remote GPU boxes, Jupyter, or headless dev servers | `127.0.0.1:8888 -> gpu-box -> 127.0.0.1:8888` | Real-time warning banner when the remote target port refuses forwarded connections (`open failed`). |
| Parallel microservices sharing local dev ports | Cross-tunnel local port validation & pre-flight check | Blocks duplicate saved ports up front and names the exact local process and PID occupying a busy port. |

## Security and privacy

- **Zero telemetry, zero unasked background traffic.** By default, TunnelBar makes zero background network requests. External packets leave your Mac strictly for `/usr/bin/ssh` tunnels you start, optional ICMP latency probes you enable (`probeConnectionQuality`, default `false`), or GitHub Releases update checks you trigger or opt into (`autoCheckForUpdates`, default `false`).
- **Isolated `0o600` files & symlink-safe persistence.** Tunnel definitions live in `~/.tunnelbar/config.json` (`0o700` directory, `0o600` atomic `O_EXCL` + `fsync` + `rename` writes preserving dotfile symlinks, one-time v1-to-v2 backup migration, and read-only protection on corrupt or newer-schema JSON). Optional SSH passwords never enter `config.json`, CLI `argv`, or `Process.environment`; they live separately in owner-only `0o600` `O_NOFOLLOW` `~/.tunnelbar/credentials.json` and are scrubbed immediately when a tunnel switches to key auth or is deleted.
- **Hardened `/usr/bin/ssh` invocation.** Every tunnel launches `/usr/bin/ssh -n -N -L 127.0.0.1:<local>:<remoteBind>:<remote>` with `ClearAllForwardings=no`, `PermitLocalCommand=no`, `ControlMaster=no`, `ControlPath=none`, `ControlPersist=no`, `ForkAfterAuthentication=no`, `RemoteCommand=none`, `RequestTTY=no`, `ExitOnForwardFailure=yes`, and `--` before the target host to block option injection. TunnelBar's early self-executable `SSH_ASKPASS` mode strictly rejects host-key/yes-no prompts so credentials are never echoed to non-password prompts.
- **Argv-only orphan reclamation & single-instance lock.** Orphan cleanup parses Darwin `KERN_PROCARGS2` strictly up to `argc` (never inspecting process environment blocks) and verifies `uid`, `ppid == 1`, `/usr/bin/ssh`, and `SetEnv=TUNNELBAR_TUNNEL_ID=<UUID>` before `SIGTERM` and again before `SIGKILL`. An exclusive `O_CLOEXEC | O_NOFOLLOW` `flock` on `~/.tunnelbar/instance.lock` hands duplicate launches back to the running instance cleanly.
- **macOS permissions (none required).** TunnelBar does not request Accessibility, Screen Recording, Full Disk Access, browser cookie/Keychain access, or root helper privileges. Enabling **Launch at Login** registers a standard user-level login item via `SMAppService`.

## Supported platforms and verification

| Category | Status |
| --- | --- |
| Build target | macOS 14.0 (Sonoma) or later; Universal binary (`arm64` and `x86_64`); zero external Swift package dependencies. |
| Tested locally | Apple silicon (`arm64`), macOS 27.3 (Build 26C62), Swift 6.4.4 / Xcode.app (77 offline XCTests across 10 suites, Universal bundle build, `codesign --verify --strict`, `lipo`, and `xcrun vtool`). |
| Automated CI | GitHub Actions workflow targeting `macos-15` (Apple silicon) and `macos-26-intel` (Intel); runs on push and pull requests once hosted on GitHub. |
| Open runtime checks | Interactive GUI sessions on Intel Macs and on macOS 14 / 15. Issue reports from those environments are welcome. |
| Interface | English (default), Simplified Chinese (`zh-Hans`), and Follow macOS. |

## Docs

- Architecture & state machine: [docs/design/architecture.md](docs/design/architecture.md)
- Compatibility, Releases & Homebrew Cask: [docs/design/compatibility-and-distribution.md](docs/design/compatibility-and-distribution.md)
- Repository boundaries & commands: [AGENTS.md](AGENTS.md)
- Pull request workflow & review policy: [CONTRIBUTING.md](CONTRIBUTING.md)
- Private vulnerability reporting: [SECURITY.md](SECURITY.md)
- Release history: [CHANGELOG.md](CHANGELOG.md)

## License

TunnelBar is released under the [MIT License](LICENSE). The license covers the source code, generated [app icon](assets/AppIcon.png), and project-owned UI screenshots in `assets/screenshots/`.
