import Foundation
import Observation

/// One thread's pages. It opens at the newest page, or at an anchor (a search hit) with the messages before
/// it, then pages older with the date-and-id cursor and, after an anchor, newer by id. One load runs at a
/// time and ends with the caller's task, so leaving the screen cancels it. Only the jump to the newest page does not
/// wait for its turn: it calls off the load in flight.
@MainActor @Observable
final class ChatThreadModel {
    enum Direction: Equatable, Sendable {
        case first, older, newer
    }

    static let pageSize = 50

    let ref: String
    let topicID: Int?
    let anchor: Int?
    private(set) var window = MessageWindow()
    /// The chat's own row: its type decides whether sender names show, its title fills in a missing one.
    private(set) var chat: Chat?
    /// The first page arrived.
    private(set) var loaded = false
    /// The load in flight, if any.
    private(set) var loading: Direction?
    private(set) var error: APIError?
    /// The server answered 404: the chat is unknown or no longer visible to this login.
    private(set) var isUnavailable = false
    /// The message to open at did not come, so the thread opened without it.
    private(set) var missedAnchor = false

    @ObservationIgnored let client: APIClient
    /// Told about a 401, the only error that leaves the screen. The view points it at `SessionStore`.
    @ObservationIgnored var sessionEnded: @MainActor (APIClient) async -> Void
    @ObservationIgnored private var hasEnded = false
    @ObservationIgnored private var flight: Task<Void, Never>?
    /// What Retry repeats.
    @ObservationIgnored private(set) var failed: Direction?
    @ObservationIgnored private var retriedAt: ContinuousClock.Instant?

    init(client: APIClient, ref: String, topicID: Int? = nil, anchor: Int? = nil,
         sessionEnded: @escaping @MainActor (APIClient) async -> Void = { _ in }) {
        self.client = client
        self.ref = ref
        self.topicID = topicID
        self.anchor = anchor
        self.sessionEnded = sessionEnded
    }

    /// Sender names and avatars show in groups and supergroups, never in a private chat or a channel.
    var showsSenders: Bool {
        guard let type = chat?.type else { return false }
        return type != "private" && type != "channel"
    }

    /// Loads the first page once; coming back to the screen keeps what it shows. A load that the last visit called off can
    /// still wind down then, and brings no page any more.
    func open() async {
        while !loaded, let flight {
            await flight.value
            // It ended on its own, with an error that has a Retry.
            if error != nil { return }
        }
        guard !Task.isCancelled, !loaded, loading == nil, !isUnavailable else { return }
        await load(.first)
    }

    /// The page before the oldest message, when the server has one. The page that came waits for `ready` before it
    /// joins the window.
    func loadOlder(when ready: @escaping @MainActor () async -> Void = {}) async {
        guard loaded, window.hasOlder, loading == nil, error == nil else { return }
        await load(.older, when: ready)
    }

    /// The page after the newest message, in a thread opened at an anchor. When some of it goes above the last message,
    /// it waits for `ready` too.
    func loadNewer(when ready: @escaping @MainActor () async -> Void = {}) async {
        guard loaded, window.hasNewer, loading == nil, error == nil else { return }
        await load(.newer, when: ready)
    }

    /// Leaves an anchored thread for the newest page. A page still on its way belongs to the thread it leaves, so that
    /// load is called off and adds nothing. A jump called off itself leaves the load of the next one alone.
    func jumpToLatest() async {
        while !Task.isCancelled, let flight {
            flight.cancel()
            await flight.value
        }
        guard !Task.isCancelled else { return }
        await load(.first, newest: true)
    }

    /// The load that failed is the page above.
    var olderFailed: Bool { error != nil && failed == .older }

    /// The load that failed is the jump to the newest page.
    var jumpFailed: Bool { error != nil && failed == .first && loaded }

    /// Clears the error, so the spinner above asks again. When that fails at once, the error waits long enough for the
    /// spinner to be seen.
    func forgetError() {
        error = nil
        retriedAt = .now
    }

    /// Repeats the load that failed, if it is still the last word: a jump can have led past it. The error stays until the
    /// answer. A page waits for `ready` as the first time, with the error gone, so that the banner leaves before the page
    /// goes in.
    func retry(when ready: @escaping @MainActor () async -> Void = {}) async {
        guard loading == nil, error != nil, let failed else { return }
        await load(failed, when: ready)
    }

    /// The reader closed the notice about the missing message, or went to the newest one.
    func forgetMissedAnchor() { missedAnchor = false }

    // MARK: - Loading

    private func load(_ direction: Direction, newest: Bool = false,
                      when ready: @escaping @MainActor () async -> Void = {}) async {
        loading = direction
        let task = Task { await fetch(direction, newest: newest, when: ready) }
        flight = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func fetch(_ direction: Direction, newest: Bool, when ready: @MainActor () async -> Void) async {
        defer {
            loading = nil
            flight = nil
        }
        do {
            switch direction {
            case .first:
                // An anchor opens on the page that holds it: ids below anchor + 1, newest first. No id is above the
                // largest one, so there the newest page does.
                var cursor = MessageCursor.newest
                if !newest, !loaded, let anchor, anchor < .max { cursor = .beforeID(anchor + 1) }
                let needsChat = chat == nil
                async let info: Chat? = needsChat ? optionalChat() : nil
                var page: MessagePage = try await client.get(endpoint(cursor))
                try check(page, goesOn: !page.messages.isEmpty)
                // The hit is gone, and everything before it too.
                if cursor != .newest, page.messages.isEmpty {
                    cursor = .newest
                    page = try await client.get(endpoint(cursor))
                    try check(page, goesOn: !page.messages.isEmpty)
                }
                let row = await info
                guard !Task.isCancelled, !hasEnded else { return }
                if let row { chat = row }
                window = cursor == .newest
                    ? MessageWindow(newest: page.messages, full: isFull(page))
                    : MessageWindow(anchored: page.messages)
                if newest { missedAnchor = false } else if !loaded, let anchor { missedAnchor = !holds(anchor) }
                loaded = true
            case .older:
                guard let cursor = window.olderCursor else { return }
                let page: MessagePage = try await client.get(endpoint(cursor))
                var next = window
                next.addOlder(page.messages, full: isFull(page))
                try check(page, goesOn: next.olderCursor != cursor)
                await ready()
                guard !Task.isCancelled else { return }
                window = next
                if let anchor, holds(anchor) { missedAnchor = false }
            case .newer:
                guard let cursor = window.newerCursor else { return }
                let page: MessagePage = try await client.get(endpoint(cursor))
                var next = window
                next.addNewer(page.messages, full: isFull(page))
                try check(page, goesOn: next.newerCursor != cursor)
                let retried = error
                if window.takesAmong(page.messages) {
                    error = nil
                    await ready()
                }
                guard !Task.isCancelled else {
                    // The page is still missing, and only Retry asks for it again.
                    error = retried
                    return
                }
                window = next
                if let anchor, holds(anchor) { missedAnchor = false }
            }
            error = nil
            failed = nil
            retriedAt = nil
        } catch {
            if let retriedAt { try? await Task.sleep(until: retriedAt + RetryButton.shows) }
            retriedAt = nil
            guard !error.isCancellation, !Task.isCancelled else { return }
            await fail(error, direction: newest ? .first : direction)
        }
    }

    private func fail(_ error: APIError, direction: Direction) async {
        switch error {
        case .unauthorized:
            await endSession()
        case .notFound:
            isUnavailable = true
            self.error = nil
        default:
            self.error = error
            failed = direction
        }
    }

    /// The chat's row, for its type and title. Its failure leaves the thread alone, and a 404 surfaces through the
    /// messages request made beside it. A 401 ends the session, whichever request gets it.
    private func optionalChat() async -> Chat? {
        do {
            return try await client.get(.chat(ref: ref))
        } catch {
            if error == .unauthorized { await endSession() }
            return nil
        }
    }

    /// Once: the messages and the chat's row can both get the 401.
    private func endSession() async {
        guard !hasEnded else { return }
        hasEnded = true
        await sessionEnded(client)
    }

    private func holds(_ id: Int) -> Bool { window.messages.contains { $0.id == id } }

    /// A page as long as asked may have more behind it. Messages that did not decode still count.
    private func isFull(_ page: MessagePage) -> Bool {
        page.messages.count + page.dropped >= Self.pageSize
    }

    /// A page of which nothing decodes would pass for an empty chat, for a hit that is gone, or for the end of the history
    /// on its side. A full page says that more is behind it: when it does not move the cursor, the same page would come
    /// again. Either would hide messages without a word, so it is an error with Retry.
    private func check(_ page: MessagePage, goesOn: Bool) throws(APIError) {
        if page.messages.isEmpty, page.dropped > 0 { throw .decoding("a page with \(page.dropped) messages, all dropped") }
        if isFull(page), !goesOn { throw .decoding("a full page of messages, \(page.dropped) dropped, moves no cursor") }
    }

    private func endpoint(_ cursor: MessageCursor) -> Endpoint {
        .messages(ref: ref, limit: Self.pageSize, cursor: cursor, topicID: topicID)
    }
}
