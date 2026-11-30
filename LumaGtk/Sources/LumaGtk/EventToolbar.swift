import Adw
import CGtk
import Foundation
import Gtk
import LumaCore

@MainActor
final class EventToolbar {
    let widget = Adw.BreakpointBin()

    private let row = Box(orientation: .horizontal, spacing: EventToolbar.spacing)
    private let leading = Box(orientation: .horizontal, spacing: EventToolbar.spacing)
    private let trailing = Box(orientation: .horizontal, spacing: EventToolbar.spacing)
    private let modeToggles: Adw.ToggleGroup
    private let sourceFilter: MenuButton
    private let processFilter: MenuButton
    private let showHidden: Button
    private let search: Entry
    private let status: Box
    private let pause: ToggleButton
    private let overflow: MenuButton
    private let overflowBox: Box
    private let collapse: Button
    private let searchButton = Button()
    private let doneButton = Button(label: "Done")
    private let foldSeparator = Separator(orientation: .horizontal)
    private let labelProbe = Label(str: "")
    private var source = FilterPresentation(label: "All Sources", icon: "funnel-symbolic", state: .inactive)
    private var process = FilterPresentation(label: "All Processes", icon: "cpu-symbolic", state: .inactive)
    private var density = EventToolbarDensity.full
    private var searchState = SearchState.collapsed
    private var densities: [UnsafeMutableRawPointer: EventToolbarDensity] = [:]
    private var breakpoints: [Adw.Breakpoint] = []
    private var menuButtonChrome = 0.0

    private struct FilterPresentation {
        var label: String
        let icon: String
        var state: FilterState
    }

    enum FilterState {
        case active
        case inactive
    }

    private enum SearchState {
        case collapsed
        case expanded
    }

    init(
        modeToggles: Adw.ToggleGroup, sourceFilter: MenuButton, processFilter: MenuButton, showHidden: Button, search: Entry, status: Box,
        pause: ToggleButton, overflow: MenuButton, overflowBox: Box, collapse: Button
    ) {
        self.modeToggles = modeToggles
        self.sourceFilter = sourceFilter
        self.processFilter = processFilter
        self.showHidden = showHidden
        self.search = search
        self.status = status
        self.pause = pause
        self.overflow = overflow
        self.overflowBox = overflowBox
        self.collapse = collapse

        searchButton.set(iconName: "system-search-symbolic")
        searchButton.add(cssClass: "flat")
        searchButton.tooltipText = "Search events"
        searchButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.expandSearch(.expanded) }
        }
        doneButton.add(cssClass: "flat")
        doneButton.onClicked { [weak self] _ in
            MainActor.assumeIsolated { self?.expandSearch(.collapsed) }
        }

        for child in [modeToggles, sourceFilter, processFilter, showHidden] as [WidgetProtocol] {
            leading.append(child: child)
        }
        trailing.hexpand = true
        trailing.halign = .end
        for child in [search, searchButton, doneButton, status, pause, overflow, collapse] as [WidgetProtocol] {
            trailing.append(child: child)
        }
        row.append(child: leading)
        row.append(child: trailing)
        row.marginStart = Int(Self.margin)
        row.marginEnd = Int(Self.margin)
        row.marginTop = 4
        row.marginBottom = 4
        widget.set(child: WidgetRef(row))
        widget.setSizeRequest(width: Self.minimumWidth, height: Int(height(of: row)))
        widget.onNotifyCurrentBreakpoint { [weak self] bin, _ in
            MainActor.assumeIsolated { self?.follow(bin.currentBreakpoint) }
        }

        menuButtonChrome = natural(sourceFilter) - labelWidth(of: source.label)
        apply()
        refresh()
    }

    func show(sourceFilter label: String, _ state: FilterState) {
        source.label = label
        source.state = state
        apply()
        refresh()
    }

    func show(processFilter label: String, _ state: FilterState) {
        process.label = label
        process.state = state
        apply()
        refresh()
    }

    func refresh() {
        for breakpoint in breakpoints {
            widget.remove(breakpoint: breakpoint)
        }
        densities.removeAll()
        breakpoints = EventToolbarDensity.breakpoints(rowWidth: rowWidth).map { step in
            let breakpoint = Adw.Breakpoint(condition: Adw.BreakpointCondition.parse(str: "max-width: \(Int(step.maxWidth))px"))
            densities[breakpoint.ptr] = step.density
            widget.add(breakpoint: breakpoint)
            return breakpoint
        }
    }

    private static let spacing = 6
    private static let margin = 12.0
    private static let minimumWidth = 200
    private static let searchWidth = 200.0

    private func follow(_ breakpoint: Adw.BreakpointRef?) {
        density = breakpoint.flatMap { densities[$0.ptr] } ?? .full
        apply()
    }

    private func expandSearch(_ state: SearchState) {
        searchState = state
        apply()
        if state == .expanded {
            _ = search.grabFocus()
        }
    }

    private func apply() {
        place(filtersIn: density.filters)
        present(sourceFilter, source, as: density.filters)
        present(processFilter, process, as: density.filters)
        let isExpanded = density.search == .button && searchState == .expanded
        leading.visible = !isExpanded
        search.visible = density.search == .field || isExpanded
        search.hexpand = isExpanded
        searchButton.visible = density.search == .button && !isExpanded
        doneButton.visible = isExpanded
        status.visible = density.status == .shown && !isExpanded
        for control in [pause, overflow] as [WidgetProtocol] {
            control.visible = !isExpanded
        }
        let anyActive = source.state == .active || process.state == .active
        mark(overflow, density.filters == .folded && anyActive ? .active : .inactive)
    }

    private func place(filtersIn filters: EventToolbarFilters) {
        let target: Box = filters == .folded ? overflowBox : leading
        guard sourceFilter.parent?.ptr != target.ptr else { return }
        for button in [processFilter, sourceFilter] {
            if let parent = button.parent {
                BoxRef(raw: parent.ptr).remove(child: button)
            }
        }
        switch filters {
        case .folded:
            overflowBox.prepend(child: foldSeparator)
            overflowBox.prepend(child: processFilter)
            overflowBox.prepend(child: sourceFilter)
        case .labeled, .icons:
            overflowBox.remove(child: foldSeparator)
            leading.insertChildAfter(child: sourceFilter, sibling: modeToggles)
            leading.insertChildAfter(child: processFilter, sibling: sourceFilter)
        }
    }

    private func present(_ button: MenuButton, _ presentation: FilterPresentation, as filters: EventToolbarFilters) {
        switch filters {
        case .labeled, .folded:
            button.label = presentation.label
            button.tooltipText = nil
            mark(button, .inactive)
        case .icons:
            button.set(iconName: presentation.icon)
            button.tooltipText = presentation.label
            mark(button, presentation.state)
        }
    }

    private func mark(_ widget: WidgetProtocol, _ state: FilterState) {
        switch state {
        case .active: widget.add(cssClass: "luma-filter-active")
        case .inactive: widget.remove(cssClass: "luma-filter-active")
        }
    }

    private func rowWidth(_ density: EventToolbarDensity) -> Double {
        let icon = natural(searchButton)
        var leadingWidths = [natural(modeToggles)]
        switch density.filters {
        case .labeled:
            leadingWidths += [menuButtonChrome + labelWidth(of: source.label)]
            if processFilter.visible {
                leadingWidths += [menuButtonChrome + labelWidth(of: process.label)]
            }
        case .icons:
            leadingWidths += processFilter.visible ? [icon, icon] : [icon]
        case .folded:
            break
        }
        if showHidden.visible {
            leadingWidths += [natural(showHidden)]
        }
        var trailingWidths = [density.search == .field ? Self.searchWidth : icon, natural(pause), natural(overflow)]
        if density.status == .shown {
            trailingWidths += [natural(status)]
        }
        if collapse.visible {
            trailingWidths += [natural(collapse)]
        }
        let widths = leadingWidths + trailingWidths
        return 2 * Self.margin + widths.reduce(0, +) + Double(Self.spacing * (widths.count - 1))
    }

    private func labelWidth(of text: String) -> Double {
        labelProbe.setText(str: text)
        return natural(labelProbe)
    }

    private func natural(_ widget: WidgetProtocol) -> Double {
        var natural: gint = 0
        widget.measure(orientation: .horizontal, for: -1, natural: &natural)
        return Double(natural)
    }

    private func height(of widget: WidgetProtocol) -> Double {
        var natural: gint = 0
        widget.measure(orientation: .vertical, for: -1, natural: &natural)
        return Double(natural)
    }
}
