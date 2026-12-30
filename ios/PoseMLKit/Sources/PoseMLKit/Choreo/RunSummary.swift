// What the results screen says about a performance beyond the score: the best streak, the
// moments worth watching again, the moves worth practising, and the player's timing.

import Foundation

public struct RunSummary: Sendable, Equatable {
    public enum Timing: Sendable, Equatable { case on, late, early }

    /// The longest run of Good or better, and the moves it covers.
    public private(set) var streak: [Int] = []
    /// Move ids, in the order they're danced. At most three each.
    public private(set) var best: [Int] = [], weakest: [Int] = []
    /// nil when there's too little to go on, or the player drifts both ways.
    public private(set) var timing: Timing?

    /// Closer together than this and two picks are the same moment.
    static let apart = 2.5
    /// Lateness people start to notice, and the most a steady dancer wanders from their usual.
    static let noticeable = 0.12, steady = 0.15

    /// `timingKnown`: false when the video was lined up by its dancing, which hides lateness.
    public init(results: [MoveResult], moves: [Move], timingKnown: Bool = true) {
        let start = Dictionary(uniqueKeysWithValues: moves.map { ($0.id, $0.start) })
        let results = results.filter { start[$0.id] != nil }

        var run: [Int] = []
        for r in results {
            run = r.rating >= .good ? run + [r.id] : []
            if run.count > streak.count { streak = run }
        }

        /// The first three in this order that aren't the same moment.
        func pick(_ order: [MoveResult], from chosen: [Int] = [], apart: Double) -> [Int] {
            var out = chosen
            for r in order where out.count < 3 && !out.contains(r.id) {
                if out.allSatisfy({ abs(start[$0]! - start[r.id]!) >= apart }) { out.append(r.id) }
            }
            return out
        }
        let inOrder: ([Int]) -> [Int] = { $0.sorted { start[$0]! < start[$1]! } }

        // A gold move beats an ordinary one with the same rating, both ways: it's the bigger
        // moment to show off, and it's worth double to fix.
        let high = results.sorted { ($0.rating.rawValue, $0.isGold ? 1 : 0, $0.quality) > ($1.rating.rawValue, $1.isGold ? 1 : 0, $1.quality) }
        // A short routine may not have three moments that far apart.
        best = inOrder(pick(high, from: pick(high, apart: Self.apart), apart: 0))
        let low = results.filter { $0.rating < .perfect }
            .sorted { ($0.rating.rawValue, $0.isGold ? 0 : 1, $0.quality) < ($1.rating.rawValue, $1.isGold ? 0 : 1, $1.quality) }
        weakest = inOrder(pick(low, apart: Self.apart))

        // Lateness only means something on moves that were recognisably danced, and only sums up
        // the performance if there are enough of them.
        let lags = results.filter { $0.rating >= .good }.map(\.lag).sorted()
        if timingKnown, lags.count >= 5, lags.count * 3 >= results.count {
            let usual = lags[lags.count / 2]
            let near = lags.filter { abs($0 - usual) <= Self.steady }.count
            if near * 10 >= lags.count * 7 {
                timing = usual > Self.noticeable ? .late : usual < -Self.noticeable ? .early : .on
            }
        }
    }
}
