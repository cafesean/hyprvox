import Foundation

/// The keyboard panel's state and its mic gestures (IOS-04), kept free of UIKit so it is tested
/// on the Mac. The keyboard view renders `phase` and runs the returned actions.
///
/// Mic key: a short tap starts a dictation that stays open (tap mode: tap the red stop to type the
/// text into the field, ✓ to type it and send, ✕ to drop it); holding it past `holdThreshold` is
/// hold-to-talk (release types). Only ✓ sends (Sean 2026-12-29: the red stop "should just show the
/// transcribed text in the message text box ... the blue square checkbox, maybe that's where it auto-sends").
public struct KeyboardPanel: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// Session on, ready to record.
        case ready
        /// No listening session: a mic tap opens the app to start one.
        case noSession
        /// The keyboard has no Full Access, so it cannot reach the app's shared folder.
        case needsFullAccess
        /// A Notetaker recording holds the microphone.
        case notetakerRecording
        /// Recording; `holding` while the mic key is held (hold-to-talk).
        case listening(seq: Int, holding: Bool)
        /// Stop sent, waiting for the text.
        case transcribing(seq: Int)
    }

    public enum Action: Equatable, Sendable {
        case openAppToStartSession
        case start(mode: DictationMode)
        case stop
        case cancel
    }

    public static let holdThreshold: TimeInterval = 0.35

    public private(set) var phase: Phase
    /// Shown under the wave for a few seconds: "Nothing heard", an error, "Copied: ...".
    public var message: String?
    /// The startedAt of a session the app stopped answering for (suspended or killed by iOS while
    /// the shared state still says "on"). Until the app writes a new session, the keyboard treats
    /// it as no session, so a mic tap opens the app instead of waiting for an answer that never comes.
    private var silentSessionStart: Date?
    private var pressedAt: Date?
    private var pressStarted = false
    /// The open stop was ✓: after typing the text, ask the host app to send it (HyprMux sends its
    /// composer on `DictationSignal.send`). A red stop or a hold release only types.
    public private(set) var sendsText = false
    /// The open take this keyboard picked up from the app (shared state recordingSeq) instead of starting it:
    /// a new keyboard instance after the screen locked or the keyboard was hidden (Sean 2026-12-31: only his
    /// own stop tap ends a take; nothing he said is ever lost).
    public private(set) var adopted = false
    /// The last take this keyboard closed itself (stop, ✓, ✕, or given up): never picked up again from a
    /// shared state that has not caught up yet.
    private var closedSeq: Int?

    public init(phase: Phase = .ready) { self.phase = phase }

    /// After a mic tap opened the app to start a session, the keyboard starts listening by itself
    /// when it shows again within this time: the tap meant "dictate", so one tap is enough.
    public static let autoStartWindow: TimeInterval = 30

    public static func shouldAutoStart(pendingAt: Date?, now: Date = Date()) -> Bool {
        guard let pendingAt else { return false }
        let age = now.timeIntervalSince(pendingAt)
        return age >= 0 && age < autoStartWindow
    }

    /// The keyboard's own began signal (posted at the mic tap so HyprMux stops speaking first) must be
    /// matched by an ended when the app never takes that start: the app then posts neither, and
    /// HyprMux would keep its own listening off. Once the app takes the start, its ended covers it.
    public struct BeganSignal: Equatable, Sendable {
        public private(set) var open = false
        public init() {}
        /// The keyboard posted began.
        public mutating func posted() { open = true }
        /// The app took the start: its own began/ended pair covers ours.
        public mutating func taken() { open = false }
        /// The dictation was dropped (no answer, start failed, cancel): true = post ended now.
        public mutating func dropped() -> Bool {
            defer { open = false }
            return open
        }
    }

    /// How long the app has to take a start or a stop (it writes recordingSeq in the shared state).
    public static let answerTimeout: TimeInterval = 2.5

    /// How long the app has to send the text after a stop: a base plus half the recorded length.
    /// Owner 2027-01-01: a 3-5 minute take in ChatGPT "was trying to send, and then it failed": half the take was too
    /// short for a long take. Now the whole length of the take on top of the base.
    public static func resultTimeout(recordedSeconds: TimeInterval) -> TimeInterval {
        30 + max(0, recordedSeconds)
    }

    /// The resting phase, with a session the app stopped answering for counted as no session.
    public func resting(state: ListeningState, fullAccess: Bool, now: Date = Date()) -> Phase {
        let phase = Self.restingPhase(state: state, fullAccess: fullAccess, now: now)
        if phase == .ready, let silent = silentSessionStart, state.startedAt == silent { return .noSession }
        return phase
    }

    /// The phase when nothing is being recorded, from the shared state.
    public static func restingPhase(state: ListeningState, fullAccess: Bool, now: Date = Date()) -> Phase {
        if !fullAccess { return .needsFullAccess }
        if state.notetakerRecording { return .notetakerRecording }
        return state.isLive(at: now) ? .ready : .noSession
    }

    public var isRecording: Bool {
        if case .listening = phase { return true }
        return false
    }

    public var recordingSeq: Int? {
        switch phase {
        case .listening(let seq, _), .transcribing(let seq): return seq
        default: return nil
        }
    }

    /// The shared state changed (session on or off, Notetaker started). Never interrupts a dictation.
    public mutating func refresh(state: ListeningState, fullAccess: Bool, now: Date = Date()) {
        switch phase {
        case .listening(let seq, _):
            if !state.isLive(at: now) && state.recordingSeq == nil {
                // The session ended under us (length reached, mic lost); the app sends what it heard.
                closedSeq = seq
                adopted = false
                phase = resting(state: state, fullAccess: fullAccess, now: now)
                message = "The listening session ended"
            } else if adopted && state.recordingSeq != seq {
                // The take this keyboard picked up was closed or continued elsewhere: follow the app.
                closedSeq = seq
                adopted = false
                phase = resting(state: state, fullAccess: fullAccess, now: now)
                adoptOpenTake(state: state, fullAccess: fullAccess, now: now)
            }
        case .transcribing:
            break
        default:
            if let silent = silentSessionStart, state.startedAt != silent { silentSessionStart = nil }
            phase = resting(state: state, fullAccess: fullAccess, now: now)
            adoptOpenTake(state: state, fullAccess: fullAccess, now: now)
        }
    }

    /// The app is still recording a take this keyboard did not start (the keyboard was hidden or the screen
    /// locked, and iOS made a new keyboard): show it as listening, so the red stop types it and ✓ sends it.
    /// Before this, the new keyboard showed "Hold or tap", and the next tap started a new take over it.
    private mutating func adoptOpenTake(state: ListeningState, fullAccess: Bool, now: Date) {
        guard phase == .ready, let seq = state.recordingSeq, seq != closedSeq else { return }
        phase = .listening(seq: seq, holding: false)
        adopted = true
        sendsText = false
    }

    public var isTranscribing: Bool {
        if case .transcribing = phase { return true }
        return false
    }

    /// The app did not take the start or the stop in time: it is suspended or gone, though the
    /// shared state still says the session is on. Drop the dictation; the next mic tap opens the app.
    public mutating func appDidNotAnswer(state: ListeningState, fullAccess: Bool, now: Date = Date()) {
        if let seq = recordingSeq { closedSeq = seq }
        adopted = false
        silentSessionStart = state.startedAt ?? .distantPast
        phase = resting(state: state, fullAccess: fullAccess, now: now)
        message = "HyprVox stopped listening. Tap the mic to start it again."
    }

    /// The app did not take a mic tap's start in time: it is gone or suspended, though the shared
    /// state still says the session is on. Open the app now to start a session, with no message and
    /// no second tap (k354). Only a start the app missed decides this, never a missed answer to the
    /// query the keyboard sends when it shows: a pane switch in HyprMux shows the keyboard again,
    /// and a busy app can answer that late while its session is fine (Sean 2026-12-29 22:0x).
    public mutating func startNotTaken(state: ListeningState, fullAccess: Bool, now: Date = Date()) -> Action? {
        guard isRecording else { return nil }
        closedSeq = recordingSeq
        adopted = false
        silentSessionStart = state.startedAt ?? .distantPast
        phase = resting(state: state, fullAccess: fullAccess, now: now)
        message = nil
        return phase == .noSession ? .openAppToStartSession : nil
    }

    /// The app answered the session query after all (late): its session counts again.
    public mutating func appAnswered(state: ListeningState, fullAccess: Bool, now: Date = Date()) {
        guard silentSessionStart != nil, phase == .noSession else { return }
        silentSessionStart = nil
        phase = resting(state: state, fullAccess: fullAccess, now: now)
    }

    /// No text came back for this stop in time: stop waiting (a late result is ignored).
    public mutating func resultTimedOut(seq: Int, state: ListeningState, fullAccess: Bool, now: Date = Date()) {
        guard case .transcribing(let open) = phase, open == seq else { return }
        phase = resting(state: state, fullAccess: fullAccess, now: now)
        lateSeq = seq
        message = "Still writing it out. It goes in here when ready, and into History."
    }

    /// The take this keyboard stopped waiting for (result timed out): its text still goes in when it arrives.
    public private(set) var lateSeq: Int?

    /// A result for the take the keyboard gave up on. True = type it now (never send). A newer take in progress
    /// wins: the late text then stays in History (the app saves it). `sameField` false = the focus moved to another
    /// text field since the take began: the text is not typed there (it is copied and in History).
    public mutating func takeLate(_ result: LinkResult, sameField: Bool = true) -> Bool {
        guard let late = lateSeq, result.seq == late else { return false }
        lateSeq = nil
        guard !isRecording, !isTranscribing else { return false }
        switch result.outcome {
        case .typed, .copiedOnly:
            guard !result.text.isEmpty else { message = nil; return false }
            guard sameField else {
                message = "Your text is in History and copied."
                return false
            }
            message = nil
            return true
        case .nothingHeard: message = "Nothing heard"
        case .failed: message = result.error ?? "Could not turn that into text"
        }
        return false
    }

    // MARK: Mic key

    /// Finger down on the mic key.
    public mutating func micDown(at now: Date = Date()) -> Action? {
        pressedAt = now
        pressStarted = false
        switch phase {
        case .ready:
            pressStarted = true
            message = nil
            return .start(mode: .hold)
        case .noSession:
            return .openAppToStartSession
        default:
            return nil
        }
    }

    /// The link answered a start with its seq.
    public mutating func started(seq: Int) {
        sendsText = false
        adopted = false
        phase = .listening(seq: seq, holding: pressedAt != nil)
    }

    /// Finger up on the mic key.
    public mutating func micUp(at now: Date = Date()) -> Action? {
        defer { pressedAt = nil; pressStarted = false }
        guard case .listening(let seq, _) = phase else { return nil }
        let held = pressedAt.map { now.timeIntervalSince($0) } ?? 0
        if pressStarted && held < Self.holdThreshold {
            // A tap that started recording: stay open until the next tap or ✓.
            phase = .listening(seq: seq, holding: false)
            return nil
        }
        // Released after holding, or a second tap (the red stop): type it, never send.
        sendsText = false
        closedSeq = seq
        adopted = false
        phase = .transcribing(seq: seq)
        return .stop
    }

    /// ✓: stop, type and send.
    public mutating func done() -> Action? {
        guard case .listening(let seq, _) = phase else { return nil }
        sendsText = true
        closedSeq = seq
        adopted = false
        phase = .transcribing(seq: seq)
        return .stop
    }

    /// ✕: drop the recording, or stop waiting for its text (never leaves the keyboard stuck).
    public mutating func cancel(state: ListeningState, fullAccess: Bool, now: Date = Date()) -> Action? {
        if isTranscribing {
            phase = resting(state: state, fullAccess: fullAccess, now: now)
            return nil
        }
        guard isRecording else { return nil }
        closedSeq = recordingSeq
        adopted = false
        phase = resting(state: state, fullAccess: fullAccess, now: now)
        return .cancel
    }

    /// The text (or an error) for the open dictation arrived.
    public mutating func finished(_ result: LinkResult, state: ListeningState, fullAccess: Bool, now: Date = Date()) {
        phase = resting(state: state, fullAccess: fullAccess, now: now)
        switch result.outcome {
        case .typed, .copiedOnly: message = nil
        case .nothingHeard: message = "Nothing heard"
        case .failed: message = result.error ?? "Could not turn that into text"
        }
    }

    // MARK: Labels

    /// The centre label of the top bar.
    public var title: String {
        switch phase {
        case .ready: return "Hold or tap"
        case .noSession: return "Tap to start"
        case .needsFullAccess: return "Full Access needed"
        case .notetakerRecording: return "Notetaker is recording"
        case .listening: return "Listening"
        case .transcribing: return "Typing…"
        }
    }

    /// The compact keyboard's top-bar status (IOS-09): short enough for one line beside the
    /// session label. A message ("Nothing heard", an error) shows here while not recording.
    public var status: String {
        switch phase {
        case .listening(_, let holding): return holding ? "Release to type" : "Stop types · ↑ sends"
        case .transcribing: return "Typing…"
        default: break
        }
        if let message { return message }
        switch phase {
        case .ready: return "Tap or hold"
        case .noSession: return "Tap the mic to start"
        case .needsFullAccess: return "Allow Full Access in Settings"
        case .notetakerRecording: return "Notetaker is recording"
        case .listening, .transcribing: return ""
        }
    }

    /// The line under the mic when not recording.
    public var hint: String {
        if let message { return message }
        switch phase {
        case .ready: return "Tap to talk, tap again to type. Or hold."
        case .noSession: return "Opens HyprVox once to start a listening session"
        case .needsFullAccess: return "Settings > General > Keyboard > Keyboards > HyprVox > Allow Full Access"
        case .notetakerRecording: return "Stop the note in HyprVox to dictate"
        case .listening: return "Listening"
        case .transcribing: return "Typing…"
        }
    }
}
