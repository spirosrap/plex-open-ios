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

## Run

1. Open `PlexOpen.xcodeproj` in Xcode. Select the **PlexOpen** scheme and an iOS 17 or newer simulator, or a connected iPhone or iPad.
2. For a physical device, select your development team under **Signing & Capabilities**. Forks should choose a unique bundle identifier. Keep the same team and bundle identifier across updates to preserve the app's local data.
3. Build and run. Enter the HTTPS origin of your Plex Open Web server and its app password. This is not a Plex account login or a direct Plex Media Server address.

The server needs to be reachable from the device. For a private network, connect that network or VPN first. Tested with Plex Open Web 0.26.2. The app keeps the server address and a server-issued session cookie, not your password. Sign out in Settings to clear the session. Downloads remain on this device until removed.

## Development

The Xcode project is included. No third-party Swift dependencies or build-time secrets are required. Run `./scripts/check.sh` on a Mac with Xcode selected to run the core tests and build the app for the simulator. The tests use fixtures and do not need a Plex server.

`Core/` contains the HTTP client, response models and subtitle parser. `App/` contains the SwiftUI screens, player and local storage. If you change the target configuration or add source files, update `project.yml` as needed, run `xcodegen generate`, and commit the regenerated project alongside the change.

## Scope of 1.0

- Keep the app in the foreground during downloads. Preparing an offline copy can take time and use server disk space. Removing a local copy does not delete anything on the server.
- Offline progress stays local. The subtitle overlay is for the in-app player, not Picture in Picture.
- Use Plex Open Web for metadata matching, collection editing, and deletion of server media.
