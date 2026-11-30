import AppKit
import Foundation
import SwiftUI

public struct HistoryDashboardView: View {
    @Bindable public var coordinator: DictationCoordinator
    public var onNavigateToRubrics: (() -> Void)?

    @State private var selectedEntryID: UUID?
    @State private var isPromptPreviewExpanded: Bool = false
    @State private var showClearConfirmation: Bool = false
    @State private var copiedKind: CopiedKind?
    @State private var isRerunning: Bool = false
    @State private var rerunPreviewText: String?
    @State private var rerunPreviewEntryID: UUID?
    @State private var rerunErrorMessage: String?
    @State private var rawMarkdownEntryIDs: Set<UUID> = []
    @State private var showRawRerunMarkdown: Bool = false

    private enum CopiedKind: Equatable {
        case refined
        case raw
        case context
        case rerun
    }

    public init(
        coordinator: DictationCoordinator,
        onNavigateToRubrics: (() -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.onNavigateToRubrics = onNavigateToRubrics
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
                    .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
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
        .onChange(of: selectedEntryID) { _, newID in
            if rerunPreviewEntryID != newID {
                rerunPreviewText = nil
                rerunPreviewEntryID = nil
                rerunErrorMessage = nil
            }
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
            Text("This removes all saved transcripts, evaluations, and vector embeddings from local history.")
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
            MetricCard(
                title: "Feedback Lessons",
                value: "\(coordinator.stats.activeFeedbackLessons) active",
                symbolName: "checklist.checked",
                tint: .orange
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
                            ? "Search runs, chat threads, or tasks by meaning…"
                            : "Search runs, apps, window titles, or thread text…",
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
                .frame(width: 170)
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
                .frame(width: 155)
                .onChange(of: coordinator.selectedCategoryFilter) { _, _ in
                    coordinator.reloadHistory()
                }

                Picker("Review Filter", selection: $coordinator.selectedReviewFilter) {
                    ForEach(HistoryReviewFilter.allCases) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
                .onChange(of: coordinator.selectedReviewFilter) { _, _ in
                    coordinator.reloadHistory()
                }

                if !coordinator.historyEntries.isEmpty || coordinator.selectedReviewFilter != .all {
                    Button(role: .destructive) {
                        showClearConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .disabled(coordinator.stats.totalEntries == 0)
                    .help("Clear all dictation history")
                }
            }

            HStack(spacing: 12) {
                if coordinator.searchMode == .semantic {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.caption2)
                            .foregroundStyle(.purple)
                        Text("Turso / libSQL 512-dim vector search over transcripts, tasks, and feedback")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if let onNavigateToRubrics {
                    Button {
                        onNavigateToRubrics()
                    } label: {
                        Label(
                            "\(coordinator.settings.evaluationRubrics.filter(\.isEnabled).count) Active Rubrics",
                            systemImage: "slider.horizontal.3"
                        )
                        .font(.caption)
                    }
                    .buttonStyle(.link)
                }
            }
        }
    }

    // MARK: - List Pane

    private var entryListPane: some View {
        Group {
            if coordinator.historyEntries.isEmpty {
                let isFiltered = !coordinator.searchQuery.isEmpty
                    || coordinator.selectedCategoryFilter != nil
                    || coordinator.selectedReviewFilter != .all
                ContentUnavailableView(
                    isFiltered ? "No Matching Runs" : "No Dictations Yet",
                    systemImage: isFiltered ? "line.3.horizontal.decrease.circle" : "mic.slash",
                    description: Text(
                        isFiltered
                            ? "Try clearing your search query, app category filter, or review status filter."
                            : "Hold your hotkey or click Start Dictation in the sidebar to record your first run."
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

                        if rerunPreviewEntryID == entry.id, let preview = rerunPreviewText {
                            rerunComparisonCard(for: entry, previewText: preview)
                        } else if let rerunErrorMessage {
                            Label(rerunErrorMessage, systemImage: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(.red)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }

                        refinedOutputCard(for: entry)
                        rawTranscriptCard(for: entry)
                        accessibilityAndTaskCard(for: entry)

                        RunEvaluationEditorCard(
                            entry: entry,
                            applicableRubrics: coordinator.settings.activeRubrics(for: entry.reconstructedContext()),
                            isRerunning: isRerunning,
                            onSave: { evaluation in
                                coordinator.saveEvaluation(evaluation, for: entry)
                            },
                            onSaveAndRerun: { evaluation in
                                coordinator.saveEvaluation(evaluation, for: entry)
                                triggerRerun(for: entry)
                            },
                            onDeleteEvaluation: {
                                coordinator.deleteEvaluation(for: entry.id)
                            },
                            onPromoteToProfile: { noteText in
                                coordinator.promoteFeedbackToProfileRule(noteText, for: entry)
                            },
                            onManageRubrics: onNavigateToRubrics
                        )
                        .id(entry.id)
                    }
                    .padding(20)
                }
                .background(Color(nsColor: .windowBackgroundColor))
            } else {
                ContentUnavailableView(
                    "Select a Dictation Run",
                    systemImage: "doc.text.magnifyingglass",
                    description: Text("Choose a run to inspect pulled Accessibility UI context, inferred user task, and add rubric feedback.")
                )
            }
        }
    }

    private func detailHeader(for entry: DictationEntry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.blue.opacity(0.12))
                    .frame(width: 40, height: 40)
                Image(systemName: entry.appCategory.symbolName)
                    .font(.title3)
                    .foregroundStyle(.blue)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(entry.appName ?? entry.appCategory.displayName)
                        .font(.headline)

                    if let evaluation = entry.evaluation {
                        EvaluationBadge(rating: evaluation.rating)
                    }

                    if let score = entry.similarityScore {
                        Text("\(Int((score * 100).rounded()))% match")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.purple.opacity(0.14), in: Capsule())
                            .foregroundStyle(.purple)
                    }
                }

                HStack(spacing: 6) {
                    Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let task = entry.inferredTask, !task.isEmpty {
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Label(task, systemImage: "scope")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.blue)
                            .lineLimit(1)
                    }
                }
            }

            Spacer()

            HStack(spacing: 8) {
                Button {
                    triggerRerun(for: entry)
                } label: {
                    if isRerunning && rerunPreviewEntryID == entry.id {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Re-running…")
                        }
                    } else {
                        Label("Re-run", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isRerunning)
                .help("Re-run AI cleanup on this transcript with current rubrics and saved feedback")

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

    private func rerunComparisonCard(for entry: DictationEntry, previewText: String) -> some View {
        let previewHasMarkdown = FormattedMarkdownView.containsMarkdownSyntax(previewText)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Updated Output with Current Rubrics & Feedback", systemImage: "wand.and.stars")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
                Spacer()
                if previewHasMarkdown {
                    Picker("Format", selection: $showRawRerunMarkdown) {
                        Text("Rendered").tag(false)
                        Text("Markdown").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(width: 132)
                }
                Button {
                    coordinator.copyToClipboard(previewText)
                    markCopied(.rerun)
                } label: {
                    Label(
                        copiedKind == .rerun ? "Copied!" : "Copy",
                        systemImage: copiedKind == .rerun ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("Replace Run Output") {
                    coordinator.applyUpdatedRefinement(previewText, to: entry)
                    rerunPreviewText = nil
                    rerunPreviewEntryID = nil
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.mini)

                Button {
                    rerunPreviewText = nil
                    rerunPreviewEntryID = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            Group {
                if !previewHasMarkdown {
                    Text(previewText)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if showRawRerunMarkdown {
                    Text(previewText)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    FormattedMarkdownView(markdown: previewText)
                }
            }
            .padding(10)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(14)
        .background(.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.green.opacity(0.30), lineWidth: 1)
        )
    }

    private func refinedOutputCard(for entry: DictationEntry) -> some View {
        let hasMarkdownFormatting = FormattedMarkdownView.containsMarkdownSyntax(entry.refinedText)
        let isShowingRaw = Binding<Bool>(
            get: { rawMarkdownEntryIDs.contains(entry.id) },
            set: { newValue in
                if newValue {
                    rawMarkdownEntryIDs.insert(entry.id)
                } else {
                    rawMarkdownEntryIDs.remove(entry.id)
                }
            }
        )
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Refined Output", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if entry.appliedFeedbackCount > 0 {
                    Label(
                        "\(entry.appliedFeedbackCount) feedback lesson\(entry.appliedFeedbackCount == 1 ? "" : "s") used",
                        systemImage: "brain.head.profile"
                    )
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.orange.opacity(0.14), in: Capsule())
                    .foregroundStyle(.orange)
                }
                if hasMarkdownFormatting {
                    Picker("Format", selection: isShowingRaw) {
                        Text("Rendered").tag(false)
                        Text("Markdown").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(width: 132)
                }
                Text("\(entry.wordCount) words")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Group {
                if !hasMarkdownFormatting {
                    Text(entry.refinedText)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if isShowingRaw.wrappedValue {
                    Text(entry.refinedText)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    FormattedMarkdownView(markdown: entry.refinedText)
                }
            }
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

    // MARK: - Rich Application, Task & Accessibility Context Card

    private func accessibilityAndTaskCard(for entry: DictationEntry) -> some View {
        let resolvedConversation = nonEmptyText(entry.conversationContext)
            ?? (nonEmptyText(entry.focusedFieldContext) == nil ? nonEmptyText(entry.surroundingContext) : nil)
        let resolvedFocusedDraft = nonEmptyText(entry.focusedFieldContext)
        let resolvedSelected = nonEmptyText(entry.selectedText)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Pulled Application & Accessibility UI Context", systemImage: "macwindow.and.cursorarrow")
                    .font(.subheadline.weight(.semibold))

                Spacer()

                if entry.accessibilityNodeCount > 0 {
                    Text("\(entry.accessibilityNodeCount) AX nodes scanned")
                        .font(.caption2.monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(.blue.opacity(0.12), in: Capsule())
                        .foregroundStyle(.blue)
                }

                if let copyable = nonEmptyText(entry.surroundingContext) ?? resolvedConversation ?? resolvedFocusedDraft {
                    Button {
                        coordinator.copyToClipboard(copyable)
                        markCopied(.context)
                    } label: {
                        Label(
                            copiedKind == .context ? "Copied!" : "Copy Context",
                            systemImage: copiedKind == .context ? "checkmark" : "doc.on.doc"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            if let task = nonEmptyText(entry.inferredTask) {
                HStack(spacing: 8) {
                    Image(systemName: "scope")
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Detected User Task")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(task)
                            .font(.callout.weight(.medium))
                            .textSelection(.enabled)
                    }
                    Spacer()
                }
                .padding(10)
                .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                metadataRow("Application", entry.appName ?? "Unknown")
                metadataRow("Category", entry.appCategory.displayName)
                if let bundleID = nonEmptyText(entry.appBundleID) {
                    metadataRow("Bundle ID", bundleID)
                }
                if let windowTitle = nonEmptyText(entry.windowTitle) {
                    metadataRow("Window / Channel", windowTitle)
                }
                if let docURL = nonEmptyText(entry.documentURL) {
                    metadataRow("Document / URL", docURL)
                }
                if entry.focusedElementRole != nil || entry.focusedElementLabel != nil {
                    let rolePart = nonEmptyText(entry.focusedElementRole) ?? "Element"
                    let labelPart = nonEmptyText(entry.focusedElementLabel).map { " · \"\($0)\"" } ?? ""
                    metadataRow("Focused UI Field", "\(rolePart)\(labelPart)")
                }
                if let profileName = nonEmptyText(entry.appliedProfileName) {
                    metadataRow("Writing Profile", profileName)
                }
                if !entry.appliedRubricNames.isEmpty {
                    metadataRow("Active Rubrics", entry.appliedRubricNames.joined(separator: ", "))
                }
                metadataRow("AI Backend", "\(entry.backendName) (\(entry.modelName)) · \(String(format: "%.1fs", entry.durationSeconds))")
            }

            if let selected = resolvedSelected {
                contextTextSection(
                    title: "Highlighted / Selected Text in App",
                    symbolName: "selection.pin.in.out",
                    content: selected,
                    maxHeight: 110
                )
            }

            if let draft = resolvedFocusedDraft {
                contextTextSection(
                    title: "Focused Input Field Draft (Around Cursor)",
                    symbolName: "character.cursor.ibeam",
                    content: draft,
                    maxHeight: 120
                )
            }

            if let conversation = resolvedConversation {
                let lineCount = conversation.components(separatedBy: .newlines).filter { !$0.isEmpty }.count
                contextTextSection(
                    title: "Pulled Messaging Thread / Nearby UI Elements (\(lineCount) lines)",
                    symbolName: "bubble.left.and.text.bubble.right",
                    content: conversation,
                    maxHeight: 200
                )
            }

            if resolvedSelected == nil && resolvedFocusedDraft == nil && resolvedConversation == nil {
                HStack(spacing: 8) {
                    Image(systemName: coordinator.accessibilityAuthorized ? "info.circle" : "exclamationmark.triangle.fill")
                        .foregroundStyle(coordinator.accessibilityAuthorized ? Color.secondary : Color.orange)
                    Text(
                        coordinator.accessibilityAuthorized
                            ? "No nearby chat thread or text field content was exposed by the target window during this run."
                            : "Accessibility permission was not active, so thread messages and input labels could not be read."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Spacer()

                    if !coordinator.accessibilityAuthorized {
                        Button("Grant Accessibility") {
                            coordinator.requestAccessibilityPermission()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                .padding(10)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }

            Divider()

            DisclosureGroup("Inspect Reconstructed AI Prompt Context", isExpanded: $isPromptPreviewExpanded) {
                let context = entry.reconstructedContext()
                let profile = coordinator.settings.profile(for: context)
                let rubrics = coordinator.settings.activeRubrics(for: context, rawTranscript: entry.rawTranscript)
                let prompts = PromptBuilder.buildPrompts(
                    rawTranscript: entry.rawTranscript,
                    context: context,
                    profile: profile,
                    rubrics: rubrics,
                    feedbackExamples: [],
                    additionalVocabulary: entry.appliedVocabulary
                )
                VStack(alignment: .leading, spacing: 8) {
                    Text("System Instructions & Rubrics")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        Text(prompts.systemPrompt)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(maxHeight: 140)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))

                    Text("User Payload (Context + Raw Transcript)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView {
                        Text(prompts.userPrompt)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(maxHeight: 150)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                }
                .padding(.top, 6)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func contextTextSection(
        title: String,
        symbolName: String,
        content: String,
        maxHeight: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(title, systemImage: symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(content.count) chars")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            ScrollView {
                Text(content)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(maxHeight: maxHeight)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.quaternary, lineWidth: 1)
            )
        }
    }

    private func metadataRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 125, alignment: .leading)
            Text(value)
                .font(.caption.weight(.medium))
                .textSelection(.enabled)
        }
    }

    private func nonEmptyText(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func triggerRerun(for entry: DictationEntry) {
        isRerunning = true
        rerunErrorMessage = nil
        rerunPreviewEntryID = entry.id

        Task {
            do {
                let updated = try await coordinator.previewRerunRefinement(for: entry)
                rerunPreviewText = updated
                rerunPreviewEntryID = entry.id
            } catch {
                rerunErrorMessage = error.localizedDescription
            }
            isRerunning = false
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

// MARK: - Per-Run Evaluation & Plain-Text Feedback Editor

private struct RunEvaluationEditorCard: View {
    let entry: DictationEntry
    let applicableRubrics: [EvaluationRubric]
    let isRerunning: Bool
    let onSave: (RunEvaluation) -> Void
    let onSaveAndRerun: (RunEvaluation) -> Void
    let onDeleteEvaluation: () -> Void
    let onPromoteToProfile: (String) -> Void
    let onManageRubrics: (() -> Void)?

    @State private var rating: EvaluationRating
    @State private var feedbackNotes: String
    @State private var correctedOutput: String
    @State private var showCorrectedEditor: Bool
    @State private var rubricGrades: [UUID: RubricGrade]
    @State private var applyToFutureRuns: Bool
    @State private var savedConfirmation: Bool = false
    @State private var promotedConfirmation: Bool = false

    init(
        entry: DictationEntry,
        applicableRubrics: [EvaluationRubric],
        isRerunning: Bool,
        onSave: @escaping (RunEvaluation) -> Void,
        onSaveAndRerun: @escaping (RunEvaluation) -> Void,
        onDeleteEvaluation: @escaping () -> Void,
        onPromoteToProfile: @escaping (String) -> Void,
        onManageRubrics: (() -> Void)?
    ) {
        self.entry = entry
        self.applicableRubrics = applicableRubrics
        self.isRerunning = isRerunning
        self.onSave = onSave
        self.onSaveAndRerun = onSaveAndRerun
        self.onDeleteEvaluation = onDeleteEvaluation
        self.onPromoteToProfile = onPromoteToProfile
        self.onManageRubrics = onManageRubrics

        let existing = entry.evaluation
        _rating = State(initialValue: existing?.rating ?? .good)
        _feedbackNotes = State(initialValue: existing?.feedbackNotes ?? "")
        let initialCorrected = existing?.correctedOutput ?? ""
        _correctedOutput = State(initialValue: initialCorrected)
        _showCorrectedEditor = State(initialValue: !initialCorrected.isEmpty)
        _applyToFutureRuns = State(initialValue: existing?.applyToFutureRuns ?? true)

        var map: [UUID: RubricGrade] = [:]
        for item in existing?.rubricGrades ?? [] {
            map[item.rubricID] = item.grade
        }
        _rubricGrades = State(initialValue: map)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Run Evaluation & Plain-Text Feedback", systemImage: "checklist.checked")
                        .font(.subheadline.weight(.semibold))
                    Text("Score rubrics and describe what was good or bad. Feedback is vector-indexed to tune future runs in similar apps and tasks.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if entry.evaluation != nil {
                    Text(entry.evaluation?.applyToFutureRuns == true ? "Active in Tuning Memory" : "Saved (Paused)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.green.opacity(0.14), in: Capsule())
                        .foregroundStyle(.green)
                }
            }

            // Overall rating buttons
            HStack(spacing: 8) {
                Text("Overall Run Quality:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ForEach(EvaluationRating.allCases) { option in
                    let isSelected = rating == option
                    Button {
                        rating = option
                    } label: {
                        Label(option.displayName, systemImage: option.symbolName)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.plain)
                    .background(
                        isSelected ? ratingColor(option).opacity(0.18) : Color(nsColor: .controlBackgroundColor),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(isSelected ? ratingColor(option) : Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                    .foregroundStyle(isSelected ? ratingColor(option) : Color.primary)
                }

                Spacer()

                if let onManageRubrics {
                    Button("Edit Rubrics…") {
                        onManageRubrics()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            // Applicable Rubrics Scorecard
            if !applicableRubrics.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Rubric Scorecard (optional — click to grade)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    VStack(spacing: 6) {
                        ForEach(applicableRubrics) { rubric in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(rubric.name)
                                        .font(.caption.weight(.medium))
                                    Text(rubric.criteria)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                HStack(spacing: 4) {
                                    ForEach(RubricGrade.allCases) { gradeOption in
                                        let active = rubricGrades[rubric.id] == gradeOption
                                        Button {
                                            if active {
                                                rubricGrades.removeValue(forKey: rubric.id)
                                            } else {
                                                rubricGrades[rubric.id] = gradeOption
                                            }
                                        } label: {
                                            Label(gradeOption.displayName, systemImage: gradeOption.symbolName)
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                        }
                                        .buttonStyle(.plain)
                                        .background(
                                            active ? gradeColor(gradeOption).opacity(0.18) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 5)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5)
                                                .strokeBorder(
                                                    active ? gradeColor(gradeOption) : Color.secondary.opacity(0.22),
                                                    lineWidth: 1
                                                )
                                        )
                                        .foregroundStyle(active ? gradeColor(gradeOption) : Color.secondary)
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(nsColor: .textBackgroundColor).opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }

            // Plain-text feedback editor
            VStack(alignment: .leading, spacing: 5) {
                Text("Plain-Text Feedback (what was good, what was bad, and how future runs should behave)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $feedbackNotes)
                        .font(.callout)
                        .frame(height: 82)
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(.quaternary, lineWidth: 1)
                        )

                    if feedbackNotes.isEmpty {
                        Text("e.g. Good: got teammate names from Slack context. Bad: added a formal greeting and sign-off—keep chat replies casual and direct.")
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 13)
                            .allowsHitTesting(false)
                    }
                }
            }

            // Optional Ideal Output correction
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Button {
                        showCorrectedEditor.toggle()
                    } label: {
                        Label(
                            showCorrectedEditor ? "Hide Ideal Output Example" : "Provide Ideal / Corrected Output (Optional)",
                            systemImage: showCorrectedEditor ? "chevron.down" : "pencil.and.outline"
                        )
                        .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.link)

                    Spacer()

                    if showCorrectedEditor && correctedOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Prefill from Current Output") {
                            correctedOutput = entry.refinedText
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }

                if showCorrectedEditor {
                    TextEditor(text: $correctedOutput)
                        .font(.callout)
                        .frame(height: 68)
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(.quaternary, lineWidth: 1)
                        )
                }
            }

            Divider()

            HStack(spacing: 10) {
                Toggle("Use feedback to tune future runs", isOn: $applyToFutureRuns)
                    .font(.caption)

                Spacer()

                if entry.evaluation != nil {
                    Button("Remove", role: .destructive) {
                        onDeleteEvaluation()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if !feedbackNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        onPromoteToProfile(feedbackNotes)
                        promotedConfirmation = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            promotedConfirmation = false
                        }
                    } label: {
                        Label(
                            promotedConfirmation ? "Added to Profile!" : "Add to App Style Profile",
                            systemImage: promotedConfirmation ? "checkmark" : "plus.rectangle.on.folder"
                        )
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Append this feedback note directly to the matching App Writing Profile's style instruction")
                }

                Button {
                    let built = buildEvaluation()
                    onSaveAndRerun(built)
                } label: {
                    Label("Save & Re-run", systemImage: "wand.and.stars")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isRerunning)
                .help("Save this evaluation and immediately re-run AI cleanup on this transcript to test the improvement")

                Button {
                    let built = buildEvaluation()
                    onSave(built)
                    savedConfirmation = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.8))
                        savedConfirmation = false
                    }
                } label: {
                    Label(
                        savedConfirmation ? "Saved!" : "Save Feedback",
                        systemImage: savedConfirmation ? "checkmark" : "tray.and.arrow.down.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func buildEvaluation() -> RunEvaluation {
        var orderedGrades: [RubricEvaluationItem] = []
        for rubric in applicableRubrics {
            if let grade = rubricGrades[rubric.id] {
                orderedGrades.append(
                    RubricEvaluationItem(
                        rubricID: rubric.id,
                        rubricName: rubric.name,
                        grade: grade
                    )
                )
            }
        }
        // Preserve any grades from rubrics that may now be disabled/out-of-scope
        for existing in entry.evaluation?.rubricGrades ?? [] where !orderedGrades.contains(where: { $0.rubricID == existing.rubricID }) {
            if let grade = rubricGrades[existing.rubricID] {
                orderedGrades.append(
                    RubricEvaluationItem(
                        rubricID: existing.rubricID,
                        rubricName: existing.rubricName,
                        grade: grade
                    )
                )
            }
        }

        let trimmedCorrected = correctedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        return RunEvaluation(
            id: entry.evaluation?.id ?? UUID(),
            entryID: entry.id,
            createdAt: entry.evaluation?.createdAt ?? Date(),
            updatedAt: Date(),
            rating: rating,
            feedbackNotes: feedbackNotes.trimmingCharacters(in: .whitespacesAndNewlines),
            correctedOutput: trimmedCorrected.isEmpty ? nil : trimmedCorrected,
            rubricGrades: orderedGrades,
            applyToFutureRuns: applyToFutureRuns
        )
    }

    private func ratingColor(_ rating: EvaluationRating) -> Color {
        switch rating {
        case .good: return .green
        case .mixed: return .orange
        case .bad: return .red
        }
    }

    private func gradeColor(_ grade: RubricGrade) -> Color {
        switch grade {
        case .pass: return .green
        case .partial: return .orange
        case .fail: return .red
        }
    }
}

private struct EvaluationBadge: View {
    let rating: EvaluationRating

    private var color: Color {
        switch rating {
        case .good: return .green
        case .mixed: return .orange
        case .bad: return .red
        }
    }

    var body: some View {
        Label(rating.displayName, systemImage: rating.symbolName)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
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

                if let task = entry.inferredTask, !task.isEmpty {
                    Text(task)
                        .font(.caption2)
                        .foregroundStyle(.blue.opacity(0.85))
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    Text(entry.appName ?? entry.appCategory.displayName)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if entry.hasCapturedAccessibilityDetails {
                        Image(systemName: "macwindow.and.cursorarrow")
                            .font(.caption2)
                            .foregroundStyle(.teal)
                            .help("Captured Accessibility UI context")
                    }

                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)

                    Text(entry.createdAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Spacer()

                    if let eval = entry.evaluation {
                        Image(systemName: eval.rating.symbolName)
                            .font(.caption2)
                            .foregroundStyle(
                                eval.rating == .good
                                    ? .green
                                    : (eval.rating == .mixed ? .orange : .red)
                            )
                            .help("Evaluated: \(eval.rating.displayName)")
                    }

                    if let score = entry.similarityScore {
                        Text("\(Int((score * 100).rounded()))%")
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
