import AppKit
import SwiftUI

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State = .followsWindowActiveState
    var isEmphasized: Bool = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = isEmphasized
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
        nsView.isEmphasized = isEmphasized
    }
}

struct LocalizedRootView<Content: View>: View {
    let localizer: Localizer
    let content: Content

    init(localizer: Localizer, @ViewBuilder content: () -> Content) {
        self.localizer = localizer
        self.content = content()
    }

    var body: some View {
        content
            .environment(localizer)
            .environment(\.locale, localizer.locale)
    }
}
