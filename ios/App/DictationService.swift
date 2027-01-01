import HyprVoxEngine
import HyprVoxKit
import Foundation
import UIKit

/// The app's side of a keyboard dictation (IOS-05): hears start, stop and cancel from the
/// keyboard, records through the listening session, transcribes with the active model, hands the
/// text back and writes the history entry with what the keyboard did with it. The single writer
/// of the link's levels.json and result.json, and of keyboard dictations in History.
@MainActor
final class DictationService {
    static let shared = DictationService()

    /// How long the keyboard has to say it typed the text before the app copies it instead.
    static let ackTimeout: TimeInterval = 4

    let models = ModelStore()
    let history = HistoryStore()
    private let link = AppLinkServer()
    private let session = ListeningSession.shared
    private let engine = TranscribeEngine.shared
    private var openSeq: Int?
    private var levels: [Float] = []
    private var pending: [Int: (entry: DictationEntry, timer: Timer)] = [:]
    private var activated = false

    private init() {}

    /// Old entry point; AppServices.start() is the one the app calls.
    func activate() { AppServices.shared.start() }

    /// Starts listening to the keyboard (once).
    func activateLink() {
        guard !activated else { return }
        activated = true
        link.onRequest { request in
            Task { @MainActor in DictationService.shared.handle(request) }
        }
        link.onAck { ack in
            Task { @MainActor in DictationService.shared.handle(ack) }
        }
        session.onLevel = { [weak self] level in self?.publish(level: level) }
        // The session ended under an open take: what was heard still becomes text (typed, or copied + History).
        session.onTakeCut = { [weak self] samples in
            guard let self, let seq = self.openSeq else { return }
            self.openSeq = nil
            Task { await self.transcribe(samples, seq: seq) }
        }
        // Load the model in the background so the first dictation does not wait for it.
        Task { try? await self.loadActiveModel() }
    }

    func handle(_ request: LinkRequest) {
        NSLog("HyprVox: keyboard \(request.command.rawValue) seq \(request.seq)")
        switch request.command {
        case .start:
            do {
                if AudioCoordinator.shared.notetakerRecording { throw KitError("Notetaker is recording") }
                // A take is still open (the keyboard that started it was hidden or the screen locked): keep
                // recording into it, never start over (Sean 2026-12-31: nothing he said is ever lost).
                if openSeq != nil, session.isRecording {
                    session.continueDictation(seq: request.seq)
                    openSeq = request.seq
                    return
                }
                try session.beginDictation(seq: request.seq)
                openSeq = request.seq
                levels = []
            } catch {
                finish(LinkResult(seq: request.seq, text: "", outcome: .failed, seconds: 0, error: error.localizedDescription), save: false)
            }
        case .stop:
            guard let seq = openSeq else {
                // No dictation open (the start was lost, or the app was relaunched): answer anyway,
                // so the keyboard never waits for text that will not come.
                finish(LinkResult(seq: request.seq, text: "", outcome: .failed, seconds: 0, error: "HyprVox was not recording. Tap the mic to try again."), save: false)
                return
            }
            openSeq = nil
            let samples = session.endDictation()
            Task { await self.transcribe(samples, seq: seq) }
        case .cancel:
            guard openSeq != nil else { return }
            openSeq = nil
            session.cancelDictation()
        }
    }

    /// The keyboard typed the text (or could only copy it): now it goes in History.
    func handle(_ ack: LinkAck) {
        guard let item = pending.removeValue(forKey: ack.seq) else { return }
        item.timer.invalidate()
        var entry = item.entry
        entry.outcome = ack.outcome
        save(entry)
    }

    /// The model file the next transcription uses (IOS-02: the picked model).
    func loadActiveModel() async throws {
        let entry = models.activeEntry
        let url = models.localURL(for: entry)
        guard FileManager.default.fileExists(atPath: url.path) else { throw KitError("\(entry.name) is not downloaded yet") }
        try await engine.load(modelAt: url)
    }

    private func transcribe(_ samples: [Float], seq: Int) async {
        let seconds = Double(samples.count) / TranscribeEngine.sampleRate
        // Owner 2027-01-01: nothing said is lost. A failed turn into text is tried once more; if it fails again the
        // audio is kept (TakeStore) and the keyboard and History say so.
        var lastError: Error?
        for attempt in 1...2 {
            do {
                try await loadActiveModel()
                let text = try await engine.text(samples).trimmingCharacters(in: .whitespacesAndNewlines)
                NSLog("HyprVox: dictation seq \(seq) done, \(text.count) characters (attempt \(attempt))")
                finish(LinkResult(seq: seq, text: text, outcome: text.isEmpty ? .nothingHeard : .typed, seconds: seconds), save: true)
                return
            } catch {
                lastError = error
                NSLog("HyprVox: dictation seq \(seq) failed (attempt \(attempt)): \(error.localizedDescription)")
            }
        }
        let kept = TakeStore.save(samples, seq: seq)
        let why = kept != nil
            ? "Couldn't turn it into text. The recording is kept in HyprVox History: tap Try again there."
            : (lastError?.localizedDescription ?? "Could not turn that into text")
        finish(LinkResult(seq: seq, text: "", outcome: .failed, seconds: seconds, error: why), save: true,
               take: kept?.lastPathComponent)
    }

    /// History's Try again on a kept take: makes its text, puts it on the clipboard and in the entry, and lets the
    /// recording go. Returns what went wrong, nil on success; the recording stays until its text is made.
    func retry(_ entry: DictationEntry) async -> String? {
        guard let name = entry.take, let samples = TakeStore.load(name) else { return "The recording is no longer there." }
        do {
            try await loadActiveModel()
            let text = try await engine.text(samples).trimmingCharacters(in: .whitespacesAndNewlines)
            // Captain 129 2027-01-01: no text heard is not a reason to let the recording go; it stays for another try.
            guard !text.isEmpty else { return "Nothing was heard in it. The recording is kept." }
            var done = entry
            done.text = text
            done.outcome = .copiedOnly
            done.take = nil
            try history.update(done)
            UIPasteboard.general.string = text
            TakeStore.remove(name)
            link.publishHistoryChanged()
            NSLog("HyprVox: kept take \(name) now has \(text.count) characters")
            return nil
        } catch {
            NSLog("HyprVox: kept take \(name) failed again: \(error.localizedDescription)")
            return "Still couldn't turn it into text. The recording is kept."
        }
    }

    private func finish(_ result: LinkResult, save: Bool, take: String? = nil) {
        do { try link.publish(result: result) } catch { NSLog("HyprVox: result publish failed: \(error.localizedDescription)") }
        guard save else { return }
        let entry = DictationEntry(date: result.date, text: result.text, seconds: result.seconds, outcome: result.outcome,
                                   take: take)
        guard result.outcome == .typed else { return self.save(entry) }
        // Wait for the keyboard to say it typed it; if it does not (keyboard gone), copy the text.
        let seq = result.seq
        let timer = Timer.scheduledTimer(withTimeInterval: Self.ackTimeout, repeats: false) { _ in
            MainActor.assumeIsolated { DictationService.shared.ackTimedOut(seq) }
        }
        pending[seq] = (entry, timer)
    }

    private func ackTimedOut(_ seq: Int) {
        guard var entry = pending.removeValue(forKey: seq)?.entry else { return }
        UIPasteboard.general.string = entry.text
        entry.outcome = .copiedOnly
        NSLog("HyprVox: keyboard did not type seq \(seq), copied instead")
        save(entry)
    }

    private func save(_ entry: DictationEntry) {
        do {
            try history.append(entry)
            link.publishHistoryChanged()
        } catch {
            NSLog("HyprVox: history append failed: \(error.localizedDescription)") // never the text
        }
    }

    private func publish(level: Float) {
        guard let seq = openSeq else { return }
        levels.append(level)
        if levels.count > 40 { levels.removeFirst(levels.count - 40) }
        try? link.publish(levels: LinkLevels(seq: seq, levels: levels))
    }
}
