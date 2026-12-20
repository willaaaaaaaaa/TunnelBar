import AppKit
import SwiftUI

struct AboutPane: View {
    @Environment(Localizer.self) private var localizer

    let configStore: ConfigStore
    let updateChecker: UpdateChecker
    @State private var brewCopyFeedback = CopyFeedback()

    private var global: GlobalConfig { configStore.config.global }
    private var isReadOnly: Bool { configStore.isReadOnly }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Form {
                identityCardSection
                updatesSection
                linksAndLicenseSection
            }
            .formStyle(.grouped)
            .frame(maxWidth: 540)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { brewCopyFeedback.reset() }
    }

    private var identityCardSection: some View {
        Section {
            VStack(spacing: 10) {
                appIconView
                VStack(spacing: 3) {
                    Text(verbatim: localizer("app.name")).font(.system(size: 19, weight: .bold)).foregroundStyle(.primary)
                    Text(verbatim: localizer("about.version_build", updateChecker.currentVersion, updateChecker.currentBuild))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: localizer("about.subtitle"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private var appIconView: some View {
        if Bundle.main.bundleIdentifier == AppIdentity.bundleIdentifier,
           let iconImage = NSApplication.shared.applicationIconImage
        {
            Image(nsImage: iconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        } else {
            TunnelArchBrandMark(size: 76)
        }
    }

    private var updatesSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    updateStatusView
                    Spacer(minLength: 8)
                    Button { Task { await updateChecker.checkNow() } } label: {
                        Text(verbatim: localizer("about.updates.check_now"))
                    }
                    .controlSize(.small)
                    .disabled(updateChecker.state == .checking)
                }

                if case let .updateAvailable(release, _) = updateChecker.state {
                    if !release.notesSummary.isEmpty {
                        Text(verbatim: release.notesSummary)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.045)))
                    }

                    HStack(spacing: 8) {
                        Button { NSWorkspace.shared.open(release.htmlURL) } label: {
                            Text(verbatim: localizer("about.updates.download"))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button { brewCopyFeedback.copy(UpdateChecker.homebrewUpgradeCommand) } label: {
                            HStack(spacing: 4) {
                                Image(systemName: brewCopyFeedback.isCopied ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 10.5, weight: .medium))
                                Text(verbatim: brewCopyFeedback.isCopied ? localizer("popover.row.copied") : localizer("about.updates.copy_brew"))
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }

            Toggle(isOn: Binding(
                get: { global.autoCheckForUpdates },
                set: { value in
                    guard !isReadOnly else { return }
                    var updated = global
                    updated.autoCheckForUpdates = value
                    configStore.updateGlobal(updated)
                }
            )) {
                Text(verbatim: localizer("about.updates.auto_check"))
            }
            .disabled(isReadOnly)
        } header: {
            Text(verbatim: localizer("about.section.updates"))
        }
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch updateChecker.state {
        case let .idle(lastCheckedAt):
            let text = lastCheckedAt.map { localizer("about.updates.last_checked", formatTimestamp($0)) }
                ?? localizer("about.updates.idle")
            Text(verbatim: text).font(.system(size: 12)).foregroundStyle(.secondary)
        case .checking:
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(verbatim: localizer("about.updates.checking")).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        case let .upToDate(version, _):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 12.5)).foregroundStyle(StatusPalette.connectedDot)
                Text(verbatim: localizer("about.updates.up_to_date", version)).font(.system(size: 12)).foregroundStyle(.primary)
            }
        case let .updateAvailable(release, _):
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 12.5)).foregroundStyle(Color.accentColor)
                Text(verbatim: localizer("about.updates.available", release.version)).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary)
            }
        case let .failed(failure):
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: .systemOrange))
                    .padding(.top, 1)
                Text(verbatim: localizer.describe(failure))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var linksAndLicenseSection: some View {
        Section {
            linkRow(title: localizer("about.link.repository"), systemImage: "chevron.left.forwardslash.chevron.right", url: UpdateChecker.repositoryURL)
            linkRow(title: localizer("about.link.releases"), systemImage: "tag", url: UpdateChecker.releasesPageURL)
            linkRow(title: localizer("about.link.issues"), systemImage: "exclamationmark.bubble", url: UpdateChecker.issuesPageURL)

            HStack {
                Text(verbatim: localizer("about.license.label"))
                Spacer(minLength: 8)
                Text(verbatim: localizer("about.license.value")).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
        } header: {
            Text(verbatim: localizer("about.section.links_license"))
        }
    }

    private func linkRow(title: String, systemImage: String, url: URL) -> some View {
        Button { NSWorkspace.shared.open(url) } label: {
            HStack(spacing: 8) {
                Image(systemName: systemImage).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).frame(width: 16)
                Text(verbatim: title).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func formatTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = localizer.locale
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
