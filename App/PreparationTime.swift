import BackgroundTasks
import UIKit

@MainActor
final class PreparationTime {
    private static let prefix = Bundle.main.bundleIdentifier! + "."
    private static let resumeID = prefix + "resumeDownloads"
    private let identifier = prefix + "prepare." + UUID().uuidString
    private var brief = UIBackgroundTaskIdentifier.invalid
    private var continued: BGTask?
    private var finished = false
    private var completed: Int64 = 0
    private var stage = "Checking server copy"

    init(cancel: @escaping @MainActor () -> Void) {
        brief = UIApplication.shared.beginBackgroundTask(withName: "Prepare offline media") { [weak self] in
            self?.endBrief()
        }
        guard #available(iOS 26, *), UIApplication.shared.applicationState == .active else { return }
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, !self.finished, let work = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.continued = work
                work.expirationHandler = { [weak self] in
                    Task { @MainActor in
                        guard let self, !self.finished else { return }
                        cancel()
                        self.finish(success: false)
                    }
                }
                work.progress.totalUnitCount = 100
                self.update(self.completed, self.stage)
                self.endBrief()
            }
        }
        guard registered else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: "Preparing download", subtitle: stage)
        request.strategy = .fail
        // If immediate processing isn't granted, use the short assertion and persisted retry.
        try? BGTaskScheduler.shared.submit(request)
    }

    func update(_ units: Int64, _ text: String) {
        completed = units
        stage = text
        if #available(iOS 26, *), let work = continued as? BGContinuedProcessingTask {
            work.progress.completedUnitCount = units
            work.updateTitle("Preparing download", subtitle: text)
        }
    }

    func finish(success: Bool) {
        guard !finished else { return }
        finished = true
        if success { update(100, "Transfer ready") }
        continued?.setTaskCompleted(success: success)
        continued = nil
        endBrief()
    }

    private func endBrief() {
        guard brief != .invalid else { return }
        UIApplication.shared.endBackgroundTask(brief)
        brief = .invalid
    }

    // A background launch can resume a persisted preparation without opening the library.
    static func registerRetry() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: resumeID, using: .main) { task in
            let operation = Task { @MainActor in
                let defaults = UserDefaults.standard
                guard !defaults.bool(forKey: "stayOffline"), !defaults.bool(forKey: "signedOut"),
                      let address = defaults.string(forKey: "server"), let endpoint = try? Endpoint(address) else {
                    task.setTaskCompleted(success: false)
                    return
                }
                let downloads = Downloads.shared
                downloads.select(endpoint)
                downloads.resumePreparations(using: Client(endpoint))
                while downloads.isPreparingDownload && !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                }
                task.setTaskCompleted(success: !Task.isCancelled)
            }
            task.expirationHandler = { operation.cancel() }
        }
    }

    static func scheduleRetry(_ needed: Bool) {
        if !needed {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: resumeID)
            return
        }
        let request = BGProcessingTaskRequest(identifier: resumeID)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
