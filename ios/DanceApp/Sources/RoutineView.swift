// One routine: dance it live, or score a video.

import PoseMLKit
import SwiftUI

struct RoutineView: View {
    let id: UUID
    @Environment(RoutineLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var live = false
    @State private var submission: PickedVideo?
    @State private var repick = false
    @State private var origin: VideoOrigin?
    @State private var fetching = false
    @State private var confirmDelete = false

    var body: some View {
        if let r = library.routines.first(where: { $0.id == id }) { content(r) } else { Theme.ink.onAppear { dismiss() } }
    }

    private func content(_ r: Routine) -> some View {
        VStack(spacing: 18) {
            Color.black
                .overlay { if let image = library.thumbnail(r) { Image(uiImage: image).resizable().scaledToFill() } }
                .clipShape(RoundedRectangle(cornerRadius: 20))
            HStack(spacing: 14) {
                Text("\(r.moveCount) moves")
                Text("\(Int(r.duration.rounded())) seconds")
                if r.bpm > 0 { Text("\(Int(r.bpm.rounded())) BPM") }
            }
            .font(.subheadline).foregroundStyle(.secondary)
            if r.bestScore > 0 { Label("Best score \(r.bestScore)", systemImage: "star.fill").foregroundStyle(Theme.gold).font(.headline) }

            if let job = library.job { AnalyzingCard(job: job) }
            VStack(spacing: 10) {
                Button { live = true } label: {
                    Label("Dance it live", systemImage: "figure.dance").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Menu {
                    Button("From Photos", systemImage: "photo.on.rectangle") { origin = .photos }
                    Button("From Files", systemImage: "folder") { origin = .files }
                } label: {
                    Label(fetching ? "Getting your video" : "Score a video of me", systemImage: "video").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large).font(.headline)
            // Analysis and play share one tracker.
            .disabled(library.job != nil || fetching)
        }
        .padding(16)
        .background(Theme.ink)
        .navigationTitle(r.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu("More", systemImage: "ellipsis") {
                Button("Change dancer", systemImage: "person.crop.rectangle") { repick = true }.disabled(library.job != nil)
                Button("Delete routine", systemImage: "trash", role: .destructive) { confirmDelete = true }.disabled(library.job != nil)
            }
        }
        .confirmationDialog("Delete this routine?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { library.delete(r) }
        }
        .videoSource($origin, fetching: $fetching, picked: { submission = $0 }, failed: { library.error = $0 })
        .fullScreenCover(isPresented: $live) { GameView(routine: r) }
        .fullScreenCover(item: $submission) { SubmitView(routine: r, video: $0) }
        .fullScreenCover(isPresented: $repick) {
            DancerPickerView(video: library.videoURL(r), prompt: "Who should you dance as?", alwaysAsk: true, chosen: { choice in
                repick = false
                Task { await library.relearn(r, dancer: choice) }
            }, cancel: { repick = false })
        }
    }
}
