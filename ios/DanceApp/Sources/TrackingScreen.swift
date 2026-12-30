// Watching a video being tracked, for learning a routine and for scoring one: the frames as
// they're read, with the skeleton on the dancer. Reference: design/home.html.

import Accelerate
import Observation
import PoseMLKit
import SwiftUI

/// The newest tracked frame, for showing. Tracking runs several times faster than the video,
/// so only some frames make it here.
@MainActor @Observable
final class TrackingFeed {
    struct Frame { var image: CGImage, pose: DancerPose?, camera: LiveFollowCam }
    private(set) var frame: Frame?
    private(set) var progress = 0.0

    nonisolated init() {}

    /// Give this to the analyzer. Called for every frame, on its thread.
    nonisolated func listener() -> (AnalyzedFrame) -> Void {
        var camera = LiveFollowCam(), last: Double?, clock = 0.0, shown = 0.0
        return { [weak self] f in
            // Tracking can run backwards, and jumps once: the camera just needs time to pass.
            let step = abs(f.time - (last ?? f.time))
            if step > 0.3 { camera = LiveFollowCam() }
            clock += min(step, 0.2)
            last = f.time
            if let p = f.pose {
                camera.observe(p.points, p.confidence, size: CGSize(width: CVPixelBufferGetWidth(f.image), height: CVPixelBufferGetHeight(f.image)), at: clock)
            }
            let now = CACurrentMediaTime()
            guard now - shown > 1.0 / 25 else { return }
            shown = now
            guard let image = Self.small(f.image) else { return }
            let frame = Frame(image: image, pose: f.pose, camera: camera), progress = f.progress
            Task { @MainActor [weak self] in
                self?.frame = frame
                self?.progress = max(self?.progress ?? 0, progress)
            }
        }
    }

    /// A smaller copy. On the CPU: waiting for the GPU, busy drawing the screen, would hold up
    /// the tracking.
    nonisolated private static func small(_ frame: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), k = min(1, 960 / Double(max(w, h)))
        let width = Int(Double(w) * k), height = Int(Double(h) * k), row = width * 4
        var from = vImage_Buffer(data: CVPixelBufferGetBaseAddress(frame), height: vImagePixelCount(h), width: vImagePixelCount(w),
                                 rowBytes: CVPixelBufferGetBytesPerRow(frame))
        var pixels = Data(count: row * height)
        let ok = pixels.withUnsafeMutableBytes { p -> Bool in
            var to = vImage_Buffer(data: p.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: row)
            return from.data != nil && vImageScale_ARGB8888(&from, &to, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        }
        guard ok, let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                       space: CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

struct TrackingScreen: View {
    let feed: TrackingFeed, title: String, note: String
    /// Key poses to drop into the row, newest last.
    var found: [Pictogram] = [], foundAt = Date.distantPast
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        RoomScreen(close: close) { l, size, date in
            room(l, size)
        } foot: { l in
            VStack(alignment: .leading, spacing: 0) {
                TimelineView(.animation(minimumInterval: 1 / 60)) { timeline in
                    let age = timeline.date.timeIntervalSince(foundAt), found = found
                    Canvas { ctx, size in row(ctx, size, l.u, found, age) }
                }
                .frame(height: 84 * l.u).padding(.horizontal, -20 * l.u)
                .accessibilityHidden(true)
                Text(title).font(Theme.display(46 * l.u)).lineLimit(2).minimumScaleFactor(0.7).monospacedDigit()
                    .accessibilityAddTraits([.isHeader, .updatesFrequently])
                    .padding(.top, 72 * l.u)
                Text(note).foregroundStyle(Theme.soft).padding(.top, 8 * l.u)
                GeometryReader { geo in
                    Theme.upcoming.opacity(0.25)
                    Theme.cream.frame(width: geo.size.width * feed.progress)
                }
                .frame(height: 5 * l.u).clipShape(Capsule()).padding(.top, 16 * l.u)
                .accessibilityElement().accessibilityLabel("Progress").accessibilityValue("\(Int(feed.progress * 100)) percent")
            }
        }
    }

    @ViewBuilder private func room(_ l: StageLayout, _ size: CGSize) -> some View {
        if let f = feed.frame {
            let r = f.camera.videoRect(stage: size, top: l.top, anchor: 0.5, fill: 0.6)
            let map = ViewMap(rect: r, k: r.width / f.camera.video.width, mirror: false, width: size.width)
            Image(decorative: f.image, scale: 1).resizable().frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY)
            RoomLight(lighting: .init(dim: 0.85), size: size,
                      hip: f.pose.map { map($0.points[Joint.hip.rawValue]) } ?? CGPoint(x: size.width / 2, y: size.height / 2),
                      reach: f.camera.bodyHeight > 0 ? f.camera.bodyHeight * map.k : size.height * 0.5, u: l.u, calm: true)
            Canvas { ctx, _ in
                if let p = f.pose { StickFigure.skeleton(p.points, p.confidence, ctx, width: 5 * l.u, flip: false, joints: true) { map($0) } }
            }
        }
    }

    /// Each new pose drops in on the right and pushes the rest along.
    private func row(_ ctx: GraphicsContext, _ size: CGSize, _ u: CGFloat, _ found: [Pictogram], _ age: Double) {
        let f = calm ? 1 : 1 - pow(1 - clamp(age / 0.22), 3)
        let feet = size.height - 6 * u, right = size.width - 60 * u
        for i in 0..<max(Int(size.width / (66 * u)) + 1, 6) where i < found.count {
            let new = i == 0, x = right - (CGFloat(i) - 1 + f) * 66 * u
            var c = ctx
            c.opacity = new ? f : clamp(x / (40 * u))
            found[found.count - 1 - i].draw(c, feet: CGPoint(x: new ? right : x, y: feet - (new ? (1 - f) * 70 * u : 0)),
                                            height: 62 * u * (new ? mix(1.5, 1, f) : 1), color: new ? .white : Theme.upcoming)
        }
    }
}

/// The layout shared by learning, choosing a dancer and getting ready: a lit room above, words
/// and buttons below. On its side, the room takes the left half.
struct RoomScreen<Room: View, Foot: View>: View {
    /// Everything but the room has stepped aside for the dance to start.
    var away = false
    let close: () -> Void
    @ViewBuilder let room: (StageLayout, CGSize, Date) -> Room
    @ViewBuilder let foot: (StageLayout) -> Foot

    var body: some View {
        GeometryReader { geo in
            let s = geo.safeAreaInsets
            let l = StageLayout(size: CGSize(width: geo.size.width + s.leading + s.trailing, height: geo.size.height + s.top + s.bottom), safe: s)
            let wide = l.size.width > l.size.height, u = l.u
            let size = wide ? CGSize(width: l.size.width / 2, height: l.size.height) : CGSize(width: l.size.width, height: l.y(520))
            ZStack(alignment: .topLeading) {
                Theme.ink
                TimelineView(.animation(minimumInterval: 1 / 60)) { timeline in
                    ZStack { room(l, size, timeline.date) }.frame(width: size.width, height: size.height)
                }
                .overlay(alignment: wide ? .trailing : .bottom) {
                    LinearGradient(stops: [.init(color: Theme.ink.opacity(0), location: 0), .init(color: Theme.ink, location: 0.91)],
                                   startPoint: wide ? .leading : .top, endPoint: wide ? .trailing : .bottom)
                        .frame(width: wide ? 110 * u : nil, height: wide ? nil : 110 * u)
                }
                .clipped().allowsHitTesting(false)
                foot(l)
                    .padding(.leading, (wide ? 0 : l.left) + 20 * u).padding(.trailing, l.right + 20 * u)
                    .padding(.bottom, l.bottom + 20 * u)
                    .frame(width: wide ? l.size.width / 2 : l.size.width, alignment: .leading)
                    .offset(y: away ? 20 * u : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .opacity(away ? 0 : 1).allowsHitTesting(!away)
                Button("Back to home", systemImage: "xmark", action: close).buttonStyle(StageIconButton())
                    .padding(.top, l.top + 16 * u).padding(.trailing, l.right + 16 * u)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .opacity(away ? 0 : 1).allowsHitTesting(!away)
            }
            .frame(width: l.size.width, height: l.size.height)
            .ignoresSafeArea()
        }
        .background(Theme.ink.ignoresSafeArea())
        .font(Theme.body(15)).foregroundStyle(Theme.cream)
        .statusBarHidden().persistentSystemOverlays(.hidden)
    }
}
