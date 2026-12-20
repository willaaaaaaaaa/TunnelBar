import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class PopoverVisibilityState {
    var isShown = false
}

struct MenuBarPopoverView: View {
    static let inlineCardLimit = 5

    @Environment(Localizer.self) private var localizer

    let store: TunnelStore
    let configStore: ConfigStore
    let workspaceModel: TunnelWorkspaceModel
    let popoverState: PopoverVisibilityState

    let onOpenSettings: () -> Void
    let onAddTunnel: () -> Void
    let onEditTunnel: (UUID) -> Void
    let onQuit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.6)

            if configStore.loadState != .writable || configStore.lastSaveError != nil {
                ConfigBannerView(configStore: configStore, tunnelStore: store, workspaceModel: workspaceModel, compact: true)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
            }
            if !store.isNetworkReachable {
                offlineBanner
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }
            if store.items.isEmpty { emptyState } else { tunnelListSection }

            Divider().opacity(0.6)
            footerBar
        }
        .frame(width: 428)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            TunnelArchBrandMark(size: 18)
            Text(verbatim: localizer("popover.title"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
            if !store.items.isEmpty { statusCountCapsule }
            Spacer(minLength: 4)
            PopoverIconButton(systemName: "plus", helpText: localizer("tunnels.add"), isDisabled: configStore.isReadOnly, action: onAddTunnel)
            PopoverIconButton(systemName: "gearshape", helpText: localizer("popover.settings"), isDisabled: false, action: onOpenSettings)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusCountCapsule: some View {
        let active = store.connectedCount
        let isActive = active > 0
        return HStack(spacing: 4) {
            Circle()
                .fill(isActive ? StatusPalette.connectedDot : Color.secondary.opacity(0.45))
                .frame(width: 5.5, height: 5.5)
            Text(verbatim: localizer.count("count.connected", active))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(isActive ? Color.primary.opacity(0.84) : .secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(
            Capsule(style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(isActive ? 0.58 : 0.36))
                .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))
        )
    }

    private var offlineBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(nsColor: .systemOrange))
            Text(verbatim: localizer("popover.banner.offline"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .roundedCardSurface(cornerRadius: 8, fill: Color(nsColor: .systemOrange).opacity(0.12), border: Color(nsColor: .systemOrange).opacity(0.28))
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary)
            Text(verbatim: localizer("popover.empty.title"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Button(action: onAddTunnel) {
                HStack(spacing: 5) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    Text(verbatim: localizer("popover.empty.add_action"))
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(configStore.isReadOnly)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 20)
    }

    private var tunnelListSection: some View {
        LiveTickView(isActive: popoverState.isShown) { now in
            if store.items.count <= Self.inlineCardLimit {
                tunnelCardsStack(now: now).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.vertical, showsIndicators: true) { tunnelCardsStack(now: now) }.frame(height: 360)
            }
        }
    }

    private func tunnelCardsStack(now: Date) -> some View {
        VStack(spacing: 6) {
            ForEach(store.items) { item in
                TunnelPopoverCard(
                    item: item,
                    globalConfig: configStore.config.global,
                    now: now,
                    isPopoverVisible: popoverState.isShown,
                    onConnect: { store.connect(id: item.id, resetRetryBudget: true) },
                    onDisconnect: { store.disconnect(id: item.id) },
                    onEdit: { onEditTunnel(item.id) }
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }

    private var footerBar: some View {
        HStack(spacing: 4) {
            FooterGhostButton(title: localizer("popover.connect_all"), systemName: "bolt.fill", isDisabled: !store.canConnectAll) {
                store.connectAll()
            }
            FooterGhostButton(title: localizer("popover.disconnect_all"), systemName: "xmark.circle", isDisabled: !store.canDisconnectAll) {
                store.disconnectAll()
            }
            Spacer(minLength: 8)
            FooterGhostButton(title: localizer("popover.quit"), shortcutHint: "⌘Q", isDisabled: false, action: onQuit)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

private struct TunnelPopoverCard: View {
    @Environment(Localizer.self) private var localizer

    let item: TunnelItem
    let globalConfig: GlobalConfig
    let now: Date
    let isPopoverVisible: Bool
    let onConnect: () -> Void
    let onDisconnect: () -> Void
    let onEdit: () -> Void

    @State private var isHovered = false

    private var displayName: String {
        TunnelStatusFormatter.displayName(name: item.config.name, host: item.config.host, remotePort: item.config.remotePort, localizer: localizer)
    }

    private var targetSummary: String { TunnelStatusFormatter.displayTarget(for: item.config) }

    private var toggleBinding: Binding<Bool> {
        Binding(get: { item.state.isRunningOrPending }, set: { $0 ? onConnect() : onDisconnect() })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                TunnelServiceBadge(serviceKind: TunnelServiceKind(remotePort: item.config.remotePort), state: item.state, isAnimated: isPopoverVisible)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 5) {
                        Text(verbatim: displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if item.state.isConnected, item.config.isQualityProbeEnabled(global: globalConfig), let quality = item.linkQuality {
                            LinkQualityChip(quality: quality)
                        }
                        if let telemetry = TunnelStatusFormatter.liveTelemetry(for: item.state, now: now, localizer: localizer) {
                            Text(verbatim: telemetry)
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(item.state.isPending ? Color(nsColor: .systemOrange) : .secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    HStack(spacing: 6) {
                        Text(verbatim: ":\(item.config.localPort) → \(item.config.remotePort)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(item.state.isConnected ? Color.primary.opacity(0.86) : Color.primary.opacity(0.62))
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .roundedCardSurface(
                                cornerRadius: 4.5,
                                fill: Color.primary.opacity(item.state.isConnected ? 0.072 : 0.048),
                                border: Color.primary.opacity(0.075),
                                lineWidth: 0.6
                            )
                        if !targetSummary.isEmpty {
                            Text(verbatim: targetSummary)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                Toggle(isOn: toggleBinding) { Text(verbatim: displayName) }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }

            if case let .failed(failure) = item.state {
                inlineNoticeStrip(message: localizer.describe(failure), tint: Color(nsColor: .systemRed), showRetry: true)
            } else if let warning = item.warning {
                inlineNoticeStrip(message: localizer.describe(warning), tint: Color(nsColor: .systemOrange), showRetry: false)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(isHovered ? 0.84 : 0.66))
                .overlay {
                    if case .failed = item.state {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .systemRed).opacity(isHovered ? 0.11 : 0.075))
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(cardBorderColor, lineWidth: 0.75))
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in withAnimation(.easeOut(duration: 0.14)) { isHovered = hovering } }
        .accessibilityAction(named: Text(verbatim: localizer("popover.row.copy_url"))) {
            if let url = item.config.localEndpointURL { TunnelStatusFormatter.copyToPasteboard(url.absoluteString) }
        }
        .accessibilityAction(named: Text(verbatim: localizer("popover.row.open_browser"))) {
            if item.state.isConnected, let url = item.config.localEndpointURL { NSWorkspace.shared.open(url) }
        }
        .contextMenu {
            Button(action: item.state.isRunningOrPending ? onDisconnect : onConnect) {
                Text(verbatim: localizer(item.state.isRunningOrPending ? "popover.row.disconnect" : "popover.row.connect"))
            }
            if let url = item.config.localEndpointURL {
                Divider()
                Button { TunnelStatusFormatter.copyToPasteboard(url.absoluteString) } label: { Text(verbatim: localizer("popover.row.copy_url")) }
                if item.state.isConnected {
                    Button { NSWorkspace.shared.open(url) } label: { Text(verbatim: localizer("popover.row.open_browser")) }
                }
            }
            Button { TunnelStatusFormatter.copyToPasteboard(SSHCommandBuilder.displayCommand(for: item.config, global: globalConfig)) } label: {
                Text(verbatim: localizer("popover.row.copy_ssh"))
            }
            Divider()
            Button(action: onEdit) { Text(verbatim: localizer("popover.row.edit")) }
        }
    }

    private var cardBorderColor: Color {
        if case .failed = item.state { return Color(nsColor: .systemRed).opacity(0.28) }
        if item.warning != nil { return Color(nsColor: .systemOrange).opacity(0.28) }
        return Color.primary.opacity(isHovered ? 0.14 : 0.09)
    }

    private func inlineNoticeStrip(message: String, tint: Color, showRetry: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(verbatim: message)
                .font(.system(size: 11))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                Button(action: onEdit) {
                    Text(verbatim: localizer("popover.row.edit_short"))
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                if showRetry {
                    Button(action: onConnect) {
                        Text(verbatim: localizer("popover.row.retry"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(tint))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint.opacity(0.1)))
    }
}

private struct LinkQualityChip: View {
    @Environment(Localizer.self) private var localizer
    let quality: TunnelLinkQualitySnapshot

    var body: some View {
        HStack(spacing: 3.5) {
            LinkSignalBarsView(grade: quality.grade, filledBars: quality.filledBarCount)
            if quality.grade == .icmpBlocked {
                Text(verbatim: "—").foregroundStyle(.secondary)
            } else {
                if let rtt = quality.latestRTTMilliseconds {
                    Text(verbatim: "\(Int(rtt.rounded())) ms").foregroundStyle(Color.primary.opacity(0.84))
                }
                if quality.rollingPacketLossPercent >= 1.0 {
                    if quality.latestRTTMilliseconds != nil { Text(verbatim: "·").foregroundStyle(.tertiary) }
                    Text(verbatim: localizer("quality.loss_short", Int64(quality.rollingPacketLossPercent.rounded())))
                        .foregroundStyle(Color(nsColor: .systemRed))
                }
            }
        }
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .roundedCardSurface(cornerRadius: 5, fill: Color(nsColor: .controlBackgroundColor).opacity(0.7), border: borderColor, lineWidth: 0.7)
        .help(quality.grade == .icmpBlocked ? localizer("quality.icmp_blocked.help") : "")
    }

    private var borderColor: Color {
        switch quality.grade {
        case .fair: Color(nsColor: .systemOrange).opacity(0.32)
        case .poor: Color(nsColor: .systemRed).opacity(0.36)
        case .good, .icmpBlocked: Color.primary.opacity(0.09)
        }
    }
}

private struct PopoverIconButton: View {
    let systemName: String
    let helpText: String
    let isDisabled: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isDisabled ? .tertiary : .primary)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isHovered && !isDisabled ? Color.primary.opacity(0.1) : Color.clear))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(helpText)
        .onHover { isHovered = $0 }
    }
}

private struct FooterGhostButton: View {
    let title: String
    var systemName: String? = nil
    var shortcutHint: String? = nil
    let isDisabled: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemName { Image(systemName: systemName).font(.system(size: 11, weight: .medium)) }
                Text(verbatim: title).font(.system(size: 11.5, weight: .medium))
                if let shortcutHint { Text(verbatim: shortcutHint).font(.system(size: 10.5)).foregroundStyle(.tertiary) }
            }
            .foregroundStyle(isDisabled ? Color.secondary.opacity(0.45) : (isHovered ? Color.primary : Color.secondary))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isHovered && !isDisabled ? Color.primary.opacity(0.08) : Color.clear))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
    }
}
