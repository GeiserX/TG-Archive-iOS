import Foundation
import Network

/// The address of one archive server: scheme, host, optional port and optional path prefix, with no trailing
/// slash. The app builds every URL under it, so a server behind a reverse proxy at `/archive` works.
struct ServerAddress: Hashable, Sendable, Codable {
    /// As typed, for the screens.
    let baseURL: URL

    /// Two ways to write one server are equal: the case of the host and the scheme's own port say nothing.
    static func == (one: Self, other: Self) -> Bool { one.identity == other.identity }
    func hash(into hasher: inout Hasher) { hasher.combine(identity) }

    private var identity: [String] {
        [baseURL.scheme ?? "", host.lowercased(), "\(baseURL.port ?? (isHTTPS ? 443 : 80))", baseURL.path()]
    }

    /// What `parse` found in the text the user typed or pasted.
    struct Parsed: Hashable, Sendable {
        let address: ServerAddress
        /// The token of a pasted share link (`.../#token=VALUE`), exactly as written.
        let token: String?
        /// The text began with http:// or https://. Without one, https is a guess.
        let hasScheme: Bool
    }

    /// The host as shown to the user ("where the password goes").
    var host: String { baseURL.host(percentEncoded: false) ?? baseURL.absoluteString }

    /// The host, with the port when it is not the scheme's own.
    var hostAndPort: String {
        guard let port = baseURL.port, port != (isHTTPS ? 443 : 80) else { return host }
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    var isHTTPS: Bool { baseURL.scheme == "https" }

    /// Whether a share link leads here, so that its token may be sent here: the same host, port and path. A link that says
    /// https never leads to plain http. One that says http can lead to https, where the token is safer, also from one
    /// scheme's own port to the other's. A link without a scheme goes by this server's.
    func isServer(of link: Parsed) -> Bool {
        let other = link.address
        let saysHTTPS = link.hasScheme ? other.isHTTPS : isHTTPS
        guard isHTTPS || !saysHTTPS, host.lowercased() == other.host.lowercased(),
              baseURL.path() == other.baseURL.path() else { return false }
        let own = isHTTPS ? 443 : 80, others = saysHTTPS ? 443 : 80
        let port = baseURL.port ?? own, otherPort = other.baseURL.port ?? others
        return port == otherPort || port == own && otherPort == others
    }

    /// iOS lets the app use plain http here (`NSAllowsLocalNetworking`): a name without a dot, one under `.local`,
    /// or an address in a private range. Not `.lan`, `.home.arpa` or a VPN's 100.64.0.0/10.
    var allowsPlainHTTP: Bool {
        var host = (baseURL.host(percentEncoded: false) ?? "").lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if let ip = IPv4Address(host) {
            let bytes = [UInt8](ip.rawValue)
            return switch (bytes[0], bytes[1]) {
            case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31): true
            default: false
            }
        }
        if let ip = IPv6Address(host) {
            return ip.isLoopback || ip.isLinkLocal || ip.isUniqueLocal
        }
        return !host.isEmpty && (!host.contains(".") || host.hasSuffix(".local"))
    }

    /// Accepts `host`, `host:8000`, `http(s)://host[:port][/prefix]` and a share link
    /// `https://host[/prefix]/#token=VALUE`. The scheme defaults to https. Returns nil for anything else.
    /// The token is never checked for format: the server only needs a non-empty string.
    static func parse(_ text: String) -> Parsed? {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A link copied from a chat or a mail can come with line breaks and spaces in it. A link has none of its own.
        let joined = rest.filter { !$0.isWhitespace }
        if joined.contains("#token=") { rest = joined }
        guard !rest.isEmpty, !rest.contains(where: \.isWhitespace) else { return nil }

        var token: String?
        if let hash = rest.firstIndex(of: "#") {
            let fragment = rest[rest.index(after: hash)...]
            for pair in fragment.split(separator: "&") where pair.hasPrefix("token=") {
                let value = pair.dropFirst("token=".count)
                if !value.isEmpty { token = String(value) }
            }
            rest = String(rest[..<hash])
        }

        let lowered = rest.lowercased()
        let hasScheme = lowered.hasPrefix("http://") || lowered.hasPrefix("https://")
        if hasScheme {
            // Kept as typed; the scheme is lowercased below.
        } else if rest.contains("://") {
            return nil
        } else {
            rest = "https://" + rest
        }

        guard var components = URLComponents(string: rest),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty
        else { return nil }
        components.scheme = scheme
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        components.percentEncodedPath = path
        guard let url = components.url else { return nil }
        return Parsed(address: ServerAddress(baseURL: url), token: token, hasScheme: hasScheme)
    }

    init(baseURL: URL) {
        self.baseURL = baseURL
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let parsed = ServerAddress.parse(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a server address")
        }
        self = parsed.address
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(baseURL.absoluteString)
    }
}
