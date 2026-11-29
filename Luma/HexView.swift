import SwiftUI

struct HexView<MenuItems: View>: View {
    private let bytes: [UInt8]
    private let baseAddress: UInt64
    private let annotations: [HexAnnotation]
    private let dashedAnnotations: [HexAnnotation]
    private let emphasis: HexAnnotation?
    private let onCaretMove: ((Int) -> Void)?
    private let onWrite: ((Int, [UInt8]) -> Void)?
    private let bytesPerRow: Int
    private let menuItems: () -> MenuItems

    @FocusState private var isFocused: Bool
    @State private var selection: Selection?
    @State private var pendingNibble: UInt8?
    @Environment(\.hexUsesCompactLayout) private var isCompactWidth

    init(
        data: Data,
        baseAddress: UInt64 = 0,
        annotations: [HexAnnotation] = [],
        dashedAnnotations: [HexAnnotation] = [],
        emphasis: HexAnnotation? = nil,
        onCaretMove: ((Int) -> Void)? = nil,
        onWrite: ((Int, [UInt8]) -> Void)? = nil,
        bytesPerRow: Int = HexLayout.widestBytesPerRow,
        @ViewBuilder menuItems: @escaping () -> MenuItems
    ) {
        bytes = Array(data)
        self.baseAddress = baseAddress
        self.annotations = annotations
        self.dashedAnnotations = dashedAnnotations
        self.emphasis = emphasis
        self.onCaretMove = onCaretMove
        self.onWrite = onWrite
        self.bytesPerRow = bytesPerRow
        self.menuItems = menuItems
    }

    var body: some View {
        let layout = self.layout
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(0..<layout.rowCount(byteCount: bytes.count), id: \.self) { row in
                self.row(row, layout: layout)
                    .equatable()
            }
        }
        .overlay(alignment: .topLeading) {
            HexAnnotationLayer(annotations: annotations, dashedAnnotations: dashedAnnotations, byteCount: bytes.count, layout: layout)
                .equatable()
        }
        .overlay(alignment: .topLeading) {
            if let emphasis {
                HexEmphasisLayer(emphasis: emphasis, byteCount: bytes.count, layout: layout)
            }
        }
        .contentShape(Rectangle())
        .textSelection(.disabled)
        .gesture(dragGesture(layout: layout))
        .contextMenu {
            if !bytes.isEmpty {
                Button("Copy Hex") { copySelection(.hex) }
                Button("Copy ASCII") { copySelection(.ascii) }
                Button("Copy Base64") { copySelection(.base64) }
            }
            menuItems()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onTapGesture {
            isFocused = true
        }
        .onKeyPress { keyPress in
            handleKeyPress(keyPress)
        }
        .onChange(of: selection?.caret) { _, caret in
            pendingNibble = nil
            if let caret {
                onCaretMove?(caret)
            }
        }
        .onChange(of: bytes.count) { _, count in
            if let selection, selection.caret >= count {
                self.selection = count > 0 ? Selection(anchor: count - 1, caret: count - 1, section: selection.section) : nil
            }
        }
    }

    private var layout: HexLayout {
        HexLayout(byteCount: bytes.count, baseAddress: baseAddress, isCompactWidth: isCompactWidth, bytesPerRow: bytesPerRow)
    }

    private func row(_ row: Int, layout: HexLayout) -> HexRow {
        let start = row * layout.bytesPerRow
        let end = min(start + layout.bytesPerRow, bytes.count)
        return HexRow(
            address: layout.addressDigits.map { formatAddress(baseAddress &+ UInt64(start), digits: $0) },
            bytes: bytes[start..<end],
            selectedColumns: selectedColumns(inRowStartingAt: start),
            caret: caret(inRowStartingAt: start),
            layout: layout)
    }

    private func formatAddress(_ address: UInt64, digits: Int) -> String {
        let hex = String(address, radix: 16, uppercase: true)
        return String(repeating: "0", count: digits - hex.count) + hex
    }

    private func selectedColumns(inRowStartingAt start: Int) -> ClosedRange<Int>? {
        guard let range = selection?.range else { return nil }
        let first = max(range.lowerBound, start)
        let last = min(range.upperBound, start + bytesPerRow - 1)
        return first <= last ? (first - start)...(last - start) : nil
    }

    private func caret(inRowStartingAt start: Int) -> HexCaret? {
        guard onWrite != nil, let selection, (start..<start + bytesPerRow).contains(selection.caret) else { return nil }
        return HexCaret(column: selection.caret - start, section: selection.section, pendingNibble: pendingNibble)
    }

    private func dragGesture(layout: HexLayout) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard let anchor = cell(at: value.startLocation, layout: layout),
                    let caret = cell(at: value.location, layout: layout)
                else { return }
                selection = Selection(anchor: anchor.index, caret: caret.index, section: anchor.section)
            }
    }

    private func cell(at point: CGPoint, layout: HexLayout) -> (index: Int, section: HexSection)? {
        guard point.y >= 0 else { return nil }
        let rowStart = Int(point.y / layout.metrics.rowHeight) * layout.bytesPerRow
        guard rowStart < bytes.count, let cell = layout.cell(atX: point.x) else { return nil }
        return (min(rowStart + cell.column, bytes.count - 1), cell.section)
    }

    private enum CopyFormat { case hex, ascii, base64 }

    private func copySelection(_ format: CopyFormat) {
        let slice = bytes[selection?.range ?? 0...(bytes.count - 1)]

        let text: String
        switch format {
        case .hex:
            text = slice.map { HexRow.hexDigits[Int($0)] }.joined(separator: " ")
        case .ascii:
            text = String(slice.map(HexRow.asciiCharacter))
        case .base64:
            text = Data(slice).base64EncodedString()
        }

        Platform.copyToClipboard(text)
    }

    private func handleKeyPress(_ keyPress: KeyPress) -> KeyPress.Result {
        guard !bytes.isEmpty else { return .ignored }
        if let motion = caretMotion(for: keyPress.key) {
            moveCaret(rows: motion.rows, columns: motion.columns, extending: keyPress.modifiers.contains(.shift))
            return .handled
        }
        guard onWrite != nil, keyPress.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        if keyPress.key == .tab {
            switchSection()
            return .handled
        }
        switch section {
        case .hex:
            guard let nibble = HexLayout.nibble(typedAs: keyPress.characters) else { return .ignored }
            type(nibble)
        case .ascii:
            guard let byte = HexLayout.byte(typedAs: keyPress.characters) else { return .ignored }
            write(byte)
        }
        return .handled
    }

    private func caretMotion(for key: KeyEquivalent) -> (rows: Int, columns: Int)? {
        switch key {
        case .leftArrow: (0, -1)
        case .rightArrow: (0, 1)
        case .upArrow: (-1, 0)
        case .downArrow: (1, 0)
        case "h" where onWrite == nil: (0, -1)
        case "l" where onWrite == nil: (0, 1)
        case "k" where onWrite == nil: (-1, 0)
        case "j" where onWrite == nil: (1, 0)
        default: nil
        }
    }

    private func moveCaret(rows: Int, columns: Int, extending: Bool) {
        let lastRow = layout.rowCount(byteCount: bytes.count) - 1
        let row = min(max(caret / bytesPerRow + rows, 0), lastRow)
        let column = caret % bytesPerRow
        let newCaret = min(max(row * bytesPerRow + column + columns, 0), bytes.count - 1)
        selection = Selection(anchor: extending ? selection?.anchor ?? 0 : newCaret, caret: newCaret, section: section)
    }

    private func switchSection() {
        pendingNibble = nil
        selection = Selection(anchor: caret, caret: caret, section: section == .hex ? .ascii : .hex)
    }

    private func type(_ nibble: UInt8) {
        guard let high = pendingNibble else {
            pendingNibble = nibble
            return
        }
        pendingNibble = nil
        write(high << 4 | nibble)
    }

    private func write(_ byte: UInt8) {
        let caret = caret
        onWrite?(caret, [byte])
        let next = min(caret + 1, bytes.count - 1)
        selection = Selection(anchor: next, caret: next, section: section)
    }

    private var caret: Int {
        selection?.caret ?? 0
    }

    private var section: HexSection {
        selection?.section ?? .hex
    }

    private struct Selection {
        var anchor: Int
        var caret: Int
        var section: HexSection

        var range: ClosedRange<Int> { min(anchor, caret)...max(anchor, caret) }
    }
}

extension HexView where MenuItems == EmptyView {
    init(data: Data, baseAddress: UInt64 = 0, bytesPerRow: Int = HexLayout.widestBytesPerRow) {
        self.init(data: data, baseAddress: baseAddress, bytesPerRow: bytesPerRow, menuItems: { EmptyView() })
    }
}

struct HexEditingCaption: View {
    var body: some View {
        Text("Live memory: type hex or text over the selected byte to change it. Tab switches column.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

struct HexAnnotation: Identifiable, Equatable {
    let id: UUID
    let range: Range<Int>
    let color: Color
}

struct HexCaret: Equatable {
    let column: Int
    let section: HexSection
    let pendingNibble: UInt8?
}

enum HexSection {
    case hex
    case ascii
}

private struct HexAnnotationLayer: View, Equatable {
    let annotations: [HexAnnotation]
    let dashedAnnotations: [HexAnnotation]
    let byteCount: Int
    let layout: HexLayout

    var body: some View {
        let annotations = annotations
        let dashedAnnotations = dashedAnnotations
        let byteCount = byteCount
        let layout = layout
        Canvas { context, _ in
            for annotation in annotations {
                let outline = layout.outline(of: annotation.range, byteCount: byteCount)
                context.stroke(outline, with: .color(annotation.color.opacity(0.7)), lineWidth: 1)
            }
            for annotation in dashedAnnotations {
                let outline = layout.outline(of: annotation.range, byteCount: byteCount)
                context.stroke(outline, with: .color(annotation.color), style: Self.dashed)
            }
        }
        .allowsHitTesting(false)
    }

    private static let dashed = StrokeStyle(lineWidth: 1, dash: [3, 2])
}

private struct HexEmphasisLayer: View {
    let emphasis: HexAnnotation
    let byteCount: Int
    let layout: HexLayout

    var body: some View {
        let outline = layout.outline(of: emphasis.range, byteCount: byteCount)
        let color = emphasis.color
        Canvas { context, _ in
            context.fill(outline, with: .color(color.opacity(0.22)))
            context.stroke(outline, with: .color(color), lineWidth: 2)
        }
        .allowsHitTesting(false)
    }
}

private struct HexRow: View, Equatable {
    let address: String?
    let bytes: ArraySlice<UInt8>
    let selectedColumns: ClosedRange<Int>?
    let caret: HexCaret?
    let layout: HexLayout

    static let hexDigits: [String] = (0...255).map { String(format: "%02X", $0) }

    var body: some View {
        Text(line)
            .font(layout.metrics.font)
            .lineLimit(1)
            .fixedSize()
            .frame(height: layout.metrics.rowHeight)
    }

    private var line: AttributedString {
        var line = AttributedString()
        if let address {
            line += run(address, color: Color.green.opacity(0.85))
            line += run(HexLayout.sectionGap)
        }
        line += hexColumn
        line += run(HexLayout.sectionGap)
        line += asciiColumn
        return line
    }

    private var hexColumn: AttributedString {
        var column = AttributedString()
        for (index, byte) in zip(0..., bytes) {
            if index > 0 {
                column += run(" ", selected: isSelected(index - 1) && isSelected(index))
            }
            if let caret, caret.column == index, let high = caret.pendingNibble {
                let digits = Self.hexDigits[Int(high)].suffix(1) + Self.hexDigits[Int(byte)].suffix(1)
                column += run(String(digits), color: .accentColor, selected: true, caret: true)
            } else {
                let hasCaret = hasCaret(index, in: .hex)
                column += run(Self.hexDigits[Int(byte)], color: color(for: byte), selected: isSelected(index), caret: hasCaret)
            }
        }
        let missingBytes = layout.bytesPerRow - bytes.count
        column += run(String(repeating: " ", count: missingBytes * HexLayout.hexCellWidth))
        return column
    }

    private var asciiColumn: AttributedString {
        var column = AttributedString()
        for (index, byte) in zip(0..., bytes) {
            column += run(
                String(Self.asciiCharacter(for: byte)), color: .secondary, selected: isSelected(index), caret: hasCaret(index, in: .ascii))
        }
        return column
    }

    private func run(_ text: String, color: Color? = nil, selected: Bool = false, caret: Bool = false) -> AttributedString {
        var run = AttributedString(text)
        run.foregroundColor = color
        if caret {
            run.foregroundColor = .white
            run.backgroundColor = Color.accentColor
        } else if selected {
            run.backgroundColor = Color.accentColor.opacity(0.25)
        }
        return run
    }

    private func isSelected(_ column: Int) -> Bool {
        selectedColumns?.contains(column) ?? false
    }

    private func hasCaret(_ column: Int, in section: HexSection) -> Bool {
        caret?.column == column && caret?.section == section
    }

    private func color(for byte: UInt8) -> Color {
        switch byte {
        case 0x00:
            .gray.opacity(0.6)
        case 0x20...0x7E:
            .mint
        case 0x01...0x1F, 0x7F:
            .orange
        default:
            .cyan
        }
    }

    static func asciiCharacter(for byte: UInt8) -> Character {
        (0x20...0x7E).contains(byte) ? Character(UnicodeScalar(byte)) : "."
    }
}

extension EnvironmentValues {
    var hexUsesCompactLayout: Bool {
        #if canImport(UIKit)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }
}

struct HexLayout: Equatable {
    let metrics: HexMetrics
    let addressDigits: Int?
    let bytesPerRow: Int

    static let widestBytesPerRow = 16
    static let hexCellWidth = 3
    static let sectionGap = "   "

    private static let fittingBytesPerRow = [widestBytesPerRow, 8, 4]

    init(byteCount: Int, baseAddress: UInt64, isCompactWidth: Bool, bytesPerRow: Int) {
        self.bytesPerRow = bytesPerRow
        if isCompactWidth {
            metrics = .compact
            addressDigits = nil
        } else {
            metrics = .regular
            let lastRow = max((byteCount + bytesPerRow - 1) / bytesPerRow - 1, 0)
            let lastRowAddress = baseAddress &+ UInt64(lastRow * bytesPerRow)
            addressDigits = max(8, String(lastRowAddress, radix: 16).count)
        }
    }

    static func fitting(width: CGFloat, byteCount: Int, baseAddress: UInt64, isCompactWidth: Bool) -> HexLayout {
        let candidates = fittingBytesPerRow.map {
            HexLayout(byteCount: byteCount, baseAddress: baseAddress, isCompactWidth: isCompactWidth, bytesPerRow: $0)
        }
        return candidates.first { $0.width <= width } ?? candidates.last!
    }

    var width: CGFloat {
        CGFloat(asciiStartColumn + bytesPerRow) * metrics.advance
    }

    func rowCount(byteCount: Int) -> Int {
        (byteCount + bytesPerRow - 1) / bytesPerRow
    }

    func cell(atX x: CGFloat) -> (column: Int, section: HexSection)? {
        let column = x / metrics.advance
        let hexStart = CGFloat(hexStartColumn)
        let hexEnd = hexStart + CGFloat(bytesPerRow * Self.hexCellWidth - 1)
        let asciiStart = hexEnd + CGFloat(Self.sectionGap.count)
        let asciiEnd = asciiStart + CGFloat(bytesPerRow)

        if (hexStart..<hexEnd).contains(column) {
            let cellCenteredColumn = column - hexStart + 0.5
            return (Int(cellCenteredColumn) / Self.hexCellWidth, .hex)
        }
        if (asciiStart..<asciiEnd).contains(column) {
            return (Int(column - asciiStart), .ascii)
        }
        return nil
    }

    static func nibble(typedAs characters: String) -> UInt8? {
        guard characters.count == 1, let digit = characters.first?.hexDigitValue else { return nil }
        return UInt8(digit)
    }

    static func byte(typedAs characters: String) -> UInt8? {
        guard characters.count == 1, let scalar = characters.unicodeScalars.first, (0x20...0x7E).contains(scalar.value) else { return nil }
        return UInt8(scalar.value)
    }

    func outline(of range: Range<Int>, byteCount: Int) -> Path {
        let visible = range.clamped(to: 0..<byteCount)
        guard !visible.isEmpty else { return Path() }
        var path = sectionOutline(of: visible, in: .hex)
        path.addPath(sectionOutline(of: visible, in: .ascii))
        return path
    }

    private func sectionOutline(of range: Range<Int>, in section: HexSection) -> Path {
        let first = cellRect(range.lowerBound, in: section)
        let last = cellRect(range.upperBound - 1, in: section)
        guard first.minY != last.minY else {
            return Path(CGRect(x: first.minX, y: first.minY, width: last.maxX - first.minX, height: first.height))
        }
        let left = cellRect(0, in: section).minX
        let right = cellRect(bytesPerRow - 1, in: section).maxX
        var path = Path()
        path.move(to: CGPoint(x: first.minX, y: first.minY))
        path.addLine(to: CGPoint(x: right, y: first.minY))
        path.addLine(to: CGPoint(x: right, y: last.minY))
        path.addLine(to: CGPoint(x: last.maxX, y: last.minY))
        path.addLine(to: CGPoint(x: last.maxX, y: last.maxY))
        path.addLine(to: CGPoint(x: left, y: last.maxY))
        path.addLine(to: CGPoint(x: left, y: first.maxY))
        path.addLine(to: CGPoint(x: first.minX, y: first.maxY))
        path.closeSubpath()
        return path
    }

    private func cellRect(_ index: Int, in section: HexSection) -> CGRect {
        let row = index / bytesPerRow
        let column = index % bytesPerRow
        let y = CGFloat(row) * metrics.rowHeight
        switch section {
        case .hex:
            let inset = metrics.advance / 4
            let x = CGFloat(hexStartColumn + column * Self.hexCellWidth) * metrics.advance - inset
            return CGRect(x: x, y: y, width: 2 * metrics.advance + 2 * inset, height: metrics.rowHeight)
        case .ascii:
            let x = CGFloat(asciiStartColumn + column) * metrics.advance
            return CGRect(x: x, y: y, width: metrics.advance, height: metrics.rowHeight)
        }
    }

    private var hexStartColumn: Int {
        addressDigits.map { $0 + Self.sectionGap.count } ?? 0
    }

    private var asciiStartColumn: Int {
        hexStartColumn + bytesPerRow * Self.hexCellWidth - 1 + Self.sectionGap.count
    }
}

struct HexMetrics: Equatable {
    let font: Font
    let advance: CGFloat
    let rowHeight: CGFloat
    let slackAboveText: CGFloat
    let baseline: CGFloat

    static let regular = HexMetrics(.monospacedContent)
    static let compact = HexMetrics(PlatformFont.monospacedSystemFont(ofSize: 9, weight: .regular))

    private static let rowGap: CGFloat = 3

    private init(_ font: PlatformFont) {
        self.font = Font(font as CTFont)
        advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        let lineHeight = font.ascender - font.descender + font.leading
        rowHeight = lineHeight.rounded(.up) + Self.rowGap
        slackAboveText = (rowHeight - lineHeight) / 2
        baseline = slackAboveText + font.ascender
    }
}
