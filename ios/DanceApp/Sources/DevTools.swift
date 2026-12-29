// Launch-argument hooks so the real app can be measured and tested without a person:
//   -bench                              per-stage latency on this device
//   -selftest <routine> <player> <off>  import, play and score with a video as the player
//   -submit <routine> <player>          import, then score the second video as a submission
//   -pick <video>                       open the dancer picker
//   -routine <video>                    import and open its screen
//   -gallery                            open the effects gallery on the first routine
//     -auto | -tune                     ... scoring by itself, or with the sliders open
//     -stills <t/rating/age/streak/score[/me][/skeleton],...>   ... holding each moment for 2 s
//   -dance [player]                     play the first routine, with its own video (or another) as the player
//   -cleanup <clips...>                 delete the test routines and the named clips
//   -play                               with the above: play the comparison and log its sync
// Paths are relative to Documents. Results print to stdout (devicectl --console / simctl).

import AVFoundation
import CoreML
import PoseMLKit
import SwiftUI

enum DevTools {
    static let args = ProcessInfo.processInfo.arguments
    static var isActive: Bool { ["-bench", "-selftest", "-submit", "-pick", "-routine", "-gallery", "-dance"].contains(where: args.contains) }

    @MainActor static func runIfRequested(library: RoutineLibrary) async {
        if args.contains("-bench") { await bench() }
        if args.contains("-gallery") {
            if library.routines.isEmpty { await library.importSamplesIfNeeded() }
            guard let r = library.routines.first else { return say("gallery needs a routine") }
            present(EffectsGallery(routine: r).environment(library).preferredColorScheme(.dark))
            say("gallery open")
        }
        if args.contains("-dance"), let r = library.routines.first {
            let player = value("-dance").flatMap { $0.hasSuffix(".mp4") ? URL.documentsDirectory.appending(path: $0) : nil }
            present(GameView(routine: r, simulated: (player ?? library.videoURL(r), 0)) { report($0, moves: r.moveCount) }
                .environment(library).preferredColorScheme(.dark))
        }
        if args.contains("-cleanup") {
            let mine = library.routines.filter { $0.title == "Self test" }
            mine.forEach(library.delete)
            // Only files named on the command line: the folder is shared with the user.
            let clips = args.filter { $0.hasSuffix(".mp4") }.map { URL.documentsDirectory.appending(path: $0) }
            clips.forEach { try? FileManager.default.removeItem(at: $0) }
            say("cleanup removed \(mine.count) routines, \(clips.count) clips; left \(library.routines.map(\.title))")
        }
        if let i = args.firstIndex(of: "-selftest"), args.count > i + 3 {
            await selfTest(library, args[i + 1], args[i + 2], Double(args[i + 3]) ?? 0)
        }
        if let i = args.firstIndex(of: "-submit"), args.count > i + 2 { await submit(library, args[i + 1], args[i + 2]) }
        if let i = args.firstIndex(of: "-routine"), args.count > i + 1,
            let r = await library.add(video: .documentsDirectory.appending(path: args[i + 1]), title: "Self test") {
            library.record(score: 7421, for: r.id)
            present(NavigationStack { RoutineView(id: r.id) }.environment(library).preferredColorScheme(.dark).tint(Theme.right))
            say("routine open")
        }
        if let i = args.firstIndex(of: "-pick"), args.count > i + 1 {
            present(DancerPickerView(video: .documentsDirectory.appending(path: args[i + 1]), prompt: "Who should you dance as?",
                                     alwaysAsk: true, chosen: { say("picked \($0.map { "\($0)" } ?? "nobody")") }, cancel: {})
                .preferredColorScheme(.dark).tint(Theme.right))
        }
    }

    static func value(_ flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }

    static func say(_ s: String) { print("DANCE " + s); fflush(stdout) }

    static func bench() async {
        await Task.detached(priority: .userInitiated) {
            guard let url = Bundle.main.url(forResource: "rtmpose_m", withExtension: "mlmodelc") else { return say("no model") }
            var frame: CVPixelBuffer?
            CVPixelBufferCreate(nil, 720, 1280, kCVPixelFormatType_32BGRA,
                [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &frame)
            for (name, units) in [("ane", MLComputeUnits.cpuAndNeuralEngine), ("gpu", .cpuAndGPU)] {
                do {
                    let load = CACurrentMediaTime()
                    let model = try RTMPoseModel(url: url, computeUnits: units)
                    let loadMs = (CACurrentMediaTime() - load) * 1000
                    var w: [Double] = [], i: [Double] = [], d: [Double] = [], all: [Double] = []
                    for n in 0..<330 {
                        let t = CACurrentMediaTime()
                        _ = try model.infer(frame!, crop: CropRect(cx: 360, cy: 640, w: 700, h: 933))
                        if n >= 30 {
                            all.append((CACurrentMediaTime() - t) * 1000)
                            w.append(model.lastWarpMs); i.append(model.lastInferMs); d.append(model.lastDecodeMs)
                        }
                    }
                    func p(_ v: [Double], _ q: Double) -> Double { v.sorted()[Int(Double(v.count - 1) * q)] }
                    say(String(format: "bench %@ load %.0f ms | total p50 %.2f p95 %.2f p99 %.2f | warp %.2f infer %.2f decode %.3f",
                               name, loadMs, p(all, 0.5), p(all, 0.95), p(all, 0.99), p(w, 0.5), p(i, 0.5), p(d, 0.5)))
                } catch { say("bench \(name) failed: \(error)") }
            }
            say("bench done")
        }.value
    }

    @MainActor static func selfTest(_ library: RoutineLibrary, _ routine: String, _ player: String, _ offset: Double) async {
        let docs = URL.documentsDirectory
        let t = CACurrentMediaTime()
        guard let r = await library.add(video: docs.appending(path: routine), title: "Self test") else {
            return say("selftest import failed: \(library.error ?? "?")")
        }
        say(String(format: "selftest import %.1fs video in %.2fs, %d moves, %.0f bpm", r.duration, CACurrentMediaTime() - t, r.moveCount, r.bpm))
        let view = GameView(routine: r, simulated: (docs.appending(path: player), offset)) { engine in
            report(engine, moves: r.moveCount)
        }.environment(library).preferredColorScheme(.dark)
        present(view)
    }

    @MainActor static func report(_ engine: GameEngine, moves: Int) {
        let h = Rating.allCases.map { r in engine.card.results.filter { $0.rating == r }.count }
        say("selftest score \(engine.card.score) stars \(engine.card.stars) scored \(engine.card.results.count)/\(moves) miss..perfect \(h) combo \(engine.card.bestCombo)")
        say(String(format: "selftest pose %.1f ms, %.0f fps", engine.poseMs, engine.poseFPS))
        if let f = engine.attempt?.footage {
            say(String(format: "selftest recording %.1fs, %d poses, offset %.3f, mirrored %@", f.track.duration, f.track.samples.count,
                       engine.attempt!.offset, "\(engine.attempt!.mirrored)"))
        } else { say("selftest recording missing") }
        say("selftest done")
    }

    @MainActor static func submit(_ library: RoutineLibrary, _ routine: String, _ player: String) async {
        let docs = URL.documentsDirectory
        guard let r = await library.add(video: docs.appending(path: routine), title: "Self test"),
            let copy = try? PickedVideo.copy(docs.appending(path: player)) else { return say("submit failed: \(library.error ?? "?")") }
        let t = CACurrentMediaTime()
        present(SubmitView(routine: r, video: PickedVideo(url: copy)) { a in
            say(String(format: "submit score %d stars %d scored %d skipped %d offset %.3f timing %@ recognised %@ in %.1fs", a.card.score, a.card.stars,
                       a.card.results.count, a.skipped, a.offset, "\(a.timingKnown)", "\(a.recognised)", CACurrentMediaTime() - t))
            say("submit done")
        }.environment(library).preferredColorScheme(.dark))
    }

    @MainActor static func present(_ view: some View) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let host = UIHostingController(rootView: view)
        host.modalPresentationStyle = .fullScreen
        scene?.keyWindow?.rootViewController?.present(host, animated: false)
    }
}
