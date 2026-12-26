# TunnelBar — 愿你的 SSH 隧道永不静默假死。

> 把每一条 `ssh -L` 本地端口转发与 `ssh -D` 动态 SOCKS5 代理收进 macOS 菜单栏——状态一眼可见，断网休眠自动续连。

[English](README.md) · **简体中文** · [安装](#安装) · [核心特性](#核心特性) · [安全与隐私](#安全与隐私) · [从源码构建](#从源码构建) · [Releases](https://github.com/willaaaaaaaaa/TunnelBar/releases) · [更新日志](CHANGELOG.md)

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-0a0a0c?style=flat-square)](docs/design/compatibility-and-distribution.md)
[![Universal Binary](https://img.shields.io/badge/arch-arm64_%7C_x86__64-1f2937?style=flat-square)](docs/design/compatibility-and-distribution.md)
[![Swift 6.0](https://img.shields.io/badge/Swift-6.0-f05138?style=flat-square)](Package.swift)
[![Zero Dependencies](https://img.shields.io/badge/dependencies-0-16a34a?style=flat-square)](Package.swift)
[![OpenSSH Native](https://img.shields.io/badge/engine-%2Fusr%2Fbin%2Fssh-0284c7?style=flat-square)](docs/design/architecture.md)
[![License: MIT](https://img.shields.io/badge/license-MIT-2563eb?style=flat-square)](LICENSE)

<p align="left">
  <img src="assets/AppIcon.png" alt="TunnelBar 应用图标" width="84" />
</p>

一款用 Swift 6 编写、零外部依赖的轻量原生 macOS 14+ 菜单栏应用（`LSUIElement`，常驻无 Dock 图标），让 **OpenSSH 本地端口转发（`ssh -L`）与本地动态 SOCKS5 代理（`ssh -D`）始终清晰可见、故障直白可查、掉线自动自愈**。TunnelBar 直接驱动系统内置的 `/usr/bin/ssh`，开箱复用你的 `~/.ssh/config`、`ProxyJump` 跳板机与 `ssh-agent` 密钥，支持单会话多规则转发与数据驱动分组管理，并在切换 Wi-Fi、VPN 波动或合盖休眠唤醒后自动恢复隧道。

**适用范围与非目标。** TunnelBar 专注于 macOS 平台基于 OpenSSH 密钥/`ssh-agent` 认证或独立 `SSH_ASKPASS` 密码认证的本地端口转发（`-L`）与本地动态 SOCKS5 代理（`-D`）。远程端口转发（`-R`）、修改 macOS 系统代理设置、交互式 MFA/OTP 终端验证、捆绑第三方 SSH 库以及 Linux/Windows 平台均不在本项目范围内。

<p align="left">
  <img src="assets/screenshots/popover-zh.png" alt="TunnelBar 在 macOS 菜单栏中的实时状态与毛玻璃弹窗，展示可折叠的 AI Lab 与 Homelab 分组、vLLM &amp; Jupyter 多规则及 Lab SOCKS5 单击拷贝端口胶囊、时延信号徽标与 ClickHouse Edge 一键改用 :8124 冲突恢复" width="476" />
</p>

## 为什么做 TunnelBar

- **终结切网与休眠后的“静默僵尸隧道”。** 终端里挂着的 `ssh -N -L` 在合盖休眠或切换 Wi-Fi 后常看似存活、实则早已断流——TunnelBar 同时监测网络可达性（`NWPathMonitor`）与出站网卡地址有效性（`getifaddrs`），离线时暂停退避且不消耗重试配额，休眠时长达到或超过 `ServerAliveInterval` 时在唤醒后主动重连。
- **彻底告别满屏乱翻的终端标签页。** 每条隧道的状态、`:本地 → 远端` 映射、实时延迟信号格与运行时长都在菜单栏一键直达——支持单条拨动开关、**全部连接**，或右键点击任意卡片直接拷贝 `http://127.0.0.1:<port>`、在浏览器中打开、拷贝加固 `ssh` 命令。
- **给出可行动的故障原因，而非冷冰冰的退出码。** 每条隧道独立维护 64 KiB 循环 `stderr` 缓冲区与错误分类器，精准区分网络抖动与配置错误——直接点名占用本地端口的进程名与 PID（通过 Darwin `proc_pidfdinfo` 进程内直接检查，无需拉起 `lsof`）、`~/.ssh/config` 转发冲突、认证失败与主机指纹不匹配。
- **干净退出不留孤儿，崩溃恢复不误杀外部连接。** 退出应用时同步排空并终止自身拉起的 SSH 进程组；异常强退重启后，仅回收当前 UID 名下 `ppid == 1` 且 `KERN_PROCARGS2` 参数区带有 TunnelBar 专属 UUID 标记的遗留 `/usr/bin/ssh` 进程，绝不触碰你手动开启的终端 SSH 会话。
- **原封不动复用系统 OpenSSH 信任边界。** 不引入任何第三方 SSH 协议栈——直接调用 `/usr/bin/ssh` 并注入安全加固参数，通过 `launchctl` 自动继承 `SSH_AUTH_SOCK` 以无缝支持 Apple 钥匙串密钥与 `~/.ssh/config` 别名；可选保存的登录密码独立隔离在 `0o600` `O_NOFOLLOW` 的 `~/.tunnelbar/credentials.json` 中。

## 安装

### 从 GitHub Releases 下载

要求 macOS 14.0（Sonoma）或更高版本（原生支持 Apple silicon 与 Intel 的 Universal 通用安装包）。

1. 前往 [GitHub Releases](https://github.com/willaaaaaaaaa/TunnelBar/releases) 下载对应版本的 `TunnelBar-<version>-universal-macos.zip` 与同名 `.sha256` 校验文件到同一目录。
2. 解压前先验证压缩包 SHA-256 校验和：

```sh
shasum -a 256 -c TunnelBar-<version>-universal-macos.zip.sha256
```

3. 确认输出 `OK` 后解压，将 `TunnelBar.app` 拖入 `/Applications` 并打开。

> **首次启动说明（ad hoc 签名版本）。** 当前发布包采用 ad hoc 签名，尚未经 Apple Developer ID 签名与公证。若首次启动时 macOS 提示无法验证开发者，请前往 **系统设置 → 隐私与安全性**，点击 **仍要打开** 并确认 **打开**。若系统提示应用已损坏或包含恶意软件，请立即停止并勿打开。参考 [Apple 安全打开应用指南](https://support.apple.com/zh-cn/102445)。

### Homebrew 安装

通过自定义 Homebrew Tap（`willaaaaaaaaa/homebrew-tap`）安装与升级：

```sh
brew install --cask willaaaaaaaaa/tap/tunnelbar
brew upgrade --cask willaaaaaaaaa/tap/tunnelbar
```

Cask 会从 GitHub Releases 下载 Universal 通用归档、校验 SHA-256，并自动将 `tunnelbar` 命令行软链接至 `PATH`。维护者可通过 `./scripts/render_homebrew_cask.sh` 更新 Cask 定义；完整流程及进入官方 `Homebrew/homebrew-cask` 的条件见 [兼容性与分发说明](docs/design/compatibility-and-distribution.md#homebrew-cask-distribution)。

### 从源码构建

需要 macOS 14.0+ 及完整版 `Xcode.app`（Swift 6.0+；执行 `swift test` 依赖 Xcode 内置 XCTest 框架，仅安装 Command Line Tools 无法运行测试套件）。

```sh
git clone https://github.com/willaaaaaaaaa/TunnelBar.git
cd TunnelBar
swift test
./scripts/build_app.sh --release --run
```

若仅需构建 Universal（`arm64` + `x86_64`）应用包到 `dist/TunnelBar.app` 而不改动 `/Applications`：

```sh
./scripts/build_app.sh --universal
```

执行 `./scripts/build_app.sh --help` 可查看全部构建、版本号与安装参数。

### 首次运行指南

- 如使用密钥认证，先将私钥载入 `ssh-agent`（例如 `ssh-add --apple-use-keychain ~/.ssh/id_ed25519`）；如使用密码登录，直接在隧道中切换为 **密码认证** 即可。
- 点击菜单栏中的 TunnelBar 拱门图标，点击右上角 `+`（**新建隧道**）或打开 **设置…**（`⌘,`）。
- 填入隧道名称、SSH 主机（支持 `~/.ssh/config` 主机别名）、认证凭据、本地端口与远端端口，保存后拨动开关即可连接。
- 在菜单栏弹窗中右键点击已连接的隧道卡片即可 **拷贝地址**（`http://127.0.0.1:<localPort>`）或 **在浏览器中打开**；如需监测实时延迟与丢包，可在 **设置 → 通用**（或单条隧道内）开启 **探测连接时延与丢包率**。

## 核心特性

- **五态矢量菜单栏图标、高质感弹窗与全键盘操作。** 直观区分空配置、已连接、连接/重连中、失败与空闲状态，支持数据驱动的可折叠分组（未分组时保持极简平铺列表）与组级开关/右键子菜单、单击拷贝端口胶囊（`:8000 → 8000 +1` / `SOCKS5 :1080`）、端口冲突一键 **改用 :`<可用端口>`** 恢复、超过 5 条自动展示的 `⌘F` 筛选栏、完整键盘导航（`↑`/`↓`、`Space`、`Return`/`⌘C`、`⌘O`、`⌘E`、`⌘N`、`←`/`→`、`Esc`）以及无需任何额外系统权限的可选全局呼出快捷键（**设置 → 通用**）。
- **单会话多规则 `-L` / `-D` 转发与零打扰导入。** 单条 `/usr/bin/ssh` 进程即可同时承载多条本地转发（`-L`）与动态 SOCKS5（`-D`）规则并执行全端口原子就绪探测；新建隧道时支持从剪贴板一键解析 `ssh` 命令或从 `~/.ssh/config` 预览导入，并在存在配置转发冲突风险时提前预警。
- **一体化光纤链路与遥测仪表盘。** 设置页顶部单卡整合实时状态、可点击拷贝的 `本地 → SSH → 目标` 光纤链路连线（含握手脉冲及本地/远端精准红橙故障定位）以及底部内嵌遥测槽，实时呈现连接质量、往返时延、时延抖动、30 包滚动丢包率与带参考基线和光晕最新点的 16 点趋势图（**设置 → 通用** 或单条覆盖开启）。
- **零凭据泄露的密钥 / 密码双认证模式。** 单条隧道可自由选择 **密钥认证**（复用 `ssh-agent`、`~/.ssh/config` 或指定私钥路径，强制 `BatchMode=yes`）与 **密码认证**（强制 `NumberOfPasswordPrompts=1` 并通过应用自身早期 `SSH_ASKPASS` 模式读取 `0o600` `credentials.json`，密码错误仅失败一次，绝不循环重试触发服务端 `fail2ban` 封禁）。
- **套接字级就绪探针与明暗自适应 `stderr` 诊断抽屉。** 借助 Darwin `proc_pidfdinfo` 单次遍历核验子进程全部本地监听套接字就绪状态，不向远端业务服务发送任何虚假 TCP 探测包；实时捕获远端目标端口拒连（`open failed`）与本地端口遮蔽告警，并在明暗同色调内凹抽屉内提供一键拷贝的加固 `/usr/bin/ssh` 命令预览与带故障行高亮的 64 KiB 循环 `stderr` 日志。
- **原生三栏设置窗口、持久化拖拽排序、双语切换与更新检查。** 采用原生 `.preference` 工具栏（**隧道**、**通用**、**关于**），支持在侧边栏直接拖拽调整隧道顺序（组内排序、跨组移动、拖入分组标题或平铺排序）与分组显示顺序且不断开活动 SSH 会话（持久化落盘并即时同步到菜单栏弹窗），支持 English、`简体中文` 与跟随 macOS 免重启即时切换，集成登录时启动（`SMAppService`）、可选的聚合式 macOS 隧道故障与恢复通知（**设置 → 通用**，默认关闭，3 秒窗口聚合突发掉线与唤醒恢复，点击通知横幅直达对应隧道的诊断日志）以及可选的 GitHub Releases 版本检查与 Homebrew 升级命令一键拷贝。
- **安全的本地 CLI 控制与内置 Agent Skill。** 通过属主独占的 `0o600` Unix 域套接字（`~/.tunnelbar/control.sock`，使用 Darwin `LOCAL_PEERCRED` 校验对端 UID）为脚本与编程 Agent 提供无 Dock 图标闪动的命令行控制，支持静默拉起应用（`tunnelbar launch --wait --json`）、查询状态与诊断（`list`、`status --diagnostics`）、启停隧道或分组（`connect --wait`、`disconnect`）以及带 `--dry-run` 预览的密钥认证配置管理（`add`、`update`、`delete`）。每个 `TunnelBar.app` 均内置与版本匹配的 [`skills/tunnelbar/SKILL.md`](skills/tunnelbar/SKILL.md)，支持离线 `tunnelbar skill install` 与 `tunnelbar skill show`，并兼容 `npx skills add` 与 `gh skill install`。

<p align="left">
  <img src="assets/screenshots/settings-zh.png" alt="TunnelBar 设置窗口隧道页，展示 AI Lab 与 Homelab 分组侧边栏、选中 vLLM &amp; Jupyter 的一体化光学薄荷青链路与遥测仪表盘、18 ms 实时 RTT 趋势图、行内分组以及 :8000 与 :8888 多规则本地转发配置" width="840" />
</p>

<p align="left">
  <img src="assets/screenshots/diagnostics-zh.png" alt="TunnelBar 设置窗口诊断视图，展示 Homelab 分组中的 ClickHouse Edge、密码认证、一键改用 :8124 冲突恢复、左跳红色故障连线定位、加固 OpenSSH 启动命令预览以及同色调内凹高亮 stderr 日志抽屉" width="840" />
</p>

## 命令行与编程 Agent 集成

通过 Homebrew 安装会自动将 `tunnelbar` 链接至 `PATH`，你也可以直接调用 `/Applications/TunnelBar.app/Contents/MacOS/TunnelBar`。实时控制命令通过 `~/.tunnelbar/control.sock`（`0o600`，使用 Darwin `LOCAL_PEERCRED` 校验对端 UID）与运行中的 TunnelBar 应用通信，不会闪现 Dock 图标。离线 `tunnelbar skill` 命令直接读取 `TunnelBar.app` 内置的 Skill，无需启动图形界面。

### 安装 Agent Skill

TunnelBar 附带配套 Agent Skill（[`skills/tunnelbar/SKILL.md`](skills/tunnelbar/SKILL.md)），让编程 Agent 掌握静默拉起 TunnelBar、查看 `linkQuality` 与脱敏 `recentStderr` 诊断日志、通过 `--dry-run` 预览密钥认证配置变更以及清理临时隧道的完整流程。

**社区跨 Agent 安装器。** 仓库推送到 GitHub 后开箱可用，无需额外配置。通过 `skills.sh` 可一键安装到 Claude Code、Codex、Cursor、Antigravity、OpenCode 等兼容 Agent，也可通过 GitHub CLI 的 `gh skill` 预览功能安装：

```sh
npx skills add willaaaaaaaaa/TunnelBar
gh skill install willaaaaaaaaa/TunnelBar
```

**从 `TunnelBar.app` 离线安装。** 不依赖 Node.js，也无需克隆仓库。每个打包后的 `TunnelBar.app` 均在 `Contents/Resources/skills/tunnelbar/` 内置与当前应用版本严格匹配的 `skills/tunnelbar/SKILL.md`：

```sh
tunnelbar skill install
tunnelbar skill install --dry-run
tunnelbar skill install --skill-dir ~/.claude/skills
tunnelbar skill show
```

`tunnelbar skill install` 会自动识别 `~/.agents/skills`、`~/.claude/skills`、`~/.codex/skills`、`~/.gemini/config/skills` 中的本机 Agent Skill 目录并写入干净的常规文件副本。可通过 `--skill-dir <dir>` 指定目标目录、`--dry-run` 预览变更或 `--json` 输出结构化结果。`tunnelbar skill show` 原样输出内置 `SKILL.md` Markdown 内容并支持 `--json`。如果不希望安装全局 Skill 文件，可以在项目 `AGENTS.md` 里写一句精简规则，引导 Agent 在调用 `tunnelbar` 前先执行 `tunnelbar skill show`。

**从源码构建的贡献者。** 通过 `./scripts/build_app.sh --release --run` 从源码安装不会经过 Homebrew Cask 的 `binary` 软链接。请执行 `./scripts/install_cli_and_skill.sh`（通过 `--help` 查看 `--dry-run`、`--only-cli`、`--only-skill`、`--bin-dir` 与 `--skill-dir` 参数）将 `tunnelbar` 链接至 `PATH` 并从本地仓库安装 `skills/tunnelbar`。

### 日常对话示例

安装 Skill 后，直接用自然语言提出需求即可自动触发，无需记忆 CLI 参数：

- “在 TunnelBar 里连接 `AI Lab` 分组，等 `vLLM & Jupyter` 在 8000 端口就绪再继续。”
- “排查 TunnelBar 里 `ClickHouse Edge` 为什么连接失败，告诉我占用端口的进程或最近的 SSH 错误日志。”
- “在 TunnelBar 里新增一条名为 `Staging API` 的转发到 `bastion.staging.example`，把本地 9000 端口映射到 `127.0.0.1:9000`，保存前先给我看预览。”

### 常用 CLI 命令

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

所有配置变更命令（`add`、`update`、`delete`，以及 `add --from-ssh '<ssh-cmd>'`）均支持 `--dry-run` 预览，并通过运行中的应用作为唯一 `ConfigStore` 写入方落盘，同时强制执行 `read_only_config` 只读保护。CLI 绝不通过参数或环境变量接收密码，也不在 IPC 响应中暴露密码或私钥路径。密码认证请在 TunnelBar 设置界面配置，`-R` 远程转发与直接执行原始 `ssh` 保持禁止。

## 典型使用场景

| 场景 | 转发拓扑示例 | TunnelBar 自动解决的问题 |
| --- | --- | --- |
| **`AI Lab`** — 远程 GPU 推理与 Notebook（`vLLM & Jupyter`） | `127.0.0.1:8000,8888 -> h100-01.lab.example:2222 -> 127.0.0.1:8000,8888`（多规则 `-L`） | 单条 `/usr/bin/ssh` 会话完成多端口原子就绪探测、实时 RTT 趋势监看、休眠唤醒主动重连，并在远端推理服务停止时即时弹出 `open failed` 告警。 |
| **`Homelab`** — 自建分析库与私有代码库（`ClickHouse Edge`、`Forgejo Git`） | `127.0.0.1:8123 -> nas.home.example -> 127.0.0.1:8123` · `:3080 -> git.home.example -> :3000` | 通过 Darwin `proc_pidfdinfo` 点名占用端口的进程与 PID，提供一键 **改用 :8124** 恢复，并将可选密码认证隔离保存于 `0o600` `credentials.json`。 |
| **`Edge Proxy`** — 局部动态 SOCKS5 网关（`Lab SOCKS5`） | `SOCKS5 127.0.0.1:1080 -> jump.lab.example`（`-D`） | 为浏览器或 `curl --proxy socks5h://127.0.0.1:1080` 提供独立局部 SOCKS5 代理，绝不改动 macOS 系统代理设置，开箱继承 `~/.ssh/config` 与 `ProxyJump`。 |
| **`QA Sandbox`** — 编程 Agent 驱动的临时联调环境 | `tunnelbar connect --group "QA Sandbox" --wait --json` | 编程 Agent 与测试脚本通过 `~/.tunnelbar/control.sock` 一键拉起已配置分组、等待套接字就绪、解析结构化故障 JSON 并在验证后干净断开。 |

## 安全与隐私

- **零遥测，默认零后台探测请求。** 默认配置下，TunnelBar 自身不发起任何后台网络请求。出站流量仅发生在你主动开启的 `/usr/bin/ssh` 隧道、你手动启用的可选 ICMP 链路质量探测（`probeConnectionQuality`，默认关闭），或你主动点击 / 勾选开启的 GitHub Releases 更新检查（`autoCheckForUpdates`，默认关闭）。
- **独立的 `0o600` 凭据隔离与保留软链接的原子写入。** 隧道配置保存在 `~/.tunnelbar/config.json`（`0o700` 目录、`0o600` `O_EXCL` + `fsync` + `rename` 原子落盘并保留 dotfiles 软链接目标，内置 v1/v2 到 v3 备份迁移及损坏/新版 schema 只读保护）。可选保存的 SSH 密码绝不写入 `config.json`、命令行 `argv` 或进程环境变量，而是独立存放于属主独占且拒绝软链接（`0o600` `O_NOFOLLOW`）的 `~/.tunnelbar/credentials.json` 中，并在删除隧道或切回密钥认证时立即擦除。
- **加固的 `/usr/bin/ssh` 调用边界。** 每条隧道统一执行 `/usr/bin/ssh -n -N`，挂载 `-L 127.0.0.1:<local>:<remoteBind>:<remote>` 与/或 `-D 127.0.0.1:<local>` 转发规则，强制设置 `ClearAllForwardings=no`、`PermitLocalCommand=no`、`ControlMaster=no`、`ControlPath=none`、`ControlPersist=no`、`ForkAfterAuthentication=no`、`RemoteCommand=none`、`RequestTTY=no`、`ExitOnForwardFailure=yes`，并在目标主机前插入 `--` 阻断选项注入；内置自执行 `SSH_ASKPASS` 处理器严格拒绝主机指纹与 yes/no 确认提示，防止密码误回显。
- **属主独占的 Unix 域套接字控制面（`~/.tunnelbar/control.sock`）。** 本地 CLI 仅连接 `0o700` 目录下的 `0o600` Unix 域套接字，每次接入通过 Darwin `LOCAL_PEERCRED` 严格核验对端有效 UID，限定单帧不超过 16 KiB，仅开放状态与诊断查询、启停控制以及支持 `--dry-run` 预览的密钥认证隧道配置增删改（`add`/`update`/`delete`），拒绝 `--password`、`-R` 与只读配置写入，绝不泄露密码或私钥。
- **仅解析 `argv` 的孤儿回收与单实例文件锁。** 孤儿进程清理通过 Darwin `KERN_PROCARGS2` 严格按 `argc` 边界解析参数（绝不读取进程环境变量内存区），在发送 `SIGTERM` 及升级 `SIGKILL` 前双重核验 `uid`、`ppid == 1`、`/usr/bin/ssh` 与 `SetEnv=TUNNELBAR_TUNNEL_ID=<UUID>` 标记，杜绝 PID 复用误杀。启动时在 `~/.tunnelbar/instance.lock` 获取 `O_CLOEXEC | O_NOFOLLOW` 排他 `flock`，重复启动自动唤醒运行中实例并干净退出。
- **macOS 系统权限说明（默认零额外权限要求）。** TunnelBar 不申请辅助功能（Accessibility）、输入监控（Input Monitoring）、屏幕录制、完全磁盘访问、浏览器 Cookie/钥匙串读取或特权 Helper/Root 权限——即使启用可选的全局弹窗快捷键也通过 Carbon `RegisterEventHotKey` 实现，无需任何系统授权；开启 **登录时启动** 时仅通过系统标准 `SMAppService` 注册当前用户登录项；开启 **隧道故障与恢复时发送通知**（`notifyOnTunnelEvents`，默认关闭）时仅在你手动打开开关后向 macOS 申请通知权限。

## 平台支持与验证状态

| 项目 | 状态 |
| --- | --- |
| 构建目标 | macOS 14.0（Sonoma）及以上；Universal 二进制（`arm64` + `x86_64`）；零外部 Swift 包依赖。 |
| 本机实测 | Apple silicon（`arm64`）、macOS 27.3（Build 26C62）、Swift 6.4.4 / Xcode.app（已通过 13 个测试套件共 114 项离线 XCTest、明暗外观快照与对比度校验、Universal 打包、`codesign --verify --strict`、`lipo`、`xcrun vtool`、Homebrew Cask `ruby -c` 与 Agent Skill 校验）。 |
| 自动化 CI | 已配置面向 `macos-15`（Apple silicon）与 `macos-26-intel`（Intel）的 GitHub Actions 工作流，推送至 GitHub 后自动执行。 |
| 待社区验证 | Intel Mac 实机图形界面交互，以及 macOS 14 / 15 实机运行；欢迎通过 GitHub Issues 反馈实测结果。 |
| 界面语言 | 英文（默认）、简体中文（`zh-Hans`）及跟随 macOS。 |

## 文档导航

- 架构设计与状态机契约：[docs/design/architecture.md](docs/design/architecture.md)
- 平台兼容性、发布流程与 Homebrew Cask：[docs/design/compatibility-and-distribution.md](docs/design/compatibility-and-distribution.md)
- 开发边界与常用命令：[AGENTS.md](AGENTS.md)
- Pull Request 流程与代码审查规范：[CONTRIBUTING.md](CONTRIBUTING.md)
- 安全漏洞私密上报指南：[SECURITY.md](SECURITY.md)
- 版本更新日志：[CHANGELOG.md](CHANGELOG.md)

## 开源协议

TunnelBar 基于 [MIT License](LICENSE) 开源，涵盖全部源码、生成的 [应用图标](assets/AppIcon.png) 以及 `assets/screenshots/` 中的项目界面截图。
