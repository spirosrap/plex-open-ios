import SwiftUI

struct CaptionPicker: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("language") private var language = "el"
    let media: Media
    let onChange: (Media) -> Void
    @State private var query = ""
    @State private var results: [SubtitleSearch.Match] = []
    @State private var pending: SubtitleSearch.Match?
    @State private var busy = false
    @State private var message = ""
    @State private var fresh: Media?
    private var current: Media { fresh ?? media }

    var body: some View {
        NavigationStack {
            List {
                Section("On this title") {
                    choice("Off", id: "off")
                    ForEach(current.tracks) { track in choice(track.name, id: track.id, source: track.details) }
                    if store.online {
                        Button("Refresh tracks", systemImage: "arrow.clockwise") { Task { await refresh() } }.disabled(busy)
                    }
                }
                if store.online {
                    Section("OpenSubtitles") {
                        TextField("Title or filename", text: $query).autocorrectionDisabled().onSubmit(search)
                        Picker("Language", selection: $language) {
                            Text("All languages").tag("all")
                            ForEach(languages, id: \.self) { code in
                                Text(Locale.current.localizedString(forLanguageCode: code) ?? code).tag(code)
                            }
                        }.onChange(of: language) { _, _ in results = [] }
                        Button("Search", action: search).disabled(query.isEmpty || busy)
                    }
                    if busy { ProgressView() }
                    if !message.isEmpty { Text(message).font(.footnote) }
                    ForEach(results) { match in
                        Button {
                            pending = match
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(match.fileName ?? match.release ?? "Subtitle").font(.subheadline)
                                    if !match.details.isEmpty {
                                        Text(match.details).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            } icon: { Image(systemName: "arrow.down.circle") }
                        }.disabled(busy)
                    }
                }
            }
            .navigationTitle("Subtitles").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { query = media.subtitleQuery }
            .task(id: media.id) { await refresh() }
            .confirmationDialog("Add subtitle to the Plex server?", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }),
                titleVisibility: .visible, presenting: pending) { match in
                Button("Download subtitle") { download(match) }
            } message: { match in Text(match.fileName ?? match.release ?? "") }
        }
    }

    private func refresh() async {
        guard store.online, !busy, let api = store.client else { return }
        busy = true
        message = ""
        defer { busy = false }
        do {
            let result = try await store.downloads.refreshTracks(media, using: api)
            guard !Task.isCancelled, store.online, api === store.client else { return }
            fresh = result
            store.cache.insert([result])
            let selected = store.trackID(result)
            if let stream = result.tracks.first(where: { $0.id == selected })?.streamId,
               UserDefaults.standard.string(forKey: store.trackKey(result)) == selected {
                UserDefaults.standard.set(stream, forKey: store.trackKey(result) + ".stream")
            }
            onChange(result)
            if store.downloads.video(result) != nil {
                let missing = result.tracks.filter { !FileManager.default.fileExists(atPath: store.downloads.subtitle(result, $0).path) }
                message = missing.isEmpty ? "Offline subtitles updated." : "\(missing.count) tracks couldn't be saved offline."
            }
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    private func choice(_ label: String, id: String, source: String = "") -> some View {
        let selected = store.trackID(current)
        return Button {
            select(id, current)
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(label).foregroundStyle(.primary)
                    if !source.isEmpty { Text(source).foregroundStyle(.secondary).font(.caption) }
                }
                Spacer()
                if selected == id { Image(systemName: "checkmark") }
            }
        }
    }

    private func select(_ id: String, _ item: Media) {
        UserDefaults.standard.set(id, forKey: store.trackKey(item))
        UserDefaults.standard.set(item.tracks.first { $0.id == id }?.streamId, forKey: store.trackKey(item) + ".stream")
        store.cache.insert([item])
        if store.online, let fields = item.subtitleSelection(id), let api = store.client {
            Task {
                do { let _: Outcome = try await api.post("/api/subtitle-selection", fields) }
                catch { store.error = "Selected on this device. Plex could not save the selection." }
            }
        }
        if store.online, let client = store.client, let track = item.tracks.first(where: { $0.id == id }),
           store.downloads.video(item) != nil,
           !FileManager.default.fileExists(atPath: store.downloads.subtitle(item, track).path) {
            Task {
                do { try await store.downloads.keep(track, for: item, using: client) }
                catch { store.downloads.error = "The selected subtitle couldn't be saved for offline playback." }
            }
        }
        onChange(item)
        dismiss()
    }

    private func search() {
        guard let client = store.client, !busy, !query.isEmpty else { return }
        busy = true
        message = ""
        results = []
        let requestedLanguage = language
        Task {
            defer { busy = false }
            do {
                let found: SubtitleSearch = try await client.get("/api/subtitle-search", [
                    "ratingKey": media.id, "language": requestedLanguage, "query": query
                ])
                guard language == requestedLanguage else { return }
                results = found.results.filter { $0.fileId != nil }
                message = found.message ?? (results.isEmpty ? "No subtitles found." : "")
            } catch { message = error.localizedDescription }
        }
    }

    private func download(_ match: SubtitleSearch.Match) {
        guard let client = store.client, let fileID = match.fileId else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let result: NewCaption = try await client.post("/api/subtitle-download",
                    ["ratingKey": media.id, "language": match.downloadLanguage(fallback: language), "fileId": fileID])
                var updated = current
                updated.subtitles = [result.subtitle] + current.tracks.filter { $0.id != result.subtitle.id }
                select(result.subtitle.id, updated)
            } catch { message = error.localizedDescription }
        }
    }
}

extension Store {
    func trackKey(_ item: Media) -> String { "caption." + downloads.namespace + "." + item.id }
    func trackID(_ item: Media) -> String {
        let remembered = UserDefaults.standard.string(forKey: trackKey(item))
        if let remembered, remembered == "off" || item.tracks.contains(where: { $0.id == remembered }) {
            return remembered
        }
        if let stream = UserDefaults.standard.string(forKey: trackKey(item) + ".stream"),
           let track = item.tracks.first(where: { $0.streamId == stream }) {
            return track.id
        }
        return item.defaultTrack?.id ?? "off"
    }
}
