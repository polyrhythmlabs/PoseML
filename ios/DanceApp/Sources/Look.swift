// The numbers that set how strong the gameplay effects are. The defaults are the locked
// design (design/balanced.html); the effects gallery changes them on the phone, and the real
// game uses whatever was last set there.

import Observation
import SwiftUI

struct Look: Codable, Equatable {
    var roomDim = 0.62        // how dark the room gets at 10 in a row
    var lights = 0.24         // the two beams
    var edgeFlash = 0.55      // pink and blue spill on a hit
    var ribbonOpacity = 0.6
    var ribbonWidth = 7.5     // pt, at the wrist
    var ratingSize = 1.0      // times the 56-90 pt scale
    var ratingTime = 1.0      // seconds on screen
}

@MainActor @Observable
final class Tuning {
    static let shared = Tuning()
    private static let key = "look"
    var look: Look {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(look), forKey: Self.key) }
    }
    private init() {
        look = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Look.self, from: $0) } ?? Look()
    }
}
