import LumaCore
import SwiftUI
import SwiftyPharo

/// A page of Smalltalk snippets, opening what they produce in the pane beside
/// them. The snippets and their last results are kept with the project.
struct PharoPlaygroundView: View {
    let engine: Engine

    @State private var snippets: [PharoPlaygroundSnippet] = []
    @State private var inspected: UUID?
    @State private var centers: [UUID: CGFloat] = [:]
    @State private var failure: String?
    @State private var isReady = false
    @State private var focused: UUID?
    @State private var results: [UUID: PharoObject] = [:]
    @State private var captured: PharoSnapshot?
    @State private var columnPath = PharoColumnPath(includesPage: true)
    @State private var pageWidth: CGFloat = 420
    @State private var resizingFrom: CGFloat?
    @State private var isPageMaximized = false
    @State private var isPagePointedAt = false
    @State private var errors: [UUID: PharoEvaluationError] = [:]
    @State private var printStrings: [UUID: String] = [:]
    @State private var evaluating: Set<UUID> = []
    @State private var hoveredSnippet: UUID?
    @State private var draggingSnippet: UUID?

    private let runtime = PharoRuntime.shared

    var body: some View {
        Group {
            if snippets.isEmpty {
                PharoPlaygroundEmptyState(onAddSnippet: addSnippet)
            } else {
                workspace
            }
        }
        .coordinateSpace(name: pharoPageSpace)
        .background(.pharoGutter)
        .pharoMaximizedPane(runtime: runtime, path: columnPath, onCloseAll: columnPath.clear)
        .overlay { if isPageMaximized { maximizedPage } }
        .environment(\.engine, engine)
        .environment(\.pharoChatOrigin, chatOrigin)
        .task { await start() }
        .onAppear {
            snippets = engine.pharoSnippets
            pageWidth = LumaAppState.shared.pharoPageWidth.map { CGFloat($0) } ?? 420
            isPageMaximized = LumaAppState.shared.pharoPageMaximized
        }
        .onChange(of: snippets) { engine.setPharoSnippets(snippets) }
        .onChange(of: isPageMaximized) { LumaAppState.shared.pharoPageMaximized = isPageMaximized }
    }

    private var chatOrigin: PharoChatOrigin? {
        guard let inspected, let snippet = snippets.first(where: { $0.id == inspected }) else { return nil }
        return PharoChatOrigin(origin: .snippet(snippetID: inspected), label: "a Playground snippet", source: snippet.source)
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            // The strip stands over the whole page, snippets included, rather
            // than over the columns alone.
            PharoOverviewStrip(path: columnPath, pageName: "Snippets")
            Divider()

            // The columns are given the height they are scrolled in rather than
            // taking the height they would like: a page taller than the window
            // scrolls within its own column, where left to grow it lifts the row
            // -- and with it the whole window's content -- off the top.
            GeometryReader { scroller in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        Group {
                            // The maximized overlay holds the live page; a second copy
                            // here would run the snippet editors twice over.
                            if isPageMaximized {
                                Color.clear
                            } else {
                                page
                            }
                        }
                        .frame(width: min(pageWidth, scroller.size.width - 2 * pharoColumnMargin))
                        .pharoPane()
                        .overlay(alignment: .trailing) { pageResizeHandle }
                        .overlay(alignment: .topTrailing) { if !isPageMaximized { pageMenuButton } }
                        .onHover { isPagePointedAt = $0 }
                        .pharoColumnExtent(PharoColumnPath.pageID, in: columnPath)
                        .id(PharoColumnPath.pageID)

                        inspectionSide(fitting: scroller.size.width)
                    }
                    .frame(height: scroller.size.height - 2 * pharoColumnMargin)
                    .coordinateSpace(.named(PharoColumnPath.coordinateSpace))
                    .scrollTargetLayout()
                }
                // A margin rather than padding, so that scrolling something to the
                // leading edge leaves the same gap before it that it had at rest.
                .contentMargins(pharoColumnMargin, for: .scrollContent)
                .pharoColumnScrolling(columnPath)
            }
        }
    }


    /// The columns ride in the page's own scroller, so the playground lays out
    /// the arrow into them and the columns themselves rather than handing both
    /// to a pane that would scroll on its own.
    @ViewBuilder
    private func inspectionSide(fitting available: CGFloat) -> some View {
        let columnWidth = pharoColumnWidth(fitting: available)

        if !columnPath.objects.isEmpty {
            if !columnPath.isFirstColumnCollapsed {
                PharoPointingArrow(pointsFrom: inspected.flatMap { centers[$0] })
            }
            pharoColumns(runtime: runtime, path: columnPath, width: columnWidth, onCloseAll: columnPath.clear)
        } else if let captured {
            PharoPointingArrow(pointsFrom: inspected.flatMap { centers[$0] })
            PharoSnapshotView(snapshot: captured)
                .frame(width: columnWidth)
                .pharoPane()
        }
    }


    /// The page is a pane too: it maximizes over the whole playground, though
    /// unlike a column it cannot be collapsed or closed, the way GT holds its
    /// first pane in place.
    private var pageMenuButton: some View {
        PharoPaneMenuButton(
            isRevealed: isPagePointedAt,
            canClose: false,
            actions: PharoPaneActions(canMaximize: true, onMaximize: { isPageMaximized = true }),
            onClose: {},
            onUpdate: {})
            .padding(6)
    }

    private var maximizedPage: some View {
        page
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .pharoPane()
            .overlay(alignment: .topLeading) { pageRestoreButton }
            .overlay(alignment: .topTrailing) { pageMaximizedMenuButton }
            .padding(8)
            .background(.pharoGutter)
    }

    private var pageRestoreButton: some View {
        Button(action: { isPageMaximized = false }) {
            PharoRoundIcon(systemName: "arrow.down.right.and.arrow.up.left")
        }
        .buttonStyle(.plain)
        .platformPointer(.link)
        .help("Restore pane")
        .padding(6)
    }

    private var pageMaximizedMenuButton: some View {
        PharoPaneMenuButton(
            isRevealed: true,
            canClose: false,
            actions: PharoPaneActions(),
            onClose: {},
            onUpdate: {})
            .padding(6)
    }

    /// The page keeps a width the reader sets by dragging its edge, the way a
    /// split's divider used to move it before the columns shared its scroller.
    private var pageResizeHandle: some View {
        Rectangle()
            .fill(.clear)
            .frame(width: 8)
            .contentShape(Rectangle())
            .platformPointer(.columnResize)
            .gesture(
                // Measured globally: the handle rides the page's edge, so a
                // local translation would shrink as the page grows under it.
                DragGesture(coordinateSpace: .global)
                    .onChanged { drag in
                        let base = resizingFrom ?? pageWidth
                        resizingFrom = base
                        pageWidth = min(max(base + drag.translation.width, 260), 900)
                    }
                    .onEnded { _ in
                        resizingFrom = nil
                        LumaAppState.shared.pharoPageWidth = pageWidth
                    })
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach($snippets) { $snippet in
                    let snippetID = snippet.id
                    PharoSnippetView(
                        id: snippet.id,
                        source: $snippet.source,
                        focused: $focused,
                        runtime: runtime,
                        open: { show($0, from: snippet.id) },
                        openResult: openResult(for: snippet),
                        evaluate: { Task { await run(snippet, .evaluate) } },
                        printIt: { Task { await run(snippet, .print) } },
                        evaluateAndInspect: { Task { await run(snippet, .inspect) } },
                        format: { Task { await format(snippet) } },
                        remove: { remove(snippet) },
                        error: errors[snippet.id],
                        printString: printStrings[snippet.id],
                        isEvaluating: evaluating.contains(snippet.id)
                    )
                    .onChange(of: snippet.source) { forget(snippetID) }
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named(pharoPageSpace)).midY
                    } action: { center in
                        centers[snippetID] = center
                    }
                    .contextMenu {
                        Button { moveUp(snippet) } label: { Label("Move Up", systemImage: "arrow.up") }
                        Button { moveDown(snippet) } label: { Label("Move Down", systemImage: "arrow.down") }
                        Button { duplicate(snippet) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                        Divider()
                        Button(role: .destructive) { remove(snippet) } label: { Label("Remove", systemImage: "trash") }
                    }
                    .background { moveShortcuts(for: snippet, id: snippetID) }
                    .overlay(alignment: .topTrailing) {
                        if hoveredSnippet == snippetID || draggingSnippet == snippetID {
                            dragHandle(snippetID)
                        }
                    }
                    .opacity(draggingSnippet == snippetID ? 0.75 : 1)
                    .onHover { hoveredSnippet = $0 ? snippetID : (hoveredSnippet == snippetID ? nil : hoveredSnippet) }
                }

                addSnippetButton

                if let failure {
                    PharoFailureView(message: failure)
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var addSnippetButton: some View {
        Button(action: addSnippet) {
            Label("Add Snippet", systemImage: "plus")
                .font(.callout)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .keyboardShortcut(.init("n"), modifiers: [.command, .option])
        .disabled(!isReady)
        .accessibilityIdentifier("pharo.playground.addSnippet")
    }

    private func moveShortcuts(for snippet: PharoPlaygroundSnippet, id: UUID) -> some View {
        Group {
            Button("Move Up") { moveUp(snippet) }
                .keyboardShortcut(focused == id ? KeyboardShortcut(.upArrow, modifiers: [.command, .option]) : nil)
            Button("Move Down") { moveDown(snippet) }
                .keyboardShortcut(focused == id ? KeyboardShortcut(.downArrow, modifiers: [.command, .option]) : nil)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func addSnippet() {
        let added = PharoPlaygroundSnippet(source: "")
        snippets.append(added)
        focused = added.id
    }

    private func start() async {
        guard !isReady else { return }

        do {
            try await runtime.startBundledImage(for: engine)
            isReady = true
        } catch {
            failure = error.localizedDescription
        }
    }

    private func run(_ snippet: PharoPlaygroundSnippet, _ mode: PharoRunMode) async {
        guard evaluating.insert(snippet.id).inserted else { return }
        defer { evaluating.remove(snippet.id) }
        do {
            let produced = try await runtime.evaluate(snippet.source, runningFor: snippet.id)
            results[snippet.id] = produced
            let snapshot = try await PharoSnapshot.capture(of: produced, using: runtime)
            keep(snapshot: snapshot, fuel: try? await runtime.serialize(produced), for: snippet.id)
            printStrings[snippet.id] = mode == .print ? produced.printString : nil
            if mode == .inspect { show(produced, from: snippet.id) }
            errors[snippet.id] = nil
        } catch {
            errors[snippet.id] = evaluationError(from: error)
            printStrings[snippet.id] = nil
        }
    }

    private func format(_ snippet: PharoPlaygroundSnippet) async {
        guard let formatted = try? await runtime.format(source: snippet.source),
              let index = snippets.firstIndex(where: { $0.id == snippet.id }),
              formatted != snippets[index].source
        else { return }
        snippets[index].source = formatted
    }

    private func evaluationError(from error: Error) -> PharoEvaluationError {
        PharoEvaluationError(
            message: error.localizedDescription,
            position: (error as? PharoRequestError)?.sourcePosition)
    }

    /// The dot leads to the result: the live object while the image holds it,
    /// the Fuel bytes brought back to a live one once a later session opens it,
    /// and the static capture when there is nothing to revive it from.
    private func openResult(for snippet: PharoPlaygroundSnippet) -> (() -> Void)? {
        guard results[snippet.id] != nil || snippet.resultFuel != nil || snippet.snapshot != nil else {
            return nil
        }
        return { Task { await reopen(snippet) } }
    }

    private func reopen(_ snippet: PharoPlaygroundSnippet) async {
        if let object = results[snippet.id] {
            return show(object, from: snippet.id)
        }
        if let fuel = snippet.resultFuel, isReady, let revived = try? await runtime.materialize(fuel) {
            results[snippet.id] = revived
            return show(revived, from: snippet.id)
        }
        if let snapshot = snippet.snapshot {
            showCaptured(snapshot, from: snippet.id)
        }
    }

    private func show(_ object: PharoObject, from snippet: UUID) {
        inspected = snippet
        captured = nil
        isPageMaximized = false
        columnPath.startOver(at: object)
    }

    private func showCaptured(_ snapshot: PharoSnapshot, from snippet: UUID) {
        inspected = snippet
        isPageMaximized = false
        columnPath.clear()
        captured = snapshot
    }

    private func keep(snapshot: PharoSnapshot, fuel: Data?, for snippet: UUID) {
        guard let index = snippets.firstIndex(where: { $0.id == snippet }) else { return }
        snippets[index].snapshot = snapshot
        snippets[index].resultFuel = fuel
    }

    private func forget(_ snippet: UUID) {
        results[snippet] = nil
        errors[snippet] = nil
        printStrings[snippet] = nil
        guard let index = snippets.firstIndex(where: { $0.id == snippet }) else { return }
        snippets[index].snapshot = nil
        snippets[index].resultFuel = nil
    }

    private func remove(_ snippet: PharoPlaygroundSnippet) {
        snippets.removeAll { $0.id == snippet.id }
    }

    private func dragHandle(_ id: UUID) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(6)
            .contentShape(Rectangle())
            .platformPointer(.grab)
            .gesture(
                DragGesture(coordinateSpace: .named(pharoPageSpace))
                    .onChanged { dragToReorder(id, to: $0.location.y) }
                    .onEnded { _ in draggingSnippet = nil })
            .help("Drag to reorder")
    }

    private func dragToReorder(_ id: UUID, to y: CGFloat) {
        draggingSnippet = id
        guard let index = snippets.firstIndex(where: { $0.id == id }) else { return }
        if index > 0, let above = centers[snippets[index - 1].id], y < above {
            withAnimation(.snappy) { snippets.swapAt(index, index - 1) }
        } else if index < snippets.count - 1, let below = centers[snippets[index + 1].id], y > below {
            withAnimation(.snappy) { snippets.swapAt(index, index + 1) }
        }
    }

    private func moveUp(_ snippet: PharoPlaygroundSnippet) {
        guard let index = snippets.firstIndex(where: { $0.id == snippet.id }), index > 0 else { return }
        snippets.swapAt(index, index - 1)
    }

    private func moveDown(_ snippet: PharoPlaygroundSnippet) {
        guard let index = snippets.firstIndex(where: { $0.id == snippet.id }), index < snippets.count - 1 else { return }
        snippets.swapAt(index, index + 1)
    }

    private func duplicate(_ snippet: PharoPlaygroundSnippet) {
        guard let index = snippets.firstIndex(where: { $0.id == snippet.id }) else { return }
        let copy = PharoPlaygroundSnippet(source: snippet.source)
        snippets.insert(copy, at: index + 1)
        focused = copy.id
    }
}

/// Greets an empty playground the way the notebook and the REPL greet their
/// own empty pages: what it is for, and a way to begin.
private struct PharoPlaygroundEmptyState: View {
    let onAddSnippet: () -> Void

    #if canImport(UIKit)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var isCompact: Bool { horizontalSizeClass == .compact }
    #else
    private var isCompact: Bool { false }
    #endif

    var body: some View {
        GeometryReader { geo in
            VStack {
                Spacer(minLength: 0)

                VStack(spacing: 24) {
                    VStack(spacing: 8) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)

                        Text("Playground")
                            .font(.title2.weight(.semibold))

                        Text("Slice, dice, and visualize your project's data with Pharo.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)

                    if !isCompact {
                        tips
                    }

                    Button(action: onAddSnippet) {
                        Label("New Snippet", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("pharo.playground.empty.addSnippet")
                }
                .padding(.horizontal, 24)

                Spacer(minLength: 0)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private var tips: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(tipLines.enumerated()), id: \.offset) { index, text in
                tip(number: index + 1, text: text)
            }
        }
        .font(.callout)
    }

    private var tipLines: [String] {
        [
            "Write an expression and run it to inspect what it makes; double-click a row to drill in.",
            "Paint graphs and charts, or script your own views of the result.",
            "Reach the project with LumaProject sessions; a session answers its modules, threads and functions.",
        ]
    }

    private func tip(number: Int, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .trailing)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
