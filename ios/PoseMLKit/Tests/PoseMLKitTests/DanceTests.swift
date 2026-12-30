// The dance layer on synthetic motion: feature symmetries, scoring order, beats, clean-up,
// SimCC decode. Real-footage behaviour is covered by the posebench tool.

import CoreML
import XCTest

@testable import PoseMLKit

final class DanceTests: XCTestCase {
    /// A dancer whose arms and legs swing in a non-repeating pattern. `size` scales the body.
    func dancer(duration: Double = 24, size: Float = 1, phase: Double = 0, still: Bool = false,
                mirrored: Bool = false) -> PoseTrack {
        let samples = stride(from: 0.0, to: duration, by: 1.0 / 30).map { t0 -> PoseTrack.Sample in
            let t = still ? 0 : t0 + phase
            func dir(_ a: Double, _ l: Float) -> SIMD2<Float> { SIMD2(Float(sin(a)), Float(cos(a))) * l * 100 * size }
            var p = [SIMD2<Float>](repeating: .zero, count: Joint.count)
            func set(_ j: Joint, _ v: SIMD2<Float>) { p[j.rawValue] = v }
            let hip = SIMD2<Float>(500, 500), neck = hip + dir(.pi + 0.15 * sin(t * 1.3), 1)
            set(.hip, hip); set(.neck, neck); set(.head, neck + dir(.pi, 0.4))
            for (side, s) in [(0, Float(1)), (1, Float(-1))] {
                let k = Double(side) * 1.7
                let sh = neck + SIMD2(34 * s * size, 5), hp = hip + SIMD2(15 * s * size, 0)
                let a1 = 1.2 * sin(t * 2.1 + k) + 0.9 * sin(t * 0.7 + k), a2 = a1 + 1.1 * sin(t * 2.9 + 2 * k)
                let l1 = 0.4 * sin(t * 1.9 + k), l2 = l1 + 0.3 * sin(t * 1.1)
                let el = sh + dir(a1 * Double(s), 0.55), wr = el + dir(a2 * Double(s), 0.5)
                let kn = hp + dir(l1, 0.82), an = kn + dir(l2, 0.8)
                let js: [Joint] = side == 0
                    ? [.leftShoulder, .leftElbow, .leftWrist, .leftHip, .leftKnee, .leftAnkle]
                    : [.rightShoulder, .rightElbow, .rightWrist, .rightHip, .rightKnee, .rightAnkle]
                for (j, v) in zip(js, [sh, el, wr, hp, kn, an]) { set(j, v) }
            }
            if mirrored {
                let q = p
                for j in Joint.allCases { let v = q[j.mirrored.rawValue]; p[j.rawValue] = SIMD2(1000 - v.x, v.y) }
            }
            return .init(t: t0, p: p, c: [Float](repeating: 0.9, count: Joint.count))
        }
        return PoseTrack(width: 1000, height: 1000, duration: duration, samples: samples)
    }

    func median(_ player: PoseTrack, mirror: Bool? = nil) -> (q: Float, mirrored: Bool, lag: Double) {
        let c = Choreography(rawTrack: dancer(), beats: .metronome(duration: 24))
        XCTAssertGreaterThan(c.moves.count, 15)
        var scorer = MoveScorer(reference: FeatureSeries(track: c.track), mirror: mirror)
        let s = FeatureSeries(track: player)
        let r = c.moves.compactMap { scorer.score($0, player: s) }
        let q = r.map(\.quality).sorted()
        return (q[q.count / 2], r.last!.mirrored, r.last!.lag)
    }

    func testSameDanceScoresPerfectAtAnyBodySize() {
        XCTAssertEqual(Rating(quality: median(dancer(size: 0.5), mirror: false).q), .perfect)
        XCTAssertEqual(Rating(quality: median(dancer(size: 2), mirror: false).q), .perfect)
    }

    func testStandingStillAndWrongDanceDoNotScore() {
        XCTAssertLessThanOrEqual(Rating(quality: median(dancer(still: true)).q), .ok)
        XCTAssertLessThan(median(dancer(phase: 7.3)).q, 0.55)
    }

    func testDetectsMirroredAndUnmirroredPlayers() {
        let m = median(dancer(mirrored: true)), u = median(dancer())
        XCTAssertTrue(m.mirrored); XCTAssertEqual(Rating(quality: m.q), .perfect)
        XCTAssertFalse(u.mirrored); XCTAssertEqual(Rating(quality: u.q), .perfect)
    }

    func testLatePlayerIsForgivenAndMeasured() {
        let r = median(dancer(phase: -0.2), mirror: false)
        XCTAssertGreaterThanOrEqual(Rating(quality: r.q), .great)
        XCTAssertEqual(r.lag, 0.2, accuracy: 0.07)
    }

    func testMirrorAndRelabelAreInvolutions() {
        let f = FeatureSeries(track: dancer()).features[40]
        for g in [f.mirrored.mirrored, f.relabeled.relabeled] {
            for k in 0..<Limb.count { XCTAssertEqual(g.v[k].x, f.v[k].x); XCTAssertEqual(g.v[k].y, f.v[k].y) }
        }
    }

    func testCleaningBridgesShortGapsOnly() {
        var t = dancer(duration: 4)
        for i in 30..<36 { t.samples[i].p = []; t.samples[i].c = [] }   // 0.2 s
        for i in 60..<90 { t.samples[i].p = []; t.samples[i].c = [] }   // 1 s
        let c = t.cleaned()
        XCTAssertTrue(c.samples[33].isValid)
        XCTAssertFalse(c.samples[75].isValid)
        XCTAssertNil(c.sample(at: c.samples[75].t))
    }

    func testBeatTrackerFindsClickTrack() throws {
        let bpm = 124.0, sr = BeatTracker.sampleRate
        var x = [Float](repeating: 0, count: Int(sr * 20))
        for b in stride(from: 0.3, to: 19.5, by: 60 / bpm) {
            for i in 0..<800 { x[Int(b * sr) + i] += Float(sin(Double(i) * 0.6) * exp(-Double(i) / 150)) }
        }
        let g = try XCTUnwrap(BeatTracker.beats(in: x))
        XCTAssertEqual(g.bpm, bpm, accuracy: 1.5)
        let errors = g.beats.map { b -> Double in
            let k = ((b - 0.3) / (60 / bpm)).rounded(); return abs(b - 0.3 - k * 60 / bpm)
        }.sorted()
        XCTAssertLessThan(errors[errors.count / 2], 0.035)
    }

    func testSimCCDecodeIsSubBin() throws {
        let a = try MLMultiArray(shape: [1, 26, 384], dataType: .float16)
        a.withUnsafeMutableBytes { raw, strides in
            let p = raw.bindMemory(to: Float16.self)
            for j in 0..<26 { for i in 0..<384 {
                let d = Float(i) - (100.3 + Float(j))
                p[j * strides[1] + i] = Float16(0.8 * exp(-d * d / 18))
            } }
        }
        for (j, peak) in SimCC.peaks(a).enumerated() {
            XCTAssertEqual(peak.pos, 100.3 + Float(j), accuracy: 0.05)
            XCTAssertEqual(peak.score, 0.8, accuracy: 0.02)
        }
    }

    func testMainPersonPrefersCentreThenContinuity() {
        let centre = CGRect(x: 450, y: 300, width: 100, height: 400), edge = CGRect(x: 0, y: 260, width: 110, height: 440)
        XCTAssertEqual(DancerTracker.mainPerson([edge, centre], width: 1000, height: 1000), centre)
        XCTAssertEqual(DancerTracker.mainPerson([edge, centre], width: 1000, height: 1000, near: SIMD2(60, 480)), edge)
    }

    /// Submitted video: starts partway in, no usable audio, mirrored.
    func testAlignsAndScoresASubmittedVideo() throws {
        let c = Choreography(rawTrack: dancer(), beats: .metronome(duration: 24))
        var clip = dancer(mirrored: true)
        clip.samples = clip.samples.filter { $0.t >= 6 && $0.t < 18 }.map { .init(t: $0.t - 6, p: $0.p, c: $0.c) }
        clip.duration = 12
        let a = try XCTUnwrap(Aligner.align(routine: FeatureSeries(track: c.track), routineAudio: [],
                                            player: FeatureSeries(track: clip), playerAudio: []))
        XCTAssertEqual(a.offset, 6, accuracy: 0.05)
        XCTAssertTrue(a.isConfident); XCTAssertFalse(a.fromMusic)
        let p = Performance(choreo: c, player: clip, offset: a.offset)
        XCTAssertTrue(p.mirrored)
        XCTAssertGreaterThan(p.card.score, 9000)
        XCTAssertGreaterThan(p.skipped, 3)
        XCTAssertEqual(p.card.results.count + p.skipped, c.moves.count)
    }

    func testMusicAlignmentFindsOffset() throws {
        var g = SystemRandomNumberGenerator()
        let song = (0..<5000).map { _ in Float.random(in: 0...1, using: &g) > 0.93 ? Float.random(in: 1...4, using: &g) : 0 }
        let heard = song[1200..<3000].map { $0 + Float.random(in: 0...0.8, using: &g) }
        let best = try XCTUnwrap(Aligner.peaks(Aligner.musicScan(song, heard), apart: 0.1, count: 1).first)
        XCTAssertEqual(best.offset, 1200 / BeatTracker.frameRate, accuracy: 0.001)
    }

    func testTapChoosesTheNearestPerson() throws {
        let image = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        let m = DancerSuggestions.Moment(id: 0, time: 0, image: image, people: [
            CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.8), CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.3)], suggested: 0)
        XCTAssertEqual(m.person(at: CGPoint(x: 0.2, y: 0.5)), 0)
        XCTAssertEqual(m.person(at: CGPoint(x: 0.45, y: 0.5)), 1)   // overlapping: the smaller one
        XCTAssertEqual(m.person(at: CGPoint(x: 0.63, y: 0.5)), 0)   // just outside
        XCTAssertNil(m.person(at: CGPoint(x: 0.95, y: 0.5)))
    }

    // MARK: Learning and parts

    /// Tracked from the middle outwards, as the analyzer does it.
    func testScoutFindsTheSameMovesAsTheFinishedRoutine() {
        let track = dancer(), beats = BeatGrid.metronome(duration: 24)
        let final = Choreography(rawTrack: track, beats: beats)
        for pivot in [0, 300] {
            let scout = MoveScout()
            let order = Array(track.samples[pivot...]) + track.samples[..<pivot].reversed()
            var counts: [Int] = [], n = 0
            for (i, s) in order.enumerated() {
                if i == 100 { scout.begin(beats: beats) }      // the music arrives late
                n += scout.add(s, duration: 24).count
                counts.append(n)
            }
            XCTAssertEqual(n, final.moves.count)
            XCTAssertEqual(counts[99], 0)
            XCTAssertGreaterThan(counts[200], 2)
        }
    }

    func testScoutIgnoresStandingStill() {
        let scout = MoveScout()
        scout.begin(beats: .metronome(duration: 10))
        XCTAssertEqual(dancer(duration: 10, still: true).samples.reduce(0) { $0 + scout.add($1, duration: 10).count }, 0)
    }

    func testPartsMeetOnAnEightCount() {
        func parts(_ n: Int, missing: Set<Int> = []) -> [Range<Int>] {
            var c = Choreography(rawTrack: dancer(duration: 2), beats: BeatGrid(bpm: 120, beats: (0...200).map { Double($0) * 0.5 }, fromMusic: true))
            c.moves = (0..<200).filter { !missing.contains($0) }.prefix(n).enumerated().map { i, w in
                Move(id: i, start: Double(w), end: Double(w + 1), keyTime: Double(w) + 0.5, isGold: false, energy: 1)
            }
            return c.parts.map(\.moves)
        }
        XCTAssertEqual(parts(53), [0..<53, 0..<28, 28..<53, 41..<53])
        XCTAssertEqual(parts(53, missing: [3]).dropFirst().first, 0..<27)      // still on the eight-count
        XCTAssertEqual(parts(14), [0..<14, 0..<8, 8..<14])                      // the finish is the second half
        XCTAssertEqual(parts(9), [0..<9, 0..<4, 4..<9])
        XCTAssertEqual(parts(5), [0..<5])
        XCTAssertEqual(parts(0), [])
    }

    // MARK: What the results screen says

    /// One move every 1.5 s, with these ratings. `gold` and `lags` by position.
    private func summary(_ ratings: [Rating], gold: Set<Int> = [], lags: [Double] = [], timingKnown: Bool = true) -> RunSummary {
        let moves = ratings.indices.map {
            Move(id: $0, start: Double($0) * 1.5, end: Double($0) * 1.5 + 1.4, keyTime: Double($0) * 1.5 + 0.7, isGold: gold.contains($0), energy: 1)
        }
        let results = zip(moves, ratings).map { m, r in
            var s = MoveScore(quality: [0.2, 0.44, 0.54, 0.66, 0.8][r.rawValue], pose: 0, motion: 0, lag: 0, mirrored: false)
            if m.id < lags.count { s.lag = lags[m.id] }
            return MoveResult(m, s)
        }
        return RunSummary(results: results, moves: moves, timingKnown: timingKnown)
    }

    func testSummaryFindsTheStreakAndSpreadsItsPicks() {
        let s = summary([.good, .miss, .perfect, .perfect, .perfect, .great, .ok, .miss, .perfect, .good, .perfect], gold: [3])
        XCTAssertEqual(s.streak, [2, 3, 4, 5])
        XCTAssertEqual(s.best, [3, 8, 10])          // gold first; 2 and 4 are the same moment as 3
        XCTAssertEqual(s.weakest, [1, 7, 9])        // 6 is the same moment as 7
    }

    func testSummaryOfPerfectShortAndHopelessRuns() {
        let perfect = summary([.perfect, .perfect, .perfect])
        XCTAssertEqual(perfect.best, [0, 1, 2])     // too short to spread out
        XCTAssertEqual(perfect.weakest, [])
        let missed = summary([.miss, .miss, .miss, .miss])
        XCTAssertEqual(missed.streak, [])
        XCTAssertEqual(missed.weakest.count, 2)
        XCTAssertNil(missed.timing)
    }

    func testSummaryTiming() {
        let run = [Rating](repeating: .great, count: 8)
        XCTAssertEqual(summary(run, lags: [0, 0.05, -0.05, 0.02, 0, 0.1, 0, 0.4]).timing, .on)
        XCTAssertEqual(summary(run, lags: [Double](repeating: 0.2, count: 8)).timing, .late)
        XCTAssertEqual(summary(run, lags: [Double](repeating: -0.2, count: 8)).timing, .early)
        XCTAssertNil(summary(run, lags: [-0.3, 0.3, -0.35, 0.35, 0, -0.25, 0.25, 0]).timing)
        XCTAssertNil(summary(run, timingKnown: false).timing)
        XCTAssertNil(summary([.great, .great, .miss, .miss, .miss]).timing)
        XCTAssertNil(summary([Rating](repeating: .great, count: 6) + [Rating](repeating: .miss, count: 20)).timing)
    }
}
