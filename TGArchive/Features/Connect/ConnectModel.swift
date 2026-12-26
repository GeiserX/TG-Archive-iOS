import Foundation
import Observation

/// The connect screen's state: the address being typed and the result of probing it.
@MainActor @Observable
final class ConnectModel {
    /// An error is about the address it came for, so it goes when that changes.
    var address: String {
        didSet { if address != oldValue, !isConnecting { error = nil } }
    }
    private(set) var isConnecting = false
    /// The server has not answered for a while, so the screen says that the app still tries.
    private(set) var isSlow = false
    private let slowAfter: Duration
    private(set) var error: SessionError?
    @ObservationIgnored private var probe: Task<Result<Void, SessionError>, Never>?

    init(address: String = "", slowAfter: Duration = .seconds(5)) {
        self.address = address
        self.slowAfter = slowAfter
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
        let slow = Task {
            try? await Task.sleep(for: slowAfter)
            if !Task.isCancelled { isSlow = true }
        }
        defer {
            slow.cancel()
            isSlow = false
        }
        return await run(keepsError: retrying) { [address] () async throws(SessionError) in try await store.connect(address) }
    }

    /// Opens the demo. True when the store shows it.
    func startDemo(using store: SessionStore) async -> Bool {
        guard !isConnecting else { return false }
        return await run(keepsError: false) { () async throws(SessionError) in try await store.startDemo() }
    }

    private func run(keepsError: Bool, _ work: @escaping @MainActor () async throws(SessionError) -> Void) async -> Bool {
        isConnecting = true
        if !keepsError { error = nil }
        defer { isConnecting = false }
        let task = Task { () async -> Result<Void, SessionError> in
            do throws(SessionError) {
                return .success(try await work())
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

    /// The user left the screen. An answer that still comes moves nothing, and no demo opens.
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
