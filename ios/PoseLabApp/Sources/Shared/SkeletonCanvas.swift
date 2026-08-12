// The skeleton renderer, shared by the live overlay and the review scrubber.
//
// Both callers hand it landmarks in *frame pixels* and the frame's size; the only
// difference is how the frame is fitted into the view — aspect-fill under the live preview
// layer, aspect-fit over a letterboxed still. Keeping one renderer means a skeleton that
// looks right live and wrong in review is a data problem, never a drawing problem.

import PoseMLKit
import SwiftUI

struct SkeletonCanvas: View {
    let points: [CGPoint]
    let visibility: [Double]
    let frameSize: CGSize
    /// true = aspect-fill (matches AVCaptureVideoPreviewLayer), false = aspect-fit.
    var fill = true
    var visibilityThreshold = 0.5
    /// The crop the landmark model actually saw. Drawn when present — a skeleton that's
    /// subtly wrong is usually an ROI that's subtly wrong.
    var roi: ROIBox?
    var lineWidth: CGFloat = 3
    var jointRadius: CGFloat = 4

    var body: some View {
        Canvas { context, size in
            guard frameSize.width > 0, frameSize.height > 0 else { return }
            let fit = FrameFit(frame: frameSize, view: size, fill: fill)

            if let roi {
                context.stroke(
                    roiPath(roi, fit: fit), with: .color(.cyan.opacity(0.8)),
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            }

            var bones = Path()
            for (a, b) in PoseSkeleton.connections
            where a < points.count && b < points.count
                && visibility[a] >= visibilityThreshold && visibility[b] >= visibilityThreshold {
                bones.move(to: fit.map(points[a]))
                bones.addLine(to: fit.map(points[b]))
            }
            context.stroke(bones, with: .color(.green), lineWidth: lineWidth)

            for (i, point) in points.enumerated()
            where visibility[i] >= visibilityThreshold {
                let p = fit.map(point)
                context.fill(
                    Path(
                        ellipseIn: CGRect(
                            x: p.x - jointRadius, y: p.y - jointRadius,
                            width: jointRadius * 2, height: jointRadius * 2)),
                    with: .color(.red))
            }
        }
        .allowsHitTesting(false)
    }

    /// The ROI is a *rotated* square in image space; drawing it unrotated would quietly
    /// misrepresent the one thing it's here to show.
    private func roiPath(_ roi: ROIBox, fit: FrameFit) -> Path {
        let half = roi.size / 2
        let cosR = cos(roi.rotation), sinR = sin(roi.rotation)
        let corners = [(-half, -half), (half, -half), (half, half), (-half, half)]
            .map { corner -> CGPoint in
                let (x, y) = corner
                return fit.map(
                    CGPoint(
                        x: roi.cx + x * cosR - y * sinR,
                        y: roi.cy + x * sinR + y * cosR))
            }
        var path = Path()
        path.addLines(corners)
        path.closeSubpath()
        return path
    }
}

/// Frame-pixels -> view-points mapping for a given fit mode.
struct FrameFit {
    let scale: CGFloat
    let offset: CGPoint

    init(frame: CGSize, view: CGSize, fill: Bool) {
        let sx = view.width / frame.width
        let sy = view.height / frame.height
        scale = fill ? max(sx, sy) : min(sx, sy)
        offset = CGPoint(
            x: (view.width - frame.width * scale) / 2,
            y: (view.height - frame.height * scale) / 2)
    }

    func map(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x * scale + offset.x, y: p.y * scale + offset.y)
    }
}
