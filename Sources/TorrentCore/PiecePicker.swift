import Foundation

public struct PiecePicker: Sendable {
    public var verified: Bitfield
    public var requested: Bitfield
    public var priority: [Int: Int] = [:]
    public var cursor = 0
    public let wanted: Bitfield?

    public init(verified: Bitfield, wanted: Bitfield? = nil) {
        self.verified = verified
        self.wanted = wanted
        requested = Bitfield(count: verified.count)
    }

    public var pieceCount: Int { verified.count }

    public var wantedCount: Int { wanted?.setCount ?? pieceCount }

    public var wantedVerifiedIndices: [Int] {
        guard let wanted else { return verified.setIndices }
        return wanted.setIndices.filter { verified[$0] }
    }

    public var isSelectionComplete: Bool {
        guard let wanted else { return verified.allSet }
        return wanted.setIndices.allSatisfy { verified[$0] }
    }

    public mutating func nextPiece() -> Int? {
        nextPiece(available: { _ in true })
    }

    public mutating func nextPiece(available: (Int) -> Bool) -> Int? {
        guard pieceCount > 0 else { return nil }
        let prioritized = priority.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        for (piece, _) in prioritized where needsDownload(piece) && available(piece) {
            cursor = (piece + 1) % pieceCount
            return piece
        }
        for offset in 0..<pieceCount {
            let index = (cursor + offset) % pieceCount
            if needsDownload(index) && wanted?[index] != false && available(index) {
                cursor = (index + 1) % pieceCount
                return index
            }
        }
        return nil
    }

    public mutating func setPriority(_ piece: Int, level: Int) {
        guard !verified[piece] else { return }
        priority[piece] = max(priority[piece] ?? 0, level)
    }

    public mutating func replacePriorities(with pieces: Range<Int>, level: Int) {
        priority.removeAll(keepingCapacity: true)
        for piece in pieces where !verified[piece] {
            priority[piece] = level
        }
    }

    public mutating func markRequested(_ piece: Int) {
        requested[piece] = true
    }

    public mutating func markVerified(_ piece: Int) {
        verified[piece] = true
        requested[piece] = false
        priority.removeValue(forKey: piece)
    }

    public mutating func clearRequested(_ piece: Int) {
        requested[piece] = false
    }

    private func needsDownload(_ piece: Int) -> Bool {
        !verified[piece] && !requested[piece]
    }
}
