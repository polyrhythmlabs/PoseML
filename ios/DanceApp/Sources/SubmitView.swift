// Score a video of yourself: choose who you are, then it's tracked, lined up and marked.

import PoseMLKit
import SwiftUI

struct SubmitView: View {
    let routine: Routine
    let video: PickedVideo
    let close: () -> Void
    var onFinish: ((Attempt) -> Void)?
    private enum Step { case choosing, marking(DancerChoice?), done(Attempt), failed(String) }
    @State private var step = Step.choosing
    @State private var feed = TrackingFeed()

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            switch step {
            case .choosing:
                DancerPickerView(video: video.url, prompt: "Which one is you?", chosen: { step = .marking($0) }, cancel: close)
            case .marking(let dancer):
                TrackingScreen(feed: feed, title: feed.progress < 0.98 ? "Watching you dance" : "Adding up your score",
                               note: "Scoring your video", close: close)
                    .task { await mark(dancer) }
            case .done(let attempt):
                ResultsView(attempt: attempt, choreo: routine.choreo, routineVideo: routine.video, again: nil, done: close)
            case .failed(let why):
                StageCard {
                    Text("Couldn't score this video").font(Theme.display(34)).multilineTextAlignment(.center)
                    Text(why).multilineTextAlignment(.center)
                    Button("Close", action: close).buttonStyle(StageButton(main: true))
                }
            }
        }
        .font(Theme.body(17)).foregroundStyle(Theme.cream).environment(\.colorScheme, .dark)
        .statusBarHidden().persistentSystemOverlays(.hidden)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func mark(_ dancer: DancerChoice?) async {
        do {
            let attempt = try await Attempt.grade(video: video.url, dancer: dancer, routine: routine, progress: feed.listener())
            try Task.checkCancellation()
            step = .done(attempt)
            onFinish?(attempt)
        } catch { if !Task.isCancelled { step = .failed(error.localizedDescription) } }
    }
}
