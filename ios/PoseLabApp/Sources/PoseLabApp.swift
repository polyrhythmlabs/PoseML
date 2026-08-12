// PoseLab — the test harness app around PoseMLKit: record a dancer, keep every pose the
// pipeline produced, then step through the take frame by frame and judge it.
//
// The capture view model is owned here rather than by the capture screen so switching to
// the Takes tab pauses the session instead of tearing down the models and reloading them
// on the way back.

import SwiftUI

@main
struct PoseLabApp: App {
    @StateObject private var store = TakeStore()
    @StateObject private var capture = CaptureViewModel()
    @State private var tab = Tab.capture
    /// Navigation path for the Takes tab, so "Review" on a fresh recording can push
    /// straight into it from the other tab.
    @State private var libraryPath: [TakeSummary] = []

    enum Tab: Hashable {
        case capture, library
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                CaptureView(model: capture) { saved in
                    libraryPath = [saved]
                    tab = .library
                }
                .tabItem { Label("Record", systemImage: "record.circle") }
                .tag(Tab.capture)

                NavigationStack(path: $libraryPath) {
                    LibraryView()
                        .navigationDestination(for: TakeSummary.self) { ReviewView(summary: $0) }
                }
                .tabItem { Label("Takes", systemImage: "square.stack.3d.down.right") }
                .tag(Tab.library)
            }
            .environmentObject(store)
            .preferredColorScheme(.dark)
        }
    }
}
