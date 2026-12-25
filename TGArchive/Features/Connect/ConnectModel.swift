import Foundation
import Observation

/// The connect screen's state: the address being typed and the result of probing it.
@MainActor @Observable
final class ConnectModel {
    var address: String
    private(set) var isConnecting = false
    private(set) var error: SessionError?
    @ObservationIgnored private var probe: Task<Result<Void, SessionError>, Never>?

    init(address: String = "") {
        self.address = address
    }

    var canConnect: Bool {
        !isConnecting && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The server answered that it has no login mode configured; the screen links the setup docs.
    var needsServerSetup: Bool { error == .setupRequired }

    /// Probes the address. True when the store moved on to sign-in or to the archive. A retry keeps the error until the
    /// answer.
    @discardableResult
    func connect(using store: SessionStore, retrying: Bool = false) async -> Bool {
        guard canConnect else { return false }
        isConnecting = true
        if !retrying { error = nil }
        defer { isConnecting = false }
        let task = Task { [address] () async -> Result<Void, SessionError> in
            do throws(SessionError) {
                return .success(try await store.connect(address))
            } catch {
                return .failure(error)
            }
        }
        probe = task
        switch await task.value {
        case .success:
            return true
        case let .failure(error):
            if !task.isCancelled { self.error = error }
            return false
        }
    }

    /// The user left the screen. An answer that still comes moves nothing.
    func cancel() {
        probe?.cancel()
    }

    /// What `PasteButton` hands over: the first non-empty string becomes the address and is probed at once.
    /// A share link carries its token to the sign-in screen.
    @discardableResult
    func paste(_ strings: [String], using store: SessionStore) async -> Bool {
        let text = strings.lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        guard let text else { return false }
        address = text
        return await connect(using: store)
    }
}
