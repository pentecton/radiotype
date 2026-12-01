import XCTest
@testable import RadioType

final class ModelDownloadTests: XCTestCase {
    func testURLIsThePinnedFile() {
        XCTAssertEqual(
            Settings.model.download.absoluteString,
            "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/"
                + "ggml-large-v3-turbo-q5_0.bin"
        )
    }

    /// The links in Settings.swift are written out in full, so check that they agree: both name the model's
    /// file at the same commit, and differ only in /resolve/ (the file) and /blob/ (its page, linked from About).
    func testModelLinksAgree() {
        for model in [Settings.model, testModel] {
            XCTAssertEqual(model.download.lastPathComponent, model.file)
            XCTAssertEqual(model.page.absoluteString,
                           model.download.absoluteString.replacingOccurrences(of: "/resolve/", with: "/blob/"))
            XCTAssertNotEqual(model.page, model.download)
        }
        XCTAssertEqual(testModel.download.deletingLastPathComponent(), Settings.model.download.deletingLastPathComponent())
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
        var result: Bool?
        var lastProgress: Int64 = 0
        let download = ModelDownload(model: model, directory: directory)
        download.onProgress = { lastProgress = $0 }
        download.onFinish = { result = $0; finished.fulfill() }
        download.start()

        wait(for: [finished], timeout: 600)
        XCTAssertEqual(result, true)
        XCTAssertEqual(lastProgress, Int64(model.size))

        let file = directory.appendingPathComponent(model.file)
        XCTAssertNoThrow(try readVerifiedModel(at: file, expected: model))
    }
}
