import Foundation
import Testing
@testable import TGArchive

@MainActor
@Suite("Connect screen")
struct ConnectModelTests {
    private let vault = MemoryVault()

    @Test("Pasting a share link probes its server and opens sign-in with the token, even when it is not hex")
    func pasteShareLink() async throws {
        let server = MockServer(prefix: FakeArchive.prefix, handler: FakeArchive.handler())
        let store = FakeArchive.store(vault: vault)
        let model = ConnectModel()
        let link = "\(server.address.baseURL.absoluteString)/#token=demo-share-link-not-a-secret"

        let moved = await model.paste(["", "  \(link)\n"], using: store)

        #expect(moved)
        #expect(model.address == link)
        #expect(model.error == nil)
        #expect(!model.isConnecting)
        #expect(store.phase == .signIn(server.address, prefilledToken: "demo-share-link-not-a-secret", reason: nil))
        #expect(server.requests.map(\.path) == ["/archive/api/auth/check"])
    }

    @Test("A typed address goes to sign-in with nothing prefilled")
    func typedAddress() async throws {
        let server = MockServer(handler: FakeArchive.handler())
        let store = FakeArchive.store(vault: vault)
        let model = ConnectModel(address: server.address.baseURL.absoluteString)

        #expect(await model.connect(using: store))
        #expect(store.phase == .signIn(server.address, prefilledToken: nil, reason: nil))
    }

    @Test("Nothing to connect to sends nothing")
    func emptyInput() async {
        let store = FakeArchive.store(vault: vault)
        let model = ConnectModel(address: "   ")
        #expect(!model.canConnect)
        #expect(!(await model.connect(using: store)))
        #expect(!(await model.paste(["", " \n"], using: store)))
        #expect(model.error == nil)
        #expect(store.phase == .restoring)
    }

    @Test("A failed probe keeps the address, shows why, and offers the setup docs only for a server with no login mode",
          arguments: [
              (MockServer.Response.json("<!doctype html><html></html>"), SessionError.api(.notAnArchiveServer), false),
              (.json(#"{"authenticated": false, "auth_required": true, "setup_required": true}"#), .setupRequired, true),
              (.json(#"{"authenticated": true, "auth_required": true, "proxy_auth": true}"#), .proxyAuthUnsupported, false),
              (.transportFailure(.appTransportSecurityRequiresSecureConnection),
               .api(.transport(.appTransportSecurityRequiresSecureConnection)), false),
          ])
    func probeFailures(_ response: MockServer.Response, _ expected: SessionError, _ needsSetup: Bool) async {
        let server = MockServer { _ in response }
        let store = FakeArchive.store(vault: vault)
        let typed = server.address.baseURL.absoluteString
        let model = ConnectModel(address: typed)

        #expect(!(await model.connect(using: store)))
        #expect(model.error == expected)
        #expect(model.needsServerSetup == needsSetup)
        #expect(model.address == typed)
        #expect(model.canConnect)
        #expect(store.phase == .restoring)
    }

    @Test("Plain http to a remote server is explained as needing https")
    func httpsSentence() {
        let message = SessionError.api(.transport(.appTransportSecurityRequiresSecureConnection)).message
        #expect(message == String(localized: "api.error.httpsRequired"))
        #expect(message != String(localized: "api.error.offline"))
    }

    @Test("The server page says what to check when nothing answers there", arguments: [
        (URLError.Code.cannotConnectToHost, "connect.error.offline"), (.cannotFindHost, "connect.error.offline"),
        // A plain-http port answers https like this. It is no certificate.
        (.secureConnectionFailed, "connect.error.offline"), (.timedOut, "connect.error.timedOut"),
        (.serverCertificateUntrusted, "api.error.certificate"), (.serverCertificateHasBadDate, "api.error.certificate"),
        (.notConnectedToInternet, "api.error.offline"),
        (.appTransportSecurityRequiresSecureConnection, "api.error.httpsRequired"),
    ])
    func sentences(_ code: URLError.Code, _ key: String) {
        #expect(SessionError.api(.transport(code)).connectMessage == Bundle.main.localizedString(forKey: key, value: nil, table: nil))
    }

    @Test("Away from the server page a lost connection does not blame the address, and an error is the server's own")
    func otherSentences() {
        for code in [URLError.Code.cannotConnectToHost, .cannotFindHost, .secureConnectionFailed, .networkConnectionLost] {
            #expect(APIError.transport(code).message == String(localized: "api.error.offline"))
        }
        #expect(APIError.server(status: 502, detail: nil).message == String(localized: "api.error.server \(502)"))
        #expect(APIError.server(status: 405, detail: nil).message == String(localized: "api.error.status \(405)"))
    }

    @Test("A local address typed without a scheme says to type http://, and is never tried over it", arguments: [
        ("", URLError.Code.cannotConnectToHost, SessionError.nothingOverHTTPS),
        ("", .secureConnectionFailed, .nothingOverHTTPS), ("", .timedOut, .nothingOverHTTPS),
        ("", .serverCertificateUntrusted, .api(.transport(.serverCertificateUntrusted))),
        ("https://", .cannotConnectToHost, .api(.transport(.cannotConnectToHost))),
    ])
    func guessedHTTPS(_ scheme: String, _ code: URLError.Code, _ expected: SessionError) async throws {
        let server = MockServer(host: "nas-\(UUID().uuidString.lowercased())") { _ in .transportFailure(code) }
        let model = ConnectModel(address: scheme + server.address.host)
        #expect(!(await model.connect(using: FakeArchive.store(vault: vault))))
        #expect(model.error == expected)
        #expect(server.requests.count == 1)
    }

    @Test("Only an address iOS lets the app reach over plain http is local", arguments: [
        ("nas", true), ("nas:8000", true), ("NAS.local", true), ("nas.local.", true), ("192.168.1.4:8000", true),
        ("10.0.0.2", true), ("172.31.0.2", true), ("127.0.0.1", true), ("[fd00::1]", true), ("[::1]:8000", true),
        ("172.32.0.2", false), ("100.64.0.9", false), ("8.8.8.8", false), ("nas.lan", false), ("nas.home.arpa", false),
        ("archive.example.com", false), ("[2001:db8::1]", false),
    ])
    func local(_ typed: String, _ isLocal: Bool) throws {
        let parsed = try #require(ServerAddress.parse(typed))
        #expect(parsed.address.allowsPlainHTTP == isLocal)
        #expect(!parsed.hasScheme)
        #expect(try #require(ServerAddress.parse("HTTP://" + typed)).hasScheme)
    }

    @Test("An open server goes straight to the archive")
    func anonymousServer() async throws {
        let server = MockServer { _ in .json(#"{"authenticated": false, "auth_required": false}"#) }
        let store = FakeArchive.store(vault: vault)
        let model = ConnectModel(address: server.address.baseURL.absoluteString)

        #expect(await model.connect(using: store))
        guard case let .ready(session) = store.phase else {
            Issue.record("expected .ready, got \(store.phase)")
            return
        }
        #expect(session.stored.role == .anonymous)
    }

    @Test("A slow server gets words, a quick one none, and they go with the answer")
    func slowServer() async throws {
        let gate = MockServer.Gate()
        let server = MockServer { request in
            var response = FakeArchive.handler()(request)
            response.gate = gate
            return response
        }
        let store = FakeArchive.store(vault: vault)
        let model = ConnectModel(address: server.address.baseURL.absoluteString, slowAfter: .milliseconds(200))
        let probe = Task { await model.connect(using: store) }
        while !model.isConnecting { await Task.yield() }
        #expect(!model.isSlow, "it says so at once")
        let end = ContinuousClock.now + .seconds(10)
        while !model.isSlow, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.isSlow && model.isConnecting)
        gate.open()
        #expect(await probe.value)
        #expect(!model.isSlow)

        let quick = ConnectModel(address: server.address.baseURL.absoluteString, slowAfter: .milliseconds(1500))
        #expect(await quick.connect(using: store))
        try await Task.sleep(for: .seconds(2))
        #expect(!quick.isSlow, "the words came after the answer")
    }

    /// Waits for the words that the app still tries.
    private func waitUntilSlow(_ model: ConnectModel) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !model.isSlow, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.isSlow && model.isConnecting)
    }

    @Test("On a retry the words take the place of the last error, and go when the attempt is cancelled")
    func slowRetry() async throws {
        let gate = MockServer.Gate(), isGated = MockServer.Gate()
        let server = MockServer { _ in
            var response = MockServer.Response.json("<!doctype html><html></html>")
            if isGated.isOpen { response.gate = gate }
            return response
        }
        let store = FakeArchive.store(vault: vault)
        let model = ConnectModel(address: server.address.baseURL.absoluteString, slowAfter: .milliseconds(300))
        #expect(!(await model.connect(using: store)))
        #expect(model.error == .api(.notAnArchiveServer))

        isGated.open()
        let cancelled = Task { await model.connect(using: store, retrying: true) }
        while !model.isConnecting { await Task.yield() }
        #expect(model.error != nil, "the error went before there was anything to say")
        try await waitUntilSlow(model)
        #expect(model.error == nil, "the last error stands beside the words")
        model.cancel()
        #expect(!(await cancelled.value))
        #expect(!model.isSlow && !model.isConnecting && model.error == nil)

        let retry = Task { await model.connect(using: store, retrying: true) }
        try await waitUntilSlow(model)
        gate.open()
        #expect(!(await retry.value))
        #expect(!model.isSlow)
        #expect(model.error == .api(.notAnArchiveServer))
    }

    @Test("An answer for an address that is no longer in the field shows no error and moves nobody on",
          arguments: ["<!doctype html><html></html>", #"{"authenticated": false, "auth_required": false}"#])
    func editedWhileConnecting(_ answer: String) async throws {
        let gate = MockServer.Gate()
        let server = MockServer { _ in
            var response = MockServer.Response.json(answer)
            response.gate = gate
            return response
        }
        let store = FakeArchive.store(vault: vault)
        let model = ConnectModel(address: server.address.baseURL.absoluteString)
        let probe = Task { await model.connect(using: store) }
        while server.requests.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.address = "other.example.com"
        gate.open()
        #expect(!(await probe.value))
        #expect(model.error == nil)
        #expect(model.canConnect)
        #expect(store.phase == .restoring)
    }

    @Test("An error goes when its address is edited")
    func editedAddress() async {
        let server = MockServer { _ in .transportFailure(.cannotConnectToHost) }
        let model = ConnectModel(address: server.address.baseURL.absoluteString)
        #expect(!(await model.connect(using: FakeArchive.store(vault: vault))))
        #expect(model.error != nil)
        model.address = model.address
        #expect(model.error != nil, "it went without an edit")
        model.address += "0"
        #expect(model.error == nil)
    }
}
