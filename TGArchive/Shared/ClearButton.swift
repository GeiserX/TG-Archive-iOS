import SwiftUI

/// Empties the field beside it, and is there only while the field holds something.
struct ClearButton: View {
    @Binding var text: String

    var body: some View {
        if !text.isEmpty {
            Button { text = "" } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Color.secondary)
                    .frame(minWidth: 28, minHeight: 28)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("field.clear"))
        }
    }
}
