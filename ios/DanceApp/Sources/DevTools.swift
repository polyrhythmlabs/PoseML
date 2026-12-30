// Launch-argument hooks so the real app can be measured and tested without a person:
//   -bench                              per-stage latency on this device
//   -learn <video>                      learn a video, then ready to dance
//   -pick <video>                       open the dancer picker
//   -selftest <routine> <player> <off>  learn, play and score with a video as the player
//   -submit <routine> <player>          learn, then score the second video as a submission
//   -gallery                            open the effects gallery on the sample routine
//     -auto | -tune                     ... scoring by itself, or with the sliders open
//     -stills <t/rating/age/streak/score[/me][/skeleton][/flip],...>   ... holding each moment for 2 s
//   -dance [player]                     play the sample routine, with its own video (or another) as the player
//   -results <great|rough|missed>       a made-up performance of the sample routine, danced by its own video
//     -hold <seconds>                   ... with the reveal held at this moment
//   -cleanup <clips...>                 delete the named clips from Documents
//   -part <firstHalf|secondHalf|bigFinish>   with -selftest, -submit, -dance or -results: just this part
//   -play                               with -dance, -selftest, -submit or -results: open the replay and log its sync
// Paths are relative to Documents; `sample` is the first video in Samples. Learning the sample
// for these is cached (Caches/dev), so they open at once the second time. Results print to
// stdout (devicectl --console / simctl).

import AVFoundation
import CoreML
import PoseMLKit
import SwiftUI

enum DevTools {
    static let args = ProcessInfo.processInfo.arguments
    static var isActive: Bool { ["-bench", "-selftest", "-submit", "-pick", "-learn", "-gallery", "-dance", "-results"].contains(where: args.contains) }

    @MainActor static func runIfRequested() async {
        if args.contains("-bench") { await bench() }
        if args.contains("-gallery"), let r = await sample() {
            present(EffectsGallery(routine: r))
            say("gallery open")
        }
        if args.contains("-dance"), let r = await sample().map(part) {
            let player = value("-dance").flatMap { $0.hasSuffix(".mp4") ? URL.documentsDirectory.appending(path: $0) : nil }
            present(GameView(routine: r, simulated: (player ?? r.video, 0)) { report($0) })
        }
        if args.contains("-results"), let r = await sample().map(part) {
            present(ResultsView(attempt: madeUp(value("-results") ?? "great", r), choreo: r.choreo,
                                routineVideo: r.video, again: { say("again") }, done: { say("done") }))
        }
        if args.contains("-cleanup") {
            // Only files named on the command line: the folder is shared with the user.
            let clips = args.filter { $0.hasSuffix(".mp4") }.map { URL.documentsDirectory.appending(path: $0) }
            clips.forEach { try? FileManager.default.removeItem(at: $0) }
            say("cleanup removed \(clips.count) clips")
        }
        if let i = args.firstIndex(of: "-selftest"), args.count > i + 3, let r = await learn(args[i + 1]).map(part) {
            present(GameView(routine: r, simulated: (file(args[i + 2]), Double(args[i + 3]) ?? 0)) { report($0) })
        }
        if let i = args.firstIndex(of: "-submit"), args.count > i + 2 { await submit(args[i + 1], args[i + 2]) }
        if let name = value("-learn"), let copy = try? PickedVideo.copy(file(name)) {
            present(LearnView(video: PickedVideo(url: copy)) { say("closed") })
        }
        if let name = value("-pick") {
            present(DancerPickerView(video: file(name), prompt: "Who should you dance as?", alwaysAsk: true,
                                     chosen: { say("picked \($0.map { "\($0)" } ?? "nobody")") }, cancel: { say("cancelled") }))
        }
    }

    private static func file(_ name: String) -> URL {
        name == "sample" ? sampleVideo ?? .documentsDirectory : .documentsDirectory.appending(path: name)
    }
    private static var sampleVideo: URL? {
        Bundle.main.urls(forResourcesWithExtension: "mp4", subdirectory: "Samples")?.min { $0.lastPathComponent < $1.lastPathComponent }
    }

    @MainActor private static func learn(_ name: String) async -> Routine? {
        let t = CACurrentMediaTime()
        do {
            let r = try await Learner().learn(file(name), dancer: nil)
            say(String(format: "learned %.1fs video in %.2fs, %d moves, %.0f bpm", r.choreo.track.duration, CACurrentMediaTime() - t, r.choreo.moves.count, r.choreo.beats.bpm))
            return r
        } catch { say("learning failed: \(error.localizedDescription)"); return nil }
    }

    /// The bundled sample, learned once.
    @MainActor private static func sample() async -> Routine? {
        guard let video = sampleVideo else { say("no video in Samples"); return nil }
        let cache = URL.cachesDirectory.appending(path: "dev/\(video.lastPathComponent).json")
        if let d = try? Data(contentsOf: cache), let c = try? JSONDecoder().decode(Choreography.self, from: d) { return Routine(video: video, choreo: c) }
        say("learning the sample")
        guard let r = await learn("sample") else { return nil }
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(r.choreo).write(to: cache)
        return r
    }

    private static func part(_ r: Routine) -> Routine {
        r.choreo.parts.first { $0.kind.rawValue == value("-part") }.map(r.only) ?? r
    }

    /// The mockup's performances (design/stage.js), for looking at the results without dancing.
    private static func madeUp(_ kind: String, _ routine: Routine) -> Attempt {
        let choreo = routine.choreo
        let script = [2, 3, 3, 4, 3, 4, 4, 3, 4, 4, 4, 3, 4, 4, 4, 4, 4, 4, 3, 4, 1, 3, 0, 2, 3, 4, 3, 4, 4, 4, 4, 3, 4, 4]
        var card = ScoreCard(moves: choreo.moves), golds = 0
        for (i, m) in choreo.moves.enumerated() {
            var r = script[i % script.count]
            if m.isGold { r = [4, 3, 4, 0, 4][golds % 5]; golds += 1 }
            if kind == "rough" { r = max(0, r - 1 - (i % 3 == 0 ? 1 : 0) - (i % 7 == 2 ? 1 : 0)) }
            if kind == "missed" { r = i % 9 == 4 ? 2 : 0 }
            card.add(MoveResult(m, MoveScore(quality: [0.2, 0.44, 0.54, 0.66, 0.8][r], pose: 0, motion: 0, lag: 0, mirrored: false)))
        }
        return Attempt(card: card, isLive: true, footage: (routine.video, choreo.track), span: routine.span)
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

    @MainActor static func report(_ engine: GameEngine) {
        let h = Rating.allCases.map { r in engine.card.results.filter { $0.rating == r }.count }
        say("selftest score \(engine.card.score) stars \(engine.card.stars) scored \(engine.card.results.count)/\(engine.choreo.moves.count) miss..perfect \(h) combo \(engine.card.bestCombo)")
        say(String(format: "selftest pose %.1f ms, %.0f fps", engine.poseMs, engine.poseFPS))
        if let f = engine.attempt?.footage {
            say(String(format: "selftest recording %.1fs, %d poses, offset %.3f, mirrored %@", f.track.duration, f.track.samples.count,
                       engine.attempt!.offset, "\(engine.attempt!.mirrored)"))
        } else { say("selftest recording missing") }
        say("selftest done")
    }

    @MainActor static func submit(_ routine: String, _ player: String) async {
        guard let r = await learn(routine).map(part), let copy = try? PickedVideo.copy(file(player)) else { return say("submit failed") }
        let t = CACurrentMediaTime()
        present(SubmitView(routine: r, video: PickedVideo(url: copy), close: { say("closed") }) { a in
            say(String(format: "submit score %d stars %d scored %d skipped %d offset %.3f timing %@ recognised %@ in %.1fs", a.card.score, a.card.stars,
                       a.card.results.count, a.skipped, a.offset, "\(a.timingKnown)", "\(a.recognised)", CACurrentMediaTime() - t))
            say("submit done")
        })
    }

    @MainActor static func present(_ view: some View) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let host = UIHostingController(rootView: view.preferredColorScheme(.dark).tint(Theme.right))
        host.modalPresentationStyle = .fullScreen
        scene?.keyWindow?.rootViewController?.present(host, animated: false)
    }
}
