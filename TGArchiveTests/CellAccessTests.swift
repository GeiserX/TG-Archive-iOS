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
