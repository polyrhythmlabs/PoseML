// What the stage is reacting to: the last rating, the streak, and the values that ease
// towards them. Stepped once per display frame.

import PoseMLKit
import SwiftUI

@MainActor
final class StageEffects {
    struct Hit { var rating: Rating, gold: Bool, streak: Bool, at: Date }

    private(set) var hit: Hit?
    private(set) var combo = 0, score = 0, stars = 0
    /// 0 with the room lights up, 1 at ten in a row.
    private(set) var room = 0.0
    private(set) var shownScore = 0.0
    private(set) var spotlight: CGPoint?
    /// Freezes the last hit at this age, for screenshots.
    var heldAge: Double?
    private var last: Date?

    func fire(_ rating: Rating, gold: Bool, combo: Int, score: Int, stars: Int) {
        (self.combo, self.score, self.stars) = (combo, score, stars)
        hit = Hit(rating: rating, gold: gold && rating >= .good, streak: combo > 0 && combo % 10 == 0, at: .now)
    }

    func reset() {
        (hit, combo, score, stars, room, shownScore) = (nil, 0, 0, 0, 0, 0)
    }

    /// Seconds since the last rating.
    func age(_ now: Date) -> Double {
        guard let hit else { return .infinity }
        return heldAge ?? max(now.timeIntervalSince(hit.at), 0)
    }

    func step(_ now: Date, spotlight target: CGPoint) {
        let dt = min(max(last.map { now.timeIntervalSince($0) } ?? 0, 0), 0.05)
        last = now
        shownScore += (Double(score) - shownScore) * min(1, dt * 10)
        // The room darkens over a few hits; a miss brings it back quickly.
        room += (min(Double(combo) / 10, 1) - room) * min(1, dt * (combo > 0 ? 1.8 : 5))
        // Just enough smoothing to glide across when the views swap.
        let a = min(1, dt * 14), s = spotlight ?? target
        spotlight = CGPoint(x: s.x + (target.x - s.x) * a, y: s.y + (target.y - s.y) * a)
    }
}

extension Rating {
    var label: String { ["Miss", "OK", "Good", "Great", "Perfect"][rawValue] }
    var color: Color { [0xA092C4, 0xE2D8CC, 0xFFEEBE, 0xFFD978, 0xFFBA38].map(Color.init(hex:))[rawValue] }
    /// Points on a 390 pt wide screen.
    var displaySize: CGFloat { [56, 56, 66, 78, 90][rawValue] }
}

func clamp(_ x: Double, _ a: Double = 0, _ b: Double = 1) -> Double { min(max(x, a), b) }
func mix(_ a: Double, _ b: Double, _ f: Double) -> Double { a + (b - a) * f }
