import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

@MainActor
@Observable
final class PopoverVisibilityState {
    var isShown = false
    var openedViaHotKey = false
}

enum PopoverFocusTarget: Hashable {
    case group(String)
    case tunnel(UUID)
}

struct MenuBarPopoverView: View {
    static let inlineCardLimit = 5

    @Environment(Localizer.self) private var localizer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let store: TunnelStore
    let configStore: ConfigStore
    let workspaceModel: TunnelWorkspaceModel
    let popoverState: PopoverVisibilityState

    let onOpenSettings: () -> Void
    let onAddTunnel: () -> Void
    let onEditTunnel: (UUID) -> Void
    var onClosePopover: () -> Void = {}
    let onQuit: () -> Void

    @State private var searchQuery = ""
    @State private var isSearchRevealed = false
    @State private var focusedTarget: PopoverFocusTarget?
    @State private var copyTriggerID: UUID?
    @State private var copyTriggerToken: UInt64 = 0
    @FocusState private var isSearchFieldFocused: Bool

    private var shouldShowSearchBar: Bool {
        !store.items.isEmpty && (store.items.count > Self.inlineCardLimit || isSearchRevealed || !searchQuery.isEmpty)
    }

    private var hasActiveQuery: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let sections = TunnelListGrouping.sections(from: store.items, query: searchQuery)
        let hairline = StatusPalette.hairlineDividerColor(increasedContrast: colorSchemeContrast == .increased)

        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(hairline).frame(height: 0.5)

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
            if shouldShowSearchBar {
                searchBar
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
            }

            if store.items.isEmpty {
                emptyState
            } else if sections.isEmpty {
                emptySearchState
            } else {
                tunnelListSection(sections: sections)
            }

            Rectangle().fill(hairline).frame(height: 0.5)
            footerBar
        }
        .frame(width: 428)
        .background(
            PopoverKeyEventMonitor(
                isActive: popoverState.isShown,
                onKeyDown: { event in handleKeyDown(event, sections: sections) }
            )
        )
        .onChange(of: popoverState.isShown, initial: true) { _, shown in
            if shown {
                if popoverState.openedViaHotKey, focusedTarget == nil {
                    focusedTarget = visibleFocusTargets(from: sections).first
                }
            } else {
                searchQuery = ""
                isSearchRevealed = false
                focusedTarget = nil
                isSearchFieldFocused = false
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            TunnelArchBrandMark(size: 18)
            Text(verbatim: localizer("popover.title"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
            if !store.items.isEmpty { statusCountCapsule }
            Spacer(minLength: 4)
            PopoverIconButton(
                systemName: "plus",
                helpText: localizer("tunnels.add"),
                isDisabled: configStore.isReadOnly,
                action: onAddTunnel
            )
            PopoverIconButton(
                systemName: "gearshape",
                helpText: localizer("popover.settings"),
                isDisabled: false,
                action: onOpenSettings
            )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var statusCountCapsule: some View {
        let active = store.connectedCount
        let isActive = active > 0
        return HStack(spacing: 4.5) {
            Circle()
                .fill(isActive ? StatusPalette.connectedDot : Color.secondary.opacity(0.45))
                .frame(width: 5.5, height: 5.5)
            Text(verbatim: localizer.count("count.connected", active))
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(isActive ? StatusPalette.connectedInk : .secondary)
                .numericRoll(value: active, isActive: popoverState.isShown)
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 2.5)
        .recessedWellSurface(
            isCapsule: true,
            tintOverlay: isActive ? StatusPalette.connectedDot.opacity(0.08) : nil
        )
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(
                "",
                text: $searchQuery,
                prompt: Text(verbatim: localizer("popover.search.placeholder")).foregroundStyle(.tertiary)
            )
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .focused($isSearchFieldFocused)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(localizer("popover.search.clear"))
                .accessibilityLabel(Text(verbatim: localizer("popover.search.clear")))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .recessedWellSurface(
            cornerRadius: 7,
            borderTint: isSearchFieldFocused ? Color.accentColor.opacity(0.65) : nil
        )
    }

    private var offlineBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(StatusPalette.signalAmber)
            Text(verbatim: localizer("popover.banner.offline"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .recessedWellSurface(
            cornerRadius: 8,
            tintOverlay: StatusPalette.signalAmber.opacity(0.11),
            borderTint: StatusPalette.signalAmber.opacity(0.30)
        )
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

    private var emptySearchState: some View {
        VStack(spacing: 10) {
            Text(verbatim: localizer("popover.search.empty"))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            Button {
                searchQuery = ""
            } label: {
                Text(verbatim: localizer("popover.search.clear"))
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func tunnelListSection(sections: [TunnelGroupSection]) -> some View {
        if store.items.count <= Self.inlineCardLimit && !shouldShowSearchBar {
            tunnelCardsStack(sections: sections)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    tunnelCardsStack(sections: sections)
                }
                .frame(height: 396)
                .onChange(of: focusedTarget) { _, target in
                    guard let target else { return }
                    if reduceMotion {
                        proxy.scrollTo(target, anchor: .center)
                    } else {
                        withAnimation(.easeOut(duration: 0.14)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func tunnelCardsStack(sections: [TunnelGroupSection]) -> some View {
        VStack(spacing: 7) {
            ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
                if section.isNamedGroup {
                    let isCollapsed = !hasActiveQuery && workspaceModel.isGroupCollapsed(section.name)
                    PopoverGroupHeaderRow(
                        section: section,
                        isCollapsed: isCollapsed,
                        isPopoverVisible: popoverState.isShown,
                        isFocused: focusedTarget == .group(section.name),
                        canDisconnect: store.canDisconnectGroup(section.name),
                        onToggleCollapse: {
                            toggleGroupCollapseAnimated(section.name)
                        },
                        onToggleGroupActive: { shouldConnect in
                            if shouldConnect {
                                store.connectGroup(section.name)
                            } else {
                                store.disconnectGroup(section.name)
                            }
                        }
                    )
                    .id(PopoverFocusTarget.group(section.name))
                    .padding(.top, sectionIndex == 0 ? 0 : 4)

                    if !isCollapsed {
                        ForEach(section.items) { item in
                            cardView(for: item)
                        }
                    }
                } else {
                    ForEach(section.items) { item in
                        cardView(for: item)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }

    private func cardView(for item: TunnelItem) -> some View {
        let suggestedFreePort: Int? = {
            guard !configStore.isReadOnly,
                  case let .failed(.localPortInUse(busyPort, _, _)) = item.state
            else { return nil }
            return workspaceModel.suggestedFreePort(for: busyPort)
        }()

        return TunnelPopoverCard(
            item: item,
            globalConfig: configStore.config.global,
            isPopoverVisible: popoverState.isShown,
            isFocused: focusedTarget == .tunnel(item.id),
            externalCopyToken: copyTriggerID == item.id ? copyTriggerToken : 0,
            suggestedFreePort: suggestedFreePort,
            onConnect: { store.connect(id: item.id, resetRetryBudget: true) },
            onDisconnect: { store.disconnect(id: item.id) },
            onEdit: { onEditTunnel(item.id) },
            onUseSuggestedPort: { busyPort, freePort in
                _ = workspaceModel.resolvePortConflict(for: item.id, busyPort: busyPort, newLocalPort: freePort)
            }
        )
        .id(PopoverFocusTarget.tunnel(item.id))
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

    private func toggleGroupCollapseAnimated(_ groupName: String) {
        if reduceMotion {
            workspaceModel.toggleGroupCollapsed(groupName)
        } else {
            withAnimation(.spring(duration: 0.20, bounce: 0)) {
                workspaceModel.toggleGroupCollapsed(groupName)
            }
        }
    }

    private func setGroupCollapsedAnimated(_ collapsed: Bool, for groupName: String) {
        if reduceMotion {
            workspaceModel.setGroupCollapsed(collapsed, for: groupName)
        } else {
            withAnimation(.spring(duration: 0.20, bounce: 0)) {
                workspaceModel.setGroupCollapsed(collapsed, for: groupName)
            }
        }
    }

    private func visibleFocusTargets(from sections: [TunnelGroupSection]) -> [PopoverFocusTarget] {
        var targets: [PopoverFocusTarget] = []
        for section in sections {
            if section.isNamedGroup {
                targets.append(.group(section.name))
                if !hasActiveQuery && workspaceModel.isGroupCollapsed(section.name) {
                    continue
                }
            }
            for item in section.items {
                targets.append(.tunnel(item.id))
            }
        }
        return targets
    }

    private func handleKeyDown(_ event: NSEvent, sections: [TunnelGroupSection]) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let keyCode = Int(event.keyCode)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if mods == .command && chars == "f" {
            if !store.items.isEmpty {
                isSearchRevealed = true
                isSearchFieldFocused = true
            }
            return true
        }
        if mods == .command && chars == "n" {
            if !configStore.isReadOnly { onAddTunnel() }
            return true
        }
        if keyCode == kVK_Escape && mods.isEmpty {
            if !searchQuery.isEmpty {
                searchQuery = ""
                return true
            }
            onClosePopover()
            return true
        }

        let targets = visibleFocusTargets(from: sections)

        if isSearchFieldFocused {
            if keyCode == kVK_DownArrow && mods.isEmpty, let first = targets.first {
                isSearchFieldFocused = false
                focusedTarget = first
                return true
            }
            if keyCode == kVK_Return && mods.isEmpty,
               let firstTunnel = targets.first(where: {
                   if case .tunnel = $0 { return true }
                   return false
               }),
               case let .tunnel(id) = firstTunnel
            {
                isSearchFieldFocused = false
                focusedTarget = .tunnel(id)
                triggerCopy(for: id)
                return true
            }
            return false
        }

        if mods.isEmpty {
            switch keyCode {
            case kVK_DownArrow:
                moveFocus(delta: 1, in: targets)
                return true
            case kVK_UpArrow:
                moveFocus(delta: -1, in: targets)
                return true
            case kVK_Space:
                guard let focusedTarget else { return false }
                switch focusedTarget {
                case let .tunnel(id):
                    store.toggle(id: id)
                case let .group(name):
                    if store.canDisconnectGroup(name) {
                        store.disconnectGroup(name)
                    } else {
                        store.connectGroup(name)
                    }
                }
                return true
            case kVK_Return:
                guard let focusedTarget else { return false }
                switch focusedTarget {
                case let .tunnel(id):
                    triggerCopy(for: id)
                case let .group(name):
                    toggleGroupCollapseAnimated(name)
                }
                return true
            case kVK_LeftArrow:
                guard let focusedTarget else { return false }
                switch focusedTarget {
                case let .group(name):
                    setGroupCollapsedAnimated(true, for: name)
                    return true
                case let .tunnel(id):
                    if let groupName = store.item(for: id)?.config.normalizedGroup, !groupName.isEmpty {
                        setGroupCollapsedAnimated(true, for: groupName)
                        self.focusedTarget = .group(groupName)
                        return true
                    }
                    return false
                }
            case kVK_RightArrow:
                if case let .group(name) = focusedTarget {
                    setGroupCollapsedAnimated(false, for: name)
                    return true
                }
                return false
            default:
                return false
            }
        }

        if mods == .command {
            switch chars {
            case "c":
                if case let .tunnel(id) = focusedTarget {
                    triggerCopy(for: id)
                    return true
                }
            case "o":
                if case let .tunnel(id) = focusedTarget,
                   let item = store.item(for: id),
                   item.state.isConnected,
                   let url = TunnelStatusFormatter.primaryLocalBrowserURL(for: item.config)
                {
                    NSWorkspace.shared.open(url)
                    return true
                }
            case "e":
                if case let .tunnel(id) = focusedTarget {
                    onEditTunnel(id)
                    return true
                }
            default:
                break
            }
        }

        return false
    }

    private func moveFocus(delta: Int, in targets: [PopoverFocusTarget]) {
        guard !targets.isEmpty else {
            focusedTarget = nil
            return
        }
        guard let current = focusedTarget, let index = targets.firstIndex(of: current) else {
            focusedTarget = delta > 0 ? targets.first : targets.last
            return
        }
        let nextIndex = (index + delta + targets.count) % targets.count
        focusedTarget = targets[nextIndex]
    }

    private func triggerCopy(for id: UUID) {
        guard let item = store.item(for: id),
              TunnelStatusFormatter.primaryCopyableEndpoint(for: item.config) != nil
        else { return }
        copyTriggerID = id
        copyTriggerToken &+= 1
    }
}

private struct PopoverKeyEventMonitor: NSViewRepresentable {
    let isActive: Bool
    let onKeyDown: (NSEvent) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(onKeyDown: onKeyDown)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.attach(view: view, isActive: isActive)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onKeyDown = onKeyDown
        context.coordinator.attach(view: nsView, isActive: isActive)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        var onKeyDown: (NSEvent) -> Bool
        private weak var hostView: NSView?
        private var monitor: Any?

        init(onKeyDown: @escaping (NSEvent) -> Bool) {
            self.onKeyDown = onKeyDown
        }

        func attach(view: NSView, isActive: Bool) {
            hostView = view
            if isActive {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self,
                          let window = self.hostView?.window,
                          event.window === window
                    else { return event }
                    return self.onKeyDown(event) ? nil : event
                }
            } else {
                detach()
            }
        }

        func detach() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

private struct PopoverGroupHeaderRow: View {
    @Environment(Localizer.self) private var localizer

    let section: TunnelGroupSection
    let isCollapsed: Bool
    let isPopoverVisible: Bool
    let isFocused: Bool
    let canDisconnect: Bool
    let onToggleCollapse: () -> Void
    let onToggleGroupActive: (Bool) -> Void

    @State private var isHovered = false

    private var countTextColor: Color {
        if section.isPartiallyActive { return StatusPalette.signalAmber }
        if section.activeOrPendingCount == section.items.count && !section.items.isEmpty {
            return StatusPalette.connectedInk
        }
        return .secondary
    }

    private var countTintOverlay: Color? {
        if section.isPartiallyActive { return StatusPalette.signalAmber.opacity(0.12) }
        if section.activeOrPendingCount == section.items.count && !section.items.isEmpty {
            return StatusPalette.connectedDot.opacity(0.10)
        }
        return nil
    }

    private var countBorderTint: Color? {
        if section.isPartiallyActive { return StatusPalette.signalAmber.opacity(0.32) }
        return nil
    }

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onToggleCollapse) {
                HStack(spacing: 5) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 11)
                    Text(verbatim: section.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: localizer("group.collapse.accessibility", section.name)))

            Text(verbatim: "\(section.activeOrPendingCount)/\(section.items.count)")
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(countTextColor)
                .numericRoll(value: section.activeOrPendingCount, isActive: isPopoverVisible)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .recessedWellSurface(
                    isCapsule: true,
                    tintOverlay: countTintOverlay,
                    borderTint: countBorderTint
                )

            Spacer(minLength: 4)

            Toggle(isOn: Binding(get: { canDisconnect }, set: { onToggleGroupActive($0) })) {
                Text(verbatim: localizer(
                    "group.switch.accessibility",
                    section.name,
                    Int64(section.connectedCount),
                    Int64(section.items.count)
                ))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            .accessibilityLabel(Text(verbatim: localizer(
                "group.switch.accessibility",
                section.name,
                Int64(section.connectedCount),
                Int64(section.items.count)
            )))
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? Color.primary.opacity(0.045) : Color.clear)
        )
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 1.5)
            }
        }
        .onHover { isHovered = $0 }
    }
}

private struct TunnelPopoverCard: View {
    @Environment(Localizer.self) private var localizer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let item: TunnelItem
    let globalConfig: GlobalConfig
    let isPopoverVisible: Bool
    let isFocused: Bool
    let externalCopyToken: UInt64
    let suggestedFreePort: Int?
    let onConnect: () -> Void
    let onDisconnect: () -> Void
    let onEdit: () -> Void
    let onUseSuggestedPort: (Int, Int) -> Void

    @State private var isHovered = false
    @State private var isHoveringPortPill = false
    @State private var isPortPillPressed = false
    @State private var portCopyFeedback = CopyFeedback()

    private var displayName: String {
        TunnelStatusFormatter.displayName(
            name: item.config.name,
            host: item.config.host,
            remotePort: item.config.remotePort,
            localizer: localizer
        )
    }

    private var targetSummary: String { TunnelStatusFormatter.displayTarget(for: item.config) }

    private var primaryCopyEndpoint: String? {
        TunnelStatusFormatter.primaryCopyableEndpoint(for: item.config)
    }

    private var toggleBinding: Binding<Bool> {
        Binding(
            get: { item.state.isRunningOrPending },
            set: { shouldConnect in
                if reduceMotion {
                    shouldConnect ? onConnect() : onDisconnect()
                } else {
                    withAnimation(.spring(duration: 0.20, bounce: 0)) {
                        shouldConnect ? onConnect() : onDisconnect()
                    }
                }
            }
        )
    }

    var body: some View {
        let cardTint: Color? = if case .failed = item.state {
            StatusPalette.faultRed.opacity(isHovered ? 0.11 : 0.075)
        } else {
            nil
        }
        let cardBorderTint: Color? = if case .failed = item.state {
            StatusPalette.faultRed.opacity(0.36)
        } else if item.warning != nil {
            StatusPalette.signalAmber.opacity(0.36)
        } else {
            nil
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                TunnelServiceBadge(
                    serviceKind: TunnelServiceKind(config: item.config),
                    state: item.state,
                    isAnimated: isPopoverVisible
                )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 5) {
                        Text(verbatim: displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if item.state.isConnected,
                           item.config.isQualityProbeEnabled(global: globalConfig),
                           let quality = item.linkQuality
                        {
                            LinkQualityChip(quality: quality, isAnimated: isPopoverVisible)
                        }
                        TunnelLiveTelemetryLabel(state: item.state, isPopoverVisible: isPopoverVisible)
                    }

                    HStack(spacing: 6) {
                        portCopyPill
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
                let busyPort: Int? = if case let .localPortInUse(port, _, _) = failure { port } else { nil }
                inlineNoticeStrip(
                    message: localizer.describe(failure),
                    tint: StatusPalette.faultRed,
                    showRetry: true,
                    busyPort: busyPort,
                    suggestedFreePort: busyPort != nil ? suggestedFreePort : nil
                )
            } else if let warning = item.warning {
                inlineNoticeStrip(
                    message: localizer.describe(warning),
                    tint: StatusPalette.signalAmber,
                    showRetry: false,
                    busyPort: nil,
                    suggestedFreePort: nil
                )
            }
        }
        .padding(10)
        .elevatedCardSurface(
            cornerRadius: 11,
            tintOverlay: cardTint,
            borderTint: cardBorderTint,
            isHovered: isHovered,
            isFocused: isFocused
        )
        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(.easeOut(duration: 0.12)) { isHovered = hovering }
            }
        }
        .onChange(of: externalCopyToken) { _, newValue in
            if newValue > 0 {
                performPortCopy()
            }
        }
        .onDisappear {
            portCopyFeedback.reset()
        }
        .accessibilityAction(named: Text(verbatim: localizer("popover.row.copy_url"))) {
            performPortCopy()
        }
        .accessibilityAction(named: Text(verbatim: localizer("popover.row.open_browser"))) {
            if item.state.isConnected, let url = TunnelStatusFormatter.primaryLocalBrowserURL(for: item.config) {
                NSWorkspace.shared.open(url)
            }
        }
        .contextMenu { cardContextMenu }
    }

    @ViewBuilder
    private var portCopyPill: some View {
        let pill = TunnelStatusFormatter.primaryPortPillText(for: item.config)
        let isCopied = portCopyFeedback.isCopied

        let labelContent = HStack(spacing: 4) {
            if isCopied, let copiedText = portCopyFeedback.copiedText {
                Image(systemName: "checkmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(StatusPalette.connectedInk)
                Text(verbatim: copiedText)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(StatusPalette.connectedInk)
                    .lineLimit(1)
            } else {
                Text(verbatim: pill.primary)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(item.state.isConnected ? Color.primary.opacity(0.88) : Color.primary.opacity(0.66))
                    .lineLimit(1)
                if pill.extraCount > 0 {
                    Text(verbatim: "+\(pill.extraCount)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(item.state.isConnected ? StatusPalette.connectedInk : .secondary)
                        .lineLimit(1)
                }
                if isHoveringPortPill, primaryCopyEndpoint != nil {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2)
        .recessedWellSurface(
            cornerRadius: 5.5,
            tintOverlay: isCopied
                ? StatusPalette.connectedDot.opacity(0.11)
                : (item.state.isConnected ? StatusPalette.connectedDot.opacity(0.05) : nil),
            borderTint: isCopied ? StatusPalette.connectedDot.opacity(0.40) : nil
        )
        .scaleEffect(isPortPillPressed && !reduceMotion ? 0.97 : 1.0)

        if let endpoint = primaryCopyEndpoint {
            Button(action: performPortCopy) { labelContent }
                .buttonStyle(.plain)
                .help(isCopied ? localizer("popover.row.copied") : localizer("popover.row.copy_endpoint.help", endpoint))
                .accessibilityLabel(Text(verbatim: localizer("popover.row.copy_endpoint.help", endpoint)))
                .onHover { hovering in
                    if reduceMotion {
                        isHoveringPortPill = hovering
                    } else {
                        withAnimation(.easeOut(duration: 0.12)) { isHoveringPortPill = hovering }
                    }
                }
        } else {
            labelContent
        }
    }

    private func performPortCopy() {
        guard let endpoint = primaryCopyEndpoint else { return }
        portCopyFeedback.copy(endpoint, resetAfter: .milliseconds(1_200))
        guard !reduceMotion else { return }
        withAnimation(.snappy(duration: 0.08, extraBounce: 0)) {
            isPortPillPressed = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(70))
            withAnimation(.snappy(duration: 0.14, extraBounce: 0)) {
                isPortPillPressed = false
            }
        }
    }

    @ViewBuilder
    private var cardContextMenu: some View {
        Button(action: item.state.isRunningOrPending ? onDisconnect : onConnect) {
            Text(verbatim: localizer(item.state.isRunningOrPending ? "popover.row.disconnect" : "popover.row.connect"))
        }

        let rules = item.config.rules
        if !rules.isEmpty {
            Divider()
            if rules.count == 1, let onlyRule = rules.first {
                singleRuleContextMenuItems(for: onlyRule)
            } else {
                ForEach(rules) { rule in
                    multiRuleContextMenuItems(for: rule)
                }
            }
        }

        Button {
            TunnelStatusFormatter.copyToPasteboard(
                SSHCommandBuilder.displayCommand(for: item.config, global: globalConfig)
            )
        } label: {
            Text(verbatim: localizer("popover.row.copy_ssh"))
        }

        Divider()
        Button(action: onEdit) { Text(verbatim: localizer("popover.row.edit")) }
    }

    @ViewBuilder
    private func singleRuleContextMenuItems(for rule: ForwardRule) -> some View {
        switch rule.kind {
        case let .local(localPort, _, _):
            if let url = rule.localEndpointURL {
                Button { TunnelStatusFormatter.copyToPasteboard(url.absoluteString) } label: {
                    Text(verbatim: localizer("popover.row.copy_url"))
                }
                if item.state.isConnected {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Text(verbatim: localizer("popover.row.open_browser"))
                    }
                }
            } else if localPort > 0 {
                Button { TunnelStatusFormatter.copyToPasteboard("127.0.0.1:\(localPort)") } label: {
                    Text(verbatim: localizer("popover.row.copy_url"))
                }
            }
        case let .dynamic(localPort):
            let socksURL = "socks5h://127.0.0.1:\(localPort)"
            Button { TunnelStatusFormatter.copyToPasteboard(socksURL) } label: {
                Text(verbatim: localizer("popover.row.copy_socks_url"))
            }
            Button { TunnelStatusFormatter.copyToPasteboard("export ALL_PROXY=\"\(socksURL)\"") } label: {
                Text(verbatim: localizer("popover.row.copy_all_proxy"))
            }
        case .remote:
            EmptyView()
        }
    }

    @ViewBuilder
    private func multiRuleContextMenuItems(for rule: ForwardRule) -> some View {
        switch rule.kind {
        case let .local(localPort, _, remotePort):
            if let url = rule.localEndpointURL {
                Button { TunnelStatusFormatter.copyToPasteboard(url.absoluteString) } label: {
                    Text(verbatim: localizer("popover.row.copy_url_port", Int64(localPort), Int64(remotePort)))
                }
                if item.state.isConnected {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Text(verbatim: localizer("popover.row.open_browser_port", Int64(localPort)))
                    }
                }
            }
        case let .dynamic(localPort):
            let socksURL = "socks5h://127.0.0.1:\(localPort)"
            Button { TunnelStatusFormatter.copyToPasteboard(socksURL) } label: {
                Text(verbatim: localizer("popover.row.copy_socks_url_port", Int64(localPort)))
            }
            Button { TunnelStatusFormatter.copyToPasteboard("export ALL_PROXY=\"\(socksURL)\"") } label: {
                Text(verbatim: localizer("popover.row.copy_all_proxy_port", Int64(localPort)))
            }
        case .remote:
            EmptyView()
        }
    }

    private func inlineNoticeStrip(
        message: String,
        tint: Color,
        showRetry: Bool,
        busyPort: Int?,
        suggestedFreePort: Int?
    ) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(verbatim: message)
                .font(.system(size: 11))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            HStack(spacing: 4) {
                if let busyPort, let freePort = suggestedFreePort {
                    Button {
                        onUseSuggestedPort(busyPort, freePort)
                    } label: {
                        Text(verbatim: localizer("popover.row.use_port", Int64(freePort)))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(StatusPalette.connectedInk)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .recessedWellSurface(
                                isCapsule: true,
                                tintOverlay: StatusPalette.connectedDot.opacity(0.12),
                                borderTint: StatusPalette.connectedDot.opacity(0.40)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Button(action: onEdit) {
                    Text(verbatim: localizer("popover.row.edit_short"))
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                if showRetry {
                    Button(action: onConnect) {
                        Text(verbatim: localizer("popover.row.retry"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule(style: .continuous).fill(tint))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .recessedWellSurface(
            cornerRadius: 7,
            tintOverlay: tint.opacity(0.10),
            borderTint: tint.opacity(0.26)
        )
    }
}

private struct TunnelLiveTelemetryLabel: View {
    @Environment(Localizer.self) private var localizer
    let state: TunnelRuntimeState
    let isPopoverVisible: Bool

    private var needsLiveClock: Bool {
        switch state {
        case .connected: true
        case let .reconnecting(_, _, nextRetryAt, waitingForNetwork, _):
            !waitingForNetwork && nextRetryAt != nil
        case .disconnected, .connecting, .disconnecting, .failed:
            false
        }
    }

    var body: some View {
        if needsLiveClock {
            LiveTickView(isActive: isPopoverVisible) { now in
                telemetryText(at: now)
            }
        } else {
            telemetryText(at: .now)
        }
    }

    @ViewBuilder
    private func telemetryText(at now: Date) -> some View {
        if let telemetry = TunnelStatusFormatter.liveTelemetry(for: state, now: now, localizer: localizer) {
            Text(verbatim: telemetry)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(state.isPending ? StatusPalette.signalAmber : .secondary)
                .numericRoll(value: telemetry, isActive: isPopoverVisible)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}

private struct LinkQualityChip: View {
    @Environment(Localizer.self) private var localizer
    let quality: TunnelLinkQualitySnapshot
    var isAnimated = true

    var body: some View {
        let roundedRTT = quality.latestRTTMilliseconds.map { Int($0.rounded()) }
        HStack(spacing: 3.5) {
            LinkSignalBarsView(grade: quality.grade, filledBars: quality.filledBarCount)
            if quality.grade == .icmpBlocked {
                Text(verbatim: "—").foregroundStyle(.secondary)
            } else {
                if let roundedRTT {
                    Text(verbatim: "\(roundedRTT) ms")
                        .foregroundStyle(Color.primary.opacity(0.84))
                        .numericRoll(value: roundedRTT, isActive: isAnimated)
                }
                if quality.rollingPacketLossPercent >= 1.0 {
                    if roundedRTT != nil { Text(verbatim: "·").foregroundStyle(.tertiary) }
                    Text(verbatim: localizer("quality.loss_short", Int64(quality.rollingPacketLossPercent.rounded())))
                        .foregroundStyle(StatusPalette.faultRed)
                }
            }
        }
        .font(.system(size: 10, weight: .medium).monospacedDigit())
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 5.5)
        .padding(.vertical, 1.5)
        .recessedWellSurface(cornerRadius: 5, borderTint: borderTint)
        .help(quality.grade == .icmpBlocked ? localizer("quality.icmp_blocked.help") : "")
    }

    private var borderTint: Color? {
        switch quality.grade {
        case .fair: StatusPalette.signalAmber.opacity(0.36)
        case .poor: StatusPalette.faultRed.opacity(0.40)
        case .good, .icmpBlocked: nil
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
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered && !isDisabled ? Color.primary.opacity(0.1) : Color.clear)
                )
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
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered && !isDisabled ? Color.primary.opacity(0.08) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
    }
}
