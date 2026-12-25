import AppKit

@main
enum TunnelBarMain {
    @MainActor static let delegate = AppDelegate()

    @MainActor
    static func main() {
        _ = SSHAskPassHelper.runIfAskPassMode()
        _ = ControlCLI.runIfCLIMode(arguments: CommandLine.arguments)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
    }
}
