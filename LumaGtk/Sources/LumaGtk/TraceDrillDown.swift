import Adw
import Foundation
import Gtk

@MainActor
final class TraceDrillDown<Row> {
    let button = MenuButton()

    var onShow: () -> Void = {}
    var onQueryChanged: (String) -> Void = { _ in }
    var onActivate: (Row) -> Void = { _ in }

    private let titleLabel = Label(str: "")
    private let popover = Popover()
    private let header = Box(orientation: .horizontal, spacing: 8)
    private let search = SearchEntry()
    private let pages = Stack()
    private let rowModel = StringList(strings: nil)
    private let makeRow: @MainActor (Row) -> Widget
    private var rows: [Row] = []

    private enum Page: String {
        case loading
        case empty
        case list
    }

    init(tooltip: String, placeholder: String, emptyMessage: String, makeRow: @escaping @MainActor (Row) -> Widget) {
        self.makeRow = makeRow

        titleLabel.add(cssClass: "caption")
        button.set(child: titleLabel)
        button.hasFrame = false
        button.add(cssClass: "luma-drill-down")
        button.tooltipText = tooltip
        button.set(popover: popover)

        search.placeholderText = placeholder
        search.hexpand = true
        header.marginStart = 8
        header.marginEnd = 8
        header.marginTop = 8
        header.marginBottom = 8
        header.append(child: search)

        _ = pages.addNamed(child: Adw.Spinner(), name: Page.loading.rawValue)
        _ = pages.addNamed(child: makeEmptyLabel(emptyMessage), name: Page.empty.rawValue)
        _ = pages.addNamed(child: makeList(), name: Page.list.rawValue)
        pages.vexpand = true

        let column = Box(orientation: .vertical, spacing: 0)
        column.setSizeRequest(width: 520, height: 420)
        column.append(child: header)
        column.append(child: Separator(orientation: .horizontal))
        column.append(child: pages)
        popover.set(child: column)

        popover.onShow { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.search.text = ""
                _ = self.search.grabFocus()
                self.onShow()
            }
        }
        search.onSearchChanged { [weak self] entry in
            MainActor.assumeIsolated {
                self?.onQueryChanged(entry.text.trimmingCharacters(in: .whitespaces))
            }
        }
    }

    func setTitle(_ title: String) {
        titleLabel.label = title
    }

    func addHeaderControl(_ control: Widget) {
        header.append(child: control)
    }

    func showLoading() {
        pages.visibleChildName = Page.loading.rawValue
    }

    func show(_ newRows: [Row]) {
        rows = newRows
        "".withCString { blank in
            let additions = [UnsafePointer<CChar>?](repeating: blank, count: rows.count) + [nil]
            additions.withUnsafeBufferPointer {
                rowModel.splice(position: 0, nRemovals: rowModel.nItems, additions: $0.baseAddress)
            }
        }
        pages.visibleChildName = (rows.isEmpty ? Page.empty : Page.list).rawValue
    }

    func dismiss() {
        popover.popdown()
    }

    private func makeEmptyLabel(_ message: String) -> Label {
        let label = Label(str: message)
        label.add(cssClass: "dim-label")
        return label
    }

    private func makeList() -> ScrolledWindow {
        let factory = SignalListItemFactory()
        factory.onBind { [weak self] _, object in
            MainActor.assumeIsolated {
                guard let self else { return }
                let item = ListItemRef(raw: object.ptr)
                item.set(child: self.makeRow(self.rows[Int(item.position)]))
            }
        }
        let list = ListView(model: NoSelection(model: rowModel), factory: factory)
        list.singleClickActivate = true
        list.add(cssClass: "navigation-sidebar")
        list.onActivate { [weak self] _, position in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onActivate(self.rows[Int(position)])
            }
        }

        let scroll = ScrolledWindow()
        scroll.hasFrame = false
        scroll.set(child: list)
        return scroll
    }
}
