import Foundation

/// The part of a thread the app holds: messages oldest first, and whether the server has more on either side.
///
/// The server answers newest first and orders a page by date, then id; ids are not a time order (an imported
/// message can be older than a message with a lower id). Every page is therefore merged by id, the newer copy
/// winning, and the whole window is kept sorted by date, then id.
struct MessageWindow: Equatable, Sendable {
    private(set) var messages: [Message] = []
    /// Older messages exist past the first one.
    private(set) var hasOlder = false
    /// Newer messages exist past the last one: only when the thread was opened at an anchor.
    private(set) var hasNewer = false
    /// The highest id up to which the pages by id have come. A page by date can hold a much higher one.
    private var newestID: Int?
    /// The oldest message up to which the pages by date have come. A page by id can hold a much older one.
    private(set) var oldest: Message?

    init() {}

    /// The newest page of a thread. `full` is true when the page came back as long as asked, so more may exist.
    init(newest page: [Message], full: Bool) {
        merge(page)
        newestID = page.map(\.id).max()
        oldest = messages.first
        hasOlder = full
        hasNewer = false
    }

    /// The page that holds an anchor and the messages before it. Newer messages are assumed until a page
    /// of them comes back short. Older ones are assumed too: the page is cut by id, so a short one does not say
    /// that no message with a higher id has an earlier date.
    init(anchored page: [Message]) {
        merge(page)
        newestID = page.map(\.id).max()
        oldest = messages.first
        hasOlder = !page.isEmpty
        hasNewer = true
    }

    /// Adds an older page.
    mutating func addOlder(_ page: [Message], full: Bool) {
        merge(page)
        oldest = (page + [oldest].compactMap(\.self)).min { ($0.date, $0.id) < ($1.date, $1.id) }
        hasOlder = full
    }

    /// Adds a newer page.
    mutating func addNewer(_ page: [Message], full: Bool) {
        merge(page)
        newestID = (page.map(\.id) + [newestID].compactMap(\.self)).max()
        hasNewer = full
    }

    /// The cursor for the page of older messages: a date and id, as the server pages. It goes on where the last page by
    /// date ended. A page of newer ids can bring an imported message with a far older date: going on from that would
    /// skip every message between.
    var olderCursor: MessageCursor? {
        oldest.map { .before(date: $0.date, id: $0.id) }
    }

    /// The cursor for the page of newer ids; the server's `after_id` bound is by id. It goes on where the last page by
    /// id ended. An older page comes by date and can hold higher ids, as in a forum archived topic by topic: going on
    /// from those would skip every message between.
    var newerCursor: MessageCursor? {
        newestID.map { .after(id: $0) }
    }

    /// Whether a page puts a message between those held, or above them. A page of newer ids can: ids are not a time
    /// order, as in a forum archived topic by topic.
    func takesAmong(_ page: [Message]) -> Bool {
        guard let last = messages.last else { return false }
        let held = Set(messages.map(\.id))
        return page.contains { !held.contains($0.id) && ($0.date, $0.id) < (last.date, last.id) }
    }

    /// Merges a page without duplicates: a message already held is replaced by the copy just read.
    mutating func merge(_ page: [Message]) {
        guard !page.isEmpty else { return }
        var byID: [Int: Message] = [:]
        for message in messages { byID[message.id] = message }
        for message in page { byID[message.id] = message }
        messages = byID.values.sorted { lhs, rhs in
            lhs.date == rhs.date ? lhs.id < rhs.id : lhs.date < rhs.date
        }
    }

    /// True when the message at `index` is the first of its local day, so a day header goes above it.
    func startsDay(at index: Int, calendar: Calendar = .current) -> Bool {
        guard messages.indices.contains(index) else { return false }
        guard index > 0 else { return true }
        return !calendar.isDate(messages[index].date, inSameDayAs: messages[index - 1].date)
    }

    /// True when the message at `index` starts a run of one sender's messages: the sender's name and avatar
    /// go on it. A new day, a service row or another sender starts a run.
    func startsRun(at index: Int, calendar: Calendar = .current) -> Bool {
        guard messages.indices.contains(index) else { return false }
        guard index > 0, !startsDay(at: index, calendar: calendar) else { return true }
        let previous = messages[index - 1]
        let current = messages[index]
        if previous.isService || current.isService { return true }
        if previous.isOutgoing != current.isOutgoing { return true }
        return previous.senderKey != current.senderKey
    }
}

extension Message {
    /// A row the archive kept for a chat event: a join, a title change, a topic made.
    var isService: Bool {
        rawData?.serviceType != nil || rawData?.actionType != nil
    }

    /// The sender's name as the archive stored it, else the current first and last name.
    var senderDisplayName: String? {
        if let name = senderName?.nonBlank { return name }
        let name = [firstName?.nonBlank, lastName?.nonBlank].compactMap(\.self).joined(separator: " ")
        return name.isEmpty ? nil : name
    }

    /// The name over a group message: the sender's name, else "Deleted account" for a sender the archive saw
    /// deleted with no name left, else nil (no name line, as before the archive recorded deletions).
    var senderTitle: String? {
        senderDisplayName ?? (senderAccountDeletedAt == nil ? nil : String(localized: "chat.deletedAccount"))
    }

    /// The sender's account was deleted and the name shown is the one the archive kept.
    var showsSenderDeletedMarker: Bool {
        senderAccountDeletedAt != nil && senderDisplayName != nil
    }

    /// A service row's sentence: the one the archive stored, else one worded from the action with the server's
    /// table and the sender's name, else nil (the capsule shows its glyph alone).
    var serviceSentence: String? {
        text?.nonBlank ?? ServiceText.sentence(action: rawData?.actionType, title: rawData?.newTitle,
                                               actor: senderDisplayName)
    }

    /// Who sent it, for grouping a run; channel posts have no sender id and group by name.
    fileprivate var senderKey: String {
        senderID.map(String.init) ?? senderDisplayName ?? ""
    }
}
