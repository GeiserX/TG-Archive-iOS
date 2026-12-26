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

    enum Page: CaseIterable { case first, hit, older, newer }

    @Test("A page of which nothing can be read is an error with Retry, not an empty chat, a hit that is gone, or an end",
          arguments: Page.allCases, [1, 49])
    func unreadable(_ page: Page, count: Int) async {
        // Messages 101 to 150 are there. The page in question holds others, and at first none has a date.
        let ids: ClosedRange<Int> = page == .newer ? 151...(150 + count) : (101 - count)...100
        let isReadable = Mutex(false)
        let server = MockServer { request in
            guard request.path == "/api/chats/r/messages" else { return .init(status: 404) }
            let asks: Page = request.query["after_id"] != nil ? .newer : request.query["before_id"] == nil ? .first
                : page == .hit ? .hit : page == .newer ? .first : .older
            guard asks == page else { return .json(Self.rows((101...150).reversed())) }
            return .json(Self.rows(ids.reversed(), date: isReadable.withLock { $0 } ? "2026-10-01T10:00:00Z" : "?"))
        }
        let model = model(server, anchor: page == .hit ? 100 : page == .newer ? 150 : nil)
        await model.open()
        if page == .older { await model.loadOlder() }
        if page == .newer { await model.loadNewer() }
        guard case .decoding = model.error else {
            Issue.record("no error: \(String(describing: model.error))")
            return
        }
        #expect(model.error?.canRetry == true && !model.missedAnchor)
        let isOpen = page == .older || page == .newer
        #expect(model.loaded == isOpen && model.window.messages.count == (isOpen ? 50 : 0))
        let asked = server.requests(to: "/api/chats/r/messages")
        #expect(asked.count == (isOpen ? 2 : 1), "it went on to another page")

        isReadable.withLock { $0 = true }
        await model.retry()
        #expect(server.requests(to: "/api/chats/r/messages").last?.query == asked.last?.query, "Retry asks elsewhere")
        #expect(model.error == nil && !model.missedAnchor)
        #expect(model.window.messages.count == (isOpen ? 50 + count : count))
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
        #expect(!model.loaded && model.window.messages.isEmpty, "the page went in after the session had ended")
    }

    @Test("A 401 on what the chat list loads beside its page ends the session once, and no page goes in",
          arguments: ["/api/archived/count", "/api/folders"])
    func listDetailsUnauthorized(path: String) async {
        let server = MockServer { request in
            if request.path == path { return .init(status: 401) }
            return request.path == "/api/chats"
                ? .json(#"{"chats": [{"ref": "a", "type": "private", "is_forum": 0}], "has_more": false}"#)
                : .json(#"{"count": 0, "folders": []}"#)
        }
        let list = ChatListModel(client: client(server))
        list.sessionEnded = { [recorder] in recorder.record($0) }
        await list.open(.init())
        #expect(recorder.clients.count == 1)
        #expect(list.chats.isEmpty, "the page went in after the session had ended")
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
        let screen = try chat(server, anchor: 20)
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

    @Test("A hit that is gone from an empty chat says so too")
    func goneFromAnEmptyChat() async throws {
        let server = MockServer { $0.path == "/api/chats/r/messages" ? .json("[]") : .init(status: 404) }
        let screen = try chat(server, anchor: 20)
        #expect(await screen.wait { $0.element { $0.contains(String(localized: "chat.hit.gone")) } != nil })
    }

    @Test("The notice leaves when a jump to the newest message has worked, not when one failed, and when the hit appears")
    func noticeEnds() async {
        let isDown = Mutex(true)
        let server = MockServer { request in
            guard request.path == "/api/chats/r/messages" else { return .init(status: 404) }
            if request.query["after_id"] != nil { return .json(Self.rows([9, 10])) }
            if request.query["before_id"] != nil { return .json(Self.rows([8, 7])) }
            return isDown.withLock { $0 } ? .init(status: 502) : .json(Self.rows([12, 11]))
        }
        let jumps = model(server, anchor: 9), pages = model(server, anchor: 9)
        await jumps.open()
        #expect(jumps.missedAnchor)
        await jumps.jumpToLatest()
        #expect(jumps.jumpFailed && jumps.missedAnchor)
        isDown.withLock { $0 = false }
        await jumps.jumpToLatest()
        #expect(!jumps.missedAnchor)

        await pages.open()
        #expect(pages.missedAnchor)
        await pages.loadNewer()
        #expect(pages.window.messages.contains { $0.id == 9 } && !pages.missedAnchor)
    }

    @Test("Jump to Latest keeps the notice until the newest message is there")
    func jumpButton() async throws {
        let gate = MockServer.Gate()
        let server = MockServer { request in
            guard request.path == "/api/chats/r/messages" else { return .init(status: 404) }
            func page(_ ids: ClosedRange<Int>, waits: Bool = false) -> MockServer.Response {
                var answer = MockServer.Response.json(Self.rows(ids.reversed()))
                if waits { answer.gate = gate }
                return answer
            }
            if let after = request.query["after_id"] { return after == "99" ? page(101...150) : page(151...200, waits: true) }
            return request.query["before_id"] != nil ? page(50...99) : page(251...300, waits: true)
        }
        let screen = try chat(server, anchor: 100)
        let notice = { screen.element { $0.contains(String(localized: "chat.hit.gone")) } }
        let jump = String(localized: "chat.jumpToLatest")
        #expect(await screen.wait { $0.element(jump) != nil && notice() != nil })
        #expect(try #require(screen.element(jump)).accessibilityActivate())
        #expect(await screen.wait { _ in server.requests.contains {
            $0.path == "/api/chats/r/messages" && $0.query["after_id"] == nil && $0.query["before_id"] == nil } })
        try await Task.sleep(for: .milliseconds(500))
        #expect(notice() != nil, "it left before the jump had worked")
        gate.open()
        #expect(await screen.wait { $0.element { $0.contains("Message 300") } != nil })
        #expect(await screen.wait { _ in notice() == nil }, "it stays at the newest message")
    }

    private func chat(_ server: MockServer, anchor: Int) throws -> HostedScreen {
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client(server))
        return try HostedScreen(NavigationStack { ChatView(session: session, ref: "r", title: "Chat", anchor: anchor) }
            .environment(FakeArchive.store(vault: MemoryVault())))
    }
}
