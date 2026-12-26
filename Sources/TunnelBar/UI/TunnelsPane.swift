import AppKit
import SwiftUI

enum SSHImportSheetTab: String, CaseIterable, Identifiable, Sendable {
    case pasteCommand
    case sshConfig

    var id: String { rawValue }
}

private struct SSHImportSheetPresentation: Identifiable {
    let id = UUID()
    let initialTab: SSHImportSheetTab
    let applyToActiveDraft: Bool
}

enum SidebarDragPayload: Equatable, Sendable {
    case tunnel(UUID)
    case group(String)
}

enum SidebarDropTarget: Equatable, Sendable {
    case tunnel(UUID, TunnelDropEdge)
    case groupSectionEdge(String, TunnelDropEdge)
    case groupHeaderMember(String)
}

struct SidebarDragRowLayout: Equatable, Sendable {
    let id: UUID
    let groupName: String
    let frame: CGRect
}

struct SidebarDragSectionLayout: Equatable, Sendable {
    let name: String
    let isNamedGroup: Bool
    let isCollapsed: Bool
    let headerFrame: CGRect?
    let sectionFrame: CGRect
    let rows: [SidebarDragRowLayout]
}

enum SidebarDropResolver {
    static func resolve(
        payload: SidebarDragPayload,
        pointerY: CGFloat,
        sections: [SidebarDragSectionLayout]
    ) -> SidebarDropTarget? {
        switch payload {
        case let .tunnel(draggedID):
            resolveTunnelDrop(draggedID: draggedID, pointerY: pointerY, sections: sections)
        case let .group(sourceGroup):
            resolveGroupDrop(sourceGroup: sourceGroup, pointerY: pointerY, sections: sections)
        }
    }

    private static func resolveTunnelDrop(
        draggedID: UUID,
        pointerY: CGFloat,
        sections: [SidebarDragSectionLayout]
    ) -> SidebarDropTarget? {
        let visibleRows = sections.flatMap(\.rows)
        guard let dragIndex = visibleRows.firstIndex(where: { $0.id == draggedID }) else { return nil }
        let draggedGroup = visibleRows[dragIndex].groupName

        // 1. Direct hit on a named group header.
        for section in sections where section.isNamedGroup {
            guard let headerFrame = section.headerFrame,
                  pointerY >= headerFrame.minY,
                  pointerY <= headerFrame.maxY
            else { continue }

            if section.name != draggedGroup {
                return .groupHeaderMember(section.name)
            }
            if let firstRow = section.rows.first, firstRow.id != draggedID {
                return .tunnel(firstRow.id, .before)
            }
            return nil
        }

        // 2. Above the first visible row.
        if let firstRow = visibleRows.first, pointerY < firstRow.frame.minY {
            if firstRow.id == draggedID { return nil }
            return .tunnel(firstRow.id, .before)
        }

        // 3. Below the last visible row (handle a trailing collapsed group header first).
        if let lastRow = visibleRows.last, pointerY > lastRow.frame.maxY {
            if let lastSection = sections.last,
               lastSection.isNamedGroup,
               lastSection.isCollapsed,
               let headerFrame = lastSection.headerFrame,
               pointerY > headerFrame.maxY,
               lastSection.name != draggedGroup
            {
                return .groupHeaderMember(lastSection.name)
            }
            if lastRow.id == draggedID { return nil }
            return .tunnel(lastRow.id, .after)
        }

        // 4. Directly inside a visible row.
        for (index, row) in visibleRows.enumerated() {
            guard pointerY >= row.frame.minY && pointerY <= row.frame.maxY else { continue }
            if row.id == draggedID { return nil }

            if row.groupName == draggedGroup {
                if index == dragIndex + 1 {
                    let threshold = row.frame.minY + row.frame.height * 0.25
                    return pointerY >= threshold ? .tunnel(row.id, .after) : nil
                }
                if index == dragIndex - 1 {
                    let threshold = row.frame.maxY - row.frame.height * 0.25
                    return pointerY <= threshold ? .tunnel(row.id, .before) : nil
                }
            }

            let edge: TunnelDropEdge = pointerY < row.frame.midY ? .before : .after
            return .tunnel(row.id, edge)
        }

        // 5. Inside the vertical gap between two visible rows.
        for index in 0..<(visibleRows.count - 1) {
            let upper = visibleRows[index]
            let lower = visibleRows[index + 1]
            guard pointerY > upper.frame.maxY && pointerY < lower.frame.minY else { continue }
            if upper.id == draggedID || lower.id == draggedID {
                return nil
            }
            if upper.groupName == lower.groupName {
                return .tunnel(lower.id, .before)
            }
            return .tunnel(upper.id, .after)
        }

        return nil
    }

    private static func resolveGroupDrop(
        sourceGroup: String,
        pointerY: CGFloat,
        sections: [SidebarDragSectionLayout]
    ) -> SidebarDropTarget? {
        let namedSections = sections.filter(\.isNamedGroup)
        guard namedSections.count >= 2,
              let sourceIndex = namedSections.firstIndex(where: { $0.name == sourceGroup })
        else { return nil }

        if pointerY < namedSections[0].sectionFrame.minY {
            return sourceIndex == 0 ? nil : .groupSectionEdge(namedSections[0].name, .before)
        }
        if let last = namedSections.last, pointerY > last.sectionFrame.maxY {
            return sourceIndex == namedSections.count - 1 ? nil : .groupSectionEdge(last.name, .after)
        }

        for (index, target) in namedSections.enumerated() {
            guard pointerY >= target.sectionFrame.minY && pointerY <= target.sectionFrame.maxY else { continue }
            if index == sourceIndex { return nil }
            let threshold = min(target.headerFrame?.height ?? target.sectionFrame.height, target.sectionFrame.height) * 0.25
            if index == sourceIndex + 1 {
                return pointerY >= target.sectionFrame.minY + threshold ? .groupSectionEdge(target.name, .after) : nil
            }
            if index == sourceIndex - 1 {
                return pointerY <= target.sectionFrame.maxY - threshold ? .groupSectionEdge(target.name, .before) : nil
            }
            let edge: TunnelDropEdge = pointerY < target.sectionFrame.midY ? .before : .after
            return .groupSectionEdge(target.name, edge)
        }

        for index in 0..<(namedSections.count - 1) {
            let upper = namedSections[index]
            let lower = namedSections[index + 1]
            guard pointerY > upper.sectionFrame.maxY && pointerY < lower.sectionFrame.minY else { continue }
            if index == sourceIndex || index + 1 == sourceIndex { return nil }
            return .groupSectionEdge(lower.name, .before)
        }

        return nil
    }
}

private enum SidebarLayoutItemKey: Hashable, Sendable {
    case tunnel(UUID)
    case groupHeader(String)
    case groupSection(String)
}

private struct SidebarLayoutFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [SidebarLayoutItemKey: CGRect] = [:]

    static func reduce(
        value: inout [SidebarLayoutItemKey: CGRect],
        nextValue: () -> [SidebarLayoutItemKey: CGRect]
    ) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct TunnelsPane: View {
    private static let sidebarCoordinateSpaceName = "TunnelBarSidebarDragSpace"

    @Environment(Localizer.self) private var localizer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let workspaceModel: TunnelWorkspaceModel
    @State private var pendingDeleteID: UUID?
    @State private var importSheet: SSHImportSheetPresentation?
    @State private var sidebarFilter = ""
    @State private var draggedPayload: SidebarDragPayload?
    @State private var dragTranslationY: CGFloat = 0
    @State private var dropTarget: SidebarDropTarget?
    @State private var layoutFrames: [SidebarLayoutItemKey: CGRect] = [:]
    @State private var suppressNextClick = false

    private var store: TunnelStore { workspaceModel.store }
    private var configStore: ConfigStore { workspaceModel.configStore }
    private var hasActiveFilter: Bool { !sidebarFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var isDragEnabled: Bool { !configStore.isReadOnly && !hasActiveFilter }
    private var canDragTunnels: Bool { isDragEnabled && store.items.count >= 2 }

    private var pendingDeleteName: String {
        guard let id = pendingDeleteID, let item = store.item(for: id) else { return localizer("tunnel.untitled") }
        return TunnelStatusFormatter.displayName(
            name: item.config.name,
            host: item.config.host,
            remotePort: item.config.remotePort,
            localizer: localizer
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 228)
            Divider()
            inspector.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { workspaceModel.ensureValidSelection() }
        .sheet(item: $importSheet) { presentation in
            SSHImportSheet(initialTab: presentation.initialTab) { importedConfig in
                if presentation.applyToActiveDraft {
                    workspaceModel.applyImport(importedConfig)
                } else {
                    workspaceModel.stageImportedTunnel(importedConfig)
                }
            }
            .environment(localizer)
        }
        .alert(
            Text(verbatim: localizer("tunnels.delete_confirm.title", pendingDeleteName)),
            isPresented: Binding(get: { pendingDeleteID != nil }, set: { if !$0 { pendingDeleteID = nil } })
        ) {
            Button(role: .cancel) { pendingDeleteID = nil } label: { Text(verbatim: localizer("banner.cancel")) }
            Button(role: .destructive) {
                if let id = pendingDeleteID { workspaceModel.deleteTunnel(id: id) }
                pendingDeleteID = nil
            } label: {
                Text(verbatim: localizer("tunnels.delete_confirm.confirm"))
            }
        } message: {
            Text(verbatim: localizer("tunnels.delete_confirm.message"))
        }
    }

    private var sidebar: some View {
        let sections = TunnelListGrouping.sections(from: store.items, query: sidebarFilter)

        return VStack(spacing: 0) {
            if store.items.count > MenuBarPopoverView.inlineCardLimit || !sidebarFilter.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField(
                        "",
                        text: $sidebarFilter,
                        prompt: Text(verbatim: localizer("tunnels.sidebar.search_placeholder")).foregroundStyle(.tertiary)
                    )
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    if !sidebarFilter.isEmpty {
                        Button { sidebarFilter = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(localizer("popover.search.clear"))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .recessedWellSurface(cornerRadius: 6.5)
                .padding(.horizontal, 8)
                .padding(.top, 8)
                .padding(.bottom, 4)
            }

            ScrollView(.vertical) {
                let namedGroupCount = sections.filter(\.isNamedGroup).count
                let canDragGroups = isDragEnabled && namedGroupCount >= 2

                VStack(spacing: 3) {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
                        if section.isNamedGroup {
                            let isCollapsed = !hasActiveFilter && workspaceModel.isGroupCollapsed(section.name)
                            let isGroupBeingDragged = draggedPayload == .group(section.name)
                            let isGroupMemberHighlight = dropTarget == .groupHeaderMember(section.name)
                            let groupDropEdge: TunnelDropEdge? = {
                                if case let .groupSectionEdge(name, edge) = dropTarget, name == section.name {
                                    return edge
                                }
                                return nil
                            }()

                            VStack(spacing: 3) {
                                SidebarGroupHeaderRow(
                                    section: section,
                                    isCollapsed: isCollapsed,
                                    isWindowVisible: workspaceModel.isSettingsWindowVisible,
                                    isDropHighlighted: isGroupMemberHighlight,
                                    suppressHover: draggedPayload != nil,
                                    canConnect: store.canConnectGroup(section.name),
                                    canDisconnect: store.canDisconnectGroup(section.name),
                                    onToggleCollapse: {
                                        consumeClickIfAllowed {
                                            if reduceMotion {
                                                workspaceModel.toggleGroupCollapsed(section.name)
                                            } else {
                                                withAnimation(.spring(duration: 0.20, bounce: 0)) {
                                                    workspaceModel.toggleGroupCollapsed(section.name)
                                                }
                                            }
                                        }
                                    },
                                    onConnectGroup: { store.connectGroup(section.name) },
                                    onDisconnectGroup: { store.disconnectGroup(section.name) }
                                )
                                .opacity(isGroupBeingDragged ? 0.30 : 1.0)
                                .background(frameReporter(for: .groupHeader(section.name)))
                                .simultaneousGesture(
                                    sidebarDragGesture(for: .group(section.name), isAllowed: canDragGroups),
                                    including: canDragGroups ? .all : .subviews
                                )

                                if !isCollapsed {
                                    ForEach(section.items) { item in
                                        sidebarRow(for: item, isParentGroupBeingDragged: isGroupBeingDragged)
                                    }
                                }
                            }
                            .background(frameReporter(for: .groupSection(section.name)))
                            .overlay(alignment: .top) {
                                if groupDropEdge == .before {
                                    SidebarDropInsertionLine().offset(y: -2.5)
                                }
                            }
                            .overlay(alignment: .bottom) {
                                if groupDropEdge == .after {
                                    SidebarDropInsertionLine().offset(y: 2.5)
                                }
                            }
                            .padding(.top, sectionIndex == 0 ? 0 : 6)
                        } else {
                            ForEach(section.items) { item in
                                sidebarRow(for: item, isParentGroupBeingDragged: false)
                            }
                        }
                    }

                    if let staged = workspaceModel.stagedNewDraft {
                        let stagedName = (staged.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && staged.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            ? localizer("tunnels.new_default_name")
                            : TunnelStatusFormatter.displayName(
                                name: staged.name,
                                host: staged.host,
                                remotePort: staged.primaryRemotePort,
                                localizer: localizer
                            )

                        SidebarRowChrome(
                            title: stagedName,
                            subtitle: sidebarSubtitle(rules: staged.rules, host: staged.host),
                            isSelected: workspaceModel.selectedTunnelID == staged.id,
                            showsDirtyDot: true,
                            suppressHover: draggedPayload != nil,
                            onSelect: { workspaceModel.selectTunnel(id: staged.id) },
                            icon: {
                                Circle()
                                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                                    .frame(width: 9, height: 9)
                                    .frame(width: 12, height: 12)
                            },
                            menu: {
                                Button(role: .destructive) { workspaceModel.discardStagedNewTunnel() } label: {
                                    Text(verbatim: localizer("banner.cancel"))
                                }
                            }
                        )
                    }
                }
                .padding(8)
                .coordinateSpace(name: Self.sidebarCoordinateSpaceName)
                .onPreferenceChange(SidebarLayoutFramesPreferenceKey.self) { layoutFrames = $0 }
                .overlay(alignment: .topLeading) {
                    dragGhostOverlay(sections: sections)
                }
            }

            Divider().opacity(0.6)
            sidebarFooter
        }
        .background(VisualEffectView(material: .sidebar, blendingMode: .behindWindow))
        .onChange(of: isDragEnabled) { _, enabled in
            if !enabled { endDrag() }
        }
        .onChange(of: workspaceModel.isSettingsWindowVisible) { _, visible in
            if !visible { endDrag() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            endDrag()
        }
        .onDisappear { endDrag() }
    }

    private func frameReporter(for key: SidebarLayoutItemKey) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: SidebarLayoutFramesPreferenceKey.self,
                value: [key: proxy.frame(in: .named(Self.sidebarCoordinateSpaceName))]
            )
        }
    }

    private func consumeClickIfAllowed(_ action: () -> Void) {
        if suppressNextClick {
            suppressNextClick = false
            return
        }
        action()
    }

    private func currentLayoutSections() -> [SidebarDragSectionLayout] {
        let sections = TunnelListGrouping.sections(from: store.items, query: sidebarFilter)
        return sections.compactMap { section in
            let isCollapsed = section.isNamedGroup && !hasActiveFilter && workspaceModel.isGroupCollapsed(section.name)
            let headerFrame = section.isNamedGroup ? layoutFrames[.groupHeader(section.name)] : nil
            let visibleItems = isCollapsed ? [] : section.items
            let rows = visibleItems.compactMap { item -> SidebarDragRowLayout? in
                guard let frame = layoutFrames[.tunnel(item.id)] else { return nil }
                return SidebarDragRowLayout(id: item.id, groupName: section.name, frame: frame)
            }
            let computedSectionFrame: CGRect? = {
                if section.isNamedGroup, let stored = layoutFrames[.groupSection(section.name)] {
                    return stored
                }
                var frames: [CGRect] = []
                if let headerFrame { frames.append(headerFrame) }
                frames.append(contentsOf: rows.map(\.frame))
                guard var unionRect = frames.first else { return nil }
                for rect in frames.dropFirst() {
                    unionRect = unionRect.union(rect)
                }
                return unionRect
            }()
            guard let sectionFrame = computedSectionFrame else { return nil }
            return SidebarDragSectionLayout(
                name: section.name,
                isNamedGroup: section.isNamedGroup,
                isCollapsed: isCollapsed,
                headerFrame: headerFrame,
                sectionFrame: sectionFrame,
                rows: rows
            )
        }
    }

    private func sidebarDragGesture(for payload: SidebarDragPayload, isAllowed: Bool) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.sidebarCoordinateSpaceName))
            .onChanged { value in
                guard isAllowed else { return }
                if draggedPayload == nil {
                    draggedPayload = payload
                    suppressNextClick = true
                }
                guard draggedPayload == payload else { return }
                dragTranslationY = value.translation.height
                dropTarget = SidebarDropResolver.resolve(
                    payload: payload,
                    pointerY: value.location.y,
                    sections: currentLayoutSections()
                )
            }
            .onEnded { value in
                guard isAllowed, draggedPayload == payload else {
                    endDrag()
                    return
                }
                let finalTarget = SidebarDropResolver.resolve(
                    payload: payload,
                    pointerY: value.location.y,
                    sections: currentLayoutSections()
                ) ?? dropTarget
                if let finalTarget {
                    commitDrop(payload: payload, target: finalTarget)
                }
                endDrag()
                DispatchQueue.main.async {
                    suppressNextClick = false
                }
            }
    }

    private func commitDrop(payload: SidebarDragPayload, target: SidebarDropTarget) {
        performReorderMutation {
            switch (payload, target) {
            case let (.tunnel(draggedID), .tunnel(targetID, edge)):
                _ = workspaceModel.moveTunnel(id: draggedID, relativeTo: targetID, edge: edge)
            case let (.tunnel(draggedID), .groupHeaderMember(groupName)):
                _ = workspaceModel.moveTunnel(id: draggedID, toGroup: groupName)
            case let (.group(sourceGroup), .groupSectionEdge(targetGroup, edge)):
                _ = workspaceModel.moveGroup(named: sourceGroup, relativeTo: targetGroup, edge: edge)
            default:
                break
            }
        }
    }

    private func endDrag() {
        draggedPayload = nil
        dragTranslationY = 0
        dropTarget = nil
    }

    private func performReorderMutation(_ mutation: () -> Void) {
        if reduceMotion {
            mutation()
        } else {
            withAnimation(.spring(duration: 0.22, bounce: 0)) {
                mutation()
            }
        }
    }

    @ViewBuilder
    private func dragGhostOverlay(sections: [TunnelGroupSection]) -> some View {
        if let payload = draggedPayload {
            let minY = (layoutFrames.values.map(\.minY).min() ?? 8) - 4
            let maxContentY = (layoutFrames.values.map(\.maxY).max() ?? 8) + 4

            switch payload {
            case let .tunnel(id):
                if let item = store.item(for: id), let originFrame = layoutFrames[.tunnel(id)] {
                    let clampedY = min(max(originFrame.minY + dragTranslationY, minY), max(minY, maxContentY - originFrame.height))
                    let draft = workspaceModel.drafts[item.id]
                    let displayName = TunnelStatusFormatter.displayName(
                        name: draft?.name ?? item.config.name,
                        host: draft?.host ?? item.config.host,
                        remotePort: draft?.primaryRemotePort ?? item.config.remotePort,
                        localizer: localizer
                    )
                    let subtitle = draft.map { sidebarSubtitle(rules: $0.rules, host: $0.host) }
                        ?? sidebarSubtitle(config: item.config)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            StatusGlyph(state: item.state, isAnimated: false, size: 12)
                            Text(verbatim: displayName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if workspaceModel.isDirty(id: item.id) {
                                Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                            }
                        }
                        Text(verbatim: subtitle)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.leading, 19)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .frame(width: originFrame.width, height: originFrame.height, alignment: .leading)
                    .elevatedCardSurface(
                        cornerRadius: 7,
                        tintOverlay: Color.accentColor.opacity(0.10),
                        borderTint: Color.accentColor.opacity(0.45),
                        isHovered: true
                    )
                    .shadow(color: Color.black.opacity(0.16), radius: 10, x: 0, y: 4)
                    .scaleEffect(reduceMotion ? 1.0 : 1.015)
                    .opacity(0.95)
                    .offset(x: originFrame.minX, y: clampedY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            case let .group(groupName):
                if let section = sections.first(where: { $0.isNamedGroup && $0.name == groupName }),
                   let originFrame = layoutFrames[.groupHeader(groupName)]
                {
                    let isCollapsed = !hasActiveFilter && workspaceModel.isGroupCollapsed(groupName)
                    let clampedY = min(max(originFrame.minY + dragTranslationY, minY), max(minY, maxContentY - originFrame.height))

                    HStack(spacing: 5) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                        Text(verbatim: section.name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(verbatim: "\(section.activeOrPendingCount)/\(section.items.count)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .recessedWellSurface(isCapsule: true)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(width: originFrame.width, height: originFrame.height, alignment: .leading)
                    .elevatedCardSurface(
                        cornerRadius: 6,
                        tintOverlay: Color.accentColor.opacity(0.10),
                        borderTint: Color.accentColor.opacity(0.45),
                        isHovered: true
                    )
                    .shadow(color: Color.black.opacity(0.16), radius: 10, x: 0, y: 4)
                    .scaleEffect(reduceMotion ? 1.0 : 1.015)
                    .opacity(0.95)
                    .offset(x: originFrame.minX, y: clampedY)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private func sidebarRow(for item: TunnelItem, isParentGroupBeingDragged: Bool) -> some View {
        let draft = workspaceModel.drafts[item.id]
        let displayName = TunnelStatusFormatter.displayName(
            name: draft?.name ?? item.config.name,
            host: draft?.host ?? item.config.host,
            remotePort: draft?.primaryRemotePort ?? item.config.remotePort,
            localizer: localizer
        )
        let subtitle = draft.map { sidebarSubtitle(rules: $0.rules, host: $0.host) }
            ?? sidebarSubtitle(config: item.config)
        let isBeingDragged = draggedPayload == .tunnel(item.id)
        let rowDropEdge: TunnelDropEdge? = {
            if case let .tunnel(targetID, edge) = dropTarget, targetID == item.id {
                return edge
            }
            return nil
        }()

        return SidebarRowChrome(
            title: displayName,
            subtitle: subtitle,
            isSelected: workspaceModel.selectedTunnelID == item.id,
            showsDirtyDot: workspaceModel.isDirty(id: item.id),
            suppressHover: draggedPayload != nil,
            onSelect: { consumeClickIfAllowed { workspaceModel.selectTunnel(id: item.id) } },
            icon: { StatusGlyph(state: item.state, isAnimated: workspaceModel.isSettingsWindowVisible, size: 12) },
            menu: {
                Button { store.toggle(id: item.id) } label: {
                    Text(verbatim: localizer(item.state.isRunningOrPending ? "popover.row.disconnect" : "popover.row.connect"))
                }
                Divider()
                Button {
                    let sourceName = TunnelStatusFormatter.displayName(
                        name: item.config.name,
                        host: item.config.host,
                        remotePort: item.config.remotePort,
                        localizer: localizer
                    )
                    workspaceModel.duplicateTunnel(id: item.id, copiedName: localizer("tunnels.copy_suffix", sourceName))
                } label: {
                    Text(verbatim: localizer("tunnels.duplicate"))
                }
                .disabled(configStore.isReadOnly)
                Button {
                    TunnelStatusFormatter.copyToPasteboard(
                        SSHCommandBuilder.displayCommand(for: item.config, global: configStore.config.global)
                    )
                } label: {
                    Text(verbatim: localizer("popover.row.copy_ssh"))
                }
                Divider()
                Button(role: .destructive) { pendingDeleteID = item.id } label: {
                    Text(verbatim: localizer("tunnels.delete_short"))
                }
                .disabled(configStore.isReadOnly)
            }
        )
        .opacity(isBeingDragged ? 0.30 : (isParentGroupBeingDragged ? 0.55 : 1.0))
        .background(frameReporter(for: .tunnel(item.id)))
        .overlay(alignment: .top) {
            if rowDropEdge == .before {
                SidebarDropInsertionLine().offset(y: -2.5)
            }
        }
        .overlay(alignment: .bottom) {
            if rowDropEdge == .after {
                SidebarDropInsertionLine().offset(y: 2.5)
            }
        }
        .simultaneousGesture(
            sidebarDragGesture(for: .tunnel(item.id), isAllowed: canDragTunnels),
            including: canDragTunnels ? .all : .subviews
        )
    }

    private var sidebarFooter: some View {
        HStack(spacing: 6) {
            Button { workspaceModel.stageNewTunnel() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    Text(verbatim: localizer("tunnels.add_short")).font(.system(size: 12, weight: .medium))
                }
                .frame(maxWidth: .infinity, minHeight: 26)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(configStore.isReadOnly)
            .help(localizer("tunnels.add"))

            Button {
                importSheet = SSHImportSheetPresentation(initialTab: .pasteCommand, applyToActiveDraft: false)
            } label: {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 11.5))
                    .frame(width: 28, height: 26)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(configStore.isReadOnly)
            .help(localizer("tunnels.import.button_help"))

            Button {
                guard let id = workspaceModel.selectedTunnelID else { return }
                if workspaceModel.stagedNewDraft?.id == id { workspaceModel.discardStagedNewTunnel() }
                else { pendingDeleteID = id }
            } label: {
                Image(systemName: "trash").font(.system(size: 11.5)).frame(width: 28, height: 26)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(workspaceModel.selectedTunnelID == nil || configStore.isReadOnly)
            .help(localizer("tunnels.delete"))
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var inspector: some View {
        if let selectedID = workspaceModel.selectedTunnelID, workspaceModel.draft(for: selectedID) != nil {
            TunnelEditView(
                workspaceModel: workspaceModel,
                tunnelID: selectedID,
                onOpenImportSheet: { tab in
                    importSheet = SSHImportSheetPresentation(initialTab: tab, applyToActiveDraft: true)
                }
            )
            .id(selectedID)
        } else if store.items.isEmpty && workspaceModel.stagedNewDraft == nil {
            VStack(spacing: 12) {
                Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 32, weight: .light)).foregroundStyle(.tertiary)
                Text(verbatim: localizer("tunnels.empty.title")).font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button { workspaceModel.stageNewTunnel() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                            Text(verbatim: localizer("tunnels.add"))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(configStore.isReadOnly)

                    Button {
                        importSheet = SSHImportSheetPresentation(initialTab: .pasteCommand, applyToActiveDraft: false)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.down").font(.system(size: 11, weight: .semibold))
                            Text(verbatim: localizer("tunnels.import.button"))
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(configStore.isReadOnly)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text(verbatim: localizer("tunnels.select_prompt"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sidebarSubtitle(config: TunnelConfig) -> String {
        sidebarSubtitle(rules: config.rules.map(ForwardRuleDraft.init(from:)), host: config.host)
    }

    private func sidebarSubtitle(rules: [ForwardRuleDraft], host: String) -> String {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let primarySummary: String
        if let first = rules.first {
            let localText = first.localPortText.isEmpty ? "—" : first.localPortText
            switch first.kind {
            case .local:
                let remoteText = first.remotePortText.isEmpty ? "—" : first.remotePortText
                primarySummary = ":\(localText) → \(remoteText)"
            case .dynamic:
                primarySummary = "SOCKS5 :\(localText)"
            }
        } else {
            primarySummary = ":— → —"
        }
        let portsSummary = rules.count > 1 ? "\(primarySummary) (+\(rules.count - 1))" : primarySummary
        return trimmedHost.isEmpty ? portsSummary : "\(portsSummary) · \(trimmedHost)"
    }
}

private struct SidebarGroupHeaderRow: View {
    @Environment(Localizer.self) private var localizer

    let section: TunnelGroupSection
    let isCollapsed: Bool
    var isWindowVisible = true
    var isDropHighlighted = false
    var suppressHover = false
    let canConnect: Bool
    let canDisconnect: Bool
    let onToggleCollapse: () -> Void
    let onConnectGroup: () -> Void
    let onDisconnectGroup: () -> Void

    @State private var isHovered = false

    private var countTextColor: Color {
        if section.isPartiallyActive { return StatusPalette.signalAmber }
        if section.activeOrPendingCount == section.items.count && !section.items.isEmpty {
            return StatusPalette.connectedInk
        }
        return .secondary
    }

    var body: some View {
        Button(action: onToggleCollapse) {
            HStack(spacing: 5) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
                Text(verbatim: section.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: "\(section.activeOrPendingCount)/\(section.items.count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(countTextColor)
                    .numericRoll(value: section.activeOrPendingCount, isActive: isWindowVisible)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .recessedWellSurface(
                        isCapsule: true,
                        tintOverlay: section.isPartiallyActive
                            ? StatusPalette.signalAmber.opacity(0.11)
                            : (section.activeOrPendingCount == section.items.count && !section.items.isEmpty
                                ? StatusPalette.connectedDot.opacity(0.09) : nil)
                    )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        isDropHighlighted
                            ? Color.accentColor.opacity(0.14)
                            : (!suppressHover && isHovered ? Color.primary.opacity(0.05) : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isDropHighlighted ? Color.accentColor.opacity(0.45) : Color.clear,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: localizer("group.collapse.accessibility", section.name)))
        .onHover { isHovered = $0 }
        .contextMenu {
            Button(action: onConnectGroup) {
                Text(verbatim: localizer("menu.group.connect"))
            }
            .disabled(!canConnect)
            Button(action: onDisconnectGroup) {
                Text(verbatim: localizer("menu.group.disconnect"))
            }
            .disabled(!canDisconnect)
        }
    }
}

private struct SidebarDropInsertionLine: View {
    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .fill(Color.accentColor)
                .frame(width: 5, height: 5)
            Rectangle()
                .fill(Color.accentColor)
                .frame(height: 2)
        }
        .padding(.horizontal, 4)
        .allowsHitTesting(false)
    }
}

private struct SidebarRowChrome<Icon: View, MenuContent: View>: View {
    let title: String
    let subtitle: String
    let isSelected: Bool
    let showsDirtyDot: Bool
    var suppressHover = false
    let onSelect: () -> Void
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let menu: () -> MenuContent

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    icon()
                    Text(verbatim: title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if showsDirtyDot { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
                }
                Text(verbatim: subtitle)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 19)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.18) : (!suppressHover && isHovered ? Color.primary.opacity(0.06) : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu(menuItems: menu)
    }
}

private struct SSHImportSheet: View {
    @Environment(Localizer.self) private var localizer
    @Environment(\.dismiss) private var dismiss

    let initialTab: SSHImportSheetTab
    let onImport: (TunnelConfig) -> Void

    @State private var selectedTab: SSHImportSheetTab
    @State private var commandText = ""
    @State private var aliases: [String] = []
    @State private var hasLoadedAliases = false
    @State private var aliasSearch = ""
    @State private var selectedAlias: String?
    @State private var resolvedPreview: ResolvedSSHHostPreview?
    @State private var isResolvingAlias = false
    @State private var aliasResolveFailed = false
    @State private var useAliasForImport = true
    @State private var resolveTask: Task<Void, Never>?

    init(initialTab: SSHImportSheetTab, onImport: @escaping (TunnelConfig) -> Void) {
        self.initialTab = initialTab
        self.onImport = onImport
        self._selectedTab = State(initialValue: initialTab)
    }

    private var parsedCommandResult: Result<ParsedSSHImport, SSHImportError>? {
        let trimmed = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return SSHConfigImporter.parseCommand(trimmed)
    }

    private var filteredAliases: [String] {
        let query = aliasSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return aliases }
        return aliases.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var canConfirmImport: Bool {
        switch selectedTab {
        case .pasteCommand:
            if case .success = parsedCommandResult { return true }
            return false
        case .sshConfig:
            return resolvedPreview != nil && !isResolvingAlias
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack {
                    Text(verbatim: localizer("tunnels.import.sheet.title"))
                        .font(.system(size: 14.5, weight: .semibold))
                    Spacer(minLength: 8)
                }

                Picker("", selection: $selectedTab) {
                    Text(verbatim: localizer("tunnels.import.tab.paste")).tag(SSHImportSheetTab.pasteCommand)
                    Text(verbatim: localizer("tunnels.import.tab.ssh_config")).tag(SSHImportSheetTab.sshConfig)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider().opacity(0.6)

            Group {
                switch selectedTab {
                case .pasteCommand:
                    pasteCommandTab
                case .sshConfig:
                    sshConfigTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.6)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button { dismiss() } label: { Text(verbatim: localizer("banner.cancel")) }
                    .keyboardShortcut(.cancelAction)
                Button { confirmImport() } label: { Text(verbatim: localizer("tunnels.import.confirm")) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canConfirmImport)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 540, height: 430)
        .onAppear {
            if selectedTab == .sshConfig {
                loadAliasesIfNeeded()
            }
        }
        .onChange(of: selectedTab) { _, tab in
            if tab == .sshConfig {
                loadAliasesIfNeeded()
            }
        }
        .onDisappear {
            resolveTask?.cancel()
            resolveTask = nil
        }
    }

    private var pasteCommandTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(verbatim: localizer("tunnels.import.paste.label"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button {
                    if let pasted = NSPasteboard.general.string(forType: .string) {
                        commandText = pasted
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.on.clipboard").font(.system(size: 11, weight: .medium))
                        Text(verbatim: localizer("tunnels.import.paste.from_clipboard"))
                    }
                }
                .controlSize(.small)
            }

            TextField(
                "",
                text: $commandText,
                prompt: Text(verbatim: localizer("tunnels.import.paste.placeholder")).foregroundStyle(.tertiary),
                axis: .vertical
            )
            .font(.system(size: 12, design: .monospaced))
            .textFieldStyle(.roundedBorder)
            .lineLimit(3...5)

            if let parsedCommandResult {
                switch parsedCommandResult {
                case let .success(parsed):
                    parsedCommandPreview(parsed)
                case let .failure(error):
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Color(nsColor: .systemRed))
                        Text(verbatim: localizer.describe(error))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color(nsColor: .systemRed))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .recessedWellSurface(
                        cornerRadius: 8,
                        tintOverlay: StatusPalette.faultRed.opacity(0.09),
                        borderTint: StatusPalette.faultRed.opacity(0.28)
                    )
                }
            }

            Spacer(minLength: 0)
        }
        .padding(18)
    }

    private func parsedCommandPreview(_ parsed: ParsedSSHImport) -> some View {
        let target = TunnelStatusFormatter.displayTarget(for: parsed.toTunnelConfig())
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(StatusPalette.connectedInk)
                Text(verbatim: target)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
                if !parsed.sshKeyPath.isEmpty {
                    Text(verbatim: "· \(parsed.sshKeyPath)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(parsed.rules) { rule in
                        rulePreviewRow(rule)
                    }
                }
            }
            .frame(maxHeight: 132)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .recessedWellSurface(cornerRadius: 9)
    }

    private var sshConfigTab: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                TextField(
                    "",
                    text: $aliasSearch,
                    prompt: Text(verbatim: localizer("tunnels.import.ssh_config.search_placeholder")).foregroundStyle(.tertiary)
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .padding(.horizontal, 10)
                .padding(.top, 10)

                if filteredAliases.isEmpty {
                    Text(verbatim: localizer(aliases.isEmpty ? "tunnels.import.ssh_config.empty" : "tunnels.import.ssh_config.no_matches"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 2) {
                            ForEach(filteredAliases, id: \.self) { alias in
                                let isSelected = selectedAlias == alias
                                Button { selectAlias(alias) } label: {
                                    Text(verbatim: alias)
                                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                    }
                }
            }
            .frame(width: 188)

            Divider().opacity(0.6)

            sshConfigPreviewPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var sshConfigPreviewPane: some View {
        if isResolvingAlias {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(verbatim: localizer("tunnels.import.ssh_config.resolving"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let preview = resolvedPreview {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        previewKeyValueRow(label: localizer("tunnels.field.host"), value: preview.resolvedHostName)
                        if !preview.user.isEmpty {
                            previewKeyValueRow(label: localizer("tunnels.field.user"), value: preview.user)
                        }
                        if let port = preview.port {
                            previewKeyValueRow(label: localizer("tunnels.field.ssh_port"), value: String(port))
                        }
                        if let proxyJump = preview.proxyJump {
                            previewKeyValueRow(label: "ProxyJump", value: proxyJump)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .recessedWellSurface(cornerRadius: 8)

                    if preview.hasConfigForwardCollisionRisk {
                        collisionWarningBanner(preview: preview)
                    }

                    if !preview.importedRules.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: localizer("tunnels.import.preview.rules"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            ForEach(preview.importedRules) { rule in
                                rulePreviewRow(rule)
                            }
                        }
                    }

                    if preview.canDetachToResolvedHost {
                        Picker("", selection: $useAliasForImport) {
                            Text(verbatim: localizer("tunnels.import.ssh_config.mode_alias", preview.alias)).tag(true)
                            Text(verbatim: localizer("tunnels.import.ssh_config.mode_resolved", preview.resolvedHostName)).tag(false)
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                        .controlSize(.small)
                    }
                }
                .padding(14)
            }
        } else if aliasResolveFailed {
            Text(verbatim: localizer("tunnels.import.ssh_config.resolve_failed"))
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: .systemRed))
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text(verbatim: localizer("tunnels.import.ssh_config.select_prompt"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func collisionWarningBanner(preview: ResolvedSSHHostPreview) -> some View {
        let portList = preview.configForwardPorts.map(String.init).joined(separator: ", ")
        let message = portList.isEmpty
            ? localizer("tunnels.import.ssh_config.collision_warning_generic")
            : localizer("tunnels.import.ssh_config.collision_warning_ports", portList)
        return HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color(nsColor: .systemOrange))
            Text(verbatim: message)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .recessedWellSurface(
            cornerRadius: 8,
            tintOverlay: StatusPalette.signalAmber.opacity(0.11),
            borderTint: StatusPalette.signalAmber.opacity(0.30)
        )
    }

    private func previewKeyValueRow(label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func rulePreviewRow(_ rule: ForwardRule) -> some View {
        HStack(spacing: 6) {
            switch rule.kind {
            case let .local(localPort, _, remotePort):
                Text(verbatim: "-L")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.07)))
                Text(verbatim: "127.0.0.1:\(localPort) → \(rule.bracketedRemoteBindAddress):\(remotePort)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
            case let .dynamic(localPort):
                Text(verbatim: "-D")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.accentColor.opacity(0.14)))
                Text(verbatim: "SOCKS5 127.0.0.1:\(localPort)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .lineLimit(1)
            case .remote:
                EmptyView()
            }
        }
    }

    private func loadAliasesIfNeeded() {
        guard !hasLoadedAliases else { return }
        hasLoadedAliases = true
        aliases = SSHConfigImporter.scanHostAliases()
    }

    private func selectAlias(_ alias: String) {
        selectedAlias = alias
        resolvedPreview = nil
        aliasResolveFailed = false
        isResolvingAlias = true
        resolveTask?.cancel()
        resolveTask = Task {
            let preview = await SSHConfigImporter.resolveAlias(alias)
            guard !Task.isCancelled else { return }
            isResolvingAlias = false
            if let preview {
                resolvedPreview = preview
                useAliasForImport = !(preview.hasConfigForwardCollisionRisk && preview.canDetachToResolvedHost)
            } else {
                aliasResolveFailed = true
            }
        }
    }

    private func confirmImport() {
        switch selectedTab {
        case .pasteCommand:
            if case let .success(parsed) = parsedCommandResult {
                onImport(parsed.toTunnelConfig())
                dismiss()
            }
        case .sshConfig:
            if let preview = resolvedPreview {
                let effectiveUseAlias = preview.canDetachToResolvedHost ? useAliasForImport : true
                onImport(preview.toTunnelConfig(useAlias: effectiveUseAlias))
                dismiss()
            }
        }
    }
}
