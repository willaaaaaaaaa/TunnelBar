import AppKit
import SwiftUI

struct TunnelEditView: View {
    @Environment(Localizer.self) private var localizer

    let workspaceModel: TunnelWorkspaceModel
    let tunnelID: UUID
    var onOpenImportSheet: ((SSHImportSheetTab) -> Void)? = nil

    private enum ConnectionField: Hashable {
        case host, user, sshKeyPath, password, ruleRemoteBindAddress(UUID)
    }

    @FocusState private var focusedConnectionField: ConnectionField?
    @State private var isPasswordRevealed = false
    @State private var isHoveringLocalNode = false
    @State private var isDiagnosticsExpanded = false
    @State private var quickPasteError: String?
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
                    if let item {
                        heroStatusCard(item: item, draft: draft, validationError: validationError)
                    } else {
                        stagedNewHeaderCard(draft: draft)
                        if !configStore.isReadOnly {
                            stagedNewQuickImportBar()
                        }
                    }
                    if !draft.isStagedNew, isDirty, isActive {
                        pendingChangesBanner(validationError: validationError)
                    }
                    topologyStrip(draft: draft, isConnected: item?.state.isConnected == true)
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
            }
            .onChange(of: item?.state.isFailed ?? false) { _, isFailed in
                if isFailed { isDiagnosticsExpanded = true }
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

    private func heroStatusCard(item: TunnelItem, draft: TunnelDraft, validationError: InvalidConfigReason?) -> some View {
        let alertTint = heroCardAlertTint(for: item.state)
        let titleText = TunnelStatusFormatter.displayName(
            name: draft.name,
            host: draft.host,
            remotePort: Int(draft.remotePortText) ?? item.config.remotePort,
            localizer: localizer
        )

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                StatusGlyph(state: item.state, isAnimated: workspaceModel.isSettingsWindowVisible, size: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: titleText)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    heroSubtitle(for: item)
                }
                Spacer(minLength: 8)
                heroPrimaryAction(item: item, validationError: validationError)
            }

            if item.state.isConnected, item.config.isQualityProbeEnabled(global: configStore.config.global) {
                Divider().opacity(0.5)
                heroLinkQualitySection(quality: item.linkQuality)
            }

            if let warning = item.warning {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(nsColor: .systemOrange))
                    Text(verbatim: localizer.describe(warning))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.primary.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: .systemOrange).opacity(0.11)))
            }
        }
        .padding(14)
        .roundedCardSurface(
            cornerRadius: 12,
            fill: alertTint?.opacity(0.08) ?? Color(nsColor: .controlBackgroundColor).opacity(0.76),
            border: alertTint?.opacity(0.22) ?? Color.primary.opacity(0.10)
        )
    }

    private func heroLinkQualitySection(quality: TunnelLinkQualitySnapshot?) -> some View {
        let rttText = quality?.latestRTTMilliseconds.map { "\(Int($0.rounded())) ms" } ?? "—"
        let jitterText = quality?.jitterMilliseconds.map {
            String(format: "±%.1f ms", locale: Locale(identifier: "en_US_POSIX"), $0)
        } ?? "—"
        let hasLoss = quality != nil && quality?.grade != .icmpBlocked
        let lossValueText = hasLoss ? "\(Int(quality!.rollingPacketLossPercent.rounded()))%" : "—"
        let lossIsElevated = hasLoss && (quality?.rollingPacketLossPercent ?? 0) >= 1.0

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: localizer("quality.metric.quality"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    if let quality {
                        HStack(spacing: 5) {
                            LinkSignalBarsView(grade: quality.grade, filledBars: quality.filledBarCount)
                            Text(verbatim: qualityGradeLabel(for: quality.grade))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(qualityGradeTextColor(for: quality.grade))
                                .lineLimit(1)
                        }
                        .help(quality.grade == .icmpBlocked ? localizer("quality.icmp_blocked.help") : "")
                    } else {
                        Text(verbatim: localizer("quality.measuring"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                qualityMetricColumn(label: localizer("quality.metric.rtt"), value: rttText, valueColor: quality?.latestRTTMilliseconds == nil ? .secondary : .primary)
                qualityMetricColumn(label: localizer("quality.metric.jitter"), value: jitterText, valueColor: quality?.jitterMilliseconds == nil ? .secondary : .primary)
                qualityMetricColumn(
                    label: localizer("quality.metric.loss"),
                    value: lossValueText,
                    valueColor: lossIsElevated ? Color(nsColor: .systemRed) : (hasLoss ? .primary : .secondary)
                )
            }

            if let quality, quality.grade != .icmpBlocked, quality.rttHistoryMilliseconds.count >= 2 {
                let minRTT = Int((quality.rttHistoryMilliseconds.min() ?? 0).rounded())
                let maxRTT = Int((quality.rttHistoryMilliseconds.max() ?? 0).rounded())

                HStack(alignment: .center, spacing: 10) {
                    LinkSparklineView(samples: quality.rttHistoryMilliseconds, grade: quality.grade, height: 28)
                    Text(verbatim: localizer("quality.sparkline.summary", Int64(quality.rttHistoryMilliseconds.count), Int64(minRTT), Int64(maxRTT)))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .roundedCardSurface(cornerRadius: 7, fill: Color.primary.opacity(0.03), border: Color.primary.opacity(0.065), lineWidth: 0.6)
            }
        }
    }

    private func qualityMetricColumn(label: String, value: String, valueColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: label).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(size: 12.5, weight: .semibold, design: .monospaced)).foregroundStyle(valueColor).lineLimit(1)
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
        case .fair: Color(nsColor: .systemOrange)
        case .poor: Color(nsColor: .systemRed)
        case .icmpBlocked: .secondary
        }
    }

    @ViewBuilder
    private func heroSubtitle(for item: TunnelItem) -> some View {
        switch item.state {
        case let .connected(pid, connectedAt):
            LiveTickView(isActive: workspaceModel.isSettingsWindowVisible) { now in
                let uptime = TunnelStatusFormatter.formatDuration(since: connectedAt, now: now, localizer: localizer)
                Text(verbatim: "\(localizer("status.connected")) · \(localizer("status.pid", Int64(pid))) · \(localizer("status.uptime", uptime))")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        case .reconnecting:
            LiveTickView(isActive: workspaceModel.isSettingsWindowVisible) { now in
                Text(verbatim: TunnelStatusFormatter.liveTelemetry(for: item.state, now: now, localizer: localizer) ?? localizer("status.reconnecting"))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color(nsColor: .systemOrange))
                    .lineLimit(1)
            }
        case let .failed(failure):
            Text(verbatim: localizer.describe(failure))
                .font(.system(size: 11.5))
                .foregroundStyle(Color(nsColor: .systemRed))
                .fixedSize(horizontal: false, vertical: true)
        case .connecting, .disconnecting, .disconnected:
            Text(verbatim: TunnelStatusFormatter.statusTitle(for: item.state, localizer: localizer))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func heroPrimaryAction(item: TunnelItem, validationError: InvalidConfigReason?) -> some View {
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

    private func stagedNewHeaderCard(draft: TunnelDraft) -> some View {
        let titleText: String = if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draft.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            localizer("tunnels.new_default_name")
        } else {
            TunnelStatusFormatter.displayName(name: draft.name, host: draft.host, remotePort: draft.primaryRemotePort, localizer: localizer)
        }

        return HStack(spacing: 10) {
            Circle().strokeBorder(Color.accentColor, lineWidth: 1.75).frame(width: 11, height: 11)
            Text(verbatim: titleText).font(.system(size: 14.5, weight: .semibold)).lineLimit(1)
            Text(verbatim: localizer("tunnels.unsaved_badge"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
            Spacer(minLength: 8)
            Button { workspaceModel.discardStagedNewTunnel() } label: { Text(verbatim: localizer("banner.cancel")) }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            Button { _ = workspaceModel.saveStagedNewTunnel() } label: { Text(verbatim: localizer("tunnels.pending_changes.save")) }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(configStore.isReadOnly)
        }
        .padding(14)
        .roundedCardSurface(cornerRadius: 12, fill: Color.accentColor.opacity(0.08), border: Color.accentColor.opacity(0.24))
    }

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
                        .foregroundStyle(Color(nsColor: .systemRed))
                    Text(verbatim: quickPasteError)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(nsColor: .systemRed))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .roundedCardSurface(cornerRadius: 9)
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
                .foregroundStyle(Color(nsColor: .systemOrange))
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
            .tint(Color(nsColor: .systemOrange))
            .disabled(validationError != nil || configStore.isReadOnly)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .roundedCardSurface(cornerRadius: 10, fill: Color(nsColor: .systemOrange).opacity(0.11), border: Color(nsColor: .systemOrange).opacity(0.28))
    }

    private func topologyStrip(draft: TunnelDraft, isConnected: Bool) -> some View {
        let parsed = draft.parsedConfig()
        let firstRule = draft.rules.first
        let primaryLocalText = firstRule?.localPortText ?? ""
        let extraCountSuffix = draft.rules.count > 1 ? " +\(draft.rules.count - 1)" : ""
        let localEndpoint = "127.0.0.1:\(primaryLocalText.isEmpty ? "—" : primaryLocalText)\(extraCountSuffix)"
        let copyValue: String? = if let firstParsed = parsed.rules.first, let port = firstParsed.localBoundPort, (1...65_535).contains(port) {
            firstParsed.isDynamic ? "socks5h://127.0.0.1:\(port)" : "127.0.0.1:\(port)"
        } else {
            nil
        }
        let sshHost = TunnelStatusFormatter.displayTarget(for: parsed)
        let remoteEndpoint: String = switch firstRule?.kind {
        case .dynamic:
            "SOCKS5"
        case .local, .none:
            "\(parsed.bracketedRemoteBindAddress):\(firstRule?.remotePortText.isEmpty == false ? firstRule!.remotePortText : "—")"
        }

        return HStack(spacing: 6) {
            localTopologyNode(
                endpoint: localEndpoint,
                copyValue: copyValue,
                isConnected: isConnected
            )
            Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            topologyNode(tag: localizer("tunnels.topology.ssh"), endpoint: sshHost.isEmpty ? "—" : sshHost)
            Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
            topologyNode(
                tag: localizer("tunnels.topology.remote"),
                endpoint: remoteEndpoint
            )
        }
    }

    @ViewBuilder
    private func localTopologyNode(endpoint: String, copyValue: String?, isConnected: Bool) -> some View {
        let interactiveHover = isHoveringLocalNode && copyValue != nil
        let cardContent = topologyNodeShell(
            endpoint: endpoint,
            fillOpacity: interactiveHover ? 0.92 : 0.75,
            borderOpacity: interactiveHover ? 0.18 : 0.09
        ) {
            HStack(spacing: 4) {
                if isConnected { Circle().fill(StatusPalette.connectedDot).frame(width: 5.5, height: 5.5) }
                Text(verbatim: localizer("tunnels.topology.local"))
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer(minLength: 2)
                if localCopyFeedback.isCopied {
                    HStack(spacing: 2.5) {
                        Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold))
                        Text(verbatim: localizer("popover.row.copied")).font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(StatusPalette.connectedInk)
                } else if copyValue != nil {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(isHoveringLocalNode ? Color.primary : Color.secondary.opacity(0.65))
                }
            }
        }

        if let copyValue {
            Button { localCopyFeedback.copy(copyValue) } label: { cardContent }
                .buttonStyle(.plain)
                .help(localCopyFeedback.isCopied ? localizer("popover.row.copied") : localizer("tunnels.topology.copy_local"))
                .onHover { hovering in withAnimation(.easeOut(duration: 0.12)) { isHoveringLocalNode = hovering } }
        } else {
            cardContent
        }
    }

    private func topologyNode(tag: String, endpoint: String) -> some View {
        topologyNodeShell(endpoint: endpoint) {
            Text(verbatim: tag)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
        }
    }

    private func topologyNodeShell<Header: View>(
        endpoint: String,
        fillOpacity: Double = 0.75,
        borderOpacity: Double = 0.09,
        @ViewBuilder header: () -> Header
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            header()
            Text(verbatim: endpoint)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .roundedCardSurface(
            cornerRadius: 8,
            fill: Color(nsColor: .controlBackgroundColor).opacity(fillOpacity),
            border: Color.primary.opacity(borderOpacity)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func validationErrorStrip(reason: InvalidConfigReason) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: .systemRed))
            Text(verbatim: localizer.describe(reason))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color(nsColor: .systemRed))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .roundedCardSurface(cornerRadius: 8, fill: Color(nsColor: .systemRed).opacity(0.09), border: Color(nsColor: .systemRed).opacity(0.24))
    }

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
                            .frame(width: 132)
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
                        TextField(
                            "",
                            text: connectionBinding(draft, get: \.host) { $0.host = $1 },
                            prompt: Text(verbatim: localizer("tunnels.field.host.placeholder")).foregroundStyle(.tertiary)
                        )
                        .textFieldStyle(.roundedBorder)
                        .disabled(isReadOnly)
                        .focused($focusedConnectionField, equals: .host)
                        .onSubmit { workspaceModel.commitOnSubmit(for: tunnelID) }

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
                            workspaceModel.updateConnectionField(for: tunnelID) {
                                $0.rules.append(ForwardRuleDraft())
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
                workspaceModel.updateConnectionField(for: tunnelID) { current in
                    guard let idx = current.rules.firstIndex(where: { $0.id == ruleID }) else { return }
                    current.rules[idx].kind = newKind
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
                    workspaceModel.updateConnectionField(for: tunnelID) { current in
                        current.rules.removeAll { $0.id == ruleID }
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

    private func diagnosticsSection(draft: TunnelDraft, item: TunnelItem?) -> some View {
        let sshCommand = SSHCommandBuilder.displayCommand(for: draft.parsedConfig(), global: configStore.config.global)
        let disclosureBinding = Binding<Bool>(
            get: { isDiagnosticsExpanded },
            set: { expanded in
                isDiagnosticsExpanded = expanded
                if let item { store.setLogDrawerExpanded(expanded, for: item.id) }
            }
        )

        return InspectorGroupedCard {
            DisclosureGroup(isExpanded: disclosureBinding) {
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
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                        }
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.045)))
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
                                Text(verbatim: logs.isEmpty ? localizer("popover.row.no_logs") : logs)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(logs.isEmpty ? .tertiary : .primary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                            }
                            .frame(minHeight: 72, maxHeight: 150)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.045)))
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

    private func heroCardAlertTint(for state: TunnelRuntimeState) -> Color? {
        switch state {
        case .connecting, .reconnecting, .disconnecting: Color(nsColor: .systemOrange)
        case .failed: Color(nsColor: .systemRed)
        case .connected, .disconnected: nil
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
            .roundedCardSurface(cornerRadius: 10)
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
