import Foundation
import Testing
@testable import TGArchive

@Suite("Server addresses and share links")
struct ServerAddressTests {
    @Test("Accepted forms and the base URL each gives",
          arguments: [
              ("archive.example.com", "https://archive.example.com"),
              ("  archive.example.com/  \n", "https://archive.example.com"),
              ("archive.example.com:8000", "https://archive.example.com:8000"),
              ("http://192.168.1.20:8000", "http://192.168.1.20:8000"),
              ("HTTP://Archive.Example.com", "http://Archive.Example.com"),
              ("https://example.com/archive/", "https://example.com/archive"),
              ("https://example.com/tg/archive?x=1", "https://example.com/tg/archive"),
              ("http://127.0.0.1:8000", "http://127.0.0.1:8000"),
              ("localhost:8000", "https://localhost:8000"),
              ("http://[::1]:8000", "http://[::1]:8000"),
              ("https://user:pass@example.com", "https://example.com"),
          ])
    func accepted(_ text: String, _ base: String) throws {
        let parsed = try #require(ServerAddress.parse(text))
        #expect(parsed.address.baseURL.absoluteString == base)
        #expect(parsed.token == nil)
    }

    @Test("Two ways to write one server are the same server", arguments: [
        ("https://example.com", "HTTPS://Example.com:443/", true), ("http://example.com/a", "http://EXAMPLE.com:80/a/", true),
        ("https://example.com", "http://example.com", false), ("https://example.com", "https://example.com:8443", false),
        ("https://example.com/a", "https://example.com/A", false), ("https://example.com", "https://example.org", false),
    ])
    func equality(_ one: String, _ other: String, _ isSame: Bool) throws {
        let addresses = try [one, other].map { try #require(ServerAddress.parse($0)?.address) }
        #expect((addresses[0] == addresses[1]) == isSame)
        #expect(Set(addresses).count == (isSame ? 1 : 2))
    }

    @Test("Rejected input", arguments: ["", "   ", "ftp://example.com", "https://", "http:///path", "two words.com",
                                        "mailto:someone@example.com://x"])
    func rejected(_ text: String) {
        #expect(ServerAddress.parse(text) == nil)
    }

    @Test("A share link splits into the address and the token")
    func shareLink() throws {
        let hex = String(repeating: "ab12", count: 16)
        let parsed = try #require(ServerAddress.parse("https://example.com/archive/#token=\(hex)"))
        #expect(parsed.address.baseURL.absoluteString == "https://example.com/archive")
        #expect(parsed.token == hex)
    }

    @Test("A token that is not 64 hex characters passes through untouched")
    func nonHexToken() throws {
        let parsed = try #require(ServerAddress.parse("http://127.0.0.1:8000/#token=demo-share-link-not-a-secret"))
        #expect(parsed.address.baseURL.absoluteString == "http://127.0.0.1:8000")
        #expect(parsed.token == "demo-share-link-not-a-secret")

        let odd = try #require(ServerAddress.parse("example.com#token=Ab%2F_x&lang=en"))
        #expect(odd.token == "Ab%2F_x")
        #expect(ServerAddress.parse("example.com/#token=")?.token == nil)
        #expect(ServerAddress.parse("example.com/#other=1")?.token == nil)
    }

    @Test("Spaces and line breaks in a pasted link go; an address with a space stays refused")
    func brokenLink() throws {
        let parsed = try #require(ServerAddress.parse("https://example.com/archive/\n  #tok\nen=ab12 \r\ncd34\n"))
        #expect(parsed.address.baseURL.absoluteString == "https://example.com/archive")
        #expect(parsed.token == "ab12cd34")
        #expect(ServerAddress.parse("https://two words.com") == nil)
    }

    @Test("A link leads to its own server: host, port and path, whatever the case, and never from https to http", arguments: [
        ("https://archive.example.com", "https://Archive.example.com:443/", true),
        ("https://archive.example.com", "https://archive.example.com", true),
        ("https://archive.example.com", "https://other.example.com", false),
        ("https://archive.example.com", "https://archive.example.com:8443", false),
        ("https://archive.example.com", "https://archive.example.com/other", false),
        ("http://archive.local:8000", "https://archive.local:8000", false),
        ("http://archive.local", "https://archive.local", false),
        ("http://archive.local:8000", "http://archive.local:8000", true),
        ("http://archive.local:8000", "archive.local:8000", true), ("http://archive.local", "archive.local", true),
        ("https://archive.local:8000", "http://archive.local:8000", true),
        ("https://archive.example.com", "http://archive.example.com", true),
        ("https://archive.example.com:8443", "http://archive.example.com", false),
    ])
    func serverOfALink(_ address: String, _ link: String, _ leadsThere: Bool) throws {
        let server = try #require(ServerAddress.parse(address)).address
        #expect(server.isServer(of: try #require(ServerAddress.parse(link + "/#token=abc"))) == leadsThere)
    }

    @Test("Every request is built under the path prefix, never at the root")
    func prefixKept() throws {
        let address = try #require(ServerAddress.parse("https://example.com/tg")).address
        #expect(Endpoint.authCheck.url(base: address.baseURL).absoluteString == "https://example.com/tg/api/auth/check")
        #expect(Endpoint.tokenLogin.url(base: address.baseURL).absoluteString == "https://example.com/tg/auth/token")
        #expect(Endpoint.thumbnail(size: .large, ref: "Ab_c-1", key: "12_photo").url(base: address.baseURL)
            .absoluteString == "https://example.com/tg/media/thumb/400/Ab_c-1/12_photo")
    }

    @Test("The address survives the Keychain round trip, and the host is shown plainly")
    func codable() throws {
        let address = try #require(ServerAddress.parse("http://archive.local:8000/x")).address
        let decoded = try JSONDecoder().decode(ServerAddress.self, from: JSONEncoder().encode(address))
        #expect(decoded == address)
        #expect(address.host == "archive.local")
        #expect(!address.isHTTPS)
        #expect(try #require(ServerAddress.parse("example.com")).address.isHTTPS)
    }

    @Test("The port shows beside the host when it is not the scheme's own", arguments: [
        ("http://archive.local:8000/x", "archive.local:8000"), ("https://example.com:80", "example.com:80"),
        ("https://example.com:443", "example.com"), ("http://example.com:80", "example.com"),
        ("example.com", "example.com"), ("http://[fd00::1]:8000", "[fd00::1]:8000"),
    ])
    func hostAndPort(_ typed: String, _ shown: String) throws {
        #expect(try #require(ServerAddress.parse(typed)).address.hostAndPort == shown)
    }
}
