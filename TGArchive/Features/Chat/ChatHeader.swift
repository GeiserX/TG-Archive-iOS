import SwiftUI

/// The chat's header in the navigation bar: its avatar, its title and, when the archive knows one, a second line.
struct ChatHeader: View {
    let title: String
    /// The thread's own answer, or what the list had. Nil when neither is there.
    let chat: Chat?
    let ref: String
    /// One topic of a forum: the title is the topic's, and the second line names the forum.
    let isTopic: Bool

    var body: some View {
        HStack(spacing: 8) {
            avatar
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if chat?.showsDeletedAccountMarker == true {
                    DeletedAccountMarker()
                } else if let chat, let subtitle = Self.subtitle(of: chat, isTopic: isTopic) {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(Color.bubbleMeta)
                        .lineLimit(1)
                }
            }
        }
        // The bar keeps its height at every text size. Holding a finger on it shows the title large.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("chat.header")
        .accessibilityShowsLargeContentViewer { Text(verbatim: title) }
    }

    @ViewBuilder
    private var avatar: some View {
        if let chat {
            AvatarView(endpoint: chat.avatarURL == nil ? nil : .avatar(ref: ref), title: chat.displayTitle, seed: ref,
                       size: 34, largest: 34)
        } else {
            // No initials that a photo then replaces: the chat's row says in a moment which it is.
            Circle().fill(.quaternary).frame(width: 34, height: 34).accessibilityHidden(true)
        }
    }

    /// Only what the archive holds: the forum of a topic, the size of a group or a channel, a person's
    /// username. Never a presence, which an archive cannot know.
    nonisolated static func subtitle(of chat: Chat, isTopic: Bool) -> String? {
        if isTopic { return chat.displayTitle.nonBlank }
        switch chat.type {
        case "private":
            return chat.username?.nonBlank.map { "@\($0)" }
        case "channel":
            return count(chat).map { String(AttributedString(localized: "chat.subscribers \($0)").characters) }
        default:
            return count(chat).map { String(AttributedString(localized: "chat.members \($0)").characters) }
        }
    }

    private nonisolated static func count(_ chat: Chat) -> Int? {
        chat.participantsCount.flatMap { $0 > 0 ? $0 : nil }
    }
}
