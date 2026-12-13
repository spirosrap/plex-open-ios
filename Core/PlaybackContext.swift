import Foundation

// An empty queue is a hard stop, not an instruction to look up another episode.
enum PlaybackContext: Equatable {
    case library, downloads, queue([Media])

    static func start(_ item: Media, downloads: Bool, queue: [Media]?) -> Self {
        if downloads { return .downloads }
        guard let queue else { return .library }
        guard let index = queue.firstIndex(of: item) else { return .queue([]) }
        return .queue(queue.dropFirst(index + 1).filter(\.playable))
    }

    var next: Media? {
        if case .queue(let items) = self { return items.first }
        return nil
    }

    var advanced: Self {
        if case .queue(let items) = self { return .queue(Array(items.dropFirst())) }
        return self
    }

    func lookupNext(for item: Media) -> Bool { self == .library && item.episode }

    func countdown(next: Media?, autoplay: Bool) -> Int? {
        autoplay && next != nil && self != .downloads ? 5 : nil
    }
}
