import Observation
import UIKit

/// The avatars shown so far, by route, for a view that shows one again while the server is slow or fails, and what the
/// server last said about each. Loads of one avatar overlap, so an answer counts by when its request began: a slow old
/// one never undoes a newer one.
@MainActor @Observable
final class ShownAvatars {
    /// How often the server refused an avatar, and how often it has to be asked for again since.
    struct Turns: Equatable {
        /// A copy from before the last refusal is not shown again.
        var refusals = 0
        /// Access came back, or the cache was cleared: every view that shows the avatar loads it again.
        var returns = 0
    }

    private final class Picture {
        let image: UIImage
        let etag: String?
        init(_ image: UIImage, etag: String?) { (self.image, self.etag) = (image, etag) }
    }

    private var turns: [String: Turns] = [:]
    @ObservationIgnored private var answers: [String: (start: Int, refusal: MediaFailure?)] = [:]
    @ObservationIgnored private let pictures = NSCache<NSString, Picture>()
    /// Loads that began before the last clearing say nothing any more.
    @ObservationIgnored private var cleared = 0

    nonisolated init() {}

    func turns(of endpoint: Endpoint) -> Turns { endpoint.isAvatar ? turns[Self.key(endpoint)] ?? Turns() : Turns() }

    func image(at endpoint: Endpoint) -> UIImage? {
        guard endpoint.isAvatar else { return nil }
        return pictures.object(forKey: Self.key(endpoint) as NSString)?.image
    }

    /// Notes an avatar that loaded. Returns the refusal when a newer request got one: then the picture must not show.
    /// Of two sizes of one picture the larger stays: the header's is smaller than the list's. Another picture replaces
    /// it at any size.
    func loaded(_ image: UIImage, etag: String?, at endpoint: Endpoint, start: Int) -> MediaFailure? {
        guard endpoint.isAvatar, start > cleared else { return nil }
        let key = Self.key(endpoint)
        let last = answers[key]
        if let last, last.start > start, let refusal = last.refusal { return refusal }
        let isNewer = last.map { $0.start < start } ?? true
        let old = pictures.object(forKey: key as NSString)
        let replaces = if let old, let etag, old.etag == etag { old.image.longSide < image.longSide } else { isNewer }
        if replaces { pictures.setObject(Picture(image, etag: etag), forKey: key as NSString) }
        guard isNewer else { return nil }
        answers[key] = (start, nil)
        if last?.refusal != nil { turns[key, default: Turns()].returns += 1 }
        return nil
    }

    func refused(_ failure: MediaFailure, at endpoint: Endpoint, start: Int) {
        guard endpoint.isAvatar, start > cleared else { return }
        let key = Self.key(endpoint)
        let last = answers[key]
        if let last, last.start > start { return }
        answers[key] = (start, failure)
        pictures.removeObject(forKey: key as NSString)
        if last?.refusal == nil { turns[key, default: Turns()].refusals += 1 }
    }

    /// Forgets the pictures and the refusals. `start` is the last load that began before.
    func clear(through start: Int) {
        cleared = start
        pictures.removeAllObjects()
        for (key, answer) in answers where answer.refusal != nil { turns[key, default: Turns()].returns += 1 }
        answers = [:]
    }

    private static func key(_ endpoint: Endpoint) -> String { endpoint.pathSegments.joined(separator: "/") }
}
