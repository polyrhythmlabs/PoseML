// After choosing a video: who to follow (if there's more than one person), learning it, then
// ready to dance. Reference: design/home.html.

import PoseMLKit
import SwiftUI

struct LearnView: View {
    let video: PickedVideo, close: () -> Void
    private enum Step { case choosing, learning(DancerChoice?), ready(Routine), failed(String) }
    @State private var step = Step.choosing
    @State private var learner = Learner()

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            switch step {
            case .choosing:
                DancerPickerView(video: video.url, prompt: "Who should you dance as?", chosen: { step = .learning($0) }, cancel: close)
            case .learning(let dancer):
                TrackingScreen(feed: learner.feed, title: title, note: "Learning your video",
                               found: learner.found, foundAt: learner.foundAt, close: close)
                    .task { await learn(dancer) }
            case .ready(let routine):
                ReadyView(routine: routine, close: close).transition(.identity)
            case .failed(let why):
                StageCard {
                    Text("Couldn't learn this video").font(Theme.display(34)).multilineTextAlignment(.center)
                    Text(why).multilineTextAlignment(.center)
                    Button("Back to home", action: close).buttonStyle(StageButton(main: true))
                }
            }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private var title: String {
        switch learner.found.count {
        case 0: "Finding the moves"
        case 1: "1 move found"
        case let n: "\(n) moves found"
        }
    }

    private func learn(_ dancer: DancerChoice?) async {
        do {
            let started = Date.now
            let routine = try await learner.learn(video.url, dancer: dancer)
            try Task.checkCancellation()
            if DevTools.isActive {
                DevTools.say(String(format: "learned %.1fs video in %.2fs: %d moves (%d shown while learning), %.0f bpm, parts %@", routine.choreo.track.duration,
                                    Date.now.timeIntervalSince(started), routine.choreo.moves.count, learner.found.count, routine.choreo.beats.bpm,
                                    "\(routine.choreo.parts.map { "\($0.name) \($0.moves)" })"))
            }
            step = .ready(routine)
        } catch { if !Task.isCancelled { step = .failed(error.localizedDescription) } }
    }
}
