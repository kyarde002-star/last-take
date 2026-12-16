import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// A settings sub-page with Android's back-arrow title.
struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .screenBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A row that opens a list of choices in a sheet (Download quality, FLAC quality …).
struct ChoiceRow<T: Hashable & Identifiable>: View {
    let title: String
    var subtitle: String? = nil
    let options: [T]
    @Binding var selection: T
    let label: (T) -> String
    var detail: ((T) -> String)? = nil
    @State private var open = false
    @EnvironmentObject private var accent: AccentStore

    var body: some View {
        Button { open = true } label: {
            SettingRow(title: title, subtitle: subtitle) {
                Text(label(selection)).font(.subheadline).foregroundStyle(accent.color)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(accent.color.opacity(0.7))
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $open) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).padding(.bottom, 10)
                ForEach(options) { o in
                    Button { selection = o; open = false } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: selection == o ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selection == o ? accent.color : Palette.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(label(o))
                                if let detail { Text(detail(o)).font(.caption).foregroundStyle(Palette.secondary) }
                            }
                            Spacer()
                        }
                        .padding(.vertical, 8).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
            .presentationDetents([.height(CGFloat(120 + options.count * 58))])
            .presentationBackground(Palette.sheet)
        }
    }
}

struct AudioQualityView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var qobuzConnected = false
    @State private var connecting = false

    var body: some View {
        SettingsPage(title: "Audio & Quality") {
            CardSection(title: "Streaming") {
                SettingRow(title: "Lossless", subtitle: "Streams in FLAC from your Qobuz account") {
                    Toggle("", isOn: $settings.lossless).labelsHidden()
                }
                RowDivider()
                Button { if !qobuzConnected { connecting = true } } label: {
                    SettingRow(title: "Lossless sources", subtitle: qobuzConnected ? "Your Qobuz account · connected" : "Connect your Qobuz account") {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
                    }
                }
                .buttonStyle(.plain)
                RowDivider()
                ChoiceRow(title: "On Wi-Fi", options: FlacQuality.allCases, selection: $settings.wifiQuality, label: { $0.label }, detail: { $0.detail })
                RowDivider()
                ChoiceRow(title: "On cellular", options: FlacQuality.allCases, selection: $settings.cellularQuality, label: { $0.label }, detail: { $0.detail })
                RowDivider()
                SettingRow(title: "Data saver", subtitle: "On mobile data: lower quality streams, smaller pictures, no prefetch. Downloads unaffected.") {
                    Toggle("", isOn: $settings.dataSaver).labelsHidden()
                }
            }
            CardSection(title: "Downloads") {
                ChoiceRow(title: "Download quality", options: DownloadQuality.allCases, selection: $settings.downloadQuality, label: { $0.label }, detail: { $0.detail })
                RowDivider()
                ChoiceRow(title: "FLAC quality", options: FlacQuality.allCases, selection: $settings.flacQuality, label: { $0.label }, detail: { $0.detail })
                RowDivider()
                SettingRow(title: "Upgrade to FLAC after sync", subtitle: "Finds lossless versions of older downloads") {
                    Toggle("", isOn: $settings.upgradeToFlac).labelsHidden()
                }
                RowDivider()
                SettingRow(title: "Lossy fallback", subtitle: "YouTube Music AAC when there's no lossless match") {
                    Toggle("", isOn: $settings.lossyFallback).labelsHidden()
                }
                RowDivider()
                SettingRow(title: "Download on cellular") { Toggle("", isOn: $settings.downloadOnCellular).labelsHidden() }
                RowDivider()
                SettingRow(title: "Fill in missing tags from Apple's music catalogue",
                           subtitle: "Adds a song's album, year, track number and genre when they're missing. The song's artist and title are sent to Apple's public search.") {
                    Toggle("", isOn: $settings.fillTags).labelsHidden()
                }
            }
            CardSection(title: "Output") {
                NavigationLink { EqualizerView() } label: {
                    SettingRow(title: "Equalizer", subtitle: settings.eqEnabled ? settings.eqPreset : "Off") {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .task { qobuzConnected = await QobuzClient.shared.isConnected }
        .sheet(isPresented: $connecting, onDismiss: { Task { qobuzConnected = await QobuzClient.shared.isConnected } }) {
            NavigationStack { QobuzLoginView { _ in connecting = false } }
        }
    }
}

struct EqualizerView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var accent: AccentStore

    private let labels = ["60", "230", "910", "3.6k", "14k"]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                panel("5-band EQ") {
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(0..<5, id: \.self) { i in
                            VStack(spacing: 8) {
                                Text(String(format: "%+.0f", settings.eqBands[i])).font(.caption2.monospacedDigit()).foregroundStyle(Palette.secondary)
                                VerticalSlider(value: Binding(
                                    get: { settings.eqBands[i] },
                                    set: { v in var b = settings.eqBands; b[i] = v; settings.eqBands = b; settings.eqPreset = "Custom" }
                                ), range: -12...12, tint: accent.color)
                                .frame(height: 150)
                                Text(labels[i]).font(.caption2).foregroundStyle(Palette.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(AudioEffects.presets, id: \.name) { preset in
                                GenreChip(label: preset.name, selected: settings.eqPreset == preset.name) {
                                    settings.eqBands = preset.gains
                                    settings.eqPreset = preset.name
                                }
                            }
                        }
                    }
                }
                panel("Bass boost") {
                    HStack {
                        Slider(value: $settings.bassBoost, in: 0...12, step: 0.5)
                        Text(String(format: "+%.1f dB", settings.bassBoost)).font(.caption.monospacedDigit()).frame(width: 64)
                    }
                }
                panel("Loudness normalization", toggle: $settings.normalize) {
                    Text("Plays every track at a consistent volume, using the loudness YouTube and Qobuz measure for each song.")
                        .font(.caption).foregroundStyle(Palette.secondary)
                }
                panel("Pre-amp") {
                    HStack {
                        Slider(value: $settings.preamp, in: -12...6, step: 0.5)
                        Text(String(format: "%+.1f dB", settings.preamp)).font(.caption.monospacedDigit()).frame(width: 64)
                    }
                }
                Text("The equalizer works on downloads, Qobuz and most YouTube streams. A few YouTube streams arrive in a format iOS doesn't let apps process; those play without it.")
                    .font(.caption2).foregroundStyle(Palette.tertiary).padding(.horizontal, 6)
            }
            .disabled(!settings.eqEnabled)
            .opacity(settings.eqEnabled ? 1 : 0.55)
            .padding(16)
        }
        .screenBackground()
        .navigationTitle("Equalizer")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Toggle("", isOn: $settings.eqEnabled).labelsHidden() } }
    }

    private func panel<C: View>(_ title: String, toggle: Binding<Bool>? = nil, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(1).foregroundStyle(accent.color.opacity(0.85))
                Spacer()
                if let toggle { Toggle("", isOn: toggle).labelsHidden() }
            }
            content()
        }
        .padding(14)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Palette.stroke))
    }
}

/// A vertical drag slider for the EQ bands.
struct VerticalSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let frac = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let mid = h * 0.5
            let y = h * (1 - frac)
            ZStack(alignment: .top) {
                Capsule().fill(Palette.cardRaised).frame(width: 4).frame(maxHeight: .infinity)
                Rectangle().fill(tint.opacity(0.8)).frame(width: 4, height: abs(y - mid)).offset(y: min(y, mid))
                Capsule().fill(Color.white).frame(width: 26, height: 6).offset(y: y - 3)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let f = 1 - min(max(g.location.y / h, 0), 1)
                let raw = range.lowerBound + f * (range.upperBound - range.lowerBound)
                value = (raw * 2).rounded() / 2
            })
        }
    }
}

/// Sign-in for one service (web sign-in or pasted cookie; email/token for Qobuz).
struct AccountConnectSheet: View {
    let source: MusicSource
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var router: UIRouter
    @Environment(\.dismiss) private var dismiss
    @State private var pasting = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                switch source {
                case .spotify:
                    if pasting {
                        PasteCredentialView(title: "Spotify sp_dc cookie",
                                            help: "On a computer: open.spotify.com → DevTools (F12) → Application → Cookies → copy the value of sp_dc.") { connectSpotify($0) }
                    } else {
                        LoginWebView(service: .spotify) { connectSpotify($0) }
                            .navigationTitle("Sign in to Spotify").navigationBarTitleDisplayMode(.inline)
                    }
                case .youtube:
                    if pasting {
                        PasteCredentialView(title: "YouTube Music cookie",
                                            help: "On a computer: music.youtube.com → DevTools (F12) → Network → filter \"browse\" → copy the whole cookie: request header.") { connectYouTube($0) }
                    } else {
                        LoginWebView(service: .youtube) { connectYouTube($0) }
                            .navigationTitle("Sign in to YouTube").navigationBarTitleDisplayMode(.inline)
                    }
                case .qobuz, .local:
                    QobuzLoginView { ok in
                        if ok { router.showToast("Qobuz connected") }
                        dismiss()
                    }
                }
            }
            .toolbar {
                if source != .qobuz && !pasting {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { Button("Paste cookie") { pasting = true } }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let error { Text(error).font(.caption).foregroundStyle(.orange).padding() }
            }
        }
    }

    private func connectSpotify(_ spDc: String) {
        Task {
            do {
                let s = try await SpotifyAuth.shared.connect(spDc: spDc)
                router.showToast("Spotify connected\(s.username.isEmpty ? "" : " as \(s.username)")")
                dismiss()
                await sync.refreshInventory()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func connectYouTube(_ cookie: String) {
        guard YouTubeAuth.sapiSid(cookie) != nil else {
            error = "That cookie has no SAPISID. Copy the whole cookie header while signed in."
            return
        }
        YouTubeAuth.save(cookie: cookie)
        router.showToast("YouTube Music connected")
        dismiss()
        Task { await sync.refreshInventory() }
    }
}

struct PasteCredentialView: View {
    let title: String
    let help: String
    let onSubmit: (String) -> Void
    @State private var value = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                TextField("Paste here", text: $value, axis: .vertical)
                    .lineLimit(3...8)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.footnote, design: .monospaced))
            } footer: { Text(help) }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Connect") { onSubmit(value) }.disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

/// Connects the listener's own Qobuz subscription (email + password, or a pasted token).
struct QobuzLoginView: View {
    let onDone: (Bool) -> Void
    @State private var email = ""
    @State private var password = ""
    @State private var token = ""
    @State private var useToken = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Form {
            Picker("Sign in with", selection: $useToken) {
                Text("Email").tag(false)
                Text("Token").tag(true)
            }
            .pickerStyle(.segmented)
            if useToken {
                SecureField("user_auth_token", text: $token)
            } else {
                TextField("Email", text: $email).textContentType(.username).keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Password", text: $password).textContentType(.password)
            }
            Section {
                Button {
                    Task { await submit() }
                } label: {
                    if working { ProgressView() } else { Text("Connect") }
                }
                .disabled(working || (useToken ? token.isEmpty : (email.isEmpty || password.isEmpty)))
                if let error { Text(error).foregroundStyle(.orange).font(.caption) }
            } footer: {
                Text("Needs a paid Qobuz plan. Your password goes to Qobuz once to get a token; Stash keeps only the token.")
            }
        }
        .navigationTitle("Connect Qobuz").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onDone(false) } } }
    }

    @MainActor
    private func submit() async {
        working = true
        defer { working = false }
        let result: QobuzClient.LoginResult
        if useToken {
            result = await QobuzClient.shared.login(token: token)
        } else {
            result = await QobuzClient.shared.login(email: email, password: password)
        }
        password = ""
        switch result {
        case .ok: onDone(true)
        case .invalidCredentials: error = "Qobuz didn't accept that login."
        case .freeAccount: error = "This Qobuz account has no streaming plan, so it can't serve lossless."
        case .failed: error = "Couldn't reach Qobuz. Try again."
        }
    }
}

// MARK: - Settings home (Android layout)

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var accent: AccentStore
    @Environment(\.openURL) private var openURL
    @State private var query = ""
    @State private var spotifyName: String?
    @State private var showAccountNote = false

    private struct Entry: Identifiable {
        let id: String
        let page: SettingsPageKind
        let keywords: String
    }

    /// What Search settings looks through: every row on every page.
    private static let index: [Entry] = [
        .init(id: "Streaming: Online / Offline", page: .playback, keywords: "offline online stream cellular data"),
        .init(id: "Autoplay radio", page: .playback, keywords: "radio autoplay engine"),
        .init(id: "Crossfade", page: .playback, keywords: "crossfade blend gapless"),
        .init(id: "Save battery in Low Power Mode", page: .playback, keywords: "battery power low power saver energy"),
        .init(id: "Resume when headphones reconnect", page: .playback, keywords: "headphones bluetooth"),
        .init(id: "Lyrics", page: .playback, keywords: "lyrics synced lrc"),
        .init(id: "Lossless", page: .audio, keywords: "lossless flac qobuz hi-res quality"),
        .init(id: "Download quality", page: .audio, keywords: "download quality flac aac"),
        .init(id: "Data saver", page: .audio, keywords: "data saver cellular"),
        .init(id: "Equalizer", page: .audio, keywords: "equalizer eq bass preamp loudness normalization"),
        .init(id: "Spotify", page: .accounts, keywords: "spotify account connect"),
        .init(id: "YouTube Music", page: .accounts, keywords: "youtube music account connect"),
        .init(id: "Qobuz", page: .accounts, keywords: "qobuz account lossless"),
        .init(id: "Qobuz discovery on Home", page: .library, keywords: "discovery home new releases"),
        .init(id: "Listening history", page: .library, keywords: "history pause clear"),
        .init(id: "Storage and folder structure", page: .library, keywords: "storage folders files downloads cache"),
        .init(id: "Backup & transfer", page: .library, keywords: "backup export import android transfer"),
        .init(id: "Theme", page: .appearance, keywords: "theme dark light pure black"),
        .init(id: "Album colours", page: .appearance, keywords: "colour color accent album neutral"),
        .init(id: "UI scale", page: .appearance, keywords: "size scale text"),
        .init(id: "Now Playing", page: .appearance, keywords: "ambient glow title alignment button full art zoom pan blend"),
        .init(id: "Open Stash on", page: .appearance, keywords: "open start tab home library search"),
        .init(id: "Version & licence", page: .about, keywords: "about version license github diagnostics"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Settings").font(.largeTitle.weight(.semibold)).padding(.horizontal, 4)
                Button { showAccountNote = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 30)).foregroundStyle(accent.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sign in to Stash")
                            Text("Your likes, playlists and history on every device").font(.caption).foregroundStyle(Palette.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
                    }
                    .padding(14)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Palette.stroke))
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Support Stash").font(.headline)
                        Text("Keeps Stash running and updated, and pays for its servers and hosting.").font(.caption).foregroundStyle(Palette.secondary)
                    }
                    HStack(spacing: 10) {
                        Button { openURL(URL(string: "https://ko-fi.com/rawnald")!) } label: {
                            Label("Donate", systemImage: "heart.fill").font(.subheadline.weight(.medium)).foregroundStyle(.black)
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                                .background(Color.white.opacity(0.92), in: Capsule())
                        }
                        Button { openURL(URL(string: "https://github.com/rawnaldclark/Stash")!) } label: {
                            Label("Star", systemImage: "star.fill").font(.subheadline.weight(.medium))
                                .padding(.horizontal, 18).padding(.vertical, 12)
                                .overlay(Capsule().stroke(Color.white.opacity(0.25)))
                        }
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Palette.stroke))

                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
                    TextField("Search settings", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.tertiary) }.buttonStyle(.plain) }
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.stroke))

                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    CardSection {
                        row(.playback, subtitle: "\(settings.offlineMode ? "Offline" : "Online") · Cellular \(settings.streamOnCellular ? "on" : "off")")
                        RowDivider()
                        row(.audio, subtitle: settings.lossless ? "Lossless · \(settings.wifiQuality.label)" : "AAC")
                        RowDivider()
                        row(.accounts, subtitle: spotifyName.map { "Spotify · \($0)" } ?? "Spotify, YouTube Music, Qobuz")
                        RowDivider()
                        row(.library, subtitle: "\(storage.count) tracks · \(storage.size)")
                        RowDivider()
                        row(.appearance, subtitle: "\(settings.theme == .light ? "Light" : settings.theme == .system ? "System" : "Dark")\(settings.pureBlack ? " · Pure black" : "")")
                        RowDivider()
                        row(.about, subtitle: "v\(Self.version)")
                    }
                } else {
                    let q = query.lowercased()
                    let hits = Self.index.filter { $0.id.lowercased().contains(q) || $0.keywords.contains(q) }
                    CardSection {
                        if hits.isEmpty { SettingRow(title: "Nothing matches “\(query)”") { EmptyView() } }
                        ForEach(Array(hits.enumerated()), id: \.offset) { i, hit in
                            if i > 0 { RowDivider() }
                            NavigationLink { hit.page.destination } label: {
                                SettingRow(title: hit.id, subtitle: hit.page.title) {
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
        }
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task {
            let spotifyOn = await SpotifyAuth.shared.isConnected
            if spotifyOn {
                spotifyName = (try? await SpotifyAuth.shared.accessToken())?.username
            }
            storage = Self.measure()
        }
        .alert("Stash accounts are coming", isPresented: $showAccountNote) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Signing in to your Stash account (your Android and web library on this iPhone) comes in the next update. Until then, Library & Storage › Import Android backup brings your library across.")
        }
    }

    @State private var storage = (count: 0, size: "0 B")

    @MainActor static func measure() -> (count: Int, size: String) {
        let context = Storage.container.mainContext
        let count = (try? context.fetchCount(FetchDescriptor<Track>(predicate: #Predicate { $0.localFile != nil }))) ?? 0
        return (count, ByteCountFormatter.string(fromByteCount: Int64(LibraryStorageView.folderBytes(Storage.musicFolder)), countStyle: .file))
    }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.3" }

    private func row(_ page: SettingsPageKind, subtitle: String) -> some View {
        NavigationLink { page.destination } label: {
            HStack(spacing: 14) {
                Image(systemName: page.icon).font(.system(size: 16)).foregroundStyle(Palette.secondary).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.title)
                    Text(subtitle).font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

enum SettingsPageKind {
    case playback, audio, accounts, library, appearance, about

    var title: String {
        switch self {
        case .playback: return "Playback"
        case .audio: return "Audio & Quality"
        case .accounts: return "Accounts & Sync"
        case .library: return "Library & Storage"
        case .appearance: return "Appearance"
        case .about: return "About & Help"
        }
    }
    var icon: String {
        switch self {
        case .playback: return "play.fill"
        case .audio: return "waveform"
        case .accounts: return "person.fill"
        case .library: return "folder"
        case .appearance: return "paintpalette"
        case .about: return "info.circle.fill"
        }
    }
    @MainActor @ViewBuilder var destination: some View {
        switch self {
        case .playback: PlaybackSettingsView()
        case .audio: AudioQualityView()
        case .accounts: AccountsView()
        case .library: LibraryStorageView()
        case .appearance: AppearanceView()
        case .about: AboutView()
        }
    }
}

// MARK: - Playback

struct PlaybackSettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var rechecking = false

    var body: some View {
        SettingsPage(title: "Playback") {
            CardSection(title: "Streaming") {
                VStack(spacing: 8) {
                    SegmentedPill(options: [(false, "Online"), (true, "Offline")], selection: $settings.offlineMode)
                    Text(settings.offlineMode ? "Only plays downloads" : "Streams and plays downloads")
                        .font(.caption).foregroundStyle(Palette.secondary)
                }
                .padding(10)
                RowDivider()
                SettingRow(title: "Stream on cellular", subtitle: "Uses mobile data") {
                    Toggle("", isOn: $settings.streamOnCellular).labelsHidden()
                }
            }
            CardSection(title: "Playing") {
                SettingRow(title: "Autoplay radio", subtitle: "A radio keeps playing when the queue ends") {
                    Toggle("", isOn: $settings.autoplayRadio).labelsHidden()
                }
                RowDivider()
                ChoiceRow(title: "Radio engine", subtitle: "Where Start radio and autoplay find their songs",
                          options: RadioEngineKind.allCases, selection: $settings.radioEngine, label: { $0.label })
                RowDivider()
                SettingRow(title: "Crossfade", subtitle: settings.crossfade ? "\(Int(settings.crossfadeSeconds)) s blend. Skips still cut." : "Blend into the next song. Skips still cut.") {
                    Toggle("", isOn: $settings.crossfade).labelsHidden()
                }
                if settings.crossfade {
                    Slider(value: $settings.crossfadeSeconds, in: 2...12, step: 1).padding(.horizontal, 14).padding(.bottom, 10)
                }
            }
            CardSection(title: "Battery") {
                SettingRow(title: "Save battery in Low Power Mode",
                           subtitle: settings.lowPowerMode ? "Low Power Mode is on: backgrounds hold still and Stash looks one song ahead, not two."
                                                           : "When iOS Low Power Mode is on, backgrounds hold still and Stash looks one song ahead, not two.") {
                    Toggle("", isOn: $settings.batterySaver).labelsHidden()
                }
            }
            CardSection(title: "Headphones") {
                SettingRow(title: "Resume when headphones reconnect",
                           subtitle: "If unplugging paused the music, it picks up again when they're back within a few minutes.") {
                    Toggle("", isOn: $settings.resumeOnHeadphones).labelsHidden()
                }
            }
            CardSection(title: "Lyrics") {
                VStack(spacing: 8) {
                    SegmentedPill(options: [(false, "All sources"), (true, "Synced only")], selection: $settings.syncedLyricsOnly)
                    Text(settings.syncedLyricsOnly ? "Only lyrics timed to the music" : "LRCLIB, SimpMusic, then YouTube Music")
                        .font(.caption).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
                }
                .padding(10)
                RowDivider()
                SettingRow(title: "Live lyrics line", subtitle: "The line being sung, under the controls. Off: a quiet “View lyrics ♪”.") {
                    Toggle("", isOn: $settings.liveLyricsLine).labelsHidden()
                }
                RowDivider()
                Button {
                    rechecking = true
                    Task { await LyricsRecheck.run(); rechecking = false }
                } label: {
                    SettingRow(title: "Re-check library for synced lyrics",
                               subtitle: rechecking ? "Checking… this runs slowly in the background." : "Looks up synced lyrics for songs that don't have them yet. Runs slowly in the background.") {
                        if rechecking { ProgressView() } else { Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary) }
                    }
                }
                .buttonStyle(.plain)
                .disabled(rechecking)
            }
        }
    }
}

// MARK: - Accounts & Sync

struct AccountsView: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var spotifyUser: String?
    @State private var spotifyConnected = false
    @State private var youtubeConnected = YouTubeAuth.isConnected
    @State private var qobuzConnected = false
    @State private var connecting: MusicSource?

    var body: some View {
        SettingsPage(title: "Accounts & Sync") {
            CardSection(title: "Connections") {
                connection(.spotify, icon: "s.circle.fill", color: Color(red: 0.11, green: 0.84, blue: 0.38),
                           connected: spotifyConnected, detail: spotifyUser.map { "Connected as \($0)" })
                if spotifyConnected {
                    SettingRow(title: "Like on Spotify too", subtitle: "Songs you heart in Stash from now on") {
                        Toggle("", isOn: $settings.likeOnSpotify).labelsHidden()
                    }
                }
                RowDivider()
                connection(.youtube, icon: "play.circle.fill", color: Color(red: 1, green: 0.13, blue: 0.27),
                           connected: youtubeConnected, detail: nil)
                RowDivider()
                connection(.qobuz, icon: "waveform.circle.fill", color: Color(red: 0.2, green: 0.45, blue: 0.95),
                           connected: qobuzConnected, detail: qobuzConnected ? "Lossless from your subscription" : "Optional, for lossless")
            }
            Text("SoundCloud, Discord, Last.fm, ListenBrainz and cloud drives aren't in the iPhone version yet.")
                .font(.caption).foregroundStyle(Palette.tertiary).padding(.horizontal, 4)
        }
        .task { await refresh() }
        .sheet(item: $connecting, onDismiss: { Task { await refresh() } }) { s in AccountConnectSheet(source: s) }
    }

    private func connection(_ s: MusicSource, icon: String, color: Color, connected: Bool, detail: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 26)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.label)
                Text(detail ?? (connected ? "Connected" : "Not connected")).font(.caption)
                    .foregroundStyle(connected ? color : Palette.secondary)
            }
            Spacer()
            if connected {
                Button("Disconnect") {
                    Task {
                        switch s {
                        case .spotify: await SpotifyAuth.shared.disconnect()
                        case .youtube: YouTubeAuth.disconnect()
                        case .qobuz: await QobuzClient.shared.disconnect()
                        case .local: break
                        }
                        await refresh()
                    }
                }
                .font(.subheadline).foregroundStyle(color).buttonStyle(.plain)
            } else {
                Button { connecting = s } label: {
                    Text("Connect").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(color, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    @MainActor
    private func refresh() async {
        spotifyConnected = await SpotifyAuth.shared.isConnected
        if spotifyConnected {
            let session = try? await SpotifyAuth.shared.accessToken()
            spotifyUser = session?.username
        } else {
            spotifyUser = nil
        }
        youtubeConnected = YouTubeAuth.isConnected
        qobuzConnected = await QobuzClient.shared.isConnected
    }
}

// MARK: - Library & Storage

struct LibraryStorageView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var router: UIRouter
    @State private var music: Int64 = 0
    @State private var cache: Int64 = 0
    @State private var free: Int64 = 0
    @State private var trackCount = 0
    @State private var confirmDelete = false
    @State private var confirmClearHistory = false
    @State private var exportURL: URL?
    @State private var importing = false
    @State private var importResult: String?

    var body: some View {
        SettingsPage(title: "Library & Storage") {
            CardSection(title: "Discovery") {
                SettingRow(title: "Qobuz discovery on Home", subtitle: "New Releases, Qobuz Playlists and Top Albums on Home") {
                    Toggle("", isOn: $settings.qobuzDiscovery).labelsHidden()
                }
            }
            CardSection(title: "Library") {
                NavigationLink { ReviewView() } label: {
                    SettingRow(title: "Library health", subtitle: "Songs that didn't match, or that you flagged") {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
                    }
                }
                .buttonStyle(.plain)
                RowDivider()
                SettingRow(title: "Pause listening history", subtitle: "Stops remembering what you play (Recently played, radio freshness)") {
                    Toggle("", isOn: $settings.pauseHistory).labelsHidden()
                }
                RowDivider()
                Button { confirmClearHistory = true } label: {
                    SettingRow(title: "Clear listening history") { EmptyView() }.foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
            CardSection(title: "Storage") {
                SettingRow(title: "Storage used") {
                    Text("\(trackCount) tracks · \(fmt(music))").font(.subheadline).foregroundStyle(Palette.secondary)
                }
                RowDivider()
                ChoiceRow(title: "Folder structure", subtitle: "New downloads, in Files › On My iPhone › Stash › Music",
                          options: FolderStructure.allCases, selection: $settings.folderStructure, label: { $0.label })
            }
            CardSection {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Stash: \(fmt(music + cache))").font(.headline)
                        Spacer()
                        Text("\(fmt(free)) free").font(.caption).foregroundStyle(Palette.secondary)
                    }
                    GeometryReader { geo in
                        let total = max(Double(music + cache + free), 1)
                        HStack(spacing: 2) {
                            Rectangle().fill(Color(red: 0.95, green: 0.55, blue: 0.55)).frame(width: geo.size.width * Double(music) / total)
                            Rectangle().fill(Color(red: 0.85, green: 0.35, blue: 0.3)).frame(width: geo.size.width * Double(cache) / total)
                            Rectangle().fill(Palette.cardRaised)
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 6)
                    HStack(spacing: 12) {
                        legend(Color(red: 0.95, green: 0.55, blue: 0.55), "Downloads \(fmt(music))")
                        legend(Color(red: 0.85, green: 0.35, blue: 0.3), "Cache \(fmt(cache))")
                    }
                }
                .padding(14)
                RowDivider()
                SettingRow(title: "Clear cache", subtitle: cache > 0 ? "Pictures and lyrics, \(fmt(cache))" : "Nothing to clear") {
                    Button("Clear") { clearCache() }.buttonStyle(.bordered).disabled(cache == 0)
                }
                RowDivider()
                Button { confirmDelete = true } label: {
                    SettingRow(title: "Delete all downloads") { EmptyView() }.foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
            CardSection(title: "Backup & transfer") {
                Button {
                    exportURL = try? Backup.export()
                } label: {
                    SettingRow(title: "Export backup", subtitle: "Settings and library in one file") {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
                    }
                }
                .buttonStyle(.plain)
                RowDivider()
                Button { importing = true } label: {
                    SettingRow(title: "Import backup", subtitle: "A Stash backup from this iPhone, or the .zip from Stash for Android") {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
                    }
                }
                .buttonStyle(.plain)
            }
            Text("On Android: Settings › Library & Storage › Export backup, then send the .zip to this iPhone (AirDrop from a computer, Files, a cloud drive) and import it here. Songs, playlists, likes and the versions you picked come across; logins and downloaded files don't.")
                .font(.caption).foregroundStyle(Palette.tertiary).padding(.horizontal, 4)
        }
        .onAppear { measure() }
        .sheet(item: Binding(get: { exportURL.map(ExportFile.init) }, set: { exportURL = $0?.url })) { file in
            ShareSheet(items: [file.url])
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .zip, .data]) { result in
            guard case .success(let url) = result else { return }
            do {
                let s = try Backup.importFile(url)
                importResult = "Imported \(s.songs) songs and \(s.playlists) playlists."
            } catch {
                importResult = error.localizedDescription
            }
            measure()
        }
        .alert("Backup", isPresented: Binding(get: { importResult != nil }, set: { if !$0 { importResult = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(importResult ?? "") }
        .confirmationDialog("Delete every downloaded song?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete all downloads", role: .destructive) {
                let context = Storage.container.mainContext
                for t in (try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.localFile != nil }))) ?? [] {
                    downloads.delete(t)
                }
                measure()
            }
        } message: { Text("They'll stream again, and can be downloaded again later.") }
        .confirmationDialog("Clear listening history?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) {
                let context = Storage.container.mainContext
                for t in (try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.lastPlayed != nil }))) ?? [] {
                    t.lastPlayed = nil
                }
                try? context.save()
                router.showToast("Listening history cleared")
            }
        } message: { Text("Recently played empties. Likes, playlists and play counts stay.") }
    }

    private struct ExportFile: Identifiable {
        let url: URL
        var id: String { url.path }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) { Circle().fill(color).frame(width: 6, height: 6); Text(text).font(.caption2).foregroundStyle(Palette.secondary) }
    }

    private func fmt(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    private func measure() {
        music = Int64(Self.folderBytes(Storage.musicFolder))
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        cache = Int64(Self.folderBytes(caches)) + Int64(URLCache.shared.currentDiskUsage)
        let attrs = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        free = attrs?.volumeAvailableCapacityForImportantUsage ?? 0
        trackCount = (try? Storage.container.mainContext.fetchCount(FetchDescriptor<Track>(predicate: #Predicate { $0.localFile != nil }))) ?? 0
    }

    private func clearCache() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        for item in (try? FileManager.default.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: item)
        }
        URLCache.shared.removeAllCachedResponses()
        measure()
        router.showToast("Cache cleared")
    }

    /// Size of a folder and everything under it (downloads sit in Artist/Album folders).
    static func folderBytes(_ url: URL) -> Int {
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let file as URL in walker {
            total += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return total
    }
}

/// UIKit's share sheet (for the exported backup file).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - Appearance

struct AppearanceView: View {
    @EnvironmentObject private var settings: AppSettings

    private var themeBinding: Binding<AppTheme> {
        Binding(get: { settings.theme == .black ? .dark : settings.theme }, set: { settings.theme = $0 })
    }

    var body: some View {
        SettingsPage(title: "Appearance") {
            CardSection(title: "Theme") {
                SegmentedPill(options: [(AppTheme.dark, "Dark"), (.light, "Light"), (.system, "System")], selection: themeBinding)
                    .padding(10)
                RowDivider()
                SettingRow(title: "Pure black (AMOLED)", subtitle: "Black backgrounds in dark theme") {
                    Toggle("", isOn: $settings.pureBlack).labelsHidden()
                }
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Album colours")
                    Text("Buttons, switches and highlights take the colour of the song that's on").font(.caption).foregroundStyle(Palette.secondary)
                    SegmentedPill(options: [(true, "Follow the song"), (false, "Neutral")], selection: $settings.albumColours)
                }
                .padding(14)
            }
            CardSection(title: "Search") {
                SettingRow(title: "Moods & genres in Search", subtitle: "Tiles to browse before you type") {
                    Toggle("", isOn: $settings.moodsInSearch).labelsHidden()
                }
            }
            CardSection(title: "Display size") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("UI scale")
                        Spacer()
                        Text(String(format: "%.2fx", settings.uiScale)).font(.caption.monospacedDigit()).foregroundStyle(Palette.secondary)
                        Button("Reset") { settings.uiScale = 1 }.font(.caption).disabled(settings.uiScale == 1)
                    }
                    Text("Text and layout size across the app").font(.caption).foregroundStyle(Palette.secondary)
                    Slider(value: $settings.uiScale, in: 0.85...1.3, step: 0.05)
                }
                .padding(14)
            }
            CardSection(title: "Now Playing") {
                SettingRow(title: "Ambient motion", subtitle: "Moving colour behind Now Playing") {
                    Toggle("", isOn: $settings.ambientMotion).labelsHidden()
                }
                SegmentedPill(options: AmbientStyle.allCases.map { ($0, $0.label) }, selection: $settings.ambientStyle)
                    .padding(.horizontal, 10).padding(.bottom, 10)
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Cover style")
                    SegmentedPill(options: PlayerArtStyle.allCases.map { ($0, $0.label) }, selection: $settings.playerArtStyle)
                }
                .padding(14)
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Title alignment")
                    SegmentedPill(options: TitleAlignment.allCases.map { ($0, $0.label) }, selection: $settings.titleAlignment)
                }
                .padding(14)
                RowDivider()
                ChoiceRow(title: "Button beside the title", subtitle: "Next to the flag",
                          options: TitleButton.allCases, selection: $settings.titleButton, label: { $0.label })
            }
            CardSection(title: "Full art") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Full art zoom")
                        Spacer()
                        Text(String(format: "%.1fx", settings.fullArtZoom)).font(.caption.monospacedDigit()).foregroundStyle(Palette.secondary)
                        Button("Reset") { settings.fullArtZoom = 1 }.font(.caption).disabled(settings.fullArtZoom == 1)
                    }
                    Text("How close full art shows the album. 1.0x fits the whole cover on screen.").font(.caption).foregroundStyle(Palette.secondary)
                    Slider(value: $settings.fullArtZoom, in: 1...1.6, step: 0.1)
                }
                .padding(14)
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Full art pan")
                    Text("How fast each page drifts across the part the screen can't show").font(.caption).foregroundStyle(Palette.secondary)
                    SegmentedPill(options: ArtPan.allCases.map { ($0, $0.label) }, selection: $settings.fullArtPan)
                }
                .padding(14)
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Full art blend")
                    Text("What the art melts into under the controls").font(.caption).foregroundStyle(Palette.secondary)
                    SegmentedPill(options: ArtBlend.allCases.map { ($0, $0.label) }, selection: $settings.fullArtBlend)
                }
                .padding(14)
            }
            CardSection(title: "Open Stash on") {
                SegmentedPill(options: OpenTab.allCases.map { ($0, $0.label) }, selection: $settings.openOn).padding(10)
            }
            CardSection(title: "Home") {
                SettingRow(title: "Announcement banner") { Toggle("", isOn: $settings.showTicker).labelsHidden() }
            }
        }
    }
}

// MARK: - About & Help

struct AboutView: View {
    @State private var diagnostics: URL?

    var body: some View {
        SettingsPage(title: "About & Help") {
            CardSection(title: "About") {
                SettingRow(title: "Version") { Text(SettingsView.version).foregroundStyle(Palette.secondary) }
                RowDivider()
                SettingRow(title: "License") { Text("GPL-3.0").foregroundStyle(Palette.secondary) }
                RowDivider()
                Link(destination: URL(string: "https://github.com/rawnaldclark/Stash")!) {
                    SettingRow(title: "Star Stash on GitHub", subtitle: "github.com/rawnaldclark/Stash") {
                        Image(systemName: "arrow.up.right").foregroundStyle(Palette.secondary)
                    }
                }
                RowDivider()
                SettingRow(title: "Open-source notices",
                           subtitle: "Stash for iOS is a port of Stash (GPL-3.0). Lyrics: LRCLIB, SimpMusic, YouTube Music. Album info: Qobuz, Apple's iTunes Search.") { EmptyView() }
                RowDivider()
                SettingRow(title: "Album art", subtitle: "Covers come from Spotify, YouTube Music, Qobuz and Apple's catalogue.") { EmptyView() }
            }
            .buttonStyle(.plain)
            CardSection(title: "Help") {
                Button { diagnostics = Diagnostics.write() } label: {
                    SettingRow(title: "Share diagnostics", subtitle: "App version, settings and connection status, no passwords") {
                        Image(systemName: "square.and.arrow.up").foregroundStyle(Palette.secondary)
                    }
                }
                .buttonStyle(.plain)
                RowDivider()
                Link(destination: URL(string: "https://github.com/rawnaldclark/Stash/issues/new")!) {
                    SettingRow(title: "Report a problem") { Image(systemName: "arrow.up.right").foregroundStyle(Palette.secondary) }
                }
                .buttonStyle(.plain)
            }
        }
        .sheet(item: Binding(get: { diagnostics.map(DiagFile.init) }, set: { diagnostics = $0?.url })) { ShareSheet(items: [$0.url]) }
    }

    private struct DiagFile: Identifiable { let url: URL; var id: String { url.path } }
}

@MainActor
enum Diagnostics {
    static func write() -> URL? {
        let context = Storage.container.mainContext
        var lines = [
            "Stash for iOS \(SettingsView.version)",
            "iOS \(UIDevice.current.systemVersion), \(UIDevice.current.model)",
            "Date \(ISO8601DateFormatter().string(from: Date()))",
            "Songs \((try? context.fetchCount(FetchDescriptor<Track>())) ?? 0), downloaded \((try? context.fetchCount(FetchDescriptor<Track>(predicate: #Predicate { $0.localFile != nil }))) ?? 0)",
            "Playlists \((try? context.fetchCount(FetchDescriptor<Playlist>())) ?? 0)",
            "Unmatched \((try? context.fetchCount(FetchDescriptor<Track>(predicate: #Predicate { $0.unmatched }))) ?? 0)",
            "YouTube Music connected \(YouTubeAuth.isConnected)",
            "Last sync error: \(SyncEngine.shared.lastError ?? "none")",
            "Last player error: \(PlayerEngine.shared.errorMessage ?? "none")",
            "", "Settings:",
        ]
        for (k, v) in UserDefaults.standard.dictionaryRepresentation().sorted(by: { $0.key < $1.key })
        where !k.hasPrefix("Apple") && !k.hasPrefix("NS") && !k.hasPrefix("com.apple") && k != "syncLog" {
            lines.append("  \(k) = \(v)")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Stash diagnostics.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
