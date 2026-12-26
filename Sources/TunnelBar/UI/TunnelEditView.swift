import AppKit
import SwiftUI

struct TunnelEditView: View {
    @Environment(Localizer.self) private var localizer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let workspaceModel: TunnelWorkspaceModel
    let tunnelID: UUID
    var onOpenImportSheet: ((SSHImportSheetTab) -> Void)? = nil

    private enum ConnectionField: Hashable {
        case host, user, sshKeyPath, password, ruleRemoteBindAddress(UUID)
    }

    @FocusState private var focusedConnectionField: ConnectionField?
    @State private var isPasswordRevealed = false
    @State private var isHoveringLocalNode = false
    @State private var isLocalNodePressed = false
    @State private var isDiagnosticsExpanded = false
    @State private var quickPasteError: String?
    @State private var sshConfigAliases: [String] = []
    @State private var hasScannedSSHAliases = false
    @State private var localCopyFeedback = CopyFeedback()
    @State private var commandCopyFeedback = CopyFeedback()

    private var store: TunnelStore { workspaceModel.store }
    private var configStore: ConfigStore { workspaceModel.configStore }

    var body: some View {
        if let draft = workspaceModel.draft(for: tunnelID) {
            let item = store.item(for: tunnelID)
            let validationError = workspaceModel.validationError(for: draft)
            let isDirty = workspaceModel.isDirty(id: tunnelID)
            let isActive = item?.state.isRunningOrPending ?? false

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    unifiedConduitDeck(item: item, draft: draft, validationError: validationError)

                    if draft.isStagedNew && !configStore.isReadOnly {
                        stagedNewQuickImportBar()
                    }
                    if !draft.isStagedNew, isDirty, isActive {
                        pendingChangesBanner(validationError: validationError)
                    }
                    if let validationError, shouldShowValidationError(validationError, for: draft) {
                        validationErrorStrip(reason: validationError)
                    }

                    sshServerSection(draft: draft)
                    portForwardingSection(draft: draft)
                    diagnosticsSection(draft: draft, item: item)
                }
                .padding(18)
            }
            .onAppear {
                isDiagnosticsExpanded = !draft.isStagedNew && (item?.isLogDrawerExpanded == true || item?.state.isFailed == true)
                if !hasScannedSSHAliases {
                    hasScannedSSHAliases = true
                    sshConfigAliases = workspaceModel.loadSSHConfigAliases()
                }
            }
            .onChange(of: item?.state.isFailed ?? false) { _, isFailed in
                if isFailed { isDiagnosticsExpanded = true }
            }
            .onChange(of: item?.isLogDrawerExpanded ?? false) { _, expanded in
                if expanded, !isDiagnosticsExpanded { isDiagnosticsExpanded = true }
            }
            .onChange(of: focusedConnectionField) { oldValue, newValue in
                if oldValue != nil, oldValue != newValue, !draft.isStagedNew {
                    workspaceModel.commitIdleDraftIfValid(for: tunnelID)
                }
            }
            .onDisappear {
                isPasswordRevealed = false
                quickPasteError = nil
                localCopyFeedback.reset()
                commandCopyFeedback.reset()
            }
        }
    }

    private func shouldShowValidationError(_ reason: InvalidConfigReason, for draft: TunnelDraft) -> Bool {
        guard draft.isStagedNew, !draft.hasAttemptedSave else { return true }
        switch reason {
        case .emptyHost, .emptyPorts, .emptyRules, .emptyPassword: return false
        default: return true
        }
    }

    // MARK: - Unified Conduit & Telemetry Deck

    private func unifiedConduitDeck(
        item: TunnelItem?,
        draft: TunnelDraft,
        validationError: InvalidConfigReason?
    ) -> some View {
        let increased = colorSchemeContrast == .increased
        let hairline = StatusPalette.hairlineDividerColor(increasedContrast: increased)
        let showsTelemetryBand = item?.state.isConnected == true
            && item?.config.isQualityProbeEnabled(global: configStore.config.global) == true

        let alertTint: Color? = item.flatMap { deckAlertTint(for: $0.state) }
        let deckTintOverlay: Color? = if item == nil {
            Color.accentColor.opacity(0.06)
        } else {
            alertTint?.opacity(0.065)
        }
        let deckBorderTint: Color? = if item == nil {
            Color.accentColor.opacity(0.28)
        } else {
            alertTint?.opacity(0.28)
        }

        return VStack(alignment: .leading, spacing: 0) {
            // Row 1: Status & Primary Action
            Group {
                if let item {
                    existingDeckHeaderRow(item: item, draft: draft, validationError: validationError)
                } else {
                    stagedNewDeckHeaderRow(draft: draft)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 11)

            Rectangle().fill(hairline).frame(height: 0.5)

            // Row 2: Live Conduit Trace (zero eyebrow kickers)
            VStack(alignment: .leading, spacing: 8) {
                conduitTraceRow(draft: draft, item: item)

                if let warning = item?.warning {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(StatusPalette.signalAmber)
                        Text(verbatim: localizer.describe(warning))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.primary.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .recessedWellSurface(
                        cornerRadius: 7,
                        tintOverlay: StatusPalette.signalAmber.opacity(0.11),
                        borderTint: StatusPalette.signalAmber.opacity(0.30)
                    )
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            // Row 3: Seamless Bottom Telemetry Band (zero nested bordered cards)
            if showsTelemetryBand, let item {
                telemetryRecessedBand(quality: item.linkQuality, increasedContrast: increased)
            }
        }
        .elevatedCardSurface(
            cornerRadius: 11,
            tintOverlay: deckTintOverlay,
            borderTint: deckBorderTint
        )
    }

    private func existingDeckHeaderRow(
        item: TunnelItem,
        draft: TunnelDraft,
        validationError: InvalidConfigReason?
    ) -> some View {
        let titleText = TunnelStatusFormatter.displayName(
            name: draft.name,
            host: draft.host,
            remotePort: Int(draft.remotePortText) ?? item.config.remotePort,
            localizer: localizer
        )

        return HStack(alignment: .center, spacing: 11) {
            StatusGlyph(state: item.state, isAnimated: workspaceModel.isSettingsWindowVisible, size: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: titleText)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                heroSubtitle(for: item)
            }
            Spacer(minLength: 8)
            heroActionControls(item: item, validationError: validationError)
        }
    }

    private func stagedNewDeckHeaderRow(draft: TunnelDraft) -> some View {
        let titleText: String = if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draft.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            localizer("tunnels.new_default_name")
        } else {
            TunnelStatusFormatter.displayName(
                name: draft.name,
                host: draft.host,
                remotePort: draft.primaryRemotePort,
                localizer: localizer
            )
        }

        return HStack(spacing: 10) {
            Circle().strokeBorder(Color.accentColor, lineWidth: 1.75).frame(width: 11, height: 11)
            Text(verbatim: titleText).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            Text(verbatim: localizer("tunnels.unsaved_badge"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule(style: .continuous).fill(Color.accentColor.opacity(0.14)))
            Spacer(minLength: 8)
            Button { workspaceModel.discardStagedNewTunnel() } label: { Text(verbatim: localizer("banner.cancel")) }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            Button { _ = workspaceModel.saveStagedNewTunnel() } label: { Text(verbatim: localizer("tunnels.pending_changes.save")) }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(configStore.isReadOnly)
        }
    }

    @ViewBuilder
    private func heroSubtitle(for item: TunnelItem) -> some View {
        switch item.state {
        case let .connected(pid, connectedAt):
            LiveTickView(isActive: workspaceModel.isSettingsWindowVisible) { now in
                let uptime = TunnelStatusFormatter.formatDuration(since: connectedAt, now: now, localizer: localizer)
                let summary = "\(localizer("status.connected")) · \(localizer("status.pid", Int64(pid))) · \(localizer("status.uptime", uptime))"
                Text(verbatim: summary)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .numericRoll(value: uptime, isActive: workspaceModel.isSettingsWindowVisible)
                    .lineLimit(1)
            }
        case .reconnecting:
            LiveTickView(isActive: workspaceModel.isSettingsWindowVisible) { now in
                let text = TunnelStatusFormatter.liveTelemetry(for: item.state, now: now, localizer: localizer)
                    ?? localizer("status.reconnecting")
                Text(verbatim: text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(StatusPalette.signalAmber)
                    .numericRoll(value: text, isActive: workspaceModel.isSettingsWindowVisible)
                    .lineLimit(1)
            }
        case let .failed(failure):
            Text(verbatim: localizer.describe(failure))
                .font(.system(size: 11.5))
                .foregroundStyle(StatusPalette.faultRed)
                .fixedSize(horizontal: false, vertical: true)
        case .connecting, .disconnecting, .disconnected:
            Text(verbatim: TunnelStatusFormatter.statusTitle(for: item.state, localizer: localizer))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func heroActionControls(item: TunnelItem, validationError: InvalidConfigReason?) -> some View {
        HStack(spacing: 6) {
            if !configStore.isReadOnly,
               case let .failed(.localPortInUse(busyPort, _, _)) = item.state,
               let freePort = workspaceModel.suggestedFreePort(for: busyPort)
            {
                Button {
                    _ = workspaceModel.resolvePortConflict(for: item.id, busyPort: busyPort, newLocalPort: freePort)
                } label: {
                    Text(verbatim: localizer("popover.row.use_port", Int64(freePort)))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(StatusPalette.connectedInk)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }

            switch item.state {
            case .connected, .connecting, .reconnecting:
                Button { store.disconnect(id: item.id) } label: { Text(verbatim: localizer("popover.row.disconnect")) }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
            case .disconnecting:
                Button {} label: { Text(verbatim: localizer("status.disconnecting")) }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(true)
            case .failed, .disconnected:
                let labelKey = item.state.isFailed ? "popover.row.retry" : "popover.row.connect"
                Button {
                    if workspaceModel.isDirty(id: item.id), validationError == nil {
                        _ = workspaceModel.applyConnectionChanges(for: item.id)
                    }
                    store.connect(id: item.id, resetRetryBudget: true)
                } label: {
                    Text(verbatim: localizer(labelKey))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(validationError != nil)
            }
        }
    }

    private func conduitTraceRow(draft: TunnelDraft, item: TunnelItem?) -> some View {
        let parsed = draft.parsedConfig()
        let firstRule = draft.rules.first
        let isDynamicPrimary = firstRule?.kind == .dynamic
        let primaryLocalText = firstRule?.localPortText ?? ""
        let extraSuffix = draft.rules.count > 1 ? " +\(draft.rules.count - 1)" : ""

        let localDisplay: String = if isDynamicPrimary {
            "SOCKS5 :\(primaryLocalText.isEmpty ? "—" : primaryLocalText)\(extraSuffix)"
        } else {
            "127.0.0.1:\(primaryLocalText.isEmpty ? "—" : primaryLocalText)\(extraSuffix)"
        }
        let copyValue = TunnelStatusFormatter.primaryCopyableEndpoint(for: parsed)

        let sshHost = TunnelStatusFormatter.displayTarget(for: parsed)
        let sshDisplay = sshHost.isEmpty ? "—" : sshHost

        let remoteDisplay: String = {
            if isDynamicPrimary {
                return localizer("tunnels.conduit.any_target")
            }
            let remotePortDisplay = (firstRule?.remotePortText.isEmpty == false) ? firstRule!.remotePortText : "—"
            return "\(parsed.bracketedRemoteBindAddress):\(remotePortDisplay)"
        }()

        let isLocalPortConflict: Bool = {
            if case .failed(.localPortInUse) = item?.state { return true }
            return false
        }()
        let isRemoteRefused: Bool = {
            if case .remoteTargetRefused = item?.warning { return true }
            return false
        }()

        let leftMode = leftConduitMode(for: item)
        let rightMode = rightConduitMode(for: item)
        let isConnected = item?.state.isConnected == true

        return HStack(spacing: 3) {
            localConduitChip(
                endpoint: localDisplay,
                copyValue: copyValue,
                isConnected: isConnected,
                isFaulted: isLocalPortConflict
            )
            .layoutPriority(2)

            ConduitBridgeView(mode: leftMode, isAnimated: workspaceModel.isSettingsWindowVisible)
                .layoutPriority(0)

            conduitEndpointChip(
                symbolName: "network",
                symbolTint: isConnected ? Color.primary.opacity(0.76) : .secondary,
                text: sshDisplay,
                tintOverlay: nil,
                borderTint: nil,
                accessibilityLabel: localizer("tunnels.conduit.ssh_accessibility", sshDisplay)
            )
            .layoutPriority(1)

            ConduitBridgeView(mode: rightMode, isAnimated: workspaceModel.isSettingsWindowVisible)
                .layoutPriority(0)

            conduitEndpointChip(
                symbolName: isDynamicPrimary ? "globe" : TunnelServiceKind(config: parsed).symbolName,
                symbolTint: isRemoteRefused
                    ? StatusPalette.signalAmber
                    : (isConnected ? StatusPalette.connectedDot : .secondary),
                text: remoteDisplay,
                tintOverlay: isRemoteRefused ? StatusPalette.signalAmber.opacity(0.11) : nil,
                borderTint: isRemoteRefused ? StatusPalette.signalAmber.opacity(0.45) : nil,
                accessibilityLabel: isDynamicPrimary
                    ? localizer("tunnels.conduit.dynamic_accessibility")
                    : localizer("tunnels.conduit.remote_accessibility", remoteDisplay)
            )
            .layoutPriority(2)
        }
    }

    @ViewBuilder
    private func localConduitChip(
        endpoint: String,
        copyValue: String?,
        isConnected: Bool,
        isFaulted: Bool
    ) -> some View {
        let isCopied = localCopyFeedback.isCopied
        let tintOverlay: Color? = if isFaulted {
            StatusPalette.faultRed.opacity(0.11)
        } else if isCopied {
            StatusPalette.connectedDot.opacity(0.11)
        } else if isConnected {
            StatusPalette.connectedDot.opacity(0.05)
        } else {
            nil
        }
        let borderTint: Color? = if isFaulted {
            StatusPalette.faultRed.opacity(0.50)
        } else if isCopied {
            StatusPalette.connectedDot.opacity(0.42)
        } else {
            nil
        }
        let symbolTint: Color = if isFaulted {
            StatusPalette.faultRed
        } else if isCopied || isConnected {
            StatusPalette.connectedDot
        } else {
            .secondary
        }

        let chipContent = HStack(spacing: 5) {
            Image(systemName: isCopied ? "checkmark" : "laptopcomputer")
                .font(.system(size: isCopied ? 10 : 11, weight: isCopied ? .bold : .medium))
                .foregroundStyle(isCopied ? StatusPalette.connectedInk : symbolTint)

            Text(verbatim: isCopied ? (localCopyFeedback.copiedText ?? endpoint) : endpoint)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(isCopied ? StatusPalette.connectedInk : .primary)
                .lineLimit(1)
                .truncationMode(.middle)

            if !isCopied && copyValue != nil {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(isHoveringLocalNode ? Color.primary : Color.secondary.opacity(0.55))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6.5)
        .fixedSize(horizontal: true, vertical: false)
        .recessedWellSurface(cornerRadius: 7, tintOverlay: tintOverlay, borderTint: borderTint)
        .scaleEffect(isLocalNodePressed && !reduceMotion ? 0.97 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

        if let copyValue {
            Button {
                triggerLocalConduitCopy(copyValue)
            } label: {
                chipContent
            }
            .buttonStyle(.plain)
            .help(isCopied ? localizer("popover.row.copied") : localizer("tunnels.topology.copy_local"))
            .accessibilityLabel(Text(verbatim: localizer("tunnels.conduit.local_accessibility", endpoint)))
            .onHover { hovering in
                if reduceMotion {
                    isHoveringLocalNode = hovering
                } else {
                    withAnimation(.easeOut(duration: 0.12)) { isHoveringLocalNode = hovering }
                }
            }
        } else {
            chipContent
                .accessibilityLabel(Text(verbatim: localizer("tunnels.conduit.local_accessibility", endpoint)))
        }
    }

    private func triggerLocalConduitCopy(_ copyValue: String) {
        localCopyFeedback.copy(copyValue, resetAfter: .milliseconds(1_200))
        guard !reduceMotion else { return }
        withAnimation(.snappy(duration: 0.08, extraBounce: 0)) {
            isLocalNodePressed = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(70))
            withAnimation(.snappy(duration: 0.14, extraBounce: 0)) {
                isLocalNodePressed = false
            }
        }
    }

    private func conduitEndpointChip(
        symbolName: String,
        symbolTint: Color,
        text: String,
        tintOverlay: Color?,
        borderTint: Color?,
        accessibilityLabel: String
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbolName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(symbolTint)
            Text(verbatim: text)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6.5)
        .recessedWellSurface(cornerRadius: 7, tintOverlay: tintOverlay, borderTint: borderTint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
    }

    private func leftConduitMode(for item: TunnelItem?) -> ConduitBridgeView.Mode {
        guard let item else { return .idle }
        switch item.state {
        case .connected:
            if case .portShadowed = item.warning { return .faultAmber }
            return .connected
        case .connecting, .reconnecting:
            return .handshaking
        case let .failed(failure):
            switch failure {
            case .localPortInUse: return .faultRed
            case .sshConfigForwardConflict: return .faultAmber
            default: return .idle
            }
        case .disconnected, .disconnecting:
            return .idle
        }
    }

    private func rightConduitMode(for item: TunnelItem?) -> ConduitBridgeView.Mode {
        guard let item else { return .idle }
        switch item.state {
        case .connected:
            if case .remoteTargetRefused = item.warning { return .faultAmber }
            return .connected
        case .connecting, .reconnecting:
            return .handshaking
        case .failed, .disconnected, .disconnecting:
            return .idle
        }
    }

    private func telemetryRecessedBand(
        quality: TunnelLinkQualitySnapshot?,
        increasedContrast: Bool
    ) -> some View {
        let rttRounded = quality?.latestRTTMilliseconds.map { Int($0.rounded()) }
        let rttText = rttRounded.map { "\($0) ms" } ?? "—"
        let jitterText = quality?.jitterMilliseconds.map {
            String(format: "±%.1f ms", locale: Locale(identifier: "en_US_POSIX"), $0)
        } ?? "—"
        let hasLoss = quality != nil && quality?.grade != .icmpBlocked
        let lossRounded = hasLoss ? Int((quality?.rollingPacketLossPercent ?? 0).rounded()) : nil
        let lossValueText = lossRounded.map { "\($0)%" } ?? "—"
        let lossIsElevated = hasLoss && (quality?.rollingPacketLossPercent ?? 0) >= 1.0

        let bottomBandShape = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: 11,
            bottomTrailingRadius: 11,
            topTrailingRadius: 0,
            style: .continuous
        )

        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: localizer("quality.metric.quality"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    if let quality {
                        HStack(spacing: 5) {
                            LinkSignalBarsView(grade: quality.grade, filledBars: quality.filledBarCount)
                            Text(verbatim: qualityGradeLabel(for: quality.grade))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(qualityGradeTextColor(for: quality.grade))
                                .lineLimit(1)
                        }
                        .help(quality.grade == .icmpBlocked ? localizer("quality.icmp_blocked.help") : "")
                    } else {
                        Text(verbatim: localizer("quality.measuring"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                qualityMetricColumn(
                    label: localizer("quality.metric.rtt"),
                    value: rttText,
                    rollKey: rttText,
                    valueColor: rttRounded == nil ? .secondary : .primary
                )
                qualityMetricColumn(
                    label: localizer("quality.metric.jitter"),
                    value: jitterText,
                    rollKey: jitterText,
                    valueColor: quality?.jitterMilliseconds == nil ? .secondary : .primary
                )
                qualityMetricColumn(
                    label: localizer("quality.metric.loss"),
                    value: lossValueText,
                    rollKey: lossValueText,
                    valueColor: lossIsElevated ? StatusPalette.faultRed : (hasLoss ? .primary : .secondary)
                )
            }

            if let quality, quality.grade != .icmpBlocked, quality.rttHistoryMilliseconds.count >= 2 {
                let minRTT = Int((quality.rttHistoryMilliseconds.min() ?? 0).rounded())
                let maxRTT = Int((quality.rttHistoryMilliseconds.max() ?? 0).rounded())

                HStack(alignment: .center, spacing: 10) {
                    LinkSparklineView(samples: quality.rttHistoryMilliseconds, grade: quality.grade, height: 34)
                    Text(verbatim: localizer(
                        "quality.sparkline.summary",
                        Int64(quality.rttHistoryMilliseconds.count),
                        Int64(minRTT),
                        Int64(maxRTT)
                    ))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(StatusPalette.wellFillRecessed, in: bottomBandShape)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(StatusPalette.wellInnerTopColor(increasedContrast: increasedContrast))
                .frame(height: 0.6)
        }
    }

    private func qualityMetricColumn(
        label: String,
        value: String,
        rollKey: String,
        valueColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(valueColor)
                .numericRoll(value: rollKey, isActive: workspaceModel.isSettingsWindowVisible)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func qualityGradeLabel(for grade: LinkQualityGrade) -> String {
        switch grade {
        case .good: localizer("quality.grade.good")
        case .fair: localizer("quality.grade.fair")
        case .poor: localizer("quality.grade.poor")
        case .icmpBlocked: localizer("quality.grade.icmp_blocked")
        }
    }

    private func qualityGradeTextColor(for grade: LinkQualityGrade) -> Color {
        switch grade {
        case .good: StatusPalette.connectedInk
        case .fair: StatusPalette.signalAmber
        case .poor: StatusPalette.faultRed
        case .icmpBlocked: .secondary
        }
    }

    // MARK: - Quick Import & Banners

    private func stagedNewQuickImportBar() -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { pasteSSHCommandFromClipboard() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.clipboard").font(.system(size: 11, weight: .medium))
                        Text(verbatim: localizer("tunnels.import.quick_paste"))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let onOpenImportSheet {
                    Button {
                        quickPasteError = nil
                        onOpenImportSheet(.sshConfig)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.down").font(.system(size: 11, weight: .medium))
                            Text(verbatim: localizer("tunnels.import.quick_ssh_config"))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer(minLength: 0)
            }

            if let quickPasteError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(StatusPalette.faultRed)
                    Text(verbatim: quickPasteError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(StatusPalette.faultRed)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .elevatedCardSurface(cornerRadius: 9)
    }

    private func pasteSSHCommandFromClipboard() {
        let raw = NSPasteboard.general.string(forType: .string) ?? ""
        switch SSHConfigImporter.parseCommand(raw) {
        case let .success(parsed):
            quickPasteError = nil
            workspaceModel.applyImport(parsed.toTunnelConfig(), to: tunnelID)
        case let .failure(error):
            quickPasteError = localizer.describe(error)
        }
    }

    private func pendingChangesBanner(validationError: InvalidConfigReason?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(StatusPalette.signalAmber)
            Text(verbatim: localizer("tunnels.pending_changes.banner"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 6)
            Button { workspaceModel.revertDraft(for: tunnelID) } label: { Text(verbatim: localizer("tunnels.pending_changes.revert")) }
                .controlSize(.small)
            Button { _ = workspaceModel.applyConnectionChanges(for: tunnelID) } label: {
                Text(verbatim: localizer("tunnels.pending_changes.apply_reconnect"))
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .tint(StatusPalette.signalAmber)
            .disabled(validationError != nil || configStore.isReadOnly)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .recessedWellSurface(
            cornerRadius: 10,
            tintOverlay: StatusPalette.signalAmber.opacity(0.11),
            borderTint: StatusPalette.signalAmber.opacity(0.32)
        )
    }

    private func validationErrorStrip(reason: InvalidConfigReason) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(StatusPalette.faultRed)
            Text(verbatim: localizer.describe(reason))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(StatusPalette.faultRed)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .recessedWellSurface(
            cornerRadius: 8,
            tintOverlay: StatusPalette.faultRed.opacity(0.09),
            borderTint: StatusPalette.faultRed.opacity(0.28)
        )
    }

    // MARK: - Form Sections

    private func sshServerSection(draft: TunnelDraft) -> some View {
        let isReadOnly = configStore.isReadOnly
        let authMethodBinding = Binding<SSHAuthMethod>(
            get: { draft.authMethod },
            set: { newMethod in
                isPasswordRevealed = false
                workspaceModel.updateConnectionField(for: tunnelID) { $0.authMethod = newMethod }
                if !draft.isStagedNew { workspaceModel.commitIdleDraftIfValid(for: tunnelID) }
            }
        )

        return InspectorSection(title: localizer("tunnels.section.ssh_server")) {
            InspectorGroupedCard {
                InspectorRow(label: localizer("tunnels.field.name")) {
                    HStack(spacing: 8) {
                        TextField(
                            "",
                            text: Binding(get: { draft.name }, set: { workspaceModel.updateName(for: tunnelID, name: $0) }),
                            prompt: Text(verbatim: localizer("tunnels.field.name.placeholder")).foregroundStyle(.tertiary)
                        )
                        .textFieldStyle(.roundedBorder)
                        .disabled(isReadOnly)
                        .onSubmit {
                            if draft.isStagedNew { workspaceModel.commitOnSubmit(for: tunnelID) }
                            else { workspaceModel.flushPendingNameSave(for: tunnelID) }
                        }

                        HStack(spacing: 4) {
                            TextField(
                                "",
                                text: Binding(
                                    get: { draft.group },
                                    set: { workspaceModel.updateGroup(for: tunnelID, group: $0) }
                                ),
                                prompt: Text(verbatim: localizer("tunnels.field.group.placeholder")).foregroundStyle(.tertiary)
                            )
                            .textFieldStyle(.roundedBorder)
                            .disabled(isReadOnly)
                            .frame(width: 136)
                            .onSubmit {
                                if draft.isStagedNew { workspaceModel.commitOnSubmit(for: tunnelID) }
                            }

                            let existingGroups = workspaceModel.existingGroupNames
                            if !existingGroups.isEmpty {
                                Menu {
                                    ForEach(existingGroups, id: \.self) { groupName in
                                        Button(groupName) {
                                            workspaceModel.updateGroup(for: tunnelID, group: groupName)
                                        }
                                    }
                                    if !draft.group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Divider()
                                        Button(localizer("tunnels.field.group.clear")) {
                                            workspaceModel.updateGroup(for: tunnelID, group: "")
                                        }
                                    }
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 20, height: 22)
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .disabled(isReadOnly)
                            }
                        }
                    }
                }

                Divider().opacity(0.55)

                InspectorRow(label: localizer("tunnels.field.host")) {
                    HStack(spacing: 10) {
                        HStack(spacing: 4) {
                            TextField(
                                "",
                                text: connectionBinding(draft, get: \.host) { $0.host = $1 },
                                prompt: Text(verbatim: localizer("tunnels.field.host.placeholder")).foregroundStyle(.tertiary)
                            )
                            .textFieldStyle(.roundedBorder)
                            .disabled(isReadOnly)
                            .focused($focusedConnectionField, equals: .host)
                            .onSubmit { workspaceModel.commitOnSubmit(for: tunnelID) }

                            if !sshConfigAliases.isEmpty {
                                Menu {
                                    ForEach(sshConfigAliases.prefix(30), id: \.self) { alias in
                                        Button(alias) {
                                            workspaceModel.updateConnectionField(for: tunnelID) { $0.host = alias }
                                            if !draft.isStagedNew { workspaceModel.commitIdleDraftIfValid(for: tunnelID) }
                                        }
                                    }
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 20, height: 22)
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .disabled(isReadOnly)
                            }
                        }

                        HStack(spacing: 6) {
                            Text(verbatim: localizer("tunnels.field.ssh_port"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize()
                            PortTextField(
                                placeholder: "22",
                                text: connectionBinding(draft, get: \.sshPortText) { $0.sshPortText = $1 },
                                isDisabled: isReadOnly,
                                onSubmit: { workspaceModel.commitOnSubmit(for: tunnelID) },
                                onEndEditing: { if !draft.isStagedNew { workspaceModel.commitIdleDraftIfValid(for: tunnelID) } }
                            )
                            .frame(width: 78)
                        }
                    }
                }

                Divider().opacity(0.55)

                InspectorRow(label: localizer("tunnels.field.user")) {
                    TextField(
                        "",
                        text: connectionBinding(draft, get: \.user) { $0.user = $1 },
                        prompt: Text(verbatim: localizer("tunnels.field.user.placeholder")).foregroundStyle(.tertiary)
                    )
                    .textFieldStyle(.roundedBorder)
                    .disabled(isReadOnly)
                    .focused($focusedConnectionField, equals: .user)
                    .onSubmit { workspaceModel.commitOnSubmit(for: tunnelID) }
                }

                Divider().opacity(0.55)

                InspectorRow(label: localizer("tunnels.field.auth_mode")) {
                    Picker(selection: authMethodBinding) {
                        Text(verbatim: localizer("tunnels.auth.key")).tag(SSHAuthMethod.key)
                        Text(verbatim: localizer("tunnels.auth.password")).tag(SSHAuthMethod.password)
                    } label: { Text(verbatim: localizer("tunnels.field.auth_mode")) }
                    .labelsHidden()
                    .frame(maxWidth: 260, alignment: .leading)
                    .disabled(isReadOnly)
                }

                Divider().opacity(0.55)

                if draft.authMethod == .key {
                    InspectorRow(label: localizer("tunnels.field.ssh_key")) {
                        HStack(spacing: 8) {
                            TextField(
                                "",
                                text: connectionBinding(draft, get: \.sshKeyPath) { $0.sshKeyPath = $1 },
                                prompt: Text(verbatim: localizer("tunnels.field.ssh_key.placeholder")).foregroundStyle(.tertiary)
                            )
                            .font(.system(size: 12.5, design: .monospaced))
                            .textFieldStyle(.roundedBorder)
                            .disabled(isReadOnly)
                            .focused($focusedConnectionField, equals: .sshKeyPath)
                            .onSubmit { workspaceModel.commitOnSubmit(for: tunnelID) }

                            Button(action: browseIdentityFile) { Text(verbatim: localizer("tunnels.field.browse")) }
                                .controlSize(.regular)
                                .disabled(isReadOnly)
                        }
                    }
                } else {
                    InspectorRow(label: localizer("tunnels.field.password")) {
                        HStack(spacing: 6) {
                            Group {
                                if isPasswordRevealed {
                                    TextField(
                                        "",
                                        text: connectionBinding(draft, get: \.passwordText) { $0.passwordText = $1 },
                                        prompt: Text(verbatim: localizer("tunnels.field.password.placeholder")).foregroundStyle(.tertiary)
                                    )
                                } else {
                                    SecureField(
                                        "",
                                        text: connectionBinding(draft, get: \.passwordText) { $0.passwordText = $1 },
                                        prompt: Text(verbatim: localizer("tunnels.field.password.placeholder")).foregroundStyle(.tertiary)
                                    )
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                            .disabled(isReadOnly)
                            .focused($focusedConnectionField, equals: .password)
                            .onSubmit { workspaceModel.commitOnSubmit(for: tunnelID) }

                            Button { isPasswordRevealed.toggle() } label: {
                                Image(systemName: isPasswordRevealed ? "eye.slash" : "eye")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 22)
                            }
                            .buttonStyle(.borderless)
                            .disabled(isReadOnly)
                            .help(localizer(isPasswordRevealed ? "tunnels.field.password.hide" : "tunnels.field.password.show"))
                        }
                    }
                }
            }
        }
    }

    private func portForwardingSection(draft: TunnelDraft) -> some View {
        let isReadOnly = configStore.isReadOnly
        return InspectorSection(title: localizer("tunnels.section.port_forwarding")) {
            InspectorGroupedCard {
                VStack(spacing: 0) {
                    ForEach(Array(draft.rules.enumerated()), id: \.element.id) { index, rule in
                        if index > 0 {
                            Divider().opacity(0.45)
                        }
                        forwardRuleRow(rule: rule, draft: draft, isReadOnly: isReadOnly)
                    }

                    Divider().opacity(0.45)

                    HStack {
                        Button {
                            let update = {
                                workspaceModel.updateConnectionField(for: tunnelID) {
                                    $0.rules.append(ForwardRuleDraft())
                                }
                            }
                            if reduceMotion { update() } else {
                                withAnimation(.spring(duration: 0.20, bounce: 0)) { update() }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "plus.circle").font(.system(size: 11.5))
                                Text(verbatim: localizer("tunnels.rules.add"))
                                    .font(.system(size: 12, weight: .medium))
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(isReadOnly)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                }

                Divider().opacity(0.55)

                InspectorRow(label: localizer("tunnels.field.connect_on_launch")) {
                    HStack {
                        Toggle(isOn: metadataBinding(draft, get: \.enabled) { $0.enabled = $1 }) {
                            Text(verbatim: localizer("tunnels.field.connect_on_launch"))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .disabled(isReadOnly)
                        Spacer(minLength: 0)
                    }
                }

                Divider().opacity(0.55)

                triStatePickerRow(
                    label: localizer("tunnels.field.auto_reconnect"),
                    selection: triStateBinding(draft, get: \.autoReconnect) { $0.autoReconnect = $1 },
                    globalLabel: localizer("tunnels.reconnect.global"),
                    alwaysLabel: localizer("tunnels.reconnect.always"),
                    neverLabel: localizer("tunnels.reconnect.never"),
                    isReadOnly: isReadOnly
                )

                Divider().opacity(0.55)

                triStatePickerRow(
                    label: localizer("tunnels.field.quality_probe"),
                    selection: triStateBinding(draft, get: \.probeConnectionQuality) { $0.probeConnectionQuality = $1 },
                    globalLabel: localizer("tunnels.quality_probe.global"),
                    alwaysLabel: localizer("tunnels.quality_probe.always"),
                    neverLabel: localizer("tunnels.quality_probe.never"),
                    isReadOnly: isReadOnly
                )
            }
        }
    }

    private func forwardRuleRow(rule: ForwardRuleDraft, draft: TunnelDraft, isReadOnly: Bool) -> some View {
        let ruleID = rule.id
        let kindBinding = Binding<ForwardRuleDraft.Kind>(
            get: { draft.rules.first(where: { $0.id == ruleID })?.kind ?? rule.kind },
            set: { newKind in
                let apply = {
                    workspaceModel.updateConnectionField(for: tunnelID) { current in
                        guard let idx = current.rules.firstIndex(where: { $0.id == ruleID }) else { return }
                        current.rules[idx].kind = newKind
                    }
                }
                if reduceMotion { apply() } else {
                    withAnimation(.spring(duration: 0.20, bounce: 0)) { apply() }
                }
                if !draft.isStagedNew { workspaceModel.commitIdleDraftIfValid(for: tunnelID) }
            }
        )

        return HStack(spacing: 8) {
            Picker(selection: kindBinding) {
                Text(verbatim: localizer("tunnels.rules.kind.local")).tag(ForwardRuleDraft.Kind.local)
                Text(verbatim: localizer("tunnels.rules.kind.dynamic")).tag(ForwardRuleDraft.Kind.dynamic)
            } label: {
                Text(verbatim: localizer("tunnels.rules.kind.label"))
            }
            .labelsHidden()
            .frame(width: 96)
            .disabled(isReadOnly)
            .accessibilityLabel(Text(verbatim: localizer("tunnels.rules.kind.label")))

            PortTextField(
                placeholder: localizer("tunnels.field.local_port.placeholder"),
                text: ruleStringBinding(draft: draft, ruleID: ruleID, get: \.localPortText) { $0.localPortText = $1 },
                isDisabled: isReadOnly,
                onSubmit: { workspaceModel.commitOnSubmit(for: tunnelID) },
                onEndEditing: { if !draft.isStagedNew { workspaceModel.commitIdleDraftIfValid(for: tunnelID) } }
            )
            .frame(width: 82)

            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)

            if rule.kind == .local {
                TextField(
                    "",
                    text: ruleStringBinding(draft: draft, ruleID: ruleID, get: \.remoteBindAddress) { $0.remoteBindAddress = $1 },
                    prompt: Text(verbatim: localizer("tunnels.field.remote_bind.placeholder")).foregroundStyle(.tertiary)
                )
                .font(.system(size: 12.5, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .disabled(isReadOnly)
                .focused($focusedConnectionField, equals: .ruleRemoteBindAddress(ruleID))
                .onSubmit { workspaceModel.commitOnSubmit(for: tunnelID) }

                Text(verbatim: ":")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

                PortTextField(
                    placeholder: localizer("tunnels.field.remote_port.placeholder"),
                    text: ruleStringBinding(draft: draft, ruleID: ruleID, get: \.remotePortText) { $0.remotePortText = $1 },
                    isDisabled: isReadOnly,
                    onSubmit: { workspaceModel.commitOnSubmit(for: tunnelID) },
                    onEndEditing: { if !draft.isStagedNew { workspaceModel.commitIdleDraftIfValid(for: tunnelID) } }
                )
                .frame(width: 82)
            } else {
                Text(verbatim: localizer("tunnels.rules.dynamic_summary"))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if draft.rules.count > 1 {
                Button {
                    let remove = {
                        workspaceModel.updateConnectionField(for: tunnelID) { current in
                            current.rules.removeAll { $0.id == ruleID }
                        }
                    }
                    if reduceMotion { remove() } else {
                        withAnimation(.spring(duration: 0.20, bounce: 0)) { remove() }
                    }
                    if !draft.isStagedNew { workspaceModel.commitIdleDraftIfValid(for: tunnelID) }
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(isReadOnly)
                .help(localizer("tunnels.rules.remove"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7.5)
    }

    private func ruleStringBinding(
        draft: TunnelDraft,
        ruleID: UUID,
        get: KeyPath<ForwardRuleDraft, String>,
        set: @escaping (inout ForwardRuleDraft, String) -> Void
    ) -> Binding<String> {
        Binding(
            get: { draft.rules.first(where: { $0.id == ruleID })?[keyPath: get] ?? "" },
            set: { newValue in
                workspaceModel.updateConnectionField(for: tunnelID) { current in
                    guard let idx = current.rules.firstIndex(where: { $0.id == ruleID }) else { return }
                    set(&current.rules[idx], newValue)
                }
            }
        )
    }

    // MARK: - Diagnostics & Tonal Recessed Logs

    private func diagnosticsSection(draft: TunnelDraft, item: TunnelItem?) -> some View {
        let disclosureBinding = Binding<Bool>(
            get: { isDiagnosticsExpanded },
            set: { expanded in
                isDiagnosticsExpanded = expanded
                if let item { store.setLogDrawerExpanded(expanded, for: item.id) }
            }
        )

        return InspectorGroupedCard {
            DisclosureGroup(isExpanded: disclosureBinding) {
                let sshCommand = SSHCommandBuilder.displayCommand(for: draft.parsedConfig(), global: configStore.config.global)
                VStack(alignment: .leading, spacing: 10) {
                    Divider().opacity(0.55)

                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Text(verbatim: localizer("tunnels.diagnostics.command_label"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            Button { commandCopyFeedback.copy(sshCommand) } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: commandCopyFeedback.isCopied ? "checkmark" : "doc.on.doc")
                                        .font(.system(size: 10.5, weight: .medium))
                                    Text(verbatim: commandCopyFeedback.isCopied ? localizer("popover.row.copied") : localizer("tunnels.action.copy_command"))
                                        .font(.system(size: 11.5))
                                }
                            }
                            .controlSize(.small)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(verbatim: sshCommand)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.78))
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                        }
                        .recessedWellSurface(cornerRadius: 7)
                    }

                    if let item {
                        Divider().opacity(0.5)
                        VStack(alignment: .leading, spacing: 6) {
                            let logs = item.stderrSnapshot
                            HStack(spacing: 8) {
                                Text(verbatim: localizer("popover.row.logs"))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                                Button { store.clearLogs(for: item.id) } label: { Text(verbatim: localizer("popover.row.clear_logs")) }
                                    .controlSize(.small)
                                    .disabled(logs.isEmpty)
                            }
                            ScrollView([.vertical, .horizontal]) {
                                Group {
                                    if logs.isEmpty {
                                        Text(verbatim: localizer("popover.row.no_logs"))
                                            .foregroundStyle(.tertiary)
                                    } else {
                                        Text(Self.tintedStderrAttributedString(logs))
                                    }
                                }
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(9)
                            }
                            .frame(minHeight: 72, maxHeight: 150)
                            .recessedWellSurface(cornerRadius: 7)
                        }
                    }
                }
                .padding(.top, 8)
            } label: {
                Text(verbatim: localizer("tunnels.section.diagnostics_logs"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    static func tintedStderrAttributedString(_ rawLogs: String) -> AttributedString {
        var result = AttributedString()
        let lines = rawLogs.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, rawLine) in lines.enumerated() {
            var lineAttr = AttributedString(String(rawLine))
            let lowered = rawLine.lowercased()
            if lowered.contains("address already in use")
                || lowered.contains("cannot listen to port")
                || lowered.contains("could not request local forwarding")
                || lowered.contains("permission denied")
                || lowered.contains("host key verification failed")
                || lowered.contains("bad configuration option")
                || lowered.contains("connection refused")
                || lowered.contains("no route to host")
            {
                lineAttr.foregroundColor = StatusPalette.faultRed
            } else if lowered.contains("open failed")
                || lowered.contains("warning:")
                || lowered.contains("timed out")
            {
                lineAttr.foregroundColor = StatusPalette.signalAmber
            } else {
                lineAttr.foregroundColor = Color.primary.opacity(0.84)
            }
            result.append(lineAttr)
            if index + 1 < lines.count {
                result.append(AttributedString("\n"))
            }
        }
        return result
    }

    private func triStatePickerRow(
        label: String,
        selection: Binding<TriStateBoolChoice>,
        globalLabel: String,
        alwaysLabel: String,
        neverLabel: String,
        isReadOnly: Bool
    ) -> some View {
        InspectorRow(label: label) {
            Picker(selection: selection) {
                Text(verbatim: globalLabel).tag(TriStateBoolChoice.followGlobal)
                Text(verbatim: alwaysLabel).tag(TriStateBoolChoice.always)
                Text(verbatim: neverLabel).tag(TriStateBoolChoice.never)
            } label: { Text(verbatim: label) }
            .labelsHidden()
            .frame(maxWidth: 260, alignment: .leading)
            .disabled(isReadOnly)
        }
    }

    private func triStateBinding(
        _ draft: TunnelDraft,
        get: KeyPath<TunnelDraft, Bool?>,
        set: @escaping (inout TunnelDraft, Bool?) -> Void
    ) -> Binding<TriStateBoolChoice> {
        Binding(
            get: { TriStateBoolChoice(rawBool: draft[keyPath: get]) },
            set: { choice in workspaceModel.updateMetadata(for: tunnelID) { set(&$0, choice.rawBool) } }
        )
    }

    private func metadataBinding<Value>(
        _ draft: TunnelDraft,
        get: KeyPath<TunnelDraft, Value>,
        set: @escaping (inout TunnelDraft, Value) -> Void
    ) -> Binding<Value> {
        Binding(
            get: { draft[keyPath: get] },
            set: { newValue in workspaceModel.updateMetadata(for: tunnelID) { set(&$0, newValue) } }
        )
    }

    private func connectionBinding<Value>(
        _ draft: TunnelDraft,
        get: KeyPath<TunnelDraft, Value>,
        set: @escaping (inout TunnelDraft, Value) -> Void
    ) -> Binding<Value> {
        Binding(
            get: { draft[keyPath: get] },
            set: { newValue in workspaceModel.updateConnectionField(for: tunnelID) { set(&$0, newValue) } }
        )
    }

    private func browseIdentityFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true

        let homeURL = FileManager.default.homeDirectoryForCurrentUser
        let sshDir = homeURL.appendingPathComponent(".ssh", isDirectory: true)
        panel.directoryURL = FileManager.default.fileExists(atPath: sshDir.path) ? sshDir : homeURL

        if panel.runModal() == .OK, let selectedURL = panel.url {
            let formattedPath = TunnelStatusFormatter.abbreviateHomePath(selectedURL.path, homePath: homeURL.path)
            workspaceModel.updateConnectionField(for: tunnelID) {
                $0.authMethod = .key
                $0.sshKeyPath = formattedPath
            }
            workspaceModel.commitIdleDraftIfValid(for: tunnelID)
        }
    }

    private func deckAlertTint(for state: TunnelRuntimeState) -> Color? {
        switch state {
        case .connecting, .reconnecting, .disconnecting: StatusPalette.signalAmber
        case .failed: StatusPalette.faultRed
        case .connected, .disconnected: nil
        }
    }
}

private struct ConduitBridgeView: View {
    enum Mode: Equatable {
        case idle
        case handshaking
        case connected
        case faultRed
        case faultAmber
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let mode: Mode
    let isAnimated: Bool

    @State private var pulsePhase: CGFloat = 0

    private var shouldPulse: Bool {
        mode == .handshaking && isAnimated && !reduceMotion
    }

    var body: some View {
        ConduitBridgeCanvas(
            mode: mode,
            pulsePhase: shouldPulse ? pulsePhase : 0,
            increasedContrast: colorSchemeContrast == .increased
        )
        .frame(minWidth: 16, idealWidth: 26, maxWidth: .infinity, minHeight: 14, maxHeight: 14)
        .onAppear { syncPulse() }
        .onChange(of: shouldPulse) { _, _ in syncPulse() }
        .accessibilityHidden(true)
    }

    private func syncPulse() {
        if shouldPulse {
            pulsePhase = 0
            withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) {
                pulsePhase = 1
            }
        } else {
            withAnimation(.none) {
                pulsePhase = 0
            }
        }
    }
}

private struct ConduitBridgeCanvas: View, Animatable {
    let mode: ConduitBridgeView.Mode
    var pulsePhase: CGFloat
    let increasedContrast: Bool

    nonisolated var animatableData: CGFloat {
        get { pulsePhase }
        set { pulsePhase = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let midY = size.height * 0.5
            let startX: CGFloat = 2
            let endX: CGFloat = size.width - 3

            var line = Path()
            line.move(to: CGPoint(x: startX, y: midY))
            line.addLine(to: CGPoint(x: endX, y: midY))

            var arrow = Path()
            arrow.move(to: CGPoint(x: endX - 3.2, y: midY - 2.6))
            arrow.addLine(to: CGPoint(x: endX, y: midY))
            arrow.addLine(to: CGPoint(x: endX - 3.2, y: midY + 2.6))

            switch mode {
            case .idle:
                let alpha = increasedContrast ? 0.44 : 0.24
                context.stroke(
                    line,
                    with: .color(Color.primary.opacity(alpha)),
                    style: StrokeStyle(lineWidth: 1.1, lineCap: .round, dash: [2.5, 2.5])
                )
                context.stroke(
                    arrow,
                    with: .color(Color.primary.opacity(alpha)),
                    style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round)
                )

            case .handshaking:
                context.stroke(
                    line,
                    with: .color(StatusPalette.signalAmber.opacity(0.32)),
                    style: StrokeStyle(lineWidth: 1.3, lineCap: .round, dash: [2.5, 2.5])
                )
                context.stroke(
                    arrow,
                    with: .color(StatusPalette.signalAmber.opacity(0.75)),
                    style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
                )
                let travelX = startX + (endX - startX) * pulsePhase
                let haloRect = CGRect(x: travelX - 4.0, y: midY - 4.0, width: 8.0, height: 8.0)
                context.fill(Path(ellipseIn: haloRect), with: .color(StatusPalette.signalAmber.opacity(0.24)))
                let dotRect = CGRect(x: travelX - 1.8, y: midY - 1.8, width: 3.6, height: 3.6)
                context.fill(Path(ellipseIn: dotRect), with: .color(StatusPalette.signalAmber))

            case .connected:
                context.stroke(
                    line,
                    with: .color(StatusPalette.connectedDot),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
                context.stroke(
                    arrow,
                    with: .color(StatusPalette.connectedDot),
                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
                )
                let centerX = (startX + endX) * 0.46
                let nodeRect = CGRect(x: centerX - 2.0, y: midY - 2.0, width: 4.0, height: 4.0)
                context.fill(Path(ellipseIn: nodeRect), with: .color(StatusPalette.connectedDot))

            case .faultRed:
                context.stroke(
                    line,
                    with: .color(StatusPalette.faultRed),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
                context.stroke(
                    arrow,
                    with: .color(StatusPalette.faultRed),
                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
                )
                let centerX = (startX + endX) * 0.46
                let nodeRect = CGRect(x: centerX - 2.1, y: midY - 2.1, width: 4.2, height: 4.2)
                context.fill(Path(ellipseIn: nodeRect), with: .color(StatusPalette.faultRed))

            case .faultAmber:
                context.stroke(
                    line,
                    with: .color(StatusPalette.signalAmber),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
                context.stroke(
                    arrow,
                    with: .color(StatusPalette.signalAmber),
                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
                )
                let centerX = (startX + endX) * 0.46
                let nodeRect = CGRect(x: centerX - 2.1, y: midY - 2.1, width: 4.2, height: 4.2)
                context.fill(Path(ellipseIn: nodeRect), with: .color(StatusPalette.signalAmber))
            }
        }
    }
}

private enum TriStateBoolChoice: Hashable {
    case followGlobal, always, never

    init(rawBool: Bool?) {
        switch rawBool {
        case nil: self = .followGlobal
        case true?: self = .always
        case false?: self = .never
        }
    }

    var rawBool: Bool? {
        switch self {
        case .followGlobal: nil
        case .always: true
        case .never: false
        }
    }
}

private struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            content()
        }
    }
}

private struct InspectorGroupedCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) { content() }
            .elevatedCardSurface(cornerRadius: 10)
    }
}

private struct InspectorRow<Control: View>: View {
    let label: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(verbatim: label)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .frame(width: 116, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7.5)
    }
}
