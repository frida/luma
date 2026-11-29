import Foundation
import Frida

@MainActor
final class StreamFramer {
    typealias ModuleProvider = @MainActor (PatternPlacement) async -> PatternModule?

    private let module: ModuleProvider
    private var walks: [RuntimeEvent.Traffic.Direction: FrameWalk] = [:]

    init(module: @escaping ModuleProvider) {
        self.module = module
    }

    func frame(_ event: RuntimeEvent) async -> RuntimeEvent {
        guard let traffic = event.traffic else { return event }
        switch traffic.kind {
        case .sent, .received:
            return await frame(event, carrying: traffic)
        case .opened:
            return event
        case .closed:
            walks[RuntimeEvent.Traffic.Direction(streamID: traffic.streamID, kind: .sent)] = nil
            walks[RuntimeEvent.Traffic.Direction(streamID: traffic.streamID, kind: .received)] = nil
            return event
        }
    }

    private func frame(_ event: RuntimeEvent, carrying traffic: RuntimeEvent.Traffic) async -> RuntimeEvent {
        let direction = traffic.direction
        switch traffic.framing {
        case .frames(let frames):
            walks[direction] = await module(frames).map {
                FrameWalk(frames: frames, module: $0, firstFrameAt: traffic.position + frames.offset, seenUpTo: traffic.position)
            }
        case .ended:
            walks[direction] = nil
        case nil:
            break
        }
        guard var walk = walks[direction] else { return event }
        let chunk = await walk.take(event.data ?? [], at: traffic.position)
        walks[direction] = chunk.isInSync ? walk : nil
        var framed = event
        framed.placements += chunk.frameOffsets.map {
            PatternPlacement(sourceID: walk.frames.sourceID, typeName: walk.frames.typeName, offset: $0)
        }
        framed.traffic?.continuation = chunk.continuation
        return framed
    }
}

struct FrameWalk: Sendable {
    let frames: PatternPlacement
    private let module: PatternModule
    private var frameStart: Int
    private var frameEnd: Int?
    private var held: [UInt8] = []
    private var seenEnd: Int

    init(frames: PatternPlacement, module: PatternModule, firstFrameAt frameStart: Int, seenUpTo seenEnd: Int) {
        self.frames = frames
        self.module = module
        self.frameStart = frameStart
        self.seenEnd = seenEnd
    }

    struct Chunk {
        var frameOffsets: [Int] = []
        var continuation: RuntimeEvent.Traffic.Continuation?
        var isInSync = true
    }

    mutating func take(_ bytes: [UInt8], at position: Int) async -> Chunk {
        guard position <= frameEnd ?? max(frameStart, seenEnd) else { return Chunk(isInSync: false) }
        let end = position + bytes.count
        seenEnd = end
        var chunk = Chunk()
        if frameStart < position {
            guard await finishFrame(with: bytes, at: position, into: &chunk) else { return chunk }
        }
        while frameStart < end {
            let offset = frameStart - position
            let rest = Array(bytes[offset...])
            switch await measure(rest) {
            case .sized(let size):
                chunk.frameOffsets.append(offset)
                guard frameStart + size <= end else {
                    frameEnd = frameStart + size
                    return chunk
                }
                frameStart += size
            case .short:
                chunk.frameOffsets.append(offset)
                held = rest
                return chunk
            case .malformed:
                chunk.isInSync = false
                return chunk
            }
        }
        return chunk
    }

    private mutating func finishFrame(with bytes: [UInt8], at position: Int, into chunk: inout Chunk) async -> Bool {
        let end = position + bytes.count
        if frameEnd == nil {
            held += bytes
            switch await measure(held) {
            case .sized(let size):
                frameEnd = frameStart + size
            case .short:
                break
            case .malformed:
                chunk.isInSync = false
                return false
            }
        }
        let continued = min(frameEnd ?? end, end) - position
        if continued > 0 {
            chunk.continuation = RuntimeEvent.Traffic.Continuation(frameStart: frameStart, length: continued)
        }
        guard let frameEnd, frameEnd <= end else { return false }
        frameStart = frameEnd
        self.frameEnd = nil
        held = []
        return true
    }

    private enum Measure {
        case sized(Int)
        case short
        case malformed
    }

    private func measure(_ data: [UInt8]) async -> Measure {
        guard let value = try? await module.measure(typeName: frames.typeName, data: data, address: 0), value.status != .failed else {
            return .malformed
        }
        if value.size > 0 {
            return .sized(Int(value.size))
        }
        return value.status == .truncated ? .short : .malformed
    }
}
