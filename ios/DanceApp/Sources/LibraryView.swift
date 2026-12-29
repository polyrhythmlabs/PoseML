import PoseMLKit
import SwiftUI

struct LibraryView: View {
    @Environment(RoutineLibrary.self) private var library
    @State private var fetching = false
    @State private var origin: VideoOrigin?
    @State private var choosing: PickedVideo?
    @State private var gallery: Routine?

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let job = library.job { AnalyzingCard(job: job) }
                    if fetching { ProgressView("Getting the video from Photos") .padding() }
                    if library.routines.isEmpty, library.job == nil, !fetching { empty }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 14)], spacing: 14) {
                        ForEach(library.routines) { r in
                            NavigationLink(value: r.id) { RoutineCard(routine: r, image: library.thumbnail(r)) }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Delete", systemImage: "trash", role: .destructive) { library.delete(r) }
                                }
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.ink)
            .navigationTitle("Routines")
            .navigationDestination(for: UUID.self) { RoutineView(id: $0) }
            .toolbar {
                Button("Effects gallery", systemImage: "wand.and.stars") { gallery = library.routines.first }
                    .disabled(library.routines.isEmpty || library.job != nil)
                Menu("Add video", systemImage: "plus") {
                    Button("From Photos", systemImage: "photo.on.rectangle") { origin = .photos }
                    Button("From Files", systemImage: "folder") { origin = .files }
                }
                .disabled(library.job != nil || fetching)
            }
        }
        .videoSource($origin, fetching: $fetching, picked: { choosing = $0 }, failed: { library.error = $0 })
        .fullScreenCover(item: $choosing) { video in
            DancerPickerView(video: video.url, prompt: "Who should you dance as?", chosen: { choice in
                choosing = nil
                Task {
                    let title = video.title == "Video" ? "Routine \(library.routines.count + 1)" : video.title
                    await library.add(video: video.url, title: title, dancer: choice)
                    video.discard()
                }
            }, cancel: { choosing = nil; video.discard() })
            .preferredColorScheme(.dark).tint(Theme.right)
        }
        .fullScreenCover(item: $gallery) { EffectsGallery(routine: $0) }
        .alert("Something went wrong", isPresented: .init(
            get: { library.error != nil }, set: { if !$0 { library.error = nil } })
        ) { Button("OK", role: .cancel) {} } message: { Text(library.error ?? "") }
        .task { if !DevTools.isActive { await library.importSamplesIfNeeded() } }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "figure.dance").font(.system(size: 54)).foregroundStyle(Theme.right)
            Text("Turn any dance video into a game").font(.title2.bold())
            Text("Pick a video and tap who to follow. Then dance it live, or score a video of yourself doing it.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("Choose from Photos") { origin = .photos }.buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding(.top, 90).padding(.horizontal, 24)
    }
}

private struct RoutineCard: View {
    let routine: Routine
    let image: UIImage?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.black.aspectRatio(0.85, contentMode: .fit)
                .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
                .clipShape(RoundedRectangle(cornerRadius: 14))
            Text(routine.title).font(.headline).lineLimit(1)
            HStack(spacing: 6) {
                Text("\(routine.moveCount) moves")
                if routine.bpm > 0 { Text("\(Int(routine.bpm.rounded())) BPM") }
                Spacer()
                if routine.bestScore > 0 {
                    Label("\(routine.bestScore)", systemImage: "star.fill").foregroundStyle(Theme.gold)
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct AnalyzingCard: View {
    let job: RoutineLibrary.Job
    var body: some View {
        HStack(spacing: 16) {
            Canvas { ctx, size in
                if let pose = job.pose { StickFigure.draw(points: pose.points, confidence: pose.confidence, in: ctx, size: size) }
            }
            .frame(width: 90, height: 120)
            VStack(alignment: .leading, spacing: 8) {
                Text("Learning \(job.title)").font(.headline).lineLimit(1)
                ProgressView(value: job.progress)
                Text(job.fps > 0 ? "Reading the dancer at \(Int(job.fps)) frames a second" : "Getting ready")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(16)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}
