import SwiftUI

/// Empties the field beside it, and is there only while the field holds something.
struct ClearButton: View {
    @Binding var text: String

    var body: some View {
        if !text.isEmpty {
            Button { text = "" } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Color.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            // The touch area reaches past the space the button takes, so the field's row stays as high as before.
            .padding(-8)
            .accessibilityLabel(Text("field.clear"))
        }
    }
}
