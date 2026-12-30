// Drawing shared by the game, the results and the replay, so a pose, a ribbon or a beam looks
// the same everywhere.

import PoseMLKit
import SwiftUI

/// Maps a pose in video pixels to a view showing that video.
struct ViewMap {
    let rect: CGRect, k: CGFloat, mirror: Bool, width: CGFloat
    func callAsFunction(_ p: SIMD2<Float>) -> CGPoint {
        let x = rect.minX + CGFloat(p.x) * k
        return CGPoint(x: mirror ? width - x : x, y: rect.minY + CGFloat(p.y) * k)
    }
    /// The video's frame as it appears, after mirroring.
    var shown: CGRect { mirror ? CGRect(x: width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height) : rect }
}

@MainActor
enum StageDraw {
    /// Text by its baseline, like the mockup's canvas.
    static func text(_ ctx: GraphicsContext, _ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
                     _ shading: GraphicsContext.Shading = .color(Theme.cream), trailing: Bool = false) {
        var t = ctx.resolve(Text(s).font(Theme.display(size)))
        t.shading = shading
        let box = CGSize(width: 2000, height: 400)
        ctx.draw(t, at: CGPoint(x: x, y: y - t.firstBaseline(in: box)), anchor: trailing ? .topTrailing : .topLeading)
    }

    static func star(_ c: CGPoint, _ r: CGFloat) -> Path {
        Path { p in
            p.addLines((0..<10).map { i in
                let a = Double(i) * .pi / 5 - .pi / 2, q = i % 2 == 1 ? r * 0.45 : r
                return CGPoint(x: c.x + cos(a) * q, y: c.y + sin(a) * q)
            })
            p.closeSubpath()
        }
    }

    /// How much the ribbons show around gold moves, 0...1.
    static func goldGlow(_ moves: [Move], _ now: Double) -> Double {
        moves.reduce(0) { $1.isGold ? max($0, clamp((now - $1.start) / 0.2) * clamp(($1.end + 0.45 - now) / 0.35)) : $0 }
    }

    /// One wrist's ribbon. `path` runs from the hand (0) to the tail (1).
    static func ribbon(_ ctx: GraphicsContext, _ path: [(CGPoint, Double)], _ show: Double) {
        let look = Tuning.shared.look
        guard path.count > 3, let a = path.first?.0, let b = path.last?.0, hypot(a.x - b.x, a.y - b.y) >= 8 else { return }
        func outline(_ width: Double) -> Path {
            var one: [CGPoint] = [], two: [CGPoint] = []
            for (i, (q, u)) in path.enumerated() {
                let p = path[max(i - 1, 0)].0, n = path[min(i + 1, path.count - 1)].0
                let dx = n.x - p.x, dy = n.y - p.y, len = max(hypot(dx, dy), 0.001), f = width / 2 * (1 - u)
                one.append(CGPoint(x: q.x - dy / len * f, y: q.y + dx / len * f))
                two.append(CGPoint(x: q.x + dy / len * f, y: q.y - dx / len * f))
            }
            return Path { $0.addLines(one + two.reversed()); $0.closeSubpath() }
        }
        func fade(_ c: Color, _ o: Double) -> GraphicsContext.Shading {
            .linearGradient(Gradient(colors: [c.opacity(o), c.opacity(0)]), startPoint: a, endPoint: b)
        }
        var layer = ctx
        layer.opacity = show
        layer.fill(outline(look.ribbonWidth + 5), with: fade(Theme.ribbonEdge, look.ribbonOpacity * 0.3))
        layer.fill(outline(look.ribbonWidth), with: fade(Theme.ribbon, look.ribbonOpacity))
    }

    /// The routine's key poses sliding through a ring. `ring` is its centre line and the poses' feet.
    static func poses(_ ctx: GraphicsContext, _ moves: [Move], _ figures: [Int: Pictogram], now: Double, ring: CGPoint,
                      pace: CGFloat, height: CGFloat, grow: CGFloat, width: CGFloat, flip: Bool) {
        for v in moves {
            let d = v.keyTime - now, x = ring.x + d * pace
            guard x > -height * 0.7, x < width + height * 0.7, let figure = figures[v.id] else { continue }
            let near = clamp(1 - abs(d) / 0.35)
            let color = d < -0.18 ? Theme.past : v.isGold ? Theme.gold : near > 0.05 ? .white : Theme.upcoming
            figure.draw(ctx, feet: CGPoint(x: x, y: ring.y), height: height + grow * near, color: color, flip: flip)
        }
    }
}

/// Pink from the left edge, blue from the right.
struct EdgeLights: View {
    let width: CGFloat
    var body: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [Theme.right, Theme.right.opacity(0)], startPoint: .leading, endPoint: .trailing).frame(width: width)
            Spacer(minLength: 0)
            LinearGradient(colors: [Theme.left.opacity(0), Theme.left], startPoint: .leading, endPoint: .trailing).frame(width: width)
        }
    }
}

/// The name and swap sign on the small video.
struct SmallVideoLabel: View {
    let side: StageSide, u: CGFloat
    var body: some View {
        ZStack {
            Text(side.label).font(Theme.display(18 * u)).foregroundStyle(.white)
                .shadow(color: Theme.shade.opacity(0.8), radius: 3)
                .padding(.leading, 8 * u).padding(.bottom, 4 * u)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            Image(systemName: "arrow.left.arrow.right").font(.system(size: 10 * u, weight: .bold)).foregroundStyle(.white)
                .frame(width: 22 * u, height: 22 * u).background(Theme.shade.opacity(0.75), in: Circle())
                .padding(6 * u).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }
}

extension Pictogram {
    /// Every move's key pose, by move id.
    static func all(_ choreo: Choreography, body: CGFloat) -> [Int: Pictogram] {
        choreo.moves.reduce(into: [:]) { $0[$1.id] = Pictogram(choreo.track.sample(at: $1.keyTime), body: body) }
    }
}

extension BeatGrid {
    /// Beats since the start, with the fraction towards the next one.
    func position(at t: Double) -> Double {
        let b = beats
        guard b.count > 1 else { return 0 }
        var lo = 0, hi = b.count
        while lo < hi { let m = (lo + hi) / 2; if b[m] <= t { lo = m + 1 } else { hi = m } }
        let i = min(max(lo - 1, 0), b.count - 2)
        return Double(i) + min(clamp((t - b[i]) / max(b[i + 1] - b[i], 0.01)), 0.999)
    }
}

extension PoseTrack {
    /// One joint at a time, nil where it isn't seen. Cheaper than `sample` for a trail.
    func joint(_ j: Joint, at t: Double) -> SIMD2<Float>? {
        guard t >= 0, let i = index(before: t), samples[i].isValid, samples[i].c[j.rawValue] > 0.3 else { return nil }
        let a = samples[i]
        guard i + 1 < samples.count, samples[i + 1].isValid else { return a.p[j.rawValue] }
        let b = samples[i + 1], u = Float(clamp((t - a.t) / max(b.t - a.t, 1e-6)))
        return a.p[j.rawValue] + (b.p[j.rawValue] - a.p[j.rawValue]) * u
    }
}

/// A spotlight beam, narrow and bright at the lamp, wide and gone at the floor.
enum Beam {
    static let pink = draw(255, 120, 176), blue = draw(88, 211, 242)
    private static func draw(_ r: Double, _ g: Double, _ b: Double) -> CGImage {
        let w = 208, h = 512
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            let v = Double(y) / Double(h), half = mix(8, 94, v), soft = mix(3, 12, v)
            for x in 0..<w {
                let a = (1 - v) * clamp((half - abs(Double(x) + 0.5 - Double(w) / 2)) / soft + 0.5), i = (y * w + x) * 4
                (px[i], px[i + 1], px[i + 2], px[i + 3]) = (UInt8(r * a), UInt8(g * a), UInt8(b * a), UInt8(255 * a))
            }
        }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}
