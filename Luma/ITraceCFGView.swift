import LumaCore
import SwiftUI

struct NodeRegisterInfo {
    let stateBeforeBlock: RegisterState
    let writes: [RegisterWrite]
}

nonisolated struct CFGCallee {
    let firstCall: Int
    let name: String
    let invocationCount: Int
    let entryCount: Int
}

#if canImport(AppKit)
import AppKit
import Metal
import MetalKit

struct ITraceCFGView: NSViewRepresentable {
    let graph: CFGGraph
    let readerOpening: Int
    let currentSection: Int
    let blockBytes: (UInt64) -> Data?
    let registerInfo: (CFGGraph.NodeKey) -> NodeRegisterInfo?
    let registerNames: [String]
    let disasmProvider: ((UInt64, Int) async -> StyledText)?
    let instructionAddressesProvider: ((UInt64, Int) async -> [UInt64])?
    let engine: Engine
    let sessionID: UUID
    let functionEntries: Set<UInt64>
    let callees: [CFGGraph.NodeKey: CFGCallee]
    let traceMarks: TraceMarks
    @Binding var selectedNodeKey: CFGGraph.NodeKey?
    var viewportToRestore: GraphViewport?
    var onViewportRestored: () -> Void = {}
    var onViewportChange: (GraphViewport) -> Void = { _ in }
    var onNavigateFunction: ((Int) -> Bool)?
    var onOpenCallee: ((Int) -> Void)?
    var onNavigate: ((SidebarItemID) -> Void)?
    var onChat: ((UInt64) -> Void)?
    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> CFGContainerView {
        let container = CFGContainerView()

        let metalView = container.metalView
        guard let device = MTLCreateSystemDefaultDevice() else {
            context.coordinator.container = container
            container.coordinator = context.coordinator
            return container
        }

        metalView.device = device
        metalView.delegate = context.coordinator
        metalView.enableSetNeedsDisplay = true
        metalView.isPaused = true
        metalView.clearColor = MTLClearColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 1)  // Updated in updateNSView

        context.coordinator.setup(device: device, view: metalView)
        context.coordinator.container = container

        let click = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleClick(_:)))
        container.addGestureRecognizer(click)

        let pan = NSPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        container.addGestureRecognizer(pan)

        let magnify = NSMagnificationGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleMagnify(_:)))
        container.addGestureRecognizer(magnify)

        container.coordinator = context.coordinator

        // Auto-focus for keyboard input.
        DispatchQueue.main.async {
            container.window?.makeFirstResponder(container)
        }

        return container
    }

    func updateNSView(_ container: CFGContainerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.disasmProvider = disasmProvider
        coordinator.instructionAddressesProvider = instructionAddressesProvider
        coordinator.engine = engine
        coordinator.sessionID = sessionID
        coordinator.onNavigate = onNavigate
        coordinator.onChat = onChat
        coordinator.functionEntries = functionEntries
        coordinator.callees = callees
        coordinator.traceMarks = traceMarks
        coordinator.blockBytes = blockBytes
        coordinator.registerInfo = registerInfo
        coordinator.registerNames = registerNames
        coordinator.currentSection = currentSection
        coordinator.themeAppearance = colorScheme == .dark ? .dark : .light
        coordinator.onNavigateFunction = onNavigateFunction
        coordinator.onOpenCallee = onOpenCallee
        coordinator.onViewportChange = onViewportChange

        let readerReopened = coordinator.readerOpening != readerOpening
        if readerReopened {
            coordinator.readerOpening = readerOpening
            coordinator.forgetDisassembly()
        }
        let graphChanged = readerReopened
            || coordinator.graph.entryKey != graph.entryKey
            || coordinator.graph.nodes.count != graph.nodes.count
        let invocationChanged = coordinator.graph.nodes.isEmpty || coordinator.graph.entryKey.section != graph.entryKey.section
        if graphChanged {
            // Remember selected node position before rebuild.
            let anchorKey = coordinator.selectedKey
            let oldAnchorPos = anchorKey.flatMap { coordinator.graph.nodes[$0]?.position }

            coordinator.graph = graph
            _ = coordinator.fitNodeWidth()
            coordinator.assignPositions()

            if invocationChanged {
                coordinator.pinnedCamera = nil
                coordinator.needsInitialFit = true
                coordinator.fitToView()
                if coordinator.pendingNav == nil {
                    coordinator.selectDeferringBinding(graph.entryKey)
                }
            } else if let oldPos = oldAnchorPos,
                let newPos = anchorKey.flatMap({ coordinator.graph.nodes[$0]?.position })
            {
                // Only compensate X. Y is managed by pendingNav/panToNode.
                coordinator.camera.offset.x -= (newPos.x - oldPos.x) * coordinator.camera.zoom
            }

            coordinator.fetchDisasmForVisibleNodes()
        } else if coordinator.fitNodeWidth() {
            coordinator.relayoutKeepingSelection()
        }

        if let nav = coordinator.pendingNav {
            let sectionNodes = coordinator.graph.nodes.values
                .filter { $0.section == coordinator.currentSection }
                .sorted { $0.position.y < $1.position.y }
            if let node = (nav.direction < 0 ? sectionNodes.last : sectionNodes.first) {
                coordinator.pendingNav = nil
                let line = nav.direction < 0 ? max(0, coordinator.instructionCount(for: node) - 1) : 0
                coordinator.selectDeferringBinding(node.key, line: line)

                // Ensure the node is visible, then align Y to section top.
                coordinator.panToNode(node, axis: .both)
                if nav.axis == .horizontal {
                    let viewSize = container.bounds.size
                    let section = coordinator.sectionBounds(coordinator.currentSection)
                    let margin: CGFloat = 20
                    coordinator.camera.offset.y = margin - section.minY * coordinator.camera.zoom - viewSize.height / 2
                }
            }
            // If no nodes found for the section, keep pendingNav
            // until the graph rebuilds with the right data.
        } else if !coordinator.bindingPushPending, selectedNodeKey != coordinator.selectedKey {
            coordinator.selectedKey = selectedNodeKey
            if let key = selectedNodeKey, let node = coordinator.graph.nodes[key] {
                coordinator.panToNode(node, axis: .both)
            }
        }

        if let viewportToRestore, !coordinator.graph.nodes.isEmpty, coordinator.graph.entryKey.section == currentSection {
            coordinator.pin(Coordinator.Camera(viewportToRestore))
            DispatchQueue.main.async(execute: onViewportRestored)
        }

        container.metalView.clearColor = coordinator.themeAppearance == .dark
            ? MTLClearColor(red: 0.1, green: 0.1, blue: 0.12, alpha: 1)
            : MTLClearColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1)
        container.metalView.needsDisplay = true
        container.textOverlay.themeAppearance = coordinator.themeAppearance
        container.textOverlay.needsDisplay = true
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(selectedNodeKey: $selectedNodeKey)
    }
}

// MARK: - Container View

class CFGContainerView: NSView {
    let metalView = MTKView()
    let textOverlay = CFGTextOverlayView()
    weak var coordinator: ITraceCFGView.Coordinator?

    override var acceptsFirstResponder: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if coordinator?.needsInitialFit == true {
            coordinator?.fitToView()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        coordinator?.contextMenu(at: convert(event.locationInWindow, from: nil), in: self)
    }

    override func keyDown(with event: NSEvent) {
        guard let coordinator else {
            super.keyDown(with: event)
            return
        }

        let hadPopover = coordinator.popover?.isShown == true

        switch event.keyCode {
        case 123:  // left arrow
            coordinator.navigateFunction(-1)
        case 124:  // right arrow
            coordinator.navigateFunction(1)
        case 125:  // down arrow
            coordinator.moveDown()
            return
        case 126:  // up arrow
            coordinator.moveUp()
            return
        case 36:  // Return
            coordinator.openSelectedCallee()
            coordinator.showRegisterPopover()
            return
        case 53:  // Escape
            coordinator.dismissRegisterPopover()
            return
        default:
            if let chars = event.charactersIgnoringModifiers {
                switch chars {
                case "h":
                    coordinator.navigateFunction(-1)
                case "l":
                    coordinator.navigateFunction(1)
                case "j":
                    coordinator.moveDown()
                    return
                case "k":
                    coordinator.moveUp()
                    return
                case "J":
                    coordinator.jumpToNextBlock()
                case "K":
                    coordinator.jumpToPreviousBlock()
                case "g":
                    coordinator.selectFirstNode()
                case "G":
                    coordinator.selectLastNode()
                case "\u{F729}":  // Home
                    coordinator.selectFirstNode()
                case "\u{F72B}":  // End
                    coordinator.selectLastNode()
                case "\u{F72C}":  // Page Up
                    coordinator.jumpToPreviousBlock()
                case "\u{F72D}":  // Page Down
                    coordinator.jumpToNextBlock()
                default:
                    super.keyDown(with: event)
                    return
                }
            } else {
                super.keyDown(with: event)
                return
            }
        }

        if hadPopover {
            coordinator.dismissRegisterPopover()
            DispatchQueue.main.async { [coordinator] in coordinator.showRegisterPopover() }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setupViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        wantsLayer = true
        layer?.masksToBounds = true

        metalView.translatesAutoresizingMaskIntoConstraints = false
        textOverlay.translatesAutoresizingMaskIntoConstraints = false

        addSubview(metalView)
        addSubview(textOverlay)

        NSLayoutConstraint.activate([
            metalView.leadingAnchor.constraint(equalTo: leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: trailingAnchor),
            metalView.topAnchor.constraint(equalTo: topAnchor),
            metalView.bottomAnchor.constraint(equalTo: bottomAnchor),
            textOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
            textOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
            textOverlay.topAnchor.constraint(equalTo: topAnchor),
            textOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

// MARK: - Text Overlay

class CFGTextOverlayView: NSView {
    struct NodeLabel {
        let worldRect: CGRect
        let name: String
        let cachedDisasm: NSAttributedString?
        let isSelected: Bool
        let selectedLine: Int?  // instruction line within this node, if selected
        let traceMarkers: [TraceMarker]
    }

    struct TraceMarker {
        let line: Int
        let text: String
    }

    let disasmFont = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
    private static let markerFont = NSFont.monospacedSystemFont(ofSize: 8, weight: .medium)
    private static let moduleFont = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
    private static let textPadding: CGFloat = 4
    private static let markerGap: CGFloat = 6
    private static let markerInset: CGFloat = 3
    private static let markerTextInset: CGFloat = 4
    private static let narrowestMarker: CGFloat = 16
    private static let darkMarkerTint = NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.35, alpha: 1)
    private static let lightMarkerTint = NSColor(calibratedRed: 0.7, green: 0.35, blue: 0, alpha: 1)

    var labels: [NodeLabel] = []
    var cameraOffset: CGPoint = .zero
    var cameraZoom: CGFloat = 1.0
    var themeAppearance: Appearance = .dark
    private var isDarkMode: Bool { themeAppearance == .dark }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let viewSize = bounds.size
        let viewBounds = bounds

        ctx.saveGState()

        // Apply camera transform: translate to center, then zoom + pan.
        ctx.translateBy(x: viewSize.width / 2 + cameraOffset.x, y: viewSize.height / 2 + cameraOffset.y)
        ctx.scaleBy(x: cameraZoom, y: cameraZoom)

        let nameFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .bold)
        let padding = Self.textPadding
        let nameHeight: CGFloat = 16

        for label in labels {
            let screenRect = CGRect(
                x: label.worldRect.minX * cameraZoom + viewSize.width / 2 + cameraOffset.x,
                y: label.worldRect.minY * cameraZoom + viewSize.height / 2 + cameraOffset.y,
                width: label.worldRect.width * cameraZoom,
                height: label.worldRect.height * cameraZoom
            )
            guard screenRect.intersects(viewBounds) else { continue }

            ctx.saveGState()
            ctx.clip(to: label.worldRect)

            let nameColor: NSColor = label.isSelected
                ? (isDarkMode ? .white : .white)
                : (isDarkMode ? NSColor(calibratedRed: 0.6, green: 0.85, blue: 1.0, alpha: 1.0)
                              : NSColor(calibratedRed: 0.1, green: 0.35, blue: 0.7, alpha: 1.0))
            let nameStr = title(of: label.name, font: nameFont, color: nameColor)
            let nameRect = CGRect(
                x: label.worldRect.minX + padding,
                y: label.worldRect.minY + 2,
                width: 10000,
                height: nameHeight
            )
            nameStr.draw(with: nameRect, options: [.usesLineFragmentOrigin])

            if let disasm = label.cachedDisasm {
                let disasmY = label.worldRect.minY + nameHeight + 2
                let lineH = ceil(disasmFont.ascender - disasmFont.descender + disasmFont.leading)

                // Highlight selected instruction line.
                if let line = label.selectedLine {
                    let highlightY = disasmY + CGFloat(line) * lineH
                    let highlightRect = CGRect(
                        x: label.worldRect.minX,
                        y: highlightY,
                        width: label.worldRect.width,
                        height: lineH
                    )
                    let highlightColor = isDarkMode
                        ? NSColor.white.withAlphaComponent(0.1)
                        : NSColor.black.withAlphaComponent(0.08)
                    highlightColor.setFill()
                    NSBezierPath.fill(highlightRect)
                }

                let disasmRect = CGRect(
                    x: label.worldRect.minX + padding,
                    y: disasmY,
                    width: 10000,
                    height: label.worldRect.height - nameHeight - 4
                )
                let instructionEnds = label.traceMarkers.isEmpty ? [] : Self.instructionWidths(of: disasm).map { disasmRect.minX + $0 }
                let pills = label.traceMarkers.compactMap { marker -> (TraceMarker, CGRect)? in
                    let instructionEnd = marker.line < instructionEnds.count ? instructionEnds[marker.line] : disasmRect.minX
                    let top = disasmY + CGFloat(marker.line) * lineH
                    return markerPill(for: marker, in: label.worldRect, after: instructionEnd, top: top, lineHeight: lineH).map { (marker, $0) }
                }

                ctx.saveGState()
                ctx.clip(to: Self.textArea(of: label.worldRect, around: pills.map(\.1)))
                disasm.draw(with: disasmRect, options: [.usesLineFragmentOrigin])
                ctx.restoreGState()

                for (marker, pill) in pills {
                    drawTraceMarker(marker, in: pill)
                }
            }

            ctx.restoreGState()
        }

        ctx.restoreGState()
    }

    static func widthNeeded(by markers: [TraceMarker], in disasm: NSAttributedString) -> CGFloat {
        let lineWidths = lineWidths(of: disasm, upTo: { $0.length })
        return markers.map { marker in
            let lineWidth = marker.line < lineWidths.count ? lineWidths[marker.line] : 0
            return textPadding + lineWidth + markerGap + markerWidth(of: marker.text) + markerInset
        }.max() ?? 0
    }

    private static func instructionWidths(of disasm: NSAttributedString) -> [CGFloat] {
        lineWidths(of: disasm) { line in
            let commentStart = line.range(of: ";").location
            guard commentStart != NSNotFound else { return line.length }
            let instruction = line.substring(to: commentStart).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            return (instruction as NSString).length
        }
    }

    private static func lineWidths(of disasm: NSAttributedString, upTo end: (NSString) -> Int) -> [CGFloat] {
        var lineStart = 0
        return (disasm.string as NSString).components(separatedBy: "\n").map { line in
            let length = (line as NSString).length
            let width = disasm.attributedSubstring(from: NSRange(location: lineStart, length: end(line as NSString))).size().width
            lineStart += length + 1
            return ceil(width)
        }
    }

    private static func markerWidth(of text: String) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: markerFont]).size().width) + markerTextInset * 2
    }

    private static func textArea(of nodeRect: CGRect, around pills: [CGRect]) -> [CGRect] {
        var area: [CGRect] = []
        var top = nodeRect.minY
        for line in pills.map({ $0.insetBy(dx: 0, dy: -0.5) }).sorted(by: { $0.minY < $1.minY }) {
            area.append(CGRect(x: nodeRect.minX, y: top, width: nodeRect.width, height: line.minY - top))
            area.append(CGRect(x: nodeRect.minX, y: line.minY, width: line.minX - markerGap - nodeRect.minX, height: line.height))
            top = line.maxY
        }
        area.append(CGRect(x: nodeRect.minX, y: top, width: nodeRect.width, height: nodeRect.maxY - top))
        return area
    }

    private func markerPill(for marker: TraceMarker, in nodeRect: CGRect, after instructionEnd: CGFloat, top: CGFloat, lineHeight: CGFloat)
        -> CGRect?
    {
        let room = nodeRect.maxX - Self.markerInset - (instructionEnd + Self.markerGap)
        guard room >= Self.narrowestMarker else { return nil }
        let width = min(Self.markerWidth(of: marker.text), room)
        return CGRect(x: nodeRect.maxX - Self.markerInset - width, y: top + 0.5, width: width, height: lineHeight - 1)
    }

    private func drawTraceMarker(_ marker: TraceMarker, in pill: CGRect) {
        let truncation = NSMutableParagraphStyle()
        truncation.lineBreakMode = .byTruncatingTail
        let tint = isDarkMode ? Self.darkMarkerTint : Self.lightMarkerTint
        let text = NSAttributedString(
            string: marker.text, attributes: [.font: Self.markerFont, .foregroundColor: tint, .paragraphStyle: truncation])
        (isDarkMode ? NSColor(calibratedWhite: 0.16, alpha: 0.95) : NSColor(calibratedWhite: 0.98, alpha: 0.95)).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 3, yRadius: 3).fill()
        tint.withAlphaComponent(0.18).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 3, yRadius: 3).fill()
        text.draw(with: pill.insetBy(dx: Self.markerTextInset, dy: 0), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func title(of name: String, font: NSFont, color: NSColor) -> NSAttributedString {
        let title = NSMutableAttributedString(
            string: ITraceDecoder.unqualifiedSymbol(of: name), attributes: [.font: font, .foregroundColor: color])
        if let bang = name.firstIndex(of: "!") {
            title.append(
                NSAttributedString(
                    string: "  " + name[..<bang],
                    attributes: [.font: Self.moduleFont, .foregroundColor: color.withAlphaComponent(0.55)]))
        }
        return title
    }
}

// MARK: - Coordinator

extension ITraceCFGView {

    class Coordinator: NSObject, MTKViewDelegate {
        var graph: CFGGraph = .empty
        var readerOpening = 0
        var selectedKey: CFGGraph.NodeKey?
        var selectedInstructionLine: Int = 0  // line index within selected node's disasm
        var disasmProvider: ((UInt64, Int) async -> StyledText)?
        var instructionAddressesProvider: ((UInt64, Int) async -> [UInt64])?
        var engine: Engine?
        var sessionID: UUID?
        var onNavigate: ((SidebarItemID) -> Void)?
        var onChat: ((UInt64) -> Void)?
        var functionEntries: Set<UInt64> = []
        var callees: [CFGGraph.NodeKey: CFGCallee] = [:]
        var traceMarks = TraceMarks.empty
        private var disasmAddresses: [UInt64: [UInt64]] = [:]
        var blockBytes: (UInt64) -> Data? = { _ in nil }
        var registerInfo: (CFGGraph.NodeKey) -> NodeRegisterInfo? = { _ in nil }
        var registerNames: [String] = []
        var currentSection: Int = 0
        var themeAppearance: Appearance = .dark {
            didSet {
                guard themeAppearance != oldValue else { return }
                disasmRaw.removeAll()
                disasmRendered.removeAll()
                fetchDisasmForVisibleNodes()
            }
        }
        private var isDarkMode: Bool { themeAppearance == .dark }
        var onNavigateFunction: ((Int) -> Bool)?
        var onOpenCallee: ((Int) -> Void)?
        var onViewportChange: (GraphViewport) -> Void = { _ in }
        var pinnedCamera: Camera?
        private var reportedCamera: Camera?
        var pendingNav: (direction: Int, axis: PanAxis)?
        var needsInitialFit = true
        weak var container: CFGContainerView?

        var selectedBinding: Binding<CFGGraph.NodeKey?>
        private(set) var bindingPushPending = false
        private var disasmRaw: [UInt64: StyledText] = [:]
        private var disasmRendered: [UInt64: NSAttributedString] = [:]
        private var nodeHeightCache: [UInt64: CGFloat] = [:]
        private var fetchTask: Task<Void, Never>?

        private var device: MTLDevice?
        private var commandQueue: MTLCommandQueue?
        private var pipelineState: MTLRenderPipelineState?

        var camera = Camera()

        struct Camera: Equatable {
            var offset: CGPoint = .zero
            var zoom: CGFloat = 1.0

            init() {}

            init(_ viewport: GraphViewport) {
                offset = CGPoint(x: viewport.x, y: viewport.y)
                zoom = viewport.zoom
            }

            var viewport: GraphViewport {
                GraphViewport(x: offset.x, y: offset.y, zoom: zoom)
            }
        }

        struct Vertex {
            var position: SIMD2<Float>
            var color: SIMD4<Float>
        }

        private var nodeWidth = CGFloat(CFGGraph.defaultNodeWidth)
        private static let widestNode: CGFloat = 720
        private static let smallestReadableZoom: CGFloat = 0.6
        private let nodeBaseHeight: CGFloat = 18
        private let disasmFont = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)

        init(selectedNodeKey: Binding<CFGGraph.NodeKey?>) {
            self.selectedBinding = selectedNodeKey
        }

        func setup(device: MTLDevice, view: MTKView) {
            self.device = device
            guard let commandQueue = device.makeCommandQueue(),
                let library = try? device.makeDefaultLibrary(bundle: Bundle.main),
                let vertex = library.makeFunction(name: "cfgVertexShader"),
                let fragment = library.makeFunction(name: "cfgFragmentShader")
            else { return }
            self.commandQueue = commandQueue

            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vertex
            desc.fragmentFunction = fragment
            desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha

            pipelineState = try? device.makeRenderPipelineState(descriptor: desc)
        }

        private let titleHeight: CGFloat = 16

        func nodeHeight(for node: CFGGraph.Node) -> CGFloat {
            if let cached = nodeHeightCache[node.address] { return cached }

            let h: CGFloat
            if let rendered = disasmRendered[node.address] {
                let lineCount = rendered.string.components(separatedBy: "\n").count
                let lineH = ceil(disasmFont.ascender - disasmFont.descender + disasmFont.leading)
                h = titleHeight + CGFloat(max(1, lineCount)) * lineH + 4
            } else {
                h = titleHeight + ceil(disasmFont.ascender - disasmFont.descender + disasmFont.leading) + 4
            }

            nodeHeightCache[node.address] = h
            return h
        }

        func assignPositions() {
            let nodes = graph.nodes
            graph.assignPositions(nodeWidth: nodeWidth) { key in
                self.nodeHeight(for: nodes[key]!)
            }
        }

        func relayoutKeepingSelection() {
            let oldAnchorPos = selectedKey.flatMap { graph.nodes[$0]?.position }
            assignPositions()
            if let oldPos = oldAnchorPos, let newPos = selectedKey.flatMap({ graph.nodes[$0]?.position }) {
                camera.offset.x -= (newPos.x - oldPos.x) * camera.zoom
                camera.offset.y -= (newPos.y - oldPos.y) * camera.zoom
            }
        }

        func fitNodeWidth() -> Bool {
            let widest = graph.nodes.values.map { node -> CGFloat in
                let markers = traceMarkers(of: node)
                guard !markers.isEmpty, callees[node.key] == nil, let disasm = disasmRendered[node.address] else { return 0 }
                return CFGTextOverlayView.widthNeeded(by: markers, in: disasm)
            }.max() ?? 0
            let fitted = min(Self.widestNode, max(CGFloat(CFGGraph.defaultNodeWidth), widest))
            guard fitted != nodeWidth else { return false }
            nodeWidth = fitted
            return true
        }

        func forgetDisassembly() {
            fetchTask?.cancel()
            disasmRaw.removeAll()
            disasmAddresses.removeAll()
        }

        func fetchDisasmForVisibleNodes() {
            var toFetch: [(UInt64, Int)] = []
            for (key, node) in graph.nodes where callees[key] == nil {
                let addr = node.address
                guard disasmRaw[addr] == nil else { continue }
                let size = blockBytes(addr)?.count ?? node.size
                toFetch.append((addr, size))
            }

            guard !toFetch.isEmpty, let provider = disasmProvider else { return }

            // Cancel any in-flight fetch to prevent concurrent relayouts.
            fetchTask?.cancel()
            fetchTask = Task { @MainActor in
                for (addr, size) in toFetch {
                    guard !Task.isCancelled else { return }
                    guard self.disasmRaw[addr] == nil else { continue }
                    let result = await provider(addr, size)
                    guard !Task.isCancelled else { return }
                    self.disasmRaw[addr] = result
                    self.disasmRendered[addr] = result.nsAttributed(font: self.disasmFont)
                    self.nodeHeightCache.removeValue(forKey: addr)
                }

                guard !Task.isCancelled else { return }

                self.relayoutKeepingSelection()

                let fitsInitially = self.needsInitialFit
                if self.needsInitialFit {
                    self.needsInitialFit = false
                    self.fitToView()
                } else {
                    self.container?.metalView.needsDisplay = true
                    self.container?.textOverlay.needsDisplay = true
                }

                for (addr, size) in toFetch {
                    guard !Task.isCancelled else { return }
                    self.disasmAddresses[addr] = await self.instructionAddressesProvider?(addr, size) ?? []
                }
                if self.fitNodeWidth() {
                    self.relayoutKeepingSelection()
                    if fitsInitially {
                        self.fitToView()
                    }
                }
                if !self.traceMarks.isEmpty {
                    self.container?.metalView.needsDisplay = true
                }
            }
        }

        // MARK: - MTKViewDelegate

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let device,
                let commandQueue,
                let pipelineState,
                let drawable = view.currentDrawable,
                let descriptor = view.currentRenderPassDescriptor
            else { return }

            let viewSize = view.bounds.size
            var vertices: [Vertex] = []

            func worldToScreen(_ point: CGPoint) -> CGPoint {
                CGPoint(
                    x: point.x * camera.zoom + viewSize.width / 2 + camera.offset.x,
                    y: point.y * camera.zoom + viewSize.height / 2 + camera.offset.y
                )
            }

            func toNDC(_ screen: CGPoint) -> SIMD2<Float> {
                SIMD2<Float>(
                    Float(screen.x / viewSize.width * 2 - 1),
                    Float(1 - screen.y / viewSize.height * 2)
                )
            }

            // Viewport for culling.
            let viewBounds = CGRect(origin: .zero, size: viewSize)
            let cullMargin: CGFloat = 100
            let cullRect = viewBounds.insetBy(dx: -cullMargin, dy: -cullMargin)

            // Draw edges.
            let maxCount = graph.edges.lazy.map(\.count).max() ?? 1

            for edge in graph.edges {
                guard let fromNode = graph.nodes[edge.from],
                    let toNode = graph.nodes[edge.to]
                else { continue }

                let intensity = Float(edge.count) / Float(maxCount)
                let color: SIMD4<Float> = isDarkMode
                    ? SIMD4(0.4, 0.6 + 0.4 * intensity, 1.0, 0.3 + 0.5 * intensity)
                    : SIMD4(0.2, 0.3 + 0.3 * intensity, 0.8, 0.4 + 0.4 * intensity)

                let fromH = nodeHeight(for: fromNode)
                let toH = nodeHeight(for: toNode)

                let fromScreen = worldToScreen(CGPoint(x: fromNode.position.x, y: fromNode.position.y + fromH / 2))
                let toScreen = worldToScreen(CGPoint(x: toNode.position.x, y: toNode.position.y - toH / 2))

                guard cullRect.contains(fromScreen) || cullRect.contains(toScreen) else { continue }

                let from = toNDC(fromScreen)
                let to = toNDC(toScreen)

                let dx = to.x - from.x
                let dy = to.y - from.y
                let len = sqrt(dx * dx + dy * dy)
                guard len > 0 else { continue }
                let lineWidth: Float = 1.5 / Float(viewSize.width)
                let nx = -dy / len * lineWidth
                let ny = dx / len * lineWidth

                vertices.append(Vertex(position: from + SIMD2(nx, ny), color: color))
                vertices.append(Vertex(position: from - SIMD2(nx, ny), color: color))
                vertices.append(Vertex(position: to + SIMD2(nx, ny), color: color))
                vertices.append(Vertex(position: to - SIMD2(nx, ny), color: color))
                vertices.append(Vertex(position: to + SIMD2(nx, ny), color: color))
                vertices.append(Vertex(position: from - SIMD2(nx, ny), color: color))

                // Arrow head.
                let arrowPx: Float = 8 / Float(viewSize.width)
                let tip = to
                let left = to - SIMD2(dx / len * arrowPx * 2 - ny * arrowPx, dy / len * arrowPx * 2 + nx * arrowPx)
                let right = to - SIMD2(dx / len * arrowPx * 2 + ny * arrowPx, dy / len * arrowPx * 2 - nx * arrowPx)
                vertices.append(Vertex(position: tip, color: color))
                vertices.append(Vertex(position: left, color: color))
                vertices.append(Vertex(position: right, color: color))
            }

            // Draw node backgrounds and collect text overlay labels.
            var textLabels: [CFGTextOverlayView.NodeLabel] = []

            for (_, node) in graph.nodes {
                let isSelected = node.key == selectedKey
                let callee = callees[node.key]
                let h = nodeHeight(for: node)

                let topLeft = worldToScreen(CGPoint(x: node.position.x - nodeWidth / 2, y: node.position.y - h / 2))
                let bottomRight = worldToScreen(CGPoint(x: node.position.x + nodeWidth / 2, y: node.position.y + h / 2))

                let nodeScreenRect = CGRect(
                    x: topLeft.x, y: topLeft.y,
                    width: bottomRight.x - topLeft.x,
                    height: bottomRight.y - topLeft.y
                )
                guard nodeScreenRect.intersects(viewBounds) else { continue }

                let baseColor: SIMD4<Float>
                switch (isDarkMode, isSelected, callee == nil) {
                case (true, true, _): baseColor = SIMD4(0.2, 0.45, 0.7, 0.9)
                case (true, false, true): baseColor = SIMD4(0.15, 0.18, 0.25, 0.85)
                case (true, false, false): baseColor = SIMD4(0.27, 0.18, 0.33, 0.9)
                case (false, true, _): baseColor = SIMD4(0.7, 0.85, 1.0, 0.95)
                case (false, false, true): baseColor = SIMD4(1.0, 1.0, 1.0, 0.95)
                case (false, false, false): baseColor = SIMD4(0.93, 0.88, 0.98, 0.95)
                }

                let tl = toNDC(topLeft)
                let br = toNDC(bottomRight)
                let tr = SIMD2<Float>(br.x, tl.y)
                let bl = SIMD2<Float>(tl.x, br.y)

                vertices.append(Vertex(position: tl, color: baseColor))
                vertices.append(Vertex(position: tr, color: baseColor))
                vertices.append(Vertex(position: bl, color: baseColor))
                vertices.append(Vertex(position: tr, color: baseColor))
                vertices.append(Vertex(position: br, color: baseColor))
                vertices.append(Vertex(position: bl, color: baseColor))

                // Border.
                let borderColor: SIMD4<Float>
                if isDarkMode {
                    borderColor = isSelected ? SIMD4(0.4, 0.7, 1.0, 1.0) : SIMD4(0.3, 0.4, 0.5, 0.6)
                } else {
                    borderColor = isSelected ? SIMD4(0.2, 0.5, 0.9, 1.0) : SIMD4(0.7, 0.75, 0.8, 0.8)
                }
                let bh: Float = 1 / Float(viewSize.height)

                // Top
                vertices.append(Vertex(position: tl, color: borderColor))
                vertices.append(Vertex(position: tr, color: borderColor))
                vertices.append(Vertex(position: SIMD2(tl.x, tl.y - bh), color: borderColor))
                vertices.append(Vertex(position: tr, color: borderColor))
                vertices.append(Vertex(position: SIMD2(tr.x, tr.y - bh), color: borderColor))
                vertices.append(Vertex(position: SIMD2(tl.x, tl.y - bh), color: borderColor))

                // Collect label for text overlay (in world coordinates).
                let worldRect = CGRect(
                    x: node.position.x - nodeWidth / 2,
                    y: node.position.y - h / 2,
                    width: nodeWidth,
                    height: h
                )
                textLabels.append(CFGTextOverlayView.NodeLabel(
                    worldRect: worldRect,
                    name: node.name,
                    cachedDisasm: callee.map(calleeSummary) ?? disasmRendered[node.address],
                    isSelected: isSelected,
                    selectedLine: isSelected ? selectedInstructionLine : nil,
                    traceMarkers: traceMarkers(of: node)
                ))
            }

            // Update text overlay.
            if let overlay = container?.textOverlay {
                overlay.labels = textLabels
                overlay.cameraOffset = camera.offset
                overlay.cameraZoom = camera.zoom
                overlay.needsDisplay = true
            }
            reportCameraIfMoved()

            guard !vertices.isEmpty else { return }

            guard let buffer = device.makeBuffer(
                bytes: vertices,
                length: vertices.count * MemoryLayout<Vertex>.stride,
                options: .storageModeShared
            ) else { return }

            guard let commandBuffer = commandQueue.makeCommandBuffer(),
                let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
            else { return }
            encoder.setRenderPipelineState(pipelineState)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count)
            encoder.endEncoding()

            commandBuffer.present(drawable)
            commandBuffer.commit()
        }

        private func reportCameraIfMoved() {
            guard camera != reportedCamera, !graph.nodes.isEmpty else { return }
            reportedCamera = camera
            onViewportChange(camera.viewport)
        }

        // MARK: - Gestures

        private var panStarted = false

        @objc func handlePan(_ gesture: NSPanGestureRecognizer) {
            let translation = gesture.translation(in: gesture.view)

            if gesture.state == .began {
                panStarted = false
            }

            // Require a minimum drag before panning, so small movements
            // during a click don't hijack the interaction.
            if !panStarted {
                if abs(translation.x) < 3 && abs(translation.y) < 3 {
                    return
                }
                panStarted = true
            }

            pinnedCamera = nil
            camera.offset.x += translation.x
            camera.offset.y -= translation.y
            gesture.setTranslation(.zero, in: gesture.view)
            clampCamera()
            container?.metalView.needsDisplay = true
            container?.textOverlay.needsDisplay = true
        }

        @objc func handleMagnify(_ gesture: NSMagnificationGestureRecognizer) {
            pinnedCamera = nil
            camera.zoom *= 1 + gesture.magnification
            let minZoom = computeFitZoom() * 0.9
            camera.zoom = max(minZoom, min(3, camera.zoom))
            gesture.magnification = 0
            container?.metalView.needsDisplay = true
            container?.textOverlay.needsDisplay = true
            clampCamera()
        }

        @objc func handleClick(_ gesture: NSClickGestureRecognizer) {
            guard let view = gesture.view else { return }
            view.window?.makeFirstResponder(view)

            let hit = nodeAndLine(at: gesture.location(in: view), in: view)
            select(hit?.node.key, line: hit?.line ?? 0)

            if NSApp.currentEvent?.clickCount == 2 {
                openSelectedCallee()
            } else if selectedMarkDetails != nil {
                showRegisterPopover()
            }

            container?.metalView.needsDisplay = true
            container?.textOverlay.needsDisplay = true
        }

        private func nodeAndLine(at raw: CGPoint, in view: NSView) -> (node: CFGGraph.Node, line: Int)? {
            let viewSize = view.bounds.size
            let loc = CGPoint(x: raw.x, y: viewSize.height - raw.y)
            let worldX = (loc.x - viewSize.width / 2 - camera.offset.x) / camera.zoom
            let worldY = (loc.y - viewSize.height / 2 - camera.offset.y) / camera.zoom

            var bestNode: CFGGraph.Node?
            var bestDist: CGFloat = .greatestFiniteMagnitude
            for (_, node) in graph.nodes {
                let h = nodeHeight(for: node)
                let dx = CGFloat(node.position.x) - worldX
                let dy = CGFloat(node.position.y) - worldY
                let dist = dx * dx + dy * dy
                if dist < bestDist && abs(dx) < nodeWidth / 2 && abs(dy) < h / 2 {
                    bestDist = dist
                    bestNode = node
                }
            }

            guard let node = bestNode else { return nil }

            var line = 0
            let nodeTop = node.position.y - nodeHeight(for: node) / 2
            let disasmY = nodeTop + titleHeight + 2
            let lineH = ceil(disasmFont.ascender - disasmFont.descender + disasmFont.leading)
            let relY = worldY - disasmY
            if relY > 0, lineH > 0 {
                line = max(0, min(instructionCount(for: node) - 1, Int(relY / lineH)))
            }
            return (node, line)
        }

        func openSelectedCallee() {
            guard let key = selectedKey, let callee = callees[key] else { return }
            onOpenCallee?(callee.firstCall)
        }

        private func traceMarkers(of node: CFGGraph.Node) -> [CFGTextOverlayView.TraceMarker] {
            guard !traceMarks.isEmpty, let addresses = disasmAddresses[node.address] else { return [] }
            return addresses.enumerated().compactMap { line, address in
                traceMarks.marker(at: address).map { CFGTextOverlayView.TraceMarker(line: line, text: $0) }
            }
        }

        private var selectedMarkDetails: String? {
            guard let key = selectedKey, let node = graph.nodes[key], let addresses = disasmAddresses[node.address],
                selectedInstructionLine < addresses.count
            else { return nil }
            return traceMarks.details(at: addresses[selectedInstructionLine])
        }

        private func calleeSummary(_ callee: CFGCallee) -> NSAttributedString {
            let calls = callee.invocationCount == 1 ? "1 call" : "\(callee.invocationCount.formatted()) calls"
            return NSAttributedString(
                string: "\(calls), \(callee.entryCount.formatted()) blocks",
                attributes: [.font: disasmFont, .foregroundColor: NSColor.secondaryLabelColor])
        }

        // MARK: - Context Menu

        func contextMenu(at raw: CGPoint, in view: NSView) -> NSMenu? {
            guard let engine, let sessionID,
                let hit = nodeAndLine(at: raw, in: view),
                let addresses = disasmAddresses[hit.node.address],
                hit.line < addresses.count
            else { return nil }

            let address = addresses[hit.line]
            let value = String(format: "0x%llx", address)
            let context = AddressContext(kind: .code)
            let facts = AddressFacts(mapping: .executable, isFunctionStart: functionEntries.contains(address))

            let menu = NSMenu()
            menu.addItem(menuItem("Copy Address") {
                Platform.copyToClipboard(value)
            })
            if facts.mapping != .unmapped {
                menu.addItem(menuItem("Open Memory") { [weak self] in
                    self?.openInsight(address: address, kind: .memory)
                })
            }

            let actions = engine.addressActions(sessionID: sessionID, address: address, context: context, facts: facts)
            if !actions.isEmpty {
                menu.addItem(.separator())
                for action in actions {
                    menu.addItem(menuItem(action.title) { [weak self] in
                        Task { @MainActor in
                            guard let target = await action.perform() else { return }
                            self?.onNavigate?(SidebarItemID(navigationTarget: target))
                        }
                    })
                }
            }
            if let onChat {
                menu.addItem(.separator())
                menu.addItem(menuItem("Chat about This Instruction") { onChat(address) })
            }
            return menu
        }

        private func menuItem(_ title: String, handler: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(invokeMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = MenuActionBox(handler)
            return item
        }

        @objc private func invokeMenuItem(_ sender: NSMenuItem) {
            (sender.representedObject as? MenuActionBox)?.handler()
        }

        private func openInsight(address: UInt64, kind: LumaCore.AddressInsight.Kind) {
            guard let engine, let sessionID,
                let insight = try? engine.getOrCreateInsight(sessionID: sessionID, pointer: address, kind: kind)
            else { return }
            onNavigate?(.insight(sessionID, insight.id))
        }

        // MARK: - Keyboard Navigation

        func select(_ key: CFGGraph.NodeKey?, line: Int = 0) {
            selectedKey = key
            selectedInstructionLine = line
            selectedBinding.wrappedValue = key
        }

        // Writing the binding inside updateNSView mutates observed state
        // mid-update; defer the push so SwiftUI sees it as a fresh change.
        func selectDeferringBinding(_ key: CFGGraph.NodeKey?, line: Int = 0) {
            selectedKey = key
            selectedInstructionLine = line
            bindingPushPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                bindingPushPending = false
                if selectedKey == key {
                    selectedBinding.wrappedValue = key
                }
            }
        }

        var popover: NSPopover?
        private var popoverNodeKey: CFGGraph.NodeKey?

        private static let tallestPopover: CGFloat = 560
        private static let noteWidth: CGFloat = 320

        func showRegisterPopover() {
            guard let key = selectedKey, let node = graph.nodes[key],
                let _ = registerInfo(key)
            else { return }

            dismissRegisterPopover()

            let content = buildRegisterContent()
            let wrapWidth = content.hasRegisterValues || selectedMarkDetails != nil ? CGFloat.greatestFiniteMagnitude : Self.noteWidth

            let inset = NSSize(width: 8, height: 6)

            let textView = NSTextView(frame: .zero)
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.textContainerInset = inset
            textView.textContainer?.lineFragmentPadding = 0
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(
                width: wrapWidth,
                height: CGFloat.greatestFiniteMagnitude)
            textView.textStorage?.setAttributedString(content.text)
            textView.layoutManager?.ensureLayout(for: textView.textContainer!)

            let usedRect = textView.layoutManager!.usedRect(for: textView.textContainer!)
            let w = ceil(usedRect.width) + inset.width * 2
            let h = ceil(usedRect.height) + inset.height * 2
            textView.frame = NSRect(x: 0, y: 0, width: w, height: h)

            let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: w, height: min(h, Self.tallestPopover)))
            scrollView.documentView = textView
            scrollView.hasVerticalScroller = true
            scrollView.drawsBackground = false

            let vc = NSViewController()
            vc.view = scrollView

            let pop = NSPopover()
            pop.contentViewController = vc
            pop.behavior = .transient

            if let containerView = container {
                let viewWidth = containerView.bounds.width
                let nodeRightScreen = node.position.x * camera.zoom + viewWidth / 2 + camera.offset.x
                    + nodeWidth / 2 * camera.zoom
                let popoverChrome: CGFloat = 30
                let spaceNeeded = w + popoverChrome
                let spaceAvailable = viewWidth - nodeRightScreen
                if spaceAvailable < spaceNeeded {
                    camera.offset.x -= spaceNeeded - spaceAvailable
                    containerView.metalView.needsDisplay = true
                    containerView.textOverlay.needsDisplay = true
                }

                let rect = nodeEdgeRect(for: node)
                pop.show(relativeTo: rect, of: containerView, preferredEdge: .maxX)
                self.popover = pop
                self.popoverNodeKey = key
                containerView.window?.makeFirstResponder(containerView)

                if let popWindow = pop.contentViewController?.view.window {
                    let savedFrame = popWindow.frame
                    pop.positioningRect = popoverArrowRect()
                    popWindow.setFrame(savedFrame, display: true)
                }
            }
        }

        private func updateRegisterPopover() {
            guard let pop = popover, pop.isShown,
                let scrollView = pop.contentViewController?.view as? NSScrollView,
                let textView = scrollView.documentView as? NSTextView
            else { return }

            textView.textStorage?.setAttributedString(buildRegisterContent().text)
            if let popWindow = pop.contentViewController?.view.window {
                let savedFrame = popWindow.frame
                pop.positioningRect = popoverArrowRect()
                popWindow.setFrame(savedFrame, display: true)
            }
        }

        private func buildRegisterContent() -> (text: NSMutableAttributedString, hasRegisterValues: Bool) {
            let key = selectedKey!
            let info = registerInfo(key)!

            let instrOffset = selectedInstructionLine * 4
            var values = info.stateBeforeBlock.values
            var changed = Set<Int>()
            for write in info.writes where write.blockOffset <= instrOffset {
                values[write.registerIndex] = write.value
                if write.blockOffset == instrOffset {
                    changed.insert(write.registerIndex)
                }
            }

            let content = NSMutableAttributedString()
            let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
            let boldFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .bold)
            let normalAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.labelColor,
            ]
            let changedAttrs: [NSAttributedString.Key: Any] = [
                .font: boldFont,
                .foregroundColor: NSColor.systemBlue,
            ]

            var nameToIdx: [String: Int] = [:]
            for (i, name) in registerNames.enumerated() {
                nameToIdx[name] = i
            }

            let layout = registerLayout(nameToIdx: nameToIdx, values: values)

            let hasRegisterValues = !layout.gpr.isEmpty || !layout.vec.isEmpty
            if !hasRegisterValues {
                content.append(absentValuesNote())
            }

            for (rowIdx, row) in layout.gpr.enumerated() {
                for (colIdx, entry) in row.enumerated() {
                    let attrs = changed.contains(entry.index) ? changedAttrs : normalAttrs
                    let cell = String(format: "%5s: 0x%016llx", (entry.name as NSString).utf8String!, entry.value)
                    content.append(NSAttributedString(string: cell, attributes: attrs))
                    if colIdx < row.count - 1 {
                        content.append(NSAttributedString(string: "  ", attributes: normalAttrs))
                    }
                }
                if rowIdx < layout.gpr.count - 1 {
                    content.append(NSAttributedString(string: "\n", attributes: normalAttrs))
                }
            }

            if !layout.vec.isEmpty {
                content.append(NSAttributedString(string: "\n\n", attributes: normalAttrs))
                for (rowIdx, row) in layout.vec.enumerated() {
                    for (colIdx, entry) in row.enumerated() {
                        let attrs = changed.contains(entry.index) ? changedAttrs : normalAttrs
                        let cell = String(format: "%5s: 0x%016llx", (entry.name as NSString).utf8String!, entry.value)
                        content.append(NSAttributedString(string: cell, attributes: attrs))
                        if colIdx < row.count - 1 {
                            content.append(NSAttributedString(string: "  ", attributes: normalAttrs))
                        }
                    }
                    if rowIdx < layout.vec.count - 1 {
                        content.append(NSAttributedString(string: "\n", attributes: normalAttrs))
                    }
                }
            }

            if let details = selectedMarkDetails {
                content.append(NSAttributedString(string: "\n\n" + details, attributes: normalAttrs))
            }

            return (content, hasRegisterValues)
        }

        private struct RegEntry {
            let index: Int
            let name: String
            let value: UInt64
        }

        private struct RegisterLayout {
            let gpr: [[RegEntry]]
            let vec: [[RegEntry]]
        }

        private func registerLayout(
            nameToIdx: [String: Int],
            values: [Int: UInt64]
        ) -> RegisterLayout {
            func entry(_ name: String) -> RegEntry? {
                guard let idx = nameToIdx[name], let val = values[idx] else { return nil }
                return RegEntry(index: idx, name: name, value: val)
            }

            func rows(_ names: [[String]]) -> [[RegEntry]] {
                names.map { $0.compactMap(entry) }.filter { !$0.isEmpty }
            }

            if let grid = CpuRegisterLayout.arm64Grid(present: Set(nameToIdx.keys)) {
                return RegisterLayout(gpr: rows(grid.gpr), vec: rows(grid.vector))
            }

            let sorted = values.keys.sorted()
            var gpr: [[RegEntry]] = []
            var row: [RegEntry] = []
            for idx in sorted {
                guard idx < registerNames.count else { continue }
                row.append(RegEntry(index: idx, name: registerNames[idx], value: values[idx]!))
                if row.count == 4 {
                    gpr.append(row)
                    row.removeAll()
                }
            }
            if !row.isEmpty { gpr.append(row) }

            return RegisterLayout(gpr: gpr, vec: [])
        }

        private func absentValuesNote() -> NSAttributedString {
            let note = NSMutableAttributedString(
                string: TraceRegisterRecording.absentValuesTitle + "\n",
                attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.labelColor])
            note.append(
                NSAttributedString(
                    string: TraceRegisterRecording.absentValuesReason,
                    attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            return note
        }

        private func nodeEdgeRect(for node: CFGGraph.Node) -> NSRect {
            let viewSize = container!.bounds.size
            let h = nodeHeight(for: node)
            let topWorldY = node.position.y - h / 2
            let botWorldY = node.position.y + h / 2

            let screenX = node.position.x * camera.zoom + viewSize.width / 2 + camera.offset.x
            let screenTop = topWorldY * camera.zoom + viewSize.height / 2 + camera.offset.y
            let screenBot = botWorldY * camera.zoom + viewSize.height / 2 + camera.offset.y

            let flippedTop = container!.bounds.height - screenBot
            let flippedHeight = screenBot - screenTop

            return NSRect(
                x: screenX + nodeWidth / 2 * camera.zoom,
                y: flippedTop,
                width: 1, height: flippedHeight)
        }

        private func popoverArrowRect() -> NSRect {
            let key = selectedKey!
            let node = graph.nodes[key]!
            let viewSize = container!.bounds.size

            let titleHeight: CGFloat = 16
            let lineH = ceil(disasmFont.ascender - disasmFont.descender + disasmFont.leading)
            let instrWorldY = node.position.y - nodeHeight(for: node) / 2
                + titleHeight + 2 + CGFloat(selectedInstructionLine) * lineH + lineH / 2

            let screenX = node.position.x * camera.zoom + viewSize.width / 2 + camera.offset.x
            let screenY = instrWorldY * camera.zoom + viewSize.height / 2 + camera.offset.y

            return NSRect(
                x: screenX + nodeWidth / 2 * camera.zoom,
                y: container!.bounds.height - screenY - 5,
                width: 1, height: 10)
        }



        func dismissRegisterPopover() {
            popover?.close()
            popover = nil
            popoverNodeKey = nil
        }

        func instructionCount(for node: CFGGraph.Node) -> Int {
            disasmRendered[node.address].map {
                $0.string.components(separatedBy: "\n").count
            } ?? 0
        }

        func selectFirstNode() {
            selectEdgeNode(direction: 1)
        }

        func selectLastNode() {
            selectEdgeNode(direction: -1)
        }

        private func selectEdgeNode(direction: Int) {
            let sorted = currentSectionNodes().sorted { $0.position.y < $1.position.y }
            guard let node = direction > 0 ? sorted.first : sorted.last else { return }
            select(node.key, line: direction > 0 ? 0 : max(0, instructionCount(for: node) - 1))
            panToNode(node, axis: .both)
            container?.metalView.needsDisplay = true
            container?.textOverlay.needsDisplay = true
        }

        func jumpToNextBlock() {
            let sorted = currentSectionNodes().sorted { $0.position.y < $1.position.y }
            selectNextIn(sorted, direction: 1)
        }

        func jumpToPreviousBlock() {
            let sorted = currentSectionNodes().sorted { $0.position.y < $1.position.y }
            selectNextIn(sorted, direction: -1)
        }

        func moveDown() {
            let hadPopover = popover?.isShown == true
            if let key = selectedKey, let node = graph.nodes[key] {
                let count = instructionCount(for: node)
                if selectedInstructionLine + 1 < count {
                    selectedInstructionLine += 1
                    container?.metalView.needsDisplay = true
                    container?.textOverlay.needsDisplay = true
                    if hadPopover { updateRegisterPopover() }
                    return
                }
            }
            let sorted = currentSectionNodes().sorted { $0.position.y < $1.position.y }
            selectNextIn(sorted, direction: 1)
            if hadPopover {
                DispatchQueue.main.async { [self] in showRegisterPopover() }
            }
        }

        func moveUp() {
            let hadPopover = popover?.isShown == true
            if selectedInstructionLine > 0 {
                selectedInstructionLine -= 1
                container?.metalView.needsDisplay = true
                container?.textOverlay.needsDisplay = true
                if hadPopover { updateRegisterPopover() }
                return
            }
            let sorted = currentSectionNodes().sorted { $0.position.y < $1.position.y }
            selectNextIn(sorted, direction: -1)
            if hadPopover {
                DispatchQueue.main.async { [self] in showRegisterPopover() }
            }
        }

        func navigateFunction(_ direction: Int, landingAt landing: Int = 1) {
            if onNavigateFunction?(direction) == true {
                pendingNav = (direction: landing, axis: .both)
            }
        }

        private func computeFitZoom() -> CGFloat {
            guard let viewSize = container?.bounds.size,
                viewSize.width > 0, viewSize.height > 0
            else { return 1.0 }

            let bounds = sectionBounds(currentSection)
            guard bounds.width > 0, bounds.height > 0 else { return 1.0 }

            let margin: CGFloat = 20
            let zoomX = (viewSize.width - margin * 2) / bounds.width
            let zoomY = (viewSize.height - margin * 2) / bounds.height
            return min(zoomX, zoomY, 1.0)
        }

        func pin(_ restored: Camera) {
            pinnedCamera = restored
            camera = restored
            container?.metalView.needsDisplay = true
            container?.textOverlay.needsDisplay = true
        }

        func fitToView() {
            if let pinnedCamera {
                pin(pinnedCamera)
                return
            }
            guard let viewSize = container?.bounds.size, !viewSize.width.isZero, !viewSize.height.isZero else { return }
            camera.zoom = max(computeFitZoom(), Self.smallestReadableZoom)

            let section = sectionBounds(currentSection)
            let margin: CGFloat = 20
            let hw = viewSize.width / 2
            let hh = viewSize.height / 2

            camera.offset = CGPoint(x: margin - section.minX * camera.zoom - hw, y: margin - section.minY * camera.zoom - hh)

            container?.metalView.needsDisplay = true
            container?.textOverlay.needsDisplay = true
        }

        func clampCamera() {
            guard let viewSize = container?.bounds.size else { return }
            let content = allNodesBounds()
            guard content.width > 0 else { return }

            let margin: CGFloat = 20
            let hw = viewSize.width / 2
            let hh = viewSize.height / 2

            // worldToScreen: screen = world * zoom + viewSize/2 + offset
            // Content left edge at screen `margin`:
            //   margin = content.minX * zoom + hw + offset.x
            //   offset.x = margin - content.minX * zoom - hw
            let maxOffsetX = margin - content.minX * camera.zoom - hw
            // Content right edge at screen `viewSize.width - margin`:
            let minOffsetX = (viewSize.width - margin) - content.maxX * camera.zoom - hw
            // Content top edge at screen `margin`:
            let maxOffsetY = margin - content.minY * camera.zoom - hh
            // Content bottom edge at screen `viewSize.height - margin`:
            let minOffsetY = (viewSize.height - margin) - content.maxY * camera.zoom - hh

            camera.offset.x = minOffsetX > maxOffsetX
                ? maxOffsetX
                : max(minOffsetX, min(maxOffsetX, camera.offset.x))
            camera.offset.y = minOffsetY > maxOffsetY
                ? maxOffsetY
                : max(minOffsetY, min(maxOffsetY, camera.offset.y))
        }

        func sectionBounds(_ section: Int) -> CGRect {
            let sectionNodes = graph.nodes.values.filter { $0.section == section }
            guard !sectionNodes.isEmpty else {
                // Fall back to all nodes.
                return allNodesBounds()
            }
            return boundingRect(of: sectionNodes)
        }

        private func allNodesBounds() -> CGRect {
            boundingRect(of: Array(graph.nodes.values))
        }

        private func boundingRect(of nodes: [CFGGraph.Node]) -> CGRect {
            guard !nodes.isEmpty else { return .zero }

            var minX: CGFloat = .greatestFiniteMagnitude
            var maxX: CGFloat = -.greatestFiniteMagnitude
            var minY: CGFloat = .greatestFiniteMagnitude
            var maxY: CGFloat = -.greatestFiniteMagnitude

            for node in nodes {
                let h = nodeHeight(for: node)
                minX = min(minX, node.position.x - nodeWidth / 2)
                maxX = max(maxX, node.position.x + nodeWidth / 2)
                minY = min(minY, node.position.y - h / 2)
                maxY = max(maxY, node.position.y + h / 2)
            }

            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }

        enum PanAxis { case both, horizontal, vertical }

        func panToNode(_ node: CFGGraph.Node, axis: PanAxis = .both) {
            pinnedCamera = nil
            guard let viewSize = container?.bounds.size else { return }

            let screenX = node.position.x * camera.zoom + viewSize.width / 2 + camera.offset.x
            let screenY = node.position.y * camera.zoom + viewSize.height / 2 + camera.offset.y
            let halfW = nodeWidth / 2 * camera.zoom
            let halfH = nodeHeight(for: node) / 2 * camera.zoom

            let margin: CGFloat = 20
            var dx: CGFloat = 0
            var dy: CGFloat = 0

            if axis != .vertical {
                if screenX - halfW < margin {
                    dx = margin - (screenX - halfW)
                } else if screenX + halfW > viewSize.width - margin {
                    dx = (viewSize.width - margin) - (screenX + halfW)
                }
            }

            if axis != .horizontal {
                if screenY - halfH < margin {
                    dy = margin - (screenY - halfH)
                } else if screenY + halfH > viewSize.height - margin {
                    dy = (viewSize.height - margin) - (screenY + halfH)
                }
            }

            if dx != 0 || dy != 0 {
                camera.offset.x += dx
                camera.offset.y += dy
            }
        }

        private func currentSectionNodes() -> [CFGGraph.Node] {
            let current = graph.nodes.values.filter { $0.section == currentSection }
            return current.isEmpty ? Array(graph.nodes.values) : current
        }

        private func selectNextIn(_ sorted: [CFGGraph.Node], direction: Int) {
            guard !sorted.isEmpty else { return }

            let currentIdx = sorted.firstIndex { $0.key == selectedKey }
            let nextIdx: Int
            if let currentIdx {
                let candidate = currentIdx + direction
                if candidate < 0 || candidate >= sorted.count {
                    navigateFunction(direction, landingAt: direction)
                    return
                }
                nextIdx = candidate
            } else {
                nextIdx = direction > 0 ? 0 : sorted.count - 1
            }

            let node = sorted[nextIdx]
            let line = direction > 0 ? 0 : max(0, instructionCount(for: node) - 1)
            select(node.key, line: line)
            panToNode(node, axis: .vertical)
            container?.metalView.needsDisplay = true
            container?.textOverlay.needsDisplay = true
        }
    }
}

private final class MenuActionBox {
    let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }
}

#else

struct ITraceCFGView: View {
    let graph: CFGGraph
    let readerOpening: Int
    let currentSection: Int
    let blockBytes: (UInt64) -> Data?
    let registerInfo: (CFGGraph.NodeKey) -> NodeRegisterInfo?
    let registerNames: [String]
    let disasmProvider: ((UInt64, Int) async -> StyledText)?
    let instructionAddressesProvider: ((UInt64, Int) async -> [UInt64])?
    let engine: Engine
    let sessionID: UUID
    let functionEntries: Set<UInt64>
    let callees: [CFGGraph.NodeKey: CFGCallee]
    let traceMarks: TraceMarks
    @Binding var selectedNodeKey: CFGGraph.NodeKey?
    var viewportToRestore: GraphViewport?
    var onViewportRestored: () -> Void = {}
    var onViewportChange: (GraphViewport) -> Void = { _ in }
    var onNavigateFunction: ((Int) -> Bool)?
    var onOpenCallee: ((Int) -> Void)?
    var onNavigate: ((SidebarItemID) -> Void)?
    var onChat: ((UInt64) -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.on.square.dashed")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("CFG view is macOS-only for now")
                .font(.headline)
            Text("Open this project on the macOS build to view the control-flow graph.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}

#endif
