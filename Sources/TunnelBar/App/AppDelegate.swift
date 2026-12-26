import AppKit
import Darwin
import Foundation
import Observation
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let logger = Logger(subsystem: AppIdentity.activeBundleIdentifier, category: "Lifecycle")

    private var instanceLock: InstanceLock?
    private var configStore: ConfigStore?
    private var localizer: Localizer?
    private var notificationManager: TunnelNotificationManager?
    private var tunnelStore: TunnelStore?
    private var workspaceModel: TunnelWorkspaceModel?
    private var popoverState: PopoverVisibilityState?
    private var settingsWindowController: SettingsWindowController?
    private var statusItemController: StatusItemController?
    private var globalHotKeyManager: GlobalHotKeyManager?
    private var controlSocketServer: ControlSocketServer?

    private var activateObserver: NSObjectProtocol?
    private var localeObserver: NSObjectProtocol?
    private var shortcutRecordingObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        switch InstanceLock.acquire() {
        case let .alreadyRunning(holderPID):
            InstanceLock.handoffToExistingInstance(holderPID: holderPID)
            Darwin.exit(0)
        case let .acquired(lock):
            self.instanceLock = lock
        case let .unsupported(code):
            Self.logger.warning("Single-instance flock unsupported (errno \(code, privacy: .public)); continuing startup.")
        }

        let configStore = ConfigStore()
        let localizer = Localizer(language: configStore.config.global.appLanguage)
        let notificationManager = TunnelNotificationManager(
            localizer: localizer,
            isEnabled: { [weak configStore] in configStore?.config.global.notifyOnTunnelEvents ?? false }
        )
        let tunnelStore = TunnelStore(configStore: configStore, notificationManager: notificationManager)
        let workspaceModel = TunnelWorkspaceModel(
            store: tunnelStore,
            configStore: configStore,
            localizer: localizer,
            uiStateDefaults: .standard,
            sshAliasesProvider: { SSHConfigImporter.scanHostAliases() }
        )
        let popoverState = PopoverVisibilityState()
        let settingsController = SettingsWindowController(workspaceModel: workspaceModel, localizer: localizer)
        notificationManager.onOpenTunnel = { [weak tunnelStore, weak settingsController] tunnelID in
            guard tunnelStore?.item(for: tunnelID) != nil else {
                settingsController?.show(tab: .tunnels, selectedTunnelID: nil, stageNewTunnel: false)
                return
            }
            tunnelStore?.setLogDrawerExpanded(true, for: tunnelID)
            settingsController?.show(tab: .tunnels, selectedTunnelID: tunnelID, stageNewTunnel: false)
        }
        let statusController = StatusItemController(
            store: tunnelStore,
            configStore: configStore,
            localizer: localizer,
            workspaceModel: workspaceModel,
            popoverState: popoverState,
            onOpenSettings: { [weak settingsController] tab, tunnelID, stageNew in
                settingsController?.show(tab: tab, selectedTunnelID: tunnelID, stageNewTunnel: stageNew)
            },
            onQuit: { NSApp.terminate(nil) }
        )
        settingsController.onWillShow = { [weak statusController] in statusController?.closePopover() }

        let hotKeyManager = GlobalHotKeyManager { [weak statusController] in
            statusController?.togglePopoverFromHotKey()
        }

        self.configStore = configStore
        self.localizer = localizer
        self.notificationManager = notificationManager
        self.tunnelStore = tunnelStore
        self.workspaceModel = workspaceModel
        self.popoverState = popoverState
        self.settingsWindowController = settingsController
        self.statusItemController = statusController
        self.globalHotKeyManager = hotKeyManager

        let controlServer = ControlSocketServer(
            store: tunnelStore,
            onMutation: { [weak workspaceModel] mutation in
                switch mutation {
                case let .added(id):
                    workspaceModel?.syncExternalAdd(id: id)
                case let .updated(config):
                    workspaceModel?.syncExternalUpdate(config: config)
                case let .deleted(id):
                    workspaceModel?.syncExternalDelete(id: id)
                }
            }
        )
        do {
            try controlServer.start()
            self.controlSocketServer = controlServer
        } catch {
            Self.logger.error("Failed to start control socket server: \(error.localizedDescription, privacy: .public)")
        }

        rebuildMainMenu()
        observeLocalization()
        observeGlobalShortcut()
        observeInteractiveSurfaceVisibility()
        registerSystemObservers()

        tunnelStore.startOnLaunch()
        workspaceModel.updateChecker.checkAutomaticallyIfEnabled(isEnabled: configStore.config.global.autoCheckForUpdates)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        activateExistingInstance()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let activateObserver {
            DistributedNotificationCenter.default().removeObserver(activateObserver)
            self.activateObserver = nil
        }
        if let localeObserver {
            NotificationCenter.default.removeObserver(localeObserver)
            self.localeObserver = nil
        }
        if let shortcutRecordingObserver {
            NotificationCenter.default.removeObserver(shortcutRecordingObserver)
            self.shortcutRecordingObserver = nil
        }

        controlSocketServer?.stop()
        controlSocketServer = nil
        notificationManager?.stop()
        notificationManager = nil
        globalHotKeyManager?.stop()
        globalHotKeyManager = nil
        workspaceModel?.flushValidIdleDraftsOnClose()
        tunnelStore?.disconnectAllForExit()
        instanceLock?.release()
        instanceLock = nil
    }

    private func activateExistingInstance() {
        if settingsWindowController?.isWindowVisible == true {
            settingsWindowController?.bringToFront()
        } else {
            statusItemController?.showPopover()
        }
    }

    private func rebuildMainMenu() {
        guard let localizer else { return }

        func makeItem(
            _ key: String,
            action: Selector,
            keyEquivalent: String = "",
            modifiers: NSEvent.ModifierFlags? = nil,
            target: AnyObject? = nil
        ) -> NSMenuItem {
            let item = NSMenuItem(title: localizer(key), action: action, keyEquivalent: keyEquivalent)
            item.target = target
            if let modifiers { item.keyEquivalentModifierMask = modifiers }
            return item
        }

        func makeSubmenu(_ titleKey: String, items: [NSMenuItem]) -> (NSMenuItem, NSMenu) {
            let root = NSMenuItem()
            let menu = NSMenu(title: localizer(titleKey))
            items.forEach(menu.addItem)
            root.submenu = menu
            return (root, menu)
        }

        let mainMenu = NSMenu()
        mainMenu.addItem(makeSubmenu("app.name", items: [
            makeItem("menu.about", action: #selector(openAboutFromMenu), target: self),
            .separator(),
            makeItem("menu.settings", action: #selector(openSettingsFromMenu), keyEquivalent: ",", target: self),
            .separator(),
            makeItem("menu.quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ]).0)

        mainMenu.addItem(makeSubmenu("menu.edit", items: [
            makeItem("menu.edit.undo", action: Selector(("undo:")), keyEquivalent: "z"),
            makeItem("menu.edit.redo", action: Selector(("redo:")), keyEquivalent: "z", modifiers: [.command, .shift]),
            .separator(),
            makeItem("menu.edit.cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            makeItem("menu.edit.copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            makeItem("menu.edit.paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            makeItem("menu.edit.select_all", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
        ]).0)

        let (windowMenuItem, windowMenu) = makeSubmenu("menu.window", items: [
            makeItem("menu.window.close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
        ])
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @objc private func openAboutFromMenu() {
        settingsWindowController?.show(tab: .about, selectedTunnelID: nil, stageNewTunnel: false)
    }

    @objc private func openSettingsFromMenu() {
        settingsWindowController?.show(tab: .tunnels, selectedTunnelID: nil, stageNewTunnel: false)
    }

    private func observeLocalization() {
        guard let localizer else { return }
        withObservationTracking {
            _ = localizer.effectiveLanguageCode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.rebuildMainMenu()
                self.observeLocalization()
            }
        }
    }

    private func observeGlobalShortcut() {
        guard let configStore, let globalHotKeyManager else { return }
        let shortcut = withObservationTracking {
            configStore.config.global.globalShortcut
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeGlobalShortcut()
            }
        }
        _ = globalHotKeyManager.update(shortcut: shortcut)
    }

    private func observeInteractiveSurfaceVisibility() {
        guard let popoverState, let workspaceModel, let tunnelStore else { return }
        let isVisible = withObservationTracking {
            popoverState.isShown || workspaceModel.isSettingsWindowVisible
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeInteractiveSurfaceVisibility()
            }
        }
        tunnelStore.linkQualityMonitor.setInteractiveSurfaceVisible(isVisible)
    }

    private func registerSystemObservers() {
        activateObserver = DistributedNotificationCenter.default().addObserver(
            forName: .tunnelBarActivateExisting,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.activateExistingInstance() }
        }

        localeObserver = NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.localizer?.refreshSystemLanguage() }
        }

        shortcutRecordingObserver = NotificationCenter.default.addObserver(
            forName: .tunnelBarShortcutRecordingChanged,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let isRecording = (notification.object as? Bool) == true
            Task { @MainActor [weak self] in
                self?.globalHotKeyManager?.setSuspended(isRecording)
            }
        }
    }
}
