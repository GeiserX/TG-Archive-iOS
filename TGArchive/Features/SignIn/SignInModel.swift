import Foundation
import Observation

/// The sign-in screen's state: an account login or a share link, and what the last attempt said.
@MainActor @Observable
final class SignInModel {
    enum Method: Hashable, Sendable {
        case account
        case shareLink
    }

    var method: Method { didSet { if method != oldValue { forgetError() } } }
    var username: String { didSet { if username != oldValue { forgetError() } } }
    var password = "" { didSet { if password != oldValue { forgetError() } } }
    /// Shows the password as plain text, so a pasted one can be checked before it is sent.
    var revealsPassword = false
    /// A share link or a bare token, as typed or pasted.
    var token: String { didSet { if token != oldValue { forgetError() } } }
    private(set) var error: SessionError?
    /// After a 429 the button stays off for as long as the server says, or for a minute. Nothing is ever retried on its
    /// own.
    private(set) var isLockedOut = false

    /// Counts the edits, so an answer can tell that it is about something typed before.
    @ObservationIgnored private var edits = 0
    @ObservationIgnored private let lockout: Duration
    @ObservationIgnored private var unlock: Task<Void, Never>?

    init(prefilledToken: String?, username: String?, lockout: Duration = .seconds(60)) {
        method = prefilledToken == nil ? .account : .shareLink
        token = prefilledToken ?? ""
        self.username = username ?? ""
        self.lockout = lockout
    }

    /// The token to send: the `#token=` part of a pasted link, otherwise the text as typed, without line breaks. Its
    /// format is never checked; the server only needs a non-empty string.
    var tokenValue: String? { link?.token ?? token.filter { !$0.isNewline }.nonBlank }

    /// The typed text as a share link.
    private var link: ServerAddress.Parsed? {
        ServerAddress.parse(token).flatMap { $0.token == nil ? nil : $0 }
    }

    /// Whether `text` is `before` with one line break typed into it. A pasted link with a break in it is not.
    static func isReturn(_ text: String, in before: String) -> Bool {
        guard text.count == before.count + 1,
              let typed = zip(text.indices, before).first(where: { text[$0] != $1 })?.0 ?? text.indices.last,
              text[typed].isNewline else { return false }
        var rest = text
        rest.remove(at: typed)
        return rest == before
    }

    /// What the password's paste button hands over: the first non-empty string, without the spaces and line
    /// breaks a copy from a chat or a note adds around it, replaces the password.
    func pastePassword(_ strings: [String]) {
        let pasted = strings.lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let pasted else { return }
        password = pasted
    }

    private var trimmedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canSubmit: Bool {
        guard !isLockedOut else { return false }
        switch method {
        case .account: return !trimmedUsername.isEmpty && !password.isEmpty
        case .shareLink: return tokenValue != nil
        }
    }

    /// One attempt, only when the user asks. The store refuses a second one while the first is in flight. A retry keeps
    /// the error until the answer.
    func submit(using store: SessionStore, retrying: Bool = false) async {
        guard canSubmit, !store.isSigningIn else { return }
        if !retrying { error = nil }
        let sent = edits
        do {
            switch method {
            case .account:
                try await store.signIn(username: trimmedUsername, password: password)
            case .shareLink:
                guard let tokenValue else { return }
                // Its token means nothing to another server, and one for https must not go over plain http.
                if let link, let server = store.signInServer, !server.isServer(of: link) {
                    error = .otherServer
                    return
                }
                try await store.signIn(token: tokenValue)
            }
            password = ""
        } catch {
            if error == .api(.rateLimited) {
                lockOut(until: .now + lockout)
            } else if case let .api(.held(.rateLimited, until)) = error {
                lockOut(until: until)
            } else if edits != sent {
                return
            }
            self.error = error
        }
    }

    /// What the last attempt said is about what was typed then. Only the wait after too many attempts still holds.
    private func forgetError() {
        edits += 1
        if !isLockedOut { error = nil }
    }

    private func lockOut(until end: ContinuousClock.Instant) {
        isLockedOut = true
        unlock?.cancel()
        unlock = Task { [weak self] in
            try? await Task.sleep(until: end)
            guard !Task.isCancelled else { return }
            self?.isLockedOut = false
        }
    }
}
