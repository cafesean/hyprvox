import HyprVoxKit
import SwiftUI
import UIKit

/// The HyprVox keyboard (IOS-04): a dictation panel in place of letter keys. It never touches
/// the microphone or the model; it asks the app through the App Group link (IOS-05) and types the
/// text it gets back with textDocumentProxy.insertText.
final class KeyboardViewController: UIInputViewController {
    private var model: KeyboardModel!
    private var host: UIHostingController<KeyboardPanelView>!

    override func viewDidLoad() {
        super.viewDidLoad()
        model = KeyboardModel(controller: self)
        host = UIHostingController(rootView: KeyboardPanelView(model: model))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        // IOS-09: compact, about half the old 286 pt (the system's globe strip sits below it).
        let height = view.heightAnchor.constraint(equalToConstant: KeyboardPanelView.Metrics.height)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height,
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.appeared()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        model.showsGlobe = needsInputModeSwitchKey
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        model.returnTitle = Self.returnTitle(textDocumentProxy.returnKeyType)
    }

    /// A keyboard cannot call UIApplication.shared; the app object is found up the responder chain.
    func openApp(_ url: URL) -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let app = current as? UIApplication {
                app.open(url, options: [:], completionHandler: nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    private static func returnTitle(_ type: UIReturnKeyType?) -> String {
        switch type {
        case .go: return "go"
        case .search, .google, .yahoo: return "search"
        case .send: return "send"
        case .done: return "done"
        case .next: return "next"
        default: return "return"
        }
    }
}

/// The panel's state, shared by the SwiftUI view and the link callbacks (main thread only).
@MainActor
final class KeyboardModel: ObservableObject {
    @Published private(set) var panel = KeyboardPanel() { didSet { writeProof() } }
    @Published private(set) var levels: [Float] = []
    @Published private(set) var sessionLabel = "No session"
    @Published private(set) var recent: [DictationEntry] = []
    @Published var showsHistory = false { didSet { writeProof() } }
    @Published var showsGlobe = true
    @Published var returnTitle = "return"
    /// When the open dictation started (the top line's ● m:ss).
    @Published private(set) var recordingSince: Date?
    /// Debug proof: element frames in the panel (see ProofFrames).
    var proofFrames: [String: CGRect] = [:] { didSet { writeProof() } }
    private var proofPending = false
    /// Sends asked of the host app (`DictationSignal.send`), for the simulator proof.
    private var sendsPosted = 0

    private weak var controller: KeyboardViewController?
    private let link = KeyboardLinkClient()
    private let history = HistoryStore()
    private var state = ListeningState()
    private var clock: Timer?
    private var messageTimer: Timer?
    /// Watches the open dictation: the app must take a start or stop in time, and send the text.
    private var answerTimer: Timer?
    /// The last dictation seq the app took (seen as recordingSeq in the shared state, or its levels).
    private var takenSeq: Int? { didSet { if takenSeq != nil, takenSeq == panel.recordingSeq { began.taken() } } }
    private var began = KeyboardPanel.BeganSignal()
    private var hostActive: NSObjectProtocol?
    /// Session probe: the app's answer (sessionOn) to the query sent when the keyboard shows.
    private var probeToken: DarwinNotifier.Token?
    private var probeID = 0

    init(controller: KeyboardViewController) {
        self.controller = controller
        link.onLevel { levels in
            DispatchQueue.main.async { [weak self] in self?.received(levels: levels) }
        }
        link.onResult { result in
            DispatchQueue.main.async { [weak self] in self?.received(result) }
        }
        link.onState { _ in
            DispatchQueue.main.async { [weak self] in self?.reloadState() }
        }
        link.onHistory {
            DispatchQueue.main.async { [weak self] in self?.reloadHistory() }
        }
        // Swiping back to the host app does not call viewWillAppear on a keyboard that was already
        // showing; the host becoming active does reach the extension.
        hostActive = NotificationCenter.default.addObserver(forName: .NSExtensionHostDidBecomeActive, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reloadState()
                self?.autoStartIfPending()
                self?.probeSession()
            }
        }
    }

    var fullAccess: Bool { controller?.hasFullAccess ?? false }
    var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }
    /// The text field the last take began in: late text goes only there (captain 129, 2027-01-01).
    private var takeField: UUID?

    func appeared() {
        reloadState()
        reloadHistory()
        autoStartIfPending()
        probeSession()
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadState() }
        }
    }

    // MARK: Gestures

    func micDown() { run(panel.micDown()) }
    func micUp() { run(panel.micUp()) }
    func done() { run(panel.done()) }
    func cancel() {
        if panel.isTranscribing { answerTimer?.invalidate(); levels = [] }
        endUntakenBegan()
        run(panel.cancel(state: state, fullAccess: fullAccess))
    }

    func insert(_ entry: DictationEntry) {
        guard let proxy else { return }
        proxy.insertText(Self.spaced(entry.text, after: proxy.documentContextBeforeInput))
        showsHistory = false
    }

    func space() { proxy?.insertText(" ") }
    func newline() { proxy?.insertText("\n") }
    func deleteBackward() { proxy?.deleteBackward() }

    private func run(_ action: KeyboardPanel.Action?) {
        guard let action else { return }
        do {
            switch action {
            case .openAppToStartSession:
                // Auto-return: ask which app this keyboard types in; HyprMux answers when in front, and HyprVox then
                // switches straight back to it after starting the session.
                AppGroup.defaults.set(Date(), forKey: SharedKey.pendingDictationAt)
                let answered = HostAnswer()
                var token: DarwinNotifier.Token?
                // Opens HyprVox once: on HyprMux's answer, or after the wait with no return app.
                let open: @MainActor () -> Void = { [weak self] in
                    guard !answered.opened else { return }
                    answered.opened = true
                    if let token { DarwinNotifier.shared.remove(token) }
                    let url = KeyboardLinkClient.startSessionURL(returnTo: answered.app)
                    if self?.controller?.openApp(url) != true {
                        self?.show("Open HyprVox and turn on the listening session")
                    }
                }
                token = DarwinNotifier.shared.observe(HostReturn.hyprmux) {
                    answered.app = "hyprmux"
                    DispatchQueue.main.async { MainActor.assumeIsolated { open() } }
                }
                DictationSignal.post(HostReturn.query)
                DispatchQueue.main.asyncAfter(deadline: .now() + HostReturn.waitSeconds) { MainActor.assumeIsolated { open() } }
            case .start(let mode):
                levels = []
                showsHistory = false
                // Tell HyprMux at the tap, before the app takes the start, so its speech stops first.
                DictationSignal.post(DictationSignal.began)
                began.posted()
                let seq = try link.requestStart(mode: mode)
                panel.started(seq: seq)
                takeField = proxy?.documentIdentifier
                recordingSince = Date()
                watchStart(seq: seq)
            case .stop:
                let seq = panel.recordingSeq
                let recorded = recordingSince.map { Date().timeIntervalSince($0) } ?? 0
                try link.requestStop()
                if let seq { watchStop(seq: seq, recorded: recorded) }
            case .cancel:
                answerTimer?.invalidate()
                try link.cancel()
                levels = []
            }
        } catch {
            endUntakenBegan()
            show(error.localizedDescription)
            panel.refresh(state: state, fullAccess: fullAccess)
        }
    }

    /// Back from the app that a mic tap opened: start listening at once, no second tap.
    private func autoStartIfPending() {
        // Only a keyboard on screen uses the flag: an old instance whose view is gone (no controller,
        // so no Full Access) also hears the host become active, and must not use it up.
        guard let view = controller?.view, view.window != nil, fullAccess else { return }
        let defaults = AppGroup.defaults
        guard let pending = defaults.object(forKey: SharedKey.pendingDictationAt) as? Date else { return }
        guard KeyboardPanel.shouldAutoStart(pendingAt: pending) else {
            defaults.removeObject(forKey: SharedKey.pendingDictationAt) // too old: forget it
            return
        }
        guard panel.phase == .ready else { return } // session not live yet: keep it for the next check
        defaults.removeObject(forKey: SharedKey.pendingDictationAt)
        NSLog("HyprVox keyboard: back from the app, listening at once")
        run(.start(mode: .toggle))
    }

    // MARK: Session probe

    /// The query renews the session clock in the app, and its answer refreshes the session label.
    /// A missing answer changes nothing: a pane switch in HyprMux shows the keyboard again, and a
    /// busy app can miss the wait while its session is fine (Sean 2026-12-29 22:0x: every such
    /// miss made the next tap open HyprVox). The mic tap's own start decides (startNotTaken).
    private func probeSession() {
        guard let view = controller?.view, view.window != nil, fullAccess, panel.phase == .ready else { return }
        probeID += 1
        let id = probeID
        let startedAt = state.startedAt
        let answer = HostAnswer()
        if let probeToken { DarwinNotifier.shared.remove(probeToken) }
        let answered: @MainActor () -> Void = { [weak self] in
            answer.opened = true
            guard let self else { return }
            self.state = ListeningState.load()
            self.panel.appAnswered(state: self.state, fullAccess: self.fullAccess)
            if self.panel.phase == .ready { self.sessionLabel = self.state.sessionLabel() }
        }
        probeToken = DarwinNotifier.shared.observe(DictationSignal.sessionOn) {
            DispatchQueue.main.async { MainActor.assumeIsolated { answered() } }
        }
        DictationSignal.post(DictationSignal.sessionQuery)
        DispatchQueue.main.asyncAfter(deadline: .now() + HostReturn.waitSeconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.probeID == id, !answer.opened else { return }
                self.state = ListeningState.load()
                guard self.state.isLive(), self.state.startedAt == startedAt else { return }
                NSLog("HyprVox keyboard: no answer to the session query; the mic tap decides")
            }
        }
    }

    // MARK: Answer watch

    /// The app writes recordingSeq when it takes the start. A suspended or killed app never does,
    /// though the shared state still says the session is on: without this the wave stays flat and
    /// the stop spins forever (Sean 2026-12-28 "keeps on spinning").
    private func watchStart(seq: Int) {
        answerTimer?.invalidate()
        answerTimer = Timer.scheduledTimer(withTimeInterval: KeyboardPanel.answerTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isRecording, self.panel.recordingSeq == seq else { return }
                self.state = ListeningState.load()
                if self.state.recordingSeq == seq { self.takenSeq = seq; return }
                guard self.takenSeq != seq else { return }
                try? self.link.cancel()
                NSLog("HyprVox keyboard: the app did not take the start; opening it to start a session")
                self.endUntakenBegan()
                self.levels = []
                self.sessionLabel = "No session"
                self.run(self.panel.startNotTaken(state: self.state, fullAccess: self.fullAccess))
            }
        }
    }

    /// After a stop the app clears recordingSeq at once, then sends the text when transcribed.
    private func watchStop(seq: Int, recorded: TimeInterval) {
        answerTimer?.invalidate()
        answerTimer = Timer.scheduledTimer(withTimeInterval: KeyboardPanel.answerTimeout, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isTranscribing, self.panel.recordingSeq == seq else { return }
                self.state = ListeningState.load()
                // Still recording this seq (stop not taken), or the start was never taken at all.
                if self.state.recordingSeq == seq || self.takenSeq != seq { return self.appDidNotAnswer() }
                let rest = KeyboardPanel.resultTimeout(recordedSeconds: recorded) - KeyboardPanel.answerTimeout
                self.answerTimer = Timer.scheduledTimer(withTimeInterval: rest, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.panel.resultTimedOut(seq: seq, state: self.state, fullAccess: self.fullAccess)
                        self.levels = []
                        if self.panel.message != nil { self.scheduleMessageClear() }
                    }
                }
            }
        }
    }

    /// Our began was never taken by the app: post ended so HyprMux turns its own listening back on.
    private func endUntakenBegan() {
        if began.dropped() { DictationSignal.post(DictationSignal.ended) }
    }

    private func appDidNotAnswer() {
        NSLog("HyprVox keyboard: the app did not answer; treating the session as off")
        endUntakenBegan()
        panel.appDidNotAnswer(state: state, fullAccess: fullAccess)
        levels = []
        sessionLabel = "No session"
        scheduleMessageClear()
    }

    // MARK: Link

    private func received(levels: [Float]) {
        guard panel.isRecording else { return }
        takenSeq = panel.recordingSeq
        self.levels = levels
    }

    private func received(_ result: LinkResult) {
        // A long take the keyboard stopped waiting for: its text still goes in (typed, never sent).
        if panel.recordingSeq == nil, panel.lateSeq == result.seq {
            let sameField = takeField == nil || proxy?.documentIdentifier == takeField
            if panel.takeLate(result, sameField: sameField), let proxy {
                proxy.insertText(Self.spaced(result.text, after: proxy.documentContextBeforeInput))
                try? link.acknowledge(result, outcome: .typed)
            }
            if panel.message != nil { scheduleMessageClear() }
            return
        }
        guard let seq = panel.recordingSeq, result.seq >= seq else { return }
        answerTimer?.invalidate()
        began.taken() // the app answered: it owns the began/ended pair
        var outcome = result.outcome
        if (outcome == .typed || outcome == .copiedOnly), !result.text.isEmpty {
            if let proxy {
                proxy.insertText(Self.spaced(result.text, after: proxy.documentContextBeforeInput))
                outcome = .typed
                // ✓ only: HyprMux sends its composer on this (other apps ignore it). The red stop
                // leaves the text in the field (Sean 2026-12-29).
                if panel.sendsText { DictationSignal.post(DictationSignal.send); sendsPosted += 1 }
            } else {
                UIPasteboard.general.string = result.text
                outcome = .copiedOnly
            }
            try? link.acknowledge(result, outcome: outcome)
        }
        panel.finished(result, state: state, fullAccess: fullAccess)
        levels = []
        if panel.message != nil { scheduleMessageClear() }
    }

    /// A space before the text when it follows a word.
    static func spaced(_ text: String, after before: String?) -> String {
        guard let last = before?.last, !last.isWhitespace, !text.hasPrefix(" ") else { return text }
        return " " + text
    }

    private func reloadState() {
        state = ListeningState.load()
        if let seq = state.recordingSeq { takenSeq = seq }
        sessionLabel = state.sessionLabel()
        panel.refresh(state: state, fullAccess: fullAccess)
        // A take picked up from the app (this keyboard did not start it): the clock starts at the pick-up.
        if panel.adopted, recordingSince == nil { recordingSince = Date() }
        if !panel.isRecording, !panel.isTranscribing { recordingSince = nil }
        if panel.phase == .noSession { sessionLabel = "No session" }
        if panel.message != nil { scheduleMessageClear() }
    }

    private func reloadHistory() {
        guard fullAccess else { recent = []; return }
        recent = Array(history.read().sorted { $0.date > $1.date }.filter { !$0.text.isEmpty }.prefix(3))
    }

    private func show(_ message: String) {
        panel.message = message
        scheduleMessageClear()
    }

    private func scheduleMessageClear() {
        messageTimer?.invalidate()
        messageTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.panel.message = nil }
        }
    }

    /// Debug only: the panel's state and element frames as JSON at the path the app stored
    /// (-proofKeyboardOut), for the simulator pixel proof and click-through.
    private func writeProof() {
        #if DEBUG
        guard !proofPending, let path = AppGroup.defaults.string(forKey: "proofKeyboardOut") else { return }
        proofPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.proofPending = false
            var frames: [String: [Double]] = [:]
            for (id, r) in self.proofFrames { frames[id] = [r.minX, r.minY, r.width, r.height].map { Double($0) } }
            let view = self.controller?.view
            let origin = view.map { $0.convert(CGPoint.zero, to: nil) } ?? .zero
            let body: [String: Any] = [
                "phase": String(describing: self.panel.phase), "recording": self.panel.isRecording,
                "micLabel": self.panel.isRecording ? "Stop and type" : "Dictate",
                "status": self.panel.status, "session": self.sessionLabel, "showsHistory": self.showsHistory,
                "showsGlobe": self.showsGlobe, "recent": self.recent.count, "levels": self.levels.count,
                "viewHeight": Double(view?.bounds.height ?? 0), "viewInWindow": [Double(origin.x), Double(origin.y)],
                "frames": frames, "sends": self.sendsPosted, "at": Date().timeIntervalSince1970,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: path))
            }
        }
        #endif
    }

    func handleInputModeList(from view: UIView, with event: UIEvent) {
        controller?.handleInputModeList(from: view, with: event)
    }
}

/// The host query's answer, written by the Darwin callback (main run loop) and read after the wait on main.
private final class HostAnswer: @unchecked Sendable {
    var app: String?
    var opened = false
}
