import Foundation

/// A detail tap can join a pending batch. Forced refreshes never reuse an older read.
actor MetadataFlights {
    private struct Flight {
        let token = UUID()
        let refresh: Bool
        let batch: Bool
        let task: Task<[Media], Error>
    }

    private var pending: [String: Flight] = [:]

    func fetch(_ ids: [String], refresh: Bool = false, batch: Bool = false,
               load: @escaping @Sendable ([String]) async throws -> [Media]) async throws -> [Media] {
        try Task.checkCancellation()
        var seen = Set<String>()
        let keys = ids.filter { seen.insert($0).inserted }
        let missing = keys.filter { pending[$0] == nil || (refresh && pending[$0]?.refresh != true) }
        if !missing.isEmpty {
            let flight = Flight(refresh: refresh, batch: batch, task: Task { try await load(missing) })
            for key in missing { pending[key] = flight }
        }
        let requests = keys.compactMap { pending[$0] }
        defer {
            for (key, request) in zip(keys, requests) where pending[key]?.token == request.token {
                pending[key] = nil
            }
        }
        var result: [Media] = []
        for (key, request) in zip(keys, requests) {
            do {
                if let item = try await request.task.value.first(where: { $0.id == key }) {
                    result.append(item)
                }
            } catch {
                // A failed optional prefetch must not prevent a direct request for this title.
                if case ServerError.session = error { throw error }
                if batch || !request.batch || keys.count != 1 { throw error }
            }
        }
        try Task.checkCancellation()
        return result
    }
}
