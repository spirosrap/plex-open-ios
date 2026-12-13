import SwiftUI

struct LibraryManagement: View {
    @Environment(Store.self) private var store
    let item: Media
    let updated: (Media) -> Void
    @State private var collections = false
    @State private var matching = false
    @State private var deleting = false
    @State private var refreshing = false
    @State private var status: String?

    var body: some View {
        VStack(spacing: 0) {
            if item.type == "movie" {
                row("Collections", "rectangle.stack") { collections = true }
            }
            if item.matchable {
                row("Fix Match", "text.magnifyingglass") { matching = true }
                row(refreshing ? "Refreshing metadata" : "Refresh metadata", "arrow.clockwise") {
                    refreshing = true
                    Task {
                        defer { refreshing = false }
                        do { try await apply(.refresh) } catch { store.report(error) }
                    }
                }
            }
            if item.playable && store.mayDelete {
                row("Delete from server", "trash", destructive: true) { deleting = true }
                    .disabled(store.downloads.jobs[item.id] != nil)
            }
            if let status {
                Text(status).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8)
            }
        }
        .disabled(refreshing)
        .sheet(isPresented: $collections) { CollectionsEditor(movie: item) }
        .sheet(isPresented: $matching) { MatchEditor(item: item, apply: apply) }
        .sheet(isPresented: $deleting) { DeleteReview(item: item) }
    }

    private func row(_ label: String, _ symbol: String, destructive: Bool = false,
                     perform: @escaping () -> Void) -> some View {
        Group {
            Divider()
            Button(action: perform) {
                HStack {
                    Label(label, systemImage: symbol)
                    Spacer()
                    if refreshing && symbol == "arrow.clockwise" { ProgressView() }
                    else { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                }
                .foregroundStyle(destructive ? Color.red : Color.primary)
                .frame(minHeight: 52).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    private func apply(_ action: MetadataAction) async throws {
        guard let api = store.client else { throw ServerError.session }
        let (path, fields) = try action.request(for: item)
        let result: MetadataUpdate = try await api.post(path, fields)
        guard result.ok, result.item.id == item.id, store.client === api else { throw ServerError.media }
        status = result.pending == true ? "Plex is updating this title." : "Updated in Plex."
        var fresh = result.item
        if result.pending == true {
            for _ in 0..<4 {
                try await Task.sleep(for: .seconds(2))
                guard store.client === api else { return }
                guard let next = try? await api.metadata(item.id, refresh: true) else { continue }
                fresh = next
                if next.updatedAt != item.updatedAt || next.posterUrl != item.posterUrl || next.title != item.title {
                    status = "Updated in Plex."
                    break
                }
            }
        } else {
            fresh = (try? await api.metadata(item.id, refresh: true)) ?? result.item
        }
        guard store.client === api else { return }
        store.metadataChanged(fresh)
        updated(fresh)
    }
}

private struct CollectionsEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let movie: Media
    @State private var rows: [MovieCollection] = []
    @State private var filter = ""
    @State private var name = ""
    @State private var naming = false
    @State private var editing: MovieCollection?
    @State private var removal: MovieCollection?
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                if let message { Text(message).foregroundStyle(.red) }
                Button("New collection", systemImage: "plus") {
                    editing = nil
                    name = ""
                    naming = true
                }
                Section(movie.title) {
                    ForEach(rows.filter { filter.isEmpty || $0.title.localizedStandardContains(filter) }) { row in
                        HStack {
                            Button { load(.membership(row)) } label: {
                                HStack {
                                    Image(systemName: row.member ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(row.member ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                    VStack(alignment: .leading) {
                                        Text(row.title)
                                        Text("\(row.childCount) titles" + (row.writable ? "" : " / Smart collection"))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(!row.writable)
                                .accessibilityValue(row.member ? "Member" : "Not a member")
                            if row.writable {
                                Menu {
                                    Button("Rename", systemImage: "pencil") {
                                        editing = row
                                        name = row.title
                                        naming = true
                                    }
                                    Button("Delete collection", systemImage: "trash", role: .destructive) { removal = row }
                                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                                    .accessibilityLabel("Manage \(row.title)")
                            }
                        }
                    }
                }
            }
            .searchable(text: $filter, prompt: "Filter collections")
            .navigationTitle("Collections").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .disabled(busy).overlay { if busy { ProgressView() } }
            .alert(editing == nil ? "New collection" : "Rename collection", isPresented: $naming) {
                TextField("Collection name", text: $name)
                Button(editing == nil ? "Create and add" : "Rename") {
                    load(editing.map { .rename($0, name) } ?? .create(name))
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete collection?", isPresented: Binding(get: { removal != nil },
                set: { if !$0 { removal = nil } }), titleVisibility: .visible, presenting: removal) { row in
                Button("Delete collection", role: .destructive) { load(.delete(row)) }
            } message: { row in Text("Remove \(row.title) from Plex? The movies will stay in your library.") }
            .onAppear { load(nil) }
        }.interactiveDismissDisabled(busy)
    }

    private func load(_ change: CollectionChange?) {
        guard let api = store.client, !busy else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                let response: CollectionMembership
                if let change {
                    response = try await api.changeCollections(change, movie: movie)
                    guard store.client === api else { return }
                    store.libraryChanged()
                    filter = ""
                } else {
                    response = try await api.get("/api/collection-membership", ["ratingKey": movie.id])
                }
                guard response.ratingKey == movie.id else { throw ServerError.media }
                rows = response.collections
            } catch { message = error.localizedDescription }
        }
    }
}

private struct MatchEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let item: Media
    let apply: (MetadataAction) async throws -> Void
    @State private var query = ""
    @State private var year = ""
    @State private var language = ""
    @State private var busy = false
    @State private var results: [Candidate] = []
    @State private var message: String?
    @State private var pending: Candidate?
    @State private var posterOnly = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section(item.title) {
                    TextField("Title or external ID", text: $query).focused($focused)
                        .autocorrectionDisabled().onSubmit(search)
                    TextField("Year", text: $year).keyboardType(.numberPad).focused($focused)
                    Picker("Language", selection: $language) {
                        Text("Library default").tag("")
                        ForEach(["el-GR", "en-US", "de-DE", "fr-FR", "es-ES", "it-IT"], id: \.self) { code in
                            Text(Locale.current.localizedString(forIdentifier: code) ?? code).tag(code)
                        }
                    }
                    Button("Search Plex", systemImage: "magnifyingglass", action: search)
                        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let message { Text(message).foregroundStyle(.secondary) }
                ForEach(results) { match in
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top, spacing: 12) {
                            MatchPoster(candidate: match)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(match.label).font(.headline)
                                if match.current || match.best {
                                    Text(match.current ? "Current match" : "Best match").font(.caption).foregroundStyle(.secondary)
                                }
                                if let summary = match.summary { Text(summary).font(.footnote).lineLimit(5) }
                            }
                        }
                        HStack {
                            Button("Full match") { posterOnly = false; pending = match }
                            if match.posterCanApply && match.externalPoster != nil {
                                Button("Poster only") { posterOnly = true; pending = match }
                            }
                        }.buttonStyle(.bordered)
                    }.padding(.vertical, 6)
                }
            }
            .navigationTitle("Fix Match").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { dismiss() } }
            .disabled(busy).overlay { if busy { ProgressView() } }
            .onAppear { query = item.title; year = item.year.map(String.init) ?? "" }
            .confirmationDialog(posterOnly ? "Replace poster?" : "Replace the full Plex match?",
                isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                titleVisibility: .visible, presenting: pending) { match in
                Button(posterOnly ? "Use poster" : "Replace match") {
                    let action: MetadataAction = posterOnly ? .poster(match) : .match(match)
                    busy = true
                    Task {
                        defer { busy = false }
                        do { try await apply(action); dismiss() }
                        catch { message = error.localizedDescription }
                    }
                }
            } message: { match in Text("\(item.title) to \(match.label)") }
        }.interactiveDismissDisabled(busy)
    }

    private func search() {
        guard let api = store.client, !busy else { return }
        focused = false
        busy = true
        results = []
        message = nil
        Task {
            defer { busy = false }
            do {
                let response: MatchResults = try await api.get("/api/media-match",
                    ["ratingKey": item.id, "title": query, "year": year, "language": language])
                guard response.ratingKey == item.id else { throw ServerError.media }
                results = response.results.filter { $0.type == item.type }
                if results.isEmpty { message = "No matches found." }
            } catch { message = error.localizedDescription }
        }
    }
}

private struct MatchPoster: View {
    @Environment(Store.self) private var store
    let candidate: Candidate
    @State private var image: UIImage?
    var body: some View {
        Rectangle().fill(.quaternary).frame(width: 80, height: 120)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
                else { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: candidate.posterUrl) {
                image = nil
                guard let path = candidate.posterUrl else { return }
                let data: Data?
                if let url = candidate.externalPoster {
                    let config = URLSessionConfiguration.ephemeral
                    config.httpShouldSetCookies = false
                    let session = URLSession(configuration: config)
                    defer { session.finishTasksAndInvalidate() }
                    data = try? await session.data(from: url).0
                } else { data = try? await store.client?.data(path) }
                if let data, !Task.isCancelled { image = UIImage(data: data) }
            }
    }
}
