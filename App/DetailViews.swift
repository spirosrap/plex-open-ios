import SwiftUI

struct SearchView: View {
    @Environment(Store.self) private var store
    @State private var text = ""
    @State private var results: [Media] = []
    @State private var loading = false
    @State private var failure: String?
    @FocusState private var focused: Bool
    var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            if loading { ProgressView().padding(40) }
            else if let failure { Text(failure).foregroundStyle(.secondary).padding() }
            else if results.isEmpty && query.count >= 2 { ContentUnavailableView.search(text: query) }
            else { MediaGrid(items: results).padding() }
        }
        .navigationTitle("Search").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Movies and shows", text: $text)
                    .focused($focused).submitLabel(.search).autocorrectionDisabled()
                    .onSubmit { focused = false }
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("Clear search")
                }
            }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal).padding(.bottom, 6).background(.bar)
        }
        .scrollDismissesKeyboard(.immediately)
        .onAppear { if text.isEmpty { focused = true } }
        .task(id: query) {
            failure = nil
            results = []
            loading = false
            guard query.count >= 2, let api = store.client else { return }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                try await Task.sleep(for: .milliseconds(300))
                let page: Page = try await api.get("/api/search", ["query": query])
                try Task.checkCancellation()
                var seen = Set<String>()
                results = page.items.filter { seen.insert($0.id).inserted }
                store.warm(results)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

struct ChildrenView: View {
    @Environment(Store.self) private var store
    let parent: Media
    @State private var items: [Media]?
    @State private var failure: String?
    @State private var retry = 0
    @State private var updated: Media?
    @State private var confirmDeletion = false

    var body: some View {
        ScrollView {
            if let items {
                if parent.type == "show" {
                    HStack {
                        MembershipButton(item: parent, list: true)
                    }.padding(.horizontal)
                    LibraryManagement(item: updated ?? parent) { updated = $0 }.padding(.horizontal)
                }
                if items.isEmpty { ContentUnavailableView("No titles", systemImage: "film") }
                else { MediaGrid(items: items).padding() }
            } else if let failure { RetryView(message: failure) { retry += 1 } }
            else { ProgressView().padding(40) }
        }
        .navigationTitle(updated?.title ?? parent.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if parent.type == "collection", parent.smart == false {
                Button("Delete collection", systemImage: "trash", role: .destructive) { confirmDeletion = true }
            }
        }
        .confirmationDialog("Delete \(parent.title)?", isPresented: $confirmDeletion, titleVisibility: .visible) {
            Button("Delete collection", role: .destructive) { Task { await store.deleteCollection(parent) } }
        } message: { Text("The titles in this collection will stay in Plex.") }
        .onChange(of: store.libraryRevision) { _, _ in retry += 1 }
        .task(id: retry) {
            guard let api = store.client else { return }
            failure = nil
            do {
                let page: Page = try await api.get("/api/children/" + parent.id)
                items = page.items
                store.warm(page.items)
            } catch { failure = error.localizedDescription }
        }
    }
}


struct MembershipButton: View {
    @Environment(Store.self) private var store
    let item: Media
    let list: Bool
    @State private var busy = false
    var body: some View {
        let active = list ? store.saved.contains(item.id) : store.queue.contains(item.id)
        let symbol = list ? (active ? "bookmark.fill" : "bookmark") : (active ? "checkmark" : "text.badge.plus")
        Button {
            busy = true
            Task {
                defer { busy = false }
                do { try await store.toggle(item, list: list) }
                catch { store.report(error) }
            }
        } label: {
            Label(list ? "My List" : "Queue", systemImage: symbol)
                .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        }.disabled(busy)
            .accessibilityValue(active ? "Added" : "Not added")
    }
}

struct DetailView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let initial: Media
    @State private var detailed: Media?
    @State private var neighbors: Neighbors?
    @State private var remove = false
    @State private var showingTracks = false
    @State private var failure: String?
    @State private var updating = false
    @State private var refresh = 0

    private var item: Media { store.adjusted(detailed ?? initial) }

    var body: some View {
        let media = item
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Art(item: media, wide: true)
                    .overlay(alignment: .bottom) { ProgressStrip(fraction: media.fraction) }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 6) {
                    if let show = media.grandparentTitle {
                        Text(show).foregroundStyle(.secondary).font(.headline)
                    }
                    Text(media.displayTitle).font(.title.bold())
                    let info = [media.posterCaption, media.contentRating, media.media?.videoResolution?.uppercased(), media.watchedLabel]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  \u{00b7}  ")
                    Text(info).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack {
                    Button { store.play(media) } label: {
                        Label(media.playLabel, systemImage: "play.fill")
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }.buttonStyle(Primary())
                    if media.resume > 0 {
                        Button { store.play(media, restart: true) } label: {
                            Image(systemName: "arrow.counterclockwise").frame(width: 50, height: 50)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        }.accessibilityLabel("Start over")
                    }
                }
                .disabled(store.downloads.incomplete(media))
                .opacity(store.downloads.incomplete(media) ? 0.45 : 1)
                if store.downloads.incomplete(media) {
                    Label("Incomplete download. Remove this copy and save the title again.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
                if let failure {
                    Button { refresh += 1 } label: {
                        Label(failure + " Retry", systemImage: "arrow.clockwise")
                    }.font(.footnote)
                }
                if store.browsingServer {
                    HStack {
                        MembershipButton(item: media, list: true)
                        MembershipButton(item: media, list: false)
                    }.font(.subheadline.weight(.semibold))
                }
                if let summary = media.summary, !summary.isEmpty {
                    Text(summary).font(.body).lineSpacing(3).textSelection(.enabled)
                }
                if let previous = neighbors?.previous { adjacent("Previous", previous) }
                if let next = neighbors?.next { adjacent("Next", next) }
                VStack(spacing: 0) {
                    Divider()
                    Button { showingTracks = true } label: {
                        action("Subtitles", "captions.bubble", String(media.tracks.count))
                    }
                    Divider()
                    downloadAction(media)
                    if store.browsingServer {
                        RemoteCopies(item: media)
                        Divider()
                        Button { mark(media) } label: {
                            action(media.watched ? "Mark unwatched" : "Mark watched",
                                   media.watched ? "eye.slash" : "eye")
                        }.disabled(updating)
                        LibraryManagement(item: media) { detailed = $0 }
                    }
                }.buttonStyle(.plain)
            }.padding()
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingTracks) {
            CaptionPicker(media: media) { updated in detailed = updated }
        }
        .confirmationDialog("Remove the copy on this device?", isPresented: $remove, titleVisibility: .visible) {
            Button("Remove download", role: .destructive) {
                do {
                    try store.downloads.remove(media)
                    if !store.online || store.path.contains(.downloads) { dismiss() }
                } catch { store.report(error) }
            }
        }
        .task(id: refresh) {
            guard store.browsingServer, let api = store.client else {
                detailed = store.downloads.items.first { $0.id == initial.id } ?? initial
                return
            }
            failure = nil
            do {
                detailed = try await store.metadata(initial.id, refresh: refresh > 0)
                if initial.episode && !store.path.contains(.downloads) {
                    neighbors = try await api.get("/api/episode-neighbors", ["ratingKey": initial.id])
                }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
        .onChange(of: store.player?.id) { _, value in
            if value == nil { refresh += 1 }
        }
    }

    private func action(_ label: String, _ symbol: String, _ value: String = "") -> some View {
        HStack {
            Label(label, systemImage: symbol)
            Spacer()
            Text(value).foregroundStyle(.secondary).font(.subheadline)
        }.frame(minHeight: 52).contentShape(Rectangle())
    }

    @ViewBuilder private func downloadAction(_ media: Media) -> some View {
        if let progress = store.downloads.jobs[media.id] {
            Button { store.downloads.cancel(id: media.id) } label: { action("Cancel", "xmark.circle", progress) }
            ProgressView(value: store.downloads.progressByID[media.id])
        } else if let size = store.downloads.sizes[media.id] {
            Button { remove = true } label: {
                action("Remove download", "trash", ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .foregroundStyle(.red)
            }
        } else if let api = store.client, store.browsingServer {
            Button { store.downloads.save(media, using: api) } label: {
                action("Save offline", "arrow.down.circle")
            }.disabled(store.downloads.preparing.contains(media.id))
        }
    }

    private func adjacent(_ label: String, _ media: Media) -> some View {
        Button { store.play(media, adjacent: true) } label: {
            HStack {
                Text(label).foregroundStyle(.secondary)
                Text(media.displayTitle).lineLimit(2)
                Spacer()
                Image(systemName: "play.fill")
            }.font(.subheadline).frame(minHeight: 44)
        }.accessibilityLabel("Play \(label.lowercased()) episode: \(media.displayTitle)")
    }

    private func mark(_ media: Media) {
        guard let api = store.client else { return }
        updating = true
        Task {
            defer { updating = false }
            do {
                let result: ResultItem = try await api.post("/api/watch-state",
                    ["ratingKey": media.id, "watched": !media.watched])
                if var item = result.item {
                    item.viewOffset = 0
                    UserDefaults.standard.removeObject(forKey: store.progressKey(item))
                    detailed = item
                    store.update(item)
                }
            } catch { store.report(error) }
        }
    }
}
