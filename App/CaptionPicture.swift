import AVKit
import SwiftUI

struct PictureSurface: UIViewRepresentable {
    let picture: CaptionPicture
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.layer.addSublayer(picture.layer)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        picture.layer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        return CGSize(width: width, height: height)
    }
}

@MainActor @Observable
final class CaptionPicture: NSObject, @MainActor AVPictureInPictureControllerDelegate,
                          @MainActor AVPictureInPictureSampleBufferPlaybackDelegate {
    let layer = AVSampleBufferDisplayLayer()
    private(set) var ready = false
    private var running = false
    private var controller: AVPictureInPictureController?
    private weak var player: AVPlayer?
    private weak var item: AVPlayerItem?
    private var output: AVPlayerItemVideoOutput?
    private var clock: Task<Void, Never>?
    private var cues: [Cue] = []
    private let frames = PictureFrames()
    private var paused = false
    private var lastTime: CMTime = .invalid

    func configure(player: AVPlayer, cues: [Cue]) {
        guard !cues.isEmpty, let item = player.currentItem,
              AVPictureInPictureController.isPictureInPictureSupported() else {
            reset()
            return
        }
        if item === self.item {
            self.cues = cues
            return
        }
        reset()
        self.player = player
        self.item = item
        self.cues = cues
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        self.output = output
        item.add(output)
        layer.controlTimebase = item.timebase
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        self.controller = controller
        // Prime a single frame to make PiP available. Don't composite continuously while inline.
        clock = Task { [weak self] in
            for _ in 0..<50 {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, !self.running else { return }
                if !self.lastTime.isValid { self.render() }
                if self.lastTime.isValid && controller.isPictureInPicturePossible {
                    self.ready = true
                    return
                }
            }
            if self?.running == false { self?.reset() }
        }
    }

    func reset() {
        clock?.cancel()
        clock = nil
        controller?.delegate = nil
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        controller = nil
        if let output { item?.remove(output) }
        output = nil
        item = nil
        player?.audiovisualBackgroundPlaybackPolicy = .automatic
        player = nil
        ready = false
        running = false
        cues = []
        lastTime = .invalid
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true)
        layer.controlTimebase = nil
    }

    func start() {
        guard let controller, controller.isPictureInPicturePossible else { reset(); return }
        render()
        controller.startPictureInPicture()
    }

    private func render() {
        guard let player, player.currentItem === item, let output else { return }
        let renderer = layer.sampleBufferRenderer
        let time = player.currentTime()
        guard time.isNumeric else { return }
        if paused != (player.rate == 0) {
            paused = player.rate == 0
            controller?.invalidatePlaybackState()
        }
        if renderer.requiresFlushToResumeDecoding || (lastTime.isNumeric && abs(time.seconds - lastTime.seconds) > 1) {
            renderer.flush()
            lastTime = .invalid
        }
        guard renderer.isReadyForMoreMediaData, output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil),
              let sample = frames.make(buffer, text: Cue.at(time.seconds, in: cues), time: time) else { return }
        renderer.enqueue(sample)
        lastTime = time
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        running = true
        ready = true
        player?.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        clock?.cancel()
        clock = Task { [weak self] in
            while self?.running == true && !Task.isCancelled {
                self?.render()
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            }
        }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        reset()
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        running = false
        clock?.cancel()
        player?.audiovisualBackgroundPlaybackPolicy = .automatic
        if UIApplication.shared.applicationState == .background { player?.pause() }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        if playing { player?.play() } else { player?.pause() }
        controller.invalidatePlaybackState()
    }

    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        player?.rate == 0
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        guard let item else { return .invalid }
        return CMTimeRange(start: .zero, duration: item.duration.isNumeric ? item.duration : .positiveInfinity)
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    didTransitionToRenderSize size: CMVideoDimensions) {}

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    skipByInterval interval: CMTime, completion: @escaping () -> Void) {
        guard let player, let item else { completion(); return }
        let target = max(.zero, player.currentTime() + interval)
        player.seek(to: item.duration.isNumeric ? min(target, item.duration) : target) { _ in completion() }
    }
}
