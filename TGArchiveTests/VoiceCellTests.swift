import SwiftUI
import Testing
import UIKit
@testable import TGArchive

@MainActor
@Suite("Voice row")
struct VoiceCellTests {
    /// The file does not load here, and the row says so. A second toggle would call the load off, and it would say nothing.
    @Test("VoiceOver's double tap on the row toggles it once")
    func activation() async throws {
        let server = MockServer(handler: FakeArchive.handler())
        let store = FakeArchive.store(vault: MemoryVault())
        try await store.connect(server.address.baseURL.absoluteString)
        try await store.signIn(token: "abc")
        let message = try ThreadFixture.decode(#"""
            {"id": 1, "date": "2026-02-01T10:00:00Z", "media": {"id": "1_voice", "type": "voice", "url": "/media/r/1_voice", "duration": 3}}
            """#)
        let cell = VoiceCell(message: message, media: try #require(message.media),
                             context: ThreadContext(ref: "r", noDownload: false), footer: nil)
        let screen = try HostedScreen(cell.environment(store))
        let kind = String(localized: "preview.kind.voice"), failed = String(localized: "media.failed")
        #expect(await screen.wait { $0.element { $0.hasPrefix(kind) } != nil })
        #expect(screen.element(failed) == nil)
        #expect(try #require(screen.element { $0.hasPrefix(kind) }).accessibilityActivate())
        for _ in 0..<4 where screen.element(failed) == nil { await screen.wait { $0.element(failed) != nil } }
        #expect(screen.element(failed) != nil, "one double tap did not leave the row trying to play")
    }
}
