import XCTest

/// The files in release-notes/: the hand-written first part of the notes of a release. The publish job of
/// release.yml refuses a bad file, but only after the app is signed, and the tag of a release cannot move. So
/// the same checks run here, with every `swift test`: in CI on every push, and in the build job of a release.
final class ReleaseNotesTests: XCTestCase {
    func testEveryNotesFilePassesThePipelineChecks() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("release-notes")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0 != ".DS_Store" }.sorted()
        XCTAssertTrue(names.contains("README.md"), "the publish job lists this folder, so it must exist in every commit")

        for name in names where name != "README.md" {
            XCTAssertNotNil(name.wholeMatch(of: #/(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.md/#),
                            "\(name): only README.md and <version>.md belong here")
            let bytes = try Data(contentsOf: folder.appendingPathComponent(name))
            XCTAssertFalse(bytes.isEmpty, "\(name) is empty")
            XCTAssertLessThanOrEqual(bytes.count, 4_000, "\(name) has more than 4,000 bytes")
            XCTAssertNotNil(String(data: bytes, encoding: .utf8), "\(name) is not UTF-8 text")
            // Every control character but the line feed and the tab: also no carriage return (CRLF line ends).
            let control = bytes.first { ($0 < 0x20 && $0 != 0x0A && $0 != 0x09) || $0 == 0x7F }
            XCTAssertNil(control, "\(name) holds a control character (byte \(control ?? 0))")
        }
    }
}
