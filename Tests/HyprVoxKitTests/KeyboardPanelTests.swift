@testable import HyprVoxKit
import Foundation
import XCTest

final class KeyboardPanelTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 10_000)
    var live: ListeningState { ListeningState(active: true, length: .oneHour, startedAt: t0, endsAt: t0.addingTimeInterval(3600)) }

    // Sean 2026-12-31: screen lock or a tap that hides the keyboard lost the take; only his stop tap ends it.
    func recording(_ seq: Int) -> ListeningState { var s = live; s.recordingSeq = seq; return s }

    func testNewKeyboardPicksUpTheAppsOpenTakeAndTheStopTypesIt() {
        var panel = KeyboardPanel(phase: .ready)
        panel.refresh(state: recording(7), fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .listening(seq: 7, holding: false), "shown as listening, not Hold or tap")
        XCTAssertTrue(panel.adopted)
        XCTAssertNil(panel.micDown(at: t0), "a tap on the red stop never starts a second take")
        XCTAssertEqual(panel.micUp(at: t0.addingTimeInterval(0.1)), .stop)
        XCTAssertEqual(panel.phase, .transcribing(seq: 7))
        XCTAssertFalse(panel.sendsText)
    }

    func testPickedUpTakeSendsOnDone() {
        var panel = KeyboardPanel(phase: .ready)
        panel.refresh(state: recording(3), fullAccess: true, now: t0)
        XCTAssertEqual(panel.done(), .stop)
        XCTAssertTrue(panel.sendsText)
    }

    func testOwnClosedTakeIsNotPickedUpFromAStaleState() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 5)
        _ = panel.micUp(at: t0.addingTimeInterval(1))   // hold release: stop
        panel.finished(LinkResult(seq: 5, text: "hi", outcome: .typed, seconds: 1), state: recording(5), fullAccess: true, now: t0)
        panel.refresh(state: recording(5), fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .ready)
        var cancelled = KeyboardPanel(phase: .ready)
        cancelled.refresh(state: recording(9), fullAccess: true, now: t0)
        XCTAssertEqual(cancelled.cancel(state: recording(9), fullAccess: true, now: t0), .cancel)
        cancelled.refresh(state: recording(9), fullAccess: true, now: t0)
        XCTAssertEqual(cancelled.phase, .ready, "✕ is not undone by a state that has not caught up")
    }

    func testPickedUpTakeClosedElsewhereFollowsTheApp() {
        var panel = KeyboardPanel(phase: .ready)
        panel.refresh(state: recording(4), fullAccess: true, now: t0)
        panel.refresh(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .ready)
        XCTAssertFalse(panel.adopted)
    }

    func testOwnTakeIsNotDroppedBeforeTheAppTakesIt() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 2)
        _ = panel.micUp(at: t0.addingTimeInterval(0.1))
        panel.refresh(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .listening(seq: 2, holding: false))
    }

    func testNoPickUpWithoutFullAccessOrSession() {
        var panel = KeyboardPanel(phase: .ready)
        panel.refresh(state: recording(1), fullAccess: false, now: t0)
        XCTAssertEqual(panel.phase, .needsFullAccess)
        var off = ListeningState(); off.recordingSeq = 1
        panel.refresh(state: off, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .noSession)
    }

    // Owner 2027-01-01: a long take timed out in the keyboard and was "failed"; its text must still go in.
    func testLateTextIsTypedAfterTheWaitRanOut() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 8)
        _ = panel.micUp(at: t0.addingTimeInterval(1))
        panel.resultTimedOut(seq: 8, state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.lateSeq, 8)
        XCTAssertTrue(panel.takeLate(LinkResult(seq: 8, text: "long take", outcome: .typed, seconds: 300)))
        XCTAssertNil(panel.lateSeq)
        XCTAssertFalse(panel.takeLate(LinkResult(seq: 8, text: "again", outcome: .typed, seconds: 300)), "only once")
    }

    // Captain 129 2027-01-01: late text must not land in another field than the one the take began in.
    func testLateTextInAnotherFieldIsNotTyped() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 8)
        _ = panel.micUp(at: t0.addingTimeInterval(1))
        panel.resultTimedOut(seq: 8, state: live, fullAccess: true, now: t0)
        XCTAssertFalse(panel.takeLate(LinkResult(seq: 8, text: "long take", outcome: .typed, seconds: 300), sameField: false))
        XCTAssertEqual(panel.message, "Your text is in History and copied.")
        XCTAssertNil(panel.lateSeq)
    }

    func testLateTextDoesNotCutIntoANewerTake() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 8)
        _ = panel.micUp(at: t0.addingTimeInterval(1))
        panel.resultTimedOut(seq: 8, state: live, fullAccess: true, now: t0)
        _ = panel.micDown(at: t0); panel.started(seq: 9)
        XCTAssertFalse(panel.takeLate(LinkResult(seq: 8, text: "old", outcome: .typed, seconds: 300)))
    }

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
        XCTAssertEqual(panel.status, "Stop types · ↑ sends", "tap mode")
        panel.message = "Nothing heard"
        XCTAssertEqual(panel.status, "Stop types · ↑ sends", "a message never hides the recording hint")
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

    // k354 + Sean 2026-12-29 22:0x: only a start the app missed opens the app, at once and with no
    // message; a missed answer to the keyboard's show-time query changes nothing (pane switches).

    func testStartNotTakenOpensTheAppOnce() {
        var panel = KeyboardPanel(phase: .ready)
        _ = panel.micDown(at: t0); panel.started(seq: 3)
        XCTAssertEqual(panel.startNotTaken(state: live, fullAccess: true, now: t0), .openAppToStartSession)
        XCTAssertEqual(panel.phase, .noSession, "the app is gone though the shared state says on")
        XCTAssertNil(panel.message, "no 'tap again' message: the app opens by itself")
        XCTAssertNil(panel.startNotTaken(state: live, fullAccess: true, now: t0), "nothing open: no second open")
        panel.refresh(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.phase, .noSession, "same session: stays off")
        var restarted = live
        restarted.startedAt = t0.addingTimeInterval(30)
        panel.refresh(state: restarted, fullAccess: true, now: t0.addingTimeInterval(31))
        XCTAssertEqual(panel.phase, .ready, "the app wrote a new session")
    }

    func testReadyKeyboardStartsEvenIfTheAppAnsweredNothingYet() {
        var panel = KeyboardPanel(phase: .ready)
        panel.refresh(state: live, fullAccess: true, now: t0)
        XCTAssertEqual(panel.micDown(at: t0), .start(mode: .hold), "the tap's start asks the app; no jump first")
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
        XCTAssertEqual(panel.status, "Still writing it out. It goes in here when ready, and into History.")
        XCTAssertEqual(KeyboardPanel.resultTimeout(recordedSeconds: 60), 90)
        XCTAssertEqual(KeyboardPanel.resultTimeout(recordedSeconds: 300), 330, "a 5 minute take gets 5.5 minutes")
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
