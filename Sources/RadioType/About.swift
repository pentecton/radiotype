// The About window: which build this is, where the latest release is, and which model file the app loads.
//
// The window also shows what the daily update check found (UpdateCheck.swift) and has the button that checks
// at once. The links open in the browser; this file itself opens no connection.
// bundle.sh writes the commit and the project address into Info.plist.

import SwiftUI

private struct AboutView: View {
    @ObservedObject var updates: Updates
    let version: String, commit: String?, releases: URL?, copyright: String?
    let model: Model   // the model that runs, or the chosen one before any runs

    /// What the app connects to. A fact about this copy as it is set now, so it follows the switch of the check.
    private var connections: String {
        if !updates.canCheck {
            return "It connects to the internet only when you click Download to get the speech model."
        }
        if updates.state.enabled {
            return "It connects to the internet for two things: the speech model, when you click Download,\n"
                + "and the number of the latest version, once a day."
        }
        return "It connects to the internet only when you click Download to get the speech model,\n"
            + "or Check Now to get the number of the latest version."
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 80, height: 80)
            VStack(spacing: 3) {
                Text("RadioType").font(.title2.weight(.semibold))
                // The commit next to the version, selectable, so it can be copied and found on GitHub.
                Text(About.versionLine(version: version, commit: commit))
                    .foregroundStyle(.secondary).textSelection(.enabled)
            }
            VStack(spacing: 6) {
                Text("RadioType does not collect any data.\n" + connections)
                    .multilineTextAlignment(.center)
                if updates.canCheck, let running = updates.running {   // not in a build with no REPO_URL
                    HStack(spacing: 8) {
                        Text(About.updateStatus(updates.state, running: running,
                                                lastAnswer: updates.state.lastAnswer.map(About.time)))
                        Button("Check Now") { updates.checkNow() }.disabled(updates.state.checking)
                    }
                    .padding(.top, 4)
                }
                if let releases {   // not in a build with no REPO_URL
                    Button("See the latest release") { NSWorkspace.shared.open(releases) }.buttonStyle(.link)
                }
                if updates.available != nil, Settings.installedByHomebrew {   // the command that updates such a copy
                    Text(verbatim: "brew upgrade radiotype").font(.callout.monospaced()).textSelection(.enabled)
                }
            }
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 7) {
                GridRow {
                    Text("Author").foregroundStyle(.secondary)
                    Button("pentecton.com") { NSWorkspace.shared.open(Settings.authorPage) }.buttonStyle(.link)
                }
                GridRow {   // the model file the app loads; its page on Hugging Face shows the same SHA-256
                    Text("Speech model").foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Button(model.file) { NSWorkspace.shared.open(model.page) }.buttonStyle(.link)
                        Text("(\(model.size / 1_000_000) MB)").foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text("Model SHA-256").foregroundStyle(.secondary)   // of the model file, not of the app
                    Text(model.sha256).font(.caption.monospaced()).textSelection(.enabled)
                }
                GridRow {
                    Text("Model by").foregroundStyle(.secondary)
                    Text(model.credit)
                }
            }
            .font(.callout)
            VStack(spacing: 2) {   // the notice that Apache 2.0 asks every copy to keep; NOTICE.txt holds it in full
                if let copyright { Text(copyright) }
                Text("Licensed under the Apache License 2.0.")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(EdgeInsets(top: 20, leading: 28, bottom: 24, trailing: 28))
        .fixedSize()
    }
}

@MainActor enum About {
    private static var window: NSWindow?
    private static var shownEngine: Engine?   // the model that the kept window shows

    private static let timeFormat: DateFormatter = {
        let format = DateFormatter()
        (format.dateStyle, format.timeStyle, format.doesRelativeDateFormatting) = (.medium, .short, true)
        return format
    }()

    static func show(updates: Updates, model: Model) {
        // The window is kept between showings; a switch of model makes a new one with the new model's rows.
        if shownEngine != model.engine { window?.close(); window = nil }
        let window = window ?? makeWindow(title: "", AboutView(
            updates: updates, version: info("CFBundleShortVersionString") ?? "", commit: info("RTSourceCommit"),
            releases: releasesPage(project: info("RTProjectURL")), copyright: info("NSHumanReadableCopyright"),
            model: model))
        (self.window, shownEngine) = (window, model.engine)
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// "Version 0.1.0 (c8b1680a1b2c)": the version and the commit that the app was built from (12 hex
    /// digits from bundle.sh, with "+changes" for uncommitted changes). Without a commit, only the version.
    nonisolated static func versionLine(version: String, commit: String?) -> String {
        guard let commit else { return "Version \(version)" }
        return "Version \(version) (\(commit))"
    }

    /// A time as the window shows it, such as "Today at 22:53".
    static func time(_ date: Date) -> String { timeFormat.string(from: date) }

    /// The window's line about updates. `lastAnswer` is the time of the last answer, as text.
    nonisolated static func updateStatus(_ state: UpdateState, running: Version, lastAnswer: String?) -> String {
        if state.checking { return "Checking…" }
        if let newer = state.newer(than: running) { return "Version \(newer) is available." }
        if state.lastAttemptFailed {
            return "The last check did not get an answer." + (lastAnswer.map { " Last answer: \($0)." } ?? "")
        }
        guard let lastAnswer else { return state.enabled ? "Not checked yet." : "The daily check is off." }
        return "This is the latest version. Last checked: \(lastAnswer)." + (state.enabled ? "" : " The daily check is off.")
    }

    /// The page of a GitHub project. Only `https`, the host `github.com` and a plain `/owner/name` path give a
    /// link; any other address gives none.
    nonisolated static func projectPage(project: String?) -> URL? {
        guard let project, let parts = URLComponents(string: project),
              parts.scheme == "https", parts.host == "github.com",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil,
              parts.path.range(of: #"^/[A-Za-z0-9-]+/[A-Za-z0-9_-][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
        else { return nil }
        return parts.url
    }

    /// The README on the project page, for the addresses that `projectPage` accepts. It starts with the download
    /// button of the latest release, so the update reminder and the menu line open it: easier for a person who
    /// does not know GitHub than the release page with its list of files. GitHub scrolls to `#readme`; without
    /// it, the page opens at the top.
    nonisolated static func readmePage(project: String?) -> URL? {
        guard let page = projectPage(project: project),
              var parts = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return nil }
        parts.fragment = "readme"
        return parts.url
    }

    /// The latest-release page of a GitHub project, for the addresses that `projectPage` accepts.
    nonisolated static func releasesPage(project: String?) -> URL? {
        projectPage(project: project)?.appendingPathComponent("releases/latest")
    }

    /// A value from Info.plist. Empty, or missing as in `swift test`, is nil.
    nonisolated static func info(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else { return nil }
        return value
    }
}
