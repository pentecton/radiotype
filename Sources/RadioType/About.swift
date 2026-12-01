// The About window: which build this is, where the latest release is, and which model file the app loads.
//
// The app never checks for updates. The links open in the browser; the app itself opens no connection.
// bundle.sh writes the commit and the project address into Info.plist.

import SwiftUI

private struct AboutView: View {
    let version: String, commit: String?, releases: URL?, copyright: String?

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
                Text("RadioType does not collect any data.\n"
                     + "It connects to the internet only when you click Download to get the speech model.\n"
                     + "It does not check for updates. To update it, download the new version.")
                    .multilineTextAlignment(.center)
                if let releases {   // not in a build with no REPO_URL
                    Button("See the latest release") { NSWorkspace.shared.open(releases) }.buttonStyle(.link)
                }
            }
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 7) {
                GridRow {
                    Text("Author").foregroundStyle(.secondary)
                    Button("pentecton.com") { NSWorkspace.shared.open(Settings.authorPage) }.buttonStyle(.link)
                }
                GridRow {   // the one model file the app loads; its page on Hugging Face shows the same SHA-256
                    Text("Speech model").foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Button(Settings.model.file) { NSWorkspace.shared.open(Settings.model.page) }.buttonStyle(.link)
                        Text("(\(Settings.model.size / 1_000_000) MB)").foregroundStyle(.secondary)
                    }
                }
                GridRow {
                    Text("Model SHA-256").foregroundStyle(.secondary)   // of the model file, not of the app
                    Text(Settings.model.sha256).font(.caption.monospaced()).textSelection(.enabled)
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
    private static let window = makeWindow(title: "", AboutView(
        version: info("CFBundleShortVersionString") ?? "", commit: info("RTSourceCommit"),
        releases: releasesPage(project: info("RTProjectURL")), copyright: info("NSHumanReadableCopyright")))

    static func show() {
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

    /// The latest-release page of a GitHub project. Only `https`, the host `github.com` and a plain
    /// `/owner/name` path give a link; any other address gives none.
    nonisolated static func releasesPage(project: String?) -> URL? {
        guard let project, var parts = URLComponents(string: project),
              parts.scheme == "https", parts.host == "github.com",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil,
              parts.path.range(of: #"^/[A-Za-z0-9-]+/[A-Za-z0-9_-][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
        else { return nil }
        parts.path += "/releases/latest"
        return parts.url
    }

    /// A value from Info.plist. Empty, or missing as in `swift test`, is nil.
    private static func info(_ key: String) -> String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else { return nil }
        return value
    }
}
