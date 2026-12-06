import XCTest
@testable import RadioType

final class UpdateCheckTests: XCTestCase {
    // MARK: - The rules

    func testVersionParsesOnlyThreePlainNumbers() {
        XCTAssertEqual(Version("1.2.3")?.description, "1.2.3")
        XCTAssertEqual(Version("0.0.0")?.description, "0.0.0")
        XCTAssertEqual(Version("999999.0.1")?.major, 999_999)
        for bad in ["", "1", "1.2", "1.2.3.4", "v1.2.3", "1.2.3 ", " 1.2.3", "01.2.3", "1.02.3", "1.2.03",
                    "1.2.-3", "1.2.3-beta", "1.2.3+1", "1234567.0.0", "1.٢.3", "１.2.3", "1.2.x", "1..3", "1.2.3\n"] {
            XCTAssertNil(Version(bad), bad)
        }
    }

    func testVersionOrder() {
        XCTAssertLessThan(Version("1.9.9")!, Version("1.10.0")!)   // numbers, not text
        XCTAssertLessThan(Version("1.0.9")!, Version("1.1.0")!)
        XCTAssertLessThan(Version("9.9.9")!, Version("10.0.0")!)
        XCTAssertEqual(Version("1.0.0"), Version("1.0.0"))
    }

    /// Only the answer that GitHub gives for a project with a release counts: a 302 to the page of a tag
    /// "v<version>" of that same project. Everything else is a failed check.
    func testAnswerRule() {
        let project = "https://github.com/some-owner/radiotype"
        let tag = project + "/releases/tag/v1.1.0"
        XCTAssertEqual(latestVersion(status: 302, location: tag, project: project), Version("1.1.0"))
        let refused: [(Int, String?)] = [
            (200, tag), (301, tag), (303, tag), (307, tag), (404, tag), (302, nil), (302, ""),
            (302, project + "/releases"),                                   // a project with no release
            (302, project + "/releases/tag/1.1.0"),                         // no "v"
            (302, project + "/releases/tag/v1.1"),
            (302, project + "/releases/tag/v1.1.0/"),
            (302, project + "/releases/tag/v1.1.0?x=1"),
            (302, project + "/releases/tag/v1.1.0#x"),
            (302, project + "/releases/tag/v01.1.0"),
            (302, project + "/releases/tag/v1.1.0-beta"),
            (302, "https://github.com/Some-Owner/radiotype/releases/tag/v1.1.0"),      // another letter case
            (302, "https://github.com/other/radiotype/releases/tag/v1.1.0"),
            (302, "https://github.com/some-owner/radiotype-x/releases/tag/v1.1.0"),
            (302, "https://github.com.example.org/some-owner/radiotype/releases/tag/v1.1.0"),
            (302, "http://github.com/some-owner/radiotype/releases/tag/v1.1.0"),
            (302, "/some-owner/radiotype/releases/tag/v1.1.0"),             // a relative address
        ]
        for (status, location) in refused {
            XCTAssertNil(latestVersion(status: status, location: location, project: project),
                         "\(status) \(location ?? "nil")")
        }
        // A project address that About.releasesPage refuses gives no answer at all.
        XCTAssertNil(latestVersion(status: 302, location: "http://x/releases/tag/v1.1.0", project: "http://x"))
    }

    func testDueRule() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(updateCheckIsDue(now: now, lastAttempt: nil))
        XCTAssertFalse(updateCheckIsDue(now: now, lastAttempt: now.addingTimeInterval(-86_399)))
        XCTAssertTrue(updateCheckIsDue(now: now, lastAttempt: now.addingTimeInterval(-86_400)))
        XCTAssertTrue(updateCheckIsDue(now: now, lastAttempt: now.addingTimeInterval(60)))   // the clock moved back
    }

    // MARK: - The state

    func testSignalEndsWhenTheRunningVersionCatchesUp() {
        var state = UpdateState(enabled: true, disclosed: true, latest: Version("1.1.0"))
        XCTAssertEqual(state.newer(than: Version("1.0.0")), Version("1.1.0"))
        XCTAssertNil(state.newer(than: Version("1.1.0")))
        XCTAssertNil(state.newer(than: Version("1.2.0")))
        XCTAssertNil(state.newer(than: nil))
        state.enabled = false                                   // the fact stays true with the switch off
        XCTAssertEqual(state.newer(than: Version("1.0.0")), Version("1.1.0"))
    }

    func testAutomaticCheckNeedsSwitchDisclosureAndADay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ready = UpdateState(enabled: true, disclosed: true)
        XCTAssertTrue(automaticCheckIsAllowed(ready, now: now))
        var state = ready; state.enabled = false
        XCTAssertFalse(automaticCheckIsAllowed(state, now: now))
        state = ready; state.disclosed = false
        XCTAssertFalse(automaticCheckIsAllowed(state, now: now))
        state = ready; state.checking = true
        XCTAssertFalse(automaticCheckIsAllowed(state, now: now))
        state = ready; state.lastAttempt = now.addingTimeInterval(-3_600)
        XCTAssertFalse(automaticCheckIsAllowed(state, now: now))
    }

    func testLastAttemptFailed() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(UpdateState(enabled: true, disclosed: true).lastAttemptFailed)
        XCTAssertTrue(UpdateState(enabled: true, disclosed: true, lastAttempt: t).lastAttemptFailed)
        XCTAssertTrue(UpdateState(enabled: true, disclosed: true, lastAttempt: t,
                                  lastAnswer: t.addingTimeInterval(-90_000)).lastAttemptFailed)
        XCTAssertFalse(UpdateState(enabled: true, disclosed: true, lastAttempt: t, lastAnswer: t).lastAttemptFailed)
    }

    func testMenuTitle() {
        XCTAssertEqual(updateMenuTitle(Version("1.1.0")!), "Version 1.1.0 is available")
    }

    // MARK: - The request

    /// The island shows the reminder after the first dictation of each day that typed text, while a newer version
    /// is known. A dictation that ended with a message, or typed nothing, does not count.
    func testUpdateReminderShowsOnceADayAfterTypedText() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Warsaw"))
        let morning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9)))
        let newer = Version("1.3.0")!
        func reminder(_ available: Version?, last: Date?, now: Date = morning, result: TypeResult? = .typed,
                      endLabel: BlockReason? = nil) -> Version? {
            updateReminder(available: available, lastShown: last, now: now, calendar: calendar, result: result,
                           endLabel: endLabel)
        }

        XCTAssertEqual(reminder(newer, last: nil), newer)
        XCTAssertNil(reminder(nil, last: nil), "no newer version")
        for result in [TypeResult.nothingToType, .blockedSecureInput, .failed] {
            XCTAssertNil(reminder(newer, last: nil, result: result), "\(result)")
        }
        XCTAssertNil(reminder(newer, last: nil, result: nil), "transcription failed")
        XCTAssertNil(reminder(newer, last: nil, endLabel: .timeLimit), "a message shows instead")

        let earlierToday = morning.addingTimeInterval(-8 * 3_600)   // 01:00
        let lateYesterday = morning.addingTimeInterval(-9 * 3_600 - 60)   // 23:59
        XCTAssertNil(reminder(newer, last: earlierToday), "already shown today")
        XCTAssertEqual(reminder(newer, last: lateYesterday), newer, "a new day, even 9 hours later")
        XCTAssertEqual(reminder(newer, last: morning.addingTimeInterval(86_400 * 3)), newer, "clock set back")
    }

    func testRequestIsAHeadOfTheLatestReleasePage() {
        let request = updateRequest(project: "https://github.com/some-owner/radiotype")
        XCTAssertEqual(request?.httpMethod, "HEAD")
        XCTAssertEqual(request?.url?.absoluteString, "https://github.com/some-owner/radiotype/releases/latest")
        XCTAssertNil(request?.httpBody)
        XCTAssertEqual(request?.allHTTPHeaderFields ?? [:], [:])   // the session adds its two fixed headers; the request adds none
        XCTAssertNil(updateRequest(project: "https://example.org/owner/name"))
    }

    /// Without a valid project page or a version of its own, the app does not check and shows no signal.
    @MainActor func testNoCheckWithoutAProjectOrAVersion() {
        XCTAssertFalse(Updates(project: nil, running: "1.0.0").canCheck)
        XCTAssertFalse(Updates(project: "$REPO_URL", running: "1.0.0").canCheck)
        XCTAssertFalse(Updates(project: "https://github.com/o/n", running: "1.0").canCheck)
        XCTAssertFalse(Updates(project: "https://github.com/o/n", running: nil).canCheck)
        XCTAssertTrue(Updates(project: "https://github.com/o/n", running: "1.0.0").canCheck)
        withCleanUpdateSettings { _ in   // a newer version is stored, so only the missing project or version hides it
            Settings.latestVersion = Version("9.9.9")
            XCTAssertNil(Updates(project: nil, running: "1.0.0").available)
            XCTAssertNil(Updates(project: "https://github.com/o/n", running: "1.0").available)
            XCTAssertEqual(Updates(project: "https://github.com/o/n", running: "1.0.0").available, Version("9.9.9"))
        }
        XCTAssertNil(Updates(project: nil, running: "1.0.0").downloadPage)
        XCTAssertEqual(Updates(project: "https://github.com/o/n", running: "1.0.0").downloadPage?.absoluteString,
                       "https://github.com/o/n#readme")   // the download button is at the top of its README
    }

    /// The app does not ask by itself before the setup window showed the switch, or with the switch off. Neither
    /// case starts a request, so this test does not use the network.
    @MainActor func testNoAutomaticCheckBeforeDisclosureOrWithTheSwitchOff() {
        withCleanUpdateSettings { defaults in
            let updates = Updates(project: "https://github.com/o/n", running: "1.0.0")
            XCTAssertEqual(updates.state, UpdateState(enabled: true, disclosed: false))
            updates.checkIfDue()
            XCTAssertFalse(updates.state.checking)
            XCTAssertNil(updates.state.lastAttempt)
            XCTAssertNil(defaults.object(forKey: "lastUpdateAttempt"))

            var changes = 0
            updates.onChange = { changes += 1 }
            updates.setEnabled(false)
            updates.markDisclosed()
            XCTAssertEqual(changes, 2)
            XCTAssertEqual(updates.state, UpdateState(enabled: false, disclosed: true))
            XCTAssertEqual(defaults.object(forKey: "checkForUpdates") as? Bool, false)
            XCTAssertEqual(defaults.object(forKey: "updateCheckDisclosed") as? Bool, true)
            updates.checkIfDue()
            XCTAssertFalse(updates.state.checking)
            XCTAssertNil(defaults.object(forKey: "lastUpdateAttempt"))

            // A second object starts from what the first one stored.
            XCTAssertEqual(Updates(project: "https://github.com/o/n", running: "1.0.0").state,
                           UpdateState(enabled: false, disclosed: true))
        }
    }

    /// A copy that cannot check does not record that the switch was shown: its setup window has no such row.
    @MainActor func testACopyThatCannotCheckIsNeverDisclosed() {
        withCleanUpdateSettings { defaults in
            let updates = Updates(project: nil, running: "1.0.0")
            updates.markDisclosed()
            XCTAssertFalse(updates.state.disclosed)
            XCTAssertNil(defaults.object(forKey: "updateCheckDisclosed"))
        }
    }

    /// Opt-in, needs the network: `RT_UPDATE_CHECK=1 swift test --filter UpdateCheckTests.testAsksGitHub`. CI does this.
    /// The redirect that the check reads is not a documented API of GitHub, so this test is how a change of it shows.
    /// The address is the default of REPO_URL in scripts/config.sh, so the test asks the same project in every clone.
    func testAsksGitHub() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RT_UPDATE_CHECK"] == "1", "set RT_UPDATE_CHECK=1")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let config = try String(contentsOf: root.appendingPathComponent("scripts/config.sh"), encoding: .utf8)
        let match = try XCTUnwrap(config.firstMatch(of: #/REPO_URL:-(https://github\.com/[A-Za-z0-9._/-]+)\}/#))
        let check = try XCTUnwrap(UpdateCheck(project: String(match.1)))

        let answered = expectation(description: "GitHub answered")
        var version: Version?
        check.onFinish = { version = $0; answered.fulfill() }
        check.start()
        wait(for: [answered], timeout: 30)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(version, "no answer, or not the expected redirect"), Version("1.0.0")!)
    }
}
