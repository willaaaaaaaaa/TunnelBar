import AppKit
import Carbon.HIToolbox
import SwiftUI

extension Notification.Name {
    static let tunnelBarShortcutRecordingChanged = Notification.Name("TunnelBarShortcutRecordingChanged")
}

extension GlobalShortcut {
    static let supportedCarbonMask: UInt32 = UInt32(cmdKey | optionKey | controlKey | shiftKey)
    static let requiredPrimaryModifierMask: UInt32 = UInt32(cmdKey | optionKey | controlKey)

    static let modifierOnlyKeyCodes: Set<UInt32> = [
        UInt32(kVK_Command),
        UInt32(kVK_RightCommand),
        UInt32(kVK_Shift),
        UInt32(kVK_RightShift),
        UInt32(kVK_Option),
        UInt32(kVK_RightOption),
        UInt32(kVK_Control),
        UInt32(kVK_RightControl),
        UInt32(kVK_CapsLock),
        UInt32(kVK_Function),
    ]

    var normalizedModifiers: UInt32 {
        carbonModifiers & Self.supportedCarbonMask
    }

    var isValid: Bool {
        guard !Self.modifierOnlyKeyCodes.contains(keyCode) else { return false }
        return (normalizedModifiers & Self.requiredPrimaryModifierMask) != 0
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        return mask
    }

    static func from(event: NSEvent) -> GlobalShortcut? {
        let code = UInt32(event.keyCode)
        let mods = carbonModifiers(from: event.modifierFlags.intersection(.deviceIndependentFlagsMask))
        let candidate = GlobalShortcut(keyCode: code, carbonModifiers: mods)
        return candidate.isValid ? candidate : nil
    }

    var displayString: String {
        var result = ""
        let mods = normalizedModifiers
        if (mods & UInt32(controlKey)) != 0 { result += "⌃" }
        if (mods & UInt32(optionKey)) != 0 { result += "⌥" }
        if (mods & UInt32(shiftKey)) != 0 { result += "⇧" }
        if (mods & UInt32(cmdKey)) != 0 { result += "⌘" }
        result += Self.keyLabel(for: keyCode)
        return result
    }

    static func keyLabel(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: "A"
        case kVK_ANSI_B: "B"
        case kVK_ANSI_C: "C"
        case kVK_ANSI_D: "D"
        case kVK_ANSI_E: "E"
        case kVK_ANSI_F: "F"
        case kVK_ANSI_G: "G"
        case kVK_ANSI_H: "H"
        case kVK_ANSI_I: "I"
        case kVK_ANSI_J: "J"
        case kVK_ANSI_K: "K"
        case kVK_ANSI_L: "L"
        case kVK_ANSI_M: "M"
        case kVK_ANSI_N: "N"
        case kVK_ANSI_O: "O"
        case kVK_ANSI_P: "P"
        case kVK_ANSI_Q: "Q"
        case kVK_ANSI_R: "R"
        case kVK_ANSI_S: "S"
        case kVK_ANSI_T: "T"
        case kVK_ANSI_U: "U"
        case kVK_ANSI_V: "V"
        case kVK_ANSI_W: "W"
        case kVK_ANSI_X: "X"
        case kVK_ANSI_Y: "Y"
        case kVK_ANSI_Z: "Z"
        case kVK_ANSI_0: "0"
        case kVK_ANSI_1: "1"
        case kVK_ANSI_2: "2"
        case kVK_ANSI_3: "3"
        case kVK_ANSI_4: "4"
        case kVK_ANSI_5: "5"
        case kVK_ANSI_6: "6"
        case kVK_ANSI_7: "7"
        case kVK_ANSI_8: "8"
        case kVK_ANSI_9: "9"
        case kVK_ANSI_Minus: "-"
        case kVK_ANSI_Equal: "="
        case kVK_ANSI_LeftBracket: "["
        case kVK_ANSI_RightBracket: "]"
        case kVK_ANSI_Backslash: "\\"
        case kVK_ANSI_Semicolon: ";"
        case kVK_ANSI_Quote: "'"
        case kVK_ANSI_Comma: ","
        case kVK_ANSI_Period: "."
        case kVK_ANSI_Slash: "/"
        case kVK_ANSI_Grave: "`"
        case kVK_Space: "␣"
        case kVK_Return: "↩"
        case kVK_Tab: "⇥"
        case kVK_Delete: "⌫"
        case kVK_ForwardDelete: "⌦"
        case kVK_Escape: "⎋"
        case kVK_LeftArrow: "←"
        case kVK_RightArrow: "→"
        case kVK_UpArrow: "↑"
        case kVK_DownArrow: "↓"
        case kVK_Home: "↖"
        case kVK_End: "↘"
        case kVK_PageUp: "⇞"
        case kVK_PageDown: "⇟"
        case kVK_F1: "F1"
        case kVK_F2: "F2"
        case kVK_F3: "F3"
        case kVK_F4: "F4"
        case kVK_F5: "F5"
        case kVK_F6: "F6"
        case kVK_F7: "F7"
        case kVK_F8: "F8"
        case kVK_F9: "F9"
        case kVK_F10: "F10"
        case kVK_F11: "F11"
        case kVK_F12: "F12"
        case kVK_F13: "F13"
        case kVK_F14: "F14"
        case kVK_F15: "F15"
        case kVK_F16: "F16"
        case kVK_F17: "F17"
        case kVK_F18: "F18"
        case kVK_F19: "F19"
        case kVK_F20: "F20"
        default: "#\(keyCode)"
        }
    }
}

@MainActor
final class GlobalHotKeyManager {
    private static let hotKeySignature: OSType = 0x5442_484B // 'TBHK'
    private static let hotKeyID: UInt32 = 1

    private let onTrigger: @MainActor () -> Void
    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?
    private var desiredShortcut: GlobalShortcut?
    private var isSuspended = false
    private(set) var registeredShortcut: GlobalShortcut?

    init(onTrigger: @escaping @MainActor () -> Void) {
        self.onTrigger = onTrigger
    }

    deinit {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    @discardableResult
    func update(shortcut: GlobalShortcut?) -> Bool {
        desiredShortcut = shortcut
        return applyRegistration()
    }

    func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        _ = applyRegistration()
    }

    func stop() {
        desiredShortcut = nil
        unregisterHotKey()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    @discardableResult
    private func applyRegistration() -> Bool {
        unregisterHotKey()
        guard !isSuspended, let shortcut = desiredShortcut else {
            return true
        }
        guard shortcut.isValid else {
            return false
        }
        guard installEventHandlerIfNeeded() else {
            return false
        }

        let identifier = EventHotKeyID(signature: Self.hotKeySignature, id: Self.hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.normalizedModifiers,
            identifier,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else {
            return false
        }
        hotKeyRef = ref
        registeredShortcut = shortcut
        return true
    }

    private func unregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        registeredShortcut = nil
    }

    private func installEventHandlerIfNeeded() -> Bool {
        if eventHandlerRef != nil { return true }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.carbonHotKeyCallback,
            1,
            &eventSpec,
            userData,
            &eventHandlerRef
        )
        return status == noErr
    }

    private func handleCarbonHotKeyEvent() {
        guard !isSuspended else { return }
        onTrigger()
    }

    private static let carbonHotKeyCallback: EventHandlerUPP = { _, event, userData in
        guard let event, let userData else { return OSStatus(eventNotHandledErr) }
        var incomingID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &incomingID
        )
        guard status == noErr,
              incomingID.signature == GlobalHotKeyManager.hotKeySignature,
              incomingID.id == GlobalHotKeyManager.hotKeyID
        else {
            return OSStatus(eventNotHandledErr)
        }
        let manager = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
        Task { @MainActor in
            manager.handleCarbonHotKeyEvent()
        }
        return noErr
    }
}

struct ShortcutRecorderButton: View {
    @Environment(Localizer.self) private var localizer

    @Binding var shortcut: GlobalShortcut?
    var isDisabled: Bool = false

    @State private var isRecording = false
    @State private var showModifierHint = false
    @State private var keyMonitor: Any?
    @State private var hintTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 6) {
            if showModifierHint && isRecording {
                Text(verbatim: localizer("general.shortcut.requires_modifier"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(StatusPalette.signalAmber)
                    .lineLimit(1)
            }

            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Group {
                    if isRecording {
                        Text(verbatim: localizer("general.shortcut.recording"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    } else if let shortcut {
                        Text(verbatim: shortcut.displayString)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.primary)
                    } else {
                        Text(verbatim: localizer("general.shortcut.record"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .recessedWellSurface(
                    cornerRadius: 6,
                    tintOverlay: isRecording ? Color.accentColor.opacity(0.10) : nil,
                    borderTint: isRecording ? Color.accentColor.opacity(0.65) : nil
                )
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .accessibilityLabel(Text(verbatim: localizer("general.field.global_shortcut")))
            .accessibilityValue(Text(verbatim: shortcut?.displayString ?? localizer("general.shortcut.record")))

            if shortcut != nil && !isRecording {
                Button {
                    shortcut = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                .help(localizer("general.shortcut.clear"))
                .accessibilityLabel(Text(verbatim: localizer("general.shortcut.clear")))
            }
        }
        .onChange(of: isDisabled) { _, disabled in
            if disabled { stopRecording() }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        guard !isDisabled, !isRecording else { return }
        isRecording = true
        showModifierHint = false
        NotificationCenter.default.post(name: .tunnelBarShortcutRecordingChanged, object: true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == UInt16(kVK_Escape), mods.isEmpty {
                stopRecording()
                return nil
            }
            if (event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete)), mods.isEmpty {
                shortcut = nil
                stopRecording()
                return nil
            }
            if GlobalShortcut.modifierOnlyKeyCodes.contains(UInt32(event.keyCode)) {
                return nil
            }
            if let captured = GlobalShortcut.from(event: event) {
                shortcut = captured
                stopRecording()
            } else {
                flashModifierHint()
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        hintTask?.cancel()
        hintTask = nil
        showModifierHint = false
        if isRecording {
            isRecording = false
            NotificationCenter.default.post(name: .tunnelBarShortcutRecordingChanged, object: false)
        }
    }

    private func flashModifierHint() {
        showModifierHint = true
        hintTask?.cancel()
        hintTask = Task {
            try? await Task.sleep(for: .milliseconds(1_400))
            guard !Task.isCancelled else { return }
            showModifierHint = false
        }
    }
}
