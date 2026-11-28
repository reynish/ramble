import AppKit
import Foundation
import SwiftUI

public struct HistoryDashboardView: View {
    @Bindable public var coordinator: DictationCoordinator

    @State private var selectedEntryID: UUID?
    @State private var isContextExpanded: Bool = false
    @State private var showClearConfirmation: Bool = false
    @State private var copiedKind: CopiedKind?

    private enum CopiedKind {
        case refined
        case raw
    }

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    private var selectedEntry: DictationEntry? {
        if let id = selectedEntryID,
           let match = coordinator.historyEntries.first(where: { $0.id == id }) {
            return match
        }
        return coordinator.historyEntries.first
    }

    public var body: some View {
        VStack(spacing: 0) {
            metricsBar
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 12)

            searchAndFilterBar
                .padding(.horizontal, 18)
                .padding(.bottom, 12)

            Divider()

            HSplitView {
                entryListPane
                    .frame(minWidth: 280, idealWidth: 340, maxWidth: 440)

                inspectorPane
                    .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if selectedEntryID == nil {
                selectedEntryID = coordinator.historyEntries.first?.id
            }
        }
        .onChange(of: coordinator.historyEntries) { _, newEntries in
            if let currentID = selectedEntryID, newEntries.contains(where: { $0.id == currentID }) {
                return
            }
            selectedEntryID = newEntries.first?.id
        }
        .confirmationDialog(
            "Clear All Dictation History?",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All History", role: .destructive) {
                coordinator.clearAllHistory()
                selectedEntryID = nil
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all saved transcripts and vector embeddings from local history.")
        }
    }

    // MARK: - Metrics

    private var metricsBar: some View {
        HStack(spacing: 12) {
            MetricCard(
                title: "Total Dictations",
                value: coordinator.stats.totalEntries.formatted(),
                symbolName: "waveform.and.mic",
                tint: .blue
            )
            MetricCard(
                title: "Words Dictated",
                value: coordinator.stats.totalWords.formatted(),
                symbolName: "text.word.spacing",
                tint: .purple
            )
            MetricCard(
                title: "Est. Time Saved",
                value: formatMinutesSaved(coordinator.stats.estimatedMinutesSaved),
                symbolName: "clock.badge.checkmark",
                tint: .green
            )
        }
    }

    private func formatMinutesSaved(_ minutes: Double) -> String {
        if minutes <= 0 {
            return "0 min"
        }
        if minutes < 1.0 {
            let seconds = max(1, Int((minutes * 60).rounded()))
            return "\(seconds) sec"
        }
        let roundedMinutes = Int(minutes.rounded())
        if roundedMinutes >= 60 {
            let hours = roundedMinutes / 60
            let rem = roundedMinutes % 60
            return rem > 0 ? "\(hours)h \(rem)m" : "\(hours)h"
        }
        return "\(roundedMinutes) min"
    }

    // MARK: - Search & Filter

    private var searchAndFilterBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(
                        coordinator.searchMode == .semantic
                            ? "Search dictations by meaning (Turso / libSQL AI Vector)…"
                            : "Search dictations by exact keyword…",
                        text: $coordinator.searchQuery
                    )
                    .textFieldStyle(.plain)
                    .onSubmit {
                        coordinator.reloadHistory()
                    }
                    .onChange(of: coordinator.searchQuery) { _, _ in
                        coordinator.reloadHistory()
                    }

                    if !coordinator.searchQuery.isEmpty {
                        Button {
                            coordinator.searchQuery = ""
                            coordinator.reloadHistory()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.quaternary, lineWidth: 1)
                )

                Picker("Search Mode", selection: $coordinator.searchMode) {
                    ForEach(HistorySearchMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 185)
                .onChange(of: coordinator.searchMode) { _, _ in
                    coordinator.reloadHistory()
                }
                .help("AI Vector uses Turso/libSQL native 512-dim vector cosine search")

                Picker("App Filter", selection: $coordinator.selectedCategoryFilter) {
                    Text("All Apps").tag(AppCategory?.none)
                    Divider()
                    ForEach(AppCategory.allCases) { category in
                        Label(category.displayName, systemImage: category.symbolName)
                            .tag(Optional(category))
                    }
                }
                .labelsHidden()
                .frame(width: 175)
                .onChange(of: coordinator.selectedCategoryFilter) { _, _ in
                    coordinator.reloadHistory()
                }

                if !coordinator.historyEntries.isEmpty {
                    Button(role: .destructive) {
                        showClearConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .help("Clear all dictation history")
                }
            }

            if coordinator.searchMode == .semantic {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.caption2)
                        .foregroundStyle(.purple)
                    Text("Turso / libSQL native vector similarity search enabled (512-dim local embeddings)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - List Pane

    private var entryListPane: some View {
        Group {
            if coordinator.historyEntries.isEmpty {
                ContentUnavailableView(
                    coordinator.searchQuery.isEmpty ? "No Dictations Yet" : "No Matching Dictations",
                    systemImage: coordinator.searchQuery.isEmpty ? "mic.slash" : "magnifyingglass",
                    description: Text(
                        coordinator.searchQuery.isEmpty
                            ? "Hold your hotkey or click Start Dictation in the sidebar to record your first note."
                            : "Try switching between AI Vector and Keyword search or clearing your app filter."
                    )
                )
            } else {
                List(coordinator.historyEntries, selection: $selectedEntryID) { entry in
                    HistoryEntryRow(entry: entry)
                        .tag(entry.id)
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - Detail Inspector

    private var inspectorPane: some View {
        Group {
            if let entry = selectedEntry {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        detailHeader(for: entry)
                        refinedOutputCard(for: entry)
                        rawTranscriptCard(for: entry)
                        contextMetadataCard(for: entry)
                    }
                    .padding(20)
                }
                .background(Color(nsColor: .windowBackgroundColor))
            } else {
                ContentUnavailableView(
                    "Select a Dictation",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Choose an item from the list to inspect refined output, raw transcript, and captured app context.")
                )
            }
        }
    }

    private func detailHeader(for entry: DictationEntry) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.blue.opacity(0.12))
                    .frame(width: 40, height: 40)
                Image(systemName: entry.appCategory.symbolName)
                    .font(.title3)
                    .foregroundStyle(.blue)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(entry.appName ?? entry.appCategory.displayName)
                        .font(.headline)
                    if let score = entry.similarityScore {
                        Text("\(Int((score * 100).rounded()))% match")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.purple.opacity(0.14), in: Capsule())
                            .foregroundStyle(.purple)
                    }
                }
                Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 8) {
                Button {
                    coordinator.copyToClipboard(entry.refinedText)
                    markCopied(.refined)
                } label: {
                    Label(
                        copiedKind == .refined ? "Copied!" : "Copy Refined",
                        systemImage: copiedKind == .refined ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    coordinator.copyToClipboard(entry.rawTranscript)
                    markCopied(.raw)
                } label: {
                    Label(
                        copiedKind == .raw ? "Copied!" : "Copy Raw",
                        systemImage: copiedKind == .raw ? "checkmark" : "waveform"
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    coordinator.deleteHistoryEntry(id: entry.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Delete dictation entry")
            }
        }
    }

    private func refinedOutputCard(for entry: DictationEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Refined Output", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(entry.wordCount) words")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(entry.refinedText)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.quaternary, lineWidth: 1)
                )
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func rawTranscriptCard(for entry: DictationEntry) -> some View {
        let rawWords = entry.rawTranscript.split(whereSeparator: \.isWhitespace).count
        let delta = rawWords - entry.wordCount

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Raw Speech Transcript", systemImage: "mic")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if delta > 0 {
                    Text("\(delta) filler/extra words removed")
                        .font(.caption)
                        .foregroundStyle(.green)
                } else {
                    Text("\(rawWords) raw words")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(entry.rawTranscript)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.quaternary, lineWidth: 1)
                )
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func contextMetadataCard(for entry: DictationEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Application & Accessibility Context", systemImage: "macwindow.and.cursorarrow")
                .font(.subheadline.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                metadataRow("Application", entry.appName ?? "Unknown")
                metadataRow("Category", entry.appCategory.displayName)
                if let bundleID = entry.appBundleID, !bundleID.isEmpty {
                    metadataRow("Bundle ID", bundleID)
                }
                if let windowTitle = entry.windowTitle, !windowTitle.isEmpty {
                    metadataRow("Window Title", windowTitle)
                }
                metadataRow("AI Backend", "\(entry.backendName) (\(entry.modelName))")
                metadataRow("Duration", String(format: "%.1fs", entry.durationSeconds))
                if let score = entry.similarityScore {
                    metadataRow("Vector Similarity", String(format: "%.1f%%", score * 100))
                }
            }

            if let surrounding = entry.surroundingContext,
               !surrounding.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Divider()
                DisclosureGroup("Captured Surrounding Thread / Document Context", isExpanded: $isContextExpanded) {
                    Text(surrounding)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .padding(.top, 4)
                }
                .font(.callout.weight(.medium))
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func metadataRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(.caption.weight(.medium))
                .textSelection(.enabled)
        }
    }

    private func markCopied(_ kind: CopiedKind) {
        copiedKind = kind
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copiedKind == kind {
                copiedKind = nil
            }
        }
    }
}

private struct MetricCard: View {
    let title: String
    let value: String
    let symbolName: String
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(tint.opacity(0.14))
                    .frame(width: 36, height: 36)
                Image(systemName: symbolName)
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(.quaternary, lineWidth: 1)
        )
    }
}

private struct HistoryEntryRow: View {
    let entry: DictationEntry

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: entry.appCategory.symbolName)
                .font(.callout)
                .foregroundStyle(.blue)
                .frame(width: 22, height: 22)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.refinedText)
                    .font(.callout)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 6) {
                    Text(entry.appName ?? entry.appCategory.displayName)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)

                    Text(entry.createdAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Spacer()

                    if let score = entry.similarityScore {
                        Text("\(Int((score * 100).rounded()))% match")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.purple.opacity(0.14), in: Capsule())
                            .foregroundStyle(.purple)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}
