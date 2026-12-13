import SwiftUI

@MainActor @Observable
final class Store {
    enum Phase { case starting, login, signedIn, offline }
    var phase: Phase = .starting
    var serverURL = UserDefaults.standard.string(forKey: "server") ?? ""
    var serverName = ""
    var version = ""
    var loginMessage = ""
    var loginBusy = false
    var client: Client?
    var libraries: [Library] = []
    var genres: [Library] = []
    var selection = Selection()
    var page: [Media] = []
    var total = 0
    var onDeck: [Media] = []
    var saved = Set<String>()
    var queue: [String] = []
    var loading = false
    var loadingMore = false
    var loadError: String?
    var error: String?
    var player: PlaybackRequest?
    var path: [Route] = []
    let downloads = Downloads.shared
    var libraryRevision = 0
    let cache = LibraryCache()
    let connection = Reachability()
    var tailnet: Bool { client?.endpoint.base.host?.hasSuffix(".ts.net") == true }
    var offlineMessage: String { connection.explanation(tailnet: tailnet, fallback: loginMessage) }
    private var warmTask: Task<Void, Never>?
    var showResume = UserDefaults.standard.object(forKey: "showResume") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showResume, forKey: "showResume")
            refreshResume()
        }
    }

    private var generation = 0
    private var resumeTask: Task<Void, Never>?
    private var browseTask: Task<Void, Never>?
    private var selectionKey: String { "selection." + downloads.namespace }
    var library: Library? { libraries.first { $0.key == selection.library } }
    var online: Bool { phase == .signedIn }

    func start() async {
        guard phase == .starting else { return }
        guard !UserDefaults.standard.bool(forKey: "signedOut") else { phase = .login; return }
        guard !serverURL.isEmpty else { phase = .login; return }
        await connect(address: serverURL, password: nil)
    }

    func connect(address: String, password: String?) async {
        guard !loginBusy else { return }
        let starting = phase == .starting
        loginBusy = true
        loginMessage = ""
        defer { loginBusy = false }
        do {
            let endpoint = try Endpoint(address)
            let api = Client(endpoint)
            if let password {
                let auth: Auth = try await api.post("/api/login", ["password": password])
                guard auth.authenticated else { throw ServerError.password }
            }
            client = api
            serverURL = endpoint.base.absoluteString
            UserDefaults.standard.set(serverURL, forKey: "server")
            downloads.select(endpoint)
            cache.select(downloads.namespace)
            selection = UserDefaults.standard.data(forKey: selectionKey)
                .flatMap { try? JSONDecoder().decode(Selection.self, from: $0) } ?? Selection()
            if password == nil, !downloads.items.isEmpty {
                if connection.available == nil { try? await Task.sleep(for: .milliseconds(90)) }
                if connection.available == false || (starting && UserDefaults.standard.bool(forKey: "stayOffline")) {
                    useOffline()
                    return
                }
            }
            let request = selection
            let revision = generation
            if starting, !(HTTPCookieStorage.shared.cookies(for: endpoint.base) ?? []).isEmpty,
               let cached = cache.snapshot(for: request) {
                show(cached, cached: true)
            }
            let data: Bootstrap
            do { data = try await api.bootstrap(request) }
            catch {
                guard api === client, revision == generation else { return }
                throw error
            }
            guard api === client, revision == generation else { return }
            UserDefaults.standard.removeObject(forKey: "stayOffline")
            UserDefaults.standard.removeObject(forKey: "signedOut")
            if phase != .signedIn { path = [] }
            show(data, cached: false)
            downloads.repair(using: api)
        } catch {
            if case ServerError.session = error {
                signOut()
                loginMessage = error.localizedDescription
            } else if password == nil, !downloads.items.isEmpty {
                useOffline(error.localizedDescription)
            } else {
                loginMessage = error.localizedDescription
                phase = .login
            }
        }
    }

    private func show(_ data: Bootstrap, cached: Bool) {
        serverName = data.server?.friendlyName ?? "Plex"
        version = data.version ?? ""
        libraries = data.libraries ?? []
        saved = Set(data.ratingKeys ?? [])
        queue = data.queueRatingKeys ?? []
        selection.library = data.selectedLibraryKey ?? libraries.first?.id ?? ""
        phase = .signedIn
        loadError = nil
        if let browse = data.browse, browse.library == selection.library {
            apply(browse)
            if !cached {
                cache.save(data, selection: selection)
                refreshResume()
            }
        } else if !selection.library.isEmpty && !cached {
            reload()
        }
    }

    func useOffline(_ message: String = "") {
        generation += 1
        warmTask?.cancel()
        browseTask?.cancel()
        resumeTask?.cancel()
        downloads.stopRepairs()
        loading = false
        loadingMore = false
        path = []
        loginMessage = message
        UserDefaults.standard.set(true, forKey: "stayOffline")
        phase = .offline
    }

    func signOut() {
        warmTask?.cancel()
        cache.reset(erase: true)
        UserDefaults.standard.removeObject(forKey: "stayOffline")
        UserDefaults.standard.set(true, forKey: "signedOut")
        let api = client
        api?.clearSession()
        api?.network.invalidateAndCancel()
        generation += 1
        resumeTask?.cancel()
        browseTask?.cancel()
        downloads.stopAll()
        loading = false
        loadingMore = false
        path = []
        client = nil
        saved.removeAll()
        queue.removeAll()
        onDeck = []
        page = []
        libraries = []
        loginMessage = ""
        phase = .login
    }

    func report(_ failure: Error) {
        if case ServerError.session = failure {
            signOut()
            loginMessage = failure.localizedDescription
        } else if !Task.isCancelled {
            error = failure.localizedDescription
        }
    }

    func select(_ newValue: Selection) {
        guard newValue != selection else { return }
        selection = newValue
        reload()
    }

    func reload() {
        guard let api = client, online, library != nil else { return }
        generation += 1
        let request = generation
        let target = selection
        loading = true
        loadingMore = false
        loadError = nil
        page = []
        onDeck = []
        total = 0
        browseTask?.cancel()
        resumeTask?.cancel()
        browseTask = Task {
            defer { if request == generation { loading = false } }
            do {
                let result: Browse = try await api.get("/api/browse/" + target.library, target.query())
                guard request == generation else { return }
                apply(result)
                refreshResume()
            } catch {
                guard request == generation else { return }
                if case ServerError.session = error { report(error) }
                else if error is URLError, !downloads.items.isEmpty { useOffline(error.localizedDescription) }
                else { loadError = error.localizedDescription }
            }
        }
    }

    private func apply(_ browse: Browse) {
        genres = browse.genres
        if !selection.genre.isEmpty && !genres.contains(where: { $0.id == selection.genre }) {
            selection.genre = ""
            reload()
            return
        }
        let result = browse.page
        page = result.items
        warm(page)
        total = result.totalSize ?? page.count
        if let keys = result.ratingKeys { saved = Set(keys) }
        if let keys = result.queueRatingKeys { queue = keys }
        UserDefaults.standard.set(try? JSONEncoder().encode(selection), forKey: selectionKey)
    }

    func more() async {
        guard let api = client, online, !loadingMore, !loading, page.count < total else { return }
        let request = generation
        loadingMore = true
        defer { if request == generation { loadingMore = false } }
        do {
            let next: Page = try await api.get("/api/library/" + selection.library, selection.query(start: page.count))
            guard request == generation else { return }
            if next.items.isEmpty { total = page.count; return }
            page += next.items
            warm(next.items)
            total = next.totalSize ?? page.count
        } catch { if request == generation { report(error) } }
    }

    func refreshResume() {
        resumeTask?.cancel()
        guard online, showResume, selection.showResume, let api = client, let key = library?.key else {
            onDeck = []
            return
        }
        resumeTask = Task {
            let result: Page? = try? await api.get("/api/library/" + key, ["view": "continue"])
            guard !Task.isCancelled else { return }
            onDeck = Array((result?.items ?? []).filter(\.playable).prefix(12))
        }
    }

    func surprise() async {
        guard let api = client else { return }
        let target = selection
        do {
            let response: ResultItem = try await api.get("/api/random-item",
                ["sectionKey": target.library, "genre": target.activeGenre,
                 "unwatched": target.shelf == .unwatched ? "1" : "0"])
            guard target == selection, client === api else { return }
            guard let item = response.item else { throw ServerError.media }
            path.append(.title(item))
        } catch { report(error) }
    }

    func toggle(_ item: Media, list: Bool) async throws {
        guard let api = client else { throw ServerError.session }
        let key = list ? "saved" : "queued"
        let active = list ? saved.contains(item.id) : queue.contains(item.id)
        let result: Membership = try await api.post(list ? "/api/my-list" : "/api/play-queue",
                                                     ["ratingKey": item.id, key: !active])
        guard api === client else { return }
        cache.invalidateMetadata()
        if let keys = result.ratingKeys { saved = Set(keys) }
        if let keys = result.queueRatingKeys { queue = keys }
        if selection.shelf == (list ? .mylist : .queue) { reload() }
    }

    func play(_ item: Media, restart: Bool = false, upcoming: [Media] = []) {
        player = PlaybackRequest(item: item, restart: restart, upcoming: upcoming)
    }

    func progressKey(_ item: Media) -> String { "position." + downloads.namespace + "." + item.id }

    func adjusted(_ item: Media) -> Media {
        var current = item
        let local = Int64(UserDefaults.standard.integer(forKey: progressKey(item)))
        if local > 0 && !(item.watched && (item.viewOffset ?? 0) == 0) {
            current.viewOffset = max(local, current.viewOffset ?? 0)
        }
        return current
    }

    func update(_ media: Media) {
        cache.invalidateMetadata()
        if let position = page.firstIndex(of: media) { page[position] = media }
        downloads.update(media)
        if [.unwatched, .resume].contains(selection.shelf) { reload() }
        else { refreshResume() }
    }

    func metadata(_ id: String, refresh: Bool = false) async throws -> Media {
        guard let api = client else { throw ServerError.session }
        if !refresh, let result = cache.fresh(id) { return result }
        let media = try await api.metadata(id, refresh: refresh)
        guard api === client else { throw CancellationError() }
        cache.insert([media])
        return media
    }

    func warm(_ items: [Media]) {
        warmTask?.cancel()
        guard let api = client, online else { return }
        let keys = items.prefix(10).filter { $0.playable && cache.fresh($0.id) == nil }.map(\.id)
        guard !keys.isEmpty else { return }
        warmTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(260))
                let result = try await api.batch(keys)
                guard !Task.isCancelled, api === client else { return }
                cache.insert(result)
            } catch { /* Optional prefetch; the detail screen can retry on demand. */ }
        }
    }

    func libraryChanged() {
        warmTask?.cancel()
        libraryRevision += 1
        cache.invalidateMetadata()
        reload()
    }

    func metadataChanged(_ item: Media) {
        downloads.refreshMetadata(item)
        if let api = client { Task { await downloads.refreshPoster(item, using: api) } }
        cache.clearImages()
        libraryChanged()
    }

    func deleteCollection(_ item: Media) async {
        guard let api = client, item.type == "collection", item.smart == false else { return }
        do {
            let result: Outcome = try await api.post("/api/collection-management", [
                "action": "delete", "sectionKey": item.librarySectionID ?? selection.library, "collectionRatingKey": item.id
            ])
            guard api === client, result.ok else { return }
            if path.last == .title(item) { path.removeLast() }
            libraryChanged()
        } catch { report(error) }
    }
}

struct PlaybackRequest: Identifiable {
    let id = UUID()
    var item: Media
    var restart: Bool
    var upcoming: [Media]
}

enum Route: Hashable {
    case title(Media), search, downloads, settings
}
