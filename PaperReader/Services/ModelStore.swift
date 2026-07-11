import Foundation
import SwiftUI

/// Downloads and manages the on-device GGUF model files under
/// Application Support/Models. Ported from the Mac app's ModelStore, minus
/// the multi-model catalog/engine coupling — this app ships exactly one
/// model (Qwen3-VL-2B) with its vision projector, fetched from ModelScope
/// (mainland-hosted, fast in China) on first use.
@MainActor
final class ModelStore: NSObject, ObservableObject {
    static let shared = ModelStore()

    nonisolated static let modelFileName = "Qwen3VL-2B-Instruct-Q4_K_M.gguf"
    nonisolated static let mmprojFileName = "mmproj-Qwen3VL-2B-Instruct-Q8_0.gguf"
    nonisolated static let modelDownloadURL = URL(string: "https://modelscope.cn/models/Qwen/Qwen3-VL-2B-Instruct-GGUF/resolve/master/Qwen3VL-2B-Instruct-Q4_K_M.gguf")!
    nonisolated static let mmprojDownloadURL = URL(string: "https://modelscope.cn/models/Qwen/Qwen3-VL-2B-Instruct-GGUF/resolve/master/mmproj-Qwen3VL-2B-Instruct-Q8_0.gguf")!
    nonisolated static let modelScopePageURL = URL(string: "https://modelscope.cn/models/Qwen/Qwen3-VL-2B-Instruct-GGUF")!
    static var totalSizeDescription: String { String(localized: "约 1.6 GB（模型 1.1 GB + 视觉组件 0.45 GB）") }

    @Published private(set) var isDownloading = false
    @Published var downloadProgress: Double?
    /// Which of the two files is currently downloading (1-based), for UI copy.
    @Published private(set) var downloadStage = 0
    @Published var downloadError: String?

    private var downloadTask: URLSessionDownloadTask?
    private var pendingMmproj = false

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        // ModelScope is mainland-hosted; a system proxy (VPN) slows it down
        // by an order of magnitude, so bypass any configured proxy.
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    nonisolated static var modelsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Models", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // 1.6 GB of re-downloadable weights doesn't belong in iCloud backups.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDir = dir
            try? mutableDir.setResourceValues(values)
        }
        return dir
    }

    /// Model file if fully downloaded, else nil — LlamaRuntime's load gate.
    nonisolated static var installedModelURL: URL? {
        let url = modelsDirectory.appendingPathComponent(modelFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    nonisolated static var installedMmprojURL: URL? {
        let url = modelsDirectory.appendingPathComponent(mmprojFileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var isInstalled: Bool {
        Self.installedModelURL != nil && Self.installedMmprojURL != nil
    }

    func download() {
        guard downloadTask == nil else { return }
        downloadError = nil
        downloadProgress = 0
        isDownloading = true
        if Self.installedModelURL == nil {
            downloadStage = 1
            pendingMmproj = Self.installedMmprojURL == nil
            startDownload(Self.modelDownloadURL)
        } else if Self.installedMmprojURL == nil {
            downloadStage = 2
            pendingMmproj = false
            startDownload(Self.mmprojDownloadURL)
        } else {
            isDownloading = false
        }
    }

    private func startDownload(_ url: URL) {
        let task = session.downloadTask(with: url)
        downloadTask = task
        task.resume()
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadProgress = nil
        isDownloading = false
        pendingMmproj = false
    }

    func deleteModel() {
        Task { await LlamaRuntime.shared.unload() }
        try? FileManager.default.removeItem(at: Self.modelsDirectory.appendingPathComponent(Self.modelFileName))
        try? FileManager.default.removeItem(at: Self.modelsDirectory.appendingPathComponent(Self.mmprojFileName))
        objectWillChange.send()
    }
}

extension ModelStore: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in
            self.downloadProgress = progress
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // Move synchronously — `location` is deleted when this method returns.
        let fileName = downloadTask.originalRequest?.url?.lastPathComponent ?? "model.gguf"
        let dest = Self.modelsDirectory.appendingPathComponent(fileName)
        var moveError: String?
        do {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? -1
            guard status == 200 else {
                throw NSError(domain: "ModelStore", code: status,
                              userInfo: [NSLocalizedDescriptionKey: String(format: String(localized: "下载失败（HTTP %d）"), status)])
            }
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: location, to: dest)
        } catch {
            moveError = error.localizedDescription
        }
        Task { @MainActor in
            self.downloadTask = nil
            if let moveError {
                self.downloadProgress = nil
                self.isDownloading = false
                self.pendingMmproj = false
                self.downloadError = moveError
                return
            }
            if self.pendingMmproj {
                self.pendingMmproj = false
                self.downloadStage = 2
                self.downloadProgress = 0
                self.startDownload(Self.mmprojDownloadURL)
            } else {
                self.downloadProgress = nil
                self.isDownloading = false
                self.objectWillChange.send()
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                didCompleteWithError error: Error?) {
        guard let error, (error as NSError).code != NSURLErrorCancelled else { return }
        Task { @MainActor in
            self.downloadTask = nil
            self.downloadProgress = nil
            self.isDownloading = false
            self.pendingMmproj = false
            self.downloadError = error.localizedDescription
        }
    }
}
