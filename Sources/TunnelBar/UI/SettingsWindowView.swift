import SwiftUI

struct SettingsWindowView: View {
    @Environment(Localizer.self) private var localizer

    let workspaceModel: TunnelWorkspaceModel
    var showsPreviewTabBar = false

    private var configStore: ConfigStore { workspaceModel.configStore }
    private var store: TunnelStore { workspaceModel.store }

    var body: some View {
        VStack(spacing: 0) {
            if showsPreviewTabBar {
                previewPreferenceTabBar
                Divider().opacity(0.65)
            }

            if configStore.loadState != .writable || configStore.lastSaveError != nil {
                ConfigBannerView(
                    configStore: configStore,
                    tunnelStore: store,
                    workspaceModel: workspaceModel,
                    compact: false
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                Divider().opacity(0.55)
            }

            Group {
                switch workspaceModel.selectedTab {
                case .tunnels: TunnelsPane(workspaceModel: workspaceModel)
                case .general: GeneralPane(configStore: configStore, notificationManager: store.notificationManager)
                case .about: AboutPane(configStore: configStore, updateChecker: workspaceModel.updateChecker)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 560)
    }

    private var previewPreferenceTabBar: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            ForEach(SettingsTab.allCases, id: \.self, content: tabButton)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func tabButton(for tab: SettingsTab) -> some View {
        let isSelected = workspaceModel.selectedTab == tab
        return Button {
            workspaceModel.flushSelectionIfLeavingTunnels(to: tab)
            workspaceModel.selectedTab = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.symbolName)
                    .font(.system(size: 16, weight: .regular))
                Text(verbatim: localizer(tab.titleKey))
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
            }
            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            .frame(minWidth: 68)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
