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

    var body: some View {
        NavigationStack {
            List {
                Section("On this title") {
                    choice("Off", id: "off")
                    ForEach(media.tracks) { track in choice(track.name, id: track.id) }
                }
                if store.online {
                    Section("OpenSubtitles") {
                        TextField("Title or filename", text: $query).autocorrectionDisabled().onSubmit(search)
                        Picker("Language", selection: $language) {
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
                            Label(match.fileName ?? match.release ?? "Subtitle", systemImage: "arrow.down.circle")
                                .font(.subheadline)
                        }.disabled(busy)
                    }
                }
            }
            .navigationTitle("Subtitles").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { query = media.subtitleQuery }
            .confirmationDialog("Add subtitle to the Plex server?", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }),
                titleVisibility: .visible, presenting: pending) { match in
                Button("Download subtitle") { download(match) }
            } message: { match in Text(match.fileName ?? match.release ?? "") }
        }
    }

    private func choice(_ label: String, id: String) -> some View {
        let selected = store.trackID(media)
        return Button {
            select(id, media)
        } label: {
            HStack {
                Text(label).foregroundStyle(.primary)
                Spacer()
                if selected == id { Image(systemName: "checkmark") }
            }
        }
    }

    private func select(_ id: String, _ item: Media) {
        UserDefaults.standard.set(id, forKey: store.trackKey(item))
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
                    ["ratingKey": media.id, "language": language, "fileId": fileID])
                var updated = media
                updated.subtitles = [result.subtitle] + media.tracks.filter { $0.id != result.subtitle.id }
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
        return item.defaultTrack?.id ?? "off"
    }
}
