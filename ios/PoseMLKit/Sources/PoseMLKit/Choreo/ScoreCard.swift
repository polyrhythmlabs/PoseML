// Running score for a performance, shared by the live game and submitted videos.

import Foundation

public struct MoveResult: Identifiable, Sendable {
    public var id: Int               // Move.id
    public var rating: Rating
    public var isGold: Bool
    public var quality: Float
    public var lag: Double

    public init(_ move: Move, _ s: MoveScore?) {
        (id, isGold) = (move.id, move.isGold)
        (rating, quality, lag) = (s?.rating ?? .miss, s?.quality ?? 0, s?.lag ?? 0)
    }
}

public struct ScoreCard: Sendable {
    public private(set) var results: [MoveResult] = []
    public private(set) var combo = 0, bestCombo = 0
    private var earned = 0.0
    private let maxPoints: Double

    /// `moves`: everything the performance is out of.
    public init(moves: [Move]) { maxPoints = max(moves.reduce(0) { $0 + ($1.isGold ? 2 : 1) }, 1) }

    public var score: Int { Int((earned / maxPoints * 10_000).rounded()) }
    /// The score that earns each star.
    public static let starScores = [2000, 3500, 5000, 6500, 8000]
    public var stars: Int { Self.starScores.filter { score >= $0 }.count }

    public mutating func add(_ r: MoveResult) {
        results.append(r)
        earned += r.rating.points * (r.isGold ? 2 : 1)
        combo = r.rating >= .good ? combo + 1 : 0
        bestCombo = max(bestCombo, combo)
    }
}

/// A whole recorded performance, marked against the routine.
public struct Performance: Sendable {
    public var card: ScoreCard
    public var mirrored: Bool
    /// Moves the player's video doesn't reach; they aren't counted for or against.
    public var skipped: Int

    /// `offset`: routine time = player time + offset.
    public init(choreo: Choreography, player: PoseTrack, offset: Double) {
        let reference = FeatureSeries(track: choreo.track)
        let series = FeatureSeries(track: player, shift: offset)
        let first = offset + (player.samples.first?.t ?? 0), last = offset + (player.samples.last?.t ?? 0)
        let moves = choreo.moves.filter { $0.start >= first - 0.15 && $0.end <= last + 0.15 }
        // With the whole performance in hand, settle mirroring once instead of learning it.
        let runs = [true, false].map { m -> (Bool, [MoveScore?], Float) in
            var scorer = MoveScorer(reference: reference, mirror: m)
            let s = moves.map { scorer.score($0, player: series) }
            return (m, s, s.reduce(0) { $0 + ($1?.quality ?? 0) })
        }
        let best = runs.max { $0.2 < $1.2 }!
        card = ScoreCard(moves: moves)
        for (m, s) in zip(moves, best.1) { card.add(MoveResult(m, s)) }
        mirrored = best.0
        skipped = choreo.moves.count - moves.count
    }
}
