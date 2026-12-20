import AppKit
import Observation
import SwiftUI

extension View {
    func roundedCardSurface(
        cornerRadius: CGFloat = 10,
        fill: Color = Color(nsColor: .controlBackgroundColor).opacity(0.68),
        border: Color = Color.primary.opacity(0.09),
        lineWidth: CGFloat = 0.75
    ) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(fill)
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(border, lineWidth: lineWidth)
                )
        )
    }
}

struct LiveTickView<Content: View>: View {
    let isActive: Bool
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        if isActive {
            TimelineView(.periodic(from: .now, by: 1.0)) { context in content(context.date) }
        } else {
            content(.now)
        }
    }
}

@MainActor
@Observable
final class CopyFeedback {
    private(set) var isCopied = false
    @ObservationIgnored private var resetTask: Task<Void, Never>?

    func copy(_ text: String) {
        TunnelStatusFormatter.copyToPasteboard(text)
        isCopied = true
        resetTask?.cancel()
        resetTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1_500))
            guard !Task.isCancelled else { return }
            self?.isCopied = false
        }
    }

    func reset() {
        resetTask?.cancel()
        resetTask = nil
        isCopied = false
    }
}

enum StatusPalette {
    static let connectedDot = Color(nsColor: dynamicColor(
        light: (0.082, 0.541, 0.310),
        dark: (0.204, 0.702, 0.443)
    ))
    static let connectedHalo = connectedDot.opacity(0.18)
    static let connectedInk = Color(nsColor: dynamicColor(
        light: (0.059, 0.431, 0.243),
        dark: (0.345, 0.816, 0.561)
    ))

    private static func dynamicColor(
        light: (r: CGFloat, g: CGFloat, b: CGFloat),
        dark: (r: CGFloat, g: CGFloat, b: CGFloat)
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1.0)
        }
    }
}

enum TunnelServiceKind: Equatable, Sendable {
    case database, cache, web, devServer, remoteShell, generic

    init(remotePort: Int) {
        switch remotePort {
        case 5432, 3306, 1433, 1521, 27017, 5984, 9042, 8123: self = .database
        case 6379, 6380, 11211: self = .cache
        case 80, 443, 8000, 8080, 8443, 8888: self = .web
        case 3000, 3001, 4200, 5000, 5173, 9000, 9090: self = .devServer
        case 22, 2222: self = .remoteShell
        default: self = .generic
        }
    }

    var symbolName: String {
        switch self {
        case .database: "cylinder.split.1x2"
        case .cache: "memorychip"
        case .web: "globe"
        case .devServer: "macwindow"
        case .remoteShell: "terminal"
        case .generic: "point.3.connected.trianglepath.dotted"
        }
    }
}

struct TunnelServiceBadge: View {
    let serviceKind: TunnelServiceKind
    let state: TunnelRuntimeState
    var isAnimated = true

    private var palette: (icon: Color, fill: Color, border: Color) {
        switch state {
        case .connected:
            (Color.primary.opacity(0.76), Color.primary.opacity(0.058), Color.primary.opacity(0.10))
        case .connecting, .reconnecting, .disconnecting:
            (Color(nsColor: .systemOrange), Color(nsColor: .systemOrange).opacity(0.12), Color(nsColor: .systemOrange).opacity(0.24))
        case .failed:
            (Color(nsColor: .systemRed), Color(nsColor: .systemRed).opacity(0.12), Color(nsColor: .systemRed).opacity(0.26))
        case .disconnected:
            (Color.secondary.opacity(0.78), Color.primary.opacity(0.042), Color.primary.opacity(0.075))
        }
    }

    var body: some View {
        let colors = palette
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: serviceKind.symbolName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(colors.icon)
                .frame(width: 30, height: 30)
                .roundedCardSurface(cornerRadius: 8, fill: colors.fill, border: colors.border)

            StatusGlyph(state: state, isAnimated: isAnimated, size: 11)
                .padding(1.5)
                .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                .offset(x: 3, y: 3)
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }
}

struct TunnelArchBrandMark: View {
    var size: CGFloat = 18

    var body: some View {
        let cornerRadius = size * 0.23
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(red: 0.08, green: 0.14, blue: 0.25), Color(red: 0.04, green: 0.08, blue: 0.16)],
                    startPoint: .top,
                    endPoint: .bottom
                ))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: max(0.75, size * 0.03))
                )

            Canvas { context, canvasSize in
                let (w, h) = (canvasSize.width, canvasSize.height)
                let (cx, baseY) = (w * 0.5, h * 0.74)

                func archPath(radius: CGFloat, springY: CGFloat) -> Path {
                    var p = Path()
                    p.move(to: CGPoint(x: cx - radius, y: baseY))
                    p.addLine(to: CGPoint(x: cx - radius, y: springY))
                    p.addArc(center: CGPoint(x: cx, y: springY), radius: radius, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                    p.addLine(to: CGPoint(x: cx + radius, y: baseY))
                    p.closeSubpath()
                    return p
                }

                context.stroke(
                    archPath(radius: w * 0.31, springY: h * 0.50),
                    with: .linearGradient(
                        Gradient(colors: [Color(red: 0.78, green: 0.87, blue: 0.98), Color(red: 0.36, green: 0.54, blue: 0.74)]),
                        startPoint: CGPoint(x: cx, y: h * 0.18),
                        endPoint: CGPoint(x: cx, y: baseY)
                    ),
                    lineWidth: max(1.3, w * 0.105)
                )
                context.fill(
                    archPath(radius: w * 0.145, springY: h * 0.54),
                    with: .linearGradient(
                        Gradient(colors: [Color(red: 0.18, green: 0.90, blue: 0.78), Color(red: 0.10, green: 0.68, blue: 0.96)]),
                        startPoint: CGPoint(x: cx, y: h * 0.38),
                        endPoint: CGPoint(x: cx, y: baseY)
                    )
                )

                var baseLine = Path()
                baseLine.move(to: CGPoint(x: w * 0.19, y: baseY))
                baseLine.addLine(to: CGPoint(x: w * 0.81, y: baseY))
                context.stroke(
                    baseLine,
                    with: .color(Color(red: 0.48, green: 0.86, blue: 0.92).opacity(0.8)),
                    style: StrokeStyle(lineWidth: max(1.0, w * 0.06), lineCap: .round)
                )

                let dotR = max(1.1, w * 0.065)
                context.fill(
                    Path(ellipseIn: CGRect(x: cx - dotR, y: h * 0.83 - dotR, width: dotR * 2, height: dotR * 2)),
                    with: .color(Color(red: 0.24, green: 0.94, blue: 0.82))
                )
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct StatusGlyph: View {
    let state: TunnelRuntimeState
    var isAnimated = true
    var size: CGFloat = 14

    @State private var isSpinning = false

    var body: some View {
        ZStack {
            switch state {
            case .connected:
                Circle().fill(StatusPalette.connectedHalo).frame(width: size, height: size)
                Circle().fill(StatusPalette.connectedDot).frame(width: size * 0.56, height: size * 0.56)
            case .connecting, .reconnecting, .disconnecting:
                Circle()
                    .trim(from: 0.08, to: 0.78)
                    .stroke(Color(nsColor: .systemOrange), style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
                    .frame(width: size * 0.78, height: size * 0.78)
                    .rotationEffect(.degrees(isSpinning ? 360 : 0))
                    .animation(isSpinning ? .linear(duration: 1.05).repeatForever(autoreverses: false) : .default, value: isSpinning)
                Circle().fill(Color(nsColor: .systemOrange)).frame(width: size * 0.28, height: size * 0.28)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: size * 0.82, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .systemRed))
            case .disconnected:
                Circle().strokeBorder(Color.secondary.opacity(0.55), lineWidth: 1.5).frame(width: size * 0.58, height: size * 0.58)
            }
        }
        .frame(width: size, height: size)
        .onAppear { syncSpinState() }
        .onChange(of: isAnimated) { _, _ in syncSpinState() }
        .onChange(of: state.isPending) { _, _ in syncSpinState() }
        .accessibilityHidden(true)
    }

    private func syncSpinState() { isSpinning = isAnimated && state.isPending }
}

enum TunnelStatusFormatter {
    @MainActor
    static func formatDuration(since startDate: Date, now: Date, localizer: Localizer) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(startDate)))
        let days = elapsed / 86_400
        let hours = (elapsed % 86_400) / 3_600
        let minutes = (elapsed % 3_600) / 60
        let seconds = elapsed % 60
        if days > 0 { return localizer("status.duration.days_hours", Int64(days), Int64(hours)) }
        if hours > 0 { return localizer("status.duration.hours_minutes", Int64(hours), Int64(minutes)) }
        if minutes > 0 { return localizer("status.duration.minutes", Int64(minutes)) }
        return localizer("status.duration.seconds", Int64(seconds))
    }

    @MainActor
    static func liveTelemetry(for state: TunnelRuntimeState, now: Date, localizer: Localizer) -> String? {
        switch state {
        case .disconnected, .failed: nil
        case .connecting: localizer("status.connecting")
        case .disconnecting: localizer("status.disconnecting")
        case let .connected(_, connectedAt):
            localizer("status.uptime", formatDuration(since: connectedAt, now: now, localizer: localizer))
        case let .reconnecting(attempt, maxAttempts, nextRetryAt, waitingForNetwork, _):
            if waitingForNetwork {
                localizer("status.waiting_for_network")
            } else if let nextRetryAt {
                localizer(
                    "status.reconnecting_countdown",
                    Int64(max(0, Int(ceil(nextRetryAt.timeIntervalSince(now))))),
                    Int64(attempt),
                    Int64(maxAttempts)
                )
            } else {
                localizer("status.reconnecting_attempt", Int64(attempt), Int64(maxAttempts))
            }
        }
    }

    @MainActor
    static func statusTitle(for state: TunnelRuntimeState, localizer: Localizer) -> String {
        switch state {
        case .disconnected: localizer("status.disconnected")
        case .connecting: localizer("status.connecting")
        case .connected: localizer("status.connected")
        case .disconnecting: localizer("status.disconnecting")
        case let .reconnecting(attempt, maxAttempts, _, waitingForNetwork, _):
            waitingForNetwork ? localizer("status.waiting_for_network") : localizer("status.reconnecting_attempt", Int64(attempt), Int64(maxAttempts))
        case .failed: localizer("status.failed")
        }
    }

    @MainActor
    static func displayName(name: String, host: String, remotePort: Int, localizer: Localizer) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { return trimmedName }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHost.isEmpty { return remotePort > 0 ? "\(trimmedHost):\(remotePort)" : trimmedHost }
        return localizer("tunnel.untitled")
    }

    static func displayTarget(for config: TunnelConfig) -> String {
        let host = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = config.user.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = user.isEmpty ? host : "\(user)@\(host)"
        return (config.sshPort != nil && !host.isEmpty) ? "\(base):\(config.sshPort!)" : base
    }

    static func abbreviateHomePath(_ path: String, homePath: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        let normalizedHome = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
        if path == normalizedHome { return "~" }
        if path.hasPrefix(normalizedHome + "/") { return "~/" + String(path.dropFirst(normalizedHome.count + 1)) }
        return path
    }

    static func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
