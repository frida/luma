extension String {
    var compactSymbolName: String {
        var compacted = ""
        var remaining = withoutModulePrefix[...]
        while let open = remaining.firstIndex(of: "(") {
            compacted += remaining[..<open]
            guard let close = remaining.matchingParenthesis(of: open) else {
                return compacted + remaining[open...]
            }
            let parameters = remaining[remaining.index(after: open)..<close]
            compacted += parameters.isEmpty ? "()" : "(\u{2026})"
            remaining = remaining[remaining.index(after: close)...]
        }
        return compacted + remaining
    }

    var moduleName: Substring? {
        moduleSeparator.map { self[..<$0] }
    }

    private var withoutModulePrefix: Substring {
        guard let bang = moduleSeparator else { return self[...] }
        return self[index(after: bang)...]
    }

    private var moduleSeparator: Index? {
        guard let bang = firstIndex(of: "!"), firstIndex(of: "(").map({ bang < $0 }) ?? true else { return nil }
        return bang
    }
}

private extension Substring {
    func matchingParenthesis(of open: Index) -> Index? {
        var depth = 0
        for index in indices[open...] {
            switch self[index] {
            case "(": depth += 1
            case ")":
                depth -= 1
                if depth == 0 { return index }
            default: break
            }
        }
        return nil
    }
}
