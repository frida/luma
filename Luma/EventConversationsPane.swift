import LumaCore
import SwiftUI

#if canImport(AppKit)

    final class ConversationPane: NSView {
        unowned var controller: EventConversationsController! {
            didSet {
                for view in [canvas, headings, ruler, corner, minimap.cards] {
                    view.controller = controller
                }
            }
        }

        private let corner = ConversationDrawnView(.corner)
        private let headings = ConversationHeadingsView(.headings)
        private let ruler = ConversationDrawnView(.ruler)
        private let scrollView = NSScrollView()
        private let document = ConversationDocumentView()
        private let canvas = ConversationCanvasView(.cards)
        private let minimap = ConversationMinimapView()
        private var contentSize = CGSize.zero

        init() {
            super.init(frame: .zero)
            scrollView.documentView = document
            scrollView.hasVerticalScroller = true
            scrollView.hasHorizontalScroller = true
            scrollView.autohidesScrollers = true
            scrollView.drawsBackground = false
            scrollView.contentView.postsBoundsChangedNotifications = true
            document.addSubview(canvas)
            minimap.isHidden = true
            for view in [scrollView, corner, headings, ruler, minimap] {
                addSubview(view)
            }
            canvas.setAccessibilityElement(true)
            canvas.setAccessibilityLabel("Conversations")
            canvas.setAccessibilityRole(.group)
            minimap.toolTip = "Click or drag to move around the conversations"
            minimap.setAccessibilityLabel("Conversation overview")
            NotificationCenter.default.addObserver(
                self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
            NotificationCenter.default.addObserver(
                self, selector: #selector(liveScrolled), name: NSScrollView.didLiveScrollNotification, object: scrollView)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError()
        }

        override var isFlipped: Bool {
            true
        }

        override func layout() {
            super.layout()
            let geometry = controller.browser.geometry
            let ruler = geometry.ruler
            let heading = geometry.heading
            corner.frame = CGRect(x: 0, y: 0, width: ruler, height: heading)
            headings.frame = CGRect(x: ruler, y: 0, width: max(bounds.width - ruler, 0), height: heading)
            self.ruler.frame = CGRect(x: 0, y: heading, width: ruler, height: max(bounds.height - heading, 0))
            scrollView.frame = CGRect(x: ruler, y: heading, width: max(bounds.width - ruler, 0), height: max(bounds.height - heading, 0))
            fitDocument()
            placeMinimap()
            controller.resized(to: viewport)
        }

        func setContentSize(_ size: ConversationSize) {
            contentSize = CGSize(width: size.width, height: size.height)
            fitDocument()
        }

        private func fitDocument() {
            let clip = scrollView.contentView.bounds.size
            document.frame.size = CGSize(width: max(contentSize.width, clip.width), height: max(contentSize.height, clip.height))
            canvas.frame = scrollView.contentView.bounds
        }

        func scroll(to scroll: ConversationScroll) {
            let clip = scrollView.contentView.bounds
            let x = min(max(scroll.x ?? clip.minX, 0), max(document.frame.width - clip.width, 0))
            let y = min(max(scroll.y, 0), max(document.frame.height - clip.height, 0))
            guard x != clip.minX || y != clip.minY else { return }
            scrollView.contentView.scroll(to: CGPoint(x: x, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        private var viewport: ConversationFrame {
            let clip = scrollView.contentView.bounds
            return ConversationFrame(x: clip.minX, y: clip.minY, width: clip.width, height: clip.height)
        }

        @objc private func scrolled() {
            canvas.frame = scrollView.contentView.bounds
            controller.scrolled(to: viewport)
        }

        @objc private func liveScrolled() {
            let clip = scrollView.contentView.bounds
            guard clip.maxY < document.frame.height - controller.browser.geometry.line else { return }
            controller.scrolledAway()
        }

        func redraw(_ parts: ConversationRedrawn) {
            if parts.contains(.cards) {
                canvas.redraw()
            }
            if parts.contains(.headings) {
                headings.redraw()
            }
            if parts.contains(.ruler) {
                ruler.redraw()
            }
            if parts.contains(.chrome) {
                corner.redraw()
                minimap.cards.redraw()
                needsLayout = true
            }
        }

        func restyle(minimapBackground: ConversationColor, accent: ConversationColor, border: ConversationColor) {
            minimap.restyle(background: minimapBackground, accent: accent, border: border)
        }

        func showMinimap(size: CGSize) {
            minimap.isHidden = false
            minimap.frame.size = size
            minimap.cards.redraw()
            placeMinimap()
        }

        func hideMinimap() {
            minimap.isHidden = true
        }

        func showMinimapViewport(_ frame: CGRect) {
            minimap.showViewport(frame)
        }

        private func placeMinimap() {
            let margin = ConversationMinimap.margin
            let area = scrollView.frame
            minimap.frame.origin = CGPoint(x: area.maxX - minimap.frame.width - margin, y: area.maxY - minimap.frame.height - margin)
        }
    }

    private final class ConversationDocumentView: NSView {
        override var isFlipped: Bool {
            true
        }
    }

    final class ConversationCanvasView: ConversationDrawnView {
        private var tracking: NSTrackingArea?

        override var acceptsFirstResponder: Bool {
            true
        }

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

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            controller.pressCanvas(at: location(of: event), clicks: event.clickCount == 2 ? .double : .single)
            describeFocus()
        }

        override func mouseMoved(with event: NSEvent) {
            controller.hoverCanvas(at: location(of: event))
        }

        override func mouseExited(with event: NSEvent) {
            controller.hoverCanvas(at: nil)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let items = controller.menuItems(at: location(of: event))
            describeFocus()
            return items.isEmpty ? nil : NSMenu(eventItems: items)
        }

        override func keyDown(with event: NSEvent) {
            guard let key = Self.conversationKey(of: event), controller.press(key) == .handled else {
                return super.keyDown(with: event)
            }
            describeFocus()
        }

        @objc func copy(_ sender: Any?) {
            controller.copySelection()
        }

        override func cancelOperation(_ sender: Any?) {
            controller.clearSelection()
        }

        private func location(of event: NSEvent) -> CGPoint {
            convert(event.locationInWindow, from: nil)
        }

        private func describeFocus() {
            setAccessibilityValue(controller.focusDescription)
        }

        private static func conversationKey(of event: NSEvent) -> ConversationKey? {
            switch event.specialKey {
            case .upArrow: return .arrow(.up)
            case .downArrow: return .arrow(.down)
            case .leftArrow: return .arrow(.left)
            case .rightArrow: return .arrow(.right)
            case .carriageReturn, .enter, .newline: return .activate
            default: return nil
            }
        }
    }

    final class ConversationHeadingsView: ConversationDrawnView {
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

        override func mouseDown(with event: NSEvent) {
            controller.pressHeading(at: convert(event.locationInWindow, from: nil).x)
        }

        override func mouseMoved(with event: NSEvent) {
            controller.hoverHeading(at: convert(event.locationInWindow, from: nil).x)
        }

        override func mouseExited(with event: NSEvent) {
            controller.hoverHeading(at: nil)
        }
    }

    final class ConversationMinimapView: NSView {
        let cards = ConversationDrawnView(.minimap)
        private let viewport = NSView()

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer!.cornerRadius = 6
            layer!.borderWidth = 1
            layer!.masksToBounds = false
            layer!.shadowOpacity = 0.18
            layer!.shadowRadius = 2
            layer!.shadowOffset = CGSize(width: 0, height: -1)
            viewport.wantsLayer = true
            viewport.layer!.borderWidth = 1.5
            cards.autoresizingMask = [.width, .height]
            addSubview(cards)
            addSubview(viewport)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError()
        }

        override var isFlipped: Bool {
            true
        }

        override func layout() {
            super.layout()
            cards.frame = bounds
        }

        func restyle(background: ConversationColor, accent: ConversationColor, border: ConversationColor) {
            layer!.backgroundColor = background.cgColor
            layer!.borderColor = border.cgColor
            viewport.layer!.backgroundColor = accent.with(alpha: 0.18).cgColor
            viewport.layer!.borderColor = accent.cgColor
        }

        func showViewport(_ frame: CGRect) {
            viewport.frame = frame
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            !isHidden && frame.contains(point) ? self : nil
        }

        override func mouseDown(with event: NSEvent) {
            pan(with: event)
        }

        override func mouseDragged(with event: NSEvent) {
            pan(with: event)
        }

        private func pan(with event: NSEvent) {
            cards.controller.panMinimap(to: convert(event.locationInWindow, from: nil), in: bounds.size)
        }
    }

#else

    final class ConversationPane: UIView, UIScrollViewDelegate {
        unowned var controller: EventConversationsController! {
            didSet {
                for view in [canvas, headings, ruler, corner, minimap.cards] {
                    view.controller = controller
                }
            }
        }

        private let corner = ConversationDrawnView(.corner)
        private let headings = ConversationHeadingsView(.headings)
        private let ruler = ConversationDrawnView(.ruler)
        private let scrollView = UIScrollView()
        private let canvas = ConversationCanvasView(.cards)
        private let minimap = ConversationMinimapView()

        init() {
            super.init(frame: .zero)
            scrollView.delegate = self
            scrollView.contentInsetAdjustmentBehavior = .never
            scrollView.insertSubview(canvas, at: 0)
            minimap.isHidden = true
            for view in [scrollView, corner, headings, ruler, minimap] {
                addSubview(view)
            }
            canvas.isAccessibilityElement = true
            canvas.accessibilityLabel = "Conversations"
            minimap.accessibilityLabel = "Conversation overview"
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let geometry = controller.browser.geometry
            let ruler = geometry.ruler
            let heading = geometry.heading
            corner.frame = CGRect(x: 0, y: 0, width: ruler, height: heading)
            headings.frame = CGRect(x: ruler, y: 0, width: max(bounds.width - ruler, 0), height: heading)
            self.ruler.frame = CGRect(x: 0, y: heading, width: ruler, height: max(bounds.height - heading, 0))
            scrollView.frame = CGRect(x: ruler, y: heading, width: max(bounds.width - ruler, 0), height: max(bounds.height - heading, 0))
            canvas.frame = scrollView.bounds
            placeMinimap()
            controller.resized(to: viewport)
        }

        func setContentSize(_ size: ConversationSize) {
            scrollView.contentSize = CGSize(width: size.width, height: size.height)
        }

        func scroll(to scroll: ConversationScroll) {
            let offset = scrollView.contentOffset
            let size = scrollView.contentSize
            let page = scrollView.bounds.size
            let x = min(max(scroll.x ?? offset.x, 0), max(size.width - page.width, 0))
            let y = min(max(scroll.y, 0), max(size.height - page.height, 0))
            guard x != offset.x || y != offset.y else { return }
            scrollView.contentOffset = CGPoint(x: x, y: y)
        }

        private var viewport: ConversationFrame {
            let shown = scrollView.bounds
            return ConversationFrame(x: shown.minX, y: shown.minY, width: shown.width, height: shown.height)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            canvas.frame = scrollView.bounds
            controller.scrolled(to: viewport)
            guard scrollView.isDragging, scrollView.bounds.maxY < scrollView.contentSize.height - controller.browser.geometry.line else {
                return
            }
            controller.scrolledAway()
        }

        func redraw(_ parts: ConversationRedrawn) {
            if parts.contains(.cards) {
                canvas.redraw()
            }
            if parts.contains(.headings) {
                headings.redraw()
            }
            if parts.contains(.ruler) {
                ruler.redraw()
            }
            if parts.contains(.chrome) {
                corner.redraw()
                minimap.cards.redraw()
                setNeedsLayout()
            }
        }

        func restyle(minimapBackground: ConversationColor, accent: ConversationColor, border: ConversationColor) {
            minimap.restyle(background: minimapBackground, accent: accent, border: border)
        }

        func showMinimap(size: CGSize) {
            minimap.isHidden = false
            minimap.frame.size = size
            minimap.cards.redraw()
            placeMinimap()
        }

        func hideMinimap() {
            minimap.isHidden = true
        }

        func showMinimapViewport(_ frame: CGRect) {
            minimap.showViewport(frame)
        }

        private func placeMinimap() {
            let margin = ConversationMinimap.margin
            let area = scrollView.frame
            minimap.frame.origin = CGPoint(x: area.maxX - minimap.frame.width - margin, y: area.maxY - minimap.frame.height - margin)
        }
    }

    final class ConversationCanvasView: ConversationDrawnView, UIContextMenuInteractionDelegate {
        private var menuLocation = CGPoint.zero

        override init(_ part: ConversationPart) {
            super.init(part)
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
            doubleTap.numberOfTapsRequired = 2
            for recognizer in [tap, doubleTap, UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))] {
                addGestureRecognizer(recognizer)
            }
            addInteraction(UIContextMenuInteraction(delegate: self))
        }

        override var canBecomeFirstResponder: Bool {
            true
        }

        @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
            becomeFirstResponder()
            controller.pressCanvas(at: recognizer.location(in: self), clicks: .single)
            describeFocus()
        }

        @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
            controller.pressCanvas(at: recognizer.location(in: self), clicks: .double)
        }

        @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
            switch recognizer.state {
            case .began, .changed: controller.hoverCanvas(at: recognizer.location(in: self))
            default: controller.hoverCanvas(at: nil)
            }
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint)
            -> UIContextMenuConfiguration?
        {
            let items = controller.menuItems(at: location)
            describeFocus()
            guard !items.isEmpty else { return nil }
            menuLocation = location
            return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(eventItems: items) })
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
            highlightPreviewForItemWithIdentifier identifier: any NSCopying
        ) -> UITargetedPreview? {
            guard let frame = controller.frame(ofItemAt: menuLocation) else { return nil }
            let parameters = UIPreviewParameters()
            parameters.visiblePath = UIBezierPath(roundedRect: frame, cornerRadius: ConversationGeometry.cornerRadius)
            return UITargetedPreview(view: self, parameters: parameters)
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let handled = presses.contains { press in
                press.key.flatMap(Self.conversationKey).map { controller.press($0) == .handled } ?? false
            }
            guard handled else { return super.pressesBegan(presses, with: event) }
            describeFocus()
        }

        private func describeFocus() {
            accessibilityValue = controller.focusDescription
        }

        private static func conversationKey(of key: UIKey) -> ConversationKey? {
            switch key.keyCode {
            case .keyboardUpArrow: return .arrow(.up)
            case .keyboardDownArrow: return .arrow(.down)
            case .keyboardLeftArrow: return .arrow(.left)
            case .keyboardRightArrow: return .arrow(.right)
            case .keyboardReturnOrEnter, .keypadEnter: return .activate
            default: return nil
            }
        }
    }

    final class ConversationHeadingsView: ConversationDrawnView {
        override init(_ part: ConversationPart) {
            super.init(part)
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        }

        @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
            controller.pressHeading(at: recognizer.location(in: self).x)
        }

        @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
            switch recognizer.state {
            case .began, .changed: controller.hoverHeading(at: recognizer.location(in: self).x)
            default: controller.hoverHeading(at: nil)
            }
        }
    }

    final class ConversationMinimapView: UIView {
        let cards = ConversationDrawnView(.minimap)
        private let viewport = UIView()

        init() {
            super.init(frame: .zero)
            layer.cornerRadius = 6
            layer.borderWidth = 1
            layer.shadowOpacity = 0.18
            layer.shadowRadius = 2
            layer.shadowOffset = CGSize(width: 0, height: 1)
            viewport.layer.borderWidth = 1.5
            viewport.isUserInteractionEnabled = false
            cards.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cards.isUserInteractionEnabled = false
            addSubview(cards)
            addSubview(viewport)
            let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
            press.minimumPressDuration = 0
            addGestureRecognizer(press)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            cards.frame = bounds
        }

        func restyle(background: ConversationColor, accent: ConversationColor, border: ConversationColor) {
            layer.backgroundColor = background.cgColor
            layer.borderColor = border.cgColor
            viewport.layer.backgroundColor = accent.with(alpha: 0.18).cgColor
            viewport.layer.borderColor = accent.cgColor
        }

        func showViewport(_ frame: CGRect) {
            viewport.frame = frame
        }

        @objc private func pressed(_ recognizer: UILongPressGestureRecognizer) {
            cards.controller.panMinimap(to: recognizer.location(in: self), in: bounds.size)
        }
    }

#endif
