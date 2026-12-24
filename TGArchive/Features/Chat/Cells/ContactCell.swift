import SwiftUI

/// A shared contact: the name and the phone number from `raw_data.contact`.
struct ContactCell: View {
    let contact: Contact?
    let footer: MessageFooter?
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 44

    private var name: String {
        let parts = [contact?.firstName?.nonBlank, contact?.lastName?.nonBlank].compactMap(\.self)
        return parts.isEmpty ? String(localized: "preview.kind.contact") : parts.joined(separator: " ")
    }

    /// Telegram keeps international numbers without the plus.
    static func phone(_ number: String?) -> String? {
        guard let number = number?.nonBlank else { return nil }
        return number.allSatisfy(\.isNumber) ? "+\(number)" : number
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle.fill")
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .font(.subheadline.weight(.semibold))
                CellLastLine(footer: footer) {
                    Text(verbatim: Self.phone(contact?.phoneNumber) ?? "")
                        .font(.caption)
                        .foregroundStyle(Color.bubbleMeta)
                        .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: MediaFrame.cardWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
