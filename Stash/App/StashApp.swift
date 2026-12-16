import SwiftUI
import SwiftData

@main
@MainActor
struct StashApp: App {
    @StateObject private var settings = AppSettings.shared
    @StateObject private var player = PlayerEngine.shared
    @StateObject private var sync = SyncEngine.shared
    @StateObject private var downloads = DownloadManager.shared
    @StateObject private var accent = AccentStore.shared
    @StateObject private var router = UIRouter.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(player)
                .environmentObject(sync)
                .environmentObject(downloads)
                .environmentObject(accent)
                .environmentObject(router)
                .preferredColorScheme(settings.colorScheme)
                .tint(accent.color)
        }
        .modelContainer(Storage.container)
        .onChange(of: scenePhase) { _, phase in
            // No screen to update in the background: the playback clock goes quiet.
            PlaybackClock.shared.onScreen = phase == .active
            guard phase == .active else { return }
            settings.watchPowerState()
            // Auto-sync: at most every 6 hours, when the app comes to the foreground.
            if settings.autoSync, Date().timeIntervalSince1970 - settings.lastSyncAt > 6 * 3600 {
                Task { await sync.syncNow() }
            }
            if settings.fillTags { Task { await TagFiller.shared.run(limit: 20) } }
        }
    }
}
