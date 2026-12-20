import SwiftUI

struct TunnelsPane: View {
    @Environment(Localizer.self) private var localizer

    let workspaceModel: TunnelWorkspaceModel
    @State private var pendingDeleteID: UUID?

    private var store: TunnelStore { workspaceModel.store }
    private var configStore: ConfigStore { workspaceModel.configStore }

    private var pendingDeleteName: String {
        guard let id = pendingDeleteID, let item = store.item(for: id) else { return localizer("tunnel.untitled") }
        return TunnelStatusFormatter.displayName(name: item.config.name, host: item.config.host, remotePort: item.config.remotePort, localizer: localizer)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 220)
            Divider()
            inspector.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { workspaceModel.ensureValidSelection() }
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
        VStack(spacing: 0) {
            ScrollView(.vertical) {
                LazyVStack(spacing: 3) {
                    ForEach(store.items) { item in
                        let draft = workspaceModel.drafts[item.id]
                        let displayName = TunnelStatusFormatter.displayName(
                            name: draft?.name ?? item.config.name,
                            host: draft?.host ?? item.config.host,
                            remotePort: draft.flatMap { Int($0.remotePortText) } ?? item.config.remotePort,
                            localizer: localizer
                        )
                        SidebarRowChrome(
                            title: displayName,
                            subtitle: sidebarSubtitle(
                                localPort: draft?.localPortText ?? String(item.config.localPort),
                                remotePort: draft?.remotePortText ?? String(item.config.remotePort),
                                host: draft?.host ?? item.config.host
                            ),
                            isSelected: workspaceModel.selectedTunnelID == item.id,
                            showsDirtyDot: workspaceModel.isDirty(id: item.id),
                            onSelect: { workspaceModel.selectTunnel(id: item.id) },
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
                    }

                    if let staged = workspaceModel.stagedNewDraft {
                        let stagedName = (staged.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && staged.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            ? localizer("tunnels.new_default_name")
                            : TunnelStatusFormatter.displayName(name: staged.name, host: staged.host, remotePort: Int(staged.remotePortText) ?? 0, localizer: localizer)

                        SidebarRowChrome(
                            title: stagedName,
                            subtitle: sidebarSubtitle(localPort: staged.localPortText, remotePort: staged.remotePortText, host: staged.host),
                            isSelected: workspaceModel.selectedTunnelID == staged.id,
                            showsDirtyDot: true,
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
            }

            Divider().opacity(0.6)
            sidebarFooter
        }
        .background(VisualEffectView(material: .sidebar, blendingMode: .behindWindow))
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
            TunnelEditView(workspaceModel: workspaceModel, tunnelID: selectedID).id(selectedID)
        } else if store.items.isEmpty && workspaceModel.stagedNewDraft == nil {
            VStack(spacing: 12) {
                Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 32, weight: .light)).foregroundStyle(.tertiary)
                Text(verbatim: localizer("tunnels.empty.title")).font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                Button { workspaceModel.stageNewTunnel() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        Text(verbatim: localizer("tunnels.add"))
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(configStore.isReadOnly)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text(verbatim: localizer("tunnels.select_prompt"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sidebarSubtitle(localPort: String, remotePort: String, host: String) -> String {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let ports = ":\(localPort.isEmpty ? "—" : localPort) → \(remotePort.isEmpty ? "—" : remotePort)"
        return trimmedHost.isEmpty ? ports : "\(ports) · \(trimmedHost)"
    }
}

private struct SidebarRowChrome<Icon: View, MenuContent: View>: View {
    let title: String
    let subtitle: String
    let isSelected: Bool
    let showsDirtyDot: Bool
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
                    .fill(isSelected ? Color.accentColor.opacity(0.18) : (isHovered ? Color.primary.opacity(0.06) : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu(menuItems: menu)
    }
}
