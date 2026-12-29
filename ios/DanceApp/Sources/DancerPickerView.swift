// Tap the dancer to follow. Opens on the clearest moment with the central dancer selected, and
// skips itself when there's only one person to choose.

import PoseMLKit
import SwiftUI

struct DancerPickerView: View {
    let video: URL
    let prompt: String
    var alwaysAsk = false
    let chosen: (DancerChoice?) -> Void
    let cancel: () -> Void
    @State private var found: DancerSuggestions?
    @State private var moment = 0
    @State private var person: Int?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button("Cancel", action: cancel)
                Spacer()
            }
            if let found, !found.moments.isEmpty {
                Text(prompt).font(.title2.bold()).multilineTextAlignment(.center)
                stage(found.moments[moment])
                if found.moments[moment].people.isEmpty {
                    Text("Nobody is clearly visible here. Try another moment.").foregroundStyle(.secondary)
                } else {
                    Text(person == nil ? "Tap the dancer to follow" : "Tap someone else to switch").foregroundStyle(.secondary)
                }
                filmstrip(found)
                Button { if let person { chosen(found.moments[moment].choice(person)) } } label: {
                    Text("Follow this dancer").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(person == nil)
            } else if let failure {
                ContentUnavailableView("Couldn't read this video", systemImage: "exclamationmark.triangle", description: Text(failure))
            } else {
                Spacer(); ProgressView("Finding the dancers").controlSize(.large); Spacer()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.ink)
        .task { await load() }
    }

    private func load() async {
        guard found == nil else { return }
        do {
            let engines = try await Engines.shared.value
            let s = try await engines.analyzer.suggest(url: video)
            guard !Task.isCancelled else { return }
            if !alwaysAsk, !s.hasSeveralPeople { return chosen(s.choice) }
            guard !s.moments.isEmpty else { failure = "No frames could be read."; return }
            moment = s.best; person = s.moments[s.best].suggested
            found = s
        } catch { failure = error.localizedDescription }
    }

    private func stage(_ m: DancerSuggestions.Moment) -> some View {
        Image(decorative: m.image, scale: 1).resizable().scaledToFit()
            .overlay {
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        ForEach(m.people.indices, id: \.self) { i in
                            let b = m.people[i], on = i == person
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(on ? Theme.right : .white.opacity(0.75), lineWidth: on ? 4 : 1.5)
                                .frame(width: b.width * geo.size.width, height: b.height * geo.size.height)
                                .offset(x: b.minX * geo.size.width, y: b.minY * geo.size.height)
                                .accessibilityElement()
                                .accessibilityLabel("Dancer \(i + 1)")
                                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                                .accessibilityAction { person = i }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture { p in
                        if let i = m.person(at: CGPoint(x: p.x / geo.size.width, y: p.y / geo.size.height)) { person = i }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .frame(maxHeight: .infinity)
    }

    private func filmstrip(_ s: DancerSuggestions) -> some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(s.moments) { m in
                        Button { moment = m.id; person = m.suggested } label: {
                            Image(decorative: m.image, scale: 1).resizable().scaledToFill()
                                .frame(width: 58, height: 58).clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(m.id == moment ? Theme.right : .clear, lineWidth: 3))
                        }
                        .buttonStyle(.plain).id(m.id).accessibilityLabel("Moment at \(Int(m.time)) seconds")
                    }
                }
                .padding(3)
            }
            .onAppear { scroll.scrollTo(moment, anchor: .center) }
        }
        .frame(height: 64)
    }
}
