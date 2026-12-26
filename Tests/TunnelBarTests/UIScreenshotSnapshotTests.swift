import AppKit
import Carbon.HIToolbox
import Foundation
import QuartzCore
import SwiftUI
import XCTest
@testable import TunnelBar

private final class StaticConnectedProcessHandle: SSHProcessHandle, Sendable {
    let pid: pid_t
    let spawnEpoch: StderrRingBuffer.StreamEpoch

    private let exitSignal = WakeSignal<Int32>()

    var hasExited: Bool { false }
    var exitCode: Int32? { nil }

    init(pid: pid_t, stderrBuffer: StderrRingBuffer) {
        self.pid = pid
        self.spawnEpoch = stderrBuffer.beginStream()
    }

    func waitForExit() async -> Int32 {
        await exitSignal.wait(onCancel: 0)
    }

    @discardableResult
    func terminateAndDrain(timeout: Duration) async -> Int32 {
        exitSignal.signal(0)
        return 0
    }

    func sendSIGTERMIfAlive() { exitSignal.signal(0) }
    func sendSIGKILLIfAlive() { exitSignal.signal(0) }
}

@MainActor
private final class ActiveAppearanceOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isMainWindow: Bool { true }
}

private struct HeroPortalArchWatermark: View {
    var body: some View {
        Canvas { context, size in
            let centerX = size.width * 0.75
            let baselineY = size.height * 0.73
            let specs: [(radius: CGFloat, springOffset: CGFloat, opacity: Double, lineWidth: CGFloat)] = [
                (78, 52, 0.17, 1.25),
                (128, 70, 0.115, 1.1),
                (180, 88, 0.075, 1.0),
            ]

            for spec in specs {
                var path = Path()
                let springY = baselineY - spec.springOffset
                path.move(to: CGPoint(x: centerX - spec.radius, y: baselineY))
                path.addLine(to: CGPoint(x: centerX - spec.radius, y: springY))
                path.addArc(
                    center: CGPoint(x: centerX, y: springY),
                    radius: spec.radius,
                    startAngle: .degrees(180),
                    endAngle: .degrees(0),
                    clockwise: false
                )
                path.addLine(to: CGPoint(x: centerX + spec.radius, y: baselineY))
                context.stroke(
                    path,
                    with: .color(Color(red: 0.24, green: 0.92, blue: 0.82).opacity(spec.opacity)),
                    lineWidth: spec.lineWidth
                )
            }

            var horizon = Path()
            horizon.move(to: CGPoint(x: centerX - 236, y: baselineY))
            horizon.addLine(to: CGPoint(x: centerX + 236, y: baselineY))
            context.stroke(
                horizon,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.24, green: 0.92, blue: 0.82).opacity(0.0),
                        Color(red: 0.24, green: 0.92, blue: 0.82).opacity(0.16),
                        Color(red: 0.24, green: 0.92, blue: 0.82).opacity(0.0),
                    ]),
                    startPoint: CGPoint(x: centerX - 236, y: baselineY),
                    endPoint: CGPoint(x: centerX + 236, y: baselineY)
                ),
                lineWidth: 1.0
            )
        }
        .allowsHitTesting(false)
    }
}

private struct HeroOpticalBridge: View {
    private let mint = Color(red: 0.20, green: 0.93, blue: 0.80)

    var body: some View {
        GeometryReader { geo in
            let midY = geo.size.height * 0.5
            let endX = max(12, geo.size.width - 2)
            let midX = endX * 0.48

            ZStack {
                Path { path in
                    path.move(to: CGPoint(x: 2, y: midY))
                    path.addLine(to: CGPoint(x: endX - 2, y: midY))
                }
                .stroke(
                    LinearGradient(
                        colors: [mint.opacity(0.38), mint.opacity(0.92), mint.opacity(0.75)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 1.75, lineCap: .round)
                )

                Path { path in
                    path.move(to: CGPoint(x: endX - 6.5, y: midY - 3.75))
                    path.addLine(to: CGPoint(x: endX - 1.5, y: midY))
                    path.addLine(to: CGPoint(x: endX - 6.5, y: midY + 3.75))
                }
                .stroke(mint.opacity(0.92), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))

                Circle()
                    .fill(mint.opacity(0.28))
                    .frame(width: 11, height: 11)
                    .position(x: midX, y: midY)

                Circle()
                    .fill(Color.white)
                    .frame(width: 4.5, height: 4.5)
                    .overlay(Circle().stroke(mint, lineWidth: 1))
                    .position(x: midX, y: midY)
            }
        }
        .frame(height: 18)
        .frame(minWidth: 34, maxWidth: .infinity)
    }
}

private struct TunnelBarHeroPosterView<PopoverContent: View>: View {
    let language: AppLanguage
    let appIcon: NSImage?
    @ViewBuilder let popoverContent: () -> PopoverContent

    private let mintAccent = Color(red: 0.20, green: 0.93, blue: 0.80)
    private let primaryInk = Color(red: 0.97, green: 0.985, blue: 1.0)
    private let secondaryInk = Color(red: 0.60, green: 0.70, blue: 0.82)

    private var isChinese: Bool {
        language == .simplifiedChinese
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            backgroundCanvas
            HeroPortalArchWatermark()

            HStack(alignment: .top, spacing: 16) {
                leftEditorialColumn
                rightLayeredStage
            }
            .padding(.leading, 44)
            .padding(.trailing, 20)

            VStack {
                Spacer()
                LinearGradient(
                    colors: [
                        Color.clear,
                        Color(red: 0.016, green: 0.028, blue: 0.058).opacity(0.88),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 34)
            }
            .allowsHitTesting(false)
        }
        .frame(width: 888, height: 468)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.18),
                            mintAccent.opacity(0.22),
                            Color.white.opacity(0.08),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
    }

    private var backgroundCanvas: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.022, green: 0.038, blue: 0.074),
                    Color(red: 0.040, green: 0.074, blue: 0.144),
                    Color(red: 0.016, green: 0.028, blue: 0.058),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [
                    mintAccent.opacity(0.22),
                    Color(red: 0.12, green: 0.48, blue: 0.90).opacity(0.14),
                    Color.clear,
                ],
                center: UnitPoint(x: 0.68, y: 0.44),
                startRadius: 12,
                endRadius: 390
            )

            RadialGradient(
                colors: [
                    Color(red: 0.18, green: 0.45, blue: 0.92).opacity(0.14),
                    Color.clear,
                ],
                center: UnitPoint(x: 0.16, y: 0.08),
                startRadius: 8,
                endRadius: 320
            )
        }
    }

    private var leftEditorialColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if let appIcon {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 34, height: 34)
                        .shadow(color: Color.black.opacity(0.36), radius: 6, y: 3)
                }

                Text(verbatim: "TunnelBar")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(primaryInk)

                Text(verbatim: "macOS 14+ · Swift 6")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(red: 0.68, green: 0.79, blue: 0.90))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .inset(by: 0.5)
                            .stroke(Color.white.opacity(0.12), lineWidth: 0.75)
                    )
            }

            Spacer(minLength: 24)

            VStack(alignment: .leading, spacing: isChinese ? 8 : 3) {
                if isChinese {
                    Text(verbatim: "菜单栏管理 SSH 隧道，")
                        .font(.system(size: 31, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(primaryInk)
                    Text(verbatim: "状态清晰，断线自愈。")
                        .font(.system(size: 31, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(mintAccent)
                } else {
                    Text(verbatim: "SSH tunnels")
                        .font(.system(size: 35, weight: .bold))
                        .tracking(-0.8)
                        .foregroundStyle(primaryInk)
                    Text(verbatim: "in your menu bar.")
                        .font(.system(size: 35, weight: .bold))
                        .tracking(-0.8)
                        .foregroundStyle(primaryInk)
                    Text(verbatim: "Clear & self-healing.")
                        .font(.system(size: 35, weight: .bold))
                        .tracking(-0.8)
                        .foregroundStyle(mintAccent)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                bulletLine(isChinese ? "支持 -L 端口转发与 -D SOCKS5 代理" : "Local -L port forwards & -D SOCKS5")
                bulletLine(isChinese ? "休眠唤醒、切换网络后自动重连" : "Auto-reconnect on sleep & Wi-Fi changes")
                bulletLine(isChinese ? "端口冲突显示占用进程，一键换端口" : "Finds port-conflict PID, 1-click switch")
                bulletLine(isChinese ? "自带 CLI 命令行与 AI Agent Skill" : "Built-in CLI & coding Agent Skill")
            }
            .padding(.top, 24)

            Spacer(minLength: 16)
        }
        .padding(.vertical, 36)
        .frame(width: 340, alignment: .leading)
    }

    private var rightLayeredStage: some View {
        ZStack(alignment: .topLeading) {
            miniTelemetryBackCard
                .frame(width: 404)
                .offset(x: -6, y: 26)

            popoverContent()
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.9)
                )
                .shadow(color: Color.black.opacity(0.62), radius: 26, x: -6, y: 12)
                .scaleEffect(0.73, anchor: .topLeading)
                .offset(x: 160, y: 114)
        }
        .frame(width: 468, height: 468, alignment: .topLeading)
    }

    private func bulletLine(_ text: String) -> some View {
        HStack(spacing: 9) {
            Circle()
                .fill(mintAccent)
                .frame(width: 6, height: 6)
                .shadow(color: mintAccent.opacity(0.7), radius: 3)
            Text(verbatim: text)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Color(red: 0.86, green: 0.92, blue: 0.99))
                .lineLimit(1)
        }
    }

    private var miniTelemetryBackCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(mintAccent)
                    .frame(width: 8, height: 8)
                    .shadow(color: mintAccent.opacity(0.8), radius: 4)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "vLLM & Jupyter")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(primaryInk)
                    Text(verbatim: isChinese ? "已连接 · PID 48210 · 已运行 2 小时 14 分" : "Connected · PID 48210 · Up 2h 14m")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(secondaryInk)
                }
                Spacer(minLength: 0)
                Text(verbatim: "AI Lab")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(mintAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(mintAccent.opacity(0.14)))
            }

            HStack(spacing: 6) {
                Text(verbatim: ":8000 · :8888")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(primaryInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.07)))
                    .fixedSize(horizontal: true, vertical: false)

                HeroOpticalBridge()

                Text(verbatim: "ml@h100.lab.example:2222")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(red: 0.82, green: 0.90, blue: 0.99))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.07)))
                    .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 24) {
                    metricCell(
                        title: isChinese ? "连接质量" : "Quality",
                        value: isChinese ? "优" : "Excellent",
                        color: mintAccent
                    )
                    metricCell(
                        title: isChinese ? "往返延迟" : "Latency",
                        value: "18 ms",
                        color: primaryInk
                    )
                    Spacer(minLength: 0)
                }

                Canvas { ctx, size in
                    let samples: [CGFloat] = [0.42, 0.36, 0.45, 0.38, 0.31, 0.35, 0.44, 0.39, 0.33, 0.37, 0.41, 0.34, 0.30, 0.36, 0.38, 0.34]
                    let stepX = (size.width - 10) / CGFloat(samples.count - 1)
                    var line = Path()
                    for (idx, val) in samples.enumerated() {
                        let pt = CGPoint(x: 4 + CGFloat(idx) * stepX, y: size.height * (1.0 - val))
                        if idx == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                    }
                    ctx.stroke(line, with: .color(mintAccent), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    let lastPt = CGPoint(x: 4 + CGFloat(samples.count - 1) * stepX, y: size.height * (1.0 - samples.last!))
                    ctx.fill(Path(ellipseIn: CGRect(x: lastPt.x - 4.5, y: lastPt.y - 4.5, width: 9, height: 9)), with: .color(mintAccent.opacity(0.28)))
                    ctx.fill(Path(ellipseIn: CGRect(x: lastPt.x - 2.2, y: lastPt.y - 2.2, width: 4.4, height: 4.4)), with: .color(.white))
                }
                .frame(height: 26)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.26)))
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color(red: 0.068, green: 0.112, blue: 0.198).opacity(0.95))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(mintAccent.opacity(0.26), lineWidth: 0.9)
        )
        .shadow(color: Color.black.opacity(0.42), radius: 18, y: 8)
    }

    private func metricCell(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(secondaryInk)
            Text(verbatim: value)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
        }
    }
}

private struct MenuBarPopoverShowcaseFrame<Content: View>: View {
    let activeCount: Int
    let clockText: String
    var isDark: Bool = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            menuBarStrip
            content()
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.14),
                            lineWidth: 0.75
                        )
                )
                .shadow(color: Color.black.opacity(isDark ? 0.46 : 0.18), radius: 16, y: 7)
                .padding(.top, 7)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
        }
        .background(
            LinearGradient(
                colors: isDark
                    ? [
                        Color(red: 0.08, green: 0.11, blue: 0.16),
                        Color(red: 0.05, green: 0.07, blue: 0.11),
                    ]
                    : [
                        Color(red: 0.92, green: 0.94, blue: 0.97),
                        Color(red: 0.88, green: 0.91, blue: 0.96),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private var menuBarStrip: some View {
        let primaryInk = isDark ? Color.white.opacity(0.90) : Color.black.opacity(0.88)
        let secondaryInk = isDark ? Color.white.opacity(0.76) : Color.black.opacity(0.72)

        return HStack(spacing: 14) {
            Spacer(minLength: 0)

            Image(systemName: "wifi")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(secondaryInk)

            HStack(spacing: 3.5) {
                Image(nsImage: StatusItemController.makeTemplateIcon(for: .connected))
                    .renderingMode(.template)
                    .foregroundStyle(primaryInk)
                Text(verbatim: "\(activeCount)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(primaryInk)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.12))
            )

            Image(systemName: "switch.2")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(secondaryInk)

            Text(verbatim: clockText)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(isDark ? Color.white.opacity(0.86) : Color.black.opacity(0.84))
        }
        .padding(.horizontal, 20)
        .frame(height: 28)
        .background(isDark ? Color(red: 0.11, green: 0.14, blue: 0.20).opacity(0.88) : Color.white.opacity(0.78))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.09))
                .frame(height: 0.5)
        }
    }
}

final class UIScreenshotSnapshotTests: XCTestCase {
    @MainActor
    func testSanitizedDemoWorkspaceAndOptionalScreenshotCapture() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-demo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let vllmJupyter = TunnelConfig(
            id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
            name: "vLLM & Jupyter",
            group: "AI Lab",
            host: "h100.lab.example",
            sshPort: 2222,
            user: "ml",
            authMethod: .key,
            sshKeyPath: "~/.ssh/id_ed25519",
            rules: [
                ForwardRule(kind: .local(localPort: 8000, remoteBindAddress: "127.0.0.1", remotePort: 8000)),
                ForwardRule(kind: .local(localPort: 8888, remoteBindAddress: "127.0.0.1", remotePort: 8888)),
            ],
            enabled: true,
            autoReconnect: true
        )
        let labSocks5 = TunnelConfig(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!,
            name: "Lab SOCKS5",
            group: "AI Lab",
            host: "jump.lab.example",
            sshPort: nil,
            user: "ml",
            authMethod: .key,
            sshKeyPath: "",
            rules: [
                ForwardRule(kind: .dynamic(localPort: 1080)),
            ],
            enabled: true,
            autoReconnect: nil
        )
        let clickhouseEdge = TunnelConfig(
            id: UUID(uuidString: "33333333-3333-4333-8333-333333333333")!,
            name: "ClickHouse Edge",
            group: "Homelab",
            host: "nas.home.example",
            sshPort: nil,
            user: "ops",
            authMethod: .password,
            sshKeyPath: "",
            remotePort: 8123,
            localPort: 8123,
            remoteBindAddress: "127.0.0.1",
            enabled: false,
            autoReconnect: nil
        )
        let forgejoGit = TunnelConfig(
            id: UUID(uuidString: "44444444-4444-4444-8444-444444444444")!,
            name: "Forgejo Git",
            group: "Homelab",
            host: "git.home.example",
            sshPort: nil,
            user: "git",
            authMethod: .key,
            sshKeyPath: "",
            remotePort: 3000,
            localPort: 3080,
            remoteBindAddress: "127.0.0.1",
            enabled: false,
            autoReconnect: true
        )

        let io = ConfigFileIO(fileURL: configURL)
        try io.save(AppConfig(
            version: AppConfig.currentSchemaVersion,
            tunnels: [vllmJupyter, labSocks5, clickhouseEdge, forgejoGit],
            global: GlobalConfig(appLanguage: .english, probeConnectionQuality: true)
        ))

        let configStore = ConfigStore(io: io)
        let driver = TunnelRuntimeDriver(
            preflightPorts: { ports, _ in (ports.first ?? 0, .available) },
            spawnSSH: { _, _, _, buffer, _ in StaticConnectedProcessHandle(pid: 42108, stderrBuffer: buffer) },
            probeReady: { _, _ in true },
            detectShadow: { _, _ in nil },
            sweepLeftovers: { _, _ in [] },
            validateFileExists: { _ in true },
            now: { Date() },
            sleep: { _ in },
            readinessTimeout: .seconds(5),
            readinessPollInterval: .milliseconds(10),
            stableUptimeThreshold: 60,
            stderrEOFDrainTimeout: .milliseconds(50),
            disconnectDrainTimeout: .milliseconds(50)
        )

        let store = TunnelStore(configStore: configStore, driver: driver, enableSystemMonitors: false)
        try store.credentialStore.setPassword(String(repeating: "x", count: 12), for: clickhouseEdge.id)

        let workspace = TunnelWorkspaceModel(store: store, configStore: configStore)
        let popoverState = PopoverVisibilityState()
        popoverState.isShown = false

        let now = Date()
        if let vllmItem = store.item(for: vllmJupyter.id) {
            vllmItem.setState(.connected(pid: 42108, connectedAt: now.addingTimeInterval(-11_520)))
            vllmItem.setLinkQuality(TunnelLinkQualitySnapshot(
                grade: .good,
                latestRTTMilliseconds: 18.0,
                jitterMilliseconds: 1.2,
                rollingPacketLossPercent: 0.0,
                rttHistoryMilliseconds: [
                    18.4, 17.9, 18.7, 17.5, 18.2, 19.2, 17.8, 18.5,
                    17.6, 18.9, 18.1, 17.4, 18.6, 17.9, 18.3, 18.0,
                ],
                filledBarCount: 4,
                updatedAt: now
            ))
        }
        if let socksItem = store.item(for: labSocks5.id) {
            socksItem.setState(.connected(pid: 42119, connectedAt: now.addingTimeInterval(-3_900)))
            socksItem.setLinkQuality(TunnelLinkQualitySnapshot(
                grade: .good,
                latestRTTMilliseconds: 29.0,
                jitterMilliseconds: 2.1,
                rollingPacketLossPercent: 0.0,
                rttHistoryMilliseconds: [
                    28.5, 29.8, 28.2, 29.4, 30.6, 28.7, 29.1, 27.9,
                    29.6, 28.4, 30.1, 29.2, 28.6, 29.5, 28.8, 29.0,
                ],
                filledBarCount: 4,
                updatedAt: now
            ))
        }
        if let clickhouseItem = store.item(for: clickhouseEdge.id) {
            clickhouseItem.setState(.failed(.localPortInUse(port: 8123, pid: 51904, processName: "clickhouse-local")))
            let sampleStderr = """
            Authenticated to nas.home.example ([198.51.100.42]:22) using "password".
            bind [127.0.0.1]:8123: Address already in use
            channel_setup_fwd_listener_tcpip: cannot listen to port: 8123
            Could not request local forwarding.
            """
            clickhouseItem.stderrBuffer.append(Data(sampleStderr.utf8))
            clickhouseItem.bumpStderrRevision()
            clickhouseItem.isLogDrawerExpanded = true
        }
        if let forgejoItem = store.item(for: forgejoGit.id) {
            forgejoItem.setState(.disconnected)
        }

        workspace.selectedTunnelID = vllmJupyter.id
        workspace.selectedTab = .tunnels
        workspace.isSettingsWindowVisible = false

        XCTAssertEqual(store.totalCount, 4)
        XCTAssertEqual(store.connectedCount, 2)
        XCTAssertEqual(store.failedCount, 1)

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        let measureLocalizer = Localizer(
            language: .english,
            locator: ResourceLocator(),
            userDefaults: nil,
            syncDefaultsOnInit: false
        )
        let naturalPopover = LocalizedRootView(localizer: measureLocalizer) {
            MenuBarPopoverView(
                store: store,
                configStore: configStore,
                workspaceModel: workspace,
                popoverState: popoverState,
                onOpenSettings: {},
                onAddTunnel: {},
                onEditTunnel: { _ in },
                onQuit: {}
            )
        }
        let naturalHost = NSHostingView(rootView: naturalPopover)
        let naturalSize = naturalHost.fittingSize
        XCTAssertEqual(naturalSize.width, 428, accuracy: 2)
        XCTAssertGreaterThan(
            naturalSize.height,
            340,
            "Expected grouped 4-card popover fittingSize height to include header, group headers, cards, and footer without clipping"
        )
        XCTAssertLessThan(
            naturalSize.height,
            580,
            "Expected grouped 4-card popover fittingSize height to stay compact rather than inflating into scroll height"
        )

        // Verify Dark Aqua rendering of popover, Settings (-L multi-rule), and Diagnostics (-L port conflict)
        let darkPopoverImage = try renderViewToBitmap(
            naturalPopover.environment(\.controlActiveState, .key),
            fixedSize: nil,
            appearanceName: .darkAqua
        )
        XCTAssertGreaterThan(darkPopoverImage.pixelsWide, 800)
        XCTAssertGreaterThan(darkPopoverImage.pixelsHigh, 600)

        let darkSettingsView = LocalizedRootView(localizer: measureLocalizer) {
            SettingsWindowView(workspaceModel: workspace, showsPreviewTabBar: true)
                .frame(width: 840, height: 820)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .environment(\.controlActiveState, .key)
        let darkSettingsImage = try renderViewToBitmap(
            darkSettingsView,
            fixedSize: NSSize(width: 840, height: 820),
            appearanceName: .darkAqua
        )
        XCTAssertEqual(darkSettingsImage.pixelsWide, 1680)
        XCTAssertEqual(darkSettingsImage.pixelsHigh, 1640)

        // Verify -D SOCKS5 inspector renders cleanly in Dark Aqua too
        workspace.selectedTunnelID = labSocks5.id
        let darkDynamicImage = try renderViewToBitmap(
            darkSettingsView,
            fixedSize: NSSize(width: 840, height: 820),
            appearanceName: .darkAqua
        )
        XCTAssertEqual(darkDynamicImage.pixelsWide, 1680)
        workspace.selectedTunnelID = vllmJupyter.id

        guard let outputDirPath = ProcessInfo.processInfo.environment["TUNNELBAR_CAPTURE_SCREENSHOTS_DIR"],
              !outputDirPath.isEmpty
        else {
            return
        }

        let outputDir = URL(fileURLWithPath: outputDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let heroAppIcon = NSImage(contentsOf: repoRoot.appendingPathComponent("assets/AppIcon.png"))

        for (language, suffix, clockText) in [
            (AppLanguage.english, "", "Mon 9:41 AM"),
            (AppLanguage.simplifiedChinese, "-zh", "周一 09:41"),
        ] {
            let localizer = Localizer(
                language: language,
                locator: ResourceLocator(),
                userDefaults: nil,
                syncDefaultsOnInit: false
            )

            let heroPoster = LocalizedRootView(localizer: localizer) {
                TunnelBarHeroPosterView(language: language, appIcon: heroAppIcon) {
                    MenuBarPopoverView(
                        store: store,
                        configStore: configStore,
                        workspaceModel: workspace,
                        popoverState: popoverState,
                        onOpenSettings: {},
                        onAddTunnel: {},
                        onEditTunnel: { _ in },
                        onQuit: {}
                    )
                }
            }
            .environment(\.controlActiveState, .key)
            .environment(\.colorScheme, .dark)
            .tint(.accentColor)

            try renderViewToPNG(
                heroPoster,
                fixedSize: NSSize(width: 888, height: 468),
                appearanceName: .darkAqua,
                destination: outputDir.appendingPathComponent("hero\(suffix).png")
            )

            let popoverCard = LocalizedRootView(localizer: localizer) {
                MenuBarPopoverShowcaseFrame(activeCount: store.connectedCount, clockText: clockText) {
                    MenuBarPopoverView(
                        store: store,
                        configStore: configStore,
                        workspaceModel: workspace,
                        popoverState: popoverState,
                        onOpenSettings: {},
                        onAddTunnel: {},
                        onEditTunnel: { _ in },
                        onQuit: {}
                    )
                }
            }
            .environment(\.controlActiveState, .key)
            .tint(.accentColor)

            try renderViewToPNG(
                popoverCard,
                fixedSize: nil,
                appearanceName: .aqua,
                destination: outputDir.appendingPathComponent("popover\(suffix).png")
            )

            let darkPopoverCard = LocalizedRootView(localizer: localizer) {
                MenuBarPopoverShowcaseFrame(activeCount: store.connectedCount, clockText: clockText, isDark: true) {
                    MenuBarPopoverView(
                        store: store,
                        configStore: configStore,
                        workspaceModel: workspace,
                        popoverState: popoverState,
                        onOpenSettings: {},
                        onAddTunnel: {},
                        onEditTunnel: { _ in },
                        onQuit: {}
                    )
                }
            }
            .environment(\.controlActiveState, .key)
            .environment(\.colorScheme, .dark)
            .tint(.accentColor)

            try renderViewToPNG(
                darkPopoverCard,
                fixedSize: nil,
                appearanceName: .darkAqua,
                destination: outputDir.appendingPathComponent("popover-dark\(suffix).png")
            )

            workspace.selectedTab = .tunnels
            workspace.selectedTunnelID = vllmJupyter.id

            let settingsCard = LocalizedRootView(localizer: localizer) {
                SettingsWindowView(workspaceModel: workspace, showsPreviewTabBar: true)
                    .frame(width: 840, height: 860)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.14), lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(0.18), radius: 16, y: 8)
                    .padding(24)
                    .background(
                        LinearGradient(
                            colors: [
                                Color(red: 0.93, green: 0.95, blue: 0.97),
                                Color(red: 0.89, green: 0.92, blue: 0.96),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
            .environment(\.controlActiveState, .key)
            .tint(.accentColor)

            try renderViewToPNG(
                settingsCard,
                fixedSize: NSSize(width: 888, height: 908),
                appearanceName: .aqua,
                destination: outputDir.appendingPathComponent("settings\(suffix).png")
            )

            workspace.selectedTunnelID = clickhouseEdge.id

            let diagnosticsCard = LocalizedRootView(localizer: localizer) {
                SettingsWindowView(workspaceModel: workspace, showsPreviewTabBar: true)
                    .frame(width: 840, height: 900)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.14), lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(0.18), radius: 16, y: 8)
                    .padding(24)
                    .background(
                        LinearGradient(
                            colors: [
                                Color(red: 0.93, green: 0.95, blue: 0.97),
                                Color(red: 0.89, green: 0.92, blue: 0.96),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
            .environment(\.controlActiveState, .key)
            .tint(.accentColor)

            try renderViewToPNG(
                diagnosticsCard,
                fixedSize: NSSize(width: 888, height: 948),
                appearanceName: .aqua,
                destination: outputDir.appendingPathComponent("diagnostics\(suffix).png")
            )
        }
    }

    @MainActor
    func testStatusPaletteAppearanceAdaptationAndContrast() throws {
        let lightAppearance = try XCTUnwrap(NSAppearance(named: .aqua))
        let darkAppearance = try XCTUnwrap(NSAppearance(named: .darkAqua))

        func resolveSRGB(_ color: Color, in appearance: NSAppearance) throws -> (r: Double, g: Double, b: Double, a: Double) {
            var resolved: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                resolved = NSColor(color).usingColorSpace(.sRGB)
            }
            let srgb = try XCTUnwrap(resolved)
            return (
                Double(srgb.redComponent),
                Double(srgb.greenComponent),
                Double(srgb.blueComponent),
                Double(srgb.alphaComponent)
            )
        }

        func relativeLuminance(_ rgb: (r: Double, g: Double, b: Double)) -> Double {
            func linearize(_ channel: Double) -> Double {
                channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linearize(rgb.r) + 0.7152 * linearize(rgb.g) + 0.0722 * linearize(rgb.b)
        }

        func contrastRatio(_ a: (r: Double, g: Double, b: Double), _ b: (r: Double, g: Double, b: Double)) -> Double {
            let l1 = relativeLuminance(a)
            let l2 = relativeLuminance(b)
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }

        let dotLight = try resolveSRGB(StatusPalette.connectedDot, in: lightAppearance)
        let dotDark = try resolveSRGB(StatusPalette.connectedDot, in: darkAppearance)
        let inkLight = try resolveSRGB(StatusPalette.connectedInk, in: lightAppearance)
        let inkDark = try resolveSRGB(StatusPalette.connectedInk, in: darkAppearance)
        let haloLight = try resolveSRGB(StatusPalette.connectedHalo, in: lightAppearance)
        let haloDark = try resolveSRGB(StatusPalette.connectedHalo, in: darkAppearance)
        let wellLight = try resolveSRGB(StatusPalette.wellFillRecessed, in: lightAppearance)
        let wellDark = try resolveSRGB(StatusPalette.wellFillRecessed, in: darkAppearance)

        // Optical Mint-Cyan connectedDot (#0C856E Light / #32E2B8 Dark)
        XCTAssertEqual(dotLight.r, 0.047, accuracy: 0.002)
        XCTAssertEqual(dotLight.g, 0.522, accuracy: 0.002)
        XCTAssertEqual(dotLight.b, 0.431, accuracy: 0.002)
        XCTAssertEqual(dotDark.r, 0.196, accuracy: 0.002)
        XCTAssertEqual(dotDark.g, 0.886, accuracy: 0.002)
        XCTAssertEqual(dotDark.b, 0.722, accuracy: 0.002)

        // Optical Mint-Cyan connectedInk (#086553 Light / #69F0CE Dark)
        XCTAssertEqual(inkLight.r, 0.031, accuracy: 0.002)
        XCTAssertEqual(inkLight.g, 0.396, accuracy: 0.002)
        XCTAssertEqual(inkLight.b, 0.325, accuracy: 0.002)
        XCTAssertEqual(inkDark.r, 0.412, accuracy: 0.002)
        XCTAssertEqual(inkDark.g, 0.941, accuracy: 0.002)
        XCTAssertEqual(inkDark.b, 0.808, accuracy: 0.002)

        // Optical Mint-Cyan halo opacity (14% Light / 20% Dark)
        XCTAssertEqual(haloLight.a, 0.14, accuracy: 0.005)
        XCTAssertEqual(haloDark.a, 0.20, accuracy: 0.005)

        // Tonal RecessedWell (#E7ECF2 @ 82% Light, #0B1017 @ 68% Dark — never dark black in Light Mode)
        XCTAssertEqual(wellLight.r, 0.906, accuracy: 0.005)
        XCTAssertEqual(wellLight.g, 0.925, accuracy: 0.005)
        XCTAssertEqual(wellLight.b, 0.949, accuracy: 0.005)
        XCTAssertEqual(wellLight.a, 0.82, accuracy: 0.01)
        XCTAssertGreaterThan(relativeLuminance((wellLight.r, wellLight.g, wellLight.b)), 0.75)
        XCTAssertEqual(wellDark.r, 0.043, accuracy: 0.005)
        XCTAssertEqual(wellDark.g, 0.063, accuracy: 0.005)
        XCTAssertEqual(wellDark.b, 0.090, accuracy: 0.005)
        XCTAssertEqual(wellDark.a, 0.68, accuracy: 0.01)

        // Verify WCAG >= 4.5:1 contrast on Light white, Light recessed well, and Dark surface
        let whiteContrast = contrastRatio((inkLight.r, inkLight.g, inkLight.b), (1.0, 1.0, 1.0))
        XCTAssertGreaterThanOrEqual(whiteContrast, 4.5)

        let lightWellContrast = contrastRatio((inkLight.r, inkLight.g, inkLight.b), (wellLight.r, wellLight.g, wellLight.b))
        XCTAssertGreaterThanOrEqual(lightWellContrast, 4.5)

        let darkSurfaceContrast = contrastRatio((inkDark.r, inkDark.g, inkDark.b), (0.118, 0.118, 0.118))
        XCTAssertGreaterThanOrEqual(darkSurfaceContrast, 4.5)
    }

    @MainActor
    func testGrouped25TunnelFilterPerformanceAndFlatVsGroupedSizing() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-perf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Flat mode (no groups): zero named sections, compact popover sizing
        let flatTunnels = (0..<3).map { index in
            TunnelConfig(
                name: "Flat Service \(index)",
                group: "",
                host: "flat-\(index).example.com",
                remotePort: 5432 + index,
                localPort: 15432 + index
            )
        }
        let flatIO = ConfigFileIO(fileURL: tempDir.appendingPathComponent("flat.json"))
        try flatIO.save(AppConfig(version: AppConfig.currentSchemaVersion, tunnels: flatTunnels))
        let flatConfigStore = ConfigStore(io: flatIO)
        let flatStore = TunnelStore(configStore: flatConfigStore, enableSystemMonitors: false)
        let flatWorkspace = TunnelWorkspaceModel(store: flatStore, configStore: flatConfigStore)

        XCTAssertFalse(TunnelListGrouping.hasNamedGroups(in: flatStore.items))
        let flatSections = TunnelListGrouping.sections(from: flatStore.items)
        XCTAssertEqual(flatSections.count, 1)
        XCTAssertFalse(flatSections[0].isNamedGroup)
        XCTAssertEqual(flatSections[0].items.count, 3)

        // 2. Grouped 25 multi-rule tunnels: ungrouped first, named groups in declaration order
        let groupNames = ["", "Production", "Staging", "Analytics", "Infra", "Sandbox"]
        var groupedTunnels: [TunnelConfig] = []
        for index in 0..<25 {
            let group = groupNames[index % groupNames.count]
            let rules: [ForwardRule] = index % 3 == 0
                ? [
                    ForwardRule(kind: .local(localPort: 20_000 + index * 2, remoteBindAddress: "127.0.0.1", remotePort: 5432)),
                    ForwardRule(kind: .dynamic(localPort: 20_001 + index * 2)),
                ]
                : [
                    ForwardRule(kind: .local(localPort: 20_000 + index * 2, remoteBindAddress: "127.0.0.1", remotePort: 8080)),
                ]
            groupedTunnels.append(TunnelConfig(
                name: "Service \(index)",
                group: group,
                host: "node-\(index).example.com",
                user: "ops",
                rules: rules
            ))
        }

        let groupedIO = ConfigFileIO(fileURL: tempDir.appendingPathComponent("grouped.json"))
        try groupedIO.save(AppConfig(version: AppConfig.currentSchemaVersion, tunnels: groupedTunnels))
        let groupedConfigStore = ConfigStore(io: groupedIO)
        let groupedStore = TunnelStore(configStore: groupedConfigStore, enableSystemMonitors: false)
        let groupedWorkspace = TunnelWorkspaceModel(store: groupedStore, configStore: groupedConfigStore)

        XCTAssertTrue(TunnelListGrouping.hasNamedGroups(in: groupedStore.items))
        let allSections = TunnelListGrouping.sections(from: groupedStore.items)
        XCTAssertEqual(allSections.map(\.name), ["", "Production", "Staging", "Analytics", "Infra", "Sandbox"])
        XCTAssertFalse(allSections[0].isNamedGroup)

        let socksSections = TunnelListGrouping.sections(from: groupedStore.items, query: "socks5")
        XCTAssertEqual(socksSections.flatMap(\.items).count, 9)

        // Measure 25-tunnel grouped filter latency across 11 runs on @MainActor (must be < 16.0 ms)
        let queries = ["", "staging", "2001", "socks5", "node-1", "prod", "ops"]
        var durationsMS: [Double] = []
        let clock = ContinuousClock()
        // Warmup
        _ = TunnelListGrouping.sections(from: groupedStore.items, query: "staging")
        for runIndex in 0..<11 {
            let q = queries[runIndex % queries.count]
            let elapsed = clock.measure {
                let result = TunnelListGrouping.sections(from: groupedStore.items, query: q)
                XCTAssertFalse(result.isEmpty)
            }
            let ms = Double(elapsed.components.seconds) * 1_000.0
                + Double(elapsed.components.attoseconds) / 1e15
            durationsMS.append(ms)
        }
        let sortedMS = durationsMS.sorted()
        let medianMS = sortedMS[sortedMS.count / 2]
        let minMS = sortedMS.first ?? 0
        let maxMS = sortedMS.last ?? 0
        print(String(
            format: "[Perf] filterGroupedTunnels(25 items, n=%d): median=%.3f ms (range=%.3f..%.3f ms)",
            sortedMS.count,
            medianMS,
            minMS,
            maxMS
        ))
        XCTAssertLessThan(medianMS, 16.0)

        // Verify 25-tunnel grouped popover uses bounded scroll height without clipping header/footer
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let localizer = Localizer(language: .english, locator: ResourceLocator(), userDefaults: nil, syncDefaultsOnInit: false)
        let popoverState = PopoverVisibilityState()
        let bigPopoverHost = NSHostingView(rootView: LocalizedRootView(localizer: localizer) {
            MenuBarPopoverView(
                store: groupedStore,
                configStore: groupedConfigStore,
                workspaceModel: groupedWorkspace,
                popoverState: popoverState,
                onOpenSettings: {},
                onAddTunnel: {},
                onEditTunnel: { _ in },
                onQuit: {}
            )
        })
        let bigSize = bigPopoverHost.fittingSize
        XCTAssertEqual(bigSize.width, 428, accuracy: 2)
        XCTAssertLessThan(bigSize.height, 560, "25-tunnel popover must scroll inside bounded height")
        _ = flatWorkspace
    }

    @MainActor
    func testCollapsedGroupsUserDefaultsPersistenceConflictRecoveryAndGlobalShortcutValidation() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-pr4-logic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "\(AppIdentity.bundleIdentifier).tests.pr4.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tunnel = TunnelConfig(
            name: "Multi Rule",
            group: "Staging",
            host: "app.example.com",
            rules: [
                ForwardRule(kind: .local(localPort: 6379, remoteBindAddress: "127.0.0.1", remotePort: 6379)),
                ForwardRule(kind: .dynamic(localPort: 1080)),
            ]
        )
        let configURL = tempDir.appendingPathComponent("config.json")
        let io = ConfigFileIO(fileURL: configURL)
        try io.save(AppConfig(version: AppConfig.currentSchemaVersion, tunnels: [tunnel]))
        let configStore = ConfigStore(io: io)

        let driver = TunnelRuntimeDriver(
            preflightPorts: { ports, _ in (ports.first ?? 0, .available) },
            spawnSSH: { _, _, _, buffer, _ in StaticConnectedProcessHandle(pid: 55111, stderrBuffer: buffer) },
            probeReady: { _, _ in true },
            detectShadow: { _, _ in nil },
            sweepLeftovers: { _, _ in [] },
            validateFileExists: { _ in true },
            now: { Date() },
            sleep: { _ in },
            readinessTimeout: .seconds(2),
            readinessPollInterval: .milliseconds(5),
            stableUptimeThreshold: 60,
            stderrEOFDrainTimeout: .milliseconds(20),
            disconnectDrainTimeout: .milliseconds(20)
        )
        let store = TunnelStore(configStore: configStore, driver: driver, enableSystemMonitors: false)
        let workspace = TunnelWorkspaceModel(
            store: store,
            configStore: configStore,
            uiStateDefaults: defaults
        )

        // 1. Collapsed groups persist in UserDefaults, NEVER in config.json
        XCTAssertFalse(workspace.isGroupCollapsed("Staging"))
        workspace.toggleGroupCollapsed("Staging")
        XCTAssertTrue(workspace.isGroupCollapsed("Staging"))
        XCTAssertEqual(defaults.stringArray(forKey: TunnelWorkspaceModel.collapsedGroupsDefaultsKey), ["Staging"])

        let reloadedWorkspace = TunnelWorkspaceModel(
            store: store,
            configStore: configStore,
            uiStateDefaults: defaults
        )
        XCTAssertTrue(reloadedWorkspace.isGroupCollapsed("Staging"))
        let rawConfigText = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertFalse(rawConfigText.contains("TunnelBarCollapsedGroups"))

        // 2. 1-click free-port conflict recovery updates only the colliding rule and reconnects
        store.item(for: tunnel.id)?.setState(.failed(.localPortInUse(port: 6379, pid: 48210, processName: "redis-server")))
        let resolved = workspace.resolvePortConflict(for: tunnel.id, busyPort: 6379, newLocalPort: 6380)
        XCTAssertTrue(resolved)
        let updatedConfig = try XCTUnwrap(store.item(for: tunnel.id)?.config)
        XCTAssertEqual(updatedConfig.locallyBoundPorts, [6380, 1080])

        let deadline = Date().addingTimeInterval(2.0)
        while store.item(for: tunnel.id)?.state.isConnected != true, Date() < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(store.item(for: tunnel.id)?.state.isConnected, true)
        store.disconnectAllForExit()

        // 3. GlobalShortcut validation & formatting
        let validShortcut = GlobalShortcut(keyCode: UInt32(kVK_ANSI_T), carbonModifiers: UInt32(optionKey | cmdKey))
        XCTAssertTrue(validShortcut.isValid)
        XCTAssertEqual(validShortcut.displayString, "⌥⌘T")

        let shiftOnly = GlobalShortcut(keyCode: UInt32(kVK_ANSI_T), carbonModifiers: UInt32(shiftKey))
        XCTAssertFalse(shiftOnly.isValid)

        let bareKey = GlobalShortcut(keyCode: UInt32(kVK_ANSI_T), carbonModifiers: 0)
        XCTAssertFalse(bareKey.isValid)

        let modifierOnly = GlobalShortcut(keyCode: UInt32(kVK_Command), carbonModifiers: UInt32(cmdKey))
        XCTAssertFalse(modifierOnly.isValid)

        // 4. Grouped status item context menu includes per-group submenus only when groups exist
        let localizer = Localizer(language: .english, locator: ResourceLocator(), userDefaults: nil, syncDefaultsOnInit: false)
        let groupedMenu = StatusItemController.makeContextMenu(
            localizer: localizer,
            canConnectAll: true,
            canDisconnectAll: true,
            groups: [
                StatusMenuGroupEntry(name: "Production", connectedCount: 2, totalCount: 2, canConnect: false, canDisconnect: true),
                StatusMenuGroupEntry(name: "Staging", connectedCount: 0, totalCount: 2, canConnect: true, canDisconnect: false),
            ],
            target: nil
        )
        let prodItem = try XCTUnwrap(groupedMenu.items.first { $0.title == "Production (2/2)" })
        let prodSubmenu = try XCTUnwrap(prodItem.submenu)
        XCTAssertEqual(prodSubmenu.items.map(\.title), ["Connect Group", "Disconnect Group"])
        XCTAssertFalse(prodSubmenu.items[0].isEnabled)
        XCTAssertTrue(prodSubmenu.items[1].isEnabled)
    }

    @MainActor
    func testSettingsWindowReleasesViewHierarchyOnCloseAndCachesSSHAliasesWhileVisible() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-lifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        let io = ConfigFileIO(fileURL: dir.appendingPathComponent("config.json"))
        try io.save(AppConfig(tunnels: [
            TunnelConfig(name: "API", host: "api.example.com", remotePort: 8080, localPort: 18080),
        ]))
        let configStore = ConfigStore(io: io)
        let store = TunnelStore(configStore: configStore, enableSystemMonitors: false)
        let localizer = Localizer(language: .english, locator: ResourceLocator(), userDefaults: nil, syncDefaultsOnInit: false)

        var aliasScanCount = 0
        let workspace = TunnelWorkspaceModel(
            store: store,
            configStore: configStore,
            localizer: localizer,
            sshAliasesProvider: {
                aliasScanCount += 1
                return ["prod-bastion", "staging-box"]
            }
        )

        workspace.isSettingsWindowVisible = true
        XCTAssertEqual(workspace.loadSSHConfigAliases(), ["prod-bastion", "staging-box"])
        XCTAssertEqual(workspace.loadSSHConfigAliases(), ["prod-bastion", "staging-box"])
        XCTAssertEqual(aliasScanCount, 1)

        let controller = SettingsWindowController(workspaceModel: workspace, localizer: localizer)
        XCTAssertFalse(controller.hasLoadedWindow)

        let window = controller.loadWindowIfNeeded()
        XCTAssertTrue(controller.hasLoadedWindow)
        XCTAssertNotNil(window.contentViewController)

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
        XCTAssertFalse(controller.hasLoadedWindow)
        XCTAssertNil(window.contentViewController)
        XCTAssertFalse(workspace.isSettingsWindowVisible)

        // Closing the Settings window invalidates the alias cache so the next open rescans ~/.ssh/config.
        XCTAssertEqual(workspace.loadSSHConfigAliases(), ["prod-bastion", "staging-box"])
        XCTAssertEqual(aliasScanCount, 2)
    }

    @MainActor
    private func renderViewToPNG<V: View>(
        _ view: V,
        fixedSize: NSSize?,
        appearanceName: NSAppearance.Name,
        destination: URL
    ) throws {
        let rep = try renderViewToBitmap(view, fixedSize: fixedSize, appearanceName: appearanceName)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "UIScreenshotSnapshotTests", code: 2)
        }
        try pngData.write(to: destination, options: .atomic)
    }

    @MainActor
    private func renderViewToBitmap<V: View>(
        _ view: V,
        fixedSize: NSSize?,
        appearanceName: NSAppearance.Name
    ) throws -> NSBitmapImageRep {
        let hostingView = NSHostingView(rootView: view)
        let appearance = NSAppearance(named: appearanceName)
        hostingView.appearance = appearance

        let resolvedSize: NSSize
        if let fixedSize {
            resolvedSize = fixedSize
        } else {
            let fitting = hostingView.fittingSize
            resolvedSize = NSSize(width: ceil(fitting.width), height: ceil(fitting.height))
        }
        hostingView.frame = NSRect(origin: .zero, size: resolvedSize)

        let window = ActiveAppearanceOffscreenWindow(
            contentRect: NSRect(origin: .zero, size: resolvedSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = hostingView
        window.setFrame(
            NSRect(x: -10_000, y: -10_000, width: resolvedSize.width, height: resolvedSize.height),
            display: true
        )

        hostingView.layoutSubtreeIfNeeded()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        hostingView.layoutSubtreeIfNeeded()
        CATransaction.flush()

        let scale = 2
        let pixelWidth = Int(resolvedSize.width) * scale
        let pixelHeight = Int(resolvedSize.height) * scale
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "UIScreenshotSnapshotTests", code: 1)
        }
        rep.size = resolvedSize
        hostingView.cacheDisplay(in: hostingView.bounds, to: rep)
        window.orderOut(nil)
        return rep
    }
}
