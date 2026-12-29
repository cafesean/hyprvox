@testable import HyprVoxKit
import Foundation
import XCTest

final class KeyboardPanelTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 10_000)
    var live: ListeningState { ListeningState(active: true, length: .oneHour, startedAt: t0, endsAt: t0.addingTimeInterval(3600)) }

    func testTapStartsAndStaysOpenThenTapTypes() {
        var panel = KeyboardPanel(phase: .ready)
        XCTAssertEqual(panel.micDown(at: t0), .start(mode: .hold))
        panel.started(seq: 4)
        XCTAssertEqual(panel.micUp(at: t0.addingTimeInterval(0.1)), nil, "a short tap leaves it open")
        XCTAssertEqual(panel.phase, .listening(seq: 4, holding: false))
        XCTAssertEqual(panel.title, "Listening")
        XCTAssertNil(panel.micDown(at: t0.addingTimeInterval(3)))
        XCTAssertEqual(panel.micUp(at: t0.addingTimeInterval(3.1)), .stop, "the second tap types")
        XCTAssertEqual(panel.phase, .transcribing(seq: 4))
        XCTAssertEqual(panel.recordingSeq, 4)
    }

    func testHoldToTalkTypesOnRelease() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0)
        panel.started(seq: 1)
        XCTAssertEqual(panel.phase, .listening(seq: 1, holding: true))
        XCTAssertEqual(panel.micUp(at: t0.addingTimeInterval(2)), .stop)
        XCTAssertEqual(panel.phase, .transcribing(seq: 1))
    }

    func testDoneAndCancel() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 2); _ = panel.micUp(at: t0)
        XCTAssertEqual(panel.done(), .stop)
        XCTAssertNil(panel.done(), "✓ only while listening")

        var other = KeyboardPanel(phase: .ready)
        _ = other.micDown(at: t0); other.started(seq: 3); _ = other.micUp(at: t0)
        XCTAssertEqual(other.cancel(state: live, fullAccess: true, now: t0), .cancel)
        XCTAssertEqual(other.phase, .ready)
        XCTAssertNil(other.cancel(state: live, fullAccess: true))
    }

    /// Sean 2026-12-29: the red stop types into the field and does not send; ✓ types and sends.
    func testOnlyDoneSends() {
        var tap = KeyboardPanel(phase: .ready)
        _ = tap.micDown(at: t0); tap.started(seq: 1); _ = tap.micUp(at: t0.addingTimeInterval(0.1))
        _ = tap.micDown(at: t0.addingTimeInterval(2))
        XCTAssertEqual(tap.micUp(at: t0.addingTimeInterval(2.1)), .stop)
        XCTAssertFalse(tap.sendsText, "red stop: text into the box, no send")

        var hold = KeyboardPanel(phase: .ready)
        _ = hold.micDown(at: t0); hold.started(seq: 2)
        XCTAssertEqual(hold.micUp(at: t0.addingTimeInterval(2)), .stop)
        XCTAssertFalse(hold.sendsText, "hold release types only")

        var check = KeyboardPanel(phase: .ready)
        _ = check.micDown(at: t0); check.started(seq: 3); _ = check.micUp(at: t0.addingTimeInterval(0.1))
        XCTAssertEqual(check.done(), .stop)
        XCTAssertTrue(check.sendsText, "✓ sends")
        _ = check.micDown(at: t0.addingTimeInterval(5)); check.started(seq: 4)
        XCTAssertFalse(check.sendsText, "a new dictation starts without send")
    }

    func testNoSessionTapOpensTheApp() {
        var panel = KeyboardPanel(phase: KeyboardPanel.restingPhase(state: ListeningState(), fullAccess: true))
        XCTAssertEqual(panel.phase, .noSession)
        XCTAssertEqual(panel.micDown(at: t0), .openAppToStartSession)
        XCTAssertNil(panel.micUp(at: t0))
        panel.refresh(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .ready, "session on: taps record at once")
    }

    func testRestingPhases() {
        XCTAssertEqual(KeyboardPanel.restingPhase(state: live, fullAccess: false, now: t0), .needsFullAccess)
        var note = live
        note.notetakerRecording = true
        XCTAssertEqual(KeyboardPanel.restingPhase(state: note, fullAccess: true, now: t0), .notetakerRecording)
        var panel = KeyboardPanel(phase: .notetakerRecording)
        XCTAssertNil(panel.micDown(at: t0), "mic does nothing while a note records")
        XCTAssertEqual(panel.title, "Notetaker is recording")
        XCTAssertEqual(KeyboardPanel.restingPhase(state: live, fullAccess: true, now: t0.addingTimeInterval(3601)), .noSession, "past its length")
    }

    func testCompactStatus() {
        var panel = KeyboardPanel(phase: .ready)
        XCTAssertEqual(panel.status, "Tap or hold")
        _ = panel.micDown(at: t0); panel.started(seq: 9)
        XCTAssertEqual(panel.status, "Release to type", "held")
        _ = panel.micUp(at: t0.addingTimeInterval(0.1))
        XCTAssertEqual(panel.status, "Stop types · ✓ sends", "tap mode")
        panel.message = "Nothing heard"
        XCTAssertEqual(panel.status, "Stop types · ✓ sends", "a message never hides the recording hint")
        XCTAssertEqual(KeyboardPanel(phase: .noSession).status, "Tap the mic to start")
        XCTAssertEqual(KeyboardPanel(phase: .needsFullAccess).status, "Allow Full Access in Settings")
        var idle = KeyboardPanel(phase: .ready)
        idle.message = "Nothing heard"
        XCTAssertEqual(idle.status, "Nothing heard")
    }

    func testResultMessages() {
        var panel = KeyboardPanel(phase: .transcribing(seq: 5))
        panel.finished(LinkResult(seq: 5, text: "", outcome: .nothingHeard, seconds: 1), state: live, fullAccess: true)
        XCTAssertEqual(panel.message, "Nothing heard")
        XCTAssertEqual(panel.hint, "Nothing heard")
        panel = KeyboardPanel(phase: .transcribing(seq: 6))
        panel.finished(LinkResult(seq: 6, text: "", outcome: .failed, seconds: 0, error: "Notetaker is recording"), state: live, fullAccess: true)
        XCTAssertEqual(panel.message, "Notetaker is recording")
        panel = KeyboardPanel(phase: .transcribing(seq: 7))
        panel.finished(LinkResult(seq: 7, text: "hi", outcome: .typed, seconds: 1), state: ListeningState(), fullAccess: true)
        XCTAssertNil(panel.message)
        XCTAssertEqual(panel.phase, .noSession)
    }

    func testSessionEndingMidDictationDropsIt() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 8); _ = panel.micUp(at: t0)
        panel.refresh(state: ListeningState(), fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .noSession)
        XCTAssertEqual(panel.message, "The listening session ended")
        // A refresh while transcribing keeps waiting for the text.
        var busy = KeyboardPanel(phase: .transcribing(seq: 9))
        busy.refresh(state: ListeningState(), fullAccess: true, now: t0)
        XCTAssertEqual(busy.phase, .transcribing(seq: 9))
    }

    func testSessionLabel() {
        XCTAssertEqual(live.sessionLabel(at: t0.addingTimeInterval(2 * 60 + 5)), "Session 58 min")
        XCTAssertEqual(live.sessionLabel(at: t0), "Session 1 h")
        XCTAssertEqual(ListeningState(active: true, length: .always, startedAt: t0).sessionLabel(at: t0), "Session on")
        XCTAssertEqual(ListeningState().sessionLabel(at: t0), "No session")
        XCTAssertEqual(live.minutesLeft(at: t0.addingTimeInterval(3599)), 1)
    }

    // Sean 2026-12-28 "keeps on spinning": the app stopped answering (suspended or killed by iOS).

    func testAppDidNotAnswerTreatsSessionAsOffUntilANewSession() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 7)
        panel.appDidNotAnswer(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .noSession, "the shared state still says on, the app is gone")
        XCTAssertNotNil(panel.message)
        panel.refresh(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .noSession, "same session: stays off")
        XCTAssertEqual(panel.micDown(at: t0), .openAppToStartSession, "a mic tap opens the app")
        var restarted = live
        restarted.startedAt = t0.addingTimeInterval(30)
        panel.refresh(state: restarted, fullAccess: true, now: t0.addingTimeInterval(31))
        XCTAssertEqual(panel.phase, .ready, "the app wrote a new session")
    }

    // k354: the keyboard asks the app when it shows; no answer = the app is gone, the first tap opens it.

    func testAppSilentMakesTheFirstTapOpenTheApp() {
        var panel = KeyboardPanel(phase: .ready)
        panel.appSilent(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .noSession, "no answer to the query: the session is gone")
        XCTAssertNil(panel.message, "nothing failed for the user yet: no message")
        panel.refresh(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .noSession, "same session: stays off")
        XCTAssertEqual(panel.micDown(at: t0), .openAppToStartSession, "the first tap opens the app, no dead wait")
        var restarted = live
        restarted.startedAt = t0.addingTimeInterval(30)
        panel.refresh(state: restarted, fullAccess: true, now: t0.addingTimeInterval(31))
        XCTAssertEqual(panel.phase, .ready, "the app wrote a new session")
    }

    func testLateAnswerUndoesAppSilent() {
        var panel = KeyboardPanel(phase: .ready)
        panel.appSilent(state: live, fullAccess: true, now: t0)
        panel.appAnswered(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .ready, "the app answered late: its session counts")
        XCTAssertEqual(panel.micDown(at: t0), .start(mode: .hold))
    }

    func testAppSilentNeverTouchesAnOpenDictation() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 3)
        panel.appSilent(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .listening(seq: 3, holding: true), "the answer watch owns an open dictation")
    }

    func testRenewedOnQueryMovesTheEnd() {
        let later = t0.addingTimeInterval(50 * 60)
        XCTAssertEqual(live.renewed(at: later).endsAt, later.addingTimeInterval(3600))
        XCTAssertEqual(ListeningState(active: true, length: .always, startedAt: t0).renewed(at: later).endsAt, nil)
    }

    func testCancelWhileTranscribingStopsWaiting() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 5)
        XCTAssertEqual(panel.micUp(at: t0.addingTimeInterval(2)), .stop)
        XCTAssertTrue(panel.isTranscribing)
        XCTAssertNil(panel.cancel(state: live, fullAccess: true, now: t0), "nothing to send: the recording already stopped")
        XCTAssertEqual(panel.phase, .ready, "✕ never leaves the spinner up")
        XCTAssertNil(panel.recordingSeq, "a late result is ignored")
    }

    func testResultTimeoutEndsTheSpinnerOnlyForItsSeq() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 9)
        _ = panel.micUp(at: t0.addingTimeInterval(2))
        panel.resultTimedOut(seq: 8, state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .transcribing(seq: 9), "an older timer does nothing")
        panel.resultTimedOut(seq: 9, state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .ready)
        XCTAssertEqual(panel.status, "HyprVox did not send the text. Try again.")
        XCTAssertEqual(KeyboardPanel.resultTimeout(recordedSeconds: 60), 50)
    }

    // Owner 2026-12-28: "full of friction": a new session each time, a second tap after coming back.

    func testEachDictationRestartsTheSessionClock() {
        let started = live // one hour, from t0
        let later = t0.addingTimeInterval(50 * 60)
        XCTAssertEqual(started.renewed(at: later).endsAt, later.addingTimeInterval(3600), "ends an hour after the last use")
        XCTAssertEqual(started.renewed(at: t0).endsAt, started.endsAt, "never shortened")
        let always = ListeningState(active: true, length: .always, startedAt: t0, endsAt: nil)
        XCTAssertNil(always.renewed(at: later).endsAt)
        XCTAssertEqual(ListeningState().renewed(at: later), ListeningState(), "an off session stays off")
    }

    func testAutoStartOnlySoonAfterTheMicTapOpenedTheApp() {
        XCTAssertTrue(KeyboardPanel.shouldAutoStart(pendingAt: t0, now: t0.addingTimeInterval(8)))
        XCTAssertFalse(KeyboardPanel.shouldAutoStart(pendingAt: t0, now: t0.addingTimeInterval(31)))
        XCTAssertFalse(KeyboardPanel.shouldAutoStart(pendingAt: nil, now: t0))
        XCTAssertFalse(KeyboardPanel.shouldAutoStart(pendingAt: t0, now: t0.addingTimeInterval(-1)))
    }

    // x-release-captain-114 BACK on 291da0e: a began the app never took must get an ended.
    func testBeganTheAppNeverTookGetsAnEnded() {
        var signal = KeyboardPanel.BeganSignal()
        signal.posted()
        XCTAssertTrue(signal.dropped(), "no answer / start failed / cancel before the app took it: post ended")
        XCTAssertFalse(signal.dropped(), "only once")
        signal.posted()
        signal.taken()
        XCTAssertFalse(signal.dropped(), "the app took the start: its own ended covers it")
        var fresh = KeyboardPanel.BeganSignal()
        XCTAssertFalse(fresh.dropped(), "nothing posted: nothing to end")
    }
}
