import AppKit
import AVFoundation
import Foundation
import Observation
import Speech

public enum HistorySearchMode: String, CaseIterable, Identifiable, Sendable {
    case semantic
    case keyword

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .semantic: return "AI Vector"
        case .keyword: return "Keyword"
        }
    }
}

public enum HistoryReviewFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case withRichContext
    case evaluated
    case needsAttention
    case unreviewed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "All Runs"
        case .withRichContext: return "Has AX Context"
        case .evaluated: return "Evaluated"
        case .needsAttention: return "Needs Tweaks / Bad"
        case .unreviewed: return "Unreviewed"
        }
    }
}

@Observable
@MainActor
public final class DictationCoordinator {
    public var settings: AppSettingsStore
    public let hotkeyManager: any HotkeyMonitoring
    public let speechTranscriber: any SpeechTranscribing
    public let contextService: any ContextCapturing
    public let textInserter: any TextInserting
    public let refinerService: any TranscriptRefining
    public let historyStore: any HistoryStoring
    private let pasteboard: NSPasteboard

    public private(set) var pipelineState: PipelineState = .idle {
        didSet {
            onPipelineStateChanged?(pipelineState)
        }
    }

    public private(set) var historyEntries: [DictationEntry] = []
    public private(set) var feedbackExamples: [FeedbackExample] = []
    public private(set) var stats: HistoryStats = HistoryStats()
    public private(set) var lastCapturedContext: CapturedAppContext = CapturedAppContext()
    public private(set) var microphoneAuthorized: Bool = false
    public private(set) var speechAuthorized: Bool = false
    public private(set) var accessibilityAuthorized: Bool = false
    public private(set) var statusBannerMessage: String?

    public var searchQuery: String = ""
    public var searchMode: HistorySearchMode = .semantic
    public var selectedCategoryFilter: AppCategory?
    public var selectedReviewFilter: HistoryReviewFilter = .all

    public var onPipelineStateChanged: ((PipelineState) -> Void)?

    private var recordingStartedAt: Date?
    private var activeContextForSession: CapturedAppContext = CapturedAppContext()
    private var latestPartialTranscript: String = ""
    private var currentAudioLevel: Float = 0
    private var accessibilityPollTask: Task<Void, Never>?

    public init(
        settings: AppSettingsStore,
        hotkeyManager: any HotkeyMonitoring,
        speechTranscriber: any SpeechTranscribing,
        contextService: any ContextCapturing,
        textInserter: any TextInserting,
        refinerService: any TranscriptRefining,
        historyStore: any HistoryStoring,
        pasteboard: NSPasteboard = .general
    ) {
        self.settings = settings
        self.hotkeyManager = hotkeyManager
        self.speechTranscriber = speechTranscriber
        self.contextService = contextService
        self.textInserter = textInserter
        self.refinerService = refinerService
        self.historyStore = historyStore
        self.pasteboard = pasteboard

        wireCallbacks()
        refreshPermissionsStatus()
        reloadHistory()
    }

    public func start() {
        syncHotkeyConfiguration()
        hotkeyManager.startMonitoring()
        startAccessibilityPollingIfNeeded()
    }

    public func syncHotkeyConfiguration() {
        hotkeyManager.mode = settings.hotkeyMode
        hotkeyManager.shortcut = settings.hotkeyShortcut
    }

    public func refreshPermissionsStatus() {
        let wasAccessibilityTrusted = accessibilityAuthorized
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        microphoneAuthorized = (micStatus == .authorized)
        speechAuthorized = (SFSpeechRecognizer.authorizationStatus() == .authorized)
        let nowTrusted = contextService.isAccessibilityTrusted
        accessibilityAuthorized = nowTrusted

        if !wasAccessibilityTrusted && nowTrusted {
            statusBannerMessage = nil
            if hotkeyManager.isMonitoring {
                hotkeyManager.stopMonitoring()
                syncHotkeyConfiguration()
                hotkeyManager.startMonitoring()
            }
            accessibilityPollTask?.cancel()
            accessibilityPollTask = nil
        } else if !nowTrusted {
            startAccessibilityPollingIfNeeded()
        }
    }

    private func startAccessibilityPollingIfNeeded() {
        guard !accessibilityAuthorized, accessibilityPollTask == nil else { return }
        accessibilityPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard let self, !Task.isCancelled else { return }
                if self.contextService.isAccessibilityTrusted {
                    self.refreshPermissionsStatus()
                    return
                }
            }
        }
    }

    public func requestAudioAndSpeechPermissions() async {
        let granted = await speechTranscriber.requestPermissions()
        refreshPermissionsStatus()
        if !granted {
            statusBannerMessage = "Grant Microphone and Speech Recognition permissions in System Settings."
        } else {
            statusBannerMessage = nil
        }
    }

    public func requestAccessibilityPermission() {
        contextService.promptForAccessibilityPermission()
        refreshPermissionsStatus()
    }

    public func inspectCurrentExternalContext() {
        refreshPermissionsStatus()
        lastCapturedContext = contextService.captureActiveContext()
    }

    // MARK: - Explicit Recording Lifecycle

    public func triggerStartRecording() {
        guard !speechTranscriber.isRecording else { return }
        switch pipelineState {
        case .transcribing, .refining, .inserting:
            return
        default:
            break
        }

        // Capture target app & Accessibility thread/task context BEFORE any UI updates
        let captured = contextService.captureActiveContext()
        activeContextForSession = captured
        lastCapturedContext = captured
        recordingStartedAt = Date()
        latestPartialTranscript = ""
        currentAudioLevel = 0

        Task { @MainActor in
            do {
                if !microphoneAuthorized || !speechAuthorized {
                    let ok = await speechTranscriber.requestPermissions()
                    refreshPermissionsStatus()
                    guard ok else {
                        pipelineState = .error(RambleError.microphonePermissionDenied.localizedDescription)
                        return
                    }
                }
                pipelineState = .recording(
                    audioLevel: 0,
                    partialTranscript: "",
                    targetApp: captured.appName
                )
                hotkeyManager.syncRecordingState(isActive: true)
                try await speechTranscriber.startRecording(localeIdentifier: settings.speechLocaleIdentifier)
            } catch {
                hotkeyManager.syncRecordingState(isActive: false)
                pipelineState = .error(error.localizedDescription)
            }
        }
    }

    public func triggerStopAndProcess() {
        guard speechTranscriber.isRecording else { return }
        hotkeyManager.syncRecordingState(isActive: false)
        let captured = activeContextForSession
        let startedAt = recordingStartedAt ?? Date()

        pipelineState = .transcribing(targetApp: captured.appName)

        Task { @MainActor in
            do {
                let rawTranscript = try await speechTranscriber.stopRecording()
                let duration = max(0.1, Date().timeIntervalSince(startedAt))
                await processTranscript(rawTranscript: rawTranscript, context: captured, duration: duration)
            } catch {
                if let rambleErr = error as? RambleError, case .emptyTranscript = rambleErr {
                    pipelineState = .idle
                    return
                }
                pipelineState = .error(error.localizedDescription)
            }
        }
    }

    public func triggerCancelRecording() {
        hotkeyManager.syncRecordingState(isActive: false)
        speechTranscriber.cancelRecording()
        pipelineState = .idle
    }

    /// Allows testing the full AI cleanup + storage pipeline directly from text without speaking.
    public func runSimulatedDictation(
        rawText: String,
        context: CapturedAppContext? = nil,
        additionalVocabulary: [String] = []
    ) async {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let targetContext = context ?? contextService.captureActiveContext()
        await processTranscript(
            rawTranscript: trimmed,
            context: targetContext,
            duration: 2.0,
            skipAutoInsert: true,
            additionalVocabulary: additionalVocabulary
        )
    }

    private func processTranscript(
        rawTranscript: String,
        context: CapturedAppContext,
        duration: Double,
        skipAutoInsert: Bool = false,
        additionalVocabulary: [String] = []
    ) async {
        let backend = settings.activeBackend
        let profile = settings.profile(for: context)
        let activeRubrics = settings.activeRubrics(for: context, rawTranscript: rawTranscript)
        let relevantFeedback = (try? historyStore.fetchRelevantFeedback(
            rawTranscript: rawTranscript,
            context: context,
            limit: 4
        )) ?? []

        var mergedVocabulary: [String] = []
        for rawTerm in (profile?.customVocabulary ?? []) + additionalVocabulary {
            let clean = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            if !mergedVocabulary.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
                mergedVocabulary.append(clean)
            }
        }

        pipelineState = .refining(
            rawTranscript: rawTranscript,
            backendName: backend.name,
            targetApp: context.appName
        )

        do {
            let refined = try await refinerService.refine(
                rawTranscript: rawTranscript,
                context: context,
                profile: profile,
                rubrics: activeRubrics,
                feedbackExamples: relevantFeedback,
                additionalVocabulary: additionalVocabulary,
                backend: backend,
                useFallbackCleanupOnFailure: settings.useFallbackCleanupOnFailure
            )

            let finalText = refined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? rawTranscript
                : refined

            let resolvedStyle = profile?.styleInstruction ?? context.category.defaultStyleInstruction

            let entry = DictationEntry(
                rawTranscript: rawTranscript,
                refinedText: finalText,
                appBundleID: context.bundleIdentifier,
                appName: context.appName,
                appCategory: context.category,
                windowTitle: context.windowTitle,
                documentURL: context.documentURL,
                focusedElementRole: context.focusedElementRole,
                focusedElementLabel: context.focusedElementLabel,
                inferredTask: context.inferredTask,
                selectedText: context.selectedText,
                focusedFieldContext: context.focusedValueExcerpt,
                conversationContext: context.conversationContext,
                surroundingContext: context.surroundingText,
                accessibilityNodeCount: context.accessibilityNodeCount,
                appliedProfileName: profile?.displayName ?? context.category.displayName,
                appliedStyleInstruction: resolvedStyle,
                appliedRubricNames: activeRubrics.map(\.name),
                appliedVocabulary: mergedVocabulary,
                appliedFeedbackCount: relevantFeedback.count,
                backendName: backend.name,
                modelName: backend.model.isEmpty ? backend.kind.displayName : backend.model,
                durationSeconds: duration
            )

            try? historyStore.save(entry: entry)
            reloadHistory()

            if settings.autoInsertText && !skipAutoInsert {
                pipelineState = .inserting(refinedText: finalText, targetApp: context.appName)
                let inserted = (try? await textInserter.insertText(finalText, into: context)) ?? false
                if !inserted {
                    pasteboard.clearContents()
                    pasteboard.setString(finalText, forType: .string)
                    statusBannerMessage = "Copied refined dictation to clipboard (grant Accessibility to auto-insert)."
                }
            } else {
                pasteboard.clearContents()
                pasteboard.setString(finalText, forType: .string)
            }

            pipelineState = .completed(refinedText: finalText)
        } catch {
            pipelineState = .error(error.localizedDescription)
        }
    }

    // MARK: - Evaluations, Rubrics & Re-running

    public func saveEvaluation(_ evaluation: RunEvaluation, for entry: DictationEntry) {
        do {
            try historyStore.saveEvaluation(evaluation, for: entry)
            reloadHistory()
        } catch {
            statusBannerMessage = "Evaluation save error: \(error.localizedDescription)"
        }
    }

    public func deleteEvaluation(for entryID: UUID) {
        do {
            try historyStore.deleteEvaluation(entryID: entryID)
            reloadHistory()
        } catch {
            statusBannerMessage = "Evaluation delete error: \(error.localizedDescription)"
        }
    }

    /// Re-runs AI refinement on an existing history run using its captured Accessibility context,
    /// active rubrics, and all currently saved user feedback lessons.
    public func previewRerunRefinement(for entry: DictationEntry) async throws -> String {
        let context = entry.reconstructedContext()
        let backend = settings.activeBackend
        let profile = settings.profile(for: context)
        let activeRubrics = settings.activeRubrics(for: context, rawTranscript: entry.rawTranscript)
        let relevantFeedback = (try? historyStore.fetchRelevantFeedback(
            rawTranscript: entry.rawTranscript,
            context: context,
            limit: 4
        )) ?? []

        return try await refinerService.refine(
            rawTranscript: entry.rawTranscript,
            context: context,
            profile: profile,
            rubrics: activeRubrics,
            feedbackExamples: relevantFeedback,
            additionalVocabulary: entry.appliedVocabulary,
            backend: backend,
            useFallbackCleanupOnFailure: settings.useFallbackCleanupOnFailure
        )
    }

    public func applyUpdatedRefinement(_ newRefinedText: String, to entry: DictationEntry) {
        let context = entry.reconstructedContext()
        let activeRubrics = settings.activeRubrics(for: context, rawTranscript: entry.rawTranscript)
        let relevantFeedback = (try? historyStore.fetchRelevantFeedback(
            rawTranscript: entry.rawTranscript,
            context: context,
            limit: 4
        )) ?? []

        var updated = entry
        updated.refinedText = newRefinedText
        updated.wordCount = newRefinedText.split(whereSeparator: \.isWhitespace).count
        updated.appliedRubricNames = activeRubrics.map(\.name)
        updated.appliedFeedbackCount = relevantFeedback.count
        updated.backendName = settings.activeBackend.name
        updated.modelName = settings.activeBackend.model.isEmpty
            ? settings.activeBackend.kind.displayName
            : settings.activeBackend.model

        try? historyStore.save(entry: updated)
        reloadHistory()
    }

    public func promoteFeedbackToProfileRule(_ ruleText: String, for entry: DictationEntry) {
        settings.appendRuleToMatchingProfile(ruleText, for: entry.reconstructedContext())
    }

    // MARK: - History Management

    public func reloadHistory() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let fetched: [DictationEntry]
            if trimmed.isEmpty {
                fetched = try historyStore.fetchRecent(limit: 200, category: selectedCategoryFilter)
            } else {
                switch searchMode {
                case .semantic:
                    fetched = try historyStore.searchSemantic(
                        query: trimmed,
                        limit: 50,
                        category: selectedCategoryFilter
                    )
                case .keyword:
                    fetched = try historyStore.searchKeyword(
                        query: trimmed,
                        limit: 100,
                        category: selectedCategoryFilter
                    )
                }
            }
            historyEntries = applyReviewFilter(to: fetched)
            feedbackExamples = (try? historyStore.fetchFeedbackExamples(limit: 100, category: nil)) ?? []
            stats = try historyStore.computeStats()
        } catch {
            statusBannerMessage = "History error: \(error.localizedDescription)"
        }
    }

    private func applyReviewFilter(to entries: [DictationEntry]) -> [DictationEntry] {
        switch selectedReviewFilter {
        case .all:
            return entries
        case .withRichContext:
            return entries.filter(\.hasCapturedAccessibilityDetails)
        case .evaluated:
            return entries.filter { $0.evaluation != nil }
        case .needsAttention:
            return entries.filter {
                guard let rating = $0.evaluation?.rating else { return false }
                return rating == .mixed || rating == .bad
            }
        case .unreviewed:
            return entries.filter { $0.evaluation == nil }
        }
    }

    public func deleteHistoryEntry(id: UUID) {
        try? historyStore.delete(id: id)
        reloadHistory()
    }

    public func clearAllHistory() {
        try? historyStore.clearAll()
        reloadHistory()
    }

    public func copyToClipboard(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Internal Wiring

    private func wireCallbacks() {
        hotkeyManager.onRecordingStartRequested = { [weak self] in
            self?.triggerStartRecording()
        }
        hotkeyManager.onRecordingStopRequested = { [weak self] in
            self?.triggerStopAndProcess()
        }
        hotkeyManager.onRecordingCancelRequested = { [weak self] in
            self?.triggerCancelRecording()
        }

        speechTranscriber.onPartialTranscript = { [weak self] partial in
            guard let self else { return }
            self.latestPartialTranscript = partial
            if case .recording = self.pipelineState {
                self.pipelineState = .recording(
                    audioLevel: self.currentAudioLevel,
                    partialTranscript: partial,
                    targetApp: self.activeContextForSession.appName
                )
            }
        }

        speechTranscriber.onAudioLevel = { [weak self] level in
            guard let self else { return }
            self.currentAudioLevel = level
            if case .recording = self.pipelineState {
                self.pipelineState = .recording(
                    audioLevel: level,
                    partialTranscript: self.latestPartialTranscript,
                    targetApp: self.activeContextForSession.appName
                )
            }
        }
    }
}
