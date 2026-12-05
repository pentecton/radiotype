import Foundation
import XCTest

/// The security rules of the app's Swift sources, as tests. SECURITY.md promises each of them. These are checks of
/// the source text, not a sandbox: they catch a mistake and make a deliberate change visible in review.
/// Comments count as text, so a rule's words cannot appear in a comment either.
final class SourcePolicyTests: XCTestCase {
    /// A pattern (NSRegularExpression syntax) that no line of the app's sources may match, except in `allowedIn`:
    /// paths relative to Sources/RadioType, so a file of the same name in a subfolder gets no exemption.
    private struct Rule {
        let name: String
        let pattern: String
        var allowedIn: Set<String> = []
    }

    private static let rules: [Rule] = [
        Rule(name: "only the model download and the update check use the network", pattern: #"URLSession|URLRequest"#,
             allowedIn: ["ModelDownload.swift", "UpdateCheck.swift"]),
        Rule(name: "no other network API",
             pattern: #"NSURLConnection|NWConnection|CFSocket|CFStream|CFReadStream|CFWriteStream|\bsocket\s*\("#
                 + #"|getStreamsToHost|\b(Input|Output)Stream\b|http://"#
                 + #"|import\s+((struct|class|enum|protocol|func|var|let|typealias)\s+)?(Network|CFNetwork|WebKit)\b"#),
        Rule(name: "no reading of files or addresses in one call", pattern: #"Data\(contentsOf|String\(contentsOf"#),
        Rule(name: "no SwiftUI view or action that opens an address", pattern: #"AsyncImage|\bLink\s*\(|openURL"#),
        Rule(name: "links and models only in Settings.swift", pattern: #"https://|URL\s*\(\s*string|\bModel\s*\("#,
             allowedIn: ["Settings.swift"]),
        Rule(name: "no speech recognition by Apple",
             pattern: #"import\s+((struct|class|enum|protocol|func|var|let|typealias)\s+)?Speech\b"#),
        Rule(name: "no child process, loaded code or C function called by name",
             pattern: #"\bProcess\b|NSTask|posix_spawn|\b(fork|popen|system|execv[pe]*|execl[pe]*)\s*\("#
                 + #"|dlopen|dlsym|@_silgen_name"#),
        Rule(name: "no AppleScript", pattern: #"NSAppleScript"#),
        Rule(name: "no shell command text", pattern: #"/bin/[a-z]*sh\b|/usr/bin/env\b"#),
        Rule(name: "no clipboard", pattern: #"NSPasteboard"#),
        Rule(name: "no event tap", pattern: #"CGEvent\.tapCreate|CGEventTapCreate"#),
        Rule(name: "no file writes",
             pattern: #"write\(to|createFile|FileHandle\(forWriting|FileHandle\(forUpdating|\bfopen\b"#),
    ]

    /// What UpdateCheck.swift must not name: a task that downloads or uploads, a call or a delegate that receives
    /// a body, a closure that receives the answer, a request body, and any session settings of its own.
    private static let updateCheckBans =
        #"downloadTask|uploadTask|dataTask\(with:\s*[^)]*\)\s*\{|completionHandler:\s*[^@\s]|\.data\(|\.bytes\(|\.download\("#
        + #"|\.upload\(|didReceive|URLSessionDataDelegate|httpBody|InputStream|URLSessionConfiguration|\.shared\b"#

    func testNoSourceBreaksARule() throws {
        let sources = try Self.sources()
        for rule in Self.rules {
            let regex = try NSRegularExpression(pattern: rule.pattern)
            let hits = sources.filter { !rule.allowedIn.contains($0.path) }.flatMap { $0.lines(matching: regex) }
            XCTAssert(hits.isEmpty, "\(rule.name):\n" + hits.joined(separator: "\n"))
        }
    }

    /// Settings.swift holds exactly five addresses: each model's file and its page, at a pinned commit of its
    /// repository on Hugging Face, and the author's website.
    func testSettingsHoldsOnlyTheFiveAddresses() throws {
        let settings = try XCTUnwrap(try Self.sources().first { $0.path == "Settings.swift" })
        let regex = try NSRegularExpression(pattern: #"https://[^"]*"#)
        let text = settings.text
        let found = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .map { String(text[Range($0.range, in: text)!]) }
        let whisperFile = #"^https://huggingface\.co/ggerganov/whisper\.cpp/resolve/[0-9a-f]{40}/ggml-large-v3-turbo-q5_0\.bin$"#
        let parakeetFile =
            #"^https://huggingface\.co/ggml-org/parakeet-GGUF/resolve/[0-9a-f]{40}/ggml-parakeet-tdt-0\.6b-v3-q8_0\.bin$"#
        let count = { (pattern: String) in found.filter { $0.range(of: pattern, options: .regularExpression) != nil }.count }

        XCTAssertEqual(found.count, 5, "\(found)")
        for file in [whisperFile, parakeetFile] {
            XCTAssertEqual(count(file), 1, "\(found)")
            XCTAssertEqual(count(file.replacingOccurrences(of: "/resolve/", with: "/blob/")), 1, "\(found)")
        }
        XCTAssertTrue(found.contains("https://pentecton.com"), "\(found)")
    }

    /// The update check asks with HEAD and reads one header of the answer. It holds no call that downloads, uploads
    /// or reads a body, so a later change cannot make it fetch a file without a change of this test.
    func testTheUpdateCheckReadsNoBody() throws {
        let source = try XCTUnwrap(try Self.sources().first { $0.path == "UpdateCheck.swift" })
        let hits = source.lines(matching: try NSRegularExpression(pattern: Self.updateCheckBans))
        XCTAssert(hits.isEmpty, hits.joined(separator: "\n"))
        let count = { (text: String) in source.text.components(separatedBy: text).count - 1 }
        XCTAssertEqual(count(#"httpMethod = "HEAD""#), 1, "the request method is set once, to HEAD")
        XCTAssertEqual(count("httpMethod"), 1, "no second request method")
        // The session of the model download: no cookies, no cache, and headers that do not name the app or the Mac.
        XCTAssertEqual(count("URLSession(configuration: downloadConfiguration(), "), 1)
        XCTAssertEqual(count("URLSession("), 1, "no second session")
    }

    /// The names that `testTheUpdateCheckReadsNoBody` looks for do catch the usual ways to read a body, to get
    /// the answer in a closure, or to use another session. Not every way: this is a check of names.
    func testTheUpdateCheckRuleCatchesTheKnownWays() throws {
        let regex = try NSRegularExpression(pattern: Self.updateCheckBans)
        let caught = [
            "session.downloadTask(with: request).resume()",
            "session.uploadTask(with: request, from: data)",
            "session.dataTask(with: request) { data, response, error in",
            "session.dataTask(with: request, completionHandler: handle).resume()",
            "let (data, response) = try await session.data(for: request)",
            "let (bytes, response) = try await session.bytes(for: request)",
            "func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {",
            "final class UpdateCheck: NSObject, URLSessionDataDelegate {",
            "request.httpBody = body",
            "URLSession.shared.dataTask(with: request).resume()",
            "let config = URLSessionConfiguration.default",
            "let stream = InputStream(url: page)",
        ]
        for line in caught {
            XCTAssertNotNil(regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), line)
        }
        let allowed = [
            "session.dataTask(with: request).resume()",
            "                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {",
            "        completionHandler(nil)   // refused",
        ]
        for line in allowed {
            XCTAssertNil(regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)), line)
        }
    }

    /// Production builds hold no logging. A logging call, or `import os`, sits only between a line that is exactly
    /// `#if RT_DEV_LOG` and its `#endif`, and no `#if` or `#else` inside that block can turn it around.
    /// (bundle.sh also checks the built binary.)
    func testLoggingOnlyInDevelopmentBlocks() throws {
        let logging = try NSRegularExpression(pattern: #"NSLog|os_log|OSLog|Logger|debugPrint"#
            + #"|FileHandle\.standard(Output|Error)|fputs|(^|[^A-Za-z0-9_.])(print|dump|puts)\s*\(|import\s+os(\s|$)"#)
        var hits: [String] = []
        for source in try Self.sources() {
            var inDevBlock = false
            for (number, line) in source.text.components(separatedBy: "\n").enumerated() {
                // \s, not trimming: Swift also reads form feed and vertical tab as space before a #directive.
                let starts = { (pattern: String) in line.range(of: #"^\s*"# + pattern, options: .regularExpression) != nil }
                if starts(#"#if\s+RT_DEV_LOG\s*$"#) {
                    inDevBlock = true
                } else if starts("#endif") {
                    inDevBlock = false
                } else if inDevBlock, starts("#(if|else|elseif)") {
                    hits.append("\(source.path):\(number + 1): #if or #else inside a RT_DEV_LOG block")
                } else if !inDevBlock, logging.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                    hits.append("\(source.path):\(number + 1): \(line)")
                }
            }
        }
        XCTAssert(hits.isEmpty, "logging outside a RT_DEV_LOG block:\n" + hits.joined(separator: "\n"))
    }

    /// The app listens to one thing: the modifier keys. Every event monitor is a global `.flagsChanged` one, and
    /// a monitor line holds no comment, no string and no second monitor that could hide anything.
    func testTheOnlyEventMonitorIsForModifierKeys() throws {
        let monitors = try Self.sources().flatMap {
            $0.lines(matching: try NSRegularExpression(pattern: "add(Global|Local)MonitorForEvents"))
        }
        let exact = #"addGlobalMonitorForEvents\(matching:\s*\.flagsChanged\s*\)"#
        XCTAssertFalse(monitors.isEmpty, "the trigger key monitor is missing")
        for line in monitors {
            XCTAssert(line.range(of: #"//|/\*|"|MonitorForEvents.*MonitorForEvents|key(Down|Up)"#,
                                 options: .regularExpression) == nil,
                      "comment, string, second monitor or key down/up on a monitor line: \(line)")
            XCTAssert(line.range(of: exact, options: .regularExpression) != nil, "not a .flagsChanged monitor: \(line)")
        }
    }

    /// whisper.cpp, vendored at a pinned commit, is the only code from outside; it reaches Swift through one shim:
    /// whisper.h and parakeet.h, nothing else.
    func testNoPackageDependencies() throws {
        let package = try String(contentsOf: Self.root.appendingPathComponent("Package.swift"), encoding: .utf8)
        XCTAssertNil(package.range(of: #"\.package\s*\("#, options: .regularExpression), "Package.swift has a dependency")
        let tree = try XCTUnwrap(FileManager.default.enumerator(at: Self.root, includingPropertiesForKeys: nil))
        for case let url as URL in tree {
            if [".build", ".git", "Vendor"].contains(url.lastPathComponent) { tree.skipDescendants() }
            XCTAssertNotEqual(url.lastPathComponent, "Package.resolved", url.path)
        }
        let shim = try String(contentsOf: Self.root.appendingPathComponent("Sources/CWhisper/shim.h"), encoding: .utf8)
        XCTAssertEqual(shim.trimmingCharacters(in: .whitespacesAndNewlines), "#include <whisper.h>\n#include <parakeet.h>")
    }

    /// The rules above see every file, and a new file is a deliberate change: it must be added here, in review.
    func testSourcesAreExactlyTheKnownFiles() throws {
        let known: Set = [
            "About.swift", "Indicator.swift", "IndicatorLayers.swift", "Microphone.swift", "ModelDownload.swift",
            "Parakeet.swift", "Permissions.swift", "Placement.swift", "Settings.swift", "SetupWindow.swift", "SoundOutput.swift",
            "Trigger.swift", "Typist.swift", "UpdateCheck.swift", "Whisper.swift", "main.swift",
        ]
        let paths = try Self.sources().map(\.path)
        XCTAssertEqual(Set(paths), known)

        // Exemptions go by path, but two files of one name would still mislead a reader of a hit or a rule.
        let names = paths.map { ($0 as NSString).lastPathComponent }
        XCTAssertEqual(Set(names).count, names.count, "two Swift files share a name: \(paths.sorted())")
    }

    // MARK: - The sources

    private struct Source {
        let path: String, text: String   // path relative to Sources/RadioType

        func lines(matching regex: NSRegularExpression) -> [String] {
            text.components(separatedBy: "\n").enumerated().compactMap { number, line in
                regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) == nil
                    ? nil : "\(path):\(number + 1): \(line)"
            }
        }
    }

    private struct PolicyError: Error, CustomStringConvertible { let description: String }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Every file under Sources/RadioType, subfolders included, with its path relative to that folder. Anything but
    /// plain Swift files, folders and Finder's .DS_Store (a link, another kind of file) fails the test, so no source
    /// can sit where the rules do not look.
    private static func sources() throws -> [Source] {
        let folder = root.appendingPathComponent("Sources/RadioType")
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
        let items = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys))
        var sources: [Source] = []
        for case let url as URL in items {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isDirectory == true || url.lastPathComponent == ".DS_Store" { continue }   // Finder's folder settings
            // The enumerator builds each URL from `folder`, so the path starts with the folder's own path.
            guard url.path.hasPrefix(folder.path + "/") else {
                throw PolicyError(description: "outside Sources/RadioType: \(url.path)")
            }
            let path = String(url.path.dropFirst(folder.path.count + 1))
            guard values.isRegularFile == true, url.pathExtension == "swift" else {
                throw PolicyError(description: "not a plain Swift file: Sources/RadioType/\(path)")
            }
            sources.append(Source(path: path, text: try String(contentsOf: url, encoding: .utf8)))
        }
        return sources
    }
}
