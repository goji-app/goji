import BackgroundTasks
import Photos
import SwiftUI
import OSLog

@MainActor
final class BackgroundSync: NSObject, PHPhotoLibraryChangeObserver {
    let backup = AlbumBackup()
    private let client: TDClient
    private let identifier = "app.goji.gramdrive.album-sync"
    private let log = Logger(subsystem: "app.goji.gramdrive", category: "AlbumSync")
    private var registered = false
    private var observing = false
    private var foreground = false
    private var resumeAfterStop = false
    private var pendingScan: Task<Void, Never>?
    private var processing: BGProcessingTask?
    private var worker: Task<Void, Never>?
    private var enabled: Bool {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: "backup.auto") && defaults.bool(forKey: "backup.backgroundConsent")
    }

    init(client: TDClient) {
        self.client = client
        super.init()
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let job = task as? BGProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.start(job)
            }
        }
        if !registered { log.error("Background album task registration failed") }
    }

    func sceneChanged(_ phase: ScenePhase, accessible: Bool) {
        foreground = phase == .active && accessible
        if !foreground {
            pendingScan?.cancel()
            pendingScan = nil
        }
        if phase == .background {
            if processing == nil && backup.running {
                resumeAfterStop = enabled
                backup.stop()
            }
            preferencesChanged()
        } else if foreground {
            preferencesChanged()
            if (!backup.running || resumeAfterStop) && processing == nil { requestScan() }
            resumeAfterStop = false
        }
    }

    func telegramReady() {
        if !backup.server && !backup.running && processing == nil { requestScan() }
    }

    func preferencesChanged() {
        let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let observe = enabled && (access == .limited || access == .authorized)
        if observe != observing {
            observing = observe
            if observe { PHPhotoLibrary.shared().register(self) }
            else { PHPhotoLibrary.shared().unregisterChangeObserver(self) }
        }
        if observe {
            schedule()
        } else {
            pendingScan?.cancel()
            pendingScan = nil
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            if let processing { finish(processing, success: false, cancel: true) }
        }
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in self?.requestScan() }
    }

    private func requestScan() {
        guard foreground, enabled, observing else { return }
        pendingScan?.cancel()
        pendingScan = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(2))
                guard let self else { return }
                // Coalesce changes received during an upload into one subsequent scan.
                while self.backup.running || self.processing != nil {
                    try await Task.sleep(for: .seconds(2))
                }
                if self.foreground && self.enabled && !Task.isCancelled {
                    self.backup.resume(self.client)
                }
            } catch { return }
        }
    }

    private func schedule() {
        guard enabled, registered else { return }
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = UserDefaults.standard.bool(forKey:"sync.power")
        // The system chooses the actual start time.
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        do { try BGTaskScheduler.shared.submit(request) }
        catch { log.error("Background album task scheduling failed: \(error.localizedDescription)") }
    }

    private func start(_ job: BGProcessingTask) {
        guard enabled else { job.setTaskCompleted(success: true); return }
        schedule()
        guard processing == nil else { job.setTaskCompleted(success: false); return }
        processing = job
        job.expirationHandler = { [weak self, weak job] in
            Task { @MainActor in
                guard let self, let job else { return }
                self.finish(job, success: false, cancel: true)
            }
        }
        worker = Task {
            // TDLib restores the session asynchronously on a cold launch.
            for _ in 0..<60 {
                if !backup.running && (backup.server || client.state == "authorizationStateReady") { break }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
            guard !Task.isCancelled, processing === job else { return }
            guard enabled, !backup.running, backup.server || client.state == "authorizationStateReady" else {
                finish(job, success: false)
                return
            }
            let success = await backup.backgroundSync(client)
            finish(job, success: success)
        }
    }

    private func finish(_ job: BGProcessingTask, success: Bool, cancel: Bool = false) {
        guard processing === job else { return }
        job.expirationHandler = nil
        processing = nil
        if cancel { worker?.cancel() }
        worker = nil
        job.setTaskCompleted(success: success)
    }
}
