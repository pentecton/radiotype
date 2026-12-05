import XCTest
@testable import RadioType

final class ModelDownloadTests: XCTestCase {
    func testURLIsThePinnedFile() {
        XCTAssertEqual(
            Settings.whisper.download.absoluteString,
            "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/"
                + "ggml-large-v3-turbo-q5_0.bin"
        )
        XCTAssertEqual(
            Settings.parakeet.download.absoluteString,
            "https://huggingface.co/ggml-org/parakeet-GGUF/resolve/35156454d1a39de06863303dd209fd2bed6ee079/"
                + "ggml-parakeet-tdt-0.6b-v3-q8_0.bin"
        )
    }

    /// The links in Settings.swift are written out in full, so check that they agree: both name the model's
    /// file at the same commit, and differ only in /resolve/ (the file) and /blob/ (its page, linked from About).
    func testModelLinksAgree() {
        for model in Settings.models + [testModel] {
            XCTAssertEqual(model.download.lastPathComponent, model.file)
            XCTAssertEqual(model.page.absoluteString,
                           model.download.absoluteString.replacingOccurrences(of: "/resolve/", with: "/blob/"))
            XCTAssertNotEqual(model.page, model.download)
        }
        XCTAssertEqual(testModel.download.deletingLastPathComponent(), Settings.whisper.download.deletingLastPathComponent())
    }

    /// The request does not name the app, the macOS version or the user's language, and the session does
    /// not keep anything that a server could store and send back.
    func testDownloadSendsFixedHeaders() {
        let config = downloadConfiguration()
        XCTAssertEqual(config.httpAdditionalHeaders as? [String: String],
                       ["User-Agent": "Mozilla/5.0", "Accept-Language": "en"])
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.urlCredentialStorage)
    }

    func testRedirectRule() {
        for allowed in ["https://huggingface.co/x", "https://us.aws.cdn.hf.co/x", "https://cdn-lfs.hf.co/x",
                        "https://cdn-lfs-us-1.huggingface.co/x", "HTTPS://HuggingFace.co/x"] {
            XCTAssertTrue(allowsRedirect(to: URL(string: allowed)), allowed)
        }
        for refused in ["http://us.aws.cdn.hf.co/x", "https://evil.com/x", "https://evilhf.co/x",
                        "https://evilhuggingface.co/x", "https://hf.co/x",
                        "https://hf.co.evil.com/x", "https://huggingface.co.evil.com/x", "ftp://huggingface.co/x",
                        "https://huggingface.co:8443/x", "https://user@us.aws.cdn.hf.co/x",
                        "https://evil.com\\@huggingface.co/x"] {
            XCTAssertFalse(allowsRedirect(to: URL(string: refused)), refused)
        }
        XCTAssertFalse(allowsRedirect(to: nil))
    }

    /// Opt-in, needs the network: `RT_DOWNLOAD=1 swift test --filter testDownloadsAndVerifies`.
    /// Downloads the tests' model (148 MB) with the app's own downloader, into a temporary folder.
    /// With `RT_DOWNLOAD=install` the file stays in the models folder, where WhisperTests looks for it. CI does this.
    func testDownloadsAndVerifies() throws {
        let mode = ProcessInfo.processInfo.environment["RT_DOWNLOAD"]
        try XCTSkipUnless(mode == "1" || mode == "install", "set RT_DOWNLOAD=1 or RT_DOWNLOAD=install")

        let model = testModel
        var directory = Settings.modelsDirectory
        if mode != "install" {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            addTeardownBlock { [directory] in try? FileManager.default.removeItem(at: directory) }
        }

        let finished = expectation(description: "download finished")
        var result: Result<URL, DownloadFailure>?
        var lastProgress: Int64 = 0
        let download = ModelDownload(model: model, directory: directory)
        download.onProgress = { lastProgress = $0 }
        download.onFinish = { result = $0; finished.fulfill() }
        download.start()

        wait(for: [finished], timeout: 600)
        let file = directory.appendingPathComponent(model.file)
        switch result {
        case .success(let installed): XCTAssertEqual(installed, file)
        case .failure(let failure): XCTFail("download failed: \(failure)")   // the reason shows in the CI log
        case nil: XCTFail("no result")
        }
        XCTAssertEqual(lastProgress, Int64(model.size))
        XCTAssertNoThrow(try readVerifiedModel(at: file, expected: model))
    }

    // MARK: - The checks after the download, on local files (no network)

    /// A 4-byte model, so each check can be tried with a file of the right or the wrong bytes.
    private let tiny = Model(engine: .whisper, name: "tiny", summary: "", credit: "",
        file: "tiny.bin", size: 4,
        sha256: "9f64a747e1b97f131fabb6b447296c9b6f0201e79fb3c5356e6c77e89b6a806a",   // SHA-256 of 01 02 03 04
        download: testModel.download, page: testModel.page)

    /// A folder for one test, removed afterwards. `downloaded` is the file as the download left it.
    private func folder(downloaded bytes: [UInt8]) throws -> (downloaded: URL, models: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let downloaded = root.appendingPathComponent("download.tmp")
        try Data(bytes).write(to: downloaded)
        return (downloaded, root.appendingPathComponent("models"))
    }

    private func install(_ bytes: [UInt8], status: Int = 200, running: Bool = true)
        throws -> (Result<URL, DownloadFailure>, models: URL) {
        let (downloaded, models) = try folder(downloaded: bytes)
        let result = installDownload(at: downloaded, status: status, model: tiny, directory: models,
                                     isRunning: { running })
        return (result, models)
    }

    func testInstallsTheVerifiedFile() throws {
        let (result, models) = try install([1, 2, 3, 4])
        let file = models.appendingPathComponent("tiny.bin")
        XCTAssertEqual(result, .success(file))
        XCTAssertNoThrow(try readVerifiedModel(at: file, expected: tiny))
    }

    func testReplacesAFileThatFailedItsCheck() throws {
        let (downloaded, models) = try folder(downloaded: [1, 2, 3, 4])
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let file = models.appendingPathComponent("tiny.bin")
        try Data([9, 9, 9, 9]).write(to: file)

        let result = installDownload(at: downloaded, status: 200, model: tiny, directory: models, isRunning: { true })
        XCTAssertEqual(result, .success(file))
        XCTAssertNoThrow(try readVerifiedModel(at: file, expected: tiny))
    }

    /// Each failure names its reason, and installs nothing.
    func testEachFailureNamesItsReason() throws {
        let cases: [(bytes: [UInt8], status: Int, running: Bool, failure: DownloadFailure)] = [
            ([1, 2, 3, 4], 503, true, .httpStatus(503)),
            ([1, 2, 3, 4], 302, true, .httpStatus(302)),            // a refused redirect ends as its own answer
            ([1, 2, 3, 5], 200, true, .check(.hashMismatch)),        // the right size, other bytes
            ([1, 2, 3], 200, true, .check(.sizeMismatch)),
            ([1, 2, 3, 4], 200, false, .cancelled),                 // cancelled while the file was checked
        ]
        for c in cases {
            let (result, models) = try install(c.bytes, status: c.status, running: c.running)
            XCTAssertEqual(result, .failure(c.failure), "\(c)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: models.appendingPathComponent("tiny.bin").path), "\(c)")
        }
    }

    /// Only cancel() makes a download "cancelled". The task's state is not used: when the session's queue falls
    /// behind a fast network, the task is already .completed when its file arrives (CI on 2026-12-05).
    func testADownloadThatIsNotCancelledInstalls() throws {
        let (downloaded, models) = try folder(downloaded: [1, 2, 3, 4])
        let download = ModelDownload(model: tiny, directory: models)
        XCTAssertEqual(download.install(at: downloaded, status: 200), .success(models.appendingPathComponent("tiny.bin")))
    }

    func testACancelledDownloadInstallsNothing() throws {
        let (downloaded, models) = try folder(downloaded: [1, 2, 3, 4])
        let download = ModelDownload(model: tiny, directory: models)
        download.cancel()
        XCTAssertEqual(download.install(at: downloaded, status: 200), .failure(.cancelled))
        XCTAssertFalse(FileManager.default.fileExists(atPath: models.appendingPathComponent("tiny.bin").path))
    }

    func testAFileThatCannotBeMovedNamesTheError() throws {
        let (downloaded, models) = try folder(downloaded: [1, 2, 3, 4])
        try Data().write(to: models)   // a file where the models folder should be: the folder cannot be made
        let result = installDownload(at: downloaded, status: 200, model: tiny, directory: models, isRunning: { true })
        guard case .failure(.file(let domain, let code)) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(domain, NSCocoaErrorDomain)
        XCTAssertNotEqual(code, 0)
    }

    /// The text goes to a log or a test report: error codes only, never a path or a server's message.
    func testReasonsReadAsShortCodes() {
        XCTAssertEqual("\(DownloadFailure.httpStatus(503))", "HTTP 503")
        XCTAssertEqual("\(DownloadFailure.tooLarge)", "more bytes than the pinned size")
        XCTAssertEqual("\(DownloadFailure.check(.hashMismatch))", "check failed: hashMismatch")
        XCTAssertEqual("\(DownloadFailure.cancelled)", "cancelled")
        XCTAssertEqual("\(DownloadFailure.file(domain: "D", code: 4))", "file error D 4")
        XCTAssertEqual("\(DownloadFailure.network(domain: "N", code: -1001))", "network error N -1001")
        XCTAssertEqual("\(DownloadFailure.noFile)", "no file")
    }
}
