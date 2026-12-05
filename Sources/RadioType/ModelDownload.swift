import Foundation

// The model download. This file and UpdateCheck.swift are the only ones allowed to use the network
// (SourcePolicyTests enforces it). This one downloads one of the two pinned model files (their addresses are in
// Settings.swift), only when the user clicks Download, and nothing else.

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

/// Why a download failed. The description holds codes only, never a path or text from the server, so it can
/// go to a development log or a test report.
enum DownloadFailure: Error, Equatable, CustomStringConvertible {
    case httpStatus(Int)                      // the last answer was not 200 (a refused redirect ends here too)
    case tooLarge                             // more bytes than the pinned size: stopped while downloading
    case check(WhisperError)                  // the file failed its size or SHA-256 check
    case cancelled                            // cancelled while the file was being checked
    case file(domain: String, code: Int)      // the checked file could not be moved into place
    case network(domain: String, code: Int)   // the connection failed
    case noFile                               // the task ended without a file and without an error

    var description: String {
        switch self {
        case .httpStatus(let status): return "HTTP \(status)"
        case .tooLarge: return "more bytes than the pinned size"
        case .check(let error): return "check failed: \(error)"
        case .cancelled: return "cancelled"
        case .file(let domain, let code): return "file error \(domain) \(code)"
        case .network(let domain, let code): return "network error \(domain) \(code)"
        case .noFile: return "no file"
        }
    }
}

/// The last step of a download: checks the file at `location` (HTTP 200, exact size, SHA-256) and moves it
/// into `directory` only if it passes. `isRunning` is asked after the check, which takes a moment: a download
/// cancelled meanwhile installs nothing. Apart from the delegate below, so tests can run it on local files.
func installDownload(at location: URL, status: Int, model: Model, directory: URL,
                     isRunning: () -> Bool) -> Result<URL, DownloadFailure> {
    guard status == 200 else { return .failure(.httpStatus(status)) }

    do {
        _ = try readVerifiedModel(at: location, expected: model)
    } catch let error as WhisperError {
        return .failure(.check(error))
    } catch {
        return .failure(.file(domain: (error as NSError).domain, code: (error as NSError).code))
    }
    guard isRunning() else { return .failure(.cancelled) }

    let destination = directory.appendingPathComponent(model.file)
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)   // a file that failed verification
        }
        try FileManager.default.moveItem(at: location, to: destination)
    } catch {
        return .failure(.file(domain: (error as NSError).domain, code: (error as NSError).code))
    }
    return .success(destination)
}

/// Downloads `model` into `directory`. The file is checked (HTTP 200, exact size, SHA-256) while it is
/// still in a temporary location, and moved into place only if it passes.
final class ModelDownload: NSObject, URLSessionDownloadDelegate {
    var onProgress: ((Int64) -> Void)?   // main thread; bytes received so far
    /// Main thread, once: the installed file, or why nothing was installed.
    var onFinish: ((Result<URL, DownloadFailure>) -> Void)?

    private let model: Model
    private let directory: URL
    private var session: URLSession?
    private var outcome: Result<URL, DownloadFailure>?   // set on the session's queue, read there too
    private let lock = NSLock()      // guards `cancelled`: cancel() sets it, the session's queue reads it
    private var cancelled = false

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
        lock.withLock { cancelled = true }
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
        guard totalBytesWritten <= Int64(model.size) else {
            outcome = .failure(.tooLarge)
            return downloadTask.cancel()
        }

        DispatchQueue.main.async { self.onProgress?(totalBytesWritten) }
    }

    /// `location` is deleted when this returns, so the file is checked and moved here.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        outcome = install(at: location, status: (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Installs the file unless cancel() was called. The task's state does not tell: when this queue falls
    /// behind a fast network, the task is already .completed when its file arrives.
    func install(at location: URL, status: Int) -> Result<URL, DownloadFailure> {
        installDownload(at: location, status: status, model: model, directory: directory,
                        isRunning: { !lock.withLock { cancelled } })
    }

    /// The last call for the task. A reason found earlier wins over the error that it caused (a cancel).
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let result: Result<URL, DownloadFailure> = outcome ?? .failure(
            error.map { .network(domain: ($0 as NSError).domain, code: ($0 as NSError).code) } ?? .noFile)
        if case .failure(let failure) = result { devLog("download failed: \(failure)") }
        DispatchQueue.main.async { self.onFinish?(result) }
    }
}
