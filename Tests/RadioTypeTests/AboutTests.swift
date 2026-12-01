import AppKit
import XCTest
@testable import RadioType

final class AboutTests: XCTestCase {
    func testReleasesPageOfAGitHubProject() {
        XCTAssertEqual(About.releasesPage(project: "https://github.com/some-owner/radiotype")?.absoluteString,
                       "https://github.com/some-owner/radiotype/releases/latest")
        XCTAssertEqual(About.releasesPage(project: "https://github.com/o/name.swift_2")?.absoluteString,
                       "https://github.com/o/name.swift_2/releases/latest")
    }

    /// The About window shows the commit next to the version, and only the version without one.
    func testVersionLineNamesTheCommit() {
        XCTAssertEqual(About.versionLine(version: "0.1.0", commit: "c8b1680a1b2c"), "Version 0.1.0 (c8b1680a1b2c)")
        XCTAssertEqual(About.versionLine(version: "0.1.0", commit: "c8b1680a1b2c+changes"),
                       "Version 0.1.0 (c8b1680a1b2c+changes)")
        XCTAssertEqual(About.versionLine(version: "1.2.3", commit: nil), "Version 1.2.3")   // no git checkout
    }

    /// The About window shows Info.plist's copyright line; NOTICE carries the same holder and year for Apache 2.0.
    func testCopyrightInInfoPlistAndNoticeAgree() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let plist = try XCTUnwrap(NSDictionary(contentsOf: root.appendingPathComponent("Resources/Info.plist")))
        let shown = try XCTUnwrap(plist["NSHumanReadableCopyright"] as? String)   // "© 2026 Holder"
        let notice = try String(contentsOf: root.appendingPathComponent("NOTICE"), encoding: .utf8)

        let parts = try XCTUnwrap(shown.wholeMatch(of: #/© (\d{4}) (\S.*\S)/#), shown)
        XCTAssertTrue(notice.contains("\nCopyright \(parts.1) \(parts.2)\n"), "NOTICE must name \(parts.1) \(parts.2)")
    }

    func testNoLinkForAnyOtherAddress() {
        let rejected: [String?] = [
            nil, "", "$REPO_URL",
            "http://github.com/owner/name",                // not HTTPS
            "https://github.com.example.org/owner/name",   // another host
            "https://user@github.com/owner/name",          // a user name can hide the real host
            "https://github.com:8443/owner/name",
            "https://github.com/owner",                    // not a project page
            "https://github.com/owner/name/extra",
            "https://github.com/owner/name/",
            "https://github.com//name",
            "https://github.com/owner/..",
            "https://github.com/owner/name?tab=x",
            "https://github.com/owner/name#x",
            "https://github.com/owner/na%2Fme",
            "https://github.com/owner/näme",
            "file:///Applications/Calculator.app",
            "x-apple.systempreferences:com.apple.preference.security",
        ]
        for address in rejected {
            XCTAssertNil(About.releasesPage(project: address), address ?? "nil")
        }
    }
}
