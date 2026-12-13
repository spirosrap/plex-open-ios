import SwiftUI

struct DeleteReview: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let item: Media
    @State private var plan: DeletePlan?
    @State private var typed = ""
    @State private var busy = false
    @State private var failure: String?
    @State private var retry = 0

    var body: some View {
        NavigationStack {
            List {
                if let failure {
                    Text(failure).foregroundStyle(.red)
                    Button("Review again") { retry += 1 }
                } else if let plan {
                    Section {
                        Text(plan.title).font(.headline)
                        LabeledContent("Files", value: String(plan.fileCount))
                        LabeledContent("Folders", value: String(plan.folderCount))
                        LabeledContent("Linked copies", value: String(plan.hardLinkCopies))
                        LabeledContent("On disk", value: plan.totalSizeText)
                    }
                    paths("Entire folders", plan.folders)
                    paths("Individual files", plan.files)
                    if !plan.torrents.isEmpty {
                        Section("Tracked downloads") {
                            ForEach(plan.torrents.indices, id: \.self) { i in
                                let torrent = plan.torrents[i]
                                Text(torrent.name)
                                Text(torrent.complete ? "Complete" : "In progress").font(.caption)
                            }
                        }
                    }
                    if !plan.warnings.isEmpty {
                        Section("Warnings") {
                            ForEach(plan.warnings, id: \.self) { Text($0) }
                        }
                    }
                    if plan.confirmation(for: item, typed: "DELETE") != nil {
                        Section {
                            Text("The listed media, folders and server copy will be permanently deleted. This cannot be undone.")
                            TextField("Type DELETE", text: $typed)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button("Permanently delete", role: .destructive) { execute(plan) }
                                .disabled(plan.confirmation(for: item, typed: typed) == nil)
                        }
                    } else {
                        Text(plan.blockReason ?? "Deletion blocked. Review the server preview.").foregroundStyle(.red)
                    }
                } else { ProgressView("Checking files") }
            }
            .navigationTitle("Review deletion").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
            .disabled(busy).overlay { if busy { ProgressView() } }
            .task(id: retry) {
                guard store.mayDelete, let api = store.client else { return }
                failure = nil
                typed = ""
                do {
                    let result: DeletePlan = try await api.get("/api/media-delete", ["ratingKey": item.id])
                    guard item.id == result.ratingKey, item.type == result.type else { throw ServerError.media }
                    plan = result
                } catch { failure = error.localizedDescription }
            }
        }.interactiveDismissDisabled(busy)
    }

    @ViewBuilder private func paths(_ heading: String, _ paths: [String]) -> some View {
        if !paths.isEmpty {
            Section(heading) {
                ForEach(paths, id: \.self) { path in
                    Text(path).font(.footnote.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func execute(_ plan: DeletePlan) {
        guard !busy, store.mayDelete, let api = store.client else { return }
        busy = true
        let phrase = typed
        typed = ""
        Task {
            defer { busy = false }
            do {
                let result = try await api.deleteMedia(item, plan: plan, typed: phrase)
                guard api === store.client else { return }
                dismiss()
                store.path = []
                store.saved.remove(item.id)
                store.queue.removeAll { $0 == item.id }
                store.libraryChanged()
                let summary = "Removed \(result.deletedFileCount) files (\(result.deletedSizeText)) from the server."
                store.error = ([summary] + result.warnings).joined(separator: "\n")
            } catch {
                self.plan = nil
                failure = error.localizedDescription
            }
        }
    }
}
