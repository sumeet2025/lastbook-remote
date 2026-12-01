import Foundation
import LastbookRemoteKit
import UIKit

/// Background `URLSession` downloads for Save for offline, with a Range-chunk fallback
/// in `OfflineStore` when the session cannot finish the file.
final class BackgroundDownloads: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    static let sessionID = "org.lastbook.remote.offline"
    static let shared = BackgroundDownloads()

    private let lock = NSLock()
    private var session: URLSession!
    private var pending: [String: Work] = [:]
    var backgroundCompletionHandler: (() -> Void)?
    /// Called on the main actor after a download is adopted or abandoned, so the Downloaded list can refresh.
    var onStoreChanged: (@MainActor @Sendable () -> Void)?

    private struct Work {
        var id: String
        var item: LibraryItem
        var server: ServerProfile
        var client: LastbookClient
        var store: OfflineStore
        var head: FileHead?
        var progress: (@Sendable (Int64, Int64) -> Void)?
        var continuation: CheckedContinuation<SavedItem, Error>?
        var task: URLSessionDownloadTask?
        var parked: URL?
    }

    private override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 60 * 60
        config.waitsForConnectivity = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    /// Download with the background session; fall back to `OfflineStore.save` (Range) if that fails
    /// for a reason other than the person cancelling.
    func save(_ item: LibraryItem, server: ServerProfile, client: LastbookClient, store: OfflineStore,
              progress: (@Sendable (Int64, Int64) -> Void)? = nil) async throws -> SavedItem {
        if let existing = await store.saved(server: server.id, item: item.id) { return existing }
        do {
            return try await startBackground(item, server: server, client: client, store: store, progress: progress)
        } catch is CancellationError {
            throw LastbookError.cancelled
        } catch LastbookError.cancelled {
            throw LastbookError.cancelled
        } catch {
            return try await store.save(item, server: server, client: client, progress: progress)
        }
    }

    func cancel(id: String) {
        lock.lock()
        let work = pending[id]
        let task = work?.task
        pending[id]?.task = nil
        lock.unlock()
        task?.cancel()
    }

    private func startBackground(_ item: LibraryItem, server: ServerProfile, client: LastbookClient,
                                 store: OfflineStore,
                                 progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> SavedItem {
        guard let path = item.path, !path.isEmpty else {
            throw LastbookError.notFound("This item has no file to save.")
        }
        let id = SavedItem.makeID(server: server.id, item: item.id)
        let head = try? await client.head(path: path)
        if let bytes = head?.contentLength ?? item.bytes, bytes > 0 {
            try await store.checkRoom(for: bytes)
        }
        var request = client.authorizedRequest(client.fileURL(path: path))
        request.timeoutInterval = 6 * 60 * 60
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<SavedItem, Error>) in
                let task = session.downloadTask(with: request)
                task.taskDescription = id
                lock.lock()
                pending[id] = Work(id: id, item: item, server: server, client: client, store: store,
                                   head: head, progress: progress, continuation: cont, task: task, parked: nil)
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            cancel(id: id)
        }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskDescription
        lock.lock()
        let progress = id.flatMap { pending[$0]?.progress }
        lock.unlock()
        progress?(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskDescription
        let parked = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: parked)
        } catch {
            finish(id: id, result: .failure(error))
            return
        }
        lock.lock()
        if let id {
            pending[id]?.parked = parked
        }
        let work: Work?
        if let id { work = pending[id] } else { work = nil }
        lock.unlock()
        guard let work else {
            try? FileManager.default.removeItem(at: parked)
            return
        }
        Task {
            do {
                let saved = try await work.store.adoptDownloadedFile(parked, item: work.item, server: work.server, head: work.head)
                finish(id: work.id, result: .success(saved))
            } catch {
                finish(id: work.id, result: .failure(error))
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return } // success is handled in didFinishDownloadingTo
        let id = task.taskDescription
        if (error as? URLError)?.code == .cancelled {
            finish(id: id, result: .failure(LastbookError.cancelled))
        } else if let e = error as? URLError {
            finish(id: id, result: .failure(LastbookError.from(urlError: e)))
        } else {
            finish(id: id, result: .failure(error))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = backgroundCompletionHandler
        backgroundCompletionHandler = nil
        DispatchQueue.main.async { handler?() }
    }

    private func finish(id: String?, result: Result<SavedItem, Error>) {
        guard let id else { return }
        lock.lock()
        let work = pending.removeValue(forKey: id)
        lock.unlock()
        guard let work else { return }
        work.continuation?.resume(with: result)
        Task { @MainActor in
            onStoreChanged?()
        }
    }
}
