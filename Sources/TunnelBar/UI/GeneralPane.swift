import AppKit
import SwiftUI

struct GeneralPane: View {
    @Environment(Localizer.self) private var localizer

    let configStore: ConfigStore
    var notificationManager: TunnelNotificationManager? = nil

    @State private var launchAtLoginStatus: LaunchAtLoginStatus = LaunchAtLoginManager.status
    @State private var launchAtLoginError: String?

    private var global: GlobalConfig { configStore.config.global }
    private var isReadOnly: Bool { configStore.isReadOnly }

    private var healthIntervalOptions: [Int] {
        let base = [5, 10, 30, 60]
        let current = Int(global.healthCheckIntervalSeconds.rounded())
        return base.contains(current) ? base : (base + [current]).sorted()
    }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Form {
                appearanceAndStartupSection
                reconnectionSection
                keepAliveAndHealthSection
                configurationSection
            }
            .formStyle(.grouped)
            .frame(maxWidth: 540)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear(perform: refreshSystemStatuses)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshSystemStatuses()
        }
    }

    private var appearanceAndStartupSection: some View {
        Section {
            Picker(selection: Binding(
                get: { global.appLanguage },
                set: { newLanguage in
                    localizer.language = newLanguage
                    mutateGlobal { $0.appLanguage = newLanguage }
                }
            )) {
                Text(verbatim: localizer("general.language.english")).tag(AppLanguage.english)
                Text(verbatim: localizer("general.language.chinese")).tag(AppLanguage.simplifiedChinese)
                Text(verbatim: localizer("general.language.system")).tag(AppLanguage.system)
            } label: {
                Text(verbatim: localizer("general.field.language"))
            }
            .disabled(isReadOnly)

            Toggle(isOn: globalBinding(\.showMenuBarCount)) {
                Text(verbatim: localizer("general.field.show_menubar_count"))
            }
            .disabled(isReadOnly)

            LabeledContent {
                ShortcutRecorderButton(
                    shortcut: globalBinding(\.globalShortcut),
                    isDisabled: isReadOnly
                )
            } label: {
                Text(verbatim: localizer("general.field.global_shortcut"))
            }

            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: launchAtLoginBinding) { Text(verbatim: localizer("general.field.launch_at_login")) }

                if launchAtLoginStatus == .requiresApproval {
                    HStack(spacing: 8) {
                        Text(verbatim: localizer("general.launch_status.requires_approval"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(nsColor: .systemOrange))
                        Spacer(minLength: 4)
                        Button { LaunchAtLoginManager.openSystemSettingsLoginItems() } label: {
                            Text(verbatim: localizer("general.launch_status.open_settings"))
                        }
                        .controlSize(.small)
                    }
                }
                if let launchAtLoginError {
                    Text(verbatim: localizer("general.launch_status.error", launchAtLoginError))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(nsColor: .systemRed))
                }
            }
        } header: {
            Text(verbatim: localizer("general.section.appearance_startup"))
        }
    }

    private var reconnectionSection: some View {
        Section {
            Toggle(isOn: globalBinding(\.autoReconnect)) {
                Text(verbatim: localizer("general.field.auto_reconnect"))
            }
            .disabled(isReadOnly)

            stepperRow(
                label: localizer("general.field.max_attempts"),
                valueText: localizer.count("count.attempts", global.reconnectMaxAttempts),
                value: globalBinding(\.reconnectMaxAttempts),
                in: 1...50,
                step: 1
            )
            .disabled(isReadOnly || !global.autoReconnect)
        } header: {
            Text(verbatim: localizer("general.section.reconnection"))
        }
    }

    private var keepAliveAndHealthSection: some View {
        Section {
            Picker(selection: Binding(
                get: { Int(global.healthCheckIntervalSeconds.rounded()) },
                set: { seconds in mutateGlobal { $0.healthCheckIntervalSeconds = Double(seconds) } }
            )) {
                ForEach(healthIntervalOptions, id: \.self) { seconds in
                    Text(verbatim: localizer.count("count.seconds", seconds)).tag(seconds)
                }
            } label: {
                Text(verbatim: localizer("general.field.health_interval"))
            }
            .disabled(isReadOnly)

            stepperRow(
                label: localizer("general.field.server_alive_interval"),
                valueText: localizer.count("count.seconds", global.serverAliveInterval),
                value: globalBinding(\.serverAliveInterval),
                in: 10...120,
                step: 5
            )
            .disabled(isReadOnly)

            stepperRow(
                label: localizer("general.field.server_alive_count_max"),
                valueText: localizer.count("count.failures", global.serverAliveCountMax),
                value: globalBinding(\.serverAliveCountMax),
                in: 1...10,
                step: 1
            )
            .disabled(isReadOnly)

            Toggle(isOn: globalBinding(\.probeConnectionQuality)) {
                Text(verbatim: localizer("general.field.probe_connection_quality"))
            }
            .disabled(isReadOnly)

            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: notifyOnTunnelEventsBinding) {
                    Text(verbatim: localizer("general.field.notify_on_tunnel_events"))
                }
                .disabled(isReadOnly)

                if global.notifyOnTunnelEvents, notificationManager?.authorizationState == .denied {
                    HStack(spacing: 8) {
                        Text(verbatim: localizer("general.notifications.denied"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(nsColor: .systemOrange))
                        Spacer(minLength: 4)
                        Button { TunnelNotificationManager.openSystemSettingsNotifications() } label: {
                            Text(verbatim: localizer("general.notifications.open_settings"))
                        }
                        .controlSize(.small)
                    }
                }
            }
        } header: {
            Text(verbatim: localizer("general.section.keepalive"))
        }
    }

    private var configurationSection: some View {
        Section {
            HStack(spacing: 10) {
                Text(verbatim: TunnelStatusFormatter.abbreviateHomePath(configStore.configURL.path))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button { NSWorkspace.shared.activateFileViewerSelecting([configStore.configURL]) } label: {
                    Text(verbatim: localizer("general.action.reveal_config"))
                }
                .controlSize(.small)
            }
        } header: {
            Text(verbatim: localizer("general.section.config"))
        }
    }

    private func stepperRow(
        label: String,
        valueText: String,
        value: Binding<Int>,
        in range: ClosedRange<Int>,
        step: Int
    ) -> some View {
        Stepper(value: value, in: range, step: step) {
            HStack {
                Text(verbatim: label)
                Spacer(minLength: 8)
                Text(verbatim: valueText).font(.system(size: 12.5).monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLoginStatus == .enabled },
            set: { shouldEnable in
                switch LaunchAtLoginManager.setEnabled(shouldEnable) {
                case let .updated(updatedStatus):
                    launchAtLoginStatus = updatedStatus
                    launchAtLoginError = nil
                    if !isReadOnly { mutateGlobal { $0.launchAtLogin = (updatedStatus == .enabled) } }
                case let .failed(updatedStatus, message):
                    launchAtLoginStatus = updatedStatus
                    launchAtLoginError = message
                }
            }
        )
    }

    private var notifyOnTunnelEventsBinding: Binding<Bool> {
        Binding(
            get: { global.notifyOnTunnelEvents },
            set: { shouldEnable in
                mutateGlobal { $0.notifyOnTunnelEvents = shouldEnable }
                if shouldEnable {
                    Task { await notificationManager?.requestAuthorizationIfNeeded() }
                } else {
                    notificationManager?.cancelPendingDeliveries()
                }
            }
        )
    }

    private func globalBinding<Value>(_ keyPath: WritableKeyPath<GlobalConfig, Value>) -> Binding<Value> {
        Binding(
            get: { global[keyPath: keyPath] },
            set: { newValue in mutateGlobal { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func refreshSystemStatuses() {
        launchAtLoginStatus = LaunchAtLoginManager.status
        if global.notifyOnTunnelEvents {
            Task { await notificationManager?.refreshAuthorizationState() }
        }
    }

    private func mutateGlobal(_ update: (inout GlobalConfig) -> Void) {
        guard !isReadOnly else { return }
        var updated = global
        update(&updated)
        configStore.updateGlobal(updated)
    }
}
