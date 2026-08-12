// The verification screen: one recorded frame at a time, with the pose the pipeline
// produced for *that* frame drawn on top.
//
// The scrubber indexes pose samples, not video frames. That's the honest axis for this
// job — every position on it is a frame the model actually saw, so a gap in the skeleton
// is a real miss rather than an artifact of scrubbing onto a frame nobody inferred.
// "Next miss" walks straight to those gaps, which is usually where the answer to "how
// accurate is this?" lives.

import AVFoundation
import SwiftUI

struct ReviewView: View {
    let summary: TakeSummary

    @StateObject private var loader: FrameLoader
    @State private var document: TakeDocument?
    @State private var index = 0
    @State private var showROI = false
    @State private var isPlaying = false
    @State private var share: SharePayload?
    @State private var loadError: String?

    init(summary: TakeSummary) {
        self.summary = summary
        let dir = TakeStorage.directory(for: summary.id)
        _loader = StateObject(wrappedValue: FrameLoader(videoURL: TakeStorage.videoURL(in: dir)))
    }

    private var samples: [PoseSample] { document?.samples ?? [] }
    private var current: PoseSample? { samples.indices.contains(index) ? samples[index] : nil }

    var body: some View {
        Group {
            if let loadError {
                ContentUnavailableView(
                    "Couldn't open take", systemImage: "exclamationmark.triangle",
                    description: Text(loadError))
            } else if document == nil {
                ProgressView("Loading poses…")
            } else if samples.isEmpty {
                ContentUnavailableView(
                    "No poses recorded", systemImage: "figure.stand",
                    description: Text("The video is here, but the pipeline produced no samples."))
            } else {
                content
            }
        }
        .navigationTitle(summary.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Toggle("Show ROI", isOn: $showROI)
                    Button {
                        exportFrame()
                    } label: {
                        Label("Export this frame (PNG)", systemImage: "photo")
                    }
                    .disabled(loader.image == nil)
                    Button {
                        share = SharePayload(urls: takeFiles())
                    } label: {
                        Label("Share take (video + JSON)", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .task { await loadDocument() }
        .task(id: index) { loadCurrentFrame() }
        .task(id: isPlaying) { await playbackLoop() }
    }

    // MARK: - Content

    private var content: some View {
        VStack(spacing: 0) {
            frameArea
            Divider()
            diagnostics
            scrubber
            transport
        }
        .background(Color(.systemBackground))
    }

    private var frameArea: some View {
        // The container is pinned to the video's aspect ratio, so the decoded image and
        // the skeleton canvas occupy the identical rect — landmark pixels map onto image
        // pixels with no fudge factor.
        ZStack {
            Color.black
            if let image = loader.image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.medium)
            }
            if let pose = current?.pose {
                SkeletonCanvas(
                    points: pose.points, visibility: pose.visibilities,
                    frameSize: CGSize(width: summary.width, height: summary.height),
                    fill: true, roi: showROI ? pose.roi : nil)
            }
            if loader.isLoading && loader.image == nil {
                ProgressView().tint(.white)
            }
            if current?.pose == nil {
                Text("no pose")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.orange.opacity(0.9), in: Capsule())
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 10)
            }
        }
        .aspectRatio(
            CGFloat(max(summary.width, 1)) / CGFloat(max(summary.height, 1)), contentMode: .fit)
        .frame(maxWidth: .infinity)
    }

    private var diagnostics: some View {
        HStack(spacing: 14) {
            Text(String(format: "%.3fs", current?.t ?? 0))
            Text("f\(current?.frameIndex ?? 0)")
            if let pose = current?.pose {
                Text(String(format: "pose %.2f", pose.poseFlag))
                Label(
                    pose.ranDetector ? "detect" : "track",
                    systemImage: pose.ranDetector ? "viewfinder" : "arrow.triangle.2.circlepath"
                )
                .foregroundStyle(pose.ranDetector ? .orange : .green)
                Text("\(visibleCount(pose))/33 vis")
            } else {
                Text("—").foregroundStyle(.orange)
            }
            Spacer()
            Text(String(format: "%.0fms", current?.inferenceMs ?? 0))
                .foregroundStyle(.secondary)
        }
        .font(.system(.caption, design: .monospaced))
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var scrubber: some View {
        VStack(spacing: 2) {
            Slider(
                value: Binding(
                    get: { Double(index) },
                    set: { index = Int($0.rounded()) }),
                in: 0...Double(max(samples.count - 1, 1)),
                step: 1)
            HStack {
                Text("\(index + 1) / \(samples.count)")
                Spacer()
                Text("\(Int(summary.coverage * 100))% coverage")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
    }

    private var transport: some View {
        HStack(spacing: 28) {
            Button { jumpToMiss(forward: false) } label: {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
                    .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
            }
            Button { step(-1) } label: { Image(systemName: "backward.frame.fill") }
            Button { isPlaying.toggle() } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill").font(.title)
            }
            Button { step(1) } label: { Image(systemName: "forward.frame.fill") }
            Button { jumpToMiss(forward: true) } label: {
                Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
            }
        }
        .font(.title2)
        .buttonStyle(.plain)
        .padding(.vertical, 14)
    }

    // MARK: - Actions

    private func loadDocument() async {
        guard document == nil else { return }
        let dir = TakeStorage.directory(for: summary.id)
        // Takes run to thousands of samples; keep the decode off the main actor.
        let result = await Task.detached(priority: .userInitiated) {
            Result<TakeDocument, Error> { try TakeStorage.loadDocument(from: dir) }
        }.value
        switch result {
        case .success(let loaded):
            document = loaded
            loadCurrentFrame()
        case .failure(let error):
            loadError = error.localizedDescription
        }
    }

    private func loadCurrentFrame() {
        guard let current else { return }
        loader.load(index: index, time: current.t)
    }

    private func step(_ delta: Int) {
        isPlaying = false
        index = min(max(index + delta, 0), max(samples.count - 1, 0))
    }

    /// Jump to the next/previous sample where the pipeline found nothing.
    private func jumpToMiss(forward: Bool) {
        isPlaying = false
        let range = forward ? Array((index + 1)..<samples.count) : Array(0..<index).reversed()
        if let hit = range.first(where: { samples[$0].pose == nil }) {
            index = hit
        }
    }

    /// Review playback, not real-time playback: it steps samples at a fixed cadence so
    /// each one is actually decoded and drawn. Use it to eyeball motion, not timing.
    private func playbackLoop() async {
        guard isPlaying else { return }
        while isPlaying && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(80))
            guard isPlaying, !Task.isCancelled else { return }
            if index + 1 >= samples.count {
                isPlaying = false
                return
            }
            index += 1
        }
    }

    private func takeFiles() -> [URL] {
        let dir = TakeStorage.directory(for: summary.id)
        return [TakeStorage.videoURL(in: dir), TakeStorage.documentURL(in: dir)]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func exportFrame() {
        guard let image = loader.image, let current else { return }
        let overlay = ZStack {
            Image(decorative: image, scale: 1).resizable()
            if let pose = current.pose {
                SkeletonCanvas(
                    points: pose.points, visibility: pose.visibilities,
                    frameSize: CGSize(width: summary.width, height: summary.height),
                    fill: true, roi: showROI ? pose.roi : nil,
                    lineWidth: 5, jointRadius: 7)
            }
        }
        .frame(width: CGFloat(summary.width), height: CGFloat(summary.height))

        guard
            let url = FrameExporter.writePNG(
                overlay,
                name: "\(summary.name.replacingOccurrences(of: " ", with: "_"))"
                    + "_f\(current.frameIndex).png")
        else {
            loadError = "Couldn't render the frame."
            return
        }
        share = SharePayload(urls: [url])
    }

    private func visibleCount(_ pose: PoseRecord) -> Int {
        pose.landmarks.filter { $0.visibility >= 0.5 }.count
    }
}
