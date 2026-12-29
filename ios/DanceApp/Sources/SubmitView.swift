// Score a video of yourself: choose who you are, then it's tracked, lined up and marked.

import PoseMLKit
import SwiftUI

struct SubmitView: View {
    let routine: Routine
    let video: PickedVideo
    var onFinish: ((Attempt) -> Void)?
    @Environment(RoutineLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    private enum Step { case choosing, marking(DancerChoice?), done(Attempt, Choreography), failed(String) }
    @State private var step = Step.choosing
    @State private var progress = 0.0
    @State private var pose: DancerPose?

    var body: some View {
        ZStack {
            Theme.ink.ignoresSafeArea()
            switch step {
            case .choosing:
                DancerPickerView(video: video.url, prompt: "Which one is you?",
                                 chosen: { step = .marking($0) }, cancel: { dismiss() })
            case .marking(let dancer):
                VStack(spacing: 24) {
                    Canvas { ctx, size in
                        if let pose { StickFigure.draw(points: pose.points, confidence: pose.confidence, in: ctx, size: size) }
                    }
                    .frame(width: 180, height: 240)
                    Text(progress < 0.99 ? "Watching you dance" : "Adding up your score").font(.title2.bold())
                    ProgressView(value: progress).frame(width: 240)
                    Button("Cancel") { dismiss() }
                }
                .task { await mark(dancer) }
            case .done(let attempt, let choreo):
                ResultsView(attempt: attempt, routine: routine, choreo: choreo, routineVideo: library.videoURL(routine),
                            again: nil) { dismiss() }
            case .failed(let why):
                VStack(spacing: 16) {
                    ContentUnavailableView("Couldn't score this video", systemImage: "exclamationmark.triangle", description: Text(why))
                    Button("Close") { dismiss() }.buttonStyle(.borderedProminent)
                }
                .padding(24)
            }
        }
        .foregroundStyle(.white).tint(Theme.right).environment(\.colorScheme, .dark)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false; video.discard() }
    }

    private func mark(_ dancer: DancerChoice?) async {
        do {
            let choreo = try library.choreography(routine)
            var shown = Date.distantPast
            let attempt = try await Attempt.grade(
                video: video.url, dancer: dancer, routineVideo: library.videoURL(routine), choreo: choreo
            ) { p, live in
                guard Date().timeIntervalSince(shown) > 0.05 else { return }
                shown = Date()
                Task { @MainActor in progress = max(progress, p); if let live { pose = live } }
            }
            if attempt.recognised { library.record(score: attempt.card.score, for: routine.id) }
            step = .done(attempt, choreo)
            onFinish?(attempt)
        } catch is CancellationError {
        } catch { if !Task.isCancelled { step = .failed(error.localizedDescription) } }
    }
}
