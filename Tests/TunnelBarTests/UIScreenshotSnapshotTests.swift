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

private struct TunnelBarHeroPosterView: View {
    let language: AppLanguage
    let appIcon: NSImage?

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

            VStack(alignment: .leading, spacing: 0) {
                headerRow
                Spacer(minLength: 24)
                headlineBlock
                Spacer(minLength: 26)
                conduitShowcaseBar
                pillsRow
                    .padding(.top, 12)
            }
            .padding(.horizontal, 44)
            .padding(.vertical, 36)
        }
        .frame(width: 888, height: 456)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.18),
                            mintAccent.opacity(0.20),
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
                    Color(red: 0.026, green: 0.043, blue: 0.082),
                    Color(red: 0.038, green: 0.072, blue: 0.138),
                    Color(red: 0.020, green: 0.033, blue: 0.066),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [
                    Color(red: 0.14, green: 0.88, blue: 0.78).opacity(0.20),
                    Color(red: 0.08, green: 0.56, blue: 0.84).opacity(0.09),
                    Color.clear,
                ],
                center: UnitPoint(x: 0.78, y: 0.44),
                startRadius: 16,
                endRadius: 420
            )

            RadialGradient(
                colors: [
                    Color(red: 0.18, green: 0.45, blue: 0.92).opacity(0.16),
                    Color.clear,
                ],
                center: UnitPoint(x: 0.18, y: 0.08),
                startRadius: 8,
                endRadius: 340
            )
        }
    }

    private var headerRow: some View {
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

            Spacer(minLength: 0)

            Text(verbatim: isChinese ? "macOS 14+  ·  Swift 6  ·  原生 OpenSSH" : "macOS 14+  ·  Swift 6  ·  /usr/bin/ssh")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(red: 0.70, green: 0.80, blue: 0.91))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .inset(by: 0.5)
                        .stroke(Color.white.opacity(0.13), lineWidth: 0.75)
                )
        }
    }

    private var headlineBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: isChinese ? 6 : 2) {
                Text(verbatim: isChinese ? "每一条 SSH 隧道，" : "Every SSH tunnel,")
                    .font(.system(size: isChinese ? 38 : 42, weight: .bold))
                    .tracking(isChinese ? -0.3 : -0.9)
                    .foregroundStyle(primaryInk)

                Text(verbatim: isChinese ? "在菜单栏里清晰可见、断线自愈。" : "self-healing in your menu bar.")
                    .font(.system(size: isChinese ? 38 : 42, weight: .bold))
                    .tracking(isChinese ? -0.3 : -0.9)
                    .foregroundStyle(mintAccent)
            }

            HStack(spacing: 0) {
                Text(verbatim: isChinese ? "本地 -L 与 -D SOCKS5" : "OpenSSH -L & -D SOCKS5")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color(red: 0.91, green: 0.95, blue: 1.0))
                Text(
                    verbatim: isChinese
                        ? "  ·  实时时延遥测  ·  端口冲突一键改绑  ·  内置 CLI 与 Agent Skill"
                        : "  ·  live RTT telemetry  ·  1-click port conflict fix  ·  CLI & Agent Skill"
                )
                .font(.system(size: 14.5, weight: .regular))
                .foregroundStyle(secondaryInk)
            }
        }
    }

    private var conduitShowcaseBar: some View {
        HStack(spacing: 10) {
            conduitNodePill(
                symbol: "laptopcomputer",
                symbolColor: mintAccent,
                label: "127.0.0.1:8000 · :8888"
            )

            HeroOpticalBridge()

            conduitNodePill(
                symbol: "globe",
                symbolColor: Color(red: 0.48, green: 0.82, blue: 0.99),
                label: "ml@h100.lab.example:2222"
            )

            HeroOpticalBridge()

            HStack(spacing: 7) {
                Circle()
                    .fill(mintAccent)
                    .frame(width: 7, height: 7)
                    .shadow(color: mintAccent.opacity(0.75), radius: 4)

                Text(verbatim: "vLLM & Jupyter")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(primaryInk)

                Text(verbatim: "·")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(secondaryInk.opacity(0.7))

                Text(verbatim: "18 ms")
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(mintAccent)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(mintAccent.opacity(0.11))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(mintAccent.opacity(0.30), lineWidth: 0.75)
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color(red: 0.052, green: 0.092, blue: 0.168).opacity(0.88))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(mintAccent.opacity(0.24), lineWidth: 0.9)
        )
    }

    private func conduitNodePill(symbol: String, symbolColor: Color, label: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(symbolColor)
            Text(verbatim: label)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Color(red: 0.92, green: 0.96, blue: 1.0))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    private var pillsRow: some View {
        let items: [(symbol: String, tint: Color, title: String)] = [
            (
                "point.3.connected.trianglepath.dotted",
                Color(red: 0.10, green: 0.74, blue: 0.65),
                isChinese ? "单会话多规则 -L / -D" : "Multi-Rule -L & -D"
            ),
            (
                "bolt.horizontal.fill",
                Color(red: 0.05, green: 0.58, blue: 0.88),
                isChinese ? "休眠与切网自动自愈" : "Sleep & Wi-Fi Heal"
            ),
            (
                "arrow.triangle.swap",
                Color(red: 0.88, green: 0.54, blue: 0.12),
                isChinese ? "端口冲突一键改绑" : "1-Click Port Fix"
            ),
            (
                "terminal.fill",
                Color(red: 0.30, green: 0.46, blue: 0.94),
                isChinese ? "CLI 与 Agent Skill" : "CLI & Agent Skill"
            ),
        ]

        return HStack(spacing: 12) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(item.tint)
                            .frame(width: 26, height: 26)
                        Image(systemName: item.symbol)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.white)
                    }

                    Text(verbatim: item.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 0.90, green: 0.95, blue: 1.0))
                        .lineLimit(1)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 11)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color(red: 0.046, green: 0.078, blue: 0.142).opacity(0.92))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
                )
            }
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
            let heroPoster = TunnelBarHeroPosterView(language: language, appIcon: heroAppIcon)
                .environment(\.colorScheme, .dark)

            try renderViewToPNG(
                heroPoster,
                fixedSize: NSSize(width: 888, height: 456),
                appearanceName: .darkAqua,
                destination: outputDir.appendingPathComponent("hero\(suffix).png")
            )
            let localizer = Localizer(
                language: language,
                locator: ResourceLocator(),
                userDefaults: nil,
                syncDefaultsOnInit: false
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
