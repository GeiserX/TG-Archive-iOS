import Foundation

/// Every way a call to the archive server can fail, mapped from the status code and the `{"detail": ...}` body.
enum APIError: Error, Equatable, Sendable {
    /// 401. On a login route: wrong credentials or link. On any other route: the session ended on the server.
    case unauthorized
    /// 403. Downloads are off for this login (media), or a master route (never called).
    case forbidden(detail: String?)
    /// 404. Unknown chat, a chat this login no longer sees, or no thumbnail for the file.
    case notFound
    /// 429 from a login route. The shared login rate limit, 15 attempts per client IP in 5 minutes. Never retried.
    case rateLimited
    /// 429 from any other route: the server, or a proxy before it, asks for fewer requests.
    case tooManyRequests
    /// 400 or 422. A bad parameter or body.
    case badRequest(detail: String?)
    /// 503 (database unreachable, no login mode configured), or 500 `Database not available` from `/auth/token`.
    case serverUnavailable(detail: String?)
    /// Any other status.
    case server(status: Int, detail: String?)
    /// The address answers, but not as a Telegram-Archive server.
    case notAnArchiveServer
    /// No answer: offline, timed out, refused, blocked by App Transport Security, or cancelled.
    case transport(URLError.Code)
    /// The answer did not decode. Carries the coding path, never the payload.
    case decoding(String)
    /// The server named the time to wait (`Retry-After`). Until then the app asks for nothing on that route.
    indirect case held(APIError, until: ContinuousClock.Instant)

    /// Maps a non-2xx answer. Only a login route's 429 is about sign-in attempts.
    static func from(_ response: HTTPURLResponse, body: Data, isSignIn: Bool = false) -> APIError {
        let error = from(status: response.statusCode, body: body, isSignIn: isSignIn)
        guard [408, 429].contains(response.statusCode) || response.statusCode >= 500,
              let wait = RetryAfter.wait(in: response) else { return error }
        return .held(error, until: .now + wait)
    }

    private static func from(status: Int, body: Data, isSignIn: Bool) -> APIError {
        let detail = (try? JSONDecoder().decode(ErrorBody.self, from: body))?.detail
        switch status {
        case 400, 422: return .badRequest(detail: detail)
        case 401: return .unauthorized
        case 403: return .forbidden(detail: detail)
        case 404: return .notFound
        case 429: return isSignIn ? .rateLimited : .tooManyRequests
        case 503: return .serverUnavailable(detail: detail)
        case 500 where detail == "Database not available": return .serverUnavailable(detail: detail)
        default: return .server(status: status, detail: detail)
        }
    }

    /// Maps a failure of the request itself.
    static func from(transport error: any Error) -> APIError {
        if let urlError = error as? URLError { return .transport(urlError.code) }
        if error is CancellationError { return .transport(.cancelled) }
        return .transport(.unknown)
    }

    var isCancellation: Bool { self == .transport(.cancelled) }

    /// The same request can work later. Anything else needs another input, another login or another server.
    var canRetry: Bool {
        switch self {
        case .transport(.appTransportSecurityRequiresSecureConnection): false
        case .transport: !isCertificate
        // 408: the server gave up waiting for the request.
        case let .server(status, _): status >= 500 || status == 408
        case .serverUnavailable: !isSetupMissing
        case .decoding, .tooManyRequests: true
        // Even after too many sign-ins: here the time to wait is known.
        case let .held(error, _): error == .rateLimited || error.canRetry
        case .unauthorized, .forbidden, .notFound, .rateLimited, .badRequest, .notAnArchiveServer: false
        }
    }

    /// When the server takes the same request again, if it said so.
    var retryAt: ContinuousClock.Instant? {
        if case let .held(_, until) = self { until } else { nil }
    }

    /// This device has no connection at all, so the failure says nothing about the server or its address.
    var isOffline: Bool {
        switch self {
        case .transport(.notConnectedToInternet), .transport(.dataNotAllowed), .transport(.internationalRoamingOff): true
        default: false
        }
    }

    /// The server answers, but nobody set up a way to sign in.
    private var isSetupMissing: Bool {
        guard case let .serverUnavailable(detail) = self else { return false }
        return detail?.localizedCaseInsensitiveContains("not configured") == true
    }

    /// The server's certificate was refused. Any other failed handshake (`.secureConnectionFailed`) means that
    /// nothing speaks https there, as at a plain-http port.
    var isCertificate: Bool {
        switch self {
        case .transport(.serverCertificateUntrusted), .transport(.serverCertificateHasBadDate),
             .transport(.serverCertificateHasUnknownRoot), .transport(.serverCertificateNotYetValid): true
        default: false
        }
    }

    /// The sentence for the server page, where the address itself can be wrong.
    var connectMessage: String {
        switch self {
        case .transport(.timedOut):
            String(localized: "connect.error.timedOut")
        case .transport(.appTransportSecurityRequiresSecureConnection), .transport(.cancelled):
            message
        case .transport where isOffline:
            message
        case .transport where !isCertificate:
            String(localized: "connect.error.offline")
        default:
            message
        }
    }

    /// One localized sentence per case, for the error banner.
    var message: String {
        switch self {
        case .unauthorized:
            String(localized: "api.error.unauthorized")
        case .forbidden:
            String(localized: "api.error.forbidden")
        case .notFound:
            String(localized: "api.error.notFound")
        case .rateLimited:
            String(localized: "api.error.rateLimited")
        // The button counts the time down, so the sentence names none.
        case .held(.rateLimited, _):
            String(localized: "api.error.rateLimited.held")
        case let .held(error, _):
            error.message
        case .tooManyRequests:
            String(localized: "api.error.tooManyRequests")
        case .badRequest:
            String(localized: "api.error.badRequest")
        case let .serverUnavailable(detail):
            if isSetupMissing {
                String(localized: "api.error.setupRequired")
            } else if detail?.localizedCaseInsensitiveContains("database") == true {
                String(localized: "api.error.serverUnavailable")
            } else {
                // A proxy answers 503 too, and says nothing about a database.
                String(localized: "api.error.server \(503)")
            }
        case let .server(status, _):
            status >= 500 ? String(localized: "api.error.server \(status)") : String(localized: "api.error.status \(status)")
        case .notAnArchiveServer:
            String(localized: "api.error.notAnArchiveServer")
        case .transport(.appTransportSecurityRequiresSecureConnection):
            String(localized: "api.error.httpsRequired")
        case .transport(.cancelled):
            String(localized: "api.error.cancelled")
        case .transport(.timedOut):
            String(localized: "api.error.timedOut")
        case .transport where isCertificate:
            String(localized: "api.error.certificate")
        case .transport:
            String(localized: "api.error.offline")
        case .decoding:
            String(localized: "api.error.decoding")
        }
    }
}

/// The pauses that servers asked for, by route or by server, each with its error until it is over.
struct Holds<Key: Hashable & Sendable>: Sendable {
    private(set) var errors: [Key: APIError] = [:]

    init() {}

    /// The error of a pause that still runs.
    func error(for key: Key) -> APIError? { errors[key].flatMap { Self.runs($0) ? $0 : nil } }

    private static func runs(_ error: APIError) -> Bool { error.retryAt.map { $0 > .now } ?? false }

    /// Keeps the pause an error asks for, if it asks for one, and returns the error that counts: a shorter pause never
    /// replaces a longer one.
    mutating func add(_ error: APIError, for key: Key) -> APIError {
        guard let until = error.retryAt else { return error }
        errors = errors.filter { Self.runs($0.value) }
        if let running = self.error(for: key), let end = running.retryAt, end > until { return running }
        errors[key] = error
        return error
    }
}

/// How long a `Retry-After` header asks to wait: a number of seconds, or an HTTP date.
enum RetryAfter {
    /// A longer wait is cut to a day, so a server's mistake cannot turn Retry off for good.
    static let longest = 86_400.0

    /// Nil without the header, with one that says nothing usable, and when the time is already over. A date counts from
    /// the server's own `Date`, because this device's clock can be wrong.
    static func wait(in response: HTTPURLResponse, now: Date = Date()) -> Duration? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
              !value.isEmpty else { return nil }
        let seconds: Double
        if value.allSatisfy({ $0.isASCII && $0.isNumber }) {
            seconds = Double(value) ?? 0
        } else if let date = date(value) {
            seconds = date.timeIntervalSince(response.value(forHTTPHeaderField: "Date").flatMap(Self.date) ?? now)
        } else {
            return nil
        }
        return seconds > 0 ? .seconds(min(seconds, longest)) : nil
    }

    /// The three forms of a date that HTTP allows.
    private static func date(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        for format in ["EEE, dd MMM yyyy HH:mm:ss 'GMT'", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}

/// The body of every error answer. FastAPI's validation errors carry a list instead of a string; that reads
/// as no detail.
struct ErrorBody: Decodable, Sendable {
    let detail: String?

    private enum CodingKeys: String, CodingKey { case detail }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        detail = try? container.decodeIfPresent(String.self, forKey: .detail)
    }
}
