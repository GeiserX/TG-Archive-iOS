import Foundation

/// Every screen the Chats and Search stacks push. Values only, so a path survives being rebuilt.
enum Route: Hashable, Sendable {
    /// A thread. `topicID` opens one forum topic; `anchor` opens the thread at a message (a search hit).
    case chat(ref: String, title: String? = nil, topicID: Int? = nil, anchor: Int? = nil)
    /// The topics of a forum chat.
    case topics(ref: String, title: String)
    /// The archived chats: the same list with `archived=true`.
    case archived

    /// A thread, which an iPad opens beside the list. The other screens are lists, and go on the sidebar's stack.
    var isChat: Bool {
        if case .chat = self { true } else { false }
    }

    /// True when both lead to the same screen. Titles are left out: a refreshed list can carry a chat's new
    /// title while the open chat keeps the one it was opened with.
    func isSameScreen(as other: Route?) -> Bool {
        guard let other else { return false }
        switch (self, other) {
        case let (.chat(ref, _, topicID, anchor), .chat(otherRef, _, otherTopicID, otherAnchor)):
            return ref == otherRef && topicID == otherTopicID && anchor == otherAnchor
        case let (.topics(ref, _), .topics(otherRef, _)):
            return ref == otherRef
        case (.archived, .archived):
            return true
        default:
            return false
        }
    }
}
