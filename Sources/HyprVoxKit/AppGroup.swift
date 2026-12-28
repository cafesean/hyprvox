import Foundation

/// The App Group the iPhone app and its keyboard share (files and defaults). On the Mac, or when
/// the group is not available (tests, unsigned builds), it falls back to Application Support.
public enum AppGroup {
    public static let identifier = "group.com.cafesean.hyprvox"

    /// The shared container root.
    public static var containerURL: URL {
        #if os(iOS)
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
            return url
        }
        #endif
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("HyprVox", isDirectory: true)
    }

    /// The Mac's Application Support folder was CallScribe before the rename. Moves it to HyprVox
    /// once and leaves a CallScribe link to it, so paths saved before the rename (the last
    /// transcript, checked model files) still open. Does nothing when HyprVox already exists.
    public static func moveSupportFolderFromOldName(in support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) {
        let fm = FileManager.default
        let old = support.appendingPathComponent("CallScribe", isDirectory: true)
        let new = support.appendingPathComponent("HyprVox", isDirectory: true)
        guard !fm.fileExists(atPath: new.path),
              let type = try? fm.attributesOfItem(atPath: old.path)[.type] as? FileAttributeType,
              type == .typeDirectory
        else { return }
        do {
            try fm.moveItem(at: old, to: new)
            try fm.createSymbolicLink(at: old, withDestinationURL: new)
        } catch {
            NSLog("HyprVox: moving the CallScribe folder failed: \(error.localizedDescription)")
        }
    }

    /// Shared defaults (session state, active model, history keep-for days).
    public static var defaults: UserDefaults {
        #if os(iOS)
        return UserDefaults(suiteName: identifier) ?? .standard
        #else
        return .standard
        #endif
    }

    public static var models: URL { containerURL.appendingPathComponent("Models", isDirectory: true) }
    public static var link: URL { containerURL.appendingPathComponent("Link", isDirectory: true) }
    public static var history: URL { containerURL.appendingPathComponent("dictation-history.jsonl") }
}

/// Keys in the shared defaults. Each key has one writer, named here.
public enum SharedKey {
    /// Writer: the app (ModelStore). The id of the model transcriptions use.
    public static let activeModelID = "activeModelID"
    /// Writer: the app (Settings). Days of history kept; 0 = forever.
    public static let historyKeepDays = "historyKeepDays"
    /// Writer: the app (ListeningSession). JSON of ListeningState.
    public static let listeningState = "listeningState"
    /// Writer: the keyboard. When a mic tap opened the app to start a session: the keyboard starts
    /// listening by itself if it shows again soon after (KeyboardPanel.autoStartWindow).
    public static let pendingDictationAt = "pendingDictationAt"
}

public struct KitError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
