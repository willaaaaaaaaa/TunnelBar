import AppKit
import Observation
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private static let toolbarIdentifier = NSToolbar.Identifier("TunnelBarSettingsToolbar")
    private static let autosaveName = NSWindow.FrameAutosaveName("TunnelBarSettingsWindow")
    private static let minimumContentSize = NSSize(width: 760, height: 560)
    private static let initialContentSize = NSSize(width: 840, height: 700)
    private static let tabIdentifiers = SettingsTab.allCases.map(\.toolbarIdentifier)

    private let workspaceModel: TunnelWorkspaceModel
    private let localizer: Localizer
    var onWillShow: (() -> Void)?
    private var window: NSWindow?

    var isWindowVisible: Bool { window?.isVisible == true }
    var hasLoadedWindow: Bool { window != nil }

    init(workspaceModel: TunnelWorkspaceModel, localizer: Localizer) {
        self.workspaceModel = workspaceModel
        self.localizer = localizer
        super.init()
        observeLocalization()
        observeSelectedTab()
    }

    func show(tab: SettingsTab = .tunnels, selectedTunnelID: UUID? = nil, stageNewTunnel: Bool = false) {
        onWillShow?()
        workspaceModel.flushSelectionIfLeavingTunnels(to: tab)
        workspaceModel.selectedTab = tab
        if stageNewTunnel {
            workspaceModel.stageNewTunnel()
        } else if let selectedTunnelID {
            workspaceModel.selectTunnel(id: selectedTunnelID)
        } else {
            workspaceModel.ensureValidSelection()
        }

        let targetWindow = loadWindowIfNeeded()
        targetWindow.title = localizer("settings.window_title")
        targetWindow.toolbar?.selectedItemIdentifier = workspaceModel.selectedTab.toolbarIdentifier
        activate(targetWindow)
    }

    func bringToFront() {
        guard let window else { return }
        onWillShow?()
        activate(window)
    }

    func windowWillClose(_ notification: Notification) {
        let closingWindow = (notification.object as? NSWindow) ?? window
        closingWindow?.makeFirstResponder(nil)
        closingWindow?.saveFrame(usingName: Self.autosaveName)
        workspaceModel.isSettingsWindowVisible = false
        workspaceModel.flushValidIdleDraftsOnClose()
        if closingWindow === window {
            closingWindow?.delegate = nil
            closingWindow?.toolbar?.delegate = nil
            closingWindow?.toolbar = nil
            closingWindow?.contentViewController = nil
            self.window = nil
        }
        NSApp.setActivationPolicy(.accessory)
        NSApp.hide(nil)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.tabIdentifiers }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.tabIdentifiers }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.tabIdentifiers }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTab(toolbarIdentifier: itemIdentifier) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        configureToolbarItem(item, for: tab)
        item.target = self
        item.action = #selector(handleToolbarTabSelection(_:))
        return item
    }

    @objc private func handleToolbarTabSelection(_ sender: NSToolbarItem) {
        guard let targetTab = SettingsTab(toolbarIdentifier: sender.itemIdentifier) else { return }
        workspaceModel.flushSelectionIfLeavingTunnels(to: targetTab)
        workspaceModel.selectedTab = targetTab
        window?.toolbar?.selectedItemIdentifier = sender.itemIdentifier
    }

    private func activate(_ targetWindow: NSWindow) {
        workspaceModel.isSettingsWindowVisible = true
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        targetWindow.makeKeyAndOrderFront(nil)
        targetWindow.orderFrontRegardless()
    }

    func loadWindowIfNeeded() -> NSWindow {
        if let existing = window { return existing }

        let newWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.initialContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = localizer("settings.window_title")
        newWindow.isReleasedWhenClosed = false
        newWindow.contentViewController = NSHostingController(
            rootView: LocalizedRootView(localizer: localizer) { SettingsWindowView(workspaceModel: workspaceModel) }
        )
        newWindow.delegate = self

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.selectedItemIdentifier = workspaceModel.selectedTab.toolbarIdentifier
        newWindow.toolbar = toolbar
        newWindow.toolbarStyle = .preference

        newWindow.contentMinSize = Self.minimumContentSize
        newWindow.setContentSize(Self.initialContentSize)
        newWindow.center()
        newWindow.setFrameAutosaveName(Self.autosaveName)
        enforceMinimumContentSize(on: newWindow)

        self.window = newWindow
        return newWindow
    }

    private func enforceMinimumContentSize(on targetWindow: NSWindow) {
        let size = targetWindow.contentRect(forFrameRect: targetWindow.frame).size
        let clamped = NSSize(width: max(size.width, Self.minimumContentSize.width), height: max(size.height, Self.minimumContentSize.height))
        if clamped != size { targetWindow.setContentSize(clamped) }
    }

    private func configureToolbarItem(_ item: NSToolbarItem, for tab: SettingsTab) {
        let label = localizer(tab.titleKey)
        item.label = label
        item.paletteLabel = label
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: label)
    }

    private func updateToolbarLocalization() {
        window?.title = localizer("settings.window_title")
        for item in window?.toolbar?.items ?? [] {
            if let tab = SettingsTab(toolbarIdentifier: item.itemIdentifier) {
                configureToolbarItem(item, for: tab)
            }
        }
    }

    private func observeLocalization() {
        withObservationTracking { _ = localizer.effectiveLanguageCode } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateToolbarLocalization()
                self?.observeLocalization()
            }
        }
    }

    private func observeSelectedTab() {
        withObservationTracking { _ = workspaceModel.selectedTab } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let identifier = self.workspaceModel.selectedTab.toolbarIdentifier
                if self.window?.toolbar?.selectedItemIdentifier != identifier {
                    self.window?.toolbar?.selectedItemIdentifier = identifier
                }
                self.observeSelectedTab()
            }
        }
    }
}
