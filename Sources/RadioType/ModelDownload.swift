import Foundation

// The only file allowed to use the network (SourcePolicyTests enforces it). It downloads one pinned
// model file (its address is in Settings.swift), only when the user clicks Download, and nothing else.

/// Hugging Face answers with a redirect to its download servers (such as us.aws.cdn.hf.co). The download
/// follows only HTTPS addresses on huggingface.co, hf.co subdomains or huggingface.co subdomains,
/// with no port and no user name.
/// A refused redirect fails the download.
func allowsRedirect(to url: URL?) -> Bool {
    guard let url, url.scheme?.lowercased() == "https", url.port == nil, url.user == nil, url.password == nil,
          let host = url.host?.lowercased() else { return false }

    // The leading dot matters: "evilhf.co" and "evilhuggingface.co" do not match.
    return host == "huggingface.co" || host.hasSuffix(".huggingface.co") || host.hasSuffix(".hf.co")
}

/// The session of the download. It does not store cookies, a cache or credentials. It replaces two headers
/// that URLSession would fill in: User-Agent ("RadioType/<build> CFNetwork/<version> Darwin/<version>", which
/// names the app and the exact macOS version) and Accept-Language (a language from the user's settings).
/// The values are the most common ones, not made-up ones: a string that only this app sends would name the
/// app. Nearly every browser's User-Agent starts with "Mozilla/5.0", and "en" is the same for every user.
/// An empty value would also work, but a firewall can refuse a request without a User-Agent.
/// The headers also go with each redirect, because they belong to the session. Hugging Face and its CDN
/// accept these headers (checked on 2026-12-01).
func downloadConfiguration() -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 60
    config.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0", "Accept-Language": "en"]
    return config
}

/// Downloads `model` into `directory`. The file is checked (HTTP 200, exact size, SHA-256) while it is
/// still in a temporary location, and moved into place only if it passes.
final class ModelDownload: NSObject, URLSessionDownloadDelegate {
    var onProgress: ((Int64) -> Void)?   // main thread; bytes received so far
    var onFinish: ((Bool) -> Void)?      // main thread; true once the verified file is in place

    private let model: Model
    private let directory: URL
    private var session: URLSession?
    private var succeeded = false

    init(model: Model, directory: URL) {
        self.model = model
        self.directory = directory
    }

    func start() {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: downloadConfiguration(), delegate: self, delegateQueue: queue)
        self.session = session

        session.downloadTask(with: model.download).resume()
        session.finishTasksAndInvalidate()   // the session releases this delegate once the task ends
    }

    /// Stops the download. Neither callback runs afterwards; the temporary file is discarded.
    func cancel() {
        onProgress = nil
        onFinish = nil
        session?.invalidateAndCancel()
    }

    // MARK: - URLSessionDownloadDelegate (on the session's serial queue)

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(allowsRedirect(to: request.url) ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten <= Int64(model.size) else { return downloadTask.cancel() }

        DispatchQueue.main.async { self.onProgress?(totalBytesWritten) }
    }

    /// `location` is deleted when this returns, so the file is checked and moved here.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }

        do {
            _ = try readVerifiedModel(at: location, expected: model)
            guard downloadTask.state == .running else { return }   // cancelled while it was being checked

            let destination = directory.appendingPathComponent(model.file)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)   // a file that failed verification
            }
            try FileManager.default.moveItem(at: location, to: destination)
            succeeded = true
        } catch {
            devLog("download check failed \((error as NSError).domain) \((error as NSError).code)")
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            devLog("download error \((error as NSError).domain) \((error as NSError).code)")
        }
        let succeeded = self.succeeded
        DispatchQueue.main.async { self.onFinish?(succeeded) }
    }
}
