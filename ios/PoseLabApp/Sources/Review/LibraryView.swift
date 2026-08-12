// The take list. Each row leads to the reviewer; the subtitle carries the two numbers
// worth seeing before you open anything — how much of the take found a pose, and how fast
// the pipeline actually ran.

import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var store: TakeStore
    @State private var share: SharePayload?

    var body: some View {
        Group {
            if store.takes.isEmpty {
                ContentUnavailableView(
                    "No takes yet", systemImage: "video.badge.plus",
                    description: Text("Record one on the Record tab."))
            } else {
                List {
                    ForEach(store.takes) { take in
                        NavigationLink(value: take) {
                            TakeRow(take: take)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.delete(take)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                share = SharePayload(urls: store.shareItems(for: take))
                            } label: {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .tint(.blue)
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Takes")
        .sheet(item: $share) { ShareSheet(items: $0.urls) }
        .refreshable { store.reload() }
    }
}

private struct TakeRow: View {
    let take: TakeSummary

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 3) {
                Text(take.name).font(.headline)
                Text(take.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(String(format: "%.1fs", take.durationSeconds))
                    Text("·")
                    Text("\(take.sampleCount) poses")
                    Text("·")
                    Text("\(Int(take.coverage * 100))%")
                        .foregroundStyle(coverageColor)
                    Text("·")
                    Text(String(format: "%.0f fps", take.inferenceFPS))
                }
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var coverageColor: Color {
        switch take.coverage {
        case 0.95...: .green
        case 0.7..<0.95: .orange
        default: .red
        }
    }

    @ViewBuilder private var thumbnail: some View {
        let url = TakeStorage.thumbnailURL(in: TakeStorage.directory(for: take.id))
        if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 44, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(.quaternary)
                .frame(width: 44, height: 64)
                .overlay(Image(systemName: "figure.dance").foregroundStyle(.secondary))
        }
    }
}
