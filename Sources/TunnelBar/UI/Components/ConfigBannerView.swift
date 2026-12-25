import AppKit
import SwiftUI

struct ConfigBannerView: View {
    @Environment(Localizer.self) private var localizer

    let configStore: ConfigStore
    let tunnelStore: TunnelStore
    var workspaceModel: TunnelWorkspaceModel?
    var compact = false

    @State private var showResetConfirmation = false

    var body: some View {
        VStack(spacing: compact ? 6 : 8) {
            loadStateBanner

            if let saveError = configStore.lastSaveError {
                bannerContainer(
                    tint: Color(nsColor: .systemRed),
                    icon: "exclamationmark.circle.fill",
                    title: localizer("banner.save_error.title"),
                    detail: saveError
                ) {
                    Button { configStore.clearSaveError() } label: { Text(verbatim: localizer("banner.dismiss")) }
                        .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private var loadStateBanner: some View {
        switch configStore.loadState {
        case .writable:
            EmptyView()

        case let .partialRecovery(droppedCount, backupURL):
            bannerContainer(
                tint: Color(nsColor: .systemOrange),
                icon: "exclamationmark.triangle.fill",
                title: localizer("banner.partial_recovery.title"),
                detail: localizer("banner.partial_recovery.detail", localizer.count("count.dropped", droppedCount))
            ) {
                if let backupURL {
                    Button { revealInFinder(backupURL) } label: { Text(verbatim: localizer("banner.reveal_finder")) }
                        .controlSize(.small)
                }
                Button { configStore.dismissPartialRecoveryBanner() } label: {
                    Text(verbatim: localizer("banner.partial_recovery.dismiss"))
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }

        case let .readOnlyNewerSchema(version):
            bannerContainer(
                tint: Color(nsColor: .systemBlue),
                icon: "lock.fill",
                title: localizer("banner.newer_schema.title", Int64(version)),
                detail: localizer("banner.newer_schema.detail")
            ) {
                Button { revealInFinder(configStore.configURL) } label: { Text(verbatim: localizer("banner.reveal_finder")) }
                    .controlSize(.small)
            }

        case let .readOnlyCorrupt(_, backupURL):
            bannerContainer(
                tint: Color(nsColor: .systemRed),
                icon: "xmark.octagon.fill",
                title: localizer("banner.corrupt.title"),
                detail: localizer("banner.corrupt.detail")
            ) {
                Button { revealInFinder(backupURL ?? configStore.configURL) } label: {
                    Text(verbatim: localizer("banner.reveal_finder"))
                }
                .controlSize(.small)

                Button(role: .destructive) { showResetConfirmation = true } label: {
                    Text(verbatim: localizer("banner.reset_config"))
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .tint(Color(nsColor: .systemRed))
            }
            .alert(Text(verbatim: localizer("banner.reset_confirm.title")), isPresented: $showResetConfirmation) {
                Button(role: .cancel) { showResetConfirmation = false } label: { Text(verbatim: localizer("banner.cancel")) }
                Button(role: .destructive) {
                    configStore.resetCorruptConfigToDefault()
                    tunnelStore.reloadFromConfigStore()
                    workspaceModel?.resetAfterConfigReload()
                } label: {
                    Text(verbatim: localizer("banner.reset_confirm.confirm"))
                }
            } message: {
                Text(verbatim: localizer("banner.reset_confirm.message"))
            }
        }
    }

    @ViewBuilder
    private func bannerContainer<Actions: View>(
        tint: Color,
        icon: String,
        title: String,
        detail: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(verbatim: detail)
                        .font(.system(size: compact ? 11 : 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                actions()
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, compact ? 10 : 14)
        .padding(.vertical, compact ? 8 : 10)
        .recessedWellSurface(
            cornerRadius: compact ? 8 : 10,
            tintOverlay: tint.opacity(0.11),
            borderTint: tint.opacity(0.32)
        )
    }

    private func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
