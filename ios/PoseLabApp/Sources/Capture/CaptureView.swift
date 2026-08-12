// Record screen: live preview, live skeleton, and one big button.
//
// The live overlay is a sanity check, not the verification step — it's there so you know
// the take is worth keeping before you walk back to the phone. Judging accuracy happens
// frame by frame in review.

import SwiftUI

struct CaptureView: View {
    @ObservedObject var model: CaptureViewModel
    @EnvironmentObject private var store: TakeStore
    /// Jump straight from "saved" into the reviewer for that take.
    var onReview: (TakeSummary) -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: model.session)
                .ignoresSafeArea()
            if let overlay = model.overlay {
                SkeletonCanvas(
                    points: overlay.points, visibility: overlay.visibility,
                    frameSize: overlay.frameSize, fill: true
                )
                .ignoresSafeArea()
            }

            VStack(spacing: 10) {
                if let overlay = model.overlay { hud(overlay) }
                if model.isRecording { recordingChip }
                if let status = model.status { statusBanner(status) }
                Spacer()
                if let saved = model.savedTake { savedBanner(saved) }
                controls
            }
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .task { await model.start() }
        .onDisappear { model.stop() }
    }

    // MARK: - Pieces

    private func hud(_ overlay: OverlayState) -> some View {
        HStack(spacing: 12) {
            Text(String(format: "%.1f ms", overlay.latencyMs))
            Text(String(format: "%.0f fps", overlay.fps))
            Text(String(format: "pose %.2f", overlay.poseFlag))
            // Orange = this frame paid for the detector; green = tracking fast path.
            Circle()
                .fill(overlay.ranDetector ? .orange : .green)
                .frame(width: 10, height: 10)
        }
        .font(.system(.footnote, design: .monospaced))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.black.opacity(0.6), in: Capsule())
        .foregroundStyle(.white)
    }

    private var recordingChip: some View {
        HStack(spacing: 8) {
            Circle().fill(.red).frame(width: 9, height: 9)
            Text(timecode(model.elapsed))
            Text("· \(model.recordedSamples) poses")
                .foregroundStyle(.white.opacity(0.7))
        }
        .font(.system(.footnote, design: .monospaced))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.black.opacity(0.6), in: Capsule())
        .foregroundStyle(.white)
    }

    private func statusBanner(_ status: String) -> some View {
        Text(status)
            .font(.callout)
            .padding(10)
            .background(.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 8))
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
    }

    private func savedBanner(_ saved: TakeSummary) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Saved \(saved.name)")
                    .font(.subheadline.weight(.semibold))
                Text(
                    "\(saved.sampleCount) poses · \(Int(saved.coverage * 100))% coverage · "
                        + String(format: "%.0f fps", saved.inferenceFPS)
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Review") { onReview(saved) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    private var controls: some View {
        ZStack {
            HStack {
                Button {
                    model.flipCamera()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .background(.black.opacity(0.45), in: Circle())
                }
                .disabled(!model.canFlipCamera)
                .opacity(model.canFlipCamera ? 1 : 0.35)
                Spacer()
            }
            .padding(.horizontal, 28)

            recordButton
        }
    }

    private var recordButton: some View {
        Button {
            Task { await model.toggleRecording(store: store) }
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(.white, lineWidth: 4)
                    .frame(width: 76, height: 76)
                if model.isSaving {
                    ProgressView().tint(.white)
                } else {
                    RoundedRectangle(cornerRadius: model.isRecording ? 6 : 31)
                        .fill(.red)
                        .frame(
                            width: model.isRecording ? 32 : 62,
                            height: model.isRecording ? 32 : 62)
                        .animation(.easeInOut(duration: 0.18), value: model.isRecording)
                }
            }
        }
        .disabled(model.isSaving)
    }

    private func timecode(_ seconds: Double) -> String {
        String(format: "%02d:%05.2f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
    }
}
