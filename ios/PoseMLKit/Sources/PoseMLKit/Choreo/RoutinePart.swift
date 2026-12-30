// A routine cut into parts that are worth dancing on their own.

import Foundation

public struct RoutinePart: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case full, firstHalf, secondHalf, bigFinish }
    public let kind: Kind
    /// Positions in the routine's `moves`. Never empty.
    public let moves: Range<Int>
    public var id: Kind { kind }

    static let finish = 12
}

extension Choreography {
    /// The whole routine, then its halves and its last dozen moves where it's long enough for
    /// them to differ. The halves meet on an eight-count.
    public var parts: [RoutinePart] {
        let n = moves.count
        guard n > 0 else { return [] }
        var out = [RoutinePart(kind: .full, moves: 0..<n)]
        // Eight-counts are counted from the first move, on the beat grid: there may be gaps.
        let beat = moves.map { m in beats.beats.firstIndex { $0 >= m.start - 0.01 } ?? 0 }
        let whole = moves.indices.filter { $0 >= 4 && n - $0 >= 4 && (beat[$0] - beat[0]) % 8 == 0 }
        guard let mid = whole.min(by: { abs(2 * $0 - n) < abs(2 * $1 - n) }) ?? (n >= 8 ? n / 2 : nil) else { return out }
        out += [RoutinePart(kind: .firstHalf, moves: 0..<mid), RoutinePart(kind: .secondHalf, moves: mid..<n)]
        if n - RoutinePart.finish > mid { out.append(RoutinePart(kind: .bigFinish, moves: (n - RoutinePart.finish)..<n)) }
        return out
    }
}
