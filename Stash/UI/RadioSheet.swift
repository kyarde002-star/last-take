import SwiftUI
import SwiftData

/// "Start a radio": from one song, or a few things together.
struct RadioSheet: View {
    let initialSeeds: [QueueItem]
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var router: UIRouter
    @Environment(\.dismiss) private var dismiss
    @State private var seeds: [QueueItem] = []
    @State private var station: RadioStation?
    @State private var building = false
    @State private var picking = false
    @State private var buildTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Start a radio").font(.title2.weight(.semibold))
                        Text("From one song, or a few things together").font(.subheadline).foregroundStyle(Palette.secondary)
                    }
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.title3) }.buttonStyle(.plain)
                }

                label("Radio engine")
                HStack(spacing: 8) {
                    ForEach(RadioEngineKind.allCases) { e in
                        FilterChip(label: e.label, selected: settings.radioEngine == e) { settings.radioEngine = e; rebuild() }
                    }
                }

                label("From")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seeds) { s in
                            HStack(spacing: 6) {
                                Artwork(url: s.artURL, size: 24, corner: 12)
                                Text(s.title).font(.subheadline).lineLimit(1)
                                if seeds.count > 1 {
                                    Button { seeds.removeAll { $0.id == s.id }; rebuild() } label: {
                                        Image(systemName: "xmark").font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.leading, 4).padding(.trailing, 12).padding(.vertical, 6)
                            .background(Palette.cardRaised, in: Capsule())
                        }
                        if seeds.count < 5 {
                            Button { picking = true } label: {
                                Label("Add songs, artists, playlists", systemImage: "plus").font(.subheadline)
                                    .padding(.horizontal, 14).padding(.vertical, 9)
                                    .overlay(Capsule().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(Palette.tertiary))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                label("How far from it")
                HStack(spacing: 10) {
                    ForEach(RadioDepth.allCases) { d in depthCard(d) }
                }
                if let leans = station?.leansOn, !leans.isEmpty {
                    Text("Leans on \(Self.list(leans)), and more like them")
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }

                label("First up")
                if building && station == nil {
                    ProgressView().frame(maxWidth: .infinity).padding()
                } else if let station, !station.tracks.isEmpty {
                    VStack(spacing: 10) {
                        ForEach(Array(station.tracks.prefix(3).enumerated()), id: \.offset) { _, t in
                            HStack(spacing: 12) {
                                Artwork(url: t.artURL, size: 44, corner: 4)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.title).font(.body.weight(.semibold)).lineLimit(1)
                                    HStack(spacing: 4) {
                                        if station.newKeys.contains(t.libraryKey) { NewTag() }
                                        Text("\(t.artist) · Near \(RadioEngine.mainArtist(seeds.first?.artist ?? ""))")
                                            .font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                            }
                        }
                    }
                } else {
                    Text("Couldn't build a station from this. Try another seed.").font(.subheadline).foregroundStyle(Palette.secondary)
                }

                Button {
                    guard let station, !station.tracks.isEmpty else { return }
                    let name = "\(seeds.first?.title ?? "Your") radio"
                    player.startRadio(station, seeds: seeds, name: name)
                    dismiss()
                } label: {
                    Text("Start radio").font(.headline).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(Color.white.opacity(0.92), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(station?.tracks.isEmpty ?? true)
                .padding(.top, 4)
            }
            .padding(20)
        }
        .presentationDetents([.large])
        .presentationBackground(Palette.sheet)
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .onAppear { if seeds.isEmpty { seeds = initialSeeds; rebuild() } }
        .sheet(isPresented: $picking) {
            SeedPicker { picked in
                for p in picked where !seeds.contains(where: { $0.key == p.key }) { seeds.append(p) }
                rebuild()
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text.uppercased()).font(.caption.weight(.semibold)).tracking(1).foregroundStyle(Palette.secondary)
    }

    private func depthCard(_ d: RadioDepth) -> some View {
        let selected = settings.radioDepth == d
        let arts = (station?.tracks ?? []).compactMap(\.artURL)
        let offset = d == .close ? 0 : d == .mixed ? 3 : 6
        return Button { settings.radioDepth = d; rebuild() } label: {
            VStack(spacing: 6) {
                ZStack {
                    ForEach(0..<3, id: \.self) { i in
                        Artwork(url: arts.indices.contains(offset + i) ? arts[offset + i] : seeds.first?.artURL, size: 42, corner: 4)
                            .rotationEffect(.degrees(Double(i - 1) * 10))
                            .offset(x: CGFloat(i - 1) * 16)
                    }
                }
                .frame(height: 50)
                Text(d.label).font(.subheadline.weight(.semibold))
                Text(d.detail).font(.caption2).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(Palette.cardRaised.opacity(selected ? 1 : 0.6), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Color.white : Palette.stroke, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }

    private func rebuild() {
        buildTask?.cancel()
        guard !seeds.isEmpty else { station = nil; return }
        building = true
        let s = seeds, engine = settings.radioEngine, depth = settings.radioDepth
        let ctx = RadioEngine.libraryContext()
        buildTask = Task {
            let built = await RadioEngine.shared.build(seeds: s, engine: engine, depth: depth,
                                                       recent: ctx.recent, library: ctx.library, blocked: ctx.blocked)
            guard !Task.isCancelled else { return }
            station = built
            building = false
        }
    }

    static func list(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names.last!
    }
}

/// Adds seeds from your library: songs, an artist's songs, or a playlist.
private struct SeedPicker: View {
    let onPick: ([QueueItem]) -> Void
    @Query(filter: #Predicate<Track> { !$0.blocked }, sort: \Track.title) private var tracks: [Track]
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                let q = query.trimmingCharacters(in: .whitespaces)
                let songHits = q.isEmpty ? Array(tracks.prefix(20)) : tracks.filter {
                    $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q)
                }.prefix(30).map { $0 }
                let playlistHits = playlists.filter { !$0.entries.isEmpty && (q.isEmpty || $0.name.localizedCaseInsensitiveContains(q)) }
                Section("Songs") {
                    ForEach(songHits, id: \.key) { t in
                        Button { onPick([QueueItem(t)]); dismiss() } label: {
                            HStack(spacing: 10) {
                                Artwork(url: t.artURL, size: 36, corner: 4)
                                VStack(alignment: .leading) {
                                    Text(t.title).lineLimit(1)
                                    Text(t.artist).font(.caption).foregroundStyle(Palette.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section("Playlists") {
                    ForEach(playlistHits.prefix(15)) { p in
                        Button {
                            // A playlist seeds with a few of its songs, spread out.
                            let list = p.orderedTracks
                            let step = max(1, list.count / 3)
                            onPick(stride(from: 0, to: list.count, by: step).prefix(3).map { QueueItem(list[$0]) })
                            dismiss()
                        } label: { PlaylistRow(playlist: p) }
                        .buttonStyle(.plain)
                    }
                }
            }
            .searchable(text: $query, prompt: "Songs, artists, playlists")
            .navigationTitle("Add to the radio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
