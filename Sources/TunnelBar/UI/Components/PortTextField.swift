import SwiftUI

struct PortTextField: View {
    let placeholder: String
    @Binding var text: String
    var isDisabled: Bool = false
    var onSubmit: () -> Void = {}
    var onEndEditing: () -> Void = {}

    @State private var fieldText: String
    @FocusState private var isFocused: Bool

    init(
        placeholder: String,
        text: Binding<String>,
        isDisabled: Bool = false,
        onSubmit: @escaping () -> Void = {},
        onEndEditing: @escaping () -> Void = {}
    ) {
        self.placeholder = placeholder
        self._text = text
        self.isDisabled = isDisabled
        self.onSubmit = onSubmit
        self.onEndEditing = onEndEditing
        self._fieldText = State(initialValue: Self.sanitize(text.wrappedValue))
    }

    var body: some View {
        TextField(
            "",
            text: $fieldText,
            prompt: Text(verbatim: placeholder).foregroundStyle(.tertiary)
        )
        .font(.system(size: 12.5, design: .monospaced))
        .textFieldStyle(.roundedBorder)
        .disabled(isDisabled)
        .focused($isFocused)
        .onSubmit(onSubmit)
        .onChange(of: fieldText) { _, newValue in
            let filtered = Self.sanitize(newValue)
            if fieldText != filtered {
                fieldText = filtered
            }
            if text != filtered {
                text = filtered
            }
        }
        .onChange(of: text) { _, newValue in
            let filtered = Self.sanitize(newValue)
            if fieldText != filtered {
                fieldText = filtered
            }
        }
        .onChange(of: isFocused) { wasFocused, nowFocused in
            if wasFocused, !nowFocused {
                onEndEditing()
            }
        }
    }

    nonisolated static func sanitize(_ raw: String) -> String {
        var result = ""
        result.reserveCapacity(5)
        for scalar in raw.unicodeScalars {
            if scalar.value >= 0x30 && scalar.value <= 0x39 {
                result.unicodeScalars.append(scalar)
            } else if scalar.value >= 0xFF10 && scalar.value <= 0xFF19,
                      let ascii = UnicodeScalar(scalar.value - 0xFF10 + 0x30)
            {
                result.unicodeScalars.append(ascii)
            }
            if result.count == 5 {
                break
            }
        }
        return result
    }
}
