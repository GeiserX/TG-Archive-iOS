import Foundation
import Testing
@testable import TGArchive

@MainActor
@Suite("Sign-in screen")
struct SignInModelTests {
    private let vault = MemoryVault()

    /// A store showing sign-in for `server`, the way the connect screen leaves it.
    private func signInStore(_ server: MockServer) async throws -> SessionStore {
        let store = FakeArchive.store(vault: vault)
        try await store.connect(server.address.baseURL.absoluteString)
        return store
    }

    @Test("The token sent is the link's #token= part, or the text as typed; its format is never checked",
          arguments: [
              ("https://archive.example.com/#token=demo-share-link-not-a-secret", "demo-share-link-not-a-secret"),
              ("https://archive.example.com/prefix/#token=abc&x=1", "abc"),
              ("  demo-share-link-not-a-secret \n", "demo-share-link-not-a-secret"),
              ("0f3c9a", "0f3c9a"),
              ("not hex, with spaces", "not hex, with spaces"),
              ("0f3c\n9a", "0f3c9a"),
              ("https://archive.example.com/#token=0f3c\n 9a", "0f3c9a"),
              ("#token=", "#token="),
          ])
    func tokenValue(_ typed: String, _ sent: String) {
        let model = SignInModel(prefilledToken: nil, username: nil)
        model.token = typed
        #expect(model.tokenValue == sent)
    }

    @Test("An empty token, username or password cannot be sent")
    func canSubmit() {
        let model = SignInModel(prefilledToken: nil, username: "  ")
        #expect(model.method == .account)
        model.password = "pw"
        #expect(!model.canSubmit)
        model.username = "family"
        #expect(model.canSubmit)
        model.password = ""
        #expect(!model.canSubmit)

        model.method = .shareLink
        model.token = " \n"
        #expect(model.tokenValue == nil)
        #expect(!model.canSubmit)
    }

    @Test("A pasted password drops the spaces and line breaks around it; an empty paste keeps what was there")
    func pastePassword() {
        let model = SignInModel(prefilledToken: nil, username: "family")
        model.pastePassword(["  \n", " pw_with-symbols\n"])
        #expect(model.password == "pw_with-symbols")
        model.pastePassword([" \n"])
        #expect(model.password == "pw_with-symbols")
        model.pastePassword([])
        #expect(model.password == "pw_with-symbols")
        #expect(!model.revealsPassword)
    }

    @Test("A pasted link opens on Share link with the token filled in; otherwise Account with the last username")
    func defaults() {
        let link = SignInModel(prefilledToken: "demo-share-link-not-a-secret", username: "family")
        #expect(link.method == .shareLink)
        #expect(link.token == "demo-share-link-not-a-secret")

        let account = SignInModel(prefilledToken: nil, username: "family")
        #expect(account.method == .account)
        #expect(account.username == "family")
        #expect(account.token.isEmpty)
    }

    @Test("A pasted full link signs in with only its token and reaches the archive")
    func signInWithLink() async throws {
        let server = MockServer(handler: FakeArchive.handler(signedIn: "auth-check-token"))
        let store = try await signInStore(server)
        let model = SignInModel(prefilledToken: nil, username: nil)
        model.method = .shareLink
        model.token = "\(server.address.baseURL.absoluteString)/#token=demo-share-link-not-a-secret"

        await model.submit(using: store)

        #expect(model.error == nil)
        guard case let .ready(session) = store.phase else {
            Issue.record("expected .ready, got \(store.phase)")
            return
        }
        #expect(session.stored.role == .token)
        #expect(session.stored.noDownload)
        let post = try #require(server.requests(to: "/auth/token").first)
        let body = try JSONSerialization.jsonObject(with: try #require(post.body)) as? [String: String]
        #expect(body == ["token": "demo-share-link-not-a-secret"])
    }

    @Test("An account sign-in trims the username, sends the password as typed and forgets it afterwards")
    func signInWithAccount() async throws {
        let server = MockServer(handler: FakeArchive.handler())
        let store = try await signInStore(server)
        let model = SignInModel(prefilledToken: nil, username: nil)
        model.username = " admin "
        model.password = " pass word "

        await model.submit(using: store)

        let post = try #require(server.requests(to: "/api/login").first)
        let body = try JSONSerialization.jsonObject(with: try #require(post.body)) as? [String: String]
        #expect(body == ["username": "admin", "password": " pass word "])
        #expect(model.password.isEmpty)
        #expect(store.lastUsername == "admin")
    }

    @Test("A link for another server is not sent, and the error says where it goes")
    func linkForAnotherServer() async throws {
        let server = MockServer(handler: FakeArchive.handler())
        let store = try await signInStore(server)
        let model = SignInModel(prefilledToken: "https://other.example.com/#token=abc", username: nil)
        await model.submit(using: store)
        #expect(model.error == .otherServer)
        #expect(server.requests(to: "/auth/token").isEmpty)
        #expect(!SessionError.otherServer.canRetry)
        model.token = "\(server.address.baseURL.absoluteString)/#token=abc"
        #expect(model.error == nil)
        await model.submit(using: store)
        #expect(server.requests(to: "/auth/token").count == 1)
    }

    @Test("A link that says https is never sent over plain http; one that says http is sent over https")
    func linkWithTheOtherScheme() async throws {
        let server = MockServer(handler: FakeArchive.handler())
        for (session, link, sent) in [("http", "https", 0), ("https", "http", 1)] {
            let store = FakeArchive.store(vault: vault)
            try await store.connect("\(session)://\(server.host):8000")
            let model = SignInModel(prefilledToken: "\(link)://\(server.host):8000/#token=abc", username: nil)
            await model.submit(using: store)
            #expect(model.error == (sent == 0 ? .otherServer : nil))
            #expect(server.requests(to: "/auth/token").count == sent, "\(link) link, \(session) server")
        }
    }

    @Test("Wrong password: the error shows, the screen stays, and the password can be corrected")
    func wrongPassword() async throws {
        let server = MockServer { request in
            request.path == "/api/login"
                ? .json(#"{"detail": "Invalid credentials"}"#, status: 401)
                : .json(#"{"authenticated": false, "auth_required": true}"#)
        }
        let store = try await signInStore(server)
        let model = SignInModel(prefilledToken: nil, username: "admin")
        model.password = "wrong"

        await model.submit(using: store)

        #expect(model.error == .wrongCredentials)
        #expect(model.password == "wrong")
        #expect(model.canSubmit)
        #expect(store.phase == .signIn(server.address, prefilledToken: nil, reason: nil))
    }

    @Test("An error goes away with another way to sign in or an edit, and stays until then")
    func errorBelongsToWhatWasTyped() async throws {
        let server = MockServer { request in
            ["/api/login", "/auth/token"].contains(request.path)
                ? .json(#"{"detail": "Invalid"}"#, status: 401)
                : .json(#"{"authenticated": false, "auth_required": true}"#)
        }
        let store = try await signInStore(server)
        let model = SignInModel(prefilledToken: nil, username: "admin")
        model.password = "wrong"
        model.token = "old"
        let changes: [(SignInModel.Method, (SignInModel) -> Void)] = [
            (.account, { $0.method = .shareLink }), (.account, { $0.username += "x" }), (.account, { $0.password += "x" }),
            (.shareLink, { $0.method = .account }), (.shareLink, { $0.token += "x" }),
        ]
        for (index, (method, change)) in changes.enumerated() {
            model.method = method
            await model.submit(using: store)
            #expect(model.error != nil)
            // A field can write back the text it already has.
            model.username = model.username
            #expect(model.error != nil)
            change(model)
            #expect(model.error == nil, "change \(index) left the error")
        }
    }

    @Test("An error about something typed before stays away, except the one about too many attempts",
          arguments: [401, 429])
    func lateError(status: Int) async throws {
        let server = MockServer { request in
            request.path == "/api/login"
                ? .init(status: status, headers: ["Content-Type": "application/json"], body: Data(#"{"detail": "No"}"#.utf8),
                        delay: 0.4)
                : .json(#"{"authenticated": false, "auth_required": true}"#)
        }
        let store = try await signInStore(server)
        let changes: [(SignInModel) -> Void] = [{ $0.password += "x" }, { $0.method = .shareLink }]
        for change in changes {
            let model = SignInModel(prefilledToken: nil, username: "admin")
            model.password = "wrong"
            let attempt = Task { await model.submit(using: store) }
            for _ in 0..<200 where !store.isSigningIn { try await Task.sleep(for: .milliseconds(1)) }
            #expect(store.isSigningIn)
            change(model)
            await attempt.value
            #expect(model.error == (status == 429 ? .api(.rateLimited) : nil))
            #expect(model.isLockedOut == (status == 429))
        }
    }

    @Test("A 429 turns the button off for the lockout, sends nothing more, then turns it back on")
    func rateLimitLockout() async throws {
        let server = MockServer { request in
            request.path == "/auth/token"
                ? .json(#"{"detail": "Too many login attempts. Try again later."}"#, status: 429)
                : .json(#"{"authenticated": false, "auth_required": true}"#)
        }
        let store = try await signInStore(server)
        let model = SignInModel(prefilledToken: "t", username: nil, lockout: .milliseconds(300))

        await model.submit(using: store)
        #expect(model.error == .api(.rateLimited))
        #expect(model.isLockedOut)
        #expect(!model.canSubmit)
        model.method = .account
        model.method = .shareLink
        #expect(model.error == .api(.rateLimited), "the button is off and nothing says why")

        await model.submit(using: store)
        #expect(server.requests(to: "/auth/token").count == 1)

        for _ in 0..<50 where model.isLockedOut {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!model.isLockedOut)
        #expect(model.canSubmit)
        #expect(server.requests(to: "/auth/token").count == 1, "the lockout ending must not retry")
    }
}
