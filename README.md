# Plex Open for iOS

Native SwiftUI client for [Plex Open Web](https://github.com/spirosrap/plex-open-web), built for iPhone and iPad. It connects to the same self-hosted server as [Plex Open Android](https://github.com/spirosrap/plex-open-android). This is an independent client, not an official Plex app.

## What's included

- Movies, TV shows, seasons, episodes and collections. Search, filter by genre, sort, scan a library, or choose a random title.
- Continue Watching, My List, Play Queue, and watched status shared through the server.
- AVKit playback with resume, start over, speed controls, Skip Intro when a marker is available, and optional next-episode autoplay.
- Direct playback, server-prepared MP4s, and Plex-compatible HLS streaming.
- WebVTT subtitles with per-title selection and OpenSubtitles search through a configured server.
- Offline downloads with artwork, text tracks, local playback position, storage usage, and removal from the device.
- Light, dark and system appearance.

## New in 1.2.0

- **Play Queue:** Quick Play, Resume and Start Over keep the remaining playable entries. Autoplay respects the switch, cancels an active countdown when disabled, and stops at the end of the queue.
- **Downloads:** Return to the saved shelf after relaunch. Only local removal is available here, even when connected. In the main library, permanent deletion requires a live server response enabling it. Per-title storage includes artwork, captions and metadata; missing or truncated videos are flagged instead of silently streaming.
- **Subtitles:** Opening the picker refreshes available tracks and fills missing offline files when connected. Search all languages and see the language, rating, download count, trusted source, SDH and AI translation information when available.
- **Playback:** Resume timestamps, watched percentage, direct previous/next episode buttons, automatically hiding player tools and captioned Picture in Picture on supported devices.
- **Browsing:** Each library remembers its genre. Detail views and downloads share in-flight metadata with prefetches. Offline status distinguishes network restrictions, missing private routes and server errors.

## New in 1.1.0

- **Library management:** Add or remove movies from manual collections, create and rename collections, and delete a collection without deleting the movies. Smart collections stay read-only.
- **Fix Match:** Search by title or external ID, year and language on movies and shows. Confirm either a full match or a poster-only change, or refresh metadata without changing the match.
- **Delete from server:** Review the server's disk plan, including folders, individual files, linked copies and warnings. Permanent deletion of movies or episodes requires an unblocked preview, its server-issued token and the exact text DELETE. This deletes original media on the server, unlike removing a prepared copy or local download.
- **Downloads:** Prepare and remove server MP4s separately from offline copies. Monitor progress, cancel a transfer, view storage, select multiple titles, or remove all selected device copies. Export the original and available subtitles as a ZIP using the iOS share sheet and Save to Files.
- **Offline library:** Search by title, episode, show or year, choose a random download and play without streaming. Open Tailscale for private servers or explicitly reconnect. The app does not change VPN settings.
- **Playback:** Fit/Fill, Start Over, playback source, copy controls, autoplay and late-arriving intro markers. Refresh tracks on downloaded titles without replacing the video. Supported stream choices and Off sync to Plex; local sidecar choices stay on this device. Remembered choices and Plex defaults take precedence over Greek and English fallbacks.
- **Performance:** Short-lived startup snapshots, bounded disk and memory artwork caches, shared image requests, and batched metadata prefetch and repair.

## Run

1. Open `PlexOpen.xcodeproj` in Xcode. Select the **PlexOpen** scheme and an iOS 17 or newer simulator, or a connected iPhone or iPad.
2. For a physical device, select your development team under **Signing & Capabilities**. Forks should choose a unique bundle identifier. Keep the same team and bundle identifier across updates to preserve the app's local data.
3. Build and run. Enter the HTTPS origin of your Plex Open Web server and its app password. This is not a Plex account login or a direct Plex Media Server address.

The server needs to be reachable from the device. For a private network, connect that network or VPN first. Tested with Plex Open Web 0.26.2. The app keeps the server address and a server-issued session cookie, not your password. Sign out in Settings to clear the session. Downloads remain on this device until removed.

## Development

The Xcode project is included. No third-party Swift dependencies or build-time secrets are required. Run `./scripts/check.sh` on a Mac with Xcode selected to run the core tests and build the app for the simulator. The tests use fixtures and do not need a Plex server.

`Core/` contains the HTTP client, response models and subtitle parser. `App/` contains the SwiftUI screens, player and local storage. If you change the target configuration or add source files, update `project.yml` as needed, run `xcodegen generate`, and commit the regenerated project alongside the change.

## iOS behavior

- Video and ZIP transfers use a background URL session. The app requests extra time to prepare downloads, including continued processing on iOS 26 and later. iOS controls scheduling and may interrupt work. Pending preparations can resume during a background processing opportunity or on the next connected launch. Force-quitting can interrupt transfers. Notification permission is optional.
- ZIP files are private copies until exported. Removing a ZIP from Downloads does not delete files previously exported to Files. Offline playback progress stays local.
- Offline mode uses network reachability, local tunnel addresses and server errors. These signals do not reveal the Airplane Mode switch or guarantee another app's VPN session. Reconnect is manual.
- With a WebVTT track selected, the player prepares a captioned Picture in Picture stream and offers it in Playback options when available. It uses the same playback clock as the inline player. Without captions, or when frames are unavailable, the player keeps the native AVKit controls. Skip Intro remains inside the app.
