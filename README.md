# TunnelBar — May your SSH tunnels never silently die.

> Every `ssh -L` and `ssh -D` port forward, visible and self-healing in your macOS menu bar.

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

Tiny native macOS 14+ menu bar app (`LSUIElement`, no idle Dock icon) written in Swift 6 with zero external dependencies that **keeps OpenSSH local port forwards (`ssh -L`) and local dynamic SOCKS5 proxies (`ssh -D`) visible, diagnosable, and automatically recovered**. TunnelBar drives macOS's built-in `/usr/bin/ssh`, inherits your `~/.ssh/config`, `ProxyJump`, and `ssh-agent` keys out of the box, supports multi-rule sessions and data-driven tunnel groups, and heals dropped tunnels across Wi-Fi switches, VPN reconnects, and laptop sleep.

**Scope & non-goals.** TunnelBar focuses strictly on local port forwarding (`-L`) and local dynamic SOCKS5 proxies (`-D`) on macOS using OpenSSH key/`ssh-agent` authentication or isolated `SSH_ASKPASS` password authentication. Remote port forwarding (`-R`), macOS system proxy edits, interactive MFA/OTP prompts, bundled third-party SSH stacks, and Linux/Windows builds are out of scope.

<p align="left">
  <img src="assets/screenshots/popover.png" alt="TunnelBar active in the macOS menu bar with its vibrancy popover showing collapsible AI Lab and Homelab groups, vLLM &amp; Jupyter multi-rule and Lab SOCKS5 port copy pills, live latency chips, uptimes, and one-click Use :8124 conflict recovery on ClickHouse Edge" width="476" />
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

The Cask downloads the Universal binary archive from GitHub Releases, verifies its SHA-256 digest, and symlinks `tunnelbar` onto your `PATH` automatically. Maintainers render updates with `./scripts/render_homebrew_cask.sh`. See [compatibility and distribution](docs/design/compatibility-and-distribution.md#homebrew-cask-distribution) for tap maintenance and the path to official `Homebrew/homebrew-cask`.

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

- **5-state menu bar icon, tactile popover & keyboard-first flow.** Distinct empty, connected, pending, failed, and idle vector icons with an optional active-tunnel counter, data-driven collapsible group headers (staying flat when no groups are assigned) with per-group switches and right-click submenus, single-click port copy pills (`:8000 → 8000 +1` / `SOCKS5 :1080`), 1-click **Use :`<freePort>`** conflict recovery, auto-hidden `⌘F` search (`> 5` tunnels), full keyboard navigation (`↑`/`↓`, `Space`, `Return`/`⌘C`, `⌘O`, `⌘E`, `⌘N`, `←`/`→`, `Esc`), and an optional permission-free Carbon global popover shortcut in **Settings → General**.
- **Multi-rule `-L` + `-D` sessions & zero-nag import.** Combine multiple local forwards (`-L`) and dynamic SOCKS5 proxies (`-D`) inside a single `/usr/bin/ssh` process with atomic all-port readiness detection, or populate new drafts in one click from a pasted `ssh` command or `~/.ssh/config` host preview with upfront config-forward collision warnings.
- **Unified Conduit & Telemetry Deck.** One elevated header deck combines live status, clickable local-to-SSH-to-target optical conduit bridges (with handshake pulse and hop-specific red/amber fault targeting), and a flush bottom recessed telemetry band with tabular RTT, jitter, rolling 30-packet loss, and an upgraded 16-sample sparkline (`Settings → General` or per-tunnel override).
- **Dual authentication without secret leaks.** Switch per tunnel between **Key Authentication** (`ssh-agent`, `~/.ssh/config`, or explicit identity file with `BatchMode=yes`) and **Password Authentication** (`NumberOfPasswordPrompts=1` + self-executable `SSH_ASKPASS` backed by `0o600` `credentials.json`, failing once on bad credentials instead of triggering `fail2ban` lockouts).
- **Socket-level readiness & tonal recessed `stderr` diagnostics.** Confirms all listening sockets in a single Darwin `proc_pidfdinfo` pass without sending synthetic TCP probe connections, surfaces live `open failed` remote-target refusal and port-shadowing warnings, and provides a one-click hardened `/usr/bin/ssh` command preview alongside a fault-tinted 64 KiB circular `stderr` log drawer.
- **Native Settings workspace, persistent drag-and-drop ordering, bilingual UI & update checks.** Native `.preference` toolbar (`Tunnels`, `General`, `About`) with persistent drag-and-drop reordering of tunnels (within a group, across groups, onto group headers, or in flat mode) and group headers without interrupting active SSH sessions, live restart-free switching between English (`en`), Simplified Chinese (`zh-Hans`), and Follow macOS, Launch at Login (`SMAppService`), opt-in coalesced macOS failure & recovery notifications (**Settings → General**, default `off`, 3-second burst coalescing, banner click jumps straight to the tunnel's diagnostics log), and opt-in GitHub Releases update checks with one-click Homebrew upgrade command copy.
- **Safe CLI control & bundled Agent Skill.** Silently launch TunnelBar (`tunnelbar launch --wait --json`), inspect status and diagnostics (`tunnelbar list --json`, `tunnelbar status --diagnostics --json`), toggle tunnels or groups (`connect --wait`, `disconnect`), and manage key-auth configurations (`add`, `update`, `delete` with `--dry-run` preview) over an owner-only `0o600` Unix socket (`~/.tunnelbar/control.sock`) verified via Darwin `LOCAL_PEERCRED` with zero Dock icon flash. Every `TunnelBar.app` bundles a version-matched [`skills/tunnelbar/SKILL.md`](skills/tunnelbar/SKILL.md) exposed offline via `tunnelbar skill install` and `tunnelbar skill show`, alongside `npx skills add` and `gh skill install`.

<p align="left">
  <img src="assets/screenshots/settings.png" alt="TunnelBar Settings Tunnels workspace showing AI Lab and Homelab grouped sidebar rows, vLLM &amp; Jupyter selected with the unified Optical Mint-Cyan Conduit and Telemetry Deck, 18 ms live RTT sparkline, inline group assignment, and multi-rule :8000 and :8888 local forwarding" width="840" />
</p>

<p align="left">
  <img src="assets/screenshots/diagnostics.png" alt="TunnelBar Settings Tunnels workspace showing ClickHouse Edge in Homelab with Password Authentication, one-click Use :8124 free-port conflict recovery, left-hop red conduit fault targeting, hardened OpenSSH command preview, and the tonal recessed stderr log drawer" width="840" />
</p>

## CLI & coding agents

Homebrew installs `tunnelbar` onto your `PATH` automatically, or you can invoke `/Applications/TunnelBar.app/Contents/MacOS/TunnelBar` directly. Live control commands talk to the running TunnelBar app over `~/.tunnelbar/control.sock` (`0o600`, verified via Darwin `LOCAL_PEERCRED`) without flashing a Dock icon. Offline `tunnelbar skill` commands read the skill bundled inside `TunnelBar.app` without starting the GUI.

### Install the Agent Skill

TunnelBar ships a companion Agent Skill ([`skills/tunnelbar/SKILL.md`](skills/tunnelbar/SKILL.md)) so coding agents can wake TunnelBar silently, inspect `linkQuality` and sanitized `recentStderr` diagnostics, preview key-auth config changes with `--dry-run`, and clean up temporary tunnels.

**Community cross-agent installers.** Install from GitHub with no extra setup. Use `skills.sh` for Claude Code, Codex, Cursor, Antigravity, OpenCode, and other compatible agents, or use GitHub CLI's `gh skill` preview:

```sh
npx skills add willaaaaaaaaa/TunnelBar
gh skill install willaaaaaaaaa/TunnelBar
```

**Offline from `TunnelBar.app`.** Install directly from the app bundle with no Node.js and no repository clone. Every packaged `TunnelBar.app` includes the exact version-matched `skills/tunnelbar/SKILL.md` in `Contents/Resources/skills/tunnelbar/`:

```sh
tunnelbar skill install
tunnelbar skill install --dry-run
tunnelbar skill install --skill-dir ~/.claude/skills
tunnelbar skill show
```

`tunnelbar skill install` auto-detects local Agent skill directories among `~/.agents/skills`, `~/.claude/skills`, `~/.codex/skills`, and `~/.gemini/config/skills` and installs a clean regular-file copy. Pass `--skill-dir <dir>` to target a specific directory, `--dry-run` to preview changes, or `--json` for structured output. `tunnelbar skill show` prints the bundled `SKILL.md` Markdown verbatim and accepts `--json`. Add a short rule in a repository `AGENTS.md` telling agents to run `tunnelbar skill show` before calling `tunnelbar` when you prefer not to install global skill files.

**Source-build contributors.** Building and installing from source with `./scripts/build_app.sh --release --run` bypasses Homebrew Cask's `binary` symlink. Run `./scripts/install_cli_and_skill.sh` (`--help` lists `--dry-run`, `--only-cli`, `--only-skill`, `--bin-dir`, and `--skill-dir`) to link `tunnelbar` onto your `PATH` and install `skills/tunnelbar` from your checkout.

### Day-to-day agent prompts

Once the skill is installed, ask your agent in plain language without memorizing CLI flags:

- "Connect the `AI Lab` group in TunnelBar and wait until `vLLM & Jupyter` is listening on port 8000."
- "Diagnose why `ClickHouse Edge` failed in TunnelBar and tell me which process holds the port or what SSH logged."
- "Add a `Staging API` forward in TunnelBar to `bastion.staging.example` from local port 9000 to `127.0.0.1:9000`, and show a preview before saving."

### CLI commands

```sh
tunnelbar launch --wait --json
tunnelbar list --json
tunnelbar connect --wait --timeout 20 --json -- 'vLLM & Jupyter'
tunnelbar connect --group 'AI Lab' --wait --json
tunnelbar status --diagnostics --json -- 'vLLM & Jupyter'
tunnelbar add --name 'Staging API' --group 'QA Sandbox' --host 'bastion.staging.example' -L '9000:127.0.0.1:9000' --dry-run --json
tunnelbar update --group 'Homelab' --dry-run --json -- 'Staging API'
tunnelbar delete --dry-run --json -- 'Staging API'
tunnelbar disconnect --json -- 'vLLM & Jupyter'
```

Every config mutation (`add`, `update`, `delete`, plus `add --from-ssh '<ssh-cmd>'`) supports `--dry-run` preview and routes through the running app as the single `ConfigStore` writer while enforcing `read_only_config` protection. Passwords are never accepted via CLI arguments or environment variables and are never exposed in IPC responses. Configure password auth in TunnelBar Settings UI. Remote `-R` forwarding and raw `ssh` execution remain forbidden.

## Common scenarios

| Scenario | Forwarding topology | What TunnelBar handles |
| --- | --- | --- |
| **`AI Lab`** — GPU inference & notebooks (`vLLM & Jupyter`) | `127.0.0.1:8000,8888 -> h100-01.lab.example:2222 -> 127.0.0.1:8000,8888` (`-L` multi-rule) | Single `/usr/bin/ssh` session with atomic all-port readiness, live RTT sparkline, wake reconnect after sleep, and instant `open failed` alerts when a remote worker stops. |
| **`Homelab`** — self-hosted analytics & Git (`ClickHouse Edge`, `Forgejo Git`) | `127.0.0.1:8123 -> nas.home.example -> 127.0.0.1:8123` · `:3080 -> git.home.example -> :3000` | Names the exact colliding local process and PID via Darwin `proc_pidfdinfo`, offers 1-click **Use :8124** recovery, and isolates optional password auth in `0o600` `credentials.json`. |
| **`Edge Proxy`** — scoped local SOCKS5 gateway (`Lab SOCKS5`) | `SOCKS5 127.0.0.1:1080 -> jump.lab.example` (`-D`) | Exposes a per-app SOCKS5 endpoint for browsers or `curl --proxy socks5h://127.0.0.1:1080` without touching macOS system proxy settings, inheriting `~/.ssh/config` and `ProxyJump`. |
| **`QA Sandbox`** — agent-driven ephemeral test environments | `tunnelbar connect --group "QA Sandbox" --wait --json` | Coding agents and test scripts bring up pre-configured staging groups over `~/.tunnelbar/control.sock`, wait for socket readiness, handle structured failure JSON, and disconnect cleanly after tests finish. |

## Security and privacy

- **Zero telemetry, zero unasked background traffic.** By default, TunnelBar makes zero background network requests. External packets leave your Mac strictly for `/usr/bin/ssh` tunnels you start, optional ICMP latency probes you enable (`probeConnectionQuality`, default `false`), or GitHub Releases update checks you trigger or opt into (`autoCheckForUpdates`, default `false`).
- **Isolated `0o600` files & symlink-safe persistence.** Tunnel definitions live in `~/.tunnelbar/config.json` (`0o700` directory, `0o600` atomic `O_EXCL` + `fsync` + `rename` writes preserving dotfile symlinks, one-time v1/v2-to-v3 backup migration, and read-only protection on corrupt or newer-schema JSON). Optional SSH passwords never enter `config.json`, CLI `argv`, or `Process.environment`; they live separately in owner-only `0o600` `O_NOFOLLOW` `~/.tunnelbar/credentials.json` and are scrubbed immediately when a tunnel switches to key auth or is deleted.
- **Hardened `/usr/bin/ssh` invocation.** Every tunnel launches `/usr/bin/ssh -n -N` with `-L 127.0.0.1:<local>:<remoteBind>:<remote>` and/or `-D 127.0.0.1:<local>` rules plus `ClearAllForwardings=no`, `PermitLocalCommand=no`, `ControlMaster=no`, `ControlPath=none`, `ControlPersist=no`, `ForkAfterAuthentication=no`, `RemoteCommand=none`, `RequestTTY=no`, `ExitOnForwardFailure=yes`, and `--` before the target host to block option injection. TunnelBar's early self-executable `SSH_ASKPASS` mode strictly rejects host-key/yes-no prompts so credentials are never echoed to non-password prompts.
- **Owner-only Unix-socket IPC (`~/.tunnelbar/control.sock`).** The local CLI talks exclusively to an owner-only `0o600` Unix domain socket inside `0o700` `~/.tunnelbar/`, verifying peer effective UID on every connection with Darwin `LOCAL_PEERCRED`, enforcing a 16 KiB frame cap, and scoping control to status/diagnostics, connect/disconnect, and `--dry-run`-previewed key-auth tunnel CRUD (`add`/`update`/`delete`) while rejecting `--password`, `-R`, and read-only config writes with zero password or private-key disclosure.
- **Argv-only orphan reclamation & single-instance lock.** Orphan cleanup parses Darwin `KERN_PROCARGS2` strictly up to `argc` (never inspecting process environment blocks) and verifies `uid`, `ppid == 1`, `/usr/bin/ssh`, and `SetEnv=TUNNELBAR_TUNNEL_ID=<UUID>` before `SIGTERM` and again before `SIGKILL`. An exclusive `O_CLOEXEC | O_NOFOLLOW` `flock` on `~/.tunnelbar/instance.lock` hands duplicate launches back to the running instance cleanly.
- **macOS permissions (none required by default).** TunnelBar does not request Accessibility, Input Monitoring, Screen Recording, Full Disk Access, browser cookie/Keychain access, or root helper privileges — even the optional global popover shortcut uses Carbon `RegisterEventHotKey` with zero extra permissions. Enabling **Launch at Login** registers a standard user-level login item via `SMAppService`, and enabling **Notify on Failure & Recovery** (`notifyOnTunnelEvents`, default `false`) requests macOS notification permission strictly when you turn the toggle on in **Settings → General**.

## Supported platforms and verification

| Category | Status |
| --- | --- |
| Build target | macOS 14.0 (Sonoma) or later; Universal binary (`arm64` and `x86_64`); zero external Swift package dependencies. |
| Tested locally | Apple silicon (`arm64`), macOS 27.3 (Build 26C62), Swift 6.4.4 / Xcode.app (114 offline XCTests across 13 suites, Light/Dark snapshot and contrast verification, Universal bundle build, `codesign --verify --strict`, `lipo`, `xcrun vtool`, Homebrew Cask `ruby -c`, and Agent Skill validation). |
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
