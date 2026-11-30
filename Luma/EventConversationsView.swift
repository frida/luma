import LumaCore
import SwiftUI

struct EventConversationsView: PlatformViewRepresentable {
    let engine: Engine
    let browser: ConversationBrowser
    let filter: EventFilter
    let selectedIDs: Set<RuntimeEvent.ID>
    let isLive: Bool
    let actions: EventConversationsActions

    func makeCoordinator() -> EventConversationsController {
        EventConversationsController(browser: browser)
    }

    #if canImport(AppKit)
        func makeNSView(context: Context) -> ConversationPane {
            context.coordinator.pane
        }

        func updateNSView(_ pane: ConversationPane, context: Context) {
            update(context.coordinator, in: context.environment)
        }

        static func dismantleNSView(_ pane: ConversationPane, coordinator: EventConversationsController) {
            coordinator.close()
        }
    #else
        func makeUIView(context: Context) -> ConversationPane {
            context.coordinator.pane
        }

        func updateUIView(_ pane: ConversationPane, context: Context) {
            update(context.coordinator, in: context.environment)
        }

        static func dismantleUIView(_ pane: ConversationPane, coordinator: EventConversationsController) {
            coordinator.close()
        }
    #endif

    private func update(_ controller: EventConversationsController, in environment: EnvironmentValues) {
        controller.update(
            engine: engine, filter: filter, selectedIDs: selectedIDs, isLive: isLive, actions: actions,
            chrome: ConversationChrome(environment))
    }
}

struct EventConversationsActions {
    var select: (Set<RuntimeEvent.ID>) -> Void
    var selectStream: (UUID) -> Void
    var scrolledAway: () -> Void
    var hiddenStreamsChanged: () -> Void
    var copy: ([RuntimeEvent.ID]) -> Void
    var menuItems: (RuntimeEvent.ID) -> [InstrumentEventMenuItem]
}

struct ConversationChrome: Equatable {
    let palette: ConversationPalette
    let minimapBackground: ConversationColor

    init(_ environment: EnvironmentValues) {
        palette = .platform(environment.colorScheme == .dark ? .dark : .light)
        minimapBackground = ConversationColor(Color.platformWindowBackground, in: environment).with(alpha: 0.94)
    }
}

@MainActor
final class EventConversationsController {
    let browser: ConversationBrowser
    let pane = ConversationPane()
    private var painter: EventConversationsPainter?
    private var actions: EventConversationsActions?
    private var filter: EventFilter?
    private var selectedIDs: Set<RuntimeEvent.ID>?
    private var isLive = false
    private var chrome: ConversationChrome?
    private var minimapSize: ConversationSize?

    init(browser: ConversationBrowser) {
        self.browser = browser
        pane.controller = self
        browser.onLayoutChanged = { [weak self] change in self?.layoutChanged(change) }
        browser.onMinimapChanged = { [weak self] in self?.refreshMinimap() }
        browser.onScroll = { [weak self] scroll in self?.pane.scroll(to: scroll) }
        browser.onSelectEvents = { [weak self] events in self?.actions?.select(Set(events)) }
        browser.onSelectStream = { [weak self] stream in self?.actions?.selectStream(stream) }
        browser.onHiddenStreamsChanged = { [weak self] in self?.actions?.hiddenStreamsChanged() }
    }

    func update(
        engine: Engine, filter: EventFilter, selectedIDs: Set<RuntimeEvent.ID>, isLive: Bool, actions: EventConversationsActions,
        chrome: ConversationChrome
    ) {
        self.actions = actions
        if chrome != self.chrome {
            restyle(chrome)
        }
        let isOpening = self.filter == nil
        if filter != self.filter {
            self.filter = filter
            browser.open(engine: engine, filter: filter)
        }
        if selectedIDs != self.selectedIDs {
            self.selectedIDs = selectedIDs
            browser.show(selection: Array(selectedIDs), revealing: isOpening && !selectedIDs.isEmpty ? .centered : .none)
            pane.redraw(.cards)
        }
        browser.following = isLive ? .newest : .reader
        if isLive, !self.isLive {
            browser.scrollToNewest()
        }
        self.isLive = isLive
    }

    func close() {
        browser.close()
    }

    func draw(_ part: ConversationPart, in context: CGContext, size: CGSize) {
        guard let painter else { return }
        switch part {
        case .cards: painter.drawCards(in: context)
        case .headings: painter.drawHeadings(in: context, size: size)
        case .ruler: painter.drawRuler(in: context, size: size)
        case .corner: painter.drawCorner(in: context, size: size)
        case .minimap:
            if let layout = browser.layout {
                painter.drawMinimap(layout.minimap, in: context, size: size)
            }
        }
    }

    private func restyle(_ chrome: ConversationChrome) {
        self.chrome = chrome
        if let painter {
            painter.palette = chrome.palette
        } else {
            painter = EventConversationsPainter(browser: browser, palette: chrome.palette)
        }
        pane.restyle(minimapBackground: chrome.minimapBackground, accent: chrome.palette.accent, border: chrome.palette.minimapBorder)
        pane.redraw(.all)
    }

    private func layoutChanged(_ change: ConversationLayoutChange?) {
        painter?.forget(change)
        pane.setContentSize(browser.contentSize)
        pane.redraw(change?.columnsChanged ?? true ? .all : .scrolling)
    }

    private func refreshMinimap() {
        minimapSize = browser.minimapSize
        guard let minimapSize else { return pane.hideMinimap() }
        pane.showMinimap(size: CGSize(width: minimapSize.width, height: minimapSize.height))
        showMinimapViewport()
    }

    private func showMinimapViewport() {
        guard let minimapSize, let frame = browser.layout?.minimap.frame(showing: browser.shownRect, in: minimapSize) else { return }
        pane.showMinimapViewport(CGRect(frame))
    }

    func resized(to viewport: ConversationFrame) {
        browser.resized(to: viewport)
    }

    func scrolled(to viewport: ConversationFrame) {
        browser.scrolled(to: viewport)
        pane.redraw(.scrolling)
        showMinimapViewport()
    }

    func scrolledAway() {
        guard isLive else { return }
        actions?.scrolledAway()
    }

    func pressCanvas(at point: CGPoint, clicks: ConversationClicks) {
        browser.press(at: point.x, point.y, clicks: clicks)
        pane.redraw(.cards)
    }

    func hoverCanvas(at point: CGPoint?) {
        if browser.hover(at: point.map { ($0.x, $0.y) }) == .needed {
            pane.redraw(.cards)
        }
    }

    func menuItems(at point: CGPoint) -> [InstrumentEventMenuItem] {
        guard let event = browser.menuEvent(at: point.x, point.y) else { return [] }
        pane.redraw(.cards)
        return actions?.menuItems(event) ?? []
    }

    func frame(ofItemAt point: CGPoint) -> CGRect? {
        browser.frame(ofItemAt: point.x, point.y).map(CGRect.init)
    }

    func press(_ key: ConversationKey) -> ConversationKeyOutcome {
        let outcome = browser.press(key)
        if outcome == .handled {
            pane.redraw(.cards)
        }
        return outcome
    }

    func copySelection() {
        actions?.copy(Array(selectedIDs ?? []))
    }

    func clearSelection() {
        actions?.select([])
    }

    var focusDescription: String? {
        browser.focusDescription
    }

    func pressHeading(at x: CGFloat) {
        browser.pressHeading(at: x)
        pane.redraw(.headings)
    }

    func hoverHeading(at x: CGFloat?) {
        if browser.hoverHeading(at: x.map(Double.init)) == .needed {
            pane.redraw(.headings)
        }
    }

    func panMinimap(to point: CGPoint, in size: CGSize) {
        guard let point = browser.layout?.minimap.point(at: point.x, point.y, in: ConversationSize(width: size.width, height: size.height))
        else { return }
        browser.center(on: point)
    }
}

enum ConversationPart {
    case cards
    case headings
    case ruler
    case corner
    case minimap
}

struct ConversationRedrawn: OptionSet {
    let rawValue: Int

    static let cards = ConversationRedrawn(rawValue: 1 << 0)
    static let headings = ConversationRedrawn(rawValue: 1 << 1)
    static let ruler = ConversationRedrawn(rawValue: 1 << 2)
    static let chrome = ConversationRedrawn(rawValue: 1 << 3)
    static let scrolling: ConversationRedrawn = [.cards, .headings, .ruler]
    static let all: ConversationRedrawn = [.scrolling, .chrome]
}

class ConversationDrawnView: PlatformView {
    unowned var controller: EventConversationsController!
    let part: ConversationPart

    init(_ part: ConversationPart) {
        self.part = part
        super.init(frame: .zero)
        clipsToBounds = true
        #if canImport(UIKit)
            isOpaque = false
            backgroundColor = .clear
            contentMode = .redraw
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    #if canImport(AppKit)
        override var isFlipped: Bool {
            true
        }

        override func draw(_ dirtyRect: NSRect) {
            controller.draw(part, in: NSGraphicsContext.current!.cgContext, size: bounds.size)
        }
    #else
        override func draw(_ rect: CGRect) {
            controller.draw(part, in: UIGraphicsGetCurrentContext()!, size: bounds.size)
        }
    #endif

    func redraw() {
        #if canImport(AppKit)
            needsDisplay = true
        #else
            setNeedsDisplay()
        #endif
    }
}

extension ConversationPalette {
    static func platform(_ appearance: ConversationAppearance) -> ConversationPalette {
        #if canImport(AppKit)
            let named = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)!
            var colors: (foreground: ConversationColor, accent: ConversationColor)!
            named.performAsCurrentDrawingAppearance {
                colors = (ConversationColor(NSColor.labelColor.cgColor), ConversationColor(NSColor.controlAccentColor.cgColor))
            }
            return ConversationPalette(foreground: colors.foreground, accent: colors.accent, appearance: appearance)
        #else
            let traits = UITraitCollection(userInterfaceStyle: appearance == .dark ? .dark : .light)
            return ConversationPalette(
                foreground: ConversationColor(UIColor.label.resolvedColor(with: traits).cgColor),
                accent: ConversationColor(UIColor.tintColor.resolvedColor(with: traits).cgColor), appearance: appearance)
        #endif
    }
}

extension PlatformColor {
    static func conversation(_ pick: @escaping (ConversationPalette) -> ConversationColor) -> PlatformColor {
        #if canImport(AppKit)
            NSColor(name: nil) { appearance in
                NSColor(cgColor: pick(.platform(appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light)).cgColor)!
            }
        #else
            UIColor { traits in
                UIColor(cgColor: pick(.platform(traits.userInterfaceStyle == .dark ? .dark : .light)).cgColor)
            }
        #endif
    }
}

extension ConversationColor {
    init(_ color: CGColor) {
        let components = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)!.components!
        self.init(red: components[0], green: components[1], blue: components[2], alpha: components[3])
    }

    init(_ color: Color, in environment: EnvironmentValues) {
        self.init(color.resolve(in: environment).cgColor)
    }
}
