# TunnelBar

> 面向 macOS 14+ 的原生菜单栏 OpenSSH `-L` 本地端口转发与 `-D` 动态 SOCKS5 代理管理工具，基于 Swift 6 零外部依赖构建，支持断线自动重连、延迟丢包诊断及内置 CLI 与编程 Agent Skill。

[English](README.md) · **简体中文** · [快速上手](#快速上手) · [为什么选择 TunnelBar](#为什么选择-tunnelbar) · [核心亮点](#核心亮点) · [编程 Agent 与 CLI](#编程-agent-与-cli) · [安装指南](#安装指南) · [安全与隐私](#安全与隐私) · [Releases](https://github.com/willaaaaaaaaa/TunnelBar/releases) · [更新日志](CHANGELOG.md)

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-0a0a0c?style=flat-square)](docs/design/compatibility-and-distribution.md)
[![Universal arm64 | x86_64](https://img.shields.io/badge/Universal-arm64_%7C_x86__64-1f2937?style=flat-square)](docs/design/compatibility-and-distribution.md)
[![Swift 6.0](https://img.shields.io/badge/Swift-6.0-f05138?style=flat-square)](Package.swift)
[![0 Dependencies](https://img.shields.io/badge/dependencies-0-16a34a?style=flat-square)](Package.swift)
[![Engine /usr/bin/ssh](https://img.shields.io/badge/engine-%2Fusr%2Fbin%2Fssh-0284c7?style=flat-square)](docs/design/architecture.md)
[![Agent Skill v2.0](https://img.shields.io/badge/Agent_Skill-v2.0-0d9488?style=flat-square)](skills/tunnelbar/SKILL.md)
[![License MIT](https://img.shields.io/badge/license-MIT-2563eb?style=flat-square)](LICENSE)

<p align="center">
  <img src="assets/screenshots/hero-zh.png" alt="TunnelBar 宣传横幅，展示后层 vLLM &amp; Jupyter 实时延迟卡片与前层深色菜单栏弹窗（含 AI Lab、Homelab 分组与改用 :8124 冲突恢复）" width="888" />
</p>

**适用范围与非目标。** TunnelBar 专注于 macOS 14.0+ 平台，通过系统 `/usr/bin/ssh`（密钥/`ssh-agent` 认证或 `0o600` 隔离的 `SSH_ASKPASS` 密码认证）管理本地端口转发（`-L`）与本地动态 SOCKS5 代理（`-D`）。远程端口转发（`-R`）、修改 macOS 系统全局代理、交互式 MFA/OTP 终端弹窗、内置第三方 SSH 协议库以及 Linux/Windows 平台不在本项目范围内。

## 快速上手

```sh
brew install --cask willaaaaaaaaa/tap/tunnelbar
tunnelbar skill install   # 或使用社区跨宿主安装器: npx skills add willaaaaaaaaa/TunnelBar
```

安装后打开菜单栏中的 TunnelBar，即可直接复用本机 `~/.ssh/config` 与 `ssh-agent` 建立隧道。当前发布包采用 ad hoc 签名，可查阅[从 GitHub Releases 下载](#从-github-releases-下载)了解 SHA-256 校验与首次启动步骤，或通过 Xcode [从源码构建](#从源码构建)。

## 为什么选择 TunnelBar

| 痛点场景 | 传统终端 `ssh -N` | TunnelBar |
| --- | --- | --- |
| **合盖休眠与切换 Wi-Fi** | 连接早已断流却在终端假死挂起，切网后只能手动翻找标签页重启。 | 同时监听 `NWPathMonitor` 网络路径与 `getifaddrs` 出站网卡，离线暂停退避不消耗重试配额，休眠达到或超过 `ServerAliveInterval` 唤醒后主动重连。 |
| **本地端口已被占用** | 仅报泛化 bind 错误后退出，还需另开终端执行 `lsof` 排查占用源。 | 通过 Darwin `proc_pidfdinfo` 在进程内直接定位占用进程名与 PID，并提供一键 **改用 :`<可用端口>`** 自愈。 |
| **多端口与 SOCKS5 组合场景** | 每个端口开一个散乱终端标签页，无法按项目分组、批量启停或单点拷贝地址。 | 单条 `/usr/bin/ssh` 会话同时承载多条 `-L` 与 `-D` 规则，单次遍历完成全端口就绪探测，支持可折叠分组与单击拷贝端口胶囊。 |
| **退出或异常崩溃清理** | 终端异常退出或强杀后残留失管的后台孤儿 `ssh` 进程，持续霸占端口。 | 退出时同步排空进程组；崩溃重启仅回收匹配当前 UID、`ppid == 1` 且携带 `KERN_PROCARGS2` 参数区 UUID 标记的 `/usr/bin/ssh` 进程。 |
| **编程 Agent 与自动化脚本** | Agent 后台裸跑 `ssh`、`sleep` 盲等端口就绪，甚至尝试读取私钥或密码文件。 | 基于 `0o600` `~/.tunnelbar/control.sock`（`LOCAL_PEERCRED` 同用户校验）与内置 Agent Skill，实现静默唤醒、`--wait` 阻塞就绪、脱敏诊断及 `--dry-run` 密钥配置增删改。 |

## 核心亮点

### 菜单栏极速操控与明暗自适应外观

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/popover-dark-zh.png" />
    <img src="assets/screenshots/popover-zh.png" alt="TunnelBar 菜单栏弹窗，展示 AI Lab 与 Homelab 分组、多规则端口拷贝胶囊、实时时延信号条与一键改用 :8124 冲突恢复" width="400" />
  </picture>
</p>

- **即开即用的菜单栏控制面板（`LSUIElement` 常驻无 Dock 图标）。** 单击切换单条隧道或整组连接，点击端口胶囊直接拷贝本地地址，并随系统或 GitHub 页面主题自动呈现浅色或深色光学外观。
- **全键盘导航与免权限全局热键。** 弹窗支持完整键盘操作（`↑`/`↓`、`Space`、`Return`/`⌘C`、`⌘O`、`⌘E`、`⌘N`、`⌘F`、`Esc`），并可在 **设置 -> 通用** 中绑定无需辅助功能授权的 Carbon 全局快捷键。

### 拓扑状态、实时延迟与多端口转发

<p align="center">
  <img src="assets/screenshots/settings-zh.png" alt="TunnelBar 设置窗口隧道页，展示 AI Lab 与 Homelab 分组侧边栏、vLLM &amp; Jupyter（ml@h100.lab.example:2222）一体化光学薄荷青链路与遥测仪表盘、18 ms 实时 RTT 趋势图以及 :8000 与 :8888 多规则本地转发配置" width="840" />
</p>

- **直观的拓扑与实时延迟面板。** 顶部单卡呈现 `本地 -> SSH -> 目标` 三跳拓扑，支持单击端点拷贝与具体故障跳红橙提示，底部内嵌实时连接质量、往返延迟、抖动、30 包滚动丢包率与 16 点趋势图（在 **设置 -> 通用** 或单条隧道开启）。
- **单会话多规则 `-L` 与 `-D`。** 在同一 `/usr/bin/ssh` 进程内组合多条本地端口转发与动态 SOCKS5 代理，借助 Darwin `proc_pidfdinfo` 单趟确认全部监听端口就绪，不发送任何虚假 TCP 探测连接。
- **零打扰导入。** 一键解析粘贴的完整 `ssh -L/-D` 命令或扫描 `~/.ssh/config` 主机别名（支持 `Include` 通配），通过按需 `ssh -G` 提前预警本地配置转发冲突，打开页面时不读取剪贴板。
- **折叠分组工作区与持久化拖拽排序。** 数据驱动的可折叠分组在无分组时保持平铺列表，侧边栏支持直接拖拽调整隧道与分组顺序且不断开活跃 SSH 连接。
- **双语原生 macOS 体验。** 采用 `LSUIElement` 菜单栏形态（常驻无 Dock 图标），支持英文、简体中文（`zh-Hans`）与跟随系统免重启即时切换，集成登录时启动（`SMAppService`）、3 秒聚合的故障与恢复系统通知以及按需 GitHub Releases 更新检查。

### 一键端口冲突自愈与加固诊断

<p align="center">
  <img src="assets/screenshots/diagnostics-zh.png" alt="TunnelBar 设置窗口诊断视图，展示 Homelab 分组中的 ClickHouse Edge（ops@nas.home.example）、密码认证、一键改用 :8124 冲突恢复、左跳红色故障连线定位、加固 OpenSSH 启动命令预览与同色调内凹高亮 stderr 日志抽屉" width="840" />
</p>

- **端口冲突一键改绑。** 通过 Darwin `proc_pidfdinfo` 在进程内直接识别冲突端口的占用进程名与 PID，点击 **改用 :8124** 即可自动改绑至相邻空闲端口并重连。
- **免触发 `fail2ban` 的双认证隔离。** 单隧道可选 **密钥认证**（`BatchMode=yes`，通过 `launchctl` 自动继承 `ssh-agent` 与 `~/.ssh/config`）或 **密码认证**（`NumberOfPasswordPrompts=1` 配合应用自身 `SSH_ASKPASS` 读取 `0o600` `O_NOFOLLOW` `credentials.json`，密码错误仅失败一次，不循环重试锁死账号）。
- **远端拒连与本地端口遮蔽告警。** 即使 SSH 通道本身在线，也能实时捕获远端服务未启动导致的 `open failed` 拒连与本地 `0.0.0.0` 端口遮蔽风险。
- **同色调内凹 `stderr` 日志抽屉。** 每条隧道独立维护 64 KiB 循环缓冲区并对故障行着色高亮，支持一键拷贝脱敏后的加固 `/usr/bin/ssh` 命令。

## 编程 Agent 与 CLI

`tunnelbar` 在初始化 `NSApplication` 前直接通过 `~/.tunnelbar/control.sock`（`0o600`，Darwin `LOCAL_PEERCRED` 校验 UID）收发单行 JSON，耗时约 5 ms，全程不闪现 Dock 图标。离线 `tunnelbar skill` 命令直接读取 `TunnelBar.app` 内置 Skill，无需启动图形界面；通过 Homebrew 安装会自动将 `tunnelbar` 软链至 `PATH`，手动安装时也可直接调用 `/Applications/TunnelBar.app/Contents/MacOS/TunnelBar`。

### 安装 Agent Skill

**离线从 `TunnelBar.app` 直接安装（推荐）。** 无需 Node.js，也无需克隆仓库，直接把与本机 `TunnelBar.app` 版本一致的 [`skills/tunnelbar/SKILL.md`](skills/tunnelbar/SKILL.md) 写入检测到的本机 Agent Skill 目录（`~/.agents/skills`、`~/.claude/skills`、`~/.codex/skills`、`~/.gemini/config/skills`，支持 `--skill-dir`、`--dry-run` 与 `--json`）：

```sh
tunnelbar skill install
tunnelbar skill show      # 原样输出内置 SKILL.md，也可在项目 AGENTS.md 中按需引用
```

**社区跨 Agent 一键安装。** 兼容 Claude Code、Codex、Cursor、Antigravity、OpenCode 等编程 Agent：

```sh
npx skills add willaaaaaaaaa/TunnelBar
gh skill install willaaaaaaaaa/TunnelBar
```

**源码编译开发者。** 在仓库根目录执行 `./scripts/install_cli_and_skill.sh`（支持 `--help`、`--dry-run`、`--only-cli`、`--only-skill`、`--bin-dir`、`--skill-dir`），将 `tunnelbar` 软链至 `PATH` 并从本地安装 [`skills/tunnelbar/SKILL.md`](skills/tunnelbar/SKILL.md)。

### 日常自然语言指令示例

| 自然语言指令 | TunnelBar 安全执行链路 |
| --- | --- |
| 跑联调测试前打开 `AI Lab` 分组并在结束后清理 | 未运行时自动静默执行 `launch --wait`，`list --json` 记录原有连接基线，`connect --group 'AI Lab' --wait --json` 等待端口就绪，收尾仅断开本次新开隧道。 |
| 排查 `ClickHouse Edge` 为什么失败 | 调用 `status --diagnostics --json -- 'ClickHouse Edge'`，返回占用端口的进程名与 PID、`linkQuality` 时延丢包摘要，以及主目录脱敏后的 `recentStderr` 尾行。 |
| 新增、调整或删除密钥认证转发 | 先通过 `add --from-ssh '...' --dry-run --json`、`update --dry-run` 或 `delete --dry-run` 预演校验，删除或修改在线隧道前强制五要素确认，执行后自动回读核验。 |

### 常用 CLI 命令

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

所有配置变更（包括 `add --from-ssh '<ssh-cmd>'`）均经运行中的应用作为唯一 `ConfigStore` 写入者原子落盘并强制执行 `read_only_config` 保护，CLI 拒绝 `--password` 与 `-R` 参数，且所有 IPC 响应均不输出密码或私钥路径。

## 安装指南

### Homebrew

```sh
brew install --cask willaaaaaaaaa/tap/tunnelbar
brew upgrade --cask willaaaaaaaaa/tap/tunnelbar
```

Cask 会从 GitHub Releases 下载 Universal 通用归档、校验 SHA-256，并自动将 `tunnelbar` 软链至 `PATH`。维护者可通过 `./scripts/render_homebrew_cask.sh` 更新 Cask 定义，完整发布与 Tap 流程见[兼容性与分发说明](docs/design/compatibility-and-distribution.md#homebrew-cask-distribution)。

### 从 GitHub Releases 下载

要求 macOS 14.0（Sonoma）或更高版本（原生支持 Apple silicon 与 Intel 的 Universal 通用安装包）。

1. 前往 [GitHub Releases](https://github.com/willaaaaaaaaa/TunnelBar/releases) 下载对应版本的 `TunnelBar-<version>-universal-macos.zip` 与同名 `.sha256` 校验文件到同一目录。
2. 解压前校验 SHA-256 摘要：

```sh
shasum -a 256 -c TunnelBar-<version>-universal-macos.zip.sha256
```

3. 确认输出 `OK` 后解压，将 `TunnelBar.app` 拖入 `/Applications` 并打开。

> **首次启动说明（ad hoc 签名版本）。** 当前发布包采用 ad hoc 签名，尚未经 Apple Developer ID 签名与公证。若首次启动时 macOS 提示无法验证开发者，请前往 **系统设置 -> 隐私与安全性 -> 仍要打开** 并确认打开。若系统提示应用已损坏或包含恶意软件，请立即停止并勿打开。参考 [Apple 安全打开应用指南](https://support.apple.com/zh-cn/102445)。

### 从源码构建

需要 macOS 14.0+ 及完整版 `Xcode.app`（Swift 6.0+；运行 `swift test` 依赖 Xcode 内置 XCTest 框架，仅安装 Command Line Tools 无法执行测试套件）。

```sh
git clone https://github.com/willaaaaaaaaa/TunnelBar.git
cd TunnelBar
swift test
./scripts/build_app.sh --release --run
./scripts/install_cli_and_skill.sh
```

若仅需在 `dist/TunnelBar.app` 构建 Universal（`arm64` + `x86_64`）应用包而不改动 `/Applications`，执行：

```sh
./scripts/build_app.sh --universal
```

运行 `./scripts/build_app.sh --help` 可查看全部构建、版本与签名选项。

## 典型拓扑场景

| 场景 | 转发拓扑示例 | TunnelBar 自动处理 |
| --- | --- | --- |
| **`AI Lab`**（远程 GPU 推理与 Notebook，`vLLM & Jupyter`） | `127.0.0.1:8000,8888 -> h100.lab.example:2222 -> 127.0.0.1:8000,8888`（多规则 `-L`） | 单条 `/usr/bin/ssh` 会话完成多端口单趟就绪探测、实时 RTT 趋势监看、休眠唤醒主动重连，并在远端服务停止时触发 `open failed` 告警。 |
| **`Homelab`**（自建分析库与私有代码库，`ClickHouse Edge`、`Forgejo Git`） | `127.0.0.1:8123 -> nas.home.example -> 127.0.0.1:8123` · `:3080 -> git.home.example -> :3000` | 通过 Darwin `proc_pidfdinfo` 点名占用端口的进程名与 PID，提供一键 **改用 :8124** 恢复，并将可选密码认证隔离保存在 `0o600` `credentials.json`。 |
| **`Edge Proxy`**（局部动态 SOCKS5 网关，`Lab SOCKS5`） | `SOCKS5 127.0.0.1:1080 -> jump.lab.example`（`-D`） | 为浏览器或 `curl --proxy socks5h://127.0.0.1:1080` 提供独立局部 SOCKS5 入口，不改动 macOS 系统代理设置，开箱继承 `~/.ssh/config` 与 `ProxyJump`。 |
| **`QA Sandbox`**（编程 Agent 驱动的临时联调环境） | `tunnelbar connect --group 'QA Sandbox' --wait --json` | 编程 Agent 与测试脚本通过 `~/.tunnelbar/control.sock` 拉起分组、等待套接字就绪、解析结构化故障 JSON，并在验证后仅断开本次新开隧道。 |

## 安全与隐私

- **默认零遥测与零后台探测。** 默认配置下不发起任何后台网络请求。出站流量仅发生在你主动开启 `/usr/bin/ssh` 隧道、手动启用 ICMP 链路质量探测（`probeConnectionQuality`，默认关闭）或主动触发/勾选 GitHub Releases 更新检查（`autoCheckForUpdates`，默认关闭）时。
- **独立的 `0o600` 凭据隔离与保留软链接的原子写入。** 隧道配置保存于 `~/.tunnelbar/config.json`（`0o700` 目录、`0o600` `O_EXCL` + `fsync` + `rename` 原子落盘并保留 dotfiles 软链接，内置 v1/v2 至 v3 备份迁移及损坏/新版 schema 只读保护）。可选 SSH 密码绝不写入 `config.json`、命令行 `argv` 或进程环境变量，而是独立存放于属主独占且拒绝软链接（`0o600` `O_NOFOLLOW`）的 `~/.tunnelbar/credentials.json`，删除隧道或切回密钥认证时立即擦除。
- **加固的 `/usr/bin/ssh` 调用边界。** 每条隧道固定执行 `/usr/bin/ssh -n -N`，强制注入 `ClearAllForwardings=no`、`PermitLocalCommand=no`、`ControlMaster=no`、`ControlPath=none`、`ControlPersist=no`、`ForkAfterAuthentication=no`、`RemoteCommand=none`、`RequestTTY=no`、`ExitOnForwardFailure=yes`，并在目标主机前插入 `--` 阻断选项注入。内置自执行 `SSH_ASKPASS` 处理器严格拒绝主机指纹与 yes/no 确认提示，防止密码误回显。
- **属主独占的控制套接字（`~/.tunnelbar/control.sock`）。** 本地 CLI 仅连接 `0o700` 目录下的 `0o600` Unix 域套接字，每次接入通过 Darwin `LOCAL_PEERCRED` 核验对端有效 UID，限定单帧不超过 16 KiB，仅开放状态与诊断查询、启停控制以及带 `--dry-run` 预览的密钥认证配置增删改，拒绝 `--password`、`-R` 与只读配置写入，绝不暴露密码或私钥路径。
- **仅解析 `argv` 的孤儿回收与单实例文件锁。** 孤儿进程清理通过 Darwin `KERN_PROCARGS2` 严格按 `argc` 边界解析参数区（不读取环境变量内存），在发送 `SIGTERM` 与升级 `SIGKILL` 前双重核验 `uid`、`ppid == 1`、`/usr/bin/ssh` 与 `SetEnv=TUNNELBAR_TUNNEL_ID=<UUID>` 标记，杜绝 PID 复用误杀。启动时在 `~/.tunnelbar/instance.lock` 获取 `O_CLOEXEC | O_NOFOLLOW` 排他 `flock`，重复启动时唤醒已有实例并退出。
- **默认零额外 macOS 系统权限。** 不申请辅助功能、输入监控、屏幕录制、完全磁盘访问、钥匙串读取或特权 Helper 权限。可选全局快捷键通过 Carbon `RegisterEventHotKey` 实现而无需系统授权；开启 **登录时启动** 时仅通过系统标准 `SMAppService` 注册用户登录项；开启 **隧道故障与恢复时发送通知**（`notifyOnTunnelEvents`，默认关闭）时仅在你手动打开开关后请求通知权限。

## 平台支持与验证状态

| 项目 | 状态 |
| --- | --- |
| 构建目标 | macOS 14.0（Sonoma）及以上；Universal 二进制（`arm64` + `x86_64`）；零外部 Swift 包依赖。 |
| 本机实测 | Apple silicon（`arm64`）、macOS 27.3（Build 26C62）、Swift 6.4.4 / Xcode.app（已通过 14 个测试套件共 130 项离线 XCTest、明暗外观快照与对比度校验、Universal 打包、`codesign --verify --strict`、`lipo`、`xcrun vtool`、Homebrew Cask `ruby -c` 与 Agent Skill 校验）。 |
| 自动化 CI | 已配置面向 `macos-15`（Apple silicon）与 `macos-26-intel`（Intel）的 GitHub Actions 工作流（[`.github/workflows/ci.yml`](.github/workflows/ci.yml)），推送与 PR 自动触发。 |
| 待社区验证 | Intel Mac 实机图形界面交互及 macOS 14 / 15 实机运行；欢迎通过 GitHub Issues 反馈实测结果。 |
| 界面语言 | 英文（默认）、简体中文（`zh-Hans`）及跟随 macOS。 |

## 文档导航

- [架构设计与状态机契约](docs/design/architecture.md)（`docs/design/architecture.md`）
- [平台兼容性、发布流程与 Homebrew Cask](docs/design/compatibility-and-distribution.md)（`docs/design/compatibility-and-distribution.md`）
- [配套编程 Agent Skill 规范](skills/tunnelbar/SKILL.md)（`skills/tunnelbar/SKILL.md`）
- [开发边界与常用命令](AGENTS.md)（`AGENTS.md`）
- [Pull Request 流程与代码审查规范](CONTRIBUTING.md)（`CONTRIBUTING.md`）
- [安全漏洞私密上报指南](SECURITY.md)（`SECURITY.md`）
- [版本更新日志](CHANGELOG.md)（`CHANGELOG.md`）

## 开源协议

TunnelBar 基于 [MIT License](LICENSE) 开源，涵盖全部源码、生成的[应用图标](assets/AppIcon.png)以及 `assets/screenshots/` 中的项目界面截图。
