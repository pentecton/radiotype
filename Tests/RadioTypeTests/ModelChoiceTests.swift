import XCTest
@testable import RadioType

/// Loading with a fallback, which files go, and what the person sees during a switch. No real model: the engines
/// and the files on disk are fakes.
final class ModelChoiceTests: XCTestCase {
    private final class FakeEngine: Transcriber, @unchecked Sendable {
        let engine: Engine
        init(_ engine: Engine) { self.engine = engine }
        func transcribe(_ samples: [Float], language: String) -> String? { engine.rawValue }
    }

    private let parakeet = Settings.parakeet, whisper = Settings.whisper

    /// Opens `candidates` with the given files on disk and the given failures; returns what came out.
    private func open(_ candidates: [Model], onDisk: Set<Engine>, failing: [Engine: Error] = [:])
        -> (engine: Engine?, state: ModelState, failed: [Engine], opened: [Engine]) {
        var opened: [Engine] = []
        let result = openFirstModel(candidates, isOnDisk: { onDisk.contains($0.engine) }, open: { model in
            opened.append(model.engine)
            if let error = failing[model.engine] { throw error }
            return FakeEngine(model.engine)
        })
        XCTAssertEqual((result.engine as? FakeEngine)?.engine, result.model?.engine)
        return (result.model?.engine, result.state, result.failed.map(\.engine), opened)
    }

    func testOpensChosenFirst() {
        let result = open([parakeet, whisper], onDisk: [.parakeet, .whisper])
        XCTAssertEqual(result.engine, .parakeet)
        XCTAssertEqual(result.state, .ready)
        XCTAssertEqual(result.failed, [])
        XCTAssertEqual(result.opened, [.parakeet])   // the other file is not read
    }

    func testFallsBackWhenChosenFails() {
        for error in [WhisperError.hashMismatch, .sizeMismatch, .loadFailed] {
            let result = open([parakeet, whisper], onDisk: [.parakeet, .whisper], failing: [.parakeet: error])
            XCTAssertEqual(result.engine, .whisper, "\(error)")
            XCTAssertEqual(result.state, .ready)
            XCTAssertEqual(result.failed, [.parakeet])
        }
    }

    func testFallsBackWhenChosenMissing() {
        let result = open([parakeet, whisper], onDisk: [.whisper])
        XCTAssertEqual(result.engine, .whisper)
        XCTAssertEqual(result.failed, [])
        XCTAssertEqual(result.opened, [.whisper])
    }

    func testNothingOnDisk() {
        let result = open([parakeet, whisper], onDisk: [])
        XCTAssertNil(result.engine)
        XCTAssertEqual(result.state, .missing)
        XCTAssertEqual(result.opened, [])
    }

    /// The state of the first failure is the one the setup window explains.
    func testAllFail() {
        let result = open([parakeet, whisper], onDisk: [.parakeet, .whisper],
                          failing: [.parakeet: WhisperError.loadFailed, .whisper: WhisperError.hashMismatch])
        XCTAssertNil(result.engine)
        XCTAssertEqual(result.state, .loadFailed)
        XCTAssertEqual(result.failed, [.parakeet, .whisper])
    }

    /// Once a model runs, the other model's file goes, whether it failed or was simply the old one.
    func testDeletesOtherOnlyAfterLoad() {
        XCTAssertEqual(filesToDelete(running: parakeet).map(\.engine), [.whisper])
        XCTAssertEqual(filesToDelete(running: whisper).map(\.engine), [.parakeet])
    }

    /// The running model's file is never deleted.
    func testFailedNewModelIsDeletedRunningIsKept() {
        for running in Settings.models {
            XCTAssertFalse(filesToDelete(running: running).contains { $0.engine == running.engine })
        }
    }

    /// While a new model downloads, verifies or loads, the running one still dictates.
    func testRunningEngineIsReadyDuringASwitch() {
        for loading in [ModelState.missing, .verifying(0.5), .loading, .invalid, .loadFailed] {
            XCTAssertEqual(effectiveModelState(running: true, loading: loading), .ready, "\(loading)")
            XCTAssertEqual(effectiveModelState(running: false, loading: loading), loading, "\(loading)")
            XCTAssertNil(blockReason(accessibility: true, microphone: true,
                                     model: effectiveModelState(running: true, loading: loading), secureInput: false))
        }
    }

    func testModelStatusTextUsesTotal() {
        XCTAssertEqual(modelStatusText(.missing, .downloading(received: 100_000_000, total: 668_757_119)),
                       "Downloading model… 100 of 668 MB")
        XCTAssertEqual(modelStatusText(.ready, .downloading(received: 0, total: 574_041_195)),
                       "Downloading model… 0 of 574 MB")
    }


    // MARK: - What a finished load does to the choice and the files

    /// A model opened: it is the choice, and the other file goes.
    func testLoadOutcomeWhenAModelOpens() {
        let opened = loadOutcome(running: nil, loaded: whisper, failed: [parakeet])   // a launch that fell back
        XCTAssertEqual(opened.chosen, .whisper)
        XCTAssertEqual(opened.delete.map(\.engine), [.parakeet])
        let switched = loadOutcome(running: whisper, loaded: parakeet, failed: [])   // a switch that worked
        XCTAssertEqual(switched.chosen, .parakeet)
        XCTAssertEqual(switched.delete.map(\.engine), [.whisper])
    }

    /// A switch whose new model did not open: the running one stays the choice, and only the new file goes.
    func testLoadOutcomeWhenASwitchFails() {
        let failed = loadOutcome(running: whisper, loaded: nil, failed: [parakeet])
        XCTAssertEqual(failed.chosen, .whisper)
        XCTAssertEqual(failed.delete.map(\.engine), [.parakeet])
    }

    /// Nothing runs and nothing opened: the choice stays, and no file goes (the setup window explains the failure).
    func testLoadOutcomeWhenNothingOpens() {
        let none = loadOutcome(running: nil, loaded: nil, failed: [parakeet, whisper])
        XCTAssertNil(none.chosen)
        XCTAssertEqual(none.delete.map(\.engine), [])
    }

    // MARK: - The setup window's Speech model step

    /// Clicking the running model's radio button during the offer does not tick the step and hide the choice.
    @MainActor func testRadioPickDoesNotEndTheChoice() {
        let state = SetupState()
        state.update(model: .ready, download: .idle, running: .whisper, downloading: nil)
        state.beginOffer()
        state.selected = .whisper   // the radio button
        XCTAssertFalse(state.modelDone)
        XCTAssertTrue(state.offer)
        state.selected = .parakeet
        XCTAssertFalse(state.modelDone)
    }

    /// When a load completes, the step shows the model that runs, ticked, whatever was selected meanwhile.
    @MainActor func testSelectionFollowsTheModelThatRuns() {
        let state = SetupState()
        state.update(model: .ready, download: .idle, running: .whisper, downloading: nil)
        state.select(.parakeet)
        state.update(model: .verifying(0.5), download: .idle, running: .whisper, downloading: nil)
        XCTAssertTrue(state.busy)   // the radio buttons are disabled now
        state.closed()               // Done during "Checking the model."
        XCTAssertEqual(state.selected, .parakeet)   // not reset while the load runs
        state.update(model: .ready, download: .idle, running: .parakeet, downloading: nil)
        XCTAssertEqual(state.selected, .parakeet)
        XCTAssertTrue(state.modelDone)

        // An interrupted switch at launch: Parakeet was chosen, Whisper loaded instead.
        let launch = SetupState()
        launch.select(.parakeet)
        launch.update(model: .ready, download: .idle, running: .whisper, downloading: nil)
        XCTAssertEqual(launch.selected, .whisper)
        XCTAssertTrue(launch.modelDone)
    }

    /// At launch the offer stands while Whisper loads; it ends once Parakeet runs, or on a menu pick.
    @MainActor func testOfferSurvivesTheLaunchLoad() {
        let state = SetupState()
        state.beginOffer()
        state.update(model: .ready, download: .idle, running: .whisper, downloading: nil)
        XCTAssertTrue(state.offer)
        XCTAssertEqual(state.selected, .parakeet)
        XCTAssertFalse(state.modelDone)
        state.update(model: .ready, download: .idle, running: .parakeet, downloading: nil)
        XCTAssertFalse(state.offer)
        XCTAssertTrue(state.modelDone)

        let picked = SetupState()
        picked.update(model: .ready, download: .idle, running: .whisper, downloading: nil)
        picked.beginOffer()
        picked.select(.whisper)
        XCTAssertFalse(picked.offer)
    }

    /// Closing ends the offer and a choice that was not downloaded.
    @MainActor func testClosingEndsTheChoice() {
        let state = SetupState()
        state.update(model: .ready, download: .idle, running: .whisper, downloading: nil)
        state.beginOffer()
        state.closed()
        XCTAssertFalse(state.offer)
        XCTAssertEqual(state.selected, .whisper)
        XCTAssertTrue(state.modelDone)
    }

    /// While a model downloads, a pick in the menu does not change what the window says is downloading.
    @MainActor func testMenuPickDuringADownloadIsIgnored() {
        let state = SetupState()
        state.select(.parakeet)
        state.update(model: .missing, download: .downloading(received: 1, total: 2), running: nil, downloading: .parakeet)
        state.select(.whisper)
        XCTAssertEqual(state.selected, .parakeet)
        XCTAssertEqual(state.sourceModel.engine, .parakeet)
    }
}
