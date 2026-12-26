import SwiftUI

/// The chats the lists of this session have shown, by ref, so an open thread has its header while its own answer is
/// on the way or fails. Kept in memory for one session.
@MainActor
final class KnownChats {
    private var chats: [String: Chat] = [:]

    subscript(ref: String) -> Chat? { chats[ref] }

    func add(_ listed: [Chat]) {
        for chat in listed { chats[chat.ref] = chat }
    }

    /// A search hit knows less of its chat than a list row, so it never replaces one.
    func add(_ hits: [SearchResult]) {
        for hit in hits where chats[hit.chat.ref] == nil { chats[hit.chat.ref] = Chat(hit.chat) }
    }
}

extension EnvironmentValues {
    @Entry var knownChats: KnownChats?
}
