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

    /// The tile to scroll to for a message without words in an album: a tall album can fill the screen, and its
    /// middle says nothing about the tile. Nil for any other message, whose row is the target.
    func tileID(of messageID: Int, noDownload: Bool = false) -> AlbumTileID? {
        guard let row = rows(noDownload: noDownload).first(where: { $0.contains(messageID) }), row.isAlbum,
              row.messages.contains(where: { $0.id == messageID && $0.text?.nonBlank == nil }) else { return nil }
        return AlbumTileID(messageID: messageID)
    }

    /// A grid holds photos and videos the login can fetch, one caption, one set of reactions and one reply, all
    /// deleted or none.
    private static func fitsGrid(_ members: [Message], noDownload: Bool) -> Bool {
        guard members.count > 1, members.count <= AlbumGrid.maxTiles else { return false }
        return members.allSatisfy { $0.albumMedia != nil && $0.isDeleted == members[0].isDeleted }
            && members.allSatisfy { MediaUnavailable.reason(for: $0.media!, noDownload: noDownload) == nil }
            && members.count { $0.text?.nonBlank != nil } <= 1
            && members.count(where: \.hasReactions) <= 1
            && members.allSatisfy { $0.replyToMsgID == members[0].replyToMsgID }
            && members.allSatisfy { $0.rawData?.forwardFromName == members[0].rawData?.forwardFromName }
    }
}

/// A tile of an album as a scroll target, apart from the rows' own ids, which are message ids too.
struct AlbumTileID: Hashable {
    let messageID: Int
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
/// takes the one whose height is closest to the target.
struct AlbumGrid: Equatable, Sendable {
    /// Telegram's own limit for an album.
    static let maxTiles = 10
    static let spacing: CGFloat = 2
    /// The narrowest tile a finger hits, on the narrowest grid: a 320 pt screen without the thread's margins, the
    /// avatar and the room at the other side. Checked at that width always, so a grid keeps its rows on any screen.
    static let narrowestTile: CGFloat = 44
    static let narrowestGrid: CGFloat = 220

    let size: CGSize
    let tiles: [CGRect]

    init(ratios: [CGFloat], width: CGFloat) {
        let ratios = ratios.map { min(max($0, 0.6), 2) }
        let target = width * 1.1
        var best: (score: CGFloat, heights: [CGFloat], cuts: [Int])?
        for cuts in Self.cuts(ratios.count) where Self.keepsTilesWide(ratios, cuts: cuts) {
            var start = 0
            var heights: [CGFloat] = []
            for count in cuts {
                let row = ratios[start..<start + count]
                heights.append((width - Self.spacing * CGFloat(count - 1)) / row.reduce(0, +))
                start += count
            }
            let height = heights.reduce(0, +) + Self.spacing * CGFloat(cuts.count - 1)
            let score = abs(height - target)
            if best == nil || score < best!.score - 0.5 { best = (score, heights, cuts) }
        }
        guard let best else {
            size = .zero
            tiles = []
            return
        }
        var tiles: [CGRect] = []
        var y: CGFloat = 0
        for (height, count) in zip(best.heights, best.cuts) {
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

    /// Rows of one and two always pass, so some cut does.
    private static func keepsTilesWide(_ ratios: [CGFloat], cuts: [Int]) -> Bool {
        var start = 0
        return cuts.allSatisfy { count in
            let row = ratios[start..<start + count]
            start += count
            let height = (narrowestGrid - spacing * CGFloat(count - 1)) / row.reduce(0, +)
            return row.allSatisfy { $0 * height >= narrowestTile }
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
