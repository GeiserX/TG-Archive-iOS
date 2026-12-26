import AVFoundation
import Observation

/// Plays one voice note or audio file inside its cell: play and pause, the elapsed time and the progress.
/// Only one plays at a time; starting one pauses the other, and the media viewer pauses it too.
///
/// Before playing it asks AVFoundation whether it can play the file, so a file the device cannot decode says
/// so instead of a silent button, and a 401 ends the session like any other media route.
@MainActor @Observable
final class AudioPlayback {
    enum State: Equatable {
        case idle
        case loading
        case playing
        case paused
        /// AVFoundation on this device cannot play the file.
        case unsupported
        /// The file did not load: offline, a server error, or a session that ended.
        case failed
    }

    private(set) var state: State = .idle
    /// Seconds played.
    private(set) var elapsed: Double = 0
    /// 0 to 1.
    private(set) var progress: Double = 0
    /// Its length in seconds, from the file once it is read, else from the archive. Nil while neither says.
    private(set) var duration: Double?

    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var failObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var pauseObserver: NSKeyValueObservation?
    /// Runs when the server answers 401, before the file plays or in the middle.
    @ObservationIgnored private var unauthorized: @MainActor () async -> Void = {}
    @ObservationIgnored private var loading: Task<Void, Never>?

    @ObservationIgnored private let makePlayer: (AVPlayerItem) -> AVPlayer

    private static weak var current: AudioPlayback?

    init(makePlayer: @escaping (AVPlayerItem) -> AVPlayer = { PlayerFactory.player(for: $0) }) {
        self.makePlayer = makePlayer
    }

    /// Pauses whatever plays, for the media viewer.
    static func pauseCurrent() {
        current?.pause()
    }

    /// The elapsed time once playback started, else the length: the archive's, or the file's own when the archive
    /// has none.
    func time(archived: Double?) -> String? {
        switch state {
        case .playing, .paused: MediaFrame.duration(elapsed)
        default: length(archived: archived)
        }
    }

    func length(archived: Double?) -> String? {
        MediaFrame.duration(archived) ?? MediaFrame.duration(duration)
    }

    var isActive: Bool { state == .loading || state == .playing }

    /// Play from the start or where it paused, or pause. `unauthorized` runs when the server answers 401.
    func toggle(_ endpoint: Endpoint, client: APIClient, knownDuration: Double?,
                unauthorized: @escaping @MainActor () async -> Void = {}) {
        // AVFoundation knows nothing of a pause that the server asked for, so nothing starts meanwhile. A player that is
        // there stays, and goes on from its place later.
        if !isActive, client.hold(on: endpoint) != nil {
            state = .failed
            return
        }
        switch state {
        case .playing, .loading:
            pause()
        case .paused:
            resume()
        case .idle where player != nil, .failed where player != nil:
            // Played to its end and back at the start, or kept during a pause of the server.
            resume()
        case .idle, .unsupported, .failed:
            start(endpoint, client: client, knownDuration: knownDuration, unauthorized: unauthorized)
        }
    }

    func pause() {
        loading?.cancel()
        loading = nil
        player?.pause()
        if state == .playing || state == .loading { state = player == nil ? .idle : .paused }
    }

    /// Stops and lets go of the player, for a cell that scrolled away or a session that ended.
    func stop() {
        loading?.cancel()
        loading = nil
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        failObserver = nil
        statusObserver = nil
        pauseObserver = nil
        player?.pause()
        player = nil
        if state != .unsupported && state != .failed { state = .idle }
        elapsed = 0
        progress = 0
        if Self.current === self { Self.current = nil }
    }

    private func start(_ endpoint: Endpoint, client: APIClient, knownDuration: Double?,
                       unauthorized: @escaping @MainActor () async -> Void) {
        stop()
        self.unauthorized = unauthorized
        Self.takeOver(self)
        state = .loading
        let asset = PlayerFactory.asset(for: endpoint, client: client)
        loading = Task { [weak self] in
            let readiness = await PlayerFactory.readiness(of: asset)
            guard let self, !Task.isCancelled else { return }
            switch readiness {
            case .unsupported:
                self.state = .unsupported
            case .failed:
                self.state = .failed
            case .unauthorized:
                self.state = .failed
                await unauthorized()
            case .playable where client.hold(on: endpoint) != nil:
                // It came while the file was loading.
                self.state = .failed
            case let .playable(seconds):
                self.duration = seconds ?? knownDuration
                self.play(asset)
            }
        }
    }

    private func play(_ asset: AVURLAsset) {
        let item = AVPlayerItem(asset: asset)
        let player = makePlayer(item)
        player.actionAtItemEnd = .pause
        self.player = player
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10),
                                                      queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: item, queue: .main) { [weak self] note in
            let ended = (note.object as AnyObject?).map { ObjectIdentifier($0) }
            MainActor.assumeIsolated { if let self, self.plays(ended) { self.finish() } }
        }
        // A file can stop loading in the middle, or once it is played again. An item that failed never plays again, so
        // the next tap starts with a new one.
        failObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                              object: item, queue: .main) { [weak self] note in
            let failed = (note.object as AnyObject?).map { ObjectIdentifier($0) }
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error
            MainActor.assumeIsolated { self?.fail(error, of: failed) }
        }
        statusObserver = item.observe(\.status, options: .initial) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let failed = ObjectIdentifier(item), error = item.error
            Task { @MainActor in self?.fail(error, of: failed) }
        }
        // iOS pauses the player for a phone call, or when the headphones go. While it only waits for data it is not paused.
        pauseObserver = player.observe(\.timeControlStatus) { [weak self] player, _ in
            let paused = ObjectIdentifier(player)
            Task { @MainActor in
                guard let self, let player = self.player, ObjectIdentifier(player) == paused,
                      player.timeControlStatus == .paused, player.rate == 0, self.state == .playing else { return }
                self.state = .paused
            }
        }
        state = .playing
        player.play()
    }

    private func resume() {
        guard let player else { return }
        Self.takeOver(self)
        state = .playing
        player.play()
    }

    private func tick(_ time: CMTime) {
        guard state == .playing else { return }
        let seconds = time.seconds.isFinite ? max(time.seconds, 0) : 0
        elapsed = seconds
        progress = duration.map { $0 > 0 ? min(seconds / $0, 1) : 0 } ?? 0
    }

    /// The item played to its end: back to the start, ready to play again. The player says so itself; the time it
    /// reports last can fall short of the length, and comes before it has stopped.
    private func finish() {
        player?.seek(to: .zero)
        state = .idle
        elapsed = 0
        progress = 0
    }

    /// What is told about an item can arrive once another one plays.
    private func plays(_ item: ObjectIdentifier?) -> Bool {
        player?.currentItem.map { ObjectIdentifier($0) } == item && item != nil
    }

    func fail(_ error: (any Error)?, of item: ObjectIdentifier?) {
        guard plays(item) else { return }
        stop()
        state = .failed
        guard let error, PlayerFactory.readiness(for: error) == .unauthorized else { return }
        Task { [unauthorized] in await unauthorized() }
    }

    private static func takeOver(_ playback: AudioPlayback) {
        if let current, current !== playback { current.pause() }
        current = playback
    }
}
