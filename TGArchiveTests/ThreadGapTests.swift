import SwiftUI
import Synchronization
import Testing
@testable import TGArchive

/// What the app says when a page, a message or a session is missing, instead of showing less without a word.
@MainActor
@Suite("Thread gaps")
struct ThreadGapTests {
    private let recorder = SessionEndRecorder()

    private func model(_ server: MockServer, anchor: Int? = nil) -> ChatThreadModel {
        ChatThreadModel(client: client(server), ref: "r", anchor: anchor) { [recorder] in recorder.record($0) }
    }

    private func client(_ server: MockServer) -> APIClient {
        APIClient(server: server.address, cookie: "c", configuration: MockServer.configuration(), cache: MockServer.cache())
    }

    private nonisolated static func rows(_ ids: some Sequence<Int>, date: String = "2026-10-01T10:00:00Z") -> String {
        "[" + ids.map { #"{"id": \#($0), "date": "\#(date)", "text": "Message \#($0)"}"# }.joined(separator: ",") + "]"
    }

    /// Four messages that do not decode: none has a date.
    private nonisolated static let unreadable = MockServer.Response.json(rows(1...4, date: "?"))

    @Test("A short page of which nothing can be read is an error with Retry, not an empty chat or the start of one", arguments: [true, false])
    func unreadable(isFirst: Bool) async {
        let server = MockServer { request in
            guard request.path == "/api/chats/r/messages" else { return .init(status: 404) }
            return request.query["before_id"] == nil && !isFirst ? .json(Self.rows((5...54).reversed())) : Self.unreadable
        }
        let model = model(server)
        await model.open()
        if !isFirst { await model.loadOlder() }
        guard case .decoding = model.error else {
            Issue.record("no error: \(String(describing: model.error))")
            return
        }
        #expect(model.error?.canRetry == true)
        #expect(model.loaded != isFirst && model.window.hasOlder != isFirst)

        server.respond { $0.path == "/api/chats/r/messages" ? .json(Self.rows((1...4).reversed())) : .init(status: 404) }
        await model.retry()
        #expect(model.error == nil)
        #expect(model.window.messages.count == (isFirst ? 4 : 54))
    }

    @Test("A chat that is really empty is no error")
    func empty() async {
        let model = model(MockServer { $0.path == "/api/chats/r/messages" ? .json("[]") : .init(status: 404) })
        await model.open()
        #expect(model.loaded && model.error == nil)
    }

    @Test("A 401 on the chat's details alone ends the session")
    func detailsUnauthorized() async {
        let server = MockServer { $0.path == "/api/chats/r" ? .init(status: 401) : .json(Self.rows([1])) }
        let model = model(server)
        await model.open()
        #expect(recorder.clients.count == 1 && recorder.clients.first === model.client)
    }

    @Test("Retry after a failed pull to refresh asks for the first page, and after a failed next page for that one", arguments: [true, false])
    func retryOfTheList(refreshes: Bool) async {
        let fails = Mutex(false)
        let server = MockServer { _ in
            fails.withLock { $0 } ? .init(status: 502)
                : .json(#"{"chats": [{"ref": "a", "type": "private", "is_forum": 0}, {"ref": "b", "type": "private", "is_forum": 0}], "has_more": true}"#)
        }
        let list = ChatListModel(client: client(server), archived: true)
        await list.open(.init())
        fails.withLock { $0 = true }
        // The other failure comes first, so the last one has to count.
        if refreshes { await list.loadMore() } else { await list.refresh() }
        if refreshes { await list.refresh() } else { fails.withLock { $0 = false }; await list.retry(); fails.withLock { $0 = true }; await list.loadMore() }
        #expect(list.error != nil && list.chats.count == 2)
        fails.withLock { $0 = false }
        await list.retry()
        #expect(list.error == nil)
        #expect(server.requests.last?.query["offset"] ?? "0" == (refreshes ? "0" : "2"))
    }

    // MARK: - A hit that is gone

    @Test("A hit that is gone says so over the chat, until the reader closes it; one that is there says nothing", arguments: [true, false])
    func goneHit(isGone: Bool) async throws {
        let server = MockServer { request in
            guard request.path == "/api/chats/r/messages" else { return .init(status: 404) }
            if request.query["after_id"] != nil { return .json("[]") }
            return .json(Self.rows((1...20).reversed().filter { !isGone || $0 != 20 }))
        }
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client(server))
        let screen = try HostedScreen(NavigationStack { ChatView(session: session, ref: "r", title: "Chat", anchor: 20) }
            .environment(FakeArchive.store(vault: MemoryVault())))
        let notice = String(localized: "chat.hit.gone")
        #expect(await screen.wait { $0.element { $0.contains("Message 19") } != nil })
        guard isGone else {
            try await Task.sleep(for: .milliseconds(500))
            #expect(screen.element { $0.contains(notice) } == nil)
            return
        }
        #expect(await screen.wait { $0.element { $0.contains(notice) } != nil })
        #expect(try #require(screen.element(String(localized: "banner.dismiss"))).accessibilityActivate())
        #expect(await screen.wait { $0.element { $0.contains(notice) } == nil })
    }

    @Test("The notice about a hit that is gone leaves with the jump to the newest message")
    func jumpForgets() async {
        let model = model(MockServer { $0.path == "/api/chats/r/messages" ? .json(Self.rows((1...3).reversed())) : .init(status: 404) }, anchor: 9)
        await model.open()
        #expect(model.missedAnchor)
        model.forgetMissedAnchor()
        await model.jumpToLatest()
        #expect(!model.missedAnchor)
    }
}
