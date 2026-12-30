// A learned video, ready to dance. It lives as long as its screen does: nothing is saved.

import AVFoundation
import Observation
import PoseMLKit
import SwiftUI

struct Routine {
    let video: URL
    private(set) var choreo: Choreography
    let camera: FollowCam
    /// The stretch of video to play when dancing one part; nil for all of it.
    private(set) var span: ClosedRange<Double>?

    init(video: URL, choreo: Choreography) {
        (self.video, self.choreo) = (video, choreo)
        camera = FollowCam(track: choreo.track)
    }

    /// Just this part. The moves keep their ids and times, and the whole dance stays in the
    /// track, so a video of someone doing all of it can still be lined up.
    func only(_ part: RoutinePart) -> Routine {
        guard part.kind != .full else { return self }
        var r = self
        r.choreo.moves = Array(choreo.moves[part.moves])
        // Time to catch the beat first, and to finish a late last move.
        r.span = max(0, r.choreo.moves.first!.start - 2)...min(choreo.track.duration, r.choreo.moves.last!.end + 0.7)
        return r
    }
}

extension RoutinePart {
    var name: String {
        switch kind {
        case .full: "Full routine"
        case .firstHalf: "First half"
        case .secondHalf: "Second half"
        case .bigFinish: "Big finish"
        }
    }
}

/// This session's videos: copies of what was picked, and recordings of the player.
enum Scratch {
    static let folder = URL.temporaryDirectory.appending(path: "Session")
    static func file(_ ext: String) -> URL { folder.appending(path: "\(UUID().uuidString).\(ext)") }
    static func removeOldRoutines() {
        // Versions before 2026-12-29 saved routines here. Nothing else in Documents is touched.
        try? FileManager.default.removeItem(at: .documentsDirectory.appending(path: "Routines"))
    }
    /// At launch: nothing carries over from last time.
    static func empty() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
}

/// Turns a video into a routine, showing its work.
@MainActor @Observable
final class Learner {
    let feed = TrackingFeed()
    /// Key poses found so far, newest last.
    private(set) var found: [Pictogram] = []
    private(set) var foundAt = Date.distantPast

    func learn(_ video: URL, dancer: DancerChoice?) async throws -> Routine {
        let engines = try await Engines.shared.value
        let scout = MoveScout()
        let beats = Task.detached { () -> BeatGrid in
            let grid = try await BeatTracker.analyze(url: video)
            scout.begin(beats: grid)
            return grid
        }
        let show = feed.listener()
        let track = try await engines.analyzer.analyze(url: video, choice: dancer) { frame in
            show(frame)
            let new = scout.add(.init(t: frame.time, p: frame.pose?.points ?? [], c: frame.pose?.confidence ?? []), duration: frame.duration)
            if !new.isEmpty { Task { @MainActor in self.add(new) } }
        }
        let grid = try await beats.value
        let routine = await Task.detached { Routine(video: video, choreo: Choreography(rawTrack: track, beats: grid)) }.value
        guard !routine.choreo.moves.isEmpty else {
            throw NSError(domain: "Dance", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "There wasn't enough dancing in that video to build a routine."])
        }
        return routine
    }

    private func add(_ poses: [PoseTrack.Sample]) {
        let body = feed.frame?.camera.bodyHeight ?? 0
        found += poses.compactMap { p in
            let y = p.p.indices.filter { p.c[$0] > 0.3 }.map { p.p[$0].y }
            return Pictogram(p, body: max(body, CGFloat((y.max() ?? 1) - (y.min() ?? 0)) / 1.2))
        }
        foundAt = .now
    }
}
