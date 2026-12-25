import CoreGraphics
import Foundation

/// One row of a thread: a message, or an album whose photos and videos show as one grid. The row takes its
/// first message's id, so the thread scrolls to a row; `MessageWindow.rowID(of:)` finds the row of any message.
struct ThreadRow: Identifiable, Equatable, Sendable {
    /// One message, or an album's, oldest first. Never empty.
    let messages: [Message]
    /// The day changes above this row.
    var startsDay = false
    /// The first and the last row of one sender's run: the name goes on the first, and only the run's outer
    /// corners are fully round.
    var startsRun = true
    var endsRun = true

    var id: Int { messages[0].id }
    var isAlbum: Bool { messages.count > 1 }
    /// The message whose sender, reply and time the row shows.
    var first: Message { messages[0] }
    var last: Message { messages[messages.count - 1] }
    /// The one message of an album with a text, else the first.
    var captioned: Message { messages.first { $0.text?.nonBlank != nil } ?? messages[0] }
    /// The one message of an album with reactions, else the first.
    var reacted: Message { messages.first(where: \.hasReactions) ?? messages[0] }

    func contains(_ id: Int) -> Bool { messages.contains { $0.id == id } }
}

extension MessageWindow {
    /// The window's rows. Album members (one `grouped_id`) that follow each other share a row when a grid can
    /// show all they hold; otherwise each keeps a row of its own, so no caption or mark is ever dropped.
    func rows(noDownload: Bool = false, calendar: Calendar = .current) -> [ThreadRow] {
        var rows: [ThreadRow] = []
        var index = 0
        while index < messages.count {
            var end = index + 1
            if let album = messages[index].rawData?.groupedID {
                while end < messages.count, messages[end].rawData?.groupedID == album,
                      !startsRun(at: end, calendar: calendar) { end += 1 }
            }
            let members = Array(messages[index..<end])
            let groups = Self.fitsGrid(members, noDownload: noDownload) ? [members] : members.map { [$0] }
            for group in groups {
                let last = index + group.count
                rows.append(ThreadRow(messages: group, startsDay: startsDay(at: index, calendar: calendar),
                                      startsRun: startsRun(at: index, calendar: calendar),
                                      endsRun: last >= messages.count || startsRun(at: last, calendar: calendar)))
                index = last
            }
        }
        return rows
    }

    /// The row that shows a message, or nil when the window does not hold it.
    func rowID(of messageID: Int, noDownload: Bool = false) -> Int? {
        rows(noDownload: noDownload).first { $0.contains(messageID) }?.id
    }

    /// What to scroll to for a message in an album: its caption when it has one, which a search can have matched,
    /// else its tile. A tall album can fill the screen, and its middle shows neither. Nil for any other message,
    /// whose row is the target.
    func albumPart(of messageID: Int, noDownload: Bool = false) -> AlbumPartID? {
        guard let row = rows(noDownload: noDownload).first(where: { $0.contains(messageID) }), row.isAlbum,
              let message = row.messages.first(where: { $0.id == messageID }) else { return nil }
        return message.text?.nonBlank == nil ? .tile(messageID) : .caption(messageID)
    }

    /// A grid holds photos and videos the login can fetch, one caption, one set of reactions and one reply. Its
    /// marks speak for all of it, so its members are all deleted, edited or pinned, or none is.
    private static func fitsGrid(_ members: [Message], noDownload: Bool) -> Bool {
        guard members.count > 1, members.count <= AlbumGrid.maxTiles else { return false }
        return members.allSatisfy { $0.albumMedia != nil && $0.isDeleted == members[0].isDeleted }
            && members.allSatisfy { $0.isEdited == members[0].isEdited && $0.isPinned == members[0].isPinned }
            && members.allSatisfy { MediaUnavailable.reason(for: $0.media!, noDownload: noDownload) == nil }
            && members.count { $0.text?.nonBlank != nil } <= 1
            && members.count(where: \.hasReactions) <= 1
            && members.allSatisfy { $0.replyToMsgID == members[0].replyToMsgID }
            && members.allSatisfy { $0.rawData?.forwardFromName == members[0].rawData?.forwardFromName }
    }
}

/// A part of an album as a scroll target, apart from the rows' own ids, which are message ids too.
enum AlbumPartID: Hashable {
    case tile(Int)
    case caption(Int)
}

extension Message {
    /// The photo or video a grid tile shows.
    var albumMedia: MessageMedia? {
        switch MessageContent(self) {
        case let .photo(media), let .video(media): media
        default: nil
        }
    }

    var hasReactions: Bool { !ReactionSummary(reactions: reactions, removed: removedReactions).isEmpty }
}

/// Where an album's tiles go: rows of one to three, each row as wide as the grid and as high as its pictures
/// need, so no picture is cropped more than its clamped shape asks. Of every way to cut the album into rows it
/// takes the one whose height is closest to the target. It picks at the narrowest width, whatever the real one, so
/// an album has the same rows on every screen, and the tiles measured at the widest cover the ones shown.
struct AlbumGrid: Equatable, Sendable {
    /// Telegram's own limit for an album.
    static let maxTiles = 10
    static let spacing: CGFloat = 2
    /// The smallest tile a finger hits, both ways.
    static let smallestTile: CGFloat = 44
    /// The narrowest grid: a 320 pt screen without the thread's margins, the avatar and the room at the other side.
    static let narrowestGrid: CGFloat = 220

    let size: CGSize
    let tiles: [CGRect]

    init(ratios: [CGFloat], width: CGFloat) {
        let ratios = ratios.map { min(max($0, 0.6), 2) }
        let target = Self.narrowestGrid * 1.1
        var best: (score: CGFloat, cuts: [Int])?
        for cuts in Self.cuts(ratios.count) {
            let rows = Self.heights(ratios, cuts: cuts, width: Self.narrowestGrid)
            guard Self.fitsFingers(ratios, cuts: cuts, heights: rows) else { continue }
            let score = abs(rows.reduce(0, +) + Self.spacing * CGFloat(cuts.count - 1) - target)
            if best == nil || score < best!.score - 0.5 { best = (score, cuts) }
        }
        guard let cuts = best?.cuts else {
            size = .zero
            tiles = []
            return
        }
        var tiles: [CGRect] = []
        var y: CGFloat = 0
        for (height, count) in zip(Self.heights(ratios, cuts: cuts, width: width), cuts) {
            var x: CGFloat = 0
            for _ in 0..<count {
                let tile = CGRect(x: x, y: y, width: ratios[tiles.count] * height, height: height)
                tiles.append(tile)
                x = tile.maxX + Self.spacing
            }
            y += height + Self.spacing
        }
        self.tiles = tiles
        size = CGSize(width: width, height: max(0, y - Self.spacing))
    }

    /// The height of each row when it fills `width`.
    private static func heights(_ ratios: [CGFloat], cuts: [Int], width: CGFloat) -> [CGFloat] {
        var start = 0
        return cuts.map { count in
            defer { start += count }
            return (width - spacing * CGFloat(count - 1)) / ratios[start..<start + count].reduce(0, +)
        }
    }

    /// Rows of one and two always pass, so some cut does.
    private static func fitsFingers(_ ratios: [CGFloat], cuts: [Int], heights: [CGFloat]) -> Bool {
        var start = 0
        return zip(cuts, heights).allSatisfy { count, height in
            defer { start += count }
            return height >= smallestTile && ratios[start..<start + count].allSatisfy { $0 * height >= smallestTile }
        }
    }

    /// Every way to write `count` as rows of one to three.
    private static func cuts(_ count: Int) -> [[Int]] {
        guard count > 0 else { return [] }
        return (1...min(3, count)).flatMap { row in
            count == row ? [[row]] : cuts(count - row).map { [row] + $0 }
        }
    }
}
