import CoreGraphics
import Foundation

/// What the home screen shows. Missing files are left out, and Recent skips what Continue Watching already shows.
public enum HomeContent: Equatable, Sendable {
    case empty
    case history(continueWatching: [HomeItem], recent: [HomeItem])

    public init(continueWatching: [HomeItem], recent: [HomeItem],
                fileExists: (URL) -> Bool = { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }) {
        let resumable = continueWatching.filter { fileExists($0.url) }
        let shown = Set(resumable.map(\.id))
        let others = recent.filter { !shown.contains($0.id) && fileExists($0.url) }
        self = resumable.isEmpty && others.isEmpty ? .empty : .history(continueWatching: resumable, recent: others)
    }
}

/// A vertical stack of blocks, centred on the window when it fits and always kept below the title bar.
/// Frames use a top-left origin, as SwiftUI does.
private struct HomeColumn {
    private var blocks: [(height: CGFloat, gapBelow: CGFloat)] = []

    var height: CGFloat {
        blocks.reduce(0) { $0 + $1.height + $1.gapBelow } - (blocks.last?.gapBelow ?? 0)
    }

    /// Returns the block's index in `tops(in:)`.
    @discardableResult
    mutating func add(_ height: CGFloat, gapBelow: CGFloat = 0) -> Int {
        blocks.append((height, gapBelow))
        return blocks.count - 1
    }

    func tops(in size: CGSize) -> [CGFloat] {
        let centred = (size.height - height) / 2
        var y = max(OverlayLayout.titleBarHeight, min(centred, size.height - OverlayLayout.margin - height))
        return blocks.map { block in
            defer { y += block.height + block.gapBelow }
            return y
        }
    }

    /// Height left for content between the title bar and the bottom margin.
    static func room(in size: CGSize) -> CGFloat {
        max(0, size.height - OverlayLayout.titleBarHeight - OverlayLayout.margin)
    }

    static func width(in size: CGSize) -> CGFloat {
        max(0, size.width - 2 * OverlayLayout.margin)
    }
}

/// The first-launch screen: icon, name, drop zone and a line about formats. Small windows drop the
/// icon, then the name, then the line, so the drop zone always keeps a usable size.
public struct HomeEmptyLayout: Equatable, Sendable {
    static let iconSize: CGFloat = 96
    static let minimumIconSize: CGFloat = 56
    static let titleHeight: CGFloat = 28
    static let hintHeight: CGFloat = 18
    static let maximumDropZone = CGSize(width: 560, height: 220)
    static let minimumDropZoneHeight: CGFloat = 116

    public let icon: CGRect?
    public let title: CGRect?
    public let dropZone: CGRect
    public let hint: CGRect?

    public init(size: CGSize) {
        let room = HomeColumn.room(in: size)
        let width = HomeColumn.width(in: size)
        let zoneWidth = min(Self.maximumDropZone.width, width)
        var zoneHeight = min(Self.maximumDropZone.height, max(Self.minimumDropZoneHeight, zoneWidth * 0.4))
        var iconSize: CGFloat? = Self.iconSize
        var showsTitle = true
        var showsHint = true

        func column() -> (HomeColumn, icon: Int?, title: Int?, zone: Int, hint: Int?) {
            var column = HomeColumn()
            let icon = iconSize.map { column.add($0, gapBelow: 10) }
            let title = showsTitle ? column.add(Self.titleHeight, gapBelow: 20) : nil
            let zone = column.add(zoneHeight, gapBelow: 14)
            let hint = showsHint ? column.add(Self.hintHeight) : nil
            return (column, icon, title, zone, hint)
        }
        func overflow() -> CGFloat { column().0.height - room }

        if overflow() > 0, let size = iconSize { iconSize = max(Self.minimumIconSize, size - overflow()) }
        if overflow() > 0 { zoneHeight = max(Self.minimumDropZoneHeight, zoneHeight - overflow()) }
        if overflow() > 0 { iconSize = nil }
        if overflow() > 0 { showsTitle = false }
        if overflow() > 0 { showsHint = false }
        zoneHeight = min(zoneHeight, room)

        let placed = column()
        let tops = placed.0.tops(in: size)
        let midX = size.width / 2
        let line = { (index: Int?, height: CGFloat) in
            index.map { CGRect(x: midX - width / 2, y: tops[$0], width: width, height: height) }
        }
        if let index = placed.icon, let side = iconSize {
            icon = CGRect(x: midX - side / 2, y: tops[index], width: side, height: side)
        } else {
            icon = nil
        }
        title = line(placed.title, Self.titleHeight)
        dropZone = CGRect(x: midX - zoneWidth / 2, y: tops[placed.zone], width: zoneWidth, height: zoneHeight)
        hint = line(placed.hint, Self.hintHeight)
    }
}

/// Continue Watching cards in one horizontally scrolling row, a compact Recent list and a drop hint.
/// Short windows shrink the cards, then drop the hint, and Recent shows only the rows that fit.
public struct HomeHistoryLayout: Equatable, Sendable {
    static let maximumWidth: CGFloat = 1040
    static let headerHeight: CGFloat = 20
    static let headerGap: CGFloat = 10
    public static let cardGap: CGFloat = 16
    static let minimumCardWidth: CGFloat = 200
    static let maximumCardWidth: CGFloat = 300
    /// Short windows shrink cards to this width before giving up the drop hint.
    static let smallestCardWidth: CGFloat = 160
    /// Title and time left under the thumbnail.
    static let cardTextHeight: CGFloat = 40
    /// Share of the next card left in view when the row scrolls, so it reads as scrollable.
    static let peek: CGFloat = 0.3
    static let sectionGap: CGFloat = 28
    static let rowHeight: CGFloat = 30
    static let hintHeight: CGFloat = 18
    static let hintGap: CGFloat = 20

    public let continueHeader: CGRect?
    /// The visible part of the card row; further cards scroll into it.
    public let cardRow: CGRect?
    public let cardSize: CGSize
    public let recentHeader: CGRect?
    public let recentRows: [CGRect]
    public let hint: CGRect?

    public init(size: CGSize, continueCount: Int, recentCount: Int) {
        let room = HomeColumn.room(in: size)
        let width = min(Self.maximumWidth, HomeColumn.width(in: size))
        let hintSpace = Self.hintGap + Self.hintHeight

        var showsHint = true
        var cardWidth: CGFloat = 0
        if continueCount > 0 {
            let cardRoom = room - Self.headerHeight - Self.headerGap
            let fitting = { (height: CGFloat) in
                min(Self.cardWidth(rowWidth: width, count: continueCount), max(0, height - Self.cardTextHeight) * 16 / 9)
            }
            cardWidth = fitting(cardRoom - hintSpace)
            if cardWidth < Self.smallestCardWidth {
                showsHint = false
                cardWidth = fitting(cardRoom)
            }
        }
        cardSize = CGSize(width: cardWidth, height: continueCount > 0 ? Self.cardHeight(width: cardWidth) : 0)

        var rowCount = 0
        if recentCount > 0 {
            let above = continueCount > 0 ? Self.headerHeight + Self.headerGap + cardSize.height + Self.sectionGap : 0
            let rowRoom = room - above - Self.headerHeight - Self.headerGap - (showsHint ? hintSpace : 0)
            rowCount = min(recentCount, max(0, Int(rowRoom / Self.rowHeight)))
        }

        var column = HomeColumn()
        let gapAboveHint = showsHint ? Self.hintGap : 0
        let continueHeader = continueCount > 0 ? column.add(Self.headerHeight, gapBelow: Self.headerGap) : nil
        let cards = continueCount > 0 ? column.add(cardSize.height, gapBelow: rowCount > 0 ? Self.sectionGap : gapAboveHint) : nil
        let recentHeader = rowCount > 0 ? column.add(Self.headerHeight, gapBelow: Self.headerGap) : nil
        let rows = rowCount > 0 ? column.add(CGFloat(rowCount) * Self.rowHeight, gapBelow: gapAboveHint) : nil
        let hint = showsHint ? column.add(Self.hintHeight) : nil

        let tops = column.tops(in: size)
        let x = (size.width - width) / 2
        let line = { (index: Int?, height: CGFloat) in index.map { CGRect(x: x, y: tops[$0], width: width, height: height) } }
        self.continueHeader = line(continueHeader, Self.headerHeight)
        cardRow = line(cards, cardSize.height)
        self.recentHeader = line(recentHeader, Self.headerHeight)
        recentRows = rows.map { index in
            (0..<rowCount).map { CGRect(x: x, y: tops[index] + CGFloat($0) * Self.rowHeight, width: width, height: Self.rowHeight) }
        } ?? []
        self.hint = line(hint, Self.hintHeight)
    }

    static func cardHeight(width: CGFloat) -> CGFloat {
        width * 9 / 16 + cardTextHeight
    }

    /// Fills the row with whole cards; when there are more cards than fit, part of the next one stays in view.
    static func cardWidth(rowWidth: CGFloat, count: Int) -> CGFloat {
        let fitting = max(1, Int((rowWidth + cardGap) / (minimumCardWidth + cardGap)))
        let clamped = { (width: CGFloat) in max(0, min(maximumCardWidth, width)) }
        if count <= fitting { return clamped((rowWidth - CGFloat(fitting - 1) * cardGap) / CGFloat(fitting)) }
        let scrolling = { (cards: Int) in (rowWidth - CGFloat(cards) * cardGap) / (CGFloat(cards) + peek) }
        let whole = stride(from: fitting, through: 1, by: -1).first { scrolling($0) >= minimumCardWidth } ?? 1
        return clamped(scrolling(whole))
    }
}
