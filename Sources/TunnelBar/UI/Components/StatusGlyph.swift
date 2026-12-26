import AppKit
import Observation
import SwiftUI

enum StatusPalette {
    static let connectedDot = Color(nsColor: dynamicSRGB(
        light: (0.047, 0.522, 0.431, 1.0),
        dark: (0.196, 0.886, 0.722, 1.0)
    ))
    static let connectedInk = Color(nsColor: dynamicSRGB(
        light: (0.031, 0.396, 0.325, 1.0),
        dark: (0.412, 0.941, 0.808, 1.0)
    ))
    static let connectedHalo = Color(nsColor: dynamicSRGB(
        light: (0.047, 0.522, 0.431, 0.14),
        dark: (0.196, 0.886, 0.722, 0.20)
    ))

    static let signalAmber = Color(nsColor: .systemOrange)
    static let faultRed = Color(nsColor: .systemRed)

    static let cardFillElevated = Color(nsColor: dynamicControlBackground(lightAlpha: 0.78, darkAlpha: 0.62))
    static let cardFillElevatedHovered = Color(nsColor: dynamicControlBackground(lightAlpha: 0.86, darkAlpha: 0.70))

    static let cardRimTop = Color(nsColor: dynamicSRGB(
        light: (1.0, 1.0, 1.0, 0.72),
        dark: (1.0, 1.0, 1.0, 0.15)
    ))
    static let cardRimBottom = Color(nsColor: dynamicSRGB(
        light: (0.0, 0.0, 0.0, 0.08),
        dark: (1.0, 1.0, 1.0, 0.04)
    ))

    static let wellFillRecessed = Color(nsColor: dynamicSRGB(
        light: (0.906, 0.925, 0.949, 0.82),
        dark: (0.043, 0.063, 0.090, 0.68)
    ))
    static let wellInnerTop = Color(nsColor: dynamicSRGB(
        light: (0.0, 0.0, 0.0, 0.10),
        dark: (0.0, 0.0, 0.0, 0.42)
    ))
    static let wellInnerBottom = Color(nsColor: dynamicSRGB(
        light: (1.0, 1.0, 1.0, 0.38),
        dark: (1.0, 1.0, 1.0, 0.05)
    ))
    static let cardShadow = Color(nsColor: dynamicSRGB(
        light: (0.0, 0.0, 0.0, 0.05),
        dark: (0.0, 0.0, 0.0, 0.22)
    ))

    private static let cardRimTopDefault = Color(nsColor: dynamicSRGB(
        light: (1.0, 1.0, 1.0, 0.72),
        dark: (1.0, 1.0, 1.0, 0.15)
    ))
    private static let cardRimTopHovered = Color(nsColor: dynamicSRGB(
        light: (1.0, 1.0, 1.0, 0.78),
        dark: (1.0, 1.0, 1.0, 0.21)
    ))
    private static let cardRimTopDefaultHighContrast = Color(nsColor: dynamicSRGB(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (1.0, 1.0, 1.0, 0.27)
    ))
    private static let cardRimTopHoveredHighContrast = Color(nsColor: dynamicSRGB(
        light: (1.0, 1.0, 1.0, 1.0),
        dark: (1.0, 1.0, 1.0, 0.378)
    ))

    private static let cardRimBottomDefault = Color(nsColor: dynamicSRGB(
        light: (0.0, 0.0, 0.0, 0.08),
        dark: (1.0, 1.0, 1.0, 0.04)
    ))
    private static let cardRimBottomHovered = Color(nsColor: dynamicSRGB(
        light: (0.0, 0.0, 0.0, 0.11),
        dark: (1.0, 1.0, 1.0, 0.07)
    ))
    private static let cardRimBottomDefaultHighContrast = Color(nsColor: dynamicSRGB(
        light: (0.0, 0.0, 0.0, 0.144),
        dark: (1.0, 1.0, 1.0, 0.072)
    ))
    private static let cardRimBottomHoveredHighContrast = Color(nsColor: dynamicSRGB(
        light: (0.0, 0.0, 0.0, 0.198),
        dark: (1.0, 1.0, 1.0, 0.126)
    ))

    private static let wellInnerTopDefault = Color(nsColor: dynamicSRGB(
        light: (0.0, 0.0, 0.0, 0.10),
        dark: (0.0, 0.0, 0.0, 0.42)
    ))
    private static let wellInnerTopHighContrast = Color(nsColor: dynamicSRGB(
        light: (0.0, 0.0, 0.0, 0.18),
        dark: (0.0, 0.0, 0.0, 0.756)
    ))

    private static let hairlineDividerDefault = Color(nsColor: dynamicSRGB(
        light: (0.0, 0.0, 0.0, 0.08),
        dark: (1.0, 1.0, 1.0, 0.09)
    ))
    private static let hairlineDividerHighContrast = Color(nsColor: dynamicSRGB(
        light: (0.0, 0.0, 0.0, 0.144),
        dark: (1.0, 1.0, 1.0, 0.162)
    ))

    static func cardRimTopColor(isHovered: Bool, increasedContrast: Bool) -> Color {
        switch (isHovered, increasedContrast) {
        case (false, false): cardRimTopDefault
        case (true, false): cardRimTopHovered
        case (false, true): cardRimTopDefaultHighContrast
        case (true, true): cardRimTopHoveredHighContrast
        }
    }

    static func cardRimBottomColor(isHovered: Bool, increasedContrast: Bool) -> Color {
        switch (isHovered, increasedContrast) {
        case (false, false): cardRimBottomDefault
        case (true, false): cardRimBottomHovered
        case (false, true): cardRimBottomDefaultHighContrast
        case (true, true): cardRimBottomHoveredHighContrast
        }
    }

    static func wellInnerTopColor(increasedContrast: Bool) -> Color {
        increasedContrast ? wellInnerTopHighContrast : wellInnerTopDefault
    }

    static func hairlineDividerColor(increasedContrast: Bool) -> Color {
        increasedContrast ? hairlineDividerHighContrast : hairlineDividerDefault
    }

    private static func dynamicSRGB(
        light: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat),
        dark: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgba = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
        }
    }

    private static func dynamicControlBackground(lightAlpha: CGFloat, darkAlpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let alpha = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkAlpha : lightAlpha
            return NSColor.controlBackgroundColor.withAlphaComponent(alpha)
        }
    }
}

private struct ElevatedCardSurfaceModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let cornerRadius: CGFloat
    let tintOverlay: Color?
    let borderTint: Color?
    let isHovered: Bool
    let isFocused: Bool

    func body(content: Content) -> some View {
        let increased = colorSchemeContrast == .increased
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let rimGradient = LinearGradient(
            colors: [
                StatusPalette.cardRimTopColor(isHovered: isHovered, increasedContrast: increased),
                StatusPalette.cardRimBottomColor(isHovered: isHovered, increasedContrast: increased),
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        content
            .background(
                shape
                    .fill(isHovered ? StatusPalette.cardFillElevatedHovered : StatusPalette.cardFillElevated)
                    .overlay {
                        if let tintOverlay {
                            shape.fill(tintOverlay)
                        }
                    }
                    .overlay {
                        if let borderTint {
                            shape.strokeBorder(borderTint.opacity(increased ? 1.0 : 0.72), lineWidth: increased ? 1.0 : 0.75)
                        } else {
                            shape.strokeBorder(rimGradient, lineWidth: increased ? 1.0 : 0.75)
                        }
                    }
                    .shadow(color: StatusPalette.cardShadow, radius: 3, x: 0, y: 1.5)
            )
            .overlay {
                if isFocused {
                    shape.strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 1.5)
                }
            }
    }
}

private struct RecessedWellSurfaceModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let cornerRadius: CGFloat
    let isCapsule: Bool
    let tintOverlay: Color?
    let borderTint: Color?

    func body(content: Content) -> some View {
        let increased = colorSchemeContrast == .increased
        let innerTop = StatusPalette.wellInnerTopColor(increasedContrast: increased)
        let strokeGradient = LinearGradient(
            colors: [innerTop, StatusPalette.wellInnerBottom],
            startPoint: .top,
            endPoint: .bottom
        )

        if isCapsule {
            let shape = Capsule(style: .continuous)
            content.background(
                shape
                    .fill(StatusPalette.wellFillRecessed)
                    .overlay {
                        if let tintOverlay { shape.fill(tintOverlay) }
                    }
                    .overlay {
                        if let borderTint {
                            shape.strokeBorder(borderTint.opacity(increased ? 1.0 : 0.85), lineWidth: increased ? 0.9 : 0.6)
                        } else {
                            shape.strokeBorder(strokeGradient, lineWidth: increased ? 0.9 : 0.6)
                        }
                    }
            )
        } else {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            content.background(
                shape
                    .fill(StatusPalette.wellFillRecessed)
                    .overlay {
                        if let tintOverlay { shape.fill(tintOverlay) }
                    }
                    .overlay {
                        if let borderTint {
                            shape.strokeBorder(borderTint.opacity(increased ? 1.0 : 0.85), lineWidth: increased ? 0.9 : 0.6)
                        } else {
                            shape.strokeBorder(strokeGradient, lineWidth: increased ? 0.9 : 0.6)
                        }
                    }
            )
        }
    }
}

private struct NumericRollModifier<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value
    let isActive: Bool

    func body(content: Content) -> some View {
        if reduceMotion || !isActive {
            content
        } else {
            content
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.18), value: value)
        }
    }
}

extension View {
    func elevatedCardSurface(
        cornerRadius: CGFloat = 11,
        tintOverlay: Color? = nil,
        borderTint: Color? = nil,
        isHovered: Bool = false,
        isFocused: Bool = false
    ) -> some View {
        modifier(ElevatedCardSurfaceModifier(
            cornerRadius: cornerRadius,
            tintOverlay: tintOverlay,
            borderTint: borderTint,
            isHovered: isHovered,
            isFocused: isFocused
        ))
    }

    func recessedWellSurface(
        cornerRadius: CGFloat = 5.5,
        isCapsule: Bool = false,
        tintOverlay: Color? = nil,
        borderTint: Color? = nil
    ) -> some View {
        modifier(RecessedWellSurfaceModifier(
            cornerRadius: cornerRadius,
            isCapsule: isCapsule,
            tintOverlay: tintOverlay,
            borderTint: borderTint
        ))
    }

    func numericRoll<Value: Equatable>(value: Value, isActive: Bool = true) -> some View {
        modifier(NumericRollModifier(value: value, isActive: isActive))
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
    private(set) var copiedText: String?
    var isCopied: Bool { copiedText != nil }
    @ObservationIgnored private var resetTask: Task<Void, Never>?

    func copy(_ text: String, resetAfter: Duration = .milliseconds(1_200)) {
        TunnelStatusFormatter.copyToPasteboard(text)
        copiedText = text
        resetTask?.cancel()
        resetTask = Task { [weak self] in
            try? await Task.sleep(for: resetAfter)
            guard !Task.isCancelled else { return }
            self?.copiedText = nil
        }
    }

    func reset() {
        resetTask?.cancel()
        resetTask = nil
        copiedText = nil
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

    init(config: TunnelConfig) {
        if config.isDynamicOnly {
            self = .web
        } else {
            self.init(remotePort: config.remotePort)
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

    private var palette: (icon: Color, tintOverlay: Color?, borderTint: Color?) {
        switch state {
        case .connected:
            (Color.primary.opacity(0.80), StatusPalette.connectedDot.opacity(0.06), nil)
        case .connecting, .reconnecting, .disconnecting:
            (StatusPalette.signalAmber, StatusPalette.signalAmber.opacity(0.11), StatusPalette.signalAmber.opacity(0.28))
        case .failed:
            (StatusPalette.faultRed, StatusPalette.faultRed.opacity(0.11), StatusPalette.faultRed.opacity(0.30))
        case .disconnected:
            (Color.secondary.opacity(0.78), nil, nil)
        }
    }

    var body: some View {
        let colors = palette
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: serviceKind.symbolName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(colors.icon)
                .frame(width: 30, height: 30)
                .recessedWellSurface(cornerRadius: 8, tintOverlay: colors.tintOverlay, borderTint: colors.borderTint)

            StatusGlyph(state: state, isAnimated: isAnimated, size: 12)
                .padding(1)
                .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                .offset(x: 3.5, y: 3.5)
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
                        Gradient(colors: [Color(red: 0.196, green: 0.886, blue: 0.722), Color(red: 0.047, green: 0.522, blue: 0.431)]),
                        startPoint: CGPoint(x: cx, y: h * 0.38),
                        endPoint: CGPoint(x: cx, y: baseY)
                    )
                )

                var baseLine = Path()
                baseLine.move(to: CGPoint(x: w * 0.19, y: baseY))
                baseLine.addLine(to: CGPoint(x: w * 0.81, y: baseY))
                context.stroke(
                    baseLine,
                    with: .color(Color(red: 0.412, green: 0.941, blue: 0.808).opacity(0.8)),
                    style: StrokeStyle(lineWidth: max(1.0, w * 0.06), lineCap: .round)
                )

                let dotR = max(1.1, w * 0.065)
                context.fill(
                    Path(ellipseIn: CGRect(x: cx - dotR, y: h * 0.83 - dotR, width: dotR * 2, height: dotR * 2)),
                    with: .color(Color(red: 0.196, green: 0.886, blue: 0.722))
                )
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct StatusGlyph: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let state: TunnelRuntimeState
    var isAnimated = true
    var size: CGFloat = 14

    @State private var isSpinning = false

    var body: some View {
        ZStack {
            switch state {
            case .connected:
                Circle().fill(StatusPalette.connectedHalo).frame(width: size, height: size)
                Circle().fill(StatusPalette.connectedDot).frame(width: size * 0.52, height: size * 0.52)
            case .connecting, .reconnecting, .disconnecting:
                Circle()
                    .trim(from: 0.08, to: 0.78)
                    .stroke(StatusPalette.signalAmber, style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
                    .frame(width: size * 0.78, height: size * 0.78)
                    .rotationEffect(.degrees(isSpinning ? 360 : 0))
                    .animation(isSpinning ? .linear(duration: 1.05).repeatForever(autoreverses: false) : .none, value: isSpinning)
                Circle().fill(StatusPalette.signalAmber).frame(width: size * 0.28, height: size * 0.28)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: size * 0.80, weight: .semibold))
                    .foregroundStyle(StatusPalette.faultRed)
            case .disconnected:
                Circle().strokeBorder(Color.secondary.opacity(0.55), lineWidth: 1.5).frame(width: size * 0.56, height: size * 0.56)
            }
        }
        .frame(width: size, height: size)
        .onAppear { syncSpinState() }
        .onChange(of: isAnimated) { _, _ in syncSpinState() }
        .onChange(of: state.isPending) { _, _ in syncSpinState() }
        .onChange(of: reduceMotion) { _, _ in syncSpinState() }
        .accessibilityHidden(true)
    }

    private func syncSpinState() {
        isSpinning = isAnimated && state.isPending && !reduceMotion
    }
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

    static func primaryPortPillText(for config: TunnelConfig) -> (primary: String, extraCount: Int) {
        let extra = max(0, config.rules.count - 1)
        guard let first = config.rules.first else {
            return (":— → —", 0)
        }
        switch first.kind {
        case let .local(localPort, _, remotePort):
            let lText = localPort > 0 ? String(localPort) : "—"
            let rText = remotePort > 0 ? String(remotePort) : "—"
            return (":\(lText) → \(rText)", extra)
        case let .dynamic(localPort):
            let lText = localPort > 0 ? String(localPort) : "—"
            return ("SOCKS5 :\(lText)", extra)
        case let .remote(_, remotePort, _, localTargetPort):
            return (":\(localTargetPort) ← \(remotePort)", extra)
        }
    }

    static func primaryCopyableEndpoint(for config: TunnelConfig) -> String? {
        guard let first = config.rules.first,
              let localPort = first.localBoundPort,
              (1...65_535).contains(localPort)
        else { return nil }
        return first.isDynamic ? "socks5h://127.0.0.1:\(localPort)" : "127.0.0.1:\(localPort)"
    }

    static func primaryLocalBrowserURL(for config: TunnelConfig) -> URL? {
        guard let firstLocal = config.rules.first(where: \.isLocal) else { return nil }
        return firstLocal.localEndpointURL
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
