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

    public private(set) var pipelineState: PipelineState = .idle {
        didSet {
            onPipelineStateChanged?(pipelineState)
        }
    }

    public private(set) var historyEntries: [DictationEntry] = []
    public private(set) var stats: HistoryStats = HistoryStats()
    public private(set) var lastCapturedContext: CapturedAppContext = CapturedAppContext()
    public private(set) var microphoneAuthorized: Bool = false
    public private(set) var speechAuthorized: Bool = false
    public private(set) var accessibilityAuthorized: Bool = false
    public private(set) var statusBannerMessage: String?

    public var searchQuery: String = ""
    public var searchMode: HistorySearchMode = .semantic
    public var selectedCategoryFilter: AppCategory?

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
        historyStore: any HistoryStoring
    ) {
        self.settings = settings
        self.hotkeyManager = hotkeyManager
        self.speechTranscriber = speechTranscriber
        self.contextService = contextService
        self.textInserter = textInserter
        self.refinerService = refinerService
        self.historyStore = historyStore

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

        // Capture target app & Accessibility thread context BEFORE any UI updates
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
    public func runSimulatedDictation(rawText: String, context: CapturedAppContext? = nil) async {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let targetContext = context ?? contextService.captureActiveContext()
        await processTranscript(rawTranscript: trimmed, context: targetContext, duration: 2.0, skipAutoInsert: true)
    }

    private func processTranscript(
        rawTranscript: String,
        context: CapturedAppContext,
        duration: Double,
        skipAutoInsert: Bool = false
    ) async {
        let backend = settings.activeBackend
        let profile = settings.profile(for: context)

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
                backend: backend,
                useFallbackCleanupOnFailure: settings.useFallbackCleanupOnFailure
            )

            let finalText = refined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? rawTranscript
                : refined

            let entry = DictationEntry(
                rawTranscript: rawTranscript,
                refinedText: finalText,
                appBundleID: context.bundleIdentifier,
                appName: context.appName,
                appCategory: context.category,
                windowTitle: context.windowTitle,
                surroundingContext: context.surroundingText,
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
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(finalText, forType: .string)
                    statusBannerMessage = "Copied refined dictation to clipboard (grant Accessibility to auto-insert)."
                }
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(finalText, forType: .string)
            }

            pipelineState = .completed(refinedText: finalText)
        } catch {
            pipelineState = .error(error.localizedDescription)
        }
    }

    // MARK: - History Management

    public func reloadHistory() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                historyEntries = try historyStore.fetchRecent(limit: 200, category: selectedCategoryFilter)
            } else {
                switch searchMode {
                case .semantic:
                    historyEntries = try historyStore.searchSemantic(
                        query: trimmed,
                        limit: 50,
                        category: selectedCategoryFilter
                    )
                case .keyword:
                    historyEntries = try historyStore.searchKeyword(
                        query: trimmed,
                        limit: 100,
                        category: selectedCategoryFilter
                    )
                }
            }
            stats = try historyStore.computeStats()
        } catch {
            statusBannerMessage = "History error: \(error.localizedDescription)"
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
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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
