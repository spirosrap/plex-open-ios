import SwiftUI

struct DownloadsView: View {
    @Environment(Store.self) private var store
    @State private var removing: [Media] = []
    @State private var deletingZip: URL?
    @State private var selected = Set<String>()
    @State private var selecting = false
    @State private var search = ""
    @State private var sortBySize = false
    @State private var offlineConfirm = false
    private var downloads: Downloads { store.downloads }
    private var visible: [Media] {
        downloads.items.filter { $0.matches(search) }.sorted {
            if sortBySize { return (downloads.sizes[$0.id] ?? 0) > (downloads.sizes[$1.id] ?? 0) }
            return $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
        }
    }

    var body: some View {
        List {
            if !store.online { connection }
            Section {
                HStack {
                    Label(downloads.used, systemImage: "internaldrive")
                    Spacer()
                    Text("\(downloads.free) free").foregroundStyle(.secondary)
                }.font(.subheadline)
                if store.online && !downloads.items.isEmpty {
                    Button("Use offline library", systemImage: "wifi.slash") { offlineConfirm = true }
                        .disabled(!downloads.jobs.isEmpty || !downloads.preparing.isEmpty)
                }
            }
            if !downloads.jobs.isEmpty {
                Section("In progress") {
                    ForEach(downloads.jobs.keys.sorted(), id: \.self) { key in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(downloads.jobs[key] ?? "Preparing").font(.subheadline)
                                ProgressView(value: downloads.progressByID[key])
                            }
                            Button("Cancel") { downloads.cancel(id: key) }.buttonStyle(.borderless)
                        }
                    }
                }
            }
            if !downloads.archives.isEmpty { archives }
            Section {
                if visible.isEmpty {
                    Text(downloads.items.isEmpty ? "No downloads on this device." : "No matching titles.")
                        .foregroundStyle(.secondary)
                }
                ForEach(visible) { item in
                    if selecting {
                        Button {
                            if !selected.insert(item.id).inserted { selected.remove(item.id) }
                        } label: {
                            HStack {
                                Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                description(item)
                            }
                        }.accessibilityValue(selected.contains(item.id) ? "Selected" : "Not selected")
                    } else {
                        NavigationLink(value: Route.title(item)) { description(item) }
                            .swipeActions {
                                Button("Remove", role: .destructive) { removing = [item] }
                            }
                    }
                }
            } header: {
                HStack {
                    Text(visible.count == 1 ? "1 title" : "\(visible.count) titles")
                    Spacer()
                    if selecting {
                        Button("Select all") { selected.formUnion(visible.map(\.id)) }
                    } else {
                        Button(sortBySize ? "Largest first" : "Title", systemImage: "arrow.up.arrow.down") {
                            sortBySize.toggle()
                        }
                    }
                }
            }
        }
        .navigationTitle(store.online ? "Downloads" : "Offline library")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Search downloads")
        .toolbar {
            if !selecting {
                Button("Surprise me", systemImage: "shuffle") {
                    if let item = visible.randomElement() { store.path.append(.title(item)) }
                }.disabled(visible.isEmpty)
            }
            Button(selecting ? "Done" : "Select") {
                selected.removeAll()
                selecting.toggle()
            }.disabled(downloads.items.isEmpty)
        }
        .safeAreaInset(edge: .bottom) {
            if selecting {
                HStack {
                    Button("Clear") { selected.removeAll() }
                    Spacer()
                    VStack {
                        Text("\(selected.count) selected").font(.subheadline)
                        let bytes = selected.reduce(Int64(0)) { $0 + (downloads.sizes[$1] ?? 0) }
                        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).font(.caption)
                    }
                    Spacer()
                    Button("Remove", systemImage: "trash", role: .destructive) {
                        removing = downloads.items.filter { selected.contains($0.id) }
                    }.disabled(selected.isEmpty)
                }.padding().background(.bar)
            }
        }
        .confirmationDialog("Remove \(removing.count) from this device?",
            isPresented: Binding(get: { !removing.isEmpty }, set: { if !$0 { removing = [] } }),
            titleVisibility: .visible, presenting: removing) { items in
            Button("Remove downloads", role: .destructive) {
                do { for item in items { try downloads.remove(item) } }
                catch { store.report(error) }
                selected.removeAll()
                selecting = false
            }
        } message: { items in
            let bytes = items.reduce(Int64(0)) { $0 + (downloads.sizes[$1.id] ?? 0) }
            Text(items.prefix(4).map(\.displayTitle).joined(separator: ", ") + (items.count > 4 ? "..." : "") +
                "\n\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)). Server copies stay in Plex.")
        }
        .confirmationDialog("Use offline library?", isPresented: $offlineConfirm, titleVisibility: .visible) {
            Button("Go offline") { store.useOffline() }
        } message: { Text("Only saved titles will be shown until you reconnect.") }
    }

    private func description(_ item: Media) -> some View {
        HStack(spacing: 14) {
            Art(item: item).frame(width: 72)
                .overlay(alignment: .bottom) { ProgressStrip(fraction: store.adjusted(item).fraction) }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                if let show = item.grandparentTitle { Text(show).font(.caption).foregroundStyle(.secondary) }
                Text(item.displayTitle).font(.headline).foregroundStyle(.primary).lineLimit(3)
                Text(item.posterCaption).font(.subheadline)
                if downloads.incomplete(item) {
                    Label("Incomplete download", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text(ByteCountFormatter.string(fromByteCount: downloads.sizes[item.id] ?? 0, countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var connection: some View {
        Section {
            Label(store.offlineMessage, systemImage: "wifi.slash").font(.subheadline)
            if store.tailnet { TailscaleButton() }
            Button("Reconnect now", systemImage: "arrow.clockwise") {
                Task { await store.connect(address: store.serverURL, password: nil) }
            }.disabled(store.loginBusy)
            Button("Sign in") { store.signOut() }.disabled(store.loginBusy)
        }
    }

    private var archives: some View {
        Section("Originals and subtitles") {
            ForEach(downloads.archives.values.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }), id: \.self) { url in
                ShareLink(item: url) { Label(url.lastPathComponent, systemImage: "square.and.arrow.up") }
                    .swipeActions { Button("Remove", role: .destructive) { deletingZip = url } }
            }
        }.confirmationDialog("Remove ZIP from this device?", isPresented: Binding(get: { deletingZip != nil },
            set: { if !$0 { deletingZip = nil } }), titleVisibility: .visible, presenting: deletingZip) { url in
            Button("Remove ZIP", role: .destructive) {
                do { try downloads.removeArchive(url) } catch { store.report(error) }
            }
        } message: { url in Text(url.lastPathComponent) }
    }
}

struct RemoteCopies: View {
    @Environment(Store.self) private var store
    let item: Media
    @State private var deleting = false
    @State private var prepare = false
    var body: some View {
        let downloads = store.downloads
        let status = downloads.serverCopies[item.id] ?? item.savedPlayback
        let ready = status?.ready == true
        let busy = downloads.jobs[item.id] != nil || downloads.preparing.contains(item.id)
        Group {
            Divider()
            if let archive = downloads.archive(item) {
                ShareLink(item: archive) {
                    Label("Share original ZIP", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                }
            } else {
                Button {
                    if let api = store.client { downloads.save(item, using: api, kind: .original) }
                } label: {
                    Label("Download original + subtitles (ZIP)", systemImage: "doc.zipper")
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).contentShape(Rectangle())
                }.disabled(busy || item.downloadOriginalUrl == nil)
            }
            Divider()
            Button {
                if ready { deleting = true } else { prepare = true }
            } label: {
                HStack {
                    if downloads.preparing.contains(item.id) { ProgressView() }
                    Label(ready ? "Remove server copy" : (status?.state == "saving" ? "Check preparation" : "Prepare server copy"),
                          systemImage: ready ? "minus.circle" : "server.rack")
                    Spacer()
                    if let bytes = status?.bytes, ready {
                        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(minHeight: 52).contentShape(Rectangle())
            }.disabled(busy)
            .confirmationDialog("Remove the prepared server copy?", isPresented: $deleting, titleVisibility: .visible) {
                Button("Remove server copy", role: .destructive) {
                    if let api = store.client { downloads.serverCopy(item, using: api, delete: true) }
                }
            } message: { Text("The original and your device download will not be deleted.") }
            .confirmationDialog("Prepare an MP4 on the server?", isPresented: $prepare, titleVisibility: .visible) {
                Button("Prepare server copy") {
                    if let api = store.client { downloads.serverCopy(item, using: api, delete: false) }
                }
            } message: { Text("This uses server storage. It won't download a video to this device.") }
        }
    }
}
