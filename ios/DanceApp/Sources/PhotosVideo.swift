// Choosing a video from Photos, for any screen that takes one. Hands back a private copy.

import PhotosUI
import SwiftUI

struct PickedVideo: Transferable, Identifiable, Hashable {
    let url: URL
    var id: URL { url }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { PickedVideo(url: try copy($0.file)) }
    }
    static func copy(_ file: URL) throws -> URL {
        let to = Scratch.file(file.pathExtension.isEmpty ? "mov" : file.pathExtension.lowercased())
        try FileManager.default.copyItem(at: file, to: to)
        return to
    }
    func discard() { try? FileManager.default.removeItem(at: url) }
}

private struct PhotosVideo: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var fetching: Bool
    let picked: (PickedVideo) -> Void
    @State private var item: PhotosPickerItem?
    @State private var failed = false

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $isPresented, selection: $item, matching: .videos)
            .onChange(of: item) { _, new in
                guard let new else { return }
                item = nil
                Task {
                    fetching = true
                    let video = try? await new.loadTransferable(type: PickedVideo.self)
                    fetching = false
                    if let video { picked(video) } else { failed = true }
                }
            }
            .alert("Couldn't get that video from Photos", isPresented: $failed) { Button("OK", role: .cancel) {} } message: {
                Text("If it's in iCloud, check your connection and try again.")
            }
    }
}

extension View {
    func photosVideo(_ isPresented: Binding<Bool>, fetching: Binding<Bool>, picked: @escaping (PickedVideo) -> Void) -> some View {
        modifier(PhotosVideo(isPresented: isPresented, fetching: fetching, picked: picked))
    }
}
