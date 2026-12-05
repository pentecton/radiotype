import AVFoundation
import SwiftUI

/// What the setup window shows. The app sets both values; the view redraws itself.
@MainActor private final class SetupState: ObservableObject {
    @Published var model = ModelState.missing
    @Published var download = DownloadState.idle
}

/// One line of the setup window: a grey symbol of what the line is about, a title, a short explanation, and a
/// control at the right. The symbol never changes and is not a control: only `trailing` looks like something to click.
private struct Row<Trailing: View>: View {
    let symbol: String, title: String, detail: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title2).foregroundStyle(.secondary)
                .frame(width: 24)   // the same width in every row, so the titles line up
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).bold()
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)   // takes the free width, so the control sits at the right edge
            trailing()
        }
    }
}

/// A step of the setup: at the right either a button or, once the step is done, a green tick with `doneText`.
private struct Step: View {
    let symbol: String, title: String, detail: String, done: Bool, doneText: String, button: String?
    let action: () -> Void

    var body: some View {
        Row(symbol: symbol, title: title, detail: detail) {
            if done {
                Label(doneText, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if let button {
                Button(button, action: action)
            }
        }
    }
}

private struct SetupView: View {
    @ObservedObject var state: SetupState
    @ObservedObject var updates: Updates
    let modelPressed: () -> Void, done: () -> Void

    private var megabytes: String { "\(Settings.model.size / 1_000_000) MB, runs on this Mac." }
    private var status: String { modelStatusText(state.model, state.download) }

    /// The fraction on the progress bar. nil: the bar only shows that something is going on.
    private var fraction: Double? {
        if case .downloading(let received) = state.download { return Double(received) / Double(Settings.model.size) }
        if case .verifying(let done) = state.model { return done }
        return nil
    }

    private var modelRow: (detail: String, button: String?) {
        switch (state.model, state.download) {
        case (.ready, _): return (megabytes, nil)   // the row's tick says "Installed"
        case (_, .downloading): return (megabytes, "Cancel")
        case (.verifying, _), (.loading, _): return ("Checking the installed model.", nil)
        case (.invalid, _), (.loadFailed, _), (.missing, .failed): return (status + ".", "Try Again")
        case (.missing, _): return (megabytes, "Download")
        }
    }

    var body: some View {
        // macOS does not announce a permission change, so the window reads them again every second while it is open.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let microphone = AVCaptureDevice.authorizationStatus(for: .audio)
            VStack(alignment: .leading, spacing: 16) {
                Step(symbol: "mic", title: "Microphone", detail: "So the app can hear you while you dictate.",
                     done: microphone == .authorized, doneText: "Allowed",
                     button: microphone == .notDetermined ? "Allow…" : "Open Settings…") {
                    if microphone == .notDetermined {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in }   // the system prompt; the next tick shows the answer
                    } else {
                        NSWorkspace.shared.open(Settings.microphoneSettings)
                    }
                }
                // The system prompt puts the app into the permission's list; the Settings pane is where it is switched on.
                Step(symbol: "accessibility", title: controlPermissionName(),
                     detail: "So the app can type the words for you.",
                     done: Permissions.accessibility, doneText: "Allowed", button: "Open Settings…") {
                    Permissions.promptAccessibility()
                    NSWorkspace.shared.open(Settings.accessibilitySettings)
                }
                Step(symbol: "cpu", title: "Speech model", detail: modelRow.detail,
                     done: state.model == .ready, doneText: "Installed", button: modelRow.button, action: modelPressed)
                if fraction != nil || state.model == .loading {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: fraction)
                        Text(status)
                        if case .downloading = state.download {   // where the file comes from; verbatim, so never a link
                            Text(verbatim: "From " + Settings.model.download.absoluteString)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.leading, 36)   // under the row's text
                }
                if updates.canCheck {   // not a step: it has no "done", and Done does not wait for it
                    Row(symbol: "arrow.triangle.2.circlepath", title: "Updates",
                        detail: "Once a day, ask github.com for the latest version number.") {
                        Toggle("Check for updates once a day",
                               isOn: Binding(get: { updates.state.enabled }, set: { updates.setEnabled($0) }))
                            .toggleStyle(.checkbox).labelsHidden()
                    }
                }
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: Settings.triggerKey.symbol)   // a small keyboard key with the trigger's symbol
                        .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        .frame(width: 26, height: 22)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: .separatorColor)))
                        .accessibilityLabel(Settings.triggerKey.title)
                    Text("Hold \(Settings.triggerKey.title) to dictate.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Done", action: done).keyboardShortcut(.defaultAction)
                        .disabled(!(Permissions.microphone && Permissions.accessibility && state.model == .ready))
                }
            }
            .padding(24)
            .frame(width: 460)
        }
    }
}

/// The first-run window: Microphone, Accessibility and the speech model, each ticked off as soon as it is
/// done, and the switch of the daily update check. Main thread only. Closing it only hides it; the menu's
/// "Setup…" shows it again.
@MainActor final class SetupWindow: NSObject, NSWindowDelegate {
    var onDownload: (() -> Void)?
    var onCancelDownload: (() -> Void)?
    var onClose: (() -> Void)?   // each time the window closes, by Done or by its close button

    private let state = SetupState()
    private let updates: Updates
    private lazy var window: NSWindow = {
        let window = makeWindow(title: "RadioType", SetupView(
            state: state, updates: updates,
            modelPressed: { [weak self] in
                guard let self else { return }
                if case .downloading = self.state.download { self.onCancelDownload?() } else { self.onDownload?() }
            },
            done: { [weak self] in self?.window.close() }))
        window.delegate = self
        return window
    }()

    init(updates: Updates) {
        self.updates = updates
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    func show() {
        window.level = .floating   // stays above System Settings while the user switches the permissions on
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func update(model: ModelState, download: DownloadState) {
        (state.model, state.download) = (model, download)
    }
}

/// A titled, closable window that holds `content` and has its size. Closing it only hides it.
@MainActor func makeWindow(title: String, _ content: some View) -> NSWindow {
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
    let view = NSHostingView(rootView: content)
    window.contentView = view
    window.setContentSize(view.fittingSize)   // so that center() places a window of the final size
    window.title = title
    window.isReleasedWhenClosed = false
    return window
}
