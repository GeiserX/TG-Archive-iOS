import Foundation
import Testing
import UIKit
@testable import TGArchive

/// "Try the demo": the bundled archive answers the routes the app calls, through an ordinary `APIClient`, and
/// the demo session never touches the Keychain or a server.
@MainActor
@Suite("Demo archive")
struct DemoArchiveTests {
    private let client = DemoArchive.client()
    private static let hikers = "C9uWzfb7MCkzaP28_9kOKA"
    private static let forum = "UtB4DrfIxOJyfIL1mRcO0w"
    private static let deleted = "Wr3nOakh0llowGoneDem0A"
    private static let juniper = "bn9xLPViyAyVGYJEkdhCkg"
    private static let bookClub = "62CLdN3oC13zajv4KawzYw"

    @Test("The chat list, the archived list, the folders and the figures decode")
    func lists() async throws {
        let page: ChatsPage = try await client.get(.chats())
        #expect(page.chats.count == 15)
        #expect(page.chats.first?.ref == Self.hikers)
        #expect(!page.hasMore)
        let archived: ChatsPage = try await client.get(.chats(archived: true))
        #expect(archived.chats.count == 1)
        let count: ArchivedCount = try await client.get(.archivedCount)
        #expect(count.count == 1)
        let folders: FolderList = try await client.get(.folders)
        #expect(folders.folders.map(\.id) == [2, 3])
        let friends: ChatsPage = try await client.get(.chats(folderID: 2))
        #expect(friends.chats.count == 6)
        #expect(friends.chats.allSatisfy { $0.type == "private" })
        let found: ChatsPage = try await client.get(.chats(search: "book"))
        #expect(found.chats.map(\.ref) == ["62CLdN3oC13zajv4KawzYw"])
        let stats: ArchiveStats = try await client.get(.stats)
        #expect(stats.messages == 413)
    }

    @Test("A thread pages back by date to its oldest message, and every message decodes")
    func paging() async throws {
        var page: MessagePage = try await client.get(.messages(ref: Self.hikers, limit: 30))
        #expect(page.messages.count == 30)
        #expect(page.dropped == 0)
        var seen = page.messages.map(\.id)
        while let last = page.messages.last {
            page = try await client.get(.messages(ref: Self.hikers, limit: 30, cursor: .before(date: last.date, id: last.id)))
            #expect(page.dropped == 0)
            seen += page.messages.map(\.id)
        }
        #expect(seen.count == 76)
        #expect(Set(seen).count == seen.count, "a page repeated a message")
    }

    @Test("The id cursors around a search hit, and a forum topic")
    func cursors() async throws {
        let before: MessagePage = try await client.get(.messages(ref: Self.hikers, limit: 5, cursor: .beforeID(1250)))
        #expect(before.messages.map(\.id) == [1249, 1248, 1247, 1246, 1245])
        let after: MessagePage = try await client.get(.messages(ref: Self.hikers, limit: 3, cursor: .after(id: 1250)))
        #expect(after.messages.map(\.id) == [1253, 1252, 1251])
        let topics: TopicList = try await client.get(.topics(ref: Self.forum))
        let events = try #require(topics.topics.first { $0.title == "Events" })
        let topic: MessagePage = try await client.get(.messages(ref: Self.forum, topicID: events.id))
        #expect(topic.messages.count == 9)
    }

    @Test("Search finds text in every chat, newest first, and opens nothing it did not find")
    func search() async throws {
        let page: SearchPage = try await client.get(.search(query: "trail"))
        #expect(!page.results.isEmpty)
        #expect(page.results.allSatisfy { $0.text?.localizedStandardContains("trail") == true })
        #expect(page.results.map(\.date) == page.results.map(\.date).sorted(by: >))
        #expect(page.indexed)
        let none: SearchPage = try await client.get(.search(query: "no such words anywhere"))
        #expect(none.results.isEmpty)
    }

    @Test("A contact who deleted their account keeps the name, in the list, the thread, groups and search")
    func deletedAccount() async throws {
        let page: ChatsPage = try await client.get(.chats())
        let wren = try #require(page.chats.first { $0.ref == Self.deleted })
        #expect(wren.displayTitle == "Wren Oakhollow")
        #expect(wren.showsDeletedAccountMarker)
        #expect(page.chats.filter(\.showsDeletedAccountMarker).map(\.ref) == [Self.deleted])
        let chat: Chat = try await client.get(.chat(ref: Self.deleted))
        #expect(chat.showsDeletedAccountMarker)

        let thread: MessagePage = try await client.get(.messages(ref: Self.deleted))
        #expect(thread.messages.count == 4)
        let incoming = thread.messages.filter { !$0.isOutgoing }
        #expect(!incoming.isEmpty)
        #expect(thread.messages.filter(\.showsSenderDeletedMarker) == incoming)

        // Wren is in Book Club and Maker Space too; only Wren's messages there carry the marker.
        let bookClub: MessagePage = try await client.get(.messages(ref: "62CLdN3oC13zajv4KawzYw", limit: 500))
        let marked = bookClub.messages.filter(\.showsSenderDeletedMarker)
        #expect(!marked.isEmpty)
        #expect(marked.allSatisfy { $0.senderDisplayName == "Wren Oakhollow" })
        #expect(bookClub.messages.filter { $0.senderID == 7_100_009 }.count == marked.count)

        let found: SearchPage = try await client.get(.search(query: "lantern build"))
        let hit = try #require(found.results.first { $0.chat.ref == Self.deleted })
        #expect(hit.chat.showsDeletedAccountMarker)
    }

    @Test("Bundled media load: photos, a round video's still and file, a sticker; avatars and unknown routes are 404")
    func media() async throws {
        let request = client.request(for: .thumbnail(size: .large, ref: Self.hikers, key: "1274_photo"))
        let (data, response) = try await client.urlSession.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(UIImage(data: data) != nil)
        let still = try await client.urlSession.data(for: client.request(for: .thumbnail(size: .large, ref: Self.juniper,
                                                                                         key: "926_video_note")))
        #expect(UIImage(data: still.0) != nil, "the round video has no still")
        let sticker = try await client.urlSession.data(for: client.request(for: .media(ref: Self.juniper,
                                                                                       key: "924_sticker")))
        #expect((sticker.1 as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") == "image/webp")
        #expect(UIImage(data: sticker.0) != nil)
        let round = try await client.urlSession.data(for: client.request(for: .media(ref: Self.juniper,
                                                                                     key: "926_video_note")))
        #expect((round.1 as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") == "video/mp4")
        do {
            let _: Chat = try await client.get(.chat(ref: "not-a-chat"))
            Issue.record("an unknown chat answered")
        } catch {
            #expect(error == .notFound)
        }
        let avatar = try await client.urlSession.data(for: client.request(for: .avatar(ref: Self.hikers)))
        #expect((avatar.1 as? HTTPURLResponse)?.statusCode == 404)
    }

    @Test("Players get the bundled file, which plays: AVFoundation never asks the demo protocol")
    func playable() async throws {
        for key in ["926_video_note", "921_voice", "203_video"] {
            let ref = key == "203_video" ? Self.bookClub : Self.juniper
            let asset = PlayerFactory.asset(for: .media(ref: ref, key: key), client: client)
            #expect(asset.url.isFileURL, "\(key) is not bundled")
            guard case .playable = await PlayerFactory.readiness(of: asset) else {
                Issue.record("\(key) does not play"); continue
            }
        }
        #expect(DemoArchive.shared.fileURL(for: URL(string: "https://archive.example.com/media/x/1_video")!) == nil)
        // The demo's clip missing from disk fails here, without asking the network for the demo host.
        let missing = PlayerFactory.asset(for: .media(ref: "ayAAiA_FNCO6oF9I2WnHjg", key: "434_video"), client: client)
        #expect(missing.url.isFileURL)
        if case .playable = await PlayerFactory.readiness(of: missing) { Issue.record("the missing clip plays") }
    }

    @Test("Every bundled message decodes, its files are bundled, and nothing says its details were not archived")
    func bundleIsComplete() async throws {
        let chats: ChatsPage = try await client.get(.chats())
        let archived: ChatsPage = try await client.get(.chats(archived: true))
        var files = 0
        for chat in chats.chats + archived.chats {
            let page: MessagePage = try await client.get(.messages(ref: chat.ref, limit: 500))
            #expect(page.dropped == 0, "\(chat.ref) dropped messages")
            for message in page.messages {
                switch MessageContent(message) {
                case let .location(location): #expect(location.hasPoint, "\(chat.ref)/\(message.id) has no point")
                case let .poll(poll): #expect(poll.map { !$0.isEmpty } == true, "\(chat.ref)/\(message.id) is empty")
                case let .contact(contact): #expect(contact != nil, "\(chat.ref)/\(message.id) has no contact")
                default: break
                }
                guard let media = message.media, media.downloaded == true, media.url != nil else { continue }
                let name = (media.fileName ?? "").lowercased()
                // Animated stickers show their emoji; the ferry clip is the demo's file missing from disk.
                if [".tgs", ".webm"].contains(where: name.hasSuffix) || media.key == "434_video" { continue }
                files += 1
                let asked = try await client.urlSession.data(for: client.request(for: .media(ref: chat.ref,
                                                                                            key: media.key)))
                #expect((asked.1 as? HTTPURLResponse)?.statusCode == 200, "no bundled file for \(chat.ref)/\(media.key)")
                // A document leaves the app as the original file. The demo's photos and videos are smaller copies.
                if media.key.hasSuffix("_document") {
                    #expect(asked.0.count == media.fileSize, "\(chat.ref)/\(media.key) is not the original file")
                }
            }
        }
        #expect(files > 27, "only the photos are bundled")
    }

    @Test("The demo opens without the Keychain or a server, and Exit Demo returns to connect")
    func session() async throws {
        let vault = MemoryVault()
        let store = FakeArchive.store(vault: vault)
        await store.restore()
        #expect(store.phase == .connect)
        try await store.startDemo()
        guard case let .ready(session) = store.phase else {
            Issue.record("the demo did not open: \(store.phase)")
            return
        }
        #expect(session.isDemo)
        #expect(vault.stored == nil, "the demo was saved to the Keychain")
        #expect(store.lastServer == nil, "the demo became the last server")
        let stats: ArchiveStats = try await session.client.get(.stats)
        #expect(stats.chats == 17)
        await store.signOut()
        #expect(store.phase == .connect)
        #expect(store.signOutUnconfirmedAt == nil)
    }

    @Test("A real server is never a demo")
    func realServerIsNotDemo() throws {
        let server = try #require(ServerAddress.parse("https://archive.example.com")).address
        let stored = StoredSession(server: server, cookie: nil, cookieExpires: nil, username: nil, role: .anonymous,
                                   noDownload: false)
        #expect(!Session(stored: stored, client: client).isDemo)
        #expect(!DemoURLProtocol.canInit(with: URLRequest(url: server.baseURL)))
    }
}
