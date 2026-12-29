import SwiftUI

@main
struct DanceApp: App {
    @State private var library = RoutineLibrary()

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(library)
                .preferredColorScheme(.dark)
                .tint(Theme.right)
                .task { await DevTools.runIfRequested(library: library) }
        }
    }
}

enum Theme {
    static let ink = Color(red: 0.05, green: 0.05, blue: 0.09)
    static let panel = Color(red: 0.11, green: 0.11, blue: 0.17)
    /// Limb colours are by *screen side*: match your coral arm to the dancer's coral arm.
    static let left = Color(red: 0.25, green: 0.80, blue: 1.00)
    static let right = Color(red: 1.00, green: 0.42, blue: 0.38)
    static let core = Color.white
    static let gold = Color(red: 1.00, green: 0.80, blue: 0.25)
}
