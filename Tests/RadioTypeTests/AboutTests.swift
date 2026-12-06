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

    func testProjectPageOfAGitHubProject() {
        XCTAssertEqual(About.projectPage(project: "https://github.com/some-owner/radiotype")?.absoluteString,
                       "https://github.com/some-owner/radiotype")
    }

    /// The update reminder and the menu line open the README of the project page, which starts with the download
    /// button. The release check does not get the anchor (`releasesPage`).
    func testReadmeOfAGitHubProject() {
        XCTAssertEqual(About.readmePage(project: "https://github.com/some-owner/radiotype")?.absoluteString,
                       "https://github.com/some-owner/radiotype#readme")
        XCTAssertNil(About.readmePage(project: "https://github.com/some-owner/radiotype#install"))
        XCTAssertNil(About.readmePage(project: nil))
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
            XCTAssertNil(About.projectPage(project: address), address ?? "nil")
        }
    }

    /// The line of the About window about updates, in every state.
    func testUpdateStatusText() {
        let r = Version("1.0.0")!, t = Date(timeIntervalSince1970: 1_800_000_000), shown = "today, 22:53"
        func text(_ state: UpdateState, lastAnswer: String? = nil) -> String {
            About.updateStatus(state, running: r, lastAnswer: lastAnswer)
        }
        // A newer version is the news, whatever else is true.
        XCTAssertEqual(text(UpdateState(enabled: true, disclosed: true, latest: Version("1.1.0"), lastAttempt: t, lastAnswer: t),
                            lastAnswer: shown), "Version 1.1.0 is available.")
        XCTAssertEqual(text(UpdateState(enabled: false, disclosed: true, latest: Version("1.1.0"), lastAttempt: t)),
                       "Version 1.1.0 is available.")
        XCTAssertEqual(text(UpdateState(enabled: true, disclosed: true)), "Not checked yet.")
        XCTAssertEqual(text(UpdateState(enabled: false, disclosed: true)), "The daily check is off.")
        XCTAssertEqual(text(UpdateState(enabled: true, disclosed: true, lastAttempt: t)),
                       "The last check did not get an answer.")
        XCTAssertEqual(text(UpdateState(enabled: true, disclosed: true, latest: r, lastAttempt: t,
                                        lastAnswer: t.addingTimeInterval(-86_400)), lastAnswer: shown),
                       "The last check did not get an answer. Last answer: today, 22:53.")
        XCTAssertEqual(text(UpdateState(enabled: true, disclosed: true, latest: r, lastAttempt: t, lastAnswer: t),
                            lastAnswer: shown), "This is the latest version. Last checked: today, 22:53.")
        XCTAssertEqual(text(UpdateState(enabled: false, disclosed: true, latest: r, lastAttempt: t, lastAnswer: t),
                            lastAnswer: shown),
                       "This is the latest version. Last checked: today, 22:53. The daily check is off.")
        // A copy that is newer than the latest release (a development build) is also up to date.
        XCTAssertEqual(text(UpdateState(enabled: true, disclosed: true, latest: Version("0.9.0"), lastAttempt: t, lastAnswer: t),
                            lastAnswer: shown), "This is the latest version. Last checked: today, 22:53.")
        XCTAssertEqual(text(UpdateState(enabled: true, disclosed: true, latest: Version("1.1.0"), lastAttempt: t,
                                        checking: true)), "Checking…")
    }
}
