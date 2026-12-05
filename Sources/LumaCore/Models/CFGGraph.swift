import Foundation

public struct CFGGraph {
    public struct NodeKey: Hashable, Sendable {
        public let address: UInt64
        public let section: Int
    }

    public struct Point2D: Sendable, Hashable {
        public var x: Double
        public var y: Double

        public static let zero = Point2D(x: 0, y: 0)

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    public static func nodeKey(address: UInt64, section: Int) -> NodeKey {
        NodeKey(address: address, section: section)
    }

    public struct Node {
        public let key: NodeKey
        public let address: UInt64
        public let name: String
        public let size: Int
        public let visitCount: Int
        public let section: Int
        public var position: Point2D = .zero
        public var layer: Int = 0

        public init(key: NodeKey, address: UInt64, name: String, size: Int, visitCount: Int, section: Int) {
            self.key = key
            self.address = address
            self.name = name
            self.size = size
            self.visitCount = visitCount
            self.section = section
        }
    }

    public struct Edge {
        public let from: NodeKey
        public let to: NodeKey
        public let count: Int

        public init(from: NodeKey, to: NodeKey, count: Int) {
            self.from = from
            self.to = to
            self.count = count
        }
    }

    public var nodes: [NodeKey: Node]
    public var edges: [Edge]
    public var entryKey: NodeKey

    public init(nodes: [NodeKey: Node], edges: [Edge], entryKey: NodeKey) {
        self.nodes = nodes
        self.edges = edges
        self.entryKey = entryKey
    }

    public static var empty: CFGGraph {
        CFGGraph(nodes: [:], edges: [], entryKey: nodeKey(address: 0, section: 0))
    }

    // MARK: - Layout

    public static let defaultNodeWidth: Double = 360

    public mutating func layout() {
        assignLayers()
        assignPositions()
    }

    private mutating func assignLayers() {
        var adjacency: [NodeKey: [NodeKey]] = [:]
        for edge in edges {
            adjacency[edge.from, default: []].append(edge.to)
        }

        struct EdgePair: Hashable { let from: NodeKey; let to: NodeKey }
        var backEdges = Set<EdgePair>()
        var visited = Set<NodeKey>()
        var onStack = Set<NodeKey>()

        func dfs(start: NodeKey) {
            var stack: [(node: NodeKey, neighborIdx: Int)] = [(start, 0)]
            visited.insert(start)
            onStack.insert(start)

            while !stack.isEmpty {
                let (node, idx) = stack.last!
                let neighbors = adjacency[node] ?? []

                if idx < neighbors.count {
                    stack[stack.count - 1].neighborIdx = idx + 1
                    let neighbor = neighbors[idx]
                    if onStack.contains(neighbor) {
                        backEdges.insert(EdgePair(from: node, to: neighbor))
                    } else if !visited.contains(neighbor) {
                        visited.insert(neighbor)
                        onStack.insert(neighbor)
                        stack.append((neighbor, 0))
                    }
                } else {
                    onStack.remove(node)
                    stack.removeLast()
                }
            }
        }

        dfs(start: entryKey)
        for key in nodes.keys where !visited.contains(key) {
            dfs(start: key)
        }

        for key in nodes.keys {
            nodes[key]?.layer = 0
        }

        var changed = true
        while changed {
            changed = false
            for (from, targets) in adjacency {
                guard let fromLayer = nodes[from]?.layer else { continue }
                for to in targets {
                    if backEdges.contains(EdgePair(from: from, to: to)) { continue }
                    guard let toLayer = nodes[to]?.layer else { continue }
                    if fromLayer + 1 > toLayer {
                        nodes[to]?.layer = fromLayer + 1
                        changed = true
                    }
                }
            }
        }
    }

    public mutating func assignPositions(nodeWidth: Double = defaultNodeWidth, nodeHeights: ((NodeKey) -> Double)? = nil) {
        let hSpacing: Double = 40
        let vSpacing: Double = 20
        let sectionGap: Double = 80

        var sectionNodes: [Int: [Int: [NodeKey]]] = [:]
        for (key, node) in nodes {
            sectionNodes[node.section, default: [:]][node.layer, default: []].append(key)
        }

        var sectionWidths: [Int: Double] = [:]
        for (section, layers) in sectionNodes {
            var maxLayerWidth: Double = 0
            for (_, addrs) in layers {
                let w = Double(addrs.count) * (nodeWidth + hSpacing) - hSpacing
                maxLayerWidth = max(maxLayerWidth, w)
            }
            sectionWidths[section] = maxLayerWidth
        }

        let sortedSections = sectionNodes.keys.sorted()
        var sectionOffsets: [Int: Double] = [:]
        var xCursor: Double = 0
        for section in sortedSections {
            let w = sectionWidths[section] ?? 0
            sectionOffsets[section] = xCursor + w / 2
            xCursor += w + sectionGap
        }
        let totalWidth = xCursor - sectionGap
        let centerOffset = totalWidth / 2

        for section in sortedSections {
            let layers = sectionNodes[section]!
            let sectionCenterX = (sectionOffsets[section] ?? 0) - centerOffset

            var y: Double = 0
            for layer in layers.keys.sorted() {
                let addrs = layers[layer]!.sorted { $0.address < $1.address }
                let layerWidth = Double(addrs.count) * (nodeWidth + hSpacing) - hSpacing
                let startX = sectionCenterX - layerWidth / 2

                var maxHeight: Double = 0
                for addr in addrs {
                    maxHeight = max(maxHeight, nodeHeights?(addr) ?? 160)
                }

                for (i, addr) in addrs.enumerated() {
                    let x = startX + Double(i) * (nodeWidth + hSpacing) + nodeWidth / 2
                    nodes[addr]?.position = Point2D(x: x, y: y + maxHeight / 2)
                }

                y += maxHeight + vSpacing
            }
        }
    }
}
