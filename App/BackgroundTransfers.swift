import UIKit
import UserNotifications

struct Transfer: Codable {
    enum Kind: String, Codable { case video, original }
    let id: UUID
    let namespace: String
    let kind: Kind
    let item: Media
    let expectedBytes: Int64?
    var folder: URL {
        URL.applicationSupportDirectory.appending(path: "Downloads/\(namespace)/pending-\(id.uuidString)", directoryHint: .isDirectory)
    }
    var payload: URL { folder.appending(path: kind == .video ? "video.mp4" : "original.zip") }
    var key: String { namespace + "/" + id.uuidString }

    static func read(_ folder: URL) -> Transfer? {
        guard let data = try? Data(contentsOf: folder.appending(path: "transfer.json")),
              let job = try? JSONDecoder().decode(Self.self, from: data),
              job.folder.standardizedFileURL.path == folder.standardizedFileURL.path else { return nil }
        return job
    }

    static func lookup(_ key: String?) -> Transfer? {
        guard let parts = key?.split(separator: "/"), parts.count == 2,
              parts[0].count == 64, parts[0].allSatisfy(\.isHexDigit), UUID(uuidString: String(parts[1])) != nil
        else { return nil }
        let folder = URL.applicationSupportDirectory.appending(path: "Downloads/\(parts[0])/pending-\(parts[1])")
        return read(folder)
    }
}

final class TransferDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = TransferDelegate()
    static let identifier = "PlexOpen.media.v1"

    @MainActor lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.timeoutIntervalForResource = 86400
        config.httpMaximumConnectionsPerHost = 3
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    @MainActor var completion: (() -> Void)?

    @MainActor func enqueue(_ job: Transfer, url: URL) throws {
        try FileManager.default.createDirectory(at: job.folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(job).write(to: job.folder.appending(path: "transfer.json"), options: .atomic)
        var request = URLRequest(url: url)
        let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
        request.allHTTPHeaderFields = HTTPCookie.requestHeaderFields(with: cookies)
        let task = session.downloadTask(with: request)
        task.taskDescription = job.key
        task.resume()
        notify(job, text: "Download started", active: true)
    }

    @MainActor func cancel(_ job: Transfer) {
        session.getAllTasks { tasks in
            for task in tasks where task.taskDescription == job.key { task.cancel() }
        }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [job.key])
        try? FileManager.default.removeItem(at: job.folder)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let key = downloadTask.taskDescription else { return }
        Task { @MainActor in
            Downloads.shared.progress(key, written: totalBytesWritten, expected: totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let job = Transfer.lookup(downloadTask.taskDescription) else { return }
        do {
            guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200,
                  let original = downloadTask.originalRequest?.url, let final = http.url,
                  final.scheme == "https", final.host == original.host, final.port == original.port,
                  let count = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize, count > 0,
                  job.expectedBytes.map({ $0 == Int64(count) }) ?? true,
                  http.expectedContentLength < 0 || http.expectedContentLength == Int64(count)
            else { throw ServerError.reply("The transfer was incomplete. Check your connection and sign-in.") }
            if job.kind == .original {
                guard http.mimeType == "application/zip", try ArchiveCheck.complete(location) else {
                    throw ServerError.reply("The ZIP archive was incomplete.")
                }
            }
            // The temporary URL ceases to exist when this delegate method returns.
            try FileManager.default.moveItem(at: location, to: job.payload)
            Task { @MainActor in Downloads.shared.finish(job) }
        } catch { failed(job, message: error.localizedDescription) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let job = Transfer.lookup(task.taskDescription) else { return }
        failed(job, message: error.localizedDescription)
    }

    private func failed(_ job: Transfer, message: String) {
        try? FileManager.default.removeItem(at: job.folder)
        Task { @MainActor in Downloads.shared.failed(job, message: message) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            let handler = self.completion
            self.completion = nil
            handler?()
        }
    }

    func notify(_ job: Transfer, text: String, active: Bool) {
        let content = UNMutableNotificationContent()
        content.title = job.item.displayTitle
        content.body = text
        content.categoryIdentifier = active ? "PlexOpen.Transfer" : ""
        let request = UNNotificationRequest(identifier: job.key, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        PreparationTime.registerRetry()
        if !UserDefaults.standard.bool(forKey: "signedOut"),
           let server = UserDefaults.standard.string(forKey: "server"), let endpoint = try? Endpoint(server) {
            Downloads.shared.select(endpoint)
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let cancel = UNNotificationAction(identifier: "CancelTransfer", title: "Cancel download", options: [.destructive])
        center.setNotificationCategories([UNNotificationCategory(identifier: "PlexOpen.Transfer",
            actions: [cancel], intentIdentifiers: [])])
        _ = TransferDelegate.shared.session
        return true
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == TransferDelegate.identifier else { completionHandler(); return }
        TransferDelegate.shared.completion = completionHandler
        _ = TransferDelegate.shared.session
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                             withCompletionHandler completionHandler: @escaping () -> Void) {
        let key = response.notification.request.identifier
        let cancel = response.actionIdentifier == "CancelTransfer"
        Task { @MainActor in
            if cancel, let job = Transfer.lookup(key) {
                Downloads.shared.cancelTransfer(job)
            }
            completionHandler()
        }
    }
}
