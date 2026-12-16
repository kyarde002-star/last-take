import SwiftUI
import SwiftData
import PhotosUI

/// One of your playlists (synced, saved album or your own): cover hero, Play All, Shuffle,
/// search inside, share, custom cover, download progress.
struct PlaylistDetailView: View {
    @Bindable var playlist: Playlist
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var accent: AccentStore
    @Environment(\.dismiss) private var dismiss
    @State private var searching = false
    @State private var filter = ""
    @State private var coverItem: PhotosPickerItem?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false

    var body: some View {
        let tracks = playlist.orderedTracks
        let shown = filter.isEmpty ? tracks : tracks.filter {
            $0.title.localizedCaseInsensitiveContains(filter) || $0.artist.localizedCaseInsensitiveContains(filter)
        }
        let downloaded = tracks.filter(\.isDownloaded).count
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HeroHeader(artURL: playlist.artURL, localFile: playlist.customCoverURL, height: 420)
                VStack(alignment: .leading, spacing: 8) {
                    Text(playlist.name).font(.title.weight(.bold))
                    HStack(spacing: 6) {
                        SourceDot(source: playlist.musicSource)
                        Text(playlist.subtitle ?? playlist.musicSource.label)
                        Text("•")
                        Text("\(tracks.count) tracks")
                        if !tracks.isEmpty { Text("• \(playlist.totalDurationMs.longDuration)") }
                    }
                    .font(.caption).foregroundStyle(Palette.secondary)

                    HStack(spacing: 10) {
                        PillButton(title: "Play All", icon: "play.fill", filled: true) {
                            player.shuffle = false
                            play(tracks, at: 0)
                        }
                        PillButton(title: "Shuffle", icon: "shuffle") {
                            player.shuffle = true
                            play(tracks, at: Int.random(in: 0..<max(tracks.count, 1)))
                        }
                        Spacer(minLength: 0)
                        CircleIconButton(systemName: "magnifyingglass") { withAnimation { searching.toggle(); if !searching { filter = "" } } }
                        if let url = playlist.shareURL {
                            ShareLink(item: url) {
                                Image(systemName: "square.and.arrow.up").font(.system(size: 16, weight: .semibold))
                                    .frame(width: 40, height: 40)
                                    .background(Palette.cardRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        PhotosPicker(selection: $coverItem, matching: .images) {
                            Image(systemName: "photo").font(.system(size: 16, weight: .semibold))
                                .frame(width: 40, height: 40)
                                .background(Palette.cardRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    .disabled(tracks.isEmpty && playlist.musicSource != .local)
                    .padding(.top, 6)

                    downloadPill(total: tracks.count, downloaded: downloaded)

                    if searching {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
                            TextField("Search in playlist", text: $filter).textInputAutocapitalization(.never)
                        }
                        .padding(10).background(Palette.cardRaised, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(.horizontal, 18)
                .offset(y: -50)

                LazyVStack(spacing: 2) {
                    if tracks.isEmpty {
                        EmptyState(icon: "music.note.list", title: "No songs yet",
                                   message: playlist.musicSource == .local ? "Add songs with ⋮ › Add to playlist." : "Pull down to sync this playlist.")
                    }
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, t in
                        TrackRow(track: t) { play(tracks, at: tracks.firstIndex(of: t) ?? 0) }
                            .padding(.horizontal, 16).padding(.vertical, 6)
                            .contextMenu {
                                TrackMenu(track: t)
                                if playlist.musicSource == .local {
                                    Button(role: .destructive) { sync.remove(t, from: playlist) } label: {
                                        Label("Remove from playlist", systemImage: "minus.circle")
                                    }
                                }
                            }
                    }
                }
                .offset(y: -40)
            }
        }
        .ignoresSafeArea(edges: .top)
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await sync.sync(playlist) }
        .overlay(alignment: .topTrailing) {
            Menu {
                Button { playlist.pinned.toggle() } label: { Label(playlist.pinned ? "Unpin" : "Pin to Home", systemImage: "pin") }
                if playlist.customCover != nil {
                    Button { playlist.customCover = nil } label: { Label("Use original cover", systemImage: "photo.badge.arrow.down") }
                }
                if playlist.musicSource == .local {
                    Button { newName = playlist.name; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete playlist", systemImage: "trash") }
                } else {
                    Toggle("Keep synced", isOn: $playlist.syncEnabled)
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold))
                    .frame(width: 40, height: 40).background(.black.opacity(0.45), in: Circle())
            }
            .padding(.trailing, 14).padding(.top, 100)
        }
        .onChange(of: coverItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data),
                   let jpeg = image.preparingThumbnail(of: CGSize(width: 1200, height: 1200))?.jpegData(compressionQuality: 0.85) {
                    sync.setCustomCover(jpeg, for: playlist)
                }
                coverItem = nil
            }
        }
        .alert("Rename playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { if !newName.isEmpty { playlist.name = newName } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete \(playlist.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { sync.delete(playlist); dismiss() }
        } message: { Text("Songs stay in your library.") }
    }

    private func play(_ tracks: [Track], at index: Int) {
        playlist.lastPlayed = Date()
        player.play(tracks.map(QueueItem.init), startAt: index, context: playlist.name)
    }

    @ViewBuilder
    private func downloadPill(total: Int, downloaded: Int) -> some View {
        if total > 0 {
            Button {
                if playlist.keepOffline && downloaded == total { return }
                playlist.keepOffline.toggle()
                if playlist.keepOffline { downloads.enqueue(playlist.orderedTracks) }
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        Circle().stroke(Palette.stroke, lineWidth: 2)
                        Circle().trim(from: 0, to: CGFloat(downloaded) / CGFloat(max(total, 1)))
                            .stroke(accent.color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        if downloaded == total { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)) }
                    }
                    .frame(width: 16, height: 16)
                    Text(pillText(total: total, downloaded: downloaded)).font(.subheadline)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.2)))
            }
            .buttonStyle(.plain)
        }
    }

    private func pillText(total: Int, downloaded: Int) -> String {
        if downloaded == total { return "Downloaded" }
        if playlist.keepOffline { return "Downloading \(downloaded) of \(total)" }
        return downloaded > 0 ? "Download (\(downloaded) of \(total) saved)" : "Download"
    }
}
