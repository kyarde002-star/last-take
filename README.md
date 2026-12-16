# Stash for iOS

A native SwiftUI port of [Stash](https://github.com/rawnaldclark/Stash). It mirrors your Spotify and YouTube Music libraries on your iPhone, then lets you stream or download them. Requires iOS 17 or later.

## Build it

You need a Mac with Xcode 15 or later.

```bash
brew install xcodegen
cd StashiOS
xcodegen            # creates Stash.xcodeproj from project.yml
open Stash.xcodeproj
```

In Xcode, open **Signing & Capabilities** and pick your team. A free Apple ID works, but apps installed with a free ID expire after 7 days. Then run the app on your phone.

**No XcodeGen?** In Xcode, create a new iOS App called Stash (SwiftUI interface, SwiftData storage), delete the generated Swift files, and drag the `Stash/` folder into the project. Then, under Signing & Capabilities, add **Background Modes** and turn on **Audio** and **Background fetch**.

This app won't pass App Store review because it relies on unofficial logins. To install it, build it straight from Xcode or sideload it, for example with AltStore or SideStore.

## What's in it

| Area | Files | Ported from |
|---|---|---|
| Spotify sign-in (`sp_dc` cookie, TOTP token, client token, hash rescrape) | `Spotify/SpotifyAuth.swift` | `core/auth/spotify/*` |
| Spotify library (playlists and folders, Liked Songs, mixes, search, like button) | `Spotify/SpotifyClient.swift` | `data/spotify/SpotifyApiClient.kt` + parsers |
| YouTube Music sign-in (cookie + SAPISIDHASH) and InnerTube clients | `YouTube/InnerTube.swift` | `InnerTubeClient.kt`, `YouTubeCookieHelper.kt` |
| YouTube Music library (Liked Music, playlists, home mixes, continuations, search) | `YouTube/YTMusicClient.swift` | `YTMusicApiClient.kt` |
| Lossless from **your own** Qobuz account | `Qobuz/QobuzClient.swift` | `lossless/qbdlx/*` (direct account only) |
| Choosing the playback source, AVPlayer engine, background audio, lock screen | `Playback/*` | `core/media` |
| Offline downloads (FLAC from Qobuz, otherwise AAC from YouTube) | `Downloads/DownloadManager.swift` | `data/download` |
| Library sync | `Sync/SyncEngine.swift` | Sync workers |
| Synced lyrics (LRCLIB) | `Lyrics/Lyrics.swift` | `data/lyrics` (LRCLIB + LRC parser) |
| Screens: Home, Library, Playlist, Search, Sync, Now Playing (lyrics, queue), Settings | `UI/*` | `feature/*` |

Your logins are stored in the iOS Keychain and are only ever sent to the service they belong to. Your library is stored on the device with SwiftData.

## Where audio comes from

1. **The downloaded file**, if the song is saved on your phone.
2. **Your Qobuz account (FLAC)**, if you've connected one and the quality setting is Lossless.
3. **YouTube Music (AAC)**: songs from Spotify are matched to YouTube Music by a songs-only search.

The project's shared Tidal relay and the JioSaavn fallback were not ported. Both give people lossless or paid audio without a subscription of their own. Without a Qobuz account, everything plays and downloads as AAC from YouTube Music.

## Differences from Android

- **No yt-dlp.** The Android app runs yt-dlp (Python), which can't run on iOS. The iOS app asks YouTube's own iOS, VR and visionOS app clients for audio directly. It uses AAC in MP4 when it can and falls back to HLS. Opus/WebM is skipped because AVPlayer can't play it. Each stream URL is tested at its end before use, because a restricted URL plays about 1 MB and then fails. If YouTube changes its rules, this is the first thing that will break. The client versions are kept in `InnerTubeVariant`.
- **Downloads only run while the app is open** (plus a short grace period in the background). iOS doesn't allow anything like Android's WorkManager. The progress is saved, so tapping Sync again picks up where it stopped.
- **Auto-sync** runs when you open the app, at most once every 6 hours, rather than on a schedule.
- **Sign-in** happens in an in-app web view that uses a fresh, private browser session each time. If Google refuses to sign you in there, use **Paste cookie** (Settings › Accounts), the same fallback the Android README describes.

## New in 0.3.1: battery

- The playing time now updates only the slider, the times, the lyrics and the mini player's progress line, not every screen four times a second, and it stops updating entirely while Stash is in the background.
- The equalizer and loudness levelling run on the iPhone's vector hardware (Accelerate) and do nothing at all when there's nothing to change.
- Songs are buffered up to 4 minutes ahead, so the radio fetches in one burst and sleeps instead of waking every few seconds (Data saver keeps it short).
- The soft glow behind Now Playing is drawn with gradients instead of a live blur.
- Playback › Battery: in iOS Low Power Mode, backgrounds and the Home banner hold still and Stash looks one song ahead, not two.

## New in 0.3

- **No more silence at the end of songs.** iOS misread some YouTube files as twice their length; playback now stops at the real end and the time shows correctly.
- **Faster starts.** Playback begins as soon as the stream is found, Qobuz and YouTube are searched at the same time, and the next two songs are found ahead of time.
- **Live lyrics line** under the controls (or "View lyrics ♪"), and tapping "Up next" opens the queue.
- **Wrong or missing songs:** if a song can't be found, Stash tries more versions (songs, videos, then all of YouTube) and keeps similar spellings like "Japanese ver." apart. "Find a better match" lets you preview other versions and pick one. You can also flag a song, delete its download, or block it. Songs to review show up on the Sync tab and in Library health.
- **Settings rebuilt to match Android:** search, Support Stash, and pages for Playback, Audio & Quality, Accounts & Sync, Library & Storage, Appearance, and About & Help.
- **Library & Storage:** Qobuz discovery toggle, listening history (pause or clear), storage use, folder structure (Files › On My iPhone › Stash), clear cache, and **backup export and import, including the .zip from Stash for Android**.
- **Appearance:** pure black, album colours or neutral, UI scale, ambient motion, title alignment and button, full art zoom/pan/blend, and which tab Stash opens on.
- Settings no longer hide behind the player bar.

## New in 0.2

- Android's look: pure black, accent colour from the playing song's cover, pill tab bar, floating mini player, STASH wordmark.
- Home: your playlists, genre chips, New Releases, Qobuz Playlists, Top Albums (Qobuz's public catalogue), FLAC badges, announcement banner.
- Library: Songs / Liked / Playlists / Artists / Albums, streaming-or-downloaded icon on every song, your own playlists.
- Playlist pages with cover hero, search, share and custom covers; album pages with Play / Queue / Save.
- Search: songs, artists, albums, plus YouTube Music's Moods & moments and Genres.
- Sync: per-service picker (playlists, saved albums, mixes, liked), live progress, downloads queue, history and blocked songs.
- Player: Card or Full-bleed cover, quality line, Up next, lyrics view, queue editing, sleep timer.
- Start a radio (Stash or YouTube Music engine, Close / Mixed / Far out) and autoplay radio.
- Equalizer (5 bands, presets, bass boost, pre-amp) and loudness normalisation, crossfade, resume on headphones, Online/Offline mode.
- Lyrics from LRCLIB, SimpMusic and YouTube Music.
- Audio & Quality: Hi-Res/CD per network, data saver, FLAC quality, upgrade to FLAC after sync, tags from Apple's catalogue.

## Not ported yet

- Signing in with a Stash account (encrypted sync with Android and web) is planned for the next update.

These are left for later versions: Chromecast; Listen Together; Last.fm and ListenBrainz scrobbling; Discord status; Daily Discover and Stash Mixes; the Last.fm radio engines; Wrapped-style stats; Dropbox, OneDrive and Google Drive libraries; SoundCloud; community and sharing features; word-by-word lyrics; and translations.

## Status

Builds with Codemagic (see codemagic.yaml) and installs with Sideloadly. Each version is written without Xcode, so if a build stops on a compiler error, send the build.log.

The code is licensed GPL-3.0, the same as Stash.
