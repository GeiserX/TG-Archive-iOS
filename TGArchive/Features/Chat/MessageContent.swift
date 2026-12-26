import Foundation

/// What a message shows besides its text, read from its media row and, for the kinds without a file, from
/// `raw_data`. Pure, so the rules are tested without a view.
enum MessageContent: Equatable, Sendable {
    /// Text only, with or without a link preview (`LinkPreview`).
    case none
    case photo(MessageMedia)
    /// A video or an animation (GIF).
    case video(MessageMedia)
    case videoNote(MessageMedia)
    case voice(MessageMedia)
    case audio(MessageMedia)
    case document(MessageMedia)
    case sticker(StickerContent)
    case location(LocationContent)
    /// Nil when the archive kept no details.
    case contact(Contact?)
    /// The newest state the archive kept, or nil when it kept none.
    case poll(Poll?)
    /// A kind this version does not draw: dice, a game, an invoice, a story, a giveaway, or one it does not know.
    case unsupported(MediaType)

    init(_ message: Message) {
        let raw = message.rawData
        if let media = message.media {
            switch media.type {
            case .photo: self = .photo(media)
            case .video, .animation: self = .video(media)
            case .videoNote: self = .videoNote(media)
            case .voice: self = .voice(media)
            case .audio: self = .audio(media)
            case .document: self = .document(media)
            case .sticker: self = .sticker(StickerContent(media: media, emoji: raw?.sticker?.emoji))
            case .geo, .venue, .geoLive:
                self = .location(LocationContent(kind: media.type, raw: raw, media: media, sent: message.date))
            case .contact: self = .contact(raw?.contact)
            case .poll: self = .poll(Poll.newest(raw: raw?.poll, snapshot: message.snapshots?.poll?.payload))
            case .webpage: self = .none
            case .dice, .game, .invoice, .story, .giveaway, .giveawayResults, .unsupported:
                self = .unsupported(media.type)
            }
            return
        }
        // The listener writes no media row for the kinds without a file; their content sits in raw_data.
        if raw?.poll != nil || message.snapshots?.poll?.payload != nil {
            self = .poll(Poll.newest(raw: raw?.poll, snapshot: message.snapshots?.poll?.payload))
        } else if raw?.venue != nil {
            self = .location(LocationContent(kind: .venue, raw: raw, media: nil))
        } else if raw?.geoLive != nil {
            self = .location(LocationContent(kind: .geoLive, raw: raw, media: nil, sent: message.date))
        } else if raw?.geo != nil {
            self = .location(LocationContent(kind: .geo, raw: raw, media: nil))
        } else if let contact = raw?.contact {
            self = .contact(contact)
        } else {
            self = .none
        }
    }
}

/// The words of a link's preview, for a message without other media. Pure, like `MessageContent`.
struct LinkPreview: Equatable, Sendable {
    let site: String?
    let title: String?
    let description: String?
    /// Nil when the address is not one a link in the text could open.
    let url: URL?

    /// Nil when there is nothing to read: a site name alone says less than the link in the text.
    init?(_ message: Message) {
        // Unlike a poll's, a preview's snapshot is always whole, so it replaces the first capture.
        guard MessageContent(message) == .none,
              let page = message.snapshots?.preview?.payload ?? message.rawData?.webpage
        else { return nil }
        site = page.siteName?.nonBlank
        title = page.title?.nonBlank
        description = page.description?.nonBlank
        url = page.url.flatMap(EntityText.link)
        if title == nil, description == nil { return nil }
    }
}

/// Why a file is not fetched. Each case has its own tile, and no request is sent for any of them.
enum MediaUnavailable: Equatable, Sendable {
    /// The login's downloads are off.
    case downloadsOff
    /// Skipped by the archive's size limit.
    case tooLarge
    /// Skipped by the archive's media filter.
    case filtered
    /// The archive has not downloaded it.
    case notDownloaded

    /// Nil when the file can be asked for. Downloads off wins: such a login gets `url` null for everything.
    static func reason(for media: MessageMedia, noDownload: Bool) -> MediaUnavailable? {
        if noDownload || media.noDownload == true { return .downloadsOff }
        if media.url != nil { return nil }
        switch media.skipReason {
        case "oversize": return .tooLarge
        case "filtered": return .filtered
        default: return .notDownloaded
        }
    }

    var titleKey: String.LocalizationValue {
        switch self {
        case .downloadsOff: "media.downloadsOff"
        case .tooLarge: "chat.media.tooLarge"
        case .filtered: "chat.media.filtered"
        case .notDownloaded: "chat.media.notDownloaded"
        }
    }

    var symbol: String {
        switch self {
        case .downloadsOff: "arrow.down.circle.dotted"
        case .tooLarge: "externaldrive.badge.xmark"
        case .filtered: "line.3.horizontal.decrease.circle"
        case .notDownloaded: "icloud.slash"
        }
    }
}

/// A sticker: a static WebP drawn as an image, or an animated one (`.tgs`, `.webm`) shown as its emoji.
struct StickerContent: Equatable, Sendable {
    let media: MessageMedia
    let emoji: String?

    init(media: MessageMedia, emoji: String?) {
        self.media = media
        self.emoji = emoji?.nonBlank
    }

    /// True for a sticker v1 can draw: a WebP or another still image.
    var isStatic: Bool {
        let mime = media.mimeType?.lowercased() ?? ""
        let name = media.fileName?.lowercased() ?? ""
        if mime == "application/x-tgsticker" || mime == "video/webm" || name.hasSuffix(".tgs") || name.hasSuffix(".webm") {
            return false
        }
        return mime.hasPrefix("image/") || name.hasSuffix(".webp") || name.hasSuffix(".png")
    }
}

/// A location, a venue or a live location: the point when Telegram sent one, the venue's name and address,
/// and the map picture the archive kept, when it has one.
struct LocationContent: Equatable, Sendable {
    let kind: MediaType
    let latitude: Double?
    let longitude: Double?
    let title: String?
    let address: String?
    /// The media row whose `url` is the map picture: a `map_<16 hex>.jpg` or `.png` the server serves.
    let mapPicture: MessageMedia?
    /// False for a row an older release archived with no payload, which has nothing to show.
    let hasDetails: Bool
    /// When a live location was at the point. It stands still in an archive, so it must not read as the present place.
    let positionDate: Date?
    let sent: Date?

    init(kind: MediaType, raw: RawData?, media: MessageMedia?, sent: Date? = nil) {
        self.kind = kind
        let venue = raw?.venue
        switch kind {
        case .venue:
            latitude = venue?.lat ?? raw?.geo?.lat
            longitude = venue?.long ?? raw?.geo?.long
            hasDetails = venue != nil || raw?.geo != nil
        case .geoLive:
            latitude = raw?.geoLive?.lat ?? raw?.geo?.lat
            longitude = raw?.geoLive?.long ?? raw?.geo?.long
            hasDetails = raw?.geoLive != nil || raw?.geo != nil
        default:
            latitude = raw?.geo?.lat
            longitude = raw?.geo?.long
            hasDetails = raw?.geo != nil
        }
        positionDate = kind == .geoLive ? raw?.geoLive?.at : nil
        self.sent = kind == .geoLive ? sent : nil
        title = kind == .venue ? venue?.title?.nonBlank : nil
        address = kind == .venue ? venue?.address?.nonBlank : nil
        mapPicture = media?.url != nil && Self.isMapPicture(media?.fileName) ? media : nil
    }

    /// "Last position: 6 Oct 2026 at 18:14", or when the message was sent if the archive has no time for the position. Nil
    /// for a place that never moved.
    var liveText: String? {
        guard kind == .geoLive else { return nil }
        func text(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
        if let positionDate { return String(localized: "chat.location.last \(text(positionDate))") }
        return sent.map { String(localized: "chat.location.sent \(text($0))") } ?? String(localized: "preview.kind.liveLocation")
    }

    /// True for the file name the server gives a location's map picture.
    static func isMapPicture(_ fileName: String?) -> Bool {
        guard let fileName else { return false }
        return fileName.lowercased().wholeMatch(of: /map_[0-9a-f]{16}\.(jpg|png)/) != nil
    }

    var hasPoint: Bool {
        guard let latitude, let longitude else { return false }
        return (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    /// The point as the server's viewer writes it, "40.416775, -3.703790", or nil without a point.
    var coordinates: String? {
        guard hasPoint, let latitude, let longitude else { return nil }
        return String(format: "%.6f, %.6f", latitude, longitude)
    }

    /// What the card says when it has no point to draw, in place of a map picture it lacks or could not load:
    /// "Details not archived" for a row kept without its payload, "Location unavailable" for one Telegram sent
    /// without a usable point.
    var unavailableText: String? {
        guard !hasPoint else { return nil }
        return String(localized: hasDetails ? "chat.location.unavailable" : "chat.media.detailsNotArchived")
    }

    /// Apple Maps at the point, labelled with the venue's name when there is one.
    var mapsURL: URL? {
        guard hasPoint, let latitude, let longitude else { return nil }
        var components = URLComponents(string: "https://maps.apple.com/")
        var items = [URLQueryItem(name: "ll", value: "\(latitude),\(longitude)")]
        if let title { items.append(URLQueryItem(name: "q", value: title)) }
        components?.queryItems = items
        return components?.url
    }
}

extension Poll {
    /// The poll as the archive last saw it: the snapshot's fields over the first capture's, field by field,
    /// because a snapshot from a results-only update holds nothing but `results`.
    static func newest(raw: Poll?, snapshot: Poll?) -> Poll? {
        guard let snapshot else { return raw }
        guard let raw else { return snapshot }
        return Poll(question: snapshot.question ?? raw.question,
                    answers: snapshot.answers ?? raw.answers,
                    closed: snapshot.closed ?? raw.closed,
                    multipleChoice: snapshot.multipleChoice ?? raw.multipleChoice,
                    quiz: snapshot.quiz ?? raw.quiz,
                    results: snapshot.results ?? raw.results)
    }

    /// True when the archive kept neither the question nor an answer, as for a poll an older release stored
    /// without its payload.
    var isEmpty: Bool {
        question?.nonBlank == nil && (answers ?? []).allSatisfy { $0.text?.nonBlank == nil }
    }

    /// One row per answer with its share of the voters, in the poll's order.
    var rows: [PollRow] {
        let results = self.results?.results ?? []
        // As `Double`, which holds any sum of them, so that each answer keeps its share.
        let counted = results.compactMap(\.voters).reduce(0.0) { $0 + Double(max($1, 0)) }
        let total = max(Double(self.results?.totalVoters ?? 0), counted)
        return (answers ?? []).enumerated().map { index, answer in
            let result = results.first { $0.option != nil && $0.option == answer.option }
            let voters = result?.voters.flatMap { $0 < 0 ? nil : $0 }
            return PollRow(id: index, text: answer.text ?? "", voters: voters,
                           fraction: total > 0 ? Double(voters ?? 0) / total : 0,
                           isCorrect: result?.correct == true)
        }
    }
}

private extension [Int] {
    /// The sum of counts from a server. A negative one says nothing, and a sum that does not fit stops at the largest number.
    var boundedSum: Int {
        reduce(0) { sum, count in
            let (total, isTooLarge) = sum.addingReportingOverflow(Swift.max(count, 0))
            return isTooLarge ? .max : total
        }
    }
}

struct PollRow: Equatable, Identifiable, Sendable {
    let id: Int
    let text: String
    /// Nil when the archive kept no results for this answer.
    let voters: Int?
    /// From 0 to 1.
    let fraction: Double
    let isCorrect: Bool
}

/// The chips under a bubble: one per live emoji, and the reactions taken back folded into one count.
struct ReactionSummary: Equatable, Sendable {
    struct Chip: Equatable, Identifiable, Sendable {
        /// The emoji, or nil for a custom emoji, which shows a sparkle.
        let emoji: String?
        let count: Int
        let id: String
    }

    let chips: [Chip]
    /// How many reactions were taken back, over every emoji.
    let takenBack: Int

    init(reactions: [Reaction]?, removed: [RemovedReaction]?) {
        chips = (reactions ?? []).filter { $0.count > 0 }.map { reaction in
            Chip(emoji: reaction.emoji.hasPrefix("custom_") ? nil : reaction.emoji, count: reaction.count,
                 id: reaction.emoji)
        }
        takenBack = (removed ?? []).map(\.count).boundedSum
    }

    var isEmpty: Bool { chips.isEmpty && takenBack == 0 }
}

/// The quoted line above a reply: who wrote the message it answers and its text, or a label for its kind.
struct ReplyQuote: Equatable, Sendable {
    let sender: String?
    let text: String

    /// Nil for a message that answers nothing, and for the forum's topic root, which every message in a
    /// topic points at without quoting it.
    init?(_ message: Message, topicID: Int?) {
        guard let replyID = message.replyToMsgID else { return nil }
        if replyID == topicID || replyID == message.replyToTopID { return nil }
        let sender = message.replyToSenderName?.nonBlank
        let text = message.replyToText?.nonBlank
            ?? message.replyToMediaType.flatMap { MediaKindLabel(kind: $0)?.title }
        guard sender != nil || text != nil else { return nil }
        self.sender = sender
        self.text = text ?? String(localized: "preview.kind.message")
    }
}
