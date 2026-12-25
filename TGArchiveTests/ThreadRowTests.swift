import SwiftUI
import Testing
@testable import TGArchive

@Suite("Thread rows")
struct ThreadRowTests {
    private static func photo(_ id: Int, minute: Int = 0, group: String? = "77", text: String? = nil,
                              extra: String = "") throws -> Message {
        let raw = group.map { #", "raw_data": {"grouped_id": "\#($0)"}"# } ?? ""
        return try ThreadFixture.decode(#"{"id": \#(id), "date": "2026-02-01T10:\#(String(format: "%02d", minute)):00Z", "sender_id": 1, "#
            + #""text": \#(text.map { "\"\($0)\"" } ?? "null"), "media": {"id": "\#(id)_photo", "type": "photo", "url": "/media/\#(id)", "width": 900, "height": 600}\#(raw)\#(extra)}"#)
    }

    private static func window(_ messages: [Message]) -> MessageWindow {
        MessageWindow(newest: messages.reversed(), full: false)
    }

    @Test("The demo's album is one row, and its caption and every message in it lead there")
    func album() throws {
        let messages = try ThreadFixture.messages("messages-weekend-hikers")
            + ThreadFixture.messages("messages-weekend-hikers-older")
        let window = Self.window(messages.sorted { $0.id > $1.id })
        let rows = window.rows()
        let album = try #require(rows.first { $0.isAlbum })
        #expect(album.messages.map(\.id) == [1256, 1257, 1258, 1259])
        #expect(album.captioned.text?.isEmpty == false)
        for id in 1256...1259 { #expect(window.rowID(of: id) == 1256) }
        #expect(window.rowID(of: 1) == nil)
        // Every message shows once.
        #expect(rows.flatMap(\.messages).map(\.id) == window.messages.map(\.id))
    }

    @Test("Photos of one album that a grid cannot show whole keep a row each")
    func splitAlbums() throws {
        let plain = try [Self.photo(1), Self.photo(2)]
        #expect(Self.window(plain).rows().count == 1)
        // A login that cannot download sees no tiles, so each photo says why on its own.
        #expect(Self.window(plain).rows(noDownload: true).count == 2)
        let captions = try [Self.photo(1, text: "one"), Self.photo(2, text: "two")]
        #expect(Self.window(captions).rows().count == 2)
        let deleted = try [Self.photo(1), Self.photo(2, extra: #", "is_deleted": 1"#)]
        #expect(Self.window(deleted).rows().count == 2)
        // One mark would speak for the whole grid.
        for mark in [#", "edit_date": "2026-02-01T10:02:00Z""#, #", "is_pinned": 1"#] {
            #expect(Self.window(try [Self.photo(1), Self.photo(2, extra: mark)]).rows().count == 2, "\(mark)")
            #expect(Self.window(try [Self.photo(1, extra: mark), Self.photo(2, extra: mark)]).rows().count == 1, "\(mark)")
        }
        let others = try [Self.photo(1, group: "77"), Self.photo(2, group: "78"), Self.photo(3, group: nil),
                          Self.photo(4, group: nil)]
        #expect(Self.window(others).rows().count == 4)
    }

    @Test("A run starts and ends once, and a new day or sender breaks it")
    func runs() throws {
        let messages = try [
            ThreadFixture.plain(1, date: "2026-02-01T10:00:00Z", sender: 1),
            ThreadFixture.plain(2, date: "2026-02-01T10:01:00Z", sender: 1),
            ThreadFixture.plain(3, date: "2026-02-01T10:02:00Z", sender: 1),
            ThreadFixture.plain(4, date: "2026-02-01T10:03:00Z", sender: 2),
            ThreadFixture.plain(5, date: "2026-02-03T10:03:00Z", sender: 2),
        ]
        let rows = Self.window(messages).rows()
        #expect(rows.map(\.startsRun) == [true, false, false, true, true])
        #expect(rows.map(\.endsRun) == [false, false, true, true, true])
        #expect(rows.map(\.startsDay) == [true, false, false, false, true])
    }

    @Test("A grid of any album fills its width, keeps its tiles apart and cuts no shape much")
    func grid() {
        for count in 2...AlbumGrid.maxTiles {
            for ratios in [Array(repeating: CGFloat(1.5), count: count), (0..<count).map { $0 % 2 == 0 ? 0.75 : 1.78 }] {
                let grid = AlbumGrid(ratios: ratios, width: 300)
                #expect(grid.tiles.count == count)
                #expect(abs((grid.tiles.map(\.maxX).max() ?? 0) - 300) < 0.5)
                #expect(abs((grid.tiles.map(\.maxY).max() ?? 0) - grid.size.height) < 0.5)
                for (index, tile) in grid.tiles.enumerated() {
                    #expect(abs(tile.width / tile.height - ratios[index]) < 0.01)
                    #expect(tile.minX >= 0 && tile.minY >= 0)
                    for other in grid.tiles[(index + 1)...] {
                        #expect(!tile.insetBy(dx: 0.5, dy: 0.5).intersects(other.insetBy(dx: 0.5, dy: 0.5)))
                    }
                }
            }
        }
    }

    @Test("A search hit in an album leads to its caption when it has one, else to its tile")
    func albumParts() throws {
        let window = Self.window(try [Self.photo(1, text: "caption"), Self.photo(2), Self.photo(3, group: nil)])
        #expect(window.albumPart(of: 1) == .caption(1))
        #expect(window.albumPart(of: 2) == .tile(2))
        #expect(window.albumPart(of: 3) == nil)
    }

    @Test("An album has the same rows at every width, so the tiles measured at the widest cover the ones shown")
    func oneGrid() {
        for ratios: [CGFloat] in [[1.5, 1.5, 2, 2], [0.75, 1.78, 0.75, 1.78, 1], [1, 1, 1, 1, 1, 1, 1], [2, 0.6, 1.3],
                                  [0.75, 0.75, 1.5, 0.6, 0.6]] {
            let widest = AlbumGrid(ratios: ratios, width: 380)
            for width in stride(from: AlbumGrid.narrowestGrid, through: 380, by: 5) {
                let grid = AlbumGrid(ratios: ratios, width: width)
                #expect(grid.tiles.map { $0.minX == 0 } == widest.tiles.map { $0.minX == 0 }, "\(ratios) at \(width)")
                for (tile, measured) in zip(grid.tiles, widest.tiles) {
                    #expect(tile.width <= measured.width + 0.01 && tile.height <= measured.height + 0.01,
                            "\(ratios) at \(width)")
                }
            }
        }
    }

    @Test("No tile gets too small for a finger on the narrowest phone")
    func tapTargets() {
        for ratios: [CGFloat] in [[0.6, 2, 2, 1], [1, 0.6, 2, 2], [0.6, 0.6, 0.6, 2, 2], Array(repeating: 0.6, count: 10),
                                  Array(repeating: 2, count: 5), Array(repeating: 2, count: 10)] {
            let grid = AlbumGrid(ratios: ratios, width: AlbumGrid.narrowestGrid)
            #expect(grid.tiles.count == ratios.count)
            #expect((grid.tiles.map(\.width).min() ?? 0) >= 44, "\(ratios)")
            #expect((grid.tiles.map(\.height).min() ?? 0) >= 44, "\(ratios)")
        }
    }

    @Test("A picture's box keeps its shape inside the bubble, and a tall one never gets too narrow for its time")
    func box() {
        let wide = MediaFrame.size(ratio: 1.5, available: 340, maxWidth: 300, maxHeight: 420)
        #expect(wide == CGSize(width: 300, height: 200))
        #expect(MediaFrame.size(ratio: 1.5, available: 240, maxWidth: 300, maxHeight: 420).width == 240)
        let tall = MediaFrame.size(ratio: 0.5625, available: 340, maxWidth: 300, maxHeight: 420)
        #expect(tall.height == 420)
        #expect(abs(tall.width - 236.25) < 0.01)
        // On its side a phone is short: the box is cropped, not squeezed.
        let compact = MediaFrame.size(ratio: 0.5625, available: 340, maxWidth: 300, maxHeight: 230)
        #expect(compact == CGSize(width: MediaFrame.minWidth, height: 230))
    }

    @Test("A photo is asked for at the pixels its box shows, and never past the bound")
    func pixels() throws {
        let photo = try #require(try Self.photo(1).media)
        #expect(MediaFrame.pixelSize(photo, filling: CGSize(width: 300, height: 200), scale: 3) == 900)
        // A cropped square takes the photo's height, so its width runs past the box.
        #expect(MediaFrame.pixelSize(photo, filling: CGSize(width: 200, height: 200), scale: 3) == 900)
        let panorama = try #require(try ThreadFixture.decode(
            #"{"id": 2, "date": "2026-02-01T10:00:00Z", "media": {"id": "2_photo", "type": "photo", "width": 9600, "height": 480}}"#).media)
        #expect(MediaFrame.pixelSize(panorama, filling: CGSize(width: 300, height: 140), scale: 3) == 2400)
        let absurd = try #require(try Self.sized(#""width": 100000000000000000, "height": 1"#))
        #expect(MediaFrame.pixelSize(absurd, filling: CGSize(width: 300, height: 140), scale: 3) == 2400)
    }

    @Test("A photo's long side is known only from both of its sides")
    func longSide() throws {
        #expect(MediaFrame.longSide(try #require(try Self.sized(#""width": 600, "height": 900"#))) == 900)
        #expect(MediaFrame.longSide(try #require(try Self.sized(#""width": 300"#))) == nil)
        #expect(MediaFrame.longSide(try #require(try Self.sized(#""width": 0, "height": 0"#))) == nil)
    }

    private static func sized(_ sides: String) throws -> MessageMedia? {
        try ThreadFixture.decode(
            #"{"id": 3, "date": "2026-02-01T10:00:00Z", "media": {"id": "3_photo", "type": "photo", \#(sides)}}"#).media
    }

    @Test("The time goes under a last line that ends on the left")
    func rightToLeft() {
        #expect(BubbleText.endsRightToLeft("see you שלום"))
        #expect(BubbleText.endsRightToLeft("مرحبا 12!"))
        #expect(!BubbleText.endsRightToLeft("שלום, see you"))
        #expect(!BubbleText.endsRightToLeft("👍"))
    }
}

@Suite("Chat header")
struct ChatHeaderTests {
    private static func chat(_ json: String) throws -> Chat {
        try ArchiveDecoder.decode(Chat.self, from: Data(json.utf8))
    }

    @Test("The second line says only what the archive holds")
    func subtitles() throws {
        let group = try Self.chat(#"{"ref": "g", "type": "supergroup", "title": "Hikers", "participants_count": 12}"#)
        #expect(ChatHeader.subtitle(of: group, isTopic: false) == String(AttributedString(localized: "chat.members \(12)").characters))
        #expect(ChatHeader.subtitle(of: group, isTopic: false)?.contains("12") == true)
        #expect(ChatHeader.subtitle(of: group, isTopic: true) == "Hikers")
        let person = try Self.chat(#"{"ref": "p", "type": "private", "first_name": "Ana", "username": "ana_demo", "participants_count": 2}"#)
        #expect(ChatHeader.subtitle(of: person, isTopic: false) == "@ana_demo")
        for json in [#"{"ref": "p", "type": "private", "first_name": "Ana"}"#, #"{"ref": "g", "type": "group", "title": "G"}"#,
                     #"{"ref": "c", "type": "channel", "title": "C", "participants_count": 0}"#] {
            #expect(try ChatHeader.subtitle(of: Self.chat(json), isTopic: false) == nil)
        }
    }

    @MainActor
    @Test("The list's name, picture and size stand over a chat that does not load")
    func beforeTheChatLoads() async throws {
        let server = MockServer { request in
            switch request.path {
            case "/api/chats": .json(#"{"chats": [{"ref": "g", "type": "group", "title": "Hikers", "participants_count": 12}], "has_more": false}"#)
            case "/api/chats/g", "/api/chats/g/messages": .init(failure: .cannotConnectToHost)
            default: .init(status: 404)
            }
        }
        let client = APIClient(server: server.address, cookie: nil, configuration: MockServer.configuration(), cache: MockServer.cache())
        let session = Session(stored: StoredSession(server: server.address, cookie: nil, cookieExpires: nil, username: nil,
                                                    role: .anonymous, noDownload: false), client: client)
        let screen = try HostedScreen(ChatListView(session: session)
            .environment(FakeArchive.store(vault: MemoryVault())).environment(\.knownChats, KnownChats()))
        #expect(await screen.wait { $0.element { $0.contains("Hikers") } != nil })
        #expect(try #require(screen.element { $0.contains("Hikers") }).accessibilityActivate())
        #expect(await screen.wait { $0.element(APIError.transport(.cannotConnectToHost).message) != nil }, "the thread did not fail")
        let size = String(AttributedString(localized: "chat.members \(12)").characters)
        #expect(await screen.wait { $0.element { $0.contains("Hikers") && $0.contains(size) } != nil })
    }

    @Test("A search hit gives a chat its header, and never replaces what a list row said")
    @MainActor
    func knownChats() throws {
        let page = try ArchiveDecoder.decode(SearchPage.self, from: Data(#"""
            {"has_more": false, "indexed": true, "results": [{"id": 1, "date": "2026-02-01T10:00:00Z",
             "chat": {"ref": "g", "type": "group", "title": "Hikers", "avatar_url": "/media/avatar/g"}}]}
            """#.utf8))
        let known = KnownChats()
        known.add(page.results)
        #expect(known["g"]?.displayTitle == "Hikers" && known["g"]?.avatarURL != nil && known["g"]?.participantsCount == nil)
        known.add([try Self.chat(#"{"ref": "g", "type": "group", "title": "Hikers", "participants_count": 12}"#)])
        known.add(page.results)
        #expect(known["g"]?.participantsCount == 12)
        #expect(known["other"] == nil)
    }

    @Test("A channel counts subscribers, a group members, and one is not two")
    func plurals() throws {
        let one = try Self.chat(#"{"ref": "c", "type": "channel", "title": "C", "participants_count": 1}"#)
        let two = try Self.chat(#"{"ref": "c", "type": "channel", "title": "C", "participants_count": 2}"#)
        #expect(ChatHeader.subtitle(of: one, isTopic: false) == "1 subscriber")
        #expect(ChatHeader.subtitle(of: two, isTopic: false) == "2 subscribers")
    }
}
