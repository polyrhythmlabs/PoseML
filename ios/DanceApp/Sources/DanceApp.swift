import SwiftUI

@main
struct DanceApp: App {
    init() { Scratch.empty(); Scratch.removeOldRoutines() }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .preferredColorScheme(.dark)
                .tint(Theme.right)
                .task { await DevTools.runIfRequested() }
        }
    }
}

/// Colours and type from design/DESIGN.md. Each colour has one job.
enum Theme {
    // Room
    static let shade = Color(hex: 0x160934)
    static let ink = Color(hex: 0x1B0D3A)
    static let panel = Color(hex: 0x2B1A55)
    static let upcoming = Color(hex: 0xB7A3E2)
    static let past = Color(hex: 0x54407C)
    // Lights, and left/right on the skeleton. Named for the *body* side of a dancer facing
    // you, so the left arm is the blue one on screen right.
    static let left = Color(hex: 0x58D3F2)
    static let right = Color(hex: 0xFF78B0)
    static let core = Color.white
    // Score, stars, text
    static let gold = Color(hex: 0xFFD648)
    static let star = Color(hex: 0xFFCF7D)
    static let cream = Color(hex: 0xFFF0CF)
    static let soft = Color(hex: 0xD5C8EF)      // quieter words, off the video
    static let ribbon = Color(hex: 0xFFFAF2)
    static let ribbonEdge = Color(hex: 0x3E2278)

    static func display(_ size: CGFloat) -> Font { .custom("BigShouldersDisplay-Black", fixedSize: size) }
    static func body(_ size: CGFloat, _ weight: String = "SemiBold") -> Font { .custom("Figtree-\(weight)", size: size) }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}
