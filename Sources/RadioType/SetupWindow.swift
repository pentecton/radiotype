import AVFoundation
import SwiftUI

/// What the setup window shows. The app sets the model values with `update`; the person sets `selected` with the
/// radio buttons. The Speech model step is done when a model runs and the person is not choosing one: picking the
/// running model's radio button does not end a choice, only a load, a close or the end of the offer does.
@MainActor final class SetupState: ObservableObject {
    @Published private(set) var model = ModelState.missing
    @Published private(set) var download = DownloadState.idle
    @Published private(set) var running: Engine?             // the model that runs; nil: none yet
    @Published private(set) var downloadingEngine: Engine?   // the model being downloaded
    @Published var selected = Engine.parakeet                // the model that Download fetches
    @Published private(set) var offer = false                // the one-time offer of Parakeet to a Whisper user
    @Published private(set) var choosing = false             // the step shows the models and Download

    var downloading: Bool { if case .downloading = download { true } else { false } }
    /// A model is being checked or loaded: the radio buttons wait.
    var busy: Bool {
        switch model {
        case .verifying, .loading: true
        default: false
        }
    }
    var modelDone: Bool { running != nil && !choosing && !downloading }
    /// The model whose address the window shows under the progress bar: the one that downloads.
    var sourceModel: Model { Settings.model(downloadingEngine ?? selected) }

    /// A load that completes ends the choice and selects the model that runs, except that the offer stands while
    /// Whisper loads at launch, and ends once Parakeet runs.
    func update(model: ModelState, download: DownloadState, running: Engine?, downloading: Engine?) {
        (self.model, self.download, downloadingEngine) = (model, download, downloading)
        guard running != self.running else { return }
        self.running = running
        guard let running, !(offer && running != .parakeet) else { return }
        (selected, choosing, offer) = (running, false, false)
    }

    /// A pick from the menu: the step shows the models with `engine` selected. It ends the offer. Ignored while a
    /// download runs, so the window keeps naming the file that downloads.
    func select(_ engine: Engine) {
        guard !downloading else { return }
        (selected, choosing, offer) = (engine, true, false)
    }

    func beginOffer() {
        (selected, choosing, offer) = (.parakeet, true, true)
    }

    /// Closing ends the offer and a choice that was not downloaded. A choice whose download or load still runs
    /// stays: its end selects the model that runs.
    func closed() {
        offer = false
        guard !downloading, !busy, let running else { return }
        (selected, choosing) = (running, false)
    }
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
    let modelPressed: () -> Void, controlPressed: (ControlStep) -> Void, done: () -> Void
    @State private var askedForControl = false   // see ControlStep

    /// The model that runs, once the step is done.
    private var runningModel: Model { Settings.model(state.running ?? state.selected) }
    private var status: String { modelStatusText(state.model, state.download) }

    /// The fraction on the progress bar. nil: the bar only shows that something is going on.
    private var fraction: Double? {
        if case .downloading(let received, let total) = state.download { return Double(received) / Double(total) }
        if case .verifying(let done) = state.model { return done }
        return nil
    }

    private var modelRow: (detail: String, button: String?) {
        if state.modelDone {   // the row's tick names the model
            return ("\(runningModel.name), \(runningModel.size / 1_000_000) MB, runs on this Mac.", nil)
        }
        switch (state.model, state.download) {
        case (_, .downloading): return ("Runs on this Mac.", "Cancel")
        case (.verifying, _), (.loading, _): return ("Checking the model.", nil)
        case (_, .failed): return ("Model download failed.", "Try Again")
        case (.invalid, _), (.loadFailed, _): return (status + ".", "Try Again")
        case (.missing, _), (.ready, _): return ("Runs on this Mac.", "Download")
        }
    }

    /// The two models, while the step is not done: name, summary and size, as in the Speech Model menu.
    private var modelChoice: some View {
        VStack(alignment: .leading, spacing: 6) {
            if state.offer { Text("New: a faster model for 25 European languages.").bold() }
            Picker("Speech model", selection: $state.selected) {
                ForEach(Settings.models, id: \.engine) { model in
                    Text("\(model.name): \(model.summary) · \(model.size / 1_000_000) MB").tag(model.engine)
                }
            }
            .pickerStyle(.radioGroup).labelsHidden()
            .disabled(state.downloading || state.busy)
        }
        .padding(.leading, 36)   // under the row's text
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
                let control = ControlStep(asked: askedForControl)
                Step(symbol: "accessibility", title: controlPermissionName(),
                     detail: "So the app can type the words for you.",
                     done: Permissions.accessibility, doneText: "Allowed", button: control.button) {
                    controlPressed(control)
                    askedForControl = true
                }
                Step(symbol: "cpu", title: "Speech model", detail: modelRow.detail,
                     done: state.modelDone, doneText: "\(runningModel.name) installed", button: modelRow.button,
                     action: modelPressed)
                if !state.modelDone { modelChoice }
                if fraction != nil || state.model == .loading {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: fraction)
                        Text(status)
                        if case .downloading = state.download {   // where the file comes from; verbatim, so never a link
                            Text(verbatim: "From " + state.sourceModel.download.absoluteString)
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
                        .disabled(!(Permissions.microphone && Permissions.accessibility && state.running != nil))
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
    var onDownload: ((Engine) -> Void)?
    var onCancelDownload: (() -> Void)?
    var onClose: (() -> Void)?   // each time the window closes, by Done or by its close button

    private let state = SetupState()
    private let updates: Updates
    private lazy var window: NSWindow = {
        let window = makeWindow(title: "RadioType", SetupView(
            state: state, updates: updates,
            modelPressed: { [weak self] in
                guard let self else { return }
                if self.state.downloading { self.onCancelDownload?() } else { self.onDownload?(self.state.selected) }
            },
            controlPressed: { [weak self] step in self?.controlPressed(step) },
            done: { [weak self] in self?.window.close() }))
        window.delegate = self
        return window
    }()

    init(updates: Updates) {
        self.updates = updates
    }

    private var controlWatch: Timer?   // while the system prompt for the control permission may be open

    func windowWillClose(_ notification: Notification) {
        stopWatchingControl()
        state.closed()
        onClose?()
    }

    func show() {
        window.level = .floating   // stays above System Settings while the user switches the permissions on
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The system prompt is a normal window, so the window steps down to the normal level while the prompt may
    /// be open: floating, it would cover the prompt. It floats again in front once the permission is on.
    private func controlPressed(_ step: ControlStep) {
        switch step {
        case .ask:
            window.level = .normal
            Permissions.promptAccessibility()
            watchControl()
        case .openSettings:
            stopWatchingControl()
            window.level = .floating
            NSWorkspace.shared.open(Settings.accessibilitySettings)
        }
    }

    private func watchControl() {
        guard controlWatch == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Permissions.accessibility else { return }
                self.stopWatchingControl()
                guard self.window.isVisible else { return }
                self.window.level = .floating
                NSApp.activate(ignoringOtherApps: true)
                self.window.makeKeyAndOrderFront(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        controlWatch = timer
    }

    private func stopWatchingControl() {
        controlWatch?.invalidate()
        controlWatch = nil
    }

    func update(model: ModelState, download: DownloadState, running: Engine?, downloading: Engine?) {
        state.update(model: model, download: download, running: running, downloading: downloading)
    }

    /// Selects `engine` in the Speech model step (see `SetupState.select`).
    func select(_ engine: Engine) {
        state.select(engine)
    }

    /// The one-time offer: Parakeet selected, a line that says why, and Download.
    func showOffer() {
        state.beginOffer()
        show()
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
