import AppKit
import Foundation
import Network

struct NetworkPathSnapshot: Equatable, Sendable {
    let isReachable: Bool
    let interfaceSignature: String

    static let reachableDefault = NetworkPathSnapshot(isReachable: true, interfaceSignature: "")
}

@MainActor
final class NetworkWakeMonitor {
    var onNetworkChange: ((NetworkPathSnapshot) -> Void)?
    var onWillSleep: (() -> Void)?
    var onDidWake: (() -> Void)?

    private let queue = DispatchQueue(label: AppIdentity.networkMonitorQueueLabel)
    private var pathMonitor: NWPathMonitor?
    private var lastSnapshot: NetworkPathSnapshot?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var isStarted = false

    func start() {
        guard !isStarted else { return }
        isStarted = true

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let snapshot = NetworkPathSnapshot(
                isReachable: path.status == .satisfied,
                interfaceSignature: path.availableInterfaces.map { "\($0.name):\($0.type)" }.sorted().joined(separator: ",")
            )
            Task { @MainActor [weak self] in
                guard let self, self.isStarted, self.lastSnapshot != snapshot else { return }
                self.lastSnapshot = snapshot
                self.onNetworkChange?(snapshot)
            }
        }
        monitor.start(queue: queue)
        pathMonitor = monitor

        let wsCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            wsCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.onWillSleep?() }
            },
            wsCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.onDidWake?() }
            },
        ]
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        pathMonitor?.cancel()
        pathMonitor = nil

        let wsCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach(wsCenter.removeObserver)
        workspaceObservers.removeAll()
    }
}
