import Foundation

// The update check: once a day the app asks GitHub for the number of the latest version, and says so in its
// menu when that number is higher than its own. It does not download or install anything.
//
// This file and ModelDownload.swift are the only ones allowed to use the network (SourcePolicyTests enforces
// it, and also that this file holds no call that reads a body). The request asks for the headers of the
// project's latest-release page. GitHub answers with a redirect to the page of the newest tag; the app does
// not follow it and reads only its address.

/// A version of the app, such as 1.2.3: three numbers, each "0" or one to six digits with no leading zero.
/// Anything else is not a version: no "v", no suffix, no space, and only the digits 0 to 9.
struct Version: Comparable, CustomStringConvertible {
    let major: Int, minor: Int, patch: Int

    init?(_ text: String) {
        let pattern = #/(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})/#
        guard let match = text.wholeMatch(of: pattern),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3) else { return nil }
        (self.major, self.minor, self.patch) = (major, minor, patch)
    }

    var description: String { "\(major).\(minor).\(patch)" }

    static func < (a: Version, b: Version) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
}

/// The version that GitHub's answer names, or nil for any answer but the expected one: status 302 and an
/// address that is exactly `project`, "/releases/tag/v" and a version. `project` is the project page from
/// Info.plist, and must be one that `About.releasesPage` accepts. The comparison is byte by byte.
func latestVersion(status: Int, location: String?, project: String) -> Version? {
    guard status == 302, let location, About.releasesPage(project: project) != nil else { return nil }
    let prefix = (project + "/releases/tag/v").utf8
    guard location.utf8.starts(with: prefix), let rest = String(location.utf8.dropFirst(prefix.count)) else { return nil }
    return Version(rest)
}

/// One automatic check per day, counted from the last attempt (not the last answer, so a failing check does
/// not repeat sooner). A last attempt in the future means that the clock was set back: a check is due.
func updateCheckIsDue(now: Date, lastAttempt: Date?) -> Bool {
    guard let lastAttempt else { return true }
    let elapsed = now.timeIntervalSince(lastAttempt)
    return elapsed >= 86_400 || elapsed < 0
}

/// What the app knows about updates. The menu, the setup window and the About window show it.
struct UpdateState: Equatable {
    var enabled: Bool          // the daily check is switched on
    var disclosed: Bool        // the setup window, with the row about the check, has been closed once
    var latest: Version?       // the version that the last answer named
    var lastAttempt: Date?
    var lastAnswer: Date?
    var checking = false

    /// The last attempt got no answer.
    var lastAttemptFailed: Bool {
        guard let lastAttempt else { return false }
        guard let lastAnswer else { return true }
        return lastAnswer < lastAttempt
    }

    /// The known version, if it is higher than the running one. The switch does not matter: a newer version
    /// that the app already knows about still exists. nil if the app does not know its own version.
    func newer(than running: Version?) -> Version? {
        guard let latest, let running, latest > running else { return nil }
        return latest
    }
}

/// The app checks by itself only with the switch on, after the setup window showed the switch, one check at
/// a time and one per day.
func automaticCheckIsAllowed(_ state: UpdateState, now: Date) -> Bool {
    state.enabled && state.disclosed && !state.checking && updateCheckIsDue(now: now, lastAttempt: state.lastAttempt)
}

/// The menu's line about a newer version.
func updateMenuTitle(_ version: Version) -> String { "Version \(version) is available" }

/// The version that the island names after this dictation, or nil. The island names a newer version after the
/// first dictation of each day that typed text, until this copy is up to date: the dot on the menu bar icon is
/// easy to miss, and the icon can be hidden. A dictation that typed nothing or ended with a message does not
/// count. `lastShown` in the future (the clock was set back) counts as another day.
func updateReminder(available: Version?, lastShown: Date?, now: Date, calendar: Calendar,
                    result: TypeResult?, endLabel: BlockReason?) -> Version? {
    guard let available, result == .typed, endLabel == nil else { return nil }
    if let lastShown, lastShown <= now, calendar.isDate(lastShown, inSameDayAs: now) { return nil }
    return available
}

// MARK: - The request

/// The one request of the check: the headers of the project's latest-release page. nil for a project page
/// that `About.releasesPage` refuses.
func updateRequest(project: String) -> URLRequest? {
    guard let page = About.releasesPage(project: project) else { return nil }
    var request = URLRequest(url: page, timeoutInterval: 20)
    request.httpMethod = "HEAD"
    return request
}

/// Asks once. The session is the one of the model download: it does not store cookies, a cache or credentials,
/// and its headers do not name the app, the Mac or the user. No redirect is followed, so the task ends with
/// GitHub's own answer. Nothing of the answer is kept but the version that `latestVersion` reads from it.
final class UpdateCheck: NSObject, URLSessionTaskDelegate {
    var onFinish: ((Version?) -> Void)?   // main thread, once; nil: no answer, or not the expected one

    private let project: String
    private let request: URLRequest

    init?(project: String) {
        guard let request = updateRequest(project: project) else { return nil }
        (self.project, self.request) = (project, request)
    }

    func start() {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: downloadConfiguration(), delegate: self, delegateQueue: queue)

        session.dataTask(with: request).resume()
        session.finishTasksAndInvalidate()   // the session releases this delegate once the task ends
    }

    // MARK: URLSessionTaskDelegate (on the session's serial queue)

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)   // refused: the task ends with the redirect itself as its answer
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        var version: Version?
        if let error {
            devLog("update check error \((error as NSError).domain) \((error as NSError).code)")
        } else if let answer = task.response as? HTTPURLResponse {
            version = latestVersion(status: answer.statusCode, location: answer.value(forHTTPHeaderField: "Location"),
                                    project: project)
            devLog("update check status \(answer.statusCode), version \(version?.description ?? "none")")
        }
        DispatchQueue.main.async { self.onFinish?(version) }
    }
}

// MARK: - The app's side

/// Owns the check: when it runs, what it found, and the stored values (in Settings.swift). Main thread only.
/// The windows observe `state`; the app delegate hears every change through `onChange`.
@MainActor final class Updates: ObservableObject {
    @Published private(set) var state: UpdateState {
        didSet {
            guard state != oldValue else { return }
            store(oldValue)
            onChange?()
        }
    }

    let project: String?    // the project page from Info.plist; nil if it is missing or not a GitHub project page
    let running: Version?   // the version of this copy; nil if Info.plist does not hold a plain version
    var onChange: (() -> Void)?

    private var check: UpdateCheck?
    private var timer: Timer?

    init(project: String?, running: String?) {
        self.project = About.releasesPage(project: project) == nil ? nil : project
        self.running = running.flatMap(Version.init)
        state = UpdateState(enabled: Settings.checkForUpdates, disclosed: Settings.updateCheckDisclosed,
                            latest: Settings.latestVersion, lastAttempt: Settings.lastUpdateAttempt,
                            lastAnswer: Settings.lastUpdateAnswer)
    }

    /// A build without a project page, or without a version of its own, has no check, no switch and no signal.
    var canCheck: Bool { project != nil && running != nil }

    /// The newer version to tell the user about, if the app knows of one.
    var available: Version? { canCheck ? state.newer(than: running) : nil }

    /// The page that the update reminder and the menu line open: the README with the download button. Always this
    /// fixed address, never one from an answer.
    var downloadPage: URL? { About.readmePage(project: project) }

    /// Looks about a minute after launch and then once an hour whether a check is due.
    func startTimer() {
        guard canCheck, timer == nil else { return }
        let timer = Timer(fire: Date().addingTimeInterval(60), interval: 3_600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func checkIfDue(now: Date = Date()) {
        if automaticCheckIsAllowed(state, now: now) { checkNow() }
    }

    /// One check, at once. Also the action of the About window's button, which works with the switch off.
    func checkNow() {
        guard canCheck, !state.checking, let project, let check = UpdateCheck(project: project) else { return }
        check.onFinish = { [weak self] version in self?.finished(version) }
        self.check = check
        (state.checking, state.lastAttempt) = (true, Date())
        check.start()
    }

    func setEnabled(_ on: Bool) { state.enabled = on }

    /// The setup window was closed, so the user has seen the row about the check.
    func markDisclosed() {
        if canCheck { state.disclosed = true }
    }

    /// An answer sets the known version and its time. No answer changes neither, so a failed check hides nothing.
    private func finished(_ version: Version?) {
        check = nil
        var next = state
        next.checking = false
        if let version { (next.latest, next.lastAnswer) = (version, Date()) }
        state = next
    }

    /// Writes only what changed, so that a value the user never set stays unset.
    private func store(_ old: UpdateState) {
        if state.enabled != old.enabled { Settings.checkForUpdates = state.enabled }
        if state.disclosed != old.disclosed { Settings.updateCheckDisclosed = state.disclosed }
        if state.latest != old.latest { Settings.latestVersion = state.latest }
        if state.lastAttempt != old.lastAttempt { Settings.lastUpdateAttempt = state.lastAttempt }
        if state.lastAnswer != old.lastAnswer { Settings.lastUpdateAnswer = state.lastAnswer }
    }
}
