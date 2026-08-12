// Main-actor state for the capture screen: what the HUD shows, and the start/stop/save
// sequence for a take.

import AVFoundation
import Foundation
import SwiftUI

@MainActor
final class CaptureViewModel: ObservableObject {
    @Published private(set) var overlay: OverlayState?
    @Published private(set) var isRecording = false
    @Published private(set) var isSaving = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var recordedSamples = 0
    /// Set once a take lands on disk, so the capture screen can offer to review it.
    @Published var savedTake: TakeSummary?
    @Published var status: String?

    let engine = CaptureEngine()
    private var started = false
    private var pending: (id: UUID, directory: URL, name: String, startedAt: Date)?

    var session: AVCaptureSession { engine.session }
    var canFlipCamera: Bool { !isRecording && !isSaving }

    func start() async {
        // Switching tabs tears the preview down; coming back just restarts the session
        // rather than reloading models and reconfiguring inputs.
        guard !started else {
            engine.resume()
            return
        }
        started = true
        engine.onOverlay = { [weak self] state in self?.overlay = state }
        engine.onError = { [weak self] message in self?.status = message }
        engine.onRecordingTick = { [weak self] elapsed, samples in
            guard let self, isRecording else { return }
            self.elapsed = elapsed
            recordedSamples = samples
        }
        do {
            try await engine.start()
            status = nil
        } catch {
            started = false
            status = error.localizedDescription
        }
    }

    /// Ignored mid-take — leaving the screen must not truncate a recording in progress.
    func stop() {
        guard !isRecording, !isSaving else { return }
        engine.stop()
    }

    func flipCamera() {
        guard canFlipCamera else { return }
        engine.flipCamera {}
    }

    func toggleRecording(store: TakeStore) async {
        if isRecording {
            await finishRecording(store: store)
        } else {
            beginRecording(store: store)
        }
    }

    private func beginRecording(store: TakeStore) {
        let id = UUID()
        guard let directory = try? TakeStorage.createDirectory(for: id) else {
            status = "Couldn't create a folder for this take."
            return
        }
        pending = (id, directory, store.nextTakeName(), Date())
        savedTake = nil
        elapsed = 0
        recordedSamples = 0
        isRecording = true
        engine.startRecording(to: TakeStorage.videoURL(in: directory))
    }

    private func finishRecording(store: TakeStore) async {
        isRecording = false
        isSaving = true
        defer { isSaving = false }

        let finished = await engine.stopRecording()
        guard let pending, let finished else {
            status = "Recording stopped before any frames arrived."
            self.pending = nil
            return
        }
        self.pending = nil

        guard finished.frameCount > 0 else {
            // Nothing was written — don't leave an empty take lying around.
            try? FileManager.default.removeItem(at: pending.directory)
            status = "No frames were captured."
            return
        }

        let videoURL = TakeStorage.videoURL(in: pending.directory)
        let posed = finished.samples.filter { $0.pose != nil }.count
        let summary = TakeSummary(
            id: pending.id, name: pending.name, createdAt: pending.startedAt,
            durationSeconds: finished.durationSeconds, frameCount: finished.frameCount,
            sampleCount: finished.samples.count, posedSampleCount: posed,
            width: finished.width, height: finished.height)
        let document = TakeDocument(
            summary: summary,
            video: VideoInfo(
                fileName: TakeStorage.videoFileName, width: summary.width,
                height: summary.height, durationSeconds: finished.durationSeconds,
                droppedFrames: finished.droppedFrames, captureDrops: finished.captureDrops),
            pipeline: engine.pipelineInfo,
            samples: finished.samples)

        do {
            try TakeStorage.write(document, to: pending.directory)
        } catch {
            status = "Couldn't save the take: \(error.localizedDescription)"
            return
        }
        await TakeStorage.writeThumbnail(videoURL: videoURL, to: pending.directory)
        store.reload()
        savedTake = summary
        status = nil
    }
}
