import AVFoundation
import MapKit
import SwiftUI
import Testing
import UIKit
@testable import TGArchive

/// Cells and banners under the device's own settings: Low Data Mode, VoiceOver, Reduce Motion, the largest text.
@MainActor
@Suite("Cells and settings", .serialized)
struct CellAccessTests {
    private let context = ThreadContext(ref: "r", noDownload: false)

    private func signedIn(_ server: MockServer) async throws -> SessionStore {
        let store = FakeArchive.store(vault: MemoryVault(StoredSession(
            server: server.address, cookie: "c", cookieExpires: nil, username: "family", role: .viewer, noDownload: false)))
        await store.restore()
        return store
    }

    // MARK: - Low Data Mode

    private nonisolated static let heldBack = MockServer.Response(failure: .notConnectedToInternet, isLowDataMode: true)

    @Test("A sticker waits for no download in Low Data Mode, and shows its emoji")
    func sticker() async throws {
        guard case let .sticker(content) = MessageContent(try ThreadFixture.message(1267, in: "messages-anchored-after")) else {
            Issue.record("not a sticker")
            return
        }
        let server = MockServer { $0.path.contains("/media/") ? Self.heldBack : .init(status: 404) }
        let store = try await signedIn(server)
        let screen = try HostedScreen(StickerCell(content: content, context: context).environment(store))
        #expect(await screen.wait { _ in server.requests.contains { $0.path.contains("/media/") } })
        #expect(server.requests.filter { $0.path.contains("/media/") }.allSatisfy { !$0.runsInLowDataMode })
        #expect(content.emoji != nil)
        // The emoji is the only thing with a colour.
        #expect(try await shows(screen) { max($0.r, $0.g, $0.b) - min($0.r, $0.g, $0.b) > 0.4 }, "no emoji")
    }

    /// Whether something at least 20 points high in such a colour comes to be on the screen.
    private func shows(_ screen: HostedScreen, _ matches: ((r: Double, g: Double, b: Double)) -> Bool) async throws -> Bool {
        for _ in 0..<50 {
            let box = try ThreadPictureTests.Pixels(screen.window).bounds(where: matches)
            if !box.isNull, box.height >= 20 { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test("A map picture that Low Data Mode holds back says that the location is unavailable when there is no point")
    func mapWithoutPoint() async throws {
        let message = try ThreadFixture.decode(#"{"id": 1, "date": "2026-02-01T10:00:00Z", "media": {"id": "1_geo", "type": "geo", "#
            + #""file_name": "map_4b0f0ddad4d8c9d1.png", "url": "/media/r/1_geo"}, "raw_data": {"geo": {}}}"#)
        guard case let .location(content) = MessageContent(message) else { Issue.record("not a location"); return }
        #expect(content.mapPicture != nil && !content.hasPoint)
        let store = try await signedIn(MockServer { $0.path.contains("/media/") ? Self.heldBack : .init(status: 404) })
        let screen = try HostedScreen(LocationCell(content: content, context: context, footer: nil).environment(store))
        let words = try #require(content.unavailableText)
        #expect(await screen.wait { $0.element { $0.contains(words) } != nil })
    }

    @MainActor @Observable
    final class Size { var pixels = 40 }

    private struct Resized: View {
        let size: Size
        var body: some View {
            RemoteImage(endpoint: .media(ref: "r", key: "1_sticker", version: nil), maxPixelSize: size.pixels,
                        limit: MediaLoader.largestOriginal) { _ in Text(verbatim: "picture") }
                placeholder: { Text(verbatim: $0 == nil ? "loading" : "held back") }
        }
    }

    @Test("A picture on the screen stays when its next load is held back")
    func pictureStays() async throws {
        let server = MockServer { $0.path.contains("/media/")
            ? .init(headers: ["Content-Type": "image/png"], body: pngData(width: 100, height: 100)) : .init(status: 404) }
        let store = try await signedIn(server)
        let size = Size()
        let screen = try HostedScreen(Resized(size: size).environment(store))
        #expect(await screen.wait { $0.element("picture") != nil })
        server.respond { _ in Self.heldBack }
        let asked = server.requests.count
        size.pixels = 80
        #expect(await screen.wait { _ in server.requests.count > asked })
        try await Task.sleep(for: .milliseconds(500))
        #expect(screen.element("picture") != nil && screen.element("held back") == nil)
    }

    @Test("During a pause that the server asked for, a map picture gives a plain pin, not Apple's map")
    func mapDuringAPause() async throws {
        guard case let .location(content) = MessageContent(try ThreadFixture.message(914, in: "messages-juniper-vale")) else {
            Issue.record("not a location")
            return
        }
        let server = MockServer { $0.path.contains("/media/") ? .init(status: 503, headers: ["Retry-After": "60"]) : .init(status: 404) }
        let store = try await signedIn(server)
        guard case let .ready(session) = store.phase else { Issue.record("no session"); return }
        // Another file got it, so the picture is not even asked for.
        _ = try? await session.client.data(for: .media(ref: "r", key: "1_document", version: nil))
        let asked = server.requests.count
        let screen = try HostedScreen(LocationCell(content: content, context: context, footer: nil).environment(store))
        #expect(try await shows(screen) { $0.r > 0.8 && $0.g < 0.4 && $0.b < 0.4 }, "no pin")
        #expect(screen.views(MKMapView.self).isEmpty)
        #expect(server.requests.count == asked)
    }

    @Test("An archived map picture is not loaded in Low Data Mode, and Apple's map does not take its place", arguments: [true, false])
    func map(isLowDataMode: Bool) async throws {
        guard case let .location(content) = MessageContent(try ThreadFixture.message(914, in: "messages-juniper-vale")) else {
            Issue.record("not a location")
            return
        }
        let server = MockServer { $0.path.contains("/media/") && isLowDataMode ? Self.heldBack : .init(status: 404) }
        let store = try await signedIn(server)
        let screen = try HostedScreen(LocationCell(content: content, context: context, footer: nil).environment(store))
        #expect(await screen.wait { _ in server.requests.contains { $0.path.contains("/media/") } })
        #expect(server.requests.filter { $0.path.contains("/media/") }.allSatisfy { !$0.runsInLowDataMode })
        if isLowDataMode {
            try await Task.sleep(for: .seconds(1))
            #expect(screen.views(MKMapView.self).isEmpty)
            #expect(try await shows(screen) { $0.r > 0.8 && $0.g < 0.4 && $0.b < 0.4 }, "no pin")
        } else {
            #expect(await screen.wait { !$0.views(MKMapView.self).isEmpty }, "the test would not see Apple's map")
        }
    }

    // MARK: - Playback

    private final class SilentPlayer: AVPlayer, @unchecked Sendable {
        override func play() {}
    }

    @Test("A voice note that fails in the middle says so, and the next tap plays it anew")
    func failsInTheMiddle() async throws {
        var players: [SilentPlayer] = []
        let playback = AudioPlayback { item in
            players.append(SilentPlayer(playerItem: item))
            return players.last!
        }
        let client = APIClient(server: DemoArchive.address, cookie: nil, configuration: .ephemeral)
        func tap() async throws {
            playback.toggle(.media(ref: "bn9xLPViyAyVGYJEkdhCkg", key: "921_voice"), client: client, knownDuration: 14)
            for _ in 0..<1000 where playback.state == .loading { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await tap()
        #expect(playback.state == .playing)
        let item = try #require(players.first?.currentItem)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: AVPlayerItem(asset: item.asset))
        #expect(playback.state == .playing, "another item's failure is not this one's")
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
        #expect(playback.state == .failed)
        try await tap()
        #expect(playback.state == .playing && players.count == 2, "it keeps the player that failed")
        playback.stop()
    }

    /// iOS tells of a failure from another thread, and the row can play another file by the time the main actor hears it.
    @Test("A failure of an old voice note that arrives late leaves the new one alone")
    func lateFailure() async throws {
        let (playback, player, client, tap, ended) = try await playing()
        let old = try #require(player.currentItem)
        let error = NSError(domain: NSURLErrorDomain, code: URLError.Code.userAuthenticationRequired.rawValue)
        playback.stop()
        tap()
        for _ in 0..<1000 where playback.state == .loading { try await Task.sleep(for: .milliseconds(10)) }
        playback.fail(error, of: ObjectIdentifier(old))
        #expect(playback.state == .playing, "the new one is \(playback.state)")
        try await Task.sleep(for: .milliseconds(50))
        #expect(ended.count == 0)
        withExtendedLifetime((client, old)) {}
        playback.stop()
    }

    @Test("A voice note does not go on or play again during a pause that the server asked for, and keeps its place", arguments: [true, false])
    func resumesLater(hasEnded: Bool) async throws {
        let (playback, player, client, tap, _) = try await playing()
        if hasEnded {
            NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
            player.pause()
            #expect(playback.state == .idle)
        } else {
            tap()
            #expect(playback.state == .paused)
        }
        // Another file of the same route got it.
        let endpoint = Endpoint.media(ref: "r", key: "1_document", version: nil)
        let answer = try #require(HTTPURLResponse(url: DemoArchive.address.baseURL, statusCode: 503, httpVersion: nil,
                                                  headerFields: ["Retry-After": "1"]))
        _ = client.error(for: answer, body: Data(), from: endpoint)
        let until = try #require(client.hold(on: endpoint)?.retryAt)
        tap()
        #expect(playback.state == .failed && player.timeControlStatus == .paused, "it plays")
        try await Task.sleep(until: until + .milliseconds(20))
        tap()
        #expect(playback.state == .playing && player.timeControlStatus == .playing, "it does not go on with its player")
        playback.stop()
    }

    @Test("A voice note that was loading as the server asked for a pause does not start, and a later tap plays it")
    func pauseWhileLoading() async throws {
        let players = Counter()
        let playback = AudioPlayback {
            players.count += 1
            return ToldPlayer(playerItem: $0)
        }
        let client = APIClient(server: DemoArchive.address, cookie: nil, configuration: .ephemeral)
        let endpoint = Endpoint.media(ref: "bn9xLPViyAyVGYJEkdhCkg", key: "921_voice")
        playback.toggle(endpoint, client: client, knownDuration: 14)
        #expect(playback.state == .loading)
        let answer = try #require(HTTPURLResponse(url: DemoArchive.address.baseURL, statusCode: 503, httpVersion: nil,
                                                  headerFields: ["Retry-After": "4"]))
        _ = client.error(for: answer, body: Data(), from: endpoint)
        let until = try #require(client.hold(on: endpoint)?.retryAt)
        for _ in 0..<1000 where playback.state == .loading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(playback.state == .failed && players.count == 0)
        #expect(ContinuousClock.now < until, "the file took longer than the pause, so this shows nothing")
        try await Task.sleep(until: until + .milliseconds(20))
        playback.toggle(endpoint, client: client, knownDuration: 14)
        for _ in 0..<1000 where playback.state == .loading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(playback.state == .playing && players.count == 1)
        playback.stop()
    }

    /// A player that says what iOS would, without a sound.
    private final class ToldPlayer: AVPlayer, @unchecked Sendable {
        private var told = AVPlayer.TimeControlStatus.paused
        private var speed: Float = 0
        override var timeControlStatus: AVPlayer.TimeControlStatus { told }
        override var rate: Float { get { speed } set { speed = newValue } }
        override func play() { tell(.playing, rate: 1) }
        override func pause() { tell(.paused, rate: 0) }
        func tell(_ status: AVPlayer.TimeControlStatus, rate: Float) {
            willChangeValue(for: \.timeControlStatus)
            (told, speed) = (status, rate)
            didChangeValue(for: \.timeControlStatus)
        }
    }

    private func playing() async throws -> (AudioPlayback, ToldPlayer, client: APIClient, tap: () -> Void, ended: Counter) {
        var player: ToldPlayer?
        let playback = AudioPlayback {
            player = ToldPlayer(playerItem: $0)
            return player!
        }
        let client = APIClient(server: DemoArchive.address, cookie: nil, configuration: .ephemeral)
        let ended = Counter()
        let tap = {
            playback.toggle(.media(ref: "bn9xLPViyAyVGYJEkdhCkg", key: "921_voice"), client: client, knownDuration: 14) {
                ended.count += 1
            }
        }
        tap()
        for _ in 0..<1000 where playback.state == .loading { try await Task.sleep(for: .milliseconds(10)) }
        #expect(playback.state == .playing)
        return (playback, try #require(player), client, tap, ended)
    }

    @Test("A pause from outside shows Play, and one tap goes on; waiting for data is no pause")
    func pausedFromOutside() async throws {
        let (playback, player, _, tap, _) = try await playing()
        player.tell(.waitingToPlayAtSpecifiedRate, rate: 1)
        try await Task.sleep(for: .milliseconds(200))
        #expect(playback.state == .playing, "buffering counts as a pause")
        player.tell(.playing, rate: 1)
        player.tell(.paused, rate: 0)
        for _ in 0..<200 where playback.state == .playing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(playback.state == .paused)
        tap()
        #expect(playback.state == .playing && player.timeControlStatus == .playing)
        playback.stop()
    }

    @Test("A login that ends in the middle of a voice note ends the session once, as at the start; another failure does not",
          arguments: [URLError.Code.userAuthenticationRequired, .timedOut])
    func endsInTheMiddle(_ code: URLError.Code) async throws {
        let (playback, player, _, _, ended) = try await playing()
        let error = NSError(domain: AVFoundationErrorDomain, code: AVError.Code.unknown.rawValue,
                            userInfo: [NSUnderlyingErrorKey: URLError(code) as NSError])
        for _ in 0..<2 {
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: player.currentItem,
                                            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: error])
        }
        #expect(playback.state == .failed)
        try await Task.sleep(for: .milliseconds(300))
        #expect(ended.count == (code == .userAuthenticationRequired ? 1 : 0))
    }

    @Test("A reaction chip wider than its bubble wraps its words", arguments: ["en", "es"])
    func wideChip(_ language: String) {
        let removed = RemovedReaction(emoji: "👍", count: 1234, countBefore: nil, removedAt: nil, backAt: nil)
        func size(in width: CGFloat) -> CGSize {
            UIHostingController(rootView: ReactionChips(summary: ReactionSummary(reactions: nil, removed: [removed]))
                .environment(\.locale, Locale(identifier: language)).environment(\.dynamicTypeSize, .accessibility5))
                .sizeThatFits(in: CGSize(width: width, height: .infinity))
        }
        let line = size(in: 2000), wrapped = size(in: 200)
        #expect(line.width > 200, "the chip is not wide")
        #expect(wrapped.width <= 200)
        #expect(wrapped.height > line.height * 1.5)
    }

    @Test("Counts from a server that are negative or do not fit in a number neither crash nor count wrong")
    func absurdCounts() throws {
        let largest = Int.max
        let message = try ThreadFixture.decode(#"{"id": 1, "date": "2026-02-01T10:00:00Z", "removed_reactions": ["#
            + #"{"emoji": "a", "count": \#(largest)}, {"emoji": "b", "count": -5}, {"emoji": "c", "count": 2}]}"#)
        #expect(message.removedReactions?.count == 3)
        #expect(ReactionSummary(reactions: nil, removed: message.removedReactions).takenBack == largest)
        #expect(ReactionSummary(reactions: nil, removed: Array(message.removedReactions?.dropFirst() ?? [])).takenBack == 2)

        func poll(_ voters: [Int]) throws -> [PollRow] {
            let answers = voters.indices.map { #"{"text": "\#($0)", "option": "\#($0)"}"# }.joined(separator: ",")
            let results = voters.enumerated().map { #"{"option": "\#($0)", "voters": \#($1)}"# }.joined(separator: ",")
            return try ArchiveDecoder.decode(Poll.self, from: Data(
                #"{"question": "?", "answers": [\#(answers)], "results": {"total_voters": -1, "results": [\#(results)]}}"#.utf8)).rows
        }
        let huge = try poll([largest, largest])
        #expect(huge.map(\.fraction) == [0.5, 0.5] && huge.map(\.voters) == [largest, largest])
        let mixed = try poll([-3, 1, 3])
        #expect(mixed.map(\.voters) == [nil, 1, 3] && mixed.map(\.fraction) == [0, 0.25, 0.75])
    }

    @Test("An absurd length from a server is no length", arguments: [1e20, .infinity, .nan, -1, 3_600_000])
    func absurdLength(_ seconds: Double) {
        #expect(MediaFrame.duration(seconds) == nil)
        #expect(MediaFrame.duration(3_599_999) == "999:59:59")
    }

    // MARK: - VoiceOver

    private func voice(_ json: String, noDownload: Bool = false) async throws -> String {
        let message = try ThreadFixture.decode(#"{"id": 1, "date": "2026-02-01T10:00:00Z", "media": {\#(json), "url": "/media/r/1", "duration": 65}}"#)
        let media = try #require(message.media)
        let cell = VoiceCell(message: message, media: media, context: ThreadContext(ref: "r", noDownload: noDownload), footer: nil)
        let screen = try HostedScreen(cell.environment(FakeArchive.store(vault: MemoryVault())))
        let kind = String(localized: media.type == .voice ? "preview.kind.voice" : "preview.kind.audio")
        #expect(await screen.wait { $0.element { $0.hasPrefix(kind) } != nil })
        return try #require(screen.element { $0.hasPrefix(kind) }?.accessibilityLabel)
    }

    @Test("VoiceOver hears an audio file's name, its length and what a tap does")
    func voiceOver() async throws {
        let play = String(localized: "chat.play")
        let audio = try await voice(#""id": "1_audio", "type": "audio", "file_name": "Night walk.mp3""#)
        #expect(audio == [String(localized: "preview.kind.audio"), "Night walk.mp3", "1:05", play].joined(separator: ", "))
        let note = try await voice(#""id": "1_voice", "type": "voice""#)
        #expect(note == [String(localized: "preview.kind.voice"), "1:05", play].joined(separator: ", "))
        let refused = try await voice(#""id": "1_voice", "type": "voice""#, noDownload: true)
        #expect(!refused.contains(play), "nothing plays there")
    }

    // MARK: - Reduce Motion

    @MainActor @Observable
    final class Shown { var message: String? }

    private struct Bannered: View {
        let shown: Shown
        let reduceMotion: Bool
        let isOverThread: Bool
        var body: some View {
            Group {
                if isOverThread {
                    Color.clear.errorBannerOverThread(nil, notice: shown.message) {}
                } else {
                    Color.clear.errorBanner(shown.message)
                }
            }
            .environment(\._accessibilityReduceMotion, reduceMotion)
        }
    }

    /// The banner's ground is a layer that blurs what is behind it, narrower than the screen. An animation shows in how
    /// opaque that layer is on each frame while the banner goes.
    @Test("With Reduce Motion a banner goes at once", arguments: [true, false], [true, false])
    func banner(reduceMotion: Bool, isOverThread: Bool) async throws {
        let shown = Shown()
        shown.message = "Message"
        let screen = try HostedScreen(Bannered(shown: shown, reduceMotion: reduceMotion, isOverThread: isOverThread))
        func opacity() -> Float? {
            // As drawn, in the middle of an animation too.
            screen.window.layer.presentation().flatMap { Self.ground(in: $0, narrowerThan: $0.bounds.width) }?.opacity
        }
        #expect(await screen.wait { _ in opacity() == 1 })
        shown.message = nil
        var between: Set<Float> = []
        #expect(await screen.wait { _ in
            let now = opacity()
            if let now, now > 0, now < 1 { between.insert(now) }
            return now == nil
        }, "the banner stays")
        #expect(between.isEmpty == reduceMotion, "it was seen at \(between.sorted())")
    }

    @Test("With Reduce Motion the tabs take the room of the launch check's banner at once", arguments: [true, false])
    func launchBanner(reduceMotion: Bool) async throws {
        let store = try await signedIn(MockServer { _ in .init(status: 502) })
        guard case let .ready(session) = store.phase else { Issue.record("no session"); return }
        let screen = try HostedScreen(MainTabView(session: session).environment(store)
            .environment(\._accessibilityReduceMotion, reduceMotion))
        #expect(await screen.wait { $0.element(String(localized: "banner.dismiss")) != nil })
        let room = { Self.tabs(screen.window.rootViewController)?.view.bounds.height ?? 0 }
        let start = room()
        store.dismissConnectionProblem()
        var seen: Set<CGFloat> = []
        let end = ContinuousClock.now + .seconds(1.5)
        while ContinuousClock.now < end {
            seen.insert(room())
            try await Task.sleep(for: .milliseconds(8))
        }
        let last = room()
        #expect(last > start)
        #expect(seen.subtracting([start, last]).isEmpty == reduceMotion, "their heights were \(seen.sorted())")
    }

    private static func tabs(_ controller: UIViewController?) -> UITabBarController? {
        controller.flatMap { ($0 as? UITabBarController) ?? $0.children.lazy.compactMap(tabs).first }
    }

    private static func ground(in layer: CALayer, narrowerThan width: CGFloat) -> CALayer? {
        if String(describing: type(of: layer)) == "CABackdropLayer", layer.bounds.width == width - 32 { return layer }
        return (layer.sublayers ?? []).lazy.compactMap { ground(in: $0, narrowerThan: width) }.first
    }

    @Test("With Reduce Motion a transcript opens at once", arguments: [true, false])
    func transcript(reduceMotion: Bool) async throws {
        let media = try transcribed()
        let animated = Counter()
        let screen = try HostedScreen(TranscriptView(media: media)
            .transaction { if $0.animation != nil { animated.count += 1 } }
            .environment(\._accessibilityReduceMotion, reduceMotion))
        let more = String(localized: "chat.transcript.more"), less = String(localized: "chat.transcript.less")
        #expect(await screen.wait { $0.element(more) != nil })
        animated.count = 0
        #expect(try #require(screen.element(more)).accessibilityActivate())
        #expect(await screen.wait { $0.element(less) != nil })
        #expect((animated.count == 0) == reduceMotion)
    }

    private func transcribed() throws -> MessageMedia {
        let words = Array(repeating: "word", count: 60).joined(separator: " ")
        return try #require(try ThreadFixture.decode(#"{"id": 1, "date": "2026-02-01T10:00:00Z", "media": {"id": "1_voice", "type": "voice", "#
            + #""url": "/media/r/1", "transcripts": [{"status": "done", "text": "\#(words)"}]}}"#).media)
    }

    @Test("Show more on a tinted card has the accent made for it")
    func showMore() async throws {
        let screen = try HostedScreen(TranscriptView(media: try transcribed()).frame(width: 260).environment(\.colorScheme, .light))
        #expect(await screen.wait { $0.element(String(localized: "chat.transcript.more")) != nil })
        try await Task.sleep(for: .milliseconds(300))
        let pixels = try ThreadPictureTests.Pixels(screen.window)
        func has(_ color: UIColor) -> Bool {
            var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
            return !pixels.bounds { abs($0.r - r) < 0.02 && abs($0.g - g) < 0.02 && abs($0.b - b) < 0.02 }.isNull
        }
        #expect(has(ArchiveColor.insetAccent))
        #expect(!has(try #require(UIColor(named: "AccentColor"))))
    }

    // MARK: - The largest text

    @Test("At the largest text size a banner takes half the screen at most and scrolls")
    func tallBanner() async throws {
        let height: CGFloat = 500
        let screen = try HostedScreen(Button("Below") {}.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .errorBanner(APIError.server(status: 502, detail: nil), retry: {})
            .dynamicTypeSize(.accessibility5).frame(width: 320, height: height))
        #expect(await screen.wait { $0.element("Below") != nil && $0.element(String(localized: "banner.retry")) != nil })
        // Half the screen, no less: the sentence needs the room.
        let shown = { screen.views(UIScrollView.self).first?.bounds.height ?? 0 }
        #expect(await screen.wait { _ in abs(shown() - height / 2) <= 1 }, "the banner takes \(shown()) of \(height)")
        #expect((screen.views(UIScrollView.self).first?.contentSize.height ?? 0) > shown(), "it does not scroll")
        let small = try HostedScreen(Color.clear.errorBanner("Short").frame(width: 320, height: height))
        #expect(await small.wait { $0.element("Short") != nil })
        #expect(small.views(UIScrollView.self).isEmpty)
    }

    @Test("At the largest text size the launch check's banner leaves the tabs their room")
    func tallLaunchBanner() async throws {
        let server = MockServer { _ in .init(status: 502) }
        let store = try await signedIn(server)
        #expect(store.connectionProblem != nil)
        guard case let .ready(session) = store.phase else { return }
        let height: CGFloat = 500
        let screen = try HostedScreen(MainTabView(session: session).environment(store)
            .dynamicTypeSize(.accessibility5).frame(width: 320, height: height))
        #expect(await screen.wait { $0.element(String(localized: "banner.dismiss")) != nil })
        let room = { Self.tabs(screen.window.rootViewController)?.view.bounds.height ?? 0 }
        #expect(await screen.wait { _ in room() >= height / 2 - 1 }, "the tabs have \(room()) of \(height)")
    }
}
