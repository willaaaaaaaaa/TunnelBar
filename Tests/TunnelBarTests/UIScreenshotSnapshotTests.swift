import AppKit
import Foundation
import QuartzCore
import SwiftUI
import XCTest
@testable import TunnelBar

private final class StaticConnectedProcessHandle: SSHProcessHandle, Sendable {
    let pid: pid_t
    let spawnEpoch: StderrRingBuffer.StreamEpoch

    var hasExited: Bool { false }
    var exitCode: Int32? { nil }

    init(pid: pid_t, stderrBuffer: StderrRingBuffer) {
        self.pid = pid
        self.spawnEpoch = stderrBuffer.beginStream()
    }

    func waitForExit() async -> Int32 {
        await withCheckedContinuation { _ in }
    }

    @discardableResult
    func terminateAndDrain(timeout: Duration) async -> Int32 { 0 }
    func sendSIGTERMIfAlive() {}
    func sendSIGKILLIfAlive() {}
}

@MainActor
private final class ActiveAppearanceOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isMainWindow: Bool { true }
}

private struct MenuBarPopoverShowcaseFrame<Content: View>: View {
    let activeCount: Int
    let clockText: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            menuBarStrip
            content()
                .background(Color(nsColor: .windowBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.14), lineWidth: 0.75)
                )
                .shadow(color: Color.black.opacity(0.18), radius: 16, y: 7)
                .padding(.top, 7)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
        }
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.92, green: 0.94, blue: 0.97),
                    Color(red: 0.88, green: 0.91, blue: 0.96),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private var menuBarStrip: some View {
        HStack(spacing: 14) {
            Spacer(minLength: 0)

            Image(systemName: "wifi")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.black.opacity(0.72))

            HStack(spacing: 3.5) {
                Image(nsImage: StatusItemController.makeTemplateIcon(for: .connected))
                    .renderingMode(.template)
                    .foregroundStyle(Color.black.opacity(0.88))
                Text(verbatim: "\(activeCount)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.black.opacity(0.88))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.black.opacity(0.12))
            )

            Image(systemName: "switch.2")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.black.opacity(0.72))

            Text(verbatim: clockText)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(Color.black.opacity(0.84))
        }
        .padding(.horizontal, 20)
        .frame(height: 28)
        .background(Color.white.opacity(0.78))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.black.opacity(0.09))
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
        let postgres = TunnelConfig(
            id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
            name: "Prod Postgres",
            host: "db.example.com",
            sshPort: 2222,
            user: "ops",
            authMethod: .key,
            sshKeyPath: "~/.ssh/id_ed25519",
            remotePort: 5432,
            localPort: 15432,
            remoteBindAddress: "127.0.0.1",
            enabled: true,
            autoReconnect: true
        )
        let stagingWeb = TunnelConfig(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!,
            name: "Staging Web",
            host: "staging-jump",
            sshPort: nil,
            user: "",
            authMethod: .key,
            sshKeyPath: "",
            remotePort: 8080,
            localPort: 8080,
            remoteBindAddress: "127.0.0.1",
            enabled: true,
            autoReconnect: nil
        )
        let redis = TunnelConfig(
            id: UUID(uuidString: "33333333-3333-4333-8333-333333333333")!,
            name: "Staging Redis",
            host: "cache.example.com",
            sshPort: nil,
            user: "ops",
            authMethod: .password,
            sshKeyPath: "",
            remotePort: 6379,
            localPort: 6379,
            remoteBindAddress: "127.0.0.1",
            enabled: false,
            autoReconnect: nil
        )
        let grafana = TunnelConfig(
            id: UUID(uuidString: "44444444-4444-4444-8444-444444444444")!,
            name: "Metrics Grafana",
            host: "metrics.example.com",
            sshPort: nil,
            user: "ops",
            authMethod: .key,
            sshKeyPath: "",
            remotePort: 3000,
            localPort: 3000,
            remoteBindAddress: "127.0.0.1",
            enabled: false,
            autoReconnect: true
        )

        let io = ConfigFileIO(fileURL: configURL)
        try io.save(AppConfig(
            version: AppConfig.currentSchemaVersion,
            tunnels: [postgres, stagingWeb, redis, grafana],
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
        try store.credentialStore.setPassword(String(repeating: "x", count: 12), for: redis.id)

        let workspace = TunnelWorkspaceModel(store: store, configStore: configStore)
        let popoverState = PopoverVisibilityState()
        popoverState.isShown = false

        let now = Date()
        if let pgItem = store.item(for: postgres.id) {
            pgItem.setState(.connected(pid: 42108, connectedAt: now.addingTimeInterval(-8_040)))
            pgItem.setLinkQuality(TunnelLinkQualitySnapshot(
                grade: .good,
                latestRTTMilliseconds: 24.0,
                jitterMilliseconds: 1.6,
                rollingPacketLossPercent: 0.0,
                rttHistoryMilliseconds: [
                    25.2, 23.8, 24.5, 22.9, 24.1, 26.0, 23.4, 24.8,
                    23.6, 25.1, 24.0, 23.2, 24.7, 23.9, 24.3, 24.0,
                ],
                filledBarCount: 4,
                updatedAt: now
            ))
        }
        if let webItem = store.item(for: stagingWeb.id) {
            webItem.setState(.connected(pid: 42119, connectedAt: now.addingTimeInterval(-2_460)))
            webItem.setLinkQuality(TunnelLinkQualitySnapshot(
                grade: .fair,
                latestRTTMilliseconds: 148.0,
                jitterMilliseconds: 8.2,
                rollingPacketLossPercent: 0.0,
                rttHistoryMilliseconds: [
                    142.0, 151.0, 146.0, 155.0, 139.0, 149.0, 158.0, 144.0,
                    150.0, 147.0, 153.0, 141.0, 149.0, 152.0, 145.0, 148.0,
                ],
                filledBarCount: 3,
                updatedAt: now
            ))
        }
        if let redisItem = store.item(for: redis.id) {
            redisItem.setState(.failed(.localPortInUse(port: 6379, pid: 48210, processName: "redis-server")))
            let sampleStderr = """
            Authenticated to cache.example.com ([198.51.100.24]:22) using "password".
            bind [127.0.0.1]:6379: Address already in use
            channel_setup_fwd_listener_tcpip: cannot listen to port: 6379
            Could not request local forwarding.
            """
            redisItem.stderrBuffer.append(Data(sampleStderr.utf8))
            redisItem.bumpStderrRevision()
            redisItem.isLogDrawerExpanded = true
        }
        if let grafanaItem = store.item(for: grafana.id) {
            grafanaItem.setState(.disconnected)
        }

        workspace.selectedTunnelID = postgres.id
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
            300,
            "Expected 4-card popover fittingSize height to include header, all cards, and footer without clipping"
        )
        XCTAssertLessThan(
            naturalSize.height,
            520,
            "Expected 4-card popover fittingSize height to stay compact rather than inflating into scroll height"
        )

        guard let outputDirPath = ProcessInfo.processInfo.environment["TUNNELBAR_CAPTURE_SCREENSHOTS_DIR"],
              !outputDirPath.isEmpty
        else {
            return
        }

        let outputDir = URL(fileURLWithPath: outputDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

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
                destination: outputDir.appendingPathComponent("popover\(suffix).png")
            )

            workspace.selectedTab = .tunnels
            workspace.selectedTunnelID = postgres.id

            let settingsCard = LocalizedRootView(localizer: localizer) {
                SettingsWindowView(workspaceModel: workspace, showsPreviewTabBar: true)
                    .frame(width: 840, height: 820)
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
                fixedSize: NSSize(width: 888, height: 868),
                destination: outputDir.appendingPathComponent("settings\(suffix).png")
            )

            workspace.selectedTunnelID = redis.id

            let diagnosticsCard = LocalizedRootView(localizer: localizer) {
                SettingsWindowView(workspaceModel: workspace, showsPreviewTabBar: true)
                    .frame(width: 840, height: 924)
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
                fixedSize: NSSize(width: 888, height: 972),
                destination: outputDir.appendingPathComponent("diagnostics\(suffix).png")
            )
        }
    }

    @MainActor
    private func renderViewToPNG<V: View>(
        _ view: V,
        fixedSize: NSSize?,
        destination: URL
    ) throws {
        let hostingView = NSHostingView(rootView: view)
        hostingView.appearance = NSAppearance(named: .aqua)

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
        window.appearance = NSAppearance(named: .aqua)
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

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "UIScreenshotSnapshotTests", code: 2)
        }
        try pngData.write(to: destination, options: .atomic)
        window.orderOut(nil)
    }

    @MainActor
    func testStatusPaletteAppearanceAdaptationAndContrast() throws {
        let lightAppearance = try XCTUnwrap(NSAppearance(named: .aqua))
        let darkAppearance = try XCTUnwrap(NSAppearance(named: .darkAqua))

        func resolveSRGB(_ color: Color, in appearance: NSAppearance) throws -> (r: Double, g: Double, b: Double) {
            var resolved: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                resolved = NSColor(color).usingColorSpace(.sRGB)
            }
            let srgb = try XCTUnwrap(resolved)
            return (Double(srgb.redComponent), Double(srgb.greenComponent), Double(srgb.blueComponent))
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

        XCTAssertEqual(dotLight.r, 0.082, accuracy: 0.002)
        XCTAssertEqual(dotLight.g, 0.541, accuracy: 0.002)
        XCTAssertEqual(dotLight.b, 0.310, accuracy: 0.002)
        XCTAssertEqual(dotDark.r, 0.204, accuracy: 0.002)
        XCTAssertEqual(dotDark.g, 0.702, accuracy: 0.002)
        XCTAssertEqual(dotDark.b, 0.443, accuracy: 0.002)
        XCTAssertLessThan(dotLight.g, dotDark.g)
        XCTAssertLessThan(dotLight.g, 0.65)

        XCTAssertEqual(inkLight.r, 0.059, accuracy: 0.002)
        XCTAssertEqual(inkLight.g, 0.431, accuracy: 0.002)
        XCTAssertEqual(inkLight.b, 0.243, accuracy: 0.002)
        XCTAssertEqual(inkDark.r, 0.345, accuracy: 0.002)
        XCTAssertEqual(inkDark.g, 0.816, accuracy: 0.002)
        XCTAssertEqual(inkDark.b, 0.561, accuracy: 0.002)
        XCTAssertLessThan(inkLight.g, inkDark.g)

        let whiteContrast = contrastRatio(inkLight, (1.0, 1.0, 1.0))
        XCTAssertGreaterThanOrEqual(whiteContrast, 4.5)

        let darkSurfaceContrast = contrastRatio(inkDark, (0.118, 0.118, 0.118))
        XCTAssertGreaterThanOrEqual(darkSurfaceContrast, 4.5)
    }
}
