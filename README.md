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

- Video and ZIP transfers use a background URL session. Preparation and subtitle collection happen before the video transfer. If iOS suspends the app during preparation, return to the app to continue. Force-quitting can interrupt transfers. Notification permission is optional; Downloads always has progress and cancellation controls.
- ZIP files are private copies until exported. Removing a ZIP from Downloads does not delete files previously exported to Files. Offline playback progress stays local.
- Offline mode uses network reachability and server errors, not a direct reading of the Airplane Mode switch or another app's VPN status. It stays offline until Reconnect now is selected.
- AVKit handles Picture in Picture and background playback. The custom subtitle overlay and Skip Intro button appear inside the app, not in the system Picture in Picture window.
