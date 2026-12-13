import AVKit
import SwiftUI

private struct SystemPlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    let fill: Bool
    let captionPicture: Bool
    let onTap: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let onTap: () -> Void
        init(_ onTap: @escaping () -> Void) { self.onTap = onTap }
        @objc func reveal() { onTap() }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onTap) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        controller.allowsPictureInPicturePlayback = !captionPicture
        controller.canStartPictureInPictureAutomaticallyFromInline = !captionPicture
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.reveal))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        controller.view.addGestureRecognizer(tap)
        controller.exitsFullScreenWhenPlaybackEnds = false
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        controller.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        controller.allowsPictureInPicturePlayback = !captionPicture
        controller.canStartPictureInPictureAutomaticallyFromInline = !captionPicture
    }
}

struct PlayerScreen: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("autoplay") private var autoplay = true
    @State private var request: PlaybackRequest
    @State private var player = AVPlayer()
    @State private var picture = CaptionPicture()
    @State private var media: Media
    @State private var next: Media?
    @State private var countdown: Int?
    @State private var session: String?
    @State private var failure: String?
    @State private var preparing = true
    @State private var trackError = false
    @State private var selecting = false
    @AppStorage("playbackSpeed") private var speed = 1.0
    @State private var videoSize = CGSize.zero
    @State private var fill = false
    @State private var skipped = false
    @State private var source = ""
    @State private var copies = false
    @State private var removeLocal = false
    @State private var markerRevision = 0
    @State private var cues: [Cue] = []
    @State private var subtitle = ""
    @State private var trackID = "off"
    @State private var cueRevision = 0
    @State private var currentTime: Double = 0
    @State private var started = false
    @State private var ended = false
    @State private var retry = 0
    @State private var lastReport: Task<Void, Never>?
    @State private var controlsVisible = true
    @State private var lastInteraction = Date()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    init(request: PlaybackRequest) {
        _request = State(initialValue: request)
        _media = State(initialValue: request.item)
    }

    var body: some View {
        VStack(spacing: 0) {
            if controlsVisible || voiceOver || preparing || failure != nil {
                controls
                    .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in reveal() })
            }
            ZStack {
                PictureSurface(picture: picture).allowsHitTesting(false)
                SystemPlayer(player: player, fill: fill, captionPicture: picture.ready, onTap: reveal)
                    .background(Color.black)
                if let failure {
                    VStack(spacing: 20) {
                        Text(failure).multilineTextAlignment(.center)
                        Button("Try again") { retry += 1 }.buttonStyle(.borderedProminent).tint(.gold).foregroundStyle(.black)
                    }.padding().background(.black.opacity(0.9))
                } else if preparing {
                    ProgressView().tint(.white)
                }
                if !subtitle.isEmpty {
                    GeometryReader { geo in
                        let bounds = CGRect(origin: .zero, size: geo.size)
                        let picture = !fill && videoSize.width > 0 && videoSize.height > 0
                            ? AVMakeRect(aspectRatio: videoSize, insideRect: bounds) : bounds
                        Text(subtitle).font(.body.weight(.semibold))
                            .multilineTextAlignment(.center).foregroundStyle(.white)
                            .padding(5).background(.black.opacity(0.78))
                            .padding(.horizontal, 12)
                            .frame(width: geo.size.width, height: max(0, min(geo.size.height * 0.84, picture.maxY - 8)),
                                   alignment: .bottom)
                    }.allowsHitTesting(false)
                }
                if media.episode, !skipped, let marker = media.introMarker,
                   marker.isVisible(at: currentTime * 1000) {
                    VStack {
                        HStack {
                            Spacer()
                            Button("Skip intro") {
                                skipped = true
                                player.seek(to: CMTime(value: marker.target(duration: media.duration), timescale: 1000))
                            }.buttonStyle(.borderedProminent).tint(.gold).foregroundStyle(.black)
                        }
                        Spacer()
                    }.padding()
                }
                if let count = countdown, let next {
                    VStack(spacing: 10) {
                        Text("Up next in \(count)").font(.caption)
                        Text(next.displayTitle).font(.headline)
                        HStack {
                            Button("Cancel") { countdown = nil }
                            Button("Play now") { advance() }.buttonStyle(.borderedProminent).tint(.gold).foregroundStyle(.black)
                        }
                    }.padding().background(.black.opacity(0.92), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white).tint(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden(!controlsVisible)
        .onChange(of: autoplay) { _, enabled in if !enabled { countdown = nil } }
        .onChange(of: selecting) { _, _ in reveal() }
        .onChange(of: copies) { _, _ in reveal() }
        .task(id: "\(request.id)-\(retry)") { await prepare() }
        .task(id: cueRevision) { await loadTrack() }
        .task(id: markerRevision) { await pollMarker() }
        .task { await monitor() }
        .task(id: countdown) {
            guard let count = countdown else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, autoplay, countdown == count else { return }
            if count > 1 { countdown = count - 1 } else { advance() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            started = true
            ended = true
            record("ended")
            reveal()
            countdown = request.context.countdown(next: next, autoplay: autoplay)
        }
        .sheet(isPresented: $selecting) {
            CaptionPicker(media: media) { updated in
                guard updated.id == media.id else { return }
                media.subtitles = updated.subtitles
                let selected = store.trackID(updated)
                if trackID != selected || cues.isEmpty {
                    trackID = selected
                    cueRevision += 1
                }
            }
        }
        .sheet(isPresented: $copies) {
            NavigationStack {
                List {
                    if let progress = store.downloads.jobs[media.id] {
                        ProgressView(value: store.downloads.progressByID[media.id]) { Text(progress) }
                        Button("Cancel download") { store.downloads.cancel(id: media.id) }
                    } else if store.downloads.video(media) != nil {
                        Button("Remove offline copy", role: .destructive) { removeLocal = true }
                    } else if store.browsingServer, let api = store.client {
                        Button("Save offline", systemImage: "arrow.down.circle") { store.downloads.save(media, using: api) }
                            .disabled(store.downloads.preparing.contains(media.id))
                    }
                    if store.browsingServer { RemoteCopies(item: media).buttonStyle(.borderless) }
                }
                .navigationTitle("Copies").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { copies = false } }
                .confirmationDialog("Remove this download and close playback?", isPresented: $removeLocal,
                                    titleVisibility: .visible) {
                    Button("Remove from this device", role: .destructive) {
                        do {
                            try store.downloads.remove(media)
                            copies = false
                            store.player = nil
                            if !store.browsingServer, store.path.last == .title(media) { store.path.removeLast() }
                        } catch { store.report(error) }
                    }
                }
            }.presentationDetents([.medium, .large])
        }
        .alert("Couldn't load this subtitle", isPresented: $trackError) {
            Button("Choose another") { selecting = true }
            Button("OK", role: .cancel) {}
        }
        .onDisappear {
            finish()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 40, height: 44) }
                .accessibilityLabel("Close player")
            VStack(alignment: .leading, spacing: 2) {
                Text(media.displayTitle).font(.subheadline.bold()).lineLimit(1)
                if !source.isEmpty { Text(source).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                ForEach([0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { rate in
                    Button("\(rate.formatted())x") {
                        speed = rate
                        player.defaultRate = Float(rate)
                        if player.rate > 0 { player.rate = Float(rate) }
                    }
                }
            } label: { Text("\(speed.formatted())x").frame(minWidth: 36, minHeight: 44) }
            Button { selecting = true } label: {
                Image(systemName: "captions.bubble").frame(width: 40, height: 44)
            }.accessibilityLabel("Subtitles")
            if next != nil {
                Button(action: advance) { Image(systemName: "forward.end.fill").frame(width: 40, height: 44) }
                    .accessibilityLabel("Next title")
            }
            Menu {
                Button(fill ? "Fit" : "Fill", systemImage: "aspectratio") { fill.toggle() }
                if picture.ready {
                    Button("Picture in Picture", systemImage: "pip.enter") { picture.start() }
                }
                Button("Start over", systemImage: "arrow.counterclockwise") {
                    countdown = nil
                    currentTime = 0
                    skipped = false
                    ended = false
                    record("restarted")
                    player.seek(to: .zero)
                    player.play()
                }.disabled(preparing)
                Toggle("Autoplay next title", isOn: $autoplay)
                Button("Copies", systemImage: "arrow.down.circle") { copies = true }
            } label: { Image(systemName: "ellipsis.circle").frame(width: 40, height: 44) }
                .accessibilityLabel("Playback options")
        }.padding(.horizontal, 6)
    }

    private func reveal() {
        controlsVisible = true
        lastInteraction = Date()
    }

    private func advance() {
        guard let next else { return }
        finish()
        request = PlaybackRequest(item: next, restart: false, context: request.context.advanced)
        media = next
        self.next = nil
        countdown = nil
    }

    private func prepare() async {
        preparing = true
        picture.reset()
        cues = []
        subtitle = ""
        player.replaceCurrentItem(with: nil)
        videoSize = .zero
        skipped = false
        source = ""
        failure = nil
        started = false
        ended = false
        next = request.context.next
        reveal()
        currentTime = 0
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
            let local = store.downloads.video(request.item)
            var title = request.item
            if let localItem = store.downloads.items.first(where: { $0.id == title.id }), local != nil {
                let available = title.tracks
                title = localItem
                if store.online && !available.isEmpty {
                    let ids = Set(available.map(\.id))
                    title.subtitles = available + localItem.tracks.filter { !ids.contains($0.id) }
                }
            } else if request.context == .downloads || store.downloads.sizes[title.id] != nil {
                throw ServerError.reply("The local video is missing or incomplete. Nothing was streamed.")
            } else if store.online {
                title = try await store.metadata(title.id)
            } else { throw ServerError.media }
            try Task.checkCancellation()
            media = store.adjusted(title)
            markerRevision += 1
            if request.restart {
                media.viewOffset = 0
                UserDefaults.standard.removeObject(forKey: store.progressKey(media))
                record("restarted")
            }
            trackID = store.trackID(media)
            cueRevision += 1
            do {
                try await start(local: local, forceHLS: false)
            } catch {
                try Task.checkCancellation()
                guard session == nil, local == nil else { throw error }
                player.replaceCurrentItem(with: nil)
                try await start(local: nil, forceHLS: true)
            }
            preparing = false
            reveal()
            if request.context.lookupNext(for: media), store.browsingServer, let api = store.client {
                let info: Neighbors? = try? await api.get("/api/episode-neighbors", ["ratingKey": media.id])
                if !Task.isCancelled { next = info?.next }
            }
        } catch {
            if !Task.isCancelled {
                endSession()
                failure = error.localizedDescription
            }
        }
    }

    private func start(local: URL?, forceHLS: Bool) async throws {
        let asset: AVURLAsset
        if let local {
            source = "On device"
            asset = AVURLAsset(url: local)
        } else {
            guard let api = store.client else { throw ServerError.session }
            let identifier = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            if let copy = store.downloads.serverCopies[media.id] { media.savedPlayback = copy }
            let url = try api.endpoint.stream(for: media, session: identifier, forceHLS: forceHLS)
            source = url.path == "/api/stream-compatible" ? "Compatible" : media.savedPlayback?.ready == true ? "Server copy" : "Direct"
            if url.path == "/api/stream-compatible" { session = identifier }
            let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
            asset = AVURLAsset(url: url, options: [AVURLAssetHTTPCookiesKey: cookies])
        }
        guard try await asset.load(.isPlayable) else { throw ServerError.media }
        try Task.checkCancellation()
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        for _ in 0..<300 {
            if item.status == .readyToPlay { break }
            if item.status == .failed { throw item.error ?? ServerError.media }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard item.status == .readyToPlay else { throw URLError(.timedOut) }
        if media.resume > 0 {
            await player.seek(to: CMTime(value: media.resume, timescale: 1000))
        }
        try Task.checkCancellation()
        player.defaultRate = Float(speed)
        player.play()
        picture.configure(player: player, cues: cues)
    }

    private func pollMarker() async {
        guard markerRevision > 0, media.episode, media.introMarker == nil, media.introAnalysis?.finished != true,
              store.browsingServer, let api = store.client else { return }
        let key = media.id
        let query = ["ratingKey": key, "seasonKey": media.parentRatingKey ?? ""]
        for attempt in 0..<60 {
            do { try await Task.sleep(for: .milliseconds(attempt == 0 ? 1500 : 5000)) } catch { return }
            guard store.online, key == media.id else { return }
            guard let result: MarkerResponse = try? await api.get("/api/intro-marker", query) else { continue }
            guard !Task.isCancelled, result.ratingKey == media.id else { return }
            media.introMarker = result.introMarker
            media.introAnalysis = result.introAnalysis
            if result.introMarker != nil || result.introAnalysis?.finished == true {
                store.downloads.update(media)
                return
            }
        }
    }

    private func loadTrack() async {
        subtitle = ""
        cues = []
        picture.reset()
        guard let track = media.tracks.first(where: { $0.id == trackID }), let path = track.subtitleUrl else { return }
        do {
            let file = store.downloads.subtitle(media, track)
            let data: Data
            if FileManager.default.fileExists(atPath: file.path) { data = try Data(contentsOf: file) }
            else if let api = store.client, store.online { data = try await api.data(path) }
            else { throw ServerError.media }
            let parsed = await Task.detached { Cue.parse(String(decoding: data, as: UTF8.self)) }.value
            try Task.checkCancellation()
            if parsed.isEmpty { throw ServerError.media }
            cues = parsed
            if !preparing { picture.configure(player: player, cues: cues) }
        } catch { if !Task.isCancelled { trackError = true } }
    }

    private func monitor() async {
        var ticks = 0
        var playing = false
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard !preparing, let item = player.currentItem else {
                playing = false
                ticks = 0
                continue
            }
            if item.status == .failed && failure == nil {
                failure = item.error?.localizedDescription ?? "Playback stopped."
                endSession()
            }
            guard item.status == .readyToPlay else { continue }
            if item.presentationSize != videoSize { videoSize = item.presentationSize }
            let seconds = player.currentTime().seconds
            guard seconds.isFinite else { continue }
            currentTime = seconds
            let line = Cue.at(seconds, in: cues)
            if subtitle != line { subtitle = line }
            if player.timeControlStatus == .playing {
                if controlsVisible && !selecting && !copies && !voiceOver && -lastInteraction.timeIntervalSinceNow > 4 {
                    controlsVisible = false
                }
                if ended { countdown = nil }
                started = true
                playing = true
                ended = false
                ticks += 1
                if ticks == 75 { record("playing"); ticks = 0 }
            } else if playing && !ended && player.timeControlStatus == .paused {
                reveal()
                playing = false
                record("paused")
            }
        }
    }

    private func record(_ state: String) {
        guard started || state == "restarted" else { return }
        let position = state == "restarted" ? 0 : Int64(currentTime * 1000)
        let duration = media.duration ?? 0
        let watched = state == "ended" || (state != "restarted" && duration > 0 && position > 0 &&
            (position >= duration * 9 / 10 || duration - position <= 120_000))
        let offset = watched || position < 10_000 ? 0 : position
        media.viewOffset = offset
        if watched { media.viewCount = 1 }
        else if state == "restarted" { media.viewCount = 0 }
        UserDefaults.standard.set(offset, forKey: store.progressKey(media))
        guard store.online, let api = store.client else { return }
        let previous = lastReport
        let key = media.id
        lastReport = Task {
            await previous?.value
            let _: Outcome? = try? await api.post("/api/playback-progress", [
                "ratingKey": key, "timeMs": position, "durationMs": duration, "state": state
            ])
        }
    }

    private func endSession() {
        if let session, let api = store.client {
            Task { let _: Outcome? = try? await api.post("/api/plex-hls-stop", ["id": session]) }
        }
        session = nil
    }

    private func finish() {
        picture.reset()
        player.pause()
        if started && !ended { record("stopped") }
        if started || request.restart {
            store.update(media)
            let report = lastReport
            Task {
                await report?.value
                store.refreshResume()
            }
        }
        started = false
        subtitle = ""
        cues = []
        endSession()
        player.replaceCurrentItem(with: nil)
    }
}
