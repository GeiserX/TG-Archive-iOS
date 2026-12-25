import SwiftUI
import Testing
import UIKit
@testable import TGArchive

/// A search hit stays where the thread opened it, whatever pages come in later. A forum can be archived topic by
/// topic, so the page of newer ids brings messages that belong above the hit.
@MainActor
@Suite("Place of a search hit", .serialized)
struct HitPlaceTests {
    enum Neighbour: CaseIterable, Sendable { case plain, tall, album }

    /// A forum of four topics. Three run at the same time, ten minutes from message to message and three minutes from
    /// topic to topic: 1 to 40, 41 to 80 and 81 to 120. Messages 121 to 140 are the oldest.
    private struct Forum: Sendable {
        /// In the second topic, so the page it opens on has later messages of the first one under it.
        let hit: Int
        let neighbour: Neighbour

        private var place: Int { (hit - 1) % 40 }

        private func minutes(_ id: Int) -> Int {
            if id > 120 { return 200 + (id - 121) * 10 }
            // The first topic's message above the hit is tall, or an album with the ones before it.
            if isBeside(id) { return 480 + place * 10 }
            return 480 + ((id - 1) % 40) * 10 + (id - 1) / 40 * 3
        }

        private func isBeside(_ id: Int) -> Bool {
            switch neighbour {
            case .plain: false
            case .tall: id == place + 1
            case .album: (max(1, place - 1)...place + 1).contains(id)
            }
        }

        private func message(_ id: Int) -> String {
            let start = #"{"id": \#(id), "date": "2026-02-01T\#(String(format: "%02d:%02d", minutes(id) / 60, minutes(id) % 60)):00Z", "sender_id": \#(id / 41 + 1), "#
            if isBeside(id), neighbour == .album {
                return start + #""raw_data": {"grouped_id": "7"}, "media": {"id": "\#(id)_photo", "type": "photo", "#
                    + #""url": "/media/r/\#(id)_photo", "width": 600, "height": 1000}}"#
            }
            let text = isBeside(id) ? (1...25).map { "Line \($0)" }.joined(separator: "\\n") : "Message \(id)."
            return start + #""text": "\#(text)"}"#
        }

        /// The server's rules: ids above one by id, ids below one by id, and before a date by date. Newest first.
        func page(_ query: [String: String]) -> String {
            let ids: [Int]
            if let after = query["after_id"].flatMap({ Int($0) }) {
                ids = (1...140).filter { $0 > after }.prefix(50).reversed()
            } else if let before = query["before_id"].flatMap({ Int($0) }) {
                ids = query["before_date"] == nil
                    ? (1...140).filter { $0 < before }.suffix(50).reversed()
                    : (1...140).filter { (minutes($0), $0) < (minutes(before), before) }
                        .sorted { (minutes($0), $0) > (minutes($1), $1) }.prefix(50).map(\.self)
            } else {
                ids = []
            }
            return "[\(ids.map(message).joined(separator: ","))]"
        }
    }

    /// 60 is in the middle of the thread; above 42 there are only two messages, so the page above is asked for too.
    @Test("Late pages above, below and around it move nothing", arguments: [42, 60], Neighbour.allCases)
    func stays(hit: Int, beside neighbour: Neighbour) async throws {
        let forum = Forum(hit: hit, neighbour: neighbour)
        let server = MockServer { request in
            switch request.path {
            case "/api/chats/r/messages":
                let isFirst = request.query["after_id"] == nil && request.query["before_date"] == nil
                return .init(headers: ["Content-Type": "application/json"], body: Data(forum.page(request.query).utf8),
                             delay: isFirst ? 0 : 1.5)
            case "/api/chats/r": return .json(#"{"ref": "r", "type": "group", "title": "Maker Space", "is_forum": 1}"#)
            default: return .init(status: 404)
            }
        }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let screen = try HostedScreen(NavigationStack { ChatView(session: session, ref: "r", title: "Maker Space", anchor: hit) }
            .environment(FakeArchive.store(vault: MemoryVault())))
        let frame = { (id: Int) in screen.element { $0.hasPrefix("Message \(id).") }?.accessibilityFrame }
        #expect(await screen.wait { _ in frame(hit) != nil })
        // The first placement takes 1.2 s. The page of newer ids is asked for after it.
        try await Task.sleep(for: .seconds(1.6))
        let before = try #require(frame(hit), "the thread did not open at the hit")
        #expect(screen.window.bounds.contains(before))

        // The third topic's next message goes right under the hit, so the hit's neighbours show that the page is in.
        for _ in 0..<300 where frame(hit + 40) == nil && frame(hit) != nil { try await Task.sleep(for: .milliseconds(20)) }
        // The pages after that one.
        try await Task.sleep(for: .seconds(4))
        let after = try #require(frame(hit), "the hit left the screen")
        #expect(frame(hit + 40) != nil, "the late page is not in")
        #expect(abs(after.maxY - before.maxY) <= 2, "the hit moved from \(before) to \(after)")
    }
}
