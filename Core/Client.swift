import Foundation

enum ServerError: LocalizedError {
    case address, session, password, media, reply(String)

    var errorDescription: String? {
        switch self {
        case .address: "Use the HTTPS address of your Plex Open Web server."
        case .session: "Your session expired. Sign in again."
        case .password: "Incorrect server password."
        case .media: "This title has no playable file."
        case .reply(let message): message
        }
    }
}

struct Endpoint: Hashable {
    let base: URL

    init(_ address: String) throws {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = text.contains("://") ? text : "https://" + text
        guard var parts = URLComponents(string: raw), let host = parts.host, !host.isEmpty,
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.fragment == nil, parts.query == nil, ["", "/"].contains(parts.path),
              (1...65535).contains(parts.port ?? 443) else { throw ServerError.address }
        parts.scheme = "https"
        parts.host = host.lowercased()
        parts.path = ""
        guard let url = parts.url else { throw ServerError.address }
        base = url
    }

    func accepts(_ url: URL) -> Bool {
        url.scheme == base.scheme && url.host?.lowercased() == base.host?.lowercased()
            && (url.port ?? 443) == (base.port ?? 443) && url.user == nil && url.password == nil
    }

    func url(_ path: String, _ query: [String: String] = [:]) throws -> URL {
        guard let result = URL(string: path, relativeTo: base)?.absoluteURL, accepts(result),
              var parts = URLComponents(url: result, resolvingAgainstBaseURL: true) else {
            throw ServerError.address
        }
        if !query.isEmpty {
            parts.queryItems = (parts.queryItems ?? []) + query.sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = parts.url else { throw ServerError.address }
        return url
    }

    func stream(for item: Media, session: String, forceHLS: Bool = false) throws -> URL {
        if !forceHLS {
            if item.savedPlayback?.ready == true, let path = item.savedPlayback?.streamUrl {
                return try url(path)
            }
            if !item.needsHLS, let path = item.streamUrl { return try url(path) }
        }
        guard let key = item.partKey else { throw ServerError.media }
        return try url("/api/stream-compatible", [
            "partKey": key, "ratingKey": item.id, "format": "hls", "session": session
        ])
    }
}

private final class SameServer: NSObject, URLSessionTaskDelegate {
    let endpoint: Endpoint
    init(_ endpoint: Endpoint) { self.endpoint = endpoint }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(endpoint.accepts) == true ? request : nil)
    }
}

final class Client: Sendable {
    let endpoint: Endpoint
    let network: URLSession
    private let flights = MetadataFlights()

    init(_ endpoint: Endpoint) {
        self.endpoint = endpoint
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        network = URLSession(configuration: config, delegate: SameServer(endpoint), delegateQueue: nil)
    }

    deinit { network.invalidateAndCancel() }

    func clearSession() {
        let store = HTTPCookieStorage.shared
        for cookie in store.cookies(for: endpoint.base) ?? [] { store.deleteCookie(cookie) }
    }

    func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        try await decode(URLRequest(url: endpoint.url(path, query)))
    }

    func post<T: Decodable>(_ path: String, _ fields: [String: Any]) async throws -> T {
        var request = URLRequest(url: try endpoint.url(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        return try await decode(request)
    }

    func data(_ path: String) async throws -> Data {
        try await load(URLRequest(url: endpoint.url(path)))
    }

    private func decode<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data = try await load(request)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func load(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 401 { throw ServerError.session }
        if http.statusCode == 403 && request.url?.path == "/api/login" { throw ServerError.password }
        guard (200..<300).contains(http.statusCode) else {
            let failure = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let message = failure?["message"] as? String ?? (failure?["error"] as? String)?.replacingOccurrences(of: "_", with: " ")
            throw ServerError.reply(message ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
        return data
    }

    func bootstrap(_ selection: Selection, quick: Bool = false) async throws -> Bootstrap {
        var query = selection.query()
        query["includeBrowse"] = "1"
        query["libraryKey"] = selection.library
        var request = URLRequest(url: try endpoint.url("/api/bootstrap", query))
        if quick { request.timeoutInterval = 8 }
        let result: Bootstrap = try await decode(request)
        guard result.authenticated else { throw ServerError.session }
        return result
    }

    func metadata(_ id: String, refresh: Bool = false) async throws -> Media {
        let items = try await flights.fetch([id], refresh: refresh) { [self] _ in
            [try await single(id, refresh: refresh)]
        }
        if let item = items.first { return item }
        // A prefetch batch may omit a title that is still available individually.
        return try await single(id, refresh: refresh)
    }

    private func single(_ id: String, refresh: Bool) async throws -> Media {
        let result: ResultItem = try await get("/api/metadata/" + id, refresh ? ["refresh": "1"] : [:])
        guard let item = result.item, item.id == id else { throw ServerError.media }
        return item
    }

    func batch(_ ids: [String]) async throws -> [Media] {
        try await flights.fetch(Array(ids.prefix(12)), batch: true) { [self] keys in
            let result: Page = try await get("/api/metadata-batch", ["ratingKeys": keys.joined(separator: ",")])
            return result.items
        }
    }
}
