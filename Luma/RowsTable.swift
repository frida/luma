import SwiftUI

@MainActor
final class RowsFocus {
    var focusRows: () -> Void = {}

    func focus() {
        focusRows()
    }
}

struct RowChanges {
    enum Kind {
        case none
        case incremental(removals: IndexSet, insertions: IndexSet, reloads: IndexSet)
        case wholesale
    }

    let kind: Kind
}

#if os(macOS)

extension NSTableView {
    func apply(removals: IndexSet, insertions: IndexSet, reloads: IndexSet) {
        if !removals.isEmpty || !insertions.isEmpty {
            beginUpdates()
            removeRows(at: removals, withAnimation: [])
            insertRows(at: insertions, withAnimation: [])
            endUpdates()
        }
        if !reloads.isEmpty {
            noteHeightOfRows(withIndexesChanged: reloads)
            reloadData(forRowIndexes: reloads, columnIndexes: IndexSet(tableColumns.indices))
        }
    }

    func reused<Cell: NSView>(_ type: Cell.Type, as identifier: NSUserInterfaceItemIdentifier, make: () -> Cell) -> Cell {
        if let cell = makeView(withIdentifier: identifier, owner: nil) as? Cell {
            return cell
        }
        let cell = make()
        cell.identifier = identifier
        return cell
    }
}

final class RowsTableView: NSTableView {
    var onHoverRow: (Int?) -> Void = { _ in }
    var onActivateSelection: () -> Void = {}
    var onCopy: () -> Void = {}
    var onCancel: (() -> Void)?
    private(set) var hoveredRow: Int?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        noteHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setHoveredRow(nil)
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        guard let window else { return }
        noteHover(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func noteHover(at point: NSPoint) {
        let row = visibleRect.contains(point) ? row(at: point) : -1
        setHoveredRow(row >= 0 ? row : nil)
    }

    private func setHoveredRow(_ row: Int?) {
        guard row != hoveredRow else { return }
        hoveredRow = row
        onHoverRow(row)
    }

    override func keyDown(with event: NSEvent) {
        switch (event.keyCode, onCancel) {
        case (Self.returnKey, _), (Self.enterKey, _):
            onActivateSelection()
        case (Self.escapeKey, let onCancel?):
            onCancel()
        default:
            super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) {
        onCopy()
    }

    private static let returnKey: UInt16 = 36
    private static let enterKey: UInt16 = 76
    private static let escapeKey: UInt16 = 53
}

final class RowTextCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("text")

    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        label.font = Self.font
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError()
    }

    func show(_ text: String, alignment: NSTextAlignment, color: NSColor = .labelColor) {
        label.stringValue = text
        label.alignment = alignment
        label.textColor = color
    }

    func show(_ text: String, secondary: String) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let shown = NSMutableAttributedString(
            string: text, attributes: [.font: Self.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
        shown.append(
            NSAttributedString(
                string: " \(secondary)",
                attributes: [.font: Self.font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph]))
        label.attributedStringValue = shown
    }

    static func width(ofCharacters count: Int) -> CGFloat {
        (CGFloat(count) * advance).rounded(.up) + 4
    }

    static func headerWidth(of title: String) -> CGFloat {
        NSTableHeaderCell(textCell: title).cellSize.width.rounded(.up)
    }

    private static let font = NSFont.monospacedSystemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)

    private static let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
}

#else

extension UITableView {
    func apply(removals: IndexSet, insertions: IndexSet, reloads: IndexSet) {
        performBatchUpdates {
            deleteRows(at: Self.paths(removals), with: .none)
            insertRows(at: Self.paths(insertions), with: .none)
        }
        reconfigureRows(at: Self.paths(reloads))
    }

    private static func paths(_ rows: IndexSet) -> [IndexPath] {
        rows.map { IndexPath(row: $0, section: 0) }
    }
}

final class RowColumnsCell: UITableViewCell {
    static let identifier = "row"

    let columns = RowColumnsView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        columns.frame = contentView.bounds
        columns.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(columns)
    }

    required init?(coder: NSCoder) {
        fatalError()
    }
}

final class RowColumnsView: UIView {
    struct Cell {
        let text: String
        let alignment: NSTextAlignment
        let color: UIColor
    }

    private var labels: [UILabel] = []
    private var shares: [CGFloat] = []

    func show(_ cells: [Cell], shares: [CGFloat]) {
        self.shares = shares
        while labels.count < cells.count {
            let label = UILabel()
            label.font = Self.font
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
            labels.append(label)
        }
        for (label, cell) in zip(labels, cells) {
            label.text = cell.text
            label.textAlignment = cell.alignment
            label.textColor = cell.color
        }
        for label in labels.dropFirst(cells.count) {
            label.text = nil
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = bounds.insetBy(dx: Self.inset, dy: 0)
        let gaps = Self.spacing * CGFloat(max(shares.count - 1, 0))
        let total = shares.reduce(0, +)
        var x = area.minX
        for (label, share) in zip(labels, shares) {
            let width = total > 0 ? (area.width - gaps) * share / total : 0
            label.frame = CGRect(x: x, y: area.minY, width: width, height: area.height)
            x += width + Self.spacing
        }
    }

    private static let font = UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
    private static let inset: CGFloat = 16
    private static let spacing: CGFloat = 8
}

#endif
