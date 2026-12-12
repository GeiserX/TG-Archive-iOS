import Foundation

/// `GET /api/auth/check`. Public, so it also tells whether an address is an archive server at all:
/// the two flags are required, and a body without them is not one.
struct AuthCheck: Decodable, Hashable, Sendable {
    @RequiredFlexBool var authenticated: Bool
    @RequiredFlexBool var authRequired: Bool
    /// `master`, `viewer` or `token`.
    let role: String?
    let username: String?
    @OptionalFlexBool var noDownload: Bool?
    /// No login mode is configured on the server.
    @OptionalFlexBool var setupRequired: Bool?
    /// The server signs people in through a proxy identity header, which this app does not support.
    @OptionalFlexBool var proxyAuth: Bool?
}
