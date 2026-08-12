// Where takes live and how they're enumerated.
//
// Documents/Takes/<uuid>/{video.mov, take.json, summary.json, thumbnail.jpg}
//
// Documents (not Caches / tmp) because UIFileSharingEnabled exposes exactly this directory
// in Files.app — plugging the phone in and dragging a take onto a Mac is the export path
// that needs no code. The share sheet is the other one.

import AVFoundation
import Foundation
import UIKit

enum TakeStorage {
    static let videoFileName = "video.mov"
    static let documentFileName = "take.json"
    static let summaryFileName = "summary.json"
    static let thumbnailFileName = "thumbnail.jpg"

    static var takesDirectory: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Takes", isDirectory: true)
    }

    static func directory(for id: UUID) -> URL {
        takesDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    static func createDirectory(for id: UUID) throws -> URL {
        let dir = directory(for: id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func videoURL(in dir: URL) -> URL { dir.appendingPathComponent(videoFileName) }
    static func documentURL(in dir: URL) -> URL { dir.appendingPathComponent(documentFileName) }
    static func summaryURL(in dir: URL) -> URL { dir.appendingPathComponent(summaryFileName) }
    static func thumbnailURL(in dir: URL) -> URL { dir.appendingPathComponent(thumbnailFileName) }

    /// ISO-8601 dates and pretty-printed, sorted keys: these files get read by humans and
    /// by the Python side, and both benefit from a stable diffable layout.
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Write both the full document and the light summary index for one take.
    static func write(_ document: TakeDocument, to dir: URL) throws {
        let encoder = encoder()
        try encoder.encode(document).write(to: documentURL(in: dir), options: .atomic)
        try encoder.encode(document.summary).write(to: summaryURL(in: dir), options: .atomic)
    }

    static func loadDocument(from dir: URL) throws -> TakeDocument {
        try decoder().decode(TakeDocument.self, from: Data(contentsOf: documentURL(in: dir)))
    }

    /// Grab a still for the library row. Best-effort: a missing thumbnail is cosmetic.
    static func writeThumbnail(videoURL: URL, to dir: URL) async {
        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 400, height: 400)
        let time = CMTime(seconds: 0.3, preferredTimescale: 600)
        guard let cgImage = try? await generator.image(at: time).image,
            let data = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.8)
        else { return }
        try? data.write(to: thumbnailURL(in: dir), options: .atomic)
    }
}

@MainActor
final class TakeStore: ObservableObject {
    @Published private(set) var takes: [TakeSummary] = []
    @Published var loadError: String?

    init() {
        reload()
    }

    /// Next default name — "Take 7" — based on what's already on disk.
    func nextTakeName() -> String {
        "Take \(takes.count + 1)"
    }

    func reload() {
        let fm = FileManager.default
        guard
            let entries = try? fm.contentsOfDirectory(
                at: TakeStorage.takesDirectory, includingPropertiesForKeys: nil)
        else {
            takes = []
            return
        }
        let decoder = TakeStorage.decoder()
        takes =
            entries
            .filter(\.hasDirectoryPath)
            .compactMap { dir -> TakeSummary? in
                guard let data = try? Data(contentsOf: TakeStorage.summaryURL(in: dir)) else {
                    return nil
                }
                return try? decoder.decode(TakeSummary.self, from: data)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    func delete(_ summary: TakeSummary) {
        try? FileManager.default.removeItem(at: TakeStorage.directory(for: summary.id))
        reload()
    }

    /// Files to hand the share sheet for one take: the video and its pose JSON.
    func shareItems(for summary: TakeSummary) -> [URL] {
        let dir = TakeStorage.directory(for: summary.id)
        return [TakeStorage.videoURL(in: dir), TakeStorage.documentURL(in: dir)]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}
