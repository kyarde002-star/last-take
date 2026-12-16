import Foundation
import AVFoundation
import MediaPlayer
import SwiftData
import UIKit

enum RepeatMode: String { case off, all, one }

/// The playback position for the screen. Updates stop while Stash is in the background
/// (nobody can see them) and pick up again, in one jump, when it's back.
@MainActor
final class PlaybackClock: ObservableObject {
    static let shared = PlaybackClock()
    @Published private(set) var position: Double = 0
    private var latest: Double = 0
    var onScreen = true {
        didSet { if onScreen { position = latest } }
    }

    func follow(_ value: Double) {
        latest = value
        guard onScreen, abs(value - position) >= 0.05 || value == 0 else { return }
        position = value
    }
}

enum SleepTimer: Equatable {
    case off
    case minutes(Int, ends: Date)
    case endOfSong

    var label: String {
        switch self {
        case .off: return "Off"
        case .minutes(_, let ends):
            let left = max(0, Int((ends.timeIntervalSinceNow / 60).rounded(.up)))
            return "\(left) min left"
        case .endOfSong: return "End of song"
        }
    }
    var isOn: Bool { self != .off }
}

/// The player: two AVPlayers (the second only for crossfades), driven like the Android
/// Media3 session — a queue, shuffle, repeat, autoplay radio, sleep timer, background audio,
/// lock-screen and Control Center controls, and the effects tap on every item.
@MainActor
final class PlayerEngine: ObservableObject {
    static let shared = PlayerEngine()

    @Published private(set) var queue: [QueueItem] = []
    @Published private(set) var index: Int = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    /// Kept here, published through PlaybackClock so the time ticking 4x a second only
    /// redraws the views that show it, not every screen watching the player.
    private(set) var position: Double = 0 { didSet { PlaybackClock.shared.follow(position) } }
    @Published private(set) var duration: Double = 0
    @Published private(set) var source: StreamSource?
    @Published private(set) var errorMessage: String?
    @Published var shuffle = false { didSet { reshuffle() } }
    @Published var repeatMode: RepeatMode = .off
    @Published private(set) var contextName: String = ""
    @Published private(set) var sleepTimer: SleepTimer = .off
    /// The queue's tail came from a radio (autoplay or Start radio).
    @Published private(set) var radioName: String?

    var current: QueueItem? { order.indices.contains(index) ? queue[order[index]] : nil }
    var upNext: [QueueItem] { order.indices.contains(index + 1) ? order[(index + 1)...].map { queue[$0] } : [] }
    var nextItem: QueueItem? { order.indices.contains(index + 1) ? queue[order[index + 1]] : nil }
    var remaining: Double { max(0, duration - position) }

    private let players = [AVPlayer(), AVPlayer()]
    private var active = 0
    private var player: AVPlayer { players[active] }
    private var standby: AVPlayer { players[1 - active] }
    private var order: [Int] = []
    private var timeObservers: [Any?] = [nil, nil]
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?
    private var artworkCache: [String: MPMediaItemArtwork] = [:]
    private var prefetched: [String: StreamSource] = [:]
    private var crossfading = false
    private var fadeTimer: Timer?
    private var sleepTask: Task<Void, Never>?
    private var pausedByUnplug: Date?
    private var extendingRadio = false
    /// Volume ceiling for media the effects tap can't reach (HLS), from loudness data.
    private var itemVolume: Float = 1
    /// The real length of what's playing (s), when the source said. See StreamSource.durationMs.
    private var knownDuration: Double?
    private var prefetching = Set<String>()
    private var endHandled = false
    /// The last item couldn't be played: offers Fix match.
    @Published private(set) var failedItem: QueueItem?

    private init() {
        for p in players { p.automaticallyWaitsToMinimizeStalling = true }
        configureSession()
        configureRemoteCommands()
        for i in 0..<2 {
            timeObservers[i] = players[i].addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
                MainActor.assumeIsolated { self?.tick(t, player: i) }
            }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.handleInterruption(note) }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.handleRouteChange(note) }
        }
        AppSettings.shared.pushEffects()
    }

    // MARK: Queue controls

    func play(_ items: [QueueItem], startAt: Int = 0, context: String = "") {
        guard !items.isEmpty else { return }
        queue = items
        contextName = context
        radioName = nil
        order = Array(items.indices)
        if shuffle {
            var rest = order.filter { $0 != startAt }.shuffled()
            rest.insert(startAt, at: 0)
            order = rest
            index = 0
        } else {
            index = min(max(startAt, 0), items.count - 1)
        }
        prefetched.removeAll()
        load()
    }

    func playNext(_ item: QueueItem) {
        guard !queue.isEmpty else { play([item]); return }
        queue.append(item)
        order.insert(queue.count - 1, at: index + 1)
        objectWillChange.send()
    }

    func addToQueue(_ item: QueueItem) { addToQueue([item]) }

    func addToQueue(_ items: [QueueItem]) {
        guard !queue.isEmpty else { play(items); return }
        for item in items {
            queue.append(item)
            order.append(queue.count - 1)
        }
        objectWillChange.send()
    }

    func removeFromUpNext(at offset: Int) {
        let target = index + 1 + offset
        guard order.indices.contains(target) else { return }
        order.remove(at: target)
        objectWillChange.send()
    }

    func moveUpNext(from: IndexSet, to: Int) {
        var tail = Array(order[(index + 1)...])
        tail.move(fromOffsets: from, toOffset: to)
        order = Array(order[...index]) + tail
        objectWillChange.send()
    }

    func togglePlay() { isPlaying ? pause() : resume() }

    func resume() {
        if player.currentItem == nil, current != nil { load(); return }
        player.play()
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        cancelCrossfade()
        player.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func next() {
        cancelCrossfade()
        if sleepTimer == .endOfSong { sleepTimer = .off; pause(); return }
        if index + 1 < order.count { index += 1 }
        else if repeatMode == .all { index = 0 }
        else { pause(); seek(to: 0); return }
        load()
    }

    func previous() {
        cancelCrossfade()
        if position > 3 || index == 0 { seek(to: 0); return }
        index -= 1
        load()
    }

    func jump(toUpNext offset: Int) {
        cancelCrossfade()
        let target = index + 1 + offset
        guard order.indices.contains(target) else { return }
        index = target
        load()
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        position = seconds
        updateNowPlaying()
    }

    func cycleRepeat() {
        repeatMode = switch repeatMode { case .off: .all; case .all: .one; case .one: .off }
    }

    // MARK: Radio

    /// Start a radio from the sheet: the station replaces the queue.
    func startRadio(_ station: RadioStation, seeds: [QueueItem], name: String) {
        let items = station.tracks.map { QueueItem($0, isNew: station.newKeys.contains($0.libraryKey)) }
        let first = seeds.first.map { [$0] } ?? []
        play(first + items, context: name)
        radioName = name
    }

    /// Autoplay: when the queue runs out, a radio from what was playing keeps it going.
    private func extendWithRadio() {
        guard AppSettings.shared.autoplayRadio, !extendingRadio, let seed = current else { return }
        extendingRadio = true
        let settings = AppSettings.shared
        let ctx = RadioEngine.libraryContext()
        let already = Set(queue.map(\.key))
        Task { [weak self] in
            let station = await RadioEngine.shared.build(
                seeds: [seed], engine: settings.radioEngine, depth: settings.radioDepth,
                recent: ctx.recent.union(already), library: ctx.library, blocked: ctx.blocked, count: 30)
            guard let self else { return }
            self.extendingRadio = false
            guard !station.tracks.isEmpty else { return }
            self.addToQueue(station.tracks.map { QueueItem($0, isNew: station.newKeys.contains($0.libraryKey)) })
            self.radioName = "\(seed.title) radio"
            self.prefetchNext()
        }
    }

    // MARK: Sleep timer

    func setSleepTimer(_ timer: SleepTimer) {
        sleepTask?.cancel()
        sleepTimer = timer
        guard case .minutes(_, let ends) = timer else { return }
        sleepTask = Task { [weak self] in
            let wait = max(0, ends.timeIntervalSinceNow)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            await self.fadeOutAndPause()
        }
    }

    private func fadeOutAndPause() async {
        for step in stride(from: 1.0, through: 0, by: -0.1) {
            player.volume = Float(step) * itemVolume
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        pause()
        player.volume = itemVolume
        sleepTimer = .off
    }

    // MARK: Loading

    private var resolveOptions: StreamResolver.Options {
        let s = AppSettings.shared
        let cellular = DownloadManager.shared.isOnCellular
        return StreamResolver.Options(
            offline: s.offlineMode || (cellular && !s.streamOnCellular),
            lossless: s.lossless && !(cellular && s.dataSaver),
            flacFormatId: s.streamingFlacQuality(onCellular: cellular).formatId,
            allowYouTube: true
        )
    }

    private func load() {
        guard let item = current else { return }
        loadTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        isBuffering = true
        errorMessage = nil
        position = 0
        duration = Double(item.durationMs) / 1000
        source = nil
        failedItem = nil
        knownDuration = item.durationMs > 0 ? Double(item.durationMs) / 1000 : nil
        AccentStore.shared.update(artURL: item.artURL)
        updateNowPlaying()

        let options = resolveOptions
        loadTask = Task { [weak self] in
            do {
                let src: StreamSource
                if let cached = self?.prefetched.removeValue(forKey: item.key) { src = cached }
                else { src = try await StreamResolver.shared.resolve(item, options: options) }
                guard !Task.isCancelled, let self else { return }
                self.start(src, for: item, on: self.player)
                self.player.play()
                self.isPlaying = true
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.isBuffering = false
                self.errorMessage = error.localizedDescription
                if (error as? ResolveError)?.canFixMatch ?? true {
                    self.failedItem = item
                    self.markUnmatched(item)
                }
                // Skip what can't be played rather than stopping the queue.
                if self.index + 1 < self.order.count {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    if !Task.isCancelled { self.next() }
                }
            }
        }
    }

    /// Puts [src] on [target], unplayed, ready to start at once; the effects tap joins a
    /// moment later (finding the audio track can take a round trip, and waiting for it
    /// delayed every song's start).
    private func start(_ src: StreamSource, for item: QueueItem, on target: AVPlayer, at seconds: Double = 0) {
        let asset = AVURLAsset(url: src.url, options: src.headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": src.headers])
        let playerItem = AVPlayerItem(asset: asset)
        // A long buffer lets the Wi-Fi/cellular radio fetch most of the song in one burst and
        // then sleep, which costs far less battery than trickling it in every few seconds.
        playerItem.preferredForwardBufferDuration = AppSettings.shared.dataSaver ? 20 : 240
        // The real length wins over AVFoundation's reading of YouTube's MP4 (which can be
        // double): playback ends there instead of running on in silence.
        let realMs = src.durationMs ?? (item.durationMs > 0 ? item.durationMs : nil)
        if let realMs, src.origin != .qobuz {
            playerItem.forwardPlaybackEndTime = CMTime(seconds: Double(realMs) / 1000 + 0.2, preferredTimescale: 600)
        }
        knownDuration = realMs.map { Double($0) / 1000 }
        if let knownDuration { duration = knownDuration }
        endHandled = false
        itemVolume = 1
        observe(playerItem)
        target.replaceCurrentItem(with: playerItem)
        target.volume = itemVolume
        if seconds > 0 { target.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) }
        source = src
        recordPlay(item, source: src)
        updateNowPlaying()
        prefetchNext()
        let gain = src.gainDb
        Task { [weak self] in
            let tapped = await AudioProcessor.attach(to: playerItem, asset: asset, gainDb: gain)
            guard let self, !tapped, AppSettings.shared.normalize, target.currentItem === playerItem else { return }
            // No tap (HLS): normalisation can still turn loud songs down, never up.
            self.itemVolume = Float(pow(10, min(0, gain) / 20))
            if !self.crossfading { target.volume = self.itemVolume }
        }
    }

    private func observe(_ playerItem: AVPlayerItem) {
        statusObservation = playerItem.observe(\.status) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                if observed.status == .failed {
                    self.errorMessage = observed.error?.localizedDescription ?? "Playback failed"
                    self.isBuffering = false
                } else if observed.status == .readyToPlay {
                    self.isBuffering = false
                    let d = observed.duration.seconds
                    // Trust the container only when nothing better is known, or when it's
                    // genuinely shorter (a radio edit): never when it's longer.
                    if d.isFinite, d > 0, self.knownDuration == nil || d < (self.knownDuration ?? 0) - 2 {
                        self.duration = d
                    }
                    self.updateNowPlaying()
                }
            }
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.itemFinished() }
        }
    }

    private func prefetchNext() {
        if index + 3 >= order.count, repeatMode == .off { extendWithRadio() }
        guard !AppSettings.shared.dataSaver || !DownloadManager.shared.isOnCellular else { return }
        let options = resolveOptions
        // The next two songs, so a skip starts as fast as the natural next one.
        let lookAhead = AppSettings.shared.saveBattery ? [1] : [1, 2]
        let upcoming = lookAhead.compactMap { order.indices.contains(index + $0) ? queue[order[index + $0]] : nil }
        for next in upcoming where next.localFile == nil && prefetched[next.key] == nil && !prefetching.contains(next.key) {
            prefetching.insert(next.key)
            Task { [weak self] in
                let s = try? await StreamResolver.shared.resolve(next, options: options)
                self?.prefetching.remove(next.key)
                if let s { self?.prefetched[next.key] = s }
            }
        }
    }

    private func itemFinished() {
        if crossfading || endHandled { return }
        endHandled = true
        if repeatMode == .one { endHandled = false; seek(to: 0); player.play(); return }
        next()
    }

    private func reshuffle() {
        guard !queue.isEmpty, order.indices.contains(index) else { return }
        let playing = order[index]
        if shuffle {
            order = [playing] + queue.indices.filter { $0 != playing }.shuffled()
            index = 0
        } else {
            order = Array(queue.indices)
            index = playing
        }
    }

    private func tick(_ time: CMTime, player which: Int) {
        guard which == active else { return }
        let s = time.seconds
        if s.isFinite { position = s }
        if let item = player.currentItem {
            let buffering = item.status == .readyToPlay && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            if buffering != isBuffering { isBuffering = buffering }
        }
        // Belt and braces for the doubled-length MP4: past the real end, move on.
        if let knownDuration, isPlaying, position > knownDuration + 1.5 { itemFinished() }
        maybeCrossfade()
    }

    // MARK: Crossfade

    private func maybeCrossfade() {
        let s = AppSettings.shared
        guard s.crossfade, !crossfading, isPlaying, repeatMode != .one, sleepTimer != .endOfSong,
              duration > s.crossfadeSeconds * 2, remaining <= s.crossfadeSeconds, remaining > 0.5,
              let next = nextItem else { return }
        let src: StreamSource
        if let local = next.localFile {
            src = StreamSource(url: local, origin: .local, format: next.localFormat ?? "aac", gainDb: next.gainDb ?? 0)
        } else if let ready = prefetched[next.key] {
            src = ready
        } else { return }   // not resolved in time: a plain cut is better than a stall
        prefetched[next.key] = nil
        crossfading = true
        let outgoing = player
        let fadeLength = remaining
        Task { [weak self] in
            guard let self else { return }
            let incoming = self.standby
            self.active = 1 - self.active
            self.index += 1
            self.start(src, for: next, on: incoming)
            let target = self.itemVolume
            incoming.volume = 0
            incoming.play()
            self.position = 0
            self.duration = Double(next.durationMs) / 1000
            AccentStore.shared.update(artURL: next.artURL)
            let started = Date()
            let startVolume = outgoing.volume
            self.fadeTimer?.invalidate()
            self.fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    let t = min(1, Date().timeIntervalSince(started) / max(fadeLength, 0.1))
                    outgoing.volume = startVolume * Float(1 - t)
                    incoming.volume = target * Float(t)
                    if t >= 1 {
                        timer.invalidate()
                        outgoing.pause()
                        outgoing.replaceCurrentItem(with: nil)
                        self?.crossfading = false
                    }
                }
            }
        }
    }

    private func cancelCrossfade() {
        guard crossfading else { return }
        fadeTimer?.invalidate()
        standby.pause()
        standby.replaceCurrentItem(with: nil)
        player.volume = itemVolume
        crossfading = false
    }

    /// Swaps the playing song for another version of it ("Use this version"), from where
    /// you are; the rest of the queue is untouched.
    func replaceCurrent(with item: QueueItem) {
        guard order.indices.contains(index), queue[order[index]].key == item.key else { return }
        let at = position
        queue[order[index]] = item
        prefetched[item.key] = nil
        loadTask?.cancel()
        isBuffering = true
        errorMessage = nil
        failedItem = nil
        let options = resolveOptions
        loadTask = Task { [weak self] in
            do {
                let src = try await StreamResolver.shared.resolve(item, options: options)
                guard !Task.isCancelled, let self else { return }
                self.player.pause()
                self.start(src, for: item, on: self.player, at: at)
                self.player.play()
                self.isPlaying = true
            } catch {
                self?.isBuffering = false
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    /// Plays the failed song again (after Fix match).
    func retryCurrent(with item: QueueItem) {
        guard order.indices.contains(index) else { return }
        queue[order[index]] = item
        load()
    }

    private func markUnmatched(_ item: QueueItem) {
        let context = Storage.container.mainContext
        let key = item.key
        guard let track = try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.key == key })).first else { return }
        track.unmatched = true
        try? context.save()
    }

    /// Remembers what was played and, for a Spotify song, the matches it found.
    private func recordPlay(_ item: QueueItem, source: StreamSource) {
        let context = Storage.container.mainContext
        let key = item.key
        guard let track = try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.key == key })).first else { return }
        track.playCount += 1
        track.unmatched = false
        if !AppSettings.shared.pauseHistory { track.lastPlayed = Date() }
        if track.youtubeId == nil, let v = source.resolvedVideoId { track.youtubeId = v }
        if track.qobuzId == nil, let q = source.resolvedQobuzId { track.qobuzId = q }
        if track.artURL == nil, let c = source.coverURL { track.artURL = c }
        try? context.save()
    }

    // MARK: System integration

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? session.setActive(true)
    }

    private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .began { isPlaying = false; updateNowPlaying() }
        else if let opts = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                AVAudioSession.InterruptionOptions(rawValue: opts).contains(.shouldResume) { resume() }
    }

    /// Unplugging pauses (iOS does that itself); plugging back in within 5 minutes resumes,
    /// when "Resume when headphones reconnect" is on.
    private func handleRouteChange(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        switch reason {
        case .oldDeviceUnavailable:
            if isPlaying { pausedByUnplug = Date() }
            isPlaying = false
            updateNowPlaying()
        case .newDeviceAvailable:
            if AppSettings.shared.resumeOnHeadphones, let when = pausedByUnplug, Date().timeIntervalSince(when) < 300 {
                resume()
            }
            pausedByUnplug = nil
        default: break
        }
    }

    private func configureRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.resume() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.pause() }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.togglePlay() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.next() }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: e.positionTime) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let item = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPMediaItemPropertyArtist: item.artist,
            MPMediaItemPropertyAlbumTitle: item.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let art = item.artURL, let cached = artworkCache[art] {
            info[MPMediaItemPropertyArtwork] = cached
        } else if let art = item.artURL {
            Task { [weak self] in
                guard let image = await ImageCache.shared.image(for: art) else { return }
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                self?.artworkCache[art] = artwork
                self?.updateNowPlaying()
            }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }
}
