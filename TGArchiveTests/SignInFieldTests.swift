import SwiftUI
import Testing
import UIKit
@testable import TGArchive

/// The fields a login is typed into: Return submits, and a button empties them.
@MainActor
@Suite("Sign-in fields", .serialized)
struct SignInFieldTests {
    private static let clear = String(localized: "field.clear")

    @Test("Only one typed line break is a Return", arguments: [
        ("abc", "abc\n", true), ("abc", "a\nbc", true), ("abc", "\nabc", true), ("", "\n", true), ("a\nb", "a\n\nb", true),
        ("abc", "abcd", false), ("abc", "abc\n\n", false), ("", "abc\n", false), ("abc", "ab\n", false), ("abc", "abc", false),
        ("a\nb", "ab", false),
    ])
    func isReturn(_ before: String, _ typed: String, _ expected: Bool) {
        #expect(SignInModel.isReturn(typed, in: before) == expected)
    }

    @Test("Return on the share link signs in and adds no line; a pasted line break does not")
    func returnOnTheLink() async throws {
        let server = MockServer(handler: FakeArchive.handler())
        let store = FakeArchive.store(vault: MemoryVault())
        try await store.connect(server.address.baseURL.absoluteString)
        let screen = try HostedScreen(SignInView(server: server.address, prefilledToken: "", reason: nil, username: nil) {}
            .environment(store))
        #expect(await screen.wait { $0.views(UITextView.self).first != nil })
        let field = try #require(screen.views(UITextView.self).first)
        field.becomeFirstResponder()
        #expect(field.returnKeyType == .go)
        field.insertText("https://archive.example.com/\n#token=abc")
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.requests(to: "/auth/token").isEmpty)
        field.text = ""
        field.insertText("abc")
        try await Task.sleep(for: .milliseconds(100))
        field.insertText("\n")
        #expect(await screen.wait { _ in !server.requests(to: "/auth/token").isEmpty })
        await screen.wait { $0.views(UITextView.self).first?.text == "abc" }
        #expect(screen.views(UITextView.self).first?.text == "abc")
    }

    @Test("The server address has a clear button while it holds text")
    func clearsTheAddress() async throws {
        let screen = try HostedScreen(ConnectView(initialAddress: "https://archive.example.com")
            .environment(FakeArchive.store(vault: MemoryVault())))
        #expect(await screen.wait { $0.element(Self.clear) != nil })
        #expect(try #require(screen.element(Self.clear)).accessibilityActivate())
        #expect(await screen.wait { $0.element(Self.clear) == nil })
        #expect(screen.views(UITextField.self).first?.text == "")
    }

    @Test("The password has a clear button while it holds text, and the keyboard stays")
    func clearsThePassword() async throws {
        let server = try #require(ServerAddress.parse("https://archive.example.com")).address
        let screen = try HostedScreen(SignInView(server: server, prefilledToken: nil, reason: nil, username: "family") {}
            .environment(FakeArchive.store(vault: MemoryVault())))
        #expect(await screen.wait { $0.views(UITextField.self).count == 2 })
        let field = try #require(screen.views(UITextField.self).last)
        #expect(field.isSecureTextEntry && screen.element(Self.clear) == nil)
        field.becomeFirstResponder()
        field.insertText("secret")
        #expect(await screen.wait { $0.element(Self.clear) != nil })
        #expect(try #require(screen.element(Self.clear)).accessibilityActivate())
        #expect(await screen.wait { _ in field.text == "" })
        #expect(field.isFirstResponder)
        #expect(screen.element(Self.clear) == nil)
    }
}
