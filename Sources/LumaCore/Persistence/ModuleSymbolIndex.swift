import Foundation
import GRDB

final class ModuleSymbolIndex {
    private let db: Database
    private let sessionID: UUID
    private var functionMaps: [String: FunctionMap] = [:]

    init(db: Database, sessionID: UUID) {
        self.db = db
        self.sessionID = sessionID
    }

    func enclosingSymbol(modulePath: String, offset: UInt64) -> (offset: UInt64, name: String)? {
        let statement = try? db.cachedStatement(
            sql: """
                SELECT offset, name FROM module_symbol
                WHERE session_id = ? AND module_path = ? AND offset <= ?
                ORDER BY offset DESC LIMIT 1
                """
        )
        guard let statement,
            let row = try? Row.fetchOne(statement, arguments: [sessionID, modulePath, Int64(bitPattern: offset)])
        else { return nil }
        return (UInt64(bitPattern: row[0] as Int64), row[1])
    }

    func enclosingFunction(modulePath: String, offset: UInt64) -> (functionOffset: UInt64, name: String?)? {
        functionMap(modulePath: modulePath).enclosingFunction(offset: offset)
    }

    private func functionMap(modulePath: String) -> FunctionMap {
        if let known = functionMaps[modulePath] { return known }
        let loaded = loadFunctionMap(modulePath: modulePath)
        functionMaps[modulePath] = loaded
        return loaded
    }

    private func loadFunctionMap(modulePath: String) -> FunctionMap {
        let arguments: StatementArguments = [sessionID, modulePath]
        let blocks =
            (try? Row.fetchAll(
                db,
                sql: """
                    SELECT offset, size, function_offset FROM module_analysis_block
                    WHERE session_id = ? AND module_path = ?
                    ORDER BY offset, rowid
                    """,
                arguments: arguments
            )) ?? []
        let functions =
            (try? Row.fetchAll(
                db,
                sql: "SELECT offset, name FROM module_analysis_function WHERE session_id = ? AND module_path = ?",
                arguments: arguments
            )) ?? []
        return FunctionMap(
            blocks: blocks.map { FunctionMap.Block(offset: $0[0], size: $0[1], functionOffset: $0[2]) },
            namesByOffset: Dictionary(uniqueKeysWithValues: functions.map { ($0[0] as Int64, $0[1] as String?) })
        )
    }
}

private struct FunctionMap {
    private let blocks: [Block]
    private let furthestEnds: [Int64]
    private let namesByOffset: [Int64: String?]

    struct Block {
        let offset: Int64
        let size: Int64
        let functionOffset: Int64
    }

    init(blocks: [Block], namesByOffset: [Int64: String?]) {
        self.blocks = blocks
        var furthest = Int64.min
        furthestEnds = blocks.map { block in
            furthest = max(furthest, block.offset + block.size)
            return furthest
        }
        self.namesByOffset = namesByOffset
    }

    func enclosingFunction(offset: UInt64) -> (functionOffset: UInt64, name: String?)? {
        let key = Int64(bitPattern: offset)
        let index = firstIndex(endingBeyond: key)
        guard index < blocks.count, blocks[index].offset <= key else { return nil }
        let functionOffset = blocks[index].functionOffset
        return (UInt64(bitPattern: functionOffset), namesByOffset[functionOffset] ?? nil)
    }

    private func firstIndex(endingBeyond key: Int64) -> Int {
        var low = 0
        var high = furthestEnds.count
        while low < high {
            let mid = (low + high) / 2
            if furthestEnds[mid] > key {
                high = mid
            } else {
                low = mid + 1
            }
        }
        return low
    }
}
