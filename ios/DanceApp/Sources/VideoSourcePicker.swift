// "From Photos / From Files" for any screen that takes a video. Hands back a private copy.

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PickedVideo: Transferable, Identifiable, Hashable {
    let url: URL
    var title = "Video"
    var id: URL { url }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { PickedVideo(url: try copy($0.file)) }
    }
    static func copy(_ file: URL) throws -> URL {
        let ext = file.pathExtension.isEmpty ? "mov" : file.pathExtension.lowercased()
        let to = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
        try FileManager.default.copyItem(at: file, to: to)
        return to
    }
    func discard() { try? FileManager.default.removeItem(at: url) }
}

enum VideoOrigin { case photos, files }

private struct VideoSourcePicker: ViewModifier {
    @Binding var origin: VideoOrigin?
    @Binding var fetching: Bool
    let picked: (PickedVideo) -> Void
    let failed: (String) -> Void
    @State private var item: PhotosPickerItem?

    private func shows(_ o: VideoOrigin) -> Binding<Bool> {
        .init(get: { origin == o }, set: { if !$0, origin == o { origin = nil } })
    }
    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: shows(.photos), selection: $item, matching: .videos)
            .onChange(of: item) { _, new in
                guard let new else { return }
                item = nil
                Task {
                    fetching = true
                    let video = try? await new.loadTransferable(type: PickedVideo.self)
                    fetching = false
                    if let video { picked(video) } else { failed("Couldn't get that video from Photos.") }
                }
            }
            .fileImporter(isPresented: shows(.files), allowedContentTypes: [.movie]) { result in
                guard case .success(let url) = result else { return }
                Task {
                    fetching = true
                    let copy = await Task.detached { () -> URL? in
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        return try? PickedVideo.copy(url)
                    }.value
                    fetching = false
                    if let copy { picked(PickedVideo(url: copy, title: url.deletingPathExtension().lastPathComponent)) }
                    else { failed("Couldn't open that file.") }
                }
            }
    }
}

extension View {
    func videoSource(_ origin: Binding<VideoOrigin?>, fetching: Binding<Bool>,
                     picked: @escaping (PickedVideo) -> Void, failed: @escaping (String) -> Void) -> some View {
        modifier(VideoSourcePicker(origin: origin, fetching: fetching, picked: picked, failed: failed))
    }
}
