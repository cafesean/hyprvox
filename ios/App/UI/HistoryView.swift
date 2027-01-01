import HyprVoxKit
import SwiftUI
import UIKit

/// History (IOS-06): every dictation, newest first. The copy icon copies, swipe deletes, search, Clear all.
@MainActor
final class HistoryModel: ObservableObject {
    @Published private(set) var entries: [DictationEntry] = []
    private let store: HistoryStore
    private var token: DarwinNotifier.Token?

    init(store: HistoryStore = HistoryStore()) {
        self.store = store
        // The app writes a new entry with each keyboard result; reload then.
        token = DarwinNotifier.shared.observe(LinkSignal.result.name) { [weak self] in
            Task { @MainActor in self?.reload() }
        }
        reload()
    }

    func reload() { entries = store.read() }

    /// Kept takes being turned into text now (Try again).
    @Published private(set) var retrying: Set<UUID> = []
    @Published var retryMessage: String?

    /// Try again on a kept take (owner 2027-01-01: nothing said is ever lost).
    func retry(_ entry: DictationEntry) {
        guard !retrying.contains(entry.id) else { return }
        retrying.insert(entry.id)
        Task {
            let problem = await DictationService.shared.retry(entry)
            retrying.remove(entry.id)
            retryMessage = problem
            reload()
        }
    }

    func rows(_ query: String) -> [DictationEntry] { HistoryList.rows(entries, query: query) }

    func delete(_ id: UUID) {
        try? store.delete(id)
        reload()
    }

    func clear() {
        try? store.clear()
        reload()
    }
}

struct HistoryView: View {
    @StateObject private var model = HistoryModel()
    @State private var query = ""
    @State private var confirmClear = false
    @State private var copied: UUID?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            let rows = model.rows(query)
            List {
                ForEach(rows) { entry in
                    HistoryRow(entry: entry, copied: copied == entry.id, retrying: model.retrying.contains(entry.id),
                               onRetry: { model.retry(entry) }) { copy(entry) }
                        .swipeActions(edge: .trailing) {
                            Button("Delete", role: .destructive) { model.delete(entry.id) }
                        }
                }
            }
            .listStyle(.insetGrouped)
            .listRowSpacing(HistoryRow.cardGap)
            .overlay {
                if model.entries.isEmpty {
                    ContentUnavailableView("No dictations yet", systemImage: "clock",
                                           description: Text("Everything you dictate with the HyprVox keyboard is kept here, on this iPhone only."))
                } else if rows.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, prompt: "Search")
            .refreshable { model.reload() }
            .navigationTitle("History")
            .toolbar {
                if !model.entries.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        // Red as mocked (destructive): the iOS 26 toolbar draws a destructive role in white.
                        Button(role: .destructive) { confirmClear = true } label: {
                            Text("Clear all").foregroundStyle(.red)
                        }
                    }
                }
            }
            .confirmationDialog("Clear all history?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear all \(model.entries.count) dictations", role: .destructive) { model.clear() }
            } message: {
                Text("This deletes every dictation on this iPhone. It cannot be undone.")
            }
            .recordingBanner()
            .retryAlert(model)
        }
        .onAppear { model.reload() }
        .onChange(of: phase) { _, now in if now == .active { model.reload() } }
    }

    private func copy(_ entry: DictationEntry) {
        UIPasteboard.general.string = entry.text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation { copied = entry.id }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { if copied == entry.id { copied = nil } }
        }
    }
}

/// A section title as the approved frames draw it: semibold, primary colour, not upper case.
extension View {
    /// What Try again on a kept take ran into (the recording stays).
    func retryAlert(_ model: HistoryModel) -> some View {
        alert(model.retryMessage ?? "", isPresented: Binding(get: { model.retryMessage != nil },
                                                             set: { if !$0 { model.retryMessage = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.headline).foregroundStyle(Color.primary).textCase(nil)
    }
}

struct HistoryRow: View {
    /// The approved frames draw each row as its own card, 8 px apart at 300 px wide (11 pt on the phone).
    static let cardGap: CGFloat = 11

    let entry: DictationEntry
    let copied: Bool
    /// A kept take (its text could not be made) shows Try again in place of Copy.
    var retrying: Bool = false
    var onRetry: (() -> Void)?
    /// Sean 2026-12-26: "we should just show a copy icon and then user taps it ... we don't need to move the entire block
    /// of text". The icon is always there in a fixed frame; a copy swaps it for a checkmark in place (no layout change).
    let onCopy: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(HistoryList.caption(entry))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("row.caption")
                Text(kept != nil ? "Couldn't turn it into text. The recording is kept." : entry.text.isEmpty ? "(nothing heard)" : entry.text)
                    .foregroundStyle(entry.text.isEmpty ? .secondary : .primary)
                    .lineLimit(4)
                    .accessibilityIdentifier("row.text")
            }
            Spacer(minLength: 8)
            if kept != nil, let onRetry {
                Button(action: onRetry) {
                    Group {
                        if retrying { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                    }
                    .font(.body)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 32, height: 32)
                }
                .buttonStyle(.borderless)
                .disabled(retrying)
                .accessibilityIdentifier("row.retry")
                .accessibilityLabel(retrying ? "Making text" : "Try again")
            } else {
                copyButton
            }
        }
        .contextMenu {
            if let kept { ShareLink("Share recording", item: TakeStore.url(kept)) }
        }
    }

    /// The kept recording of this entry, when its file is still there.
    private var kept: String? {
        guard let take = entry.take, TakeStore.exists(take) else { return nil }
        return take
    }

    private var copyButton: some View {
            Button(action: onCopy) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.body)
                    .foregroundStyle(copied ? Color.green : Color.secondary)
                    .frame(width: 32, height: 32)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.borderless)
            .disabled(entry.text.isEmpty)
            .accessibilityIdentifier("row.copy")
            .accessibilityLabel(copied ? "Copied" : "Copy")
    }
}
