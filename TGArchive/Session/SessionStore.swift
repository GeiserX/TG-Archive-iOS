import Foundation
import Observation
import os

/// Why the sign-in screen is showing instead of the archive.
enum EndReason: Hashable, Sendable {
    /// The stored cookie's expiry date passed; found at launch without asking the server.
    case expired
    /// The server answered 401, or the launch check said the session is gone.
    case ended
}

/// A signed-in session: what the Keychain keeps, and the client that talks with its cookie.
struct Session: Equatable, Sendable {
    let stored: StoredSession
    let client: APIClient

    static func == (lhs: Session, rhs: Session) -> Bool {
        lhs.stored == rhs.stored && lhs.client === rhs.client
    }
}

/// Why connecting or signing in did not get to the archive.
enum SessionError: Error, Equatable, Sendable {
    /// The text is not a server address or share link.
    case invalidAddress
    /// The server has no login mode configured.
    case setupRequired
    /// The server signs people in through a proxy identity header.
    case proxyAuthUnsupported
    /// A sign-in is already in flight; none is ever started twice or retried.
    case busy
    /// There is no server to sign in to yet.
    case noServer
    /// `/api/login` answered 401.
    case wrongCredentials
    /// `/auth/token` answered 401: the share link is invalid, revoked or expired.
    case invalidLink
    /// The pasted link leads to another server than the one on the sign-in page.
    case otherServer
    /// The app guessed https for a local address typed without http:// or https://, and nothing answered.
    case nothingOverHTTPS
    case api(APIError)

    /// The same try can work later. A refused password or link, or a wrong address, stays refused.
    var canRetry: Bool {
        switch self {
        case .nothingOverHTTPS: true
        case let .api(error): error.canRetry
        case .invalidAddress, .setupRequired, .proxyAuthUnsupported, .busy, .noServer, .wrongCredentials, .invalidLink, .otherServer: false
        }
    }

    /// The sentence for the server page, where the address itself can be wrong.
    var connectMessage: String {
        if case let .api(error) = self { error.connectMessage } else { message }
    }

    /// When the server takes another try, if it said so.
    var retryAt: ContinuousClock.Instant? {
        if case let .api(error) = self { error.retryAt } else { nil }
    }

    var message: String {
        switch self {
        case .invalidAddress: String(localized: "session.error.invalidAddress")
        case .setupRequired: String(localized: "api.error.setupRequired")
        case .proxyAuthUnsupported: String(localized: "session.error.proxyAuthUnsupported")
        case .busy: String(localized: "session.error.busy")
        case .noServer: String(localized: "session.error.invalidAddress")
        case .wrongCredentials: String(localized: "session.error.wrongCredentials")
        case .invalidLink: String(localized: "session.error.invalidLink")
        case .otherServer: String(localized: "session.error.otherServer")
        case .nothingOverHTTPS: String(localized: "connect.error.noHTTPS")
        case let .api(error): error.message
        }
    }
}

/// The one owner of session state. One install holds at most one server session, the app never creates one
/// the user did not ask for, and every way out runs the same local wipe.
@MainActor @Observable
final class SessionStore {
    enum Phase: Equatable {
        case restoring
        case connect
        case signIn(ServerAddress, prefilledToken: String?, reason: EndReason?)
        case ready(Session)
    }

    private(set) var phase: Phase = .restoring
    /// True while a sign-in request is in flight.
    private(set) var isSigningIn = false
    /// The launch check could not reach the server. The session is kept; the screen shows a banner.
    private(set) var connectionProblem: APIError?
    /// The server that did not confirm the last sign-out. Its session may still be active there.
    private(set) var signOutUnconfirmedAt: ServerAddress?

    /// The last server address, to prefill the connect screen.
    var lastServer: String? { defaults.string(forKey: Keys.lastServer) }
    /// The last account name, to prefill the sign-in screen.
    var lastUsername: String? { defaults.string(forKey: Keys.lastUsername) }

    /// The downloaded files of the session.
    @ObservationIgnored let files: FileStore

    @ObservationIgnored private let vault: any SessionVault
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let configuration: URLSessionConfiguration
    @ObservationIgnored private let cache: URLCache
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var stopSteps: [@MainActor () async -> Void] = []
    @ObservationIgnored private var wipeSteps: [@MainActor () async -> Void] = []
    /// The end of the last session, on the server and here. Everything that ends one or starts one waits for it.
    @ObservationIgnored private var teardown: Task<Void, Never>?
    /// The servers that asked to wait before the next sign-in, and before the next `GET /api/auth/check`, whoever sends it.
    /// Each try makes its own client, so the store remembers.
    @ObservationIgnored private var signInHolds = Holds<ServerAddress>()
    @ObservationIgnored private var checkHolds = Holds<ServerAddress>()

    private static let log = Logger(subsystem: "io.github.geiserx.tgarchive", category: "session")

    private enum Keys {
        static let lastServer = "lastServer"
        static let lastUsername = "lastUsername"
        static let installMarker = "installMarker"
        /// The `id` of the only login that a launch may bring back, empty once it is over. Missing after an update from a
        /// version that gave logins no `id`.
        static let currentLogin = "currentLogin"
    }

    private enum Credential {
        case password(username: String, password: String)
        case token(String)
    }

    init(vault: any SessionVault = KeychainStore(), defaults: UserDefaults = .standard,
         configuration: URLSessionConfiguration = .default, cache: URLCache = APIClient.sharedCache,
         files: FileStore = .shared, now: @escaping () -> Date = Date.init) {
        self.vault = vault
        self.defaults = defaults
        self.configuration = configuration
        self.cache = cache
        self.files = files
        self.now = now
    }

    /// Adds a step that stops the session's own work. It runs as soon as the session is over, before the sign-out call
    /// to the server, which can take seconds, and again when the wipe starts.
    func addStopStep(_ step: @escaping @MainActor () async -> Void) {
        stopSteps.append(step)
    }

    /// Adds a step to the local wipe that runs on sign-out and when the session ends: the media loader's
    /// purge, the player.
    func addWipeStep(_ step: @escaping @MainActor () async -> Void) {
        wipeSteps.append(step)
    }

    // MARK: - Launch

    /// Loads the stored session. Never signs in on its own, so a launch never spends one of the user's
    /// server sessions.
    func restore() async {
        if !defaults.bool(forKey: Keys.installMarker) {
            guard await cleanUpAfterReinstall() else {
                phase = .connect
                return
            }
        }
        let current = defaults.string(forKey: Keys.currentLogin)
        var stored: StoredSession?
        do {
            // Once the last login is over, what the Keychain holds does not count, whether or not it can be read.
            if current != "" { stored = try vault.load() }
        } catch {
            // The session can be there and not readable now, so everything of it stays.
            Self.log.error("keychain read failed: \(String(describing: error), privacy: .public)")
            phase = .connect
            return
        }
        guard let stored, stored.id == current else {
            // An app that was closed in the middle of a sign-out has left them, or the Keychain did not delete the login.
            if stored != nil || current != nil { deleteStored() }
            cache.removeAllCachedResponses()
            await files.clear()
            phase = .connect
            return
        }
        if stored.isExpired(at: now()) {
            phase = .signIn(stored.server, prefilledToken: nil, reason: .expired)
            await tearDown { await self.wipeLocal(client: nil) }
            return
        }
        let session = Session(stored: stored, client: makeClient(stored.server, cookie: stored.cookie))
        phase = .ready(session)
        await verify(session)
    }

    /// The Keychain outlives the app, so the first launch of a new install releases any session a previous
    /// install left behind. False when the Keychain does not let it: then nothing may be restored, and the next launch
    /// tries again.
    private func cleanUpAfterReinstall() async -> Bool {
        do {
            if let leftover = try vault.load(), leftover.cookie != nil {
                let client = makeClient(leftover.server, cookie: leftover.cookie)
                _ = await logout(using: client)
                client.urlSession.invalidateAndCancel()
            }
            try vault.delete()
        } catch {
            Self.log.error("cleanup after a reinstall failed: \(String(describing: error), privacy: .public)")
            return false
        }
        defaults.set(true, forKey: Keys.installMarker)
        return true
    }

    /// The user closed the launch check's banner.
    func dismissConnectionProblem() {
        connectionProblem = nil
    }

    /// The launch check, run after the archive is already showing.
    private func verify(_ session: Session) async {
        do {
            let check: AuthCheck = try await session.client.get(.authCheck)
            connectionProblem = nil
            if check.authRequired && !check.authenticated {
                await sessionEnded(session.client)
            }
        } catch {
            if error == .unauthorized {
                await sessionEnded(session.client)
            } else if !error.isCancellation {
                connectionProblem = checkHolds.add(error, for: session.stored.server)
            }
        }
    }

    // MARK: - Connect and sign in

    /// Probes the typed or pasted address and moves to the next step: sign-in, or the archive itself when the
    /// server runs in anonymous mode. Cancelled, it changes nothing, however late the server answers.
    func connect(_ text: String) async throws(SessionError) {
        guard let parsed = ServerAddress.parse(text) else { throw .invalidAddress }
        if let hold = checkHolds.error(for: parsed.address) { throw .api(hold) }
        let probe = makeClient(parsed.address, cookie: nil)
        defer { probe.urlSession.finishTasksAndInvalidate() }
        let check: AuthCheck
        do {
            check = try await probe.get(.authCheck)
        } catch {
            switch checkHolds.add(error, for: parsed.address) {
            case .decoding, .notFound: throw .api(.notAnArchiveServer)
            // Never tried over http instead: a password would then go unprotected without the user's choice.
            case .transport where !parsed.hasScheme && parsed.address.allowsPlainHTTP
                && !error.isCertificate && !error.isCancellation && !error.isOffline: throw .nothingOverHTTPS
            case let error: throw .api(error)
            }
        }
        if check.setupRequired == true { throw .setupRequired }
        if check.proxyAuth == true { throw .proxyAuthUnsupported }
        await teardown?.value
        if Task.isCancelled { throw .api(.transport(.cancelled)) }
        // Leaving the archive for another sign-in ends the session it showed, so a relaunch never brings
        // back a server the user moved away from.
        await releaseCurrentSession()
        if Task.isCancelled { throw .api(.transport(.cancelled)) }
        defaults.set(parsed.address.baseURL.absoluteString, forKey: Keys.lastServer)
        if !check.authRequired {
            startAnonymous(at: parsed.address)
            return
        }
        phase = .signIn(parsed.address, prefilledToken: parsed.token, reason: nil)
    }

    func signIn(username: String, password: String) async throws(SessionError) {
        try await signIn(with: .password(username: username, password: password))
    }

    /// The token is sent exactly as given: the server only needs a non-empty string.
    func signIn(token: String) async throws(SessionError) {
        try await signIn(with: .token(token))
    }

    /// Opens the server shown on the sign-in screen without a login, for a server in anonymous mode.
    func continueAnonymously() async {
        guard case let .signIn(server, _, _) = phase else { return }
        await releaseCurrentSession()
        startAnonymous(at: server)
    }

    /// "Try the demo": opens the invented archive bundled in the app. Nothing is stored, so a relaunch shows
    /// the connect screen again, and Exit Demo goes back there like a Disconnect. Cancelled, it opens nothing.
    func startDemo() async throws(SessionError) {
        await releaseCurrentSession()
        if Task.isCancelled { throw .api(.transport(.cancelled)) }
        let stored = StoredSession(server: DemoArchive.address, cookie: nil, cookieExpires: nil, username: nil,
                                   role: .anonymous, noDownload: false)
        connectionProblem = nil
        phase = .ready(Session(stored: stored, client: DemoArchive.client()))
    }

    /// Where a sign-in goes.
    var signInServer: ServerAddress? {
        switch phase {
        case let .signIn(server, _, _): server
        case let .ready(session): session.stored.server
        case .restoring, .connect: nil
        }
    }

    private func signIn(with credential: Credential) async throws(SessionError) {
        guard !isSigningIn else { throw .busy }
        guard let server = signInServer else { throw .noServer }
        // A login that cannot be checked now would only spend one of the user's sessions.
        if let hold = signInHolds.error(for: server) ?? checkHolds.error(for: server) { throw .api(hold) }
        isSigningIn = true
        defer { isSigningIn = false }

        // A sign-in never strands a server session: release the one this install holds first.
        await releaseCurrentSession()
        // The server can have asked for a pause meanwhile.
        if let hold = signInHolds.error(for: server) ?? checkHolds.error(for: server) { throw .api(hold) }

        let client = makeClient(server, cookie: nil)
        defer { client.urlSession.finishTasksAndInvalidate() }
        let response: LoginResponse
        let cookie: HTTPCookie?
        do {
            switch credential {
            case let .password(username, password):
                (response, cookie) = try await client.post(.login, body: LoginBody(username: username, password: password))
            case let .token(token):
                (response, cookie) = try await client.post(.tokenLogin, body: TokenBody(token: token))
            }
        } catch {
            // A 401 from a login route is about what the user typed, never about a session.
            guard error == .unauthorized else { throw .api(signInHolds.add(error, for: server)) }
            switch credential {
            case .password: throw .wrongCredentials
            case .token: throw .invalidLink
            }
        }

        guard let cookie else {
            // `/api/login` on a server in anonymous mode answers 200 with a message and sets no cookie.
            if response.message != nil {
                startAnonymous(at: server)
                return
            }
            throw .api(.decoding("no session cookie in the sign-in answer"))
        }

        let signedIn = makeClient(server, cookie: cookie.value)
        let check: AuthCheck
        do throws(APIError) {
            if let hold = checkHolds.error(for: server) { throw hold }
            check = try await signedIn.get(.authCheck)
        } catch {
            // Known before the sign-out, which can take a while.
            let error = checkHolds.add(error, for: server)
            _ = await logout(using: signedIn)
            signedIn.urlSession.invalidateAndCancel()
            throw .api(error)
        }
        guard check.authenticated else {
            signedIn.urlSession.invalidateAndCancel()
            throw .api(.unauthorized)
        }

        let stored = StoredSession(
            server: server,
            cookie: cookie.value,
            cookieExpires: cookie.expiresDate,
            username: check.username ?? response.username,
            role: StoredSession.Role(serverRole: check.role ?? response.role),
            noDownload: check.noDownload ?? response.noDownload ?? false,
            id: UUID().uuidString
        )
        save(stored)
        if case let .password(username, _) = credential {
            defaults.set(username, forKey: Keys.lastUsername)
        }
        connectionProblem = nil
        if signOutUnconfirmedAt == server { signOutUnconfirmedAt = nil }
        phase = .ready(Session(stored: stored, client: signedIn))
    }

    private func startAnonymous(at server: ServerAddress) {
        let stored = StoredSession(server: server, cookie: nil, cookieExpires: nil, username: nil,
                                   role: .anonymous, noDownload: false, id: UUID().uuidString)
        save(stored)
        connectionProblem = nil
        if signOutUnconfirmedAt == server { signOutUnconfirmedAt = nil }
        phase = .ready(Session(stored: stored, client: makeClient(server, cookie: nil)))
    }

    /// Runs the end of a session after the one before it, so none of them ever meets a newer session.
    private func tearDown(_ work: @escaping @MainActor () async -> Void) async {
        let last = teardown
        let task = Task {
            await last?.value
            await work()
        }
        teardown = task
        await task.value
    }

    /// Ends the session this install holds, on the server and locally, without changing the phase.
    private func releaseCurrentSession() async {
        await tearDown { await self.release() }
    }

    private func release() async {
        var client: APIClient?
        var stored: StoredSession?
        if case let .ready(session) = phase {
            client = session.client
            stored = session.stored
            signOutUnconfirmedAt = nil
            // The old session is gone from here on, whether or not the new sign-in works.
            phase = .signIn(session.stored.server, prefilledToken: nil, reason: nil)
        } else {
            do {
                stored = try vault.load()
                if stored == nil { return }
            } catch {
                // A login can be there that cannot be read now. A launch keeps everything of it, but the next session
                // must not start with its cache and downloads.
                Self.log.error("keychain read failed: \(String(describing: error), privacy: .public)")
            }
        }
        await stopWork()
        if let stored, stored.cookie != nil {
            let logoutClient = client ?? makeClient(stored.server, cookie: stored.cookie)
            signOutUnconfirmedAt = await logout(using: logoutClient) ? nil : stored.server
            client = logoutClient
        }
        await wipeLocal(client: client)
    }

    // MARK: - Sign out and session end

    /// Settings' Sign out (Disconnect on an anonymous server): tells the server, then wipes everything local.
    /// The wipe runs whatever the server answers. Without its word the session may last there until it expires.
    func signOut() async {
        guard case let .ready(session) = phase else { return }
        let stored = session.stored
        // The sign-in screen shows while the server is still asked: an older answer says nothing about this session.
        signOutUnconfirmedAt = nil
        phase = stored.role == .anonymous
            ? .connect
            : .signIn(stored.server, prefilledToken: nil, reason: nil)
        deleteStored()
        await tearDown {
            await self.stopWork()
            if stored.cookie != nil {
                self.signOutUnconfirmedAt = await self.logout(using: session.client) ? nil : stored.server
            }
            await self.wipeLocal(client: session.client)
        }
    }

    /// The server ended the session: a 401 from any route other than sign-in, or the launch check. Runs the
    /// sign-out wipe without the server call. A burst of 401s from parallel loads makes one transition, and a
    /// late 401 from an older session's client is ignored.
    func sessionEnded(_ client: APIClient? = nil) async {
        guard case let .ready(session) = phase else { return }
        if let client, client !== session.client { return }
        phase = .signIn(session.stored.server, prefilledToken: nil, reason: .ended)
        deleteStored()
        await tearDown { await self.wipeLocal(client: session.client) }
    }

    // MARK: - Helpers

    private func makeClient(_ server: ServerAddress, cookie: String?) -> APIClient {
        APIClient(server: server, cookie: cookie, configuration: configuration, cache: cache)
    }

    /// `POST /api/logout` with a 5 s timeout. True only when the server says that the session is over: `success`, or a
    /// 401 for a session that it no longer knows.
    private func logout(using client: APIClient) async -> Bool {
        do {
            let answer: (value: LoginResponse, setCookie: HTTPCookie?) = try await client.post(.logout, body: [String: String]())
            return answer.value.success == true
        } catch {
            return error == .unauthorized
        }
    }

    private func stopWork() async {
        for step in stopSteps { await step() }
    }

    /// The native form of the server's `Clear-Site-Data: "cache"`, plus everything else the session left.
    private func wipeLocal(client: APIClient?) async {
        deleteStored()
        // Before the client ends: a download it cancels would give its turn to one that waits.
        await stopWork()
        cache.removeAllCachedResponses()
        // Never `invalidateAndCancel()` here: views still holding this client would crash on their next request.
        client?.end()
        for step in wipeSteps {
            await step()
        }
        await files.clear()
    }

    /// This login is the current one from before it is written: if the app is closed in between, or the write fails, an old
    /// one that is still there does not count, and a new one that is there does.
    private func save(_ stored: StoredSession) {
        defaults.set(stored.id, forKey: Keys.currentLogin)
        defaults.set(true, forKey: Keys.installMarker)
        do {
            try vault.save(stored)
        } catch {
            Self.log.error("keychain write failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// No login is current from before the deletion: when it fails, or the app is closed before it, no launch brings the
    /// session back, and each one tries again.
    private func deleteStored() {
        defaults.set("", forKey: Keys.currentLogin)
        do {
            try vault.delete()
        } catch {
            Self.log.error("keychain delete failed: \(String(describing: error), privacy: .public)")
        }
    }
}
