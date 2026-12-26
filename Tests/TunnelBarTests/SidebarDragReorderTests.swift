import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import TunnelBar

@MainActor
private final class DragTestOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
    override var canBecomeMain: Bool { true }
    override var isMainWindow: Bool { true }
}

@MainActor
final class SidebarDragReorderTests: XCTestCase {
    private var tempDirs: [URL] = []

    override func tearDown() async throws {
        for dir in tempDirs {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDirs.removeAll()
        try await super.tearDown()
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tunnelbar-sidebar-drag-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDirs.append(dir)
        return dir
    }

    private func makeWorkspace(tunnels: [TunnelConfig]) throws -> (TunnelWorkspaceModel, ConfigFileIO) {
        let dir = try makeTempDir("workspace")
        let configURL = dir.appendingPathComponent("config.json")
        let io = ConfigFileIO(fileURL: configURL)
        try io.save(AppConfig(tunnels: tunnels))
        let configStore = ConfigStore(io: io)
        let store = TunnelStore(
            configStore: configStore,
            enableSystemMonitors: false
        )
        let suiteName = "tunnelbar.drag.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let workspace = TunnelWorkspaceModel(
            store: store,
            configStore: configStore,
            localizer: Localizer(language: .english),
            uiStateDefaults: defaults
        )
        return (workspace, io)
    }

    private func hostTunnelsPane(workspace: TunnelWorkspaceModel) -> NSWindow {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let size = NSSize(width: 820, height: 560)
        let window = DragTestOffscreenWindow(
            contentRect: NSRect(origin: NSPoint(x: -4000, y: 200), size: size),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let rootView = LocalizedRootView(localizer: Localizer(language: .english)) {
            TunnelsPane(workspaceModel: workspace)
        }
        window.contentViewController = NSHostingController(rootView: rootView)
        window.setContentSize(size)
        window.orderFront(nil)
        window.layoutIfNeeded()
        pumpMainRunLoop(seconds: 0.15)
        return window
    }

    private func pumpMainRunLoop(seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func sendMouseSequence(window: NSWindow, points: [NSPoint]) {
        guard let first = points.first, let last = points.last else { return }
        let startTime = ProcessInfo.processInfo.systemUptime
        if let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: first,
            modifierFlags: [],
            timestamp: startTime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1.0
        ) {
            window.sendEvent(down)
            pumpMainRunLoop(seconds: 0.015)
        }
        for (index, pt) in points.dropFirst().enumerated() {
            if let drag = NSEvent.mouseEvent(
                with: .leftMouseDragged,
                location: pt,
                modifierFlags: [],
                timestamp: startTime + Double(index + 1) * 0.015,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 2 + index,
                clickCount: 1,
                pressure: 1.0
            ) {
                window.sendEvent(drag)
                pumpMainRunLoop(seconds: 0.015)
            }
        }
        if let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: last,
            modifierFlags: [],
            timestamp: startTime + Double(points.count + 1) * 0.015,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 99,
            clickCount: 1,
            pressure: 0.0
        ) {
            window.sendEvent(up)
            pumpMainRunLoop(seconds: 0.06)
        }
    }

    /// Converts top-left sidebar content coordinates (SwiftUI) to AppKit window coordinates (bottom-left origin).
    private func sidebarPoint(in window: NSWindow, x: CGFloat = 100, topOffsetY: CGFloat) -> NSPoint {
        let height = window.contentView?.bounds.height ?? 560
        return NSPoint(x: x, y: height - topOffsetY)
    }

    func testSidebarDropResolverTwoItemSingleGroupAndOwnHeaderOvershoot() {
        let idA = UUID()
        let idB = UUID()
        let headerRect = CGRect(x: 8, y: 8, width: 212, height: 24)
        let rowARect = CGRect(x: 8, y: 35, width: 212, height: 44)
        let rowBRect = CGRect(x: 8, y: 82, width: 212, height: 44)
        let section = SidebarDragSectionLayout(
            name: "Default",
            isNamedGroup: true,
            isCollapsed: false,
            headerFrame: headerRect,
            sectionFrame: headerRect.union(rowARect).union(rowBRect),
            rows: [
                SidebarDragRowLayout(id: idA, groupName: "Default", frame: rowARect),
                SidebarDragRowLayout(id: idB, groupName: "Default", frame: rowBRect),
            ]
        )

        // Dragging A inside A itself or top sliver of B stays nil (no misleading no-op indicator).
        XCTAssertNil(SidebarDropResolver.resolve(payload: .tunnel(idA), pointerY: 55, sections: [section]))
        XCTAssertNil(SidebarDropResolver.resolve(payload: .tunnel(idA), pointerY: 86, sections: [section]))

        // Dragging A past the top 25% of B, into bottom half of B, or into empty space below B resolves to after B.
        XCTAssertEqual(
            SidebarDropResolver.resolve(payload: .tunnel(idA), pointerY: 96, sections: [section]),
            .tunnel(idB, .after)
        )
        XCTAssertEqual(
            SidebarDropResolver.resolve(payload: .tunnel(idA), pointerY: 118, sections: [section]),
            .tunnel(idB, .after)
        )
        XCTAssertEqual(
            SidebarDropResolver.resolve(payload: .tunnel(idA), pointerY: 180, sections: [section]),
            .tunnel(idB, .after)
        )

        // Dragging B up into A (past bottom 25% of A) or overshooting onto own group header resolves to before A.
        XCTAssertNil(SidebarDropResolver.resolve(payload: .tunnel(idB), pointerY: 74, sections: [section]))
        XCTAssertEqual(
            SidebarDropResolver.resolve(payload: .tunnel(idB), pointerY: 60, sections: [section]),
            .tunnel(idA, .before)
        )
        XCTAssertEqual(
            SidebarDropResolver.resolve(payload: .tunnel(idB), pointerY: 18, sections: [section]),
            .tunnel(idA, .before)
        )
        // Dragging A onto its own group header is a no-op since A is already first.
        XCTAssertNil(SidebarDropResolver.resolve(payload: .tunnel(idA), pointerY: 18, sections: [section]))
    }

    func testSidebarDropResolverMultiGroupCollapsedHeaderAndGroupReordering() {
        let idA = UUID()
        let idC = UUID()
        let headerA = CGRect(x: 8, y: 8, width: 212, height: 24)
        let rowA = CGRect(x: 8, y: 35, width: 212, height: 44)
        let headerB = CGRect(x: 8, y: 88, width: 212, height: 24)
        let headerC = CGRect(x: 8, y: 121, width: 212, height: 24)
        let rowC = CGRect(x: 8, y: 148, width: 212, height: 44)

        let sections = [
            SidebarDragSectionLayout(
                name: "AI Lab",
                isNamedGroup: true,
                isCollapsed: false,
                headerFrame: headerA,
                sectionFrame: headerA.union(rowA),
                rows: [SidebarDragRowLayout(id: idA, groupName: "AI Lab", frame: rowA)]
            ),
            SidebarDragSectionLayout(
                name: "Homelab",
                isNamedGroup: true,
                isCollapsed: true,
                headerFrame: headerB,
                sectionFrame: headerB,
                rows: []
            ),
            SidebarDragSectionLayout(
                name: "Edge Proxy",
                isNamedGroup: true,
                isCollapsed: false,
                headerFrame: headerC,
                sectionFrame: headerC.union(rowC),
                rows: [SidebarDragRowLayout(id: idC, groupName: "Edge Proxy", frame: rowC)]
            ),
        ]

        // Dropping tunnel A onto collapsed group B header assigns tunnel A to group B.
        XCTAssertEqual(
            SidebarDropResolver.resolve(payload: .tunnel(idA), pointerY: 100, sections: sections),
            .groupHeaderMember("Homelab")
        )

        // Dropping tunnel A onto upper vs lower half of tunnel C in another group.
        XCTAssertEqual(
            SidebarDropResolver.resolve(payload: .tunnel(idA), pointerY: 155, sections: sections),
            .tunnel(idC, .before)
        )
        XCTAssertEqual(
            SidebarDropResolver.resolve(payload: .tunnel(idA), pointerY: 185, sections: sections),
            .tunnel(idC, .after)
        )

        // Dragging group AI Lab onto adjacent Homelab resolves after Homelab; onto Edge Proxy uses midpoint.
        XCTAssertEqual(
            SidebarDropResolver.resolve(payload: .group("AI Lab"), pointerY: 100, sections: sections),
            .groupSectionEdge("Homelab", .after)
        )
        XCTAssertEqual(
            SidebarDropResolver.resolve(payload: .group("AI Lab"), pointerY: 180, sections: sections),
            .groupSectionEdge("Edge Proxy", .after)
        )
        XCTAssertEqual(
            SidebarDropResolver.resolve(payload: .group("Edge Proxy"), pointerY: 40, sections: sections),
            .groupSectionEdge("AI Lab", .before)
        )
    }

    func testLiveTunnelsPaneWindowMouseDragReordersAndPersistsWithoutSpuriousToggle() throws {
        let t1 = TunnelConfig(
            name: "US Primary",
            group: "Default",
            host: "us.example.com",
            user: "ops",
            remotePort: 8798,
            localPort: 18798
        )
        let t2 = TunnelConfig(
            name: "Shanghai Node",
            group: "Default",
            host: "sh.example.com",
            user: "ops",
            remotePort: 8798,
            localPort: 18898
        )
        let (workspace, io) = try makeWorkspace(tunnels: [t1, t2])
        let window = hostTunnelsPane(workspace: workspace)
        defer { window.close() }

        // Layout in sidebar (padding 8):
        // Group header "Default": y ≈ 8..31 (center ~20)
        // Row 0 ("US Primary"): y ≈ 34..79 (center ~56)
        // Row 1 ("Shanghai Node"): y ≈ 82..127 (center ~104)

        // 1. Click row 1 selects Shanghai Node without changing order.
        sendMouseSequence(window: window, points: [sidebarPoint(in: window, topOffsetY: 104)])
        XCTAssertEqual(workspace.selectedTunnelID, t2.id)
        XCTAssertEqual(workspace.store.items.map(\.id), [t1.id, t2.id])

        // 2. Drag row 0 (US Primary) down onto row 1 (Shanghai Node) and release -> swaps order and persists!
        sendMouseSequence(window: window, points: [
            sidebarPoint(in: window, topOffsetY: 56),
            sidebarPoint(in: window, topOffsetY: 72),
            sidebarPoint(in: window, topOffsetY: 98),
            sidebarPoint(in: window, topOffsetY: 112),
        ])
        XCTAssertEqual(workspace.store.items.map(\.id), [t2.id, t1.id])
        let reloadedAfterFirstSwap = ConfigStore(io: io)
        XCTAssertEqual(reloadedAfterFirstSwap.config.tunnels.map(\.id), [t2.id, t1.id])
        pumpMainRunLoop(seconds: 0.30)

        // 3. Drag row 1 (now US Primary) back up onto the "Default" group header -> moves back to top, group stays expanded!
        sendMouseSequence(window: window, points: [
            sidebarPoint(in: window, topOffsetY: 104),
            sidebarPoint(in: window, topOffsetY: 80),
            sidebarPoint(in: window, topOffsetY: 48),
            sidebarPoint(in: window, topOffsetY: 20),
        ])
        XCTAssertEqual(workspace.store.items.map(\.id), [t1.id, t2.id])
        XCTAssertFalse(workspace.isGroupCollapsed("Default"))
        let reloadedAfterSecondSwap = ConfigStore(io: io)
        XCTAssertEqual(reloadedAfterSecondSwap.config.tunnels.map(\.id), [t1.id, t2.id])

        // 4. Clean click on the "Default" group header still toggles collapse cleanly.
        sendMouseSequence(window: window, points: [sidebarPoint(in: window, topOffsetY: 20)])
        XCTAssertTrue(workspace.isGroupCollapsed("Default"))
        sendMouseSequence(window: window, points: [sidebarPoint(in: window, topOffsetY: 20)])
        XCTAssertFalse(workspace.isGroupCollapsed("Default"))
    }

    func testLiveTunnelsPaneWindowGroupHeaderDragAndCrossGroupDrop() throws {
        let a1 = TunnelConfig(name: "GPU Box", group: "AI Lab", host: "gpu.example.com", user: "ml", remotePort: 8888, localPort: 18888)
        let b1 = TunnelConfig(name: "NAS UI", group: "Homelab", host: "nas.example.com", user: "admin", remotePort: 5000, localPort: 15000)
        let (workspace, io) = try makeWorkspace(tunnels: [a1, b1])
        let window = hostTunnelsPane(workspace: workspace)
        defer { window.close() }

        // Layout in sidebar (padding 8):
        // AI Lab header: y ≈ 8..31 (center ~20)
        // GPU Box row:   y ≈ 34..79 (center ~56)
        // (+6pt top padding on section 1 -> y ≈ 85)
        // Homelab header: y ≈ 88..111 (center ~100)
        // NAS UI row:     y ≈ 114..159 (center ~136)

        // 1. Drag AI Lab header down past Homelab -> moves AI Lab after Homelab and persists.
        sendMouseSequence(window: window, points: [
            sidebarPoint(in: window, topOffsetY: 20),
            sidebarPoint(in: window, topOffsetY: 56),
            sidebarPoint(in: window, topOffsetY: 108),
            sidebarPoint(in: window, topOffsetY: 145),
        ])
        XCTAssertEqual(workspace.store.items.map(\.config.group), ["Homelab", "AI Lab"])
        XCTAssertFalse(workspace.isGroupCollapsed("AI Lab"))
        let reloaded = ConfigStore(io: io)
        XCTAssertEqual(reloaded.config.tunnels.map(\.group), ["Homelab", "AI Lab"])

        // 2. Collapse AI Lab (now section 1, header at y ≈ 100), then drag NAS UI (now row 0 at y ≈ 56) onto collapsed AI Lab header!
        workspace.setGroupCollapsed(true, for: "AI Lab")
        pumpMainRunLoop(seconds: 0.08)

        sendMouseSequence(window: window, points: [
            sidebarPoint(in: window, topOffsetY: 56),
            sidebarPoint(in: window, topOffsetY: 78),
            sidebarPoint(in: window, topOffsetY: 100),
        ])
        XCTAssertEqual(workspace.store.items.map(\.config.group), ["AI Lab", "AI Lab"])
        XCTAssertEqual(workspace.store.items.map(\.id), [a1.id, b1.id])
        XCTAssertFalse(workspace.isGroupCollapsed("AI Lab"))
    }

    func testLiveTunnelsPaneWindowFlatModeDragAndReadOnlyGuard() throws {
        let f1 = TunnelConfig(name: "Alpha", host: "alpha.example.com", user: "ops", remotePort: 5432, localPort: 15432)
        let f2 = TunnelConfig(name: "Beta", host: "beta.example.com", user: "ops", remotePort: 6379, localPort: 16379)
        let (workspace, io) = try makeWorkspace(tunnels: [f1, f2])
        let window = hostTunnelsPane(workspace: workspace)
        defer { window.close() }

        // Flat mode (no group headers):
        // Row 0 ("Alpha"): y ≈ 8..53 (center ~30)
        // Row 1 ("Beta"):  y ≈ 56..101 (center ~78)
        sendMouseSequence(window: window, points: [
            sidebarPoint(in: window, topOffsetY: 30),
            sidebarPoint(in: window, topOffsetY: 55),
            sidebarPoint(in: window, topOffsetY: 90),
            sidebarPoint(in: window, topOffsetY: 140),
        ])
        XCTAssertEqual(workspace.store.items.map(\.id), [f2.id, f1.id])
        XCTAssertEqual(ConfigStore(io: io).config.tunnels.map(\.id), [f2.id, f1.id])

        // Read-only newer-schema config disables drag reorder while preserving click selection.
        let dir = try makeTempDir("readonly")
        let v4URL = dir.appendingPathComponent("config.json")
        let encoder = JSONEncoder()
        let encodedV3 = try encoder.encode(AppConfig(tunnels: [f1, f2]))
        var rawObject = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedV3) as? [String: Any])
        rawObject["version"] = 4
        let v4Data = try JSONSerialization.data(withJSONObject: rawObject)
        try v4Data.write(to: v4URL)
        let roConfigStore = ConfigStore(io: ConfigFileIO(fileURL: v4URL))
        XCTAssertTrue(roConfigStore.isReadOnly)
        XCTAssertEqual(roConfigStore.config.tunnels.map(\.id), [f1.id, f2.id])
        let roStore = TunnelStore(configStore: roConfigStore, enableSystemMonitors: false)
        let roWorkspace = TunnelWorkspaceModel(
            store: roStore,
            configStore: roConfigStore,
            localizer: Localizer(language: .english)
        )
        let roWindow = hostTunnelsPane(workspace: roWorkspace)
        defer { roWindow.close() }

        sendMouseSequence(window: roWindow, points: [
            sidebarPoint(in: roWindow, topOffsetY: 30),
            sidebarPoint(in: roWindow, topOffsetY: 85),
        ])
        XCTAssertEqual(roWorkspace.store.items.map(\.id), [f1.id, f2.id])
        sendMouseSequence(window: roWindow, points: [sidebarPoint(in: roWindow, topOffsetY: 78)])
        XCTAssertEqual(roWorkspace.selectedTunnelID, f2.id)
    }
}
