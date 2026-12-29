// Imported routines on disk: Documents/Routines/<id>/{video.*, routine.json, thumb.jpg}

import AVFoundation
import Observation
import PoseMLKit
import SwiftUI

struct Routine: Codable, Identifiable, Hashable {
    var id: UUID
    var title: String
    var videoFile: String
    var duration: Double
    var bpm: Double
    var moveCount: Int
    var bestScore: Int = 0

    static func == (a: Routine, b: Routine) -> Bool { a.id == b.id && a.bestScore == b.bestScore && a.moveCount == b.moveCount && a.duration == b.duration }
    func hash(into h: inout Hasher) { h.combine(id) }
}

@MainActor @Observable
final class RoutineLibrary {
    struct Job { var title: String; var progress = 0.0; var fps = 0.0; var pose: DancerPose?; var size = CGSize(width: 9, height: 16) }

    private(set) var routines: [Routine] = []
    private(set) var job: Job?
    var error: String?

    private static let root = URL.documentsDirectory.appending(path: "Routines")

    init() {
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        load()
    }

    func folder(_ r: Routine) -> URL { Self.root.appending(path: r.id.uuidString) }
    func videoURL(_ r: Routine) -> URL { folder(r).appending(path: r.videoFile) }
    func thumbnail(_ r: Routine) -> UIImage? {
        UIImage(contentsOfFile: folder(r).appending(path: "thumb.jpg").path)
    }
    func choreography(_ r: Routine) throws -> Choreography {
        try JSONDecoder().decode(Choreography.self, from: Data(contentsOf: folder(r).appending(path: "routine.json")))
    }

    private func load() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: [.creationDateKey])) ?? []
        routines = dirs.compactMap { dir -> (Date, Routine)? in
            guard let data = try? Data(contentsOf: dir.appending(path: "info.json")),
                let r = try? JSONDecoder().decode(Routine.self, from: data) else { return nil }
            let date = (try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return (date, r)
        }.sorted { $0.0 > $1.0 }.map(\.1)
    }

    private func save(_ r: Routine) {
        try? JSONEncoder().encode(r).write(to: folder(r).appending(path: "info.json"), options: .atomic)
    }

    func record(score: Int, for id: UUID) {
        guard let i = routines.firstIndex(where: { $0.id == id }), score > routines[i].bestScore else { return }
        routines[i].bestScore = score
        save(routines[i])
    }

    func delete(_ r: Routine) {
        try? FileManager.default.removeItem(at: folder(r))
        routines.removeAll { $0.id == r.id }
    }

    /// Copies the video in and turns it into a routine. `dancer` nil = the central one.
    /// Returns nil (with `error` set) on failure.
    @discardableResult
    func add(video source: URL, title: String, dancer: DancerChoice? = nil) async -> Routine? {
        guard job == nil else { return nil }
        job = Job(title: title)
        defer { job = nil }
        let id = UUID()
        let dir = Self.root.appending(path: id.uuidString)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = "video." + (source.pathExtension.isEmpty ? "mov" : source.pathExtension.lowercased())
            try FileManager.default.copyItem(at: source, to: dir.appending(path: file))
            var r = Routine(id: id, title: title, videoFile: file, duration: 0, bpm: 0, moveCount: 0)
            try await learn(&r, dancer: dancer)
            routines.insert(r, at: 0)
            return r
        } catch {
            try? FileManager.default.removeItem(at: dir)
            self.error = error.localizedDescription
            return nil
        }
    }

    /// Rebuild a routine around a different dancer. Keeps the old one if that fails.
    func relearn(_ old: Routine, dancer: DancerChoice?) async {
        guard job == nil else { return }
        job = Job(title: old.title)
        defer { job = nil }
        do {
            var r = old
            r.bestScore = 0   // it's a different dance now
            try await learn(&r, dancer: dancer)
            if let i = routines.firstIndex(where: { $0.id == r.id }) { routines[i] = r }
        } catch { self.error = error.localizedDescription }
    }

    private func learn(_ r: inout Routine, dancer: DancerChoice?) async throws {
        let video = videoURL(r), dir = folder(r)
        let engines = try await Engines.shared.value
        async let beats = BeatTracker.analyze(url: video)
        let started = Date()
        var frames = 0, lastUI = Date.distantPast
        let track = try await engines.analyzer.analyze(url: video, choice: dancer) { [weak self] progress, pose in
            frames += 1
            guard Date().timeIntervalSince(lastUI) > 0.05 else { return }
            lastUI = Date()
            let fps = Double(frames) / max(Date().timeIntervalSince(started), 0.001)
            Task { @MainActor [weak self] in
                self?.job?.progress = progress
                self?.job?.fps = fps
                if let pose { self?.job?.pose = pose }
            }
        }
        let choreo = Choreography(rawTrack: track, beats: try await beats)
        guard !choreo.moves.isEmpty else {
            throw NSError(domain: "Dance", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "There wasn't enough dancing in that video to build a routine."])
        }
        try JSONEncoder().encode(choreo).write(to: dir.appending(path: "routine.json"), options: .atomic)
        await Self.writeThumbnail(video: video, at: choreo.moves[choreo.moves.count / 3].keyTime,
                                  to: dir.appending(path: "thumb.jpg"))
        (r.duration, r.moveCount) = (track.duration, choreo.moves.count)
        r.bpm = choreo.beats.fromMusic ? choreo.beats.bpm : 0
        save(r)
    }

    private static func writeThumbnail(video: URL, at t: Double, to out: URL) async {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 720, height: 720)
        guard let image = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image else { return }
        try? UIImage(cgImage: image).jpegData(compressionQuality: 0.8)?.write(to: out)
    }

    /// First launch: turn any bundled sample videos into routines so there's something to play.
    func importSamplesIfNeeded() async {
        let key = "importedSamples"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let samples = (Bundle.main.urls(forResourcesWithExtension: "mp4", subdirectory: "Samples") ?? [])
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        var ok = true
        for url in samples {
            ok = await add(video: url, title: url.deletingPathExtension().lastPathComponent) != nil && ok
        }
        if ok { UserDefaults.standard.set(true, forKey: key) }
    }
}
