// Tap the dancer to follow. Opens on the clearest moment with the central dancer selected, and
// skips itself when there's only one person to choose. The light is on whoever is selected.

import AVFoundation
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
    @State private var first: CGImage?

    var body: some View {
        if let failure {
            StageCard {
                Text("Couldn't read this video").font(Theme.display(34)).multilineTextAlignment(.center)
                Text(failure).multilineTextAlignment(.center)
                Button("Close", action: cancel).buttonStyle(StageButton(main: true))
            }
            .font(Theme.body(17)).foregroundStyle(Theme.cream)
        } else if let found {
            GeometryReader { geo in
                let s = geo.safeAreaInsets
                let l = StageLayout(size: CGSize(width: geo.size.width + s.leading + s.trailing, height: geo.size.height + s.top + s.bottom), safe: s)
                picker(found, l).frame(width: l.size.width, height: l.size.height).ignoresSafeArea()
            }
            .background(Theme.ink.ignoresSafeArea())
            .font(Theme.body(15)).foregroundStyle(Theme.cream)
            .statusBarHidden().persistentSystemOverlays(.hidden)
        } else {
            RoomScreen(close: cancel) { _, size, _ in
                if let first {
                    Image(decorative: first, scale: 1).resizable().scaledToFill().frame(width: size.width, height: size.height).clipped()
                    Theme.shade.opacity(0.7)
                }
            } foot: { l in
                Text("Finding the dancers").font(Theme.display(46 * l.u)).lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 48 * l.u)     // where learning's title will be
            }
            .task { await load() }
        }
    }

    private func load() async {
        let maker = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        maker.appliesPreferredTrackTransform = true
        maker.maximumSize = CGSize(width: 960, height: 960)
        first = try? await maker.image(at: .zero).image
        do {
            let engines = try await Engines.shared.value
            let s = try await engines.analyzer.suggest(url: video)
            guard !Task.isCancelled else { return }
            if !alwaysAsk, !s.hasSeveralPeople { return chosen(s.earliest) }
            guard !s.moments.isEmpty else { failure = "No frames could be read."; return }
            moment = s.best; person = s.moments[s.best].suggested
            found = s
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }

    // MARK: Layout

    @ViewBuilder private func picker(_ s: DancerSuggestions, _ l: StageLayout) -> some View {
        let u = l.u, m = s.moments[moment]
        // On its side, the picture takes the left half.
        let wide = l.size.width > l.size.height
        let parts = Group {
            stage(m, u).frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, l.top + (wide ? 16 : 74) * u).padding(.bottom, wide ? l.bottom + 16 * u : 0)
            VStack(alignment: .leading, spacing: 0) {
                Text(prompt).font(Theme.display(40 * u)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(m.people.isEmpty ? "Nobody is clearly visible here. Try another moment."
                     : person == nil ? "Tap the dancer to follow." : "Tap someone else to switch.")
                    .foregroundStyle(Theme.soft).padding(.top, 8 * u)
                filmstrip(s, u).padding(.top, 18 * u)
                Button("Follow this dancer") { if let person { chosen(m.choice(person)) } }
                    .buttonStyle(StageButton(main: true)).disabled(person == nil).opacity(person == nil ? 0.4 : 1)
                    .padding(.top, 20 * u)
            }
            .padding(.leading, (wide ? 0 : l.left) + 20 * u).padding(.trailing, l.right + 20 * u).padding(.bottom, l.bottom + 20 * u)
            .frame(maxWidth: .infinity, maxHeight: wide ? .infinity : nil, alignment: .bottomLeading)
        }
        ZStack(alignment: .topTrailing) {
            if wide { HStack(spacing: 20 * u) { parts } } else { VStack(spacing: 20 * u) { parts } }
            Button("Cancel", systemImage: "xmark", action: cancel).buttonStyle(StageIconButton())
                .padding(.top, l.top + 16 * u).padding(.trailing, l.right + 16 * u)
        }
    }

    private func stage(_ m: DancerSuggestions.Moment, _ u: CGFloat) -> some View {
        Image(decorative: m.image, scale: 1).resizable().scaledToFit()
            .overlay {
                GeometryReader { geo in
                    let size = geo.size
                    let box = { (i: Int) in
                        CGRect(x: m.people[i].minX * size.width, y: m.people[i].minY * size.height,
                               width: m.people[i].width * size.width, height: m.people[i].height * size.height)
                    }
                    ZStack(alignment: .topLeading) {
                        // The room goes dark around the chosen dancer.
                        Canvas { ctx, _ in
                            guard let person else { return }
                            ctx.addFilter(.blur(radius: 10 * u))
                            ctx.fill(Path { p in
                                p.addRect(CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40))
                                p.addRoundedRect(in: box(person).insetBy(dx: -8 * u, dy: -8 * u), cornerSize: CGSize(width: 24 * u, height: 24 * u))
                            }, with: .color(Theme.shade.opacity(0.62)), style: FillStyle(eoFill: true))
                        }
                        ForEach(m.people.indices, id: \.self) { i in
                            let b = box(i), on = i == person
                            RoundedRectangle(cornerRadius: 12 * u)
                                .stroke(on ? Theme.cream : Theme.upcoming.opacity(0.8), lineWidth: (on ? 3 : 1.5) * u)
                                .frame(width: b.width, height: b.height).offset(x: b.minX, y: b.minY)
                                .accessibilityElement().accessibilityLabel("Dancer \(i + 1)")
                                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                                .accessibilityAction { person = i }
                        }
                    }
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture { p in
                        if let i = m.person(at: CGPoint(x: p.x / size.width, y: p.y / size.height)) { person = i }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14 * u))
    }

    private func filmstrip(_ s: DancerSuggestions, _ u: CGFloat) -> some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8 * u) {
                    ForEach(s.moments) { m in
                        let on = m.id == moment
                        Button { moment = m.id; person = m.suggested } label: {
                            Image(decorative: m.image, scale: 1).resizable().scaledToFill()
                                .frame(width: 52 * u, height: 68 * u).clipShape(RoundedRectangle(cornerRadius: 12 * u))
                                .opacity(on ? 1 : 0.6)
                                .overlay { if on { RoundedRectangle(cornerRadius: 12 * u).inset(by: -1.25 * u).stroke(Theme.cream, lineWidth: 2.5 * u) } }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle()).id(m.id)
                        .accessibilityLabel("Moment at \(clock(m.time))").accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.vertical, 3 * u).padding(.horizontal, 20 * u)
            }
            .padding(.horizontal, -20 * u)
            .onAppear { scroll.scrollTo(moment, anchor: .center) }
        }
        .frame(height: 74 * u)
    }
}
