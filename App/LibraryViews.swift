import SwiftUI

struct HomeView: View {
    @Environment(Store.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var choosing = false
    @State private var scanning = false
    @State private var scanResult: String?
    @State private var showFilters = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 1) {
                Brand()
                Spacer()
                icon("Search", "magnifyingglass", .search)
                icon("Downloads", "arrow.down.circle", .downloads)
                icon("Settings", "gearshape", .settings)
            }.padding(.leading, 17).padding(.trailing, 7).frame(minHeight: 52)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 24) {
                    ForEach(store.libraries) { library in
                        tab(library.label(in: store.libraries), symbol: library.symbol,
                            active: store.selection.library == library.key) {
                            var value = store.selection
                            if value.library != library.key {
                                value.genre = ""
                                value.library = library.key
                                store.select(value)
                            } else { store.reload() }
                            showFilters = false
                        }
                    }
                }.padding(.horizontal, 17)
            }.fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !store.onDeck.isEmpty {
                        Button { change(.resume) } label: {
                            HStack {
                                Text("Continue watching").font(.title3.bold())
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }.frame(minHeight: 44)
                        }.buttonStyle(.plain)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 12) {
                                ForEach(store.onDeck) { item in
                                    ResumeCard(item: store.adjusted(item))
                                }
                            }.scrollTargetLayout()
                        }.scrollTargetBehavior(.viewAligned)
                            .padding(.bottom, 20)
                    }
                    toolbar
                    if showFilters && store.selection.shelf.allowsGenre { filters }
                    shelfPicker
                    if let message = store.loadError {
                        RetryView(message: message) { store.reload() }
                    } else if store.loading {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 220)
                    } else if store.page.isEmpty {
                        ContentUnavailableView("No titles", systemImage: "film")
                            .padding(.top, 48)
                    } else {
                        MediaGrid(items: store.page).padding(.top, 16)
                        if store.page.count < store.total {
                            Button {
                                Task { await store.more() }
                            } label: {
                                if store.loadingMore { ProgressView() }
                                else { Text("Load more (\(store.total - store.page.count) left)") }
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .disabled(store.loadingMore)
                        }
                    }
                }.padding(.horizontal, 16).padding(.top, 9).padding(.bottom, 28)
            }
            .id(store.selection)
            .refreshable { store.reload() }
        }
        .background(Color.paper(scheme).ignoresSafeArea())
        .onChange(of: store.connection.available) { _, available in
            if available == false, store.online, store.player == nil, !store.downloads.items.isEmpty,
               store.downloads.jobs.isEmpty, store.path.isEmpty { store.useOffline() }
        }
        .toolbar(.hidden, for: .navigationBar)
        .alert("Library scan", isPresented: Binding(get: { scanResult != nil },
            set: { if !$0 { scanResult = nil } })) {
            Button("OK") {}
        } message: { Text(scanResult ?? "") }
    }

    private func icon(_ label: String, _ symbol: String, _ target: Route) -> some View {
        Button { store.path.append(target) } label: {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium))
                .frame(width: 44, height: 44)
        }.foregroundStyle(.secondary).accessibilityLabel(label)
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.library?.label(in: store.libraries) ?? "Library")
                    .font(.title3.bold()).lineLimit(2)
                if !store.loading { Text("\(store.total) titles").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            if store.selection.shelf.allowsGenre {
                Button { showFilters.toggle() } label: {
                    Image(systemName: "slider.horizontal.3")
                        .foregroundStyle(showFilters || !store.selection.genre.isEmpty || store.selection.sort != .added
                            ? Color.accentInk(scheme) : Color.secondary)
                        .frame(width: 44, height: 44)
                }.accessibilityLabel("Sort and filter")
            }
            if store.selection.shelf == .queue {
                Button {
                    if let item = store.page.first { store.play(item, upcoming: Array(store.page.dropFirst())) }
                } label: { Image(systemName: "play.fill").frame(width: 44, height: 44) }
                    .disabled(store.page.isEmpty).accessibilityLabel("Play queue")
            } else if store.selection.shelf.allowsGenre {
                Button {
                    choosing = true
                    Task { await store.surprise(); choosing = false }
                } label: {
                    Group {
                        if choosing { ProgressView() } else { Image(systemName: "shuffle") }
                    }.frame(width: 40, height: 36)
                        .background(.secondary.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                        .frame(width: 44, height: 44)
                }.disabled(choosing).accessibilityLabel("Surprise me")
            }
            Menu {
                Button("Refresh", systemImage: "arrow.clockwise") { store.reload() }
                Button("Scan library", systemImage: "arrow.triangle.2.circlepath") { scan() }
                    .disabled(scanning || store.library == nil)
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 44, height: 44)
            }.accessibilityLabel("Library options")
        }
    }

    private func scan() {
        guard let api = store.client, let key = store.library?.key else { return }
        scanning = true
        Task {
            defer { scanning = false }
            do {
                let _: Outcome = try await api.post("/api/library-scan", ["sectionKey": key])
                scanResult = "Plex started scanning the library."
                try await Task.sleep(for: .seconds(4))
                if key == store.library?.key { store.reload() }
            } catch { store.report(error) }
        }
    }

    private var filters: some View {
        HStack {
            Picker("Genre", selection: Binding(get: { store.selection.genre }, set: {
                var value = store.selection
                value.genre = $0
                store.select(value)
            })) {
                Text("All genres").tag("")
                ForEach(store.genres) { Text($0.title).tag($0.id) }
            }
            Spacer()
            if store.selection.shelf.allowsSort {
                Picker("Sort", selection: Binding(get: { store.selection.sort }, set: {
                    var value = store.selection
                    value.sort = $0
                    store.select(value)
                })) {
                    ForEach(Ordering.allCases) { Text($0.name).tag($0) }
                }
            }
        }.font(.subheadline)
    }

    private var shelfPicker: some View {
        let other = Array(Shelf.allCases.dropFirst(3))
        let extra = other.contains(store.selection.shelf)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                ForEach(Shelf.allCases.prefix(3)) { view in
                    tab(view.name, active: store.selection.shelf == view) { change(view) }
                }
                Spacer(minLength: 0)
                Menu {
                    ForEach(other) { view in
                        Button { change(view) } label: {
                            if store.selection.shelf == view { Label(view.name, systemImage: "checkmark") }
                            else { Text(view.name) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(extra ? store.selection.shelf.name : "More")
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(extra ? Color.accentInk(scheme) : Color.secondary)
                    .frame(minHeight: 44)
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
            .overlay(alignment: .bottom) { Divider() }
    }

    private func change(_ shelf: Shelf) {
        var next = store.selection
        next.shelf = shelf
        store.select(next)
    }

    private func tab(_ label: String, symbol: String? = nil, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let symbol { Image(systemName: symbol) }
                Text(label)
            }.font(.subheadline.weight(.semibold))
                .foregroundStyle(active ? (symbol == nil ? Color.primary : Color.accentInk(scheme)) : Color.secondary)
                .frame(minHeight: 44)
                .overlay(alignment: .bottom) {
                    if active { Capsule().fill(Color.gold).frame(height: 3) }
                }
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct RetryView: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        ContentUnavailableView {
            Label("Couldn't load titles", systemImage: "wifi.exclamationmark")
        } description: { Text(message) } actions: { Button("Try again", action: retry) }
            .padding(.top, 40)
    }
}

struct Art: View {
    @Environment(Store.self) private var store
    @State private var bitmap: UIImage?
    let item: Media
    var wide = false
    var ratio: CGFloat { wide ? 1.94 : item.episode ? 16.0 / 9 : 2.0 / 3 }
    private var source: String? { wide && !item.episode ? (item.artUrl ?? item.posterUrl) : item.posterUrl }

    var body: some View {
        Color.secondary.opacity(0.15)
            .aspectRatio(ratio, contentMode: .fit)
            .overlay {
                if let bitmap { Image(uiImage: bitmap).resizable().scaledToFill() }
                else { Text(item.title.prefix(1)).font(.largeTitle.bold()).foregroundStyle(.secondary) }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: "\(source ?? item.id)-\(store.libraryRevision)-\(store.online)") {
                bitmap = nil
                let local = !store.online || !wide ? store.downloads.poster(item) : nil
                let result = await store.cache.artwork(source: source, local: local, api: store.online ? store.client : nil)
                if !Task.isCancelled { bitmap = result }
            }
    }
}

struct ProgressStrip: View {
    let fraction: Double
    var body: some View {
        if fraction > 0 {
            GeometryReader { geo in
                Color.white.opacity(0.4)
                    .overlay(alignment: .leading) { Color.gold.frame(width: geo.size.width * fraction) }
            }.frame(height: 4)
        }
    }
}

struct PlayGlyph: View {
    var body: some View {
        Image(systemName: "play.fill").font(.system(size: 15))
            .foregroundStyle(.white).frame(width: 36, height: 36)
            .background(.black.opacity(0.58), in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.72), lineWidth: 0.8))
            .frame(width: 44, height: 44)
    }
}

struct ResumeCard: View {
    @Environment(Store.self) private var store
    let item: Media
    var body: some View {
        Button { store.play(item) } label: {
            Art(item: item, wide: true)
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.12), .black.opacity(0.92)],
                                        startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 7) {
                        PlayGlyph()
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.grandparentTitle ?? item.title).font(.subheadline.bold()).lineLimit(1)
                            Text(item.remaining).font(.caption).lineLimit(1)
                        }
                    }.foregroundStyle(.white).padding(10)
                }
                .overlay(alignment: .bottom) { ProgressStrip(fraction: item.fraction) }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .containerRelativeFrame(.horizontal) { width, _ in min(328, width * 0.83) }
        }.buttonStyle(.plain)
            .accessibilityLabel("Play \(item.displayTitle), \(item.remaining)")
            .contextMenu { Button("Details", systemImage: "info.circle") { store.path.append(.title(item)) } }
    }
}

struct MediaGrid: View {
    let items: [Media]
    private var columns: [GridItem] {
        let episodes = items.allSatisfy(\.episode)
        return [GridItem(.adaptive(minimum: episodes ? 275 : 138, maximum: episodes ? 450 : 235), spacing: 12, alignment: .top)]
    }
    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
            ForEach(items) { item in Poster(item: item) }
        }
    }
}

private struct Poster: View {
    @Environment(Store.self) private var store
    @State private var confirmDeletion = false
    let item: Media

    var body: some View {
        let media = store.adjusted(item)
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                Button { store.path.append(.title(media)) } label: {
                    Art(item: media)
                        .overlay(alignment: .topLeading) {
                            HStack(spacing: 4) {
                                if media.watched && media.resume == 0 { badge("checkmark", "Watched", true) }
                                if store.saved.contains(media.id) { badge("bookmark.fill", "My List") }
                                if store.queue.contains(media.id) { badge("text.badge.plus", "Queue") }
                            }.padding(7)
                        }
                        .overlay(alignment: .bottom) { ProgressStrip(fraction: media.fraction) }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).accessibilityLabel("Open \(media.displayTitle)")
                .contextMenu {
                    if media.type == "collection", media.smart == false {
                        Button("Delete collection", systemImage: "trash", role: .destructive) { confirmDeletion = true }
                    }
                }
                .confirmationDialog("Delete \(media.title)?", isPresented: $confirmDeletion, titleVisibility: .visible) {
                    Button("Delete collection", role: .destructive) { Task { await store.deleteCollection(media) } }
                } message: { Text("The titles in this collection will stay in Plex.") }
                if media.playable {
                    Button { store.play(media) } label: { PlayGlyph() }
                        .buttonStyle(.plain).padding(5)
                        .accessibilityLabel("Play \(media.displayTitle)")
                }
            }
            Button { store.path.append(.title(media)) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(media.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                    if !media.posterCaption.isEmpty {
                        Text(media.posterCaption).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain)
        }
    }

    private func badge(_ symbol: String, _ name: String, _ gold: Bool = false) -> some View {
        Image(systemName: symbol).font(.system(size: 11, weight: .bold))
            .foregroundStyle(gold ? Color.black : Color.white).frame(width: 23, height: 23)
            .background(gold ? Color.gold : Color.black.opacity(0.7), in: Circle())
            .accessibilityLabel(name)
    }
}
