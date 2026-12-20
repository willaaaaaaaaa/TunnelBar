import AppKit
import Observation
import SwiftUI

enum MenuBarIconState: Equatable {
    case empty, failed, pending, connected, disconnected
}

struct PopoverToggleGuard: Sendable {
    private var lastCloseEventNumber: Int?
    private var lastCloseTimestamp: TimeInterval?

    static func mouseEventNumber(for event: NSEvent) -> Int? {
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            event.eventNumber
        default:
            nil
        }
    }

    mutating func recordClose(event: NSEvent?, fallbackUptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if let event {
            lastCloseEventNumber = Self.mouseEventNumber(for: event)
            lastCloseTimestamp = event.timestamp
        } else {
            lastCloseEventNumber = nil
            lastCloseTimestamp = fallbackUptime
        }
    }

    func shouldSuppressOpen(for event: NSEvent?) -> Bool {
        guard let event else { return false }
        if let closedNumber = lastCloseEventNumber, Self.mouseEventNumber(for: event) == closedNumber {
            return true
        }
        if let closedTime = lastCloseTimestamp, abs(event.timestamp - closedTime) < 0.05 {
            return true
        }
        return false
    }
}

@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let store: TunnelStore
    private let configStore: ConfigStore
    private let localizer: Localizer
    private let workspaceModel: TunnelWorkspaceModel
    private let popoverState: PopoverVisibilityState

    private let onOpenSettings: (SettingsTab, UUID?, Bool) -> Void
    private let onQuit: () -> Void

    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private var toggleGuard = PopoverToggleGuard()
    private var cachedIconState: MenuBarIconState?

    init(
        store: TunnelStore,
        configStore: ConfigStore,
        localizer: Localizer,
        workspaceModel: TunnelWorkspaceModel,
        popoverState: PopoverVisibilityState,
        onOpenSettings: @escaping (SettingsTab, UUID?, Bool) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.store = store
        self.configStore = configStore
        self.localizer = localizer
        self.workspaceModel = workspaceModel
        self.popoverState = popoverState
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        statusItem.menu = nil
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }

        configurePopover()
        updateStatusItemAppearance()
        observeStatusChanges()
    }

    func showPopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown { NSApp.activate(); return }
        popoverState.isShown = true
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        button.highlight(true)
    }

    func closePopover() {
        if popover.isShown { popover.performClose(nil) }
    }

    func popoverDidClose(_ notification: Notification) {
        toggleGuard.recordClose(event: NSApp.currentEvent)
        popoverState.isShown = false
        statusItem.button?.highlight(false)
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseDown || event.modifierFlags.contains(.control) {
            closePopover()
            showContextMenu(from: sender)
            return
        }
        if popover.isShown {
            closePopover()
        } else if !toggleGuard.shouldSuppressOpen(for: NSApp.currentEvent) {
            showPopover()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = Self.makeContextMenu(
            localizer: localizer,
            canConnectAll: store.canConnectAll,
            canDisconnectAll: store.canDisconnectAll,
            target: self
        )
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    static func makeContextMenu(
        localizer: Localizer,
        canConnectAll: Bool,
        canDisconnectAll: Bool,
        target: AnyObject?
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ key: String, action: Selector, keyEquivalent: String = "", enabled: Bool = true) -> NSMenuItem {
            let menuItem = NSMenuItem(title: localizer(key), action: action, keyEquivalent: keyEquivalent)
            menuItem.target = target
            menuItem.isEnabled = enabled
            return menuItem
        }

        [
            item("menu.connect_all", action: #selector(menuConnectAll), enabled: canConnectAll),
            item("menu.disconnect_all", action: #selector(menuDisconnectAll), enabled: canDisconnectAll),
            .separator(),
            item("menu.settings", action: #selector(menuOpenSettings), keyEquivalent: ","),
            item("menu.about", action: #selector(menuOpenAbout)),
            .separator(),
            item("popover.quit", action: #selector(menuQuit), keyEquivalent: "q"),
        ].forEach(menu.addItem)
        return menu
    }

    @objc private func menuConnectAll() { store.connectAll() }
    @objc private func menuDisconnectAll() { store.disconnectAll() }
    @objc private func menuOpenSettings() { onOpenSettings(.tunnels, nil, false) }
    @objc private func menuOpenAbout() { onOpenSettings(.about, nil, false) }
    @objc private func menuQuit() { onQuit() }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let hostingController = NSHostingController(rootView: LocalizedRootView(localizer: localizer) {
            MenuBarPopoverView(
                store: store,
                configStore: configStore,
                workspaceModel: workspaceModel,
                popoverState: popoverState,
                onOpenSettings: { [weak self] in self?.closePopover(); self?.onOpenSettings(.tunnels, nil, false) },
                onAddTunnel: { [weak self] in self?.closePopover(); self?.onOpenSettings(.tunnels, nil, true) },
                onEditTunnel: { [weak self] id in self?.closePopover(); self?.onOpenSettings(.tunnels, id, false) },
                onQuit: { [weak self] in self?.onQuit() }
            )
        })
        hostingController.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hostingController
    }

    private func observeStatusChanges() {
        withObservationTracking {
            _ = store.items
            for item in store.items { _ = item.state }
            _ = configStore.config.global.showMenuBarCount
            _ = localizer.effectiveLanguageCode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateStatusItemAppearance()
                self?.observeStatusChanges()
            }
        }
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem.button else { return }

        let iconState = currentIconState()
        if cachedIconState != iconState {
            cachedIconState = iconState
            button.image = Self.makeTemplateIcon(for: iconState)
        }

        let connected = store.connectedCount
        if configStore.config.global.showMenuBarCount, connected > 0 {
            button.attributedTitle = NSAttributedString(
                string: " \(connected)",
                attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)]
            )
            button.imagePosition = .imageLeading
        } else {
            button.attributedTitle = NSAttributedString(string: "")
            button.title = ""
            button.imagePosition = .imageOnly
        }

        button.toolTip = store.items.isEmpty
            ? localizer("status.tooltip.empty")
            : localizer("status.tooltip.summary", Int64(connected), Int64(store.totalCount))
    }

    private func currentIconState() -> MenuBarIconState {
        if store.items.isEmpty { return .empty }
        if store.failedCount > 0 { return .failed }
        if store.pendingCount > 0 { return .pending }
        if store.connectedCount > 0 { return .connected }
        return .disconnected
    }

    static func makeTemplateIcon(for state: MenuBarIconState) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 16), flipped: false) { _ in
            let (baselineY, centerX): (CGFloat, CGFloat) = (2.0, 9.0)

            func makeArchPath(radius: CGFloat, centerY: CGFloat) -> NSBezierPath {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: centerX - radius, y: baselineY))
                path.line(to: NSPoint(x: centerX - radius, y: centerY))
                path.appendArc(withCenter: NSPoint(x: centerX, y: centerY), radius: radius, startAngle: 180, endAngle: 0, clockwise: true)
                path.line(to: NSPoint(x: centerX + radius, y: baselineY))
                path.close()
                return path
            }

            func strokeBaseline(alpha: CGFloat, lineWidth: CGFloat) {
                NSColor.black.withAlphaComponent(alpha).setStroke()
                let base = NSBezierPath()
                base.move(to: NSPoint(x: 1.5, y: baselineY))
                base.line(to: NSPoint(x: 16.5, y: baselineY))
                base.lineWidth = lineWidth
                base.lineCapStyle = .round
                base.stroke()
            }

            func drawFilledArch() {
                let composite = makeArchPath(radius: 6.2, centerY: 7.4)
                composite.append(makeArchPath(radius: 3.1, centerY: 6.2))
                composite.windingRule = .evenOdd
                NSColor.black.setFill()
                composite.fill()
                strokeBaseline(alpha: 1.0, lineWidth: 1.4)
            }

            func drawStrokedArch(alpha: CGFloat, lineWidth: CGFloat) {
                let arch = makeArchPath(radius: 6.2, centerY: 7.4)
                arch.lineWidth = lineWidth
                arch.lineJoinStyle = .round
                NSColor.black.withAlphaComponent(alpha).setStroke()
                arch.stroke()
                strokeBaseline(alpha: alpha, lineWidth: lineWidth)
            }

            switch state {
            case .connected:
                drawFilledArch()
            case .disconnected:
                drawStrokedArch(alpha: 1.0, lineWidth: 1.5)
            case .pending:
                drawStrokedArch(alpha: 1.0, lineWidth: 1.5)
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: centerX - 1.9, y: 5.0, width: 3.8, height: 3.8)).fill()
            case .empty:
                drawStrokedArch(alpha: 0.55, lineWidth: 1.25)
            case .failed:
                drawFilledArch()
                drawFailedAlertBadge(at: NSPoint(x: 14.0, y: 11.8))
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawFailedAlertBadge(at center: NSPoint) {
        punchClear { NSBezierPath(ovalIn: NSRect(x: center.x - 4.1, y: center.y - 4.1, width: 8.2, height: 8.2)).fill() }
        NSColor.black.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 3.3, y: center.y - 3.3, width: 6.6, height: 6.6)).fill()
        punchClear {
            NSBezierPath(roundedRect: NSRect(x: center.x - 0.6, y: center.y - 0.5, width: 1.2, height: 2.6), xRadius: 0.5, yRadius: 0.5).fill()
            NSBezierPath(ovalIn: NSRect(x: center.x - 0.65, y: center.y - 2.35, width: 1.3, height: 1.3)).fill()
        }
    }

    private static func punchClear(_ draw: () -> Void) {
        guard let ctx = NSGraphicsContext.current else { return }
        ctx.saveGraphicsState()
        ctx.compositingOperation = .copy
        NSColor.clear.setFill()
        draw()
        ctx.restoreGraphicsState()
    }
}
