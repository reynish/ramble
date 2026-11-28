import AVFoundation
import Foundation
import Speech

/// On-demand microphone capture and Apple Speech framework transcription.
///
/// Privacy guarantee: `AVAudioEngine` is only instantiated and started inside
/// `startRecording(localeIdentifier:)`, and is immediately stopped with its input tap
/// removed inside `stopRecording()` and `cancelRecording()` so the macOS microphone
/// indicator turns off the instant recording ends.
///
/// Continuity guarantee: Apple's `SFSpeechRecognizer` enforces a ~60-second limit per
/// recognition task, can terminate tasks early during prolonged silence, and on-device
/// models can reset `bestTranscription` after natural pauses. `SpeechTranscriber`
/// preserves utterances across pauses, buffers audio seamlessly across task handoffs,
/// proactively rolls tasks over before the 60-second wall, and automatically restarts
/// recognition tasks if the speech engine ends early while recording is still active.
@MainActor
public final class SpeechTranscriber: SpeechTranscribing {
    /// Earliest task age at which a natural pause/breath triggers proactive task rollover.
    private static let softRolloverSeconds: TimeInterval = 42.0
    /// Hard task age ceiling before Apple's ~60-second `SFSpeechRecognitionTask` cutoff.
    private static let hardRolloverSeconds: TimeInterval = 52.0
    /// Normalized RMS threshold below which input is considered quiet for breath-aligned rollover.
    private static let silenceLevelThreshold: Float = 0.06
    /// Minimum quiet duration required to trigger opportunistic rollover in the soft window.
    private static let rolloverSilenceSeconds: TimeInterval = 0.35
    /// Maximum wait for finalized tail words when `stopRecording()` ends audio.
    private static let stopFinalizationTimeoutMs: Int = 1500
    /// Maximum wait for outgoing segment finalization during mid-session task rollover.
    private static let rolloverFinalizationTimeoutMs: Int = 250

    public private(set) var isRecording: Bool = false
    public var onPartialTranscript: ((String) -> Void)?
    public var onAudioLevel: ((Float) -> Void)?

    nonisolated private let sessionResources = SessionResources()
    private var activeSessionID = UUID()
    private var activeTaskID = UUID()

    private var accumulator = SpeechTranscriptAccumulator()
    private var activeLocale: Locale = .current
    private var allowOnDeviceRecognition: Bool = true
    private var currentTaskCompleted: Bool = false
    private var currentTaskProducedSpeech: Bool = false
    private var consecutiveEmptyTaskErrors: Int = 0
    private var activeTaskStartedAt: Date = .distantPast
    private var silentSince: Date?
    private var isRollingOver: Bool = false

    private var rolloverMonitorTask: Task<Void, Never>?
    private var taskWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    public init() {}

    deinit {
        sessionResources.bufferRouter.stop()
        if let engine = sessionResources.audioEngine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            sessionResources.audioEngine = nil
        }
        sessionResources.recognitionRequest?.endAudio()
        sessionResources.recognitionTask?.cancel()
        sessionResources.recognitionRequest = nil
        sessionResources.recognitionTask = nil
        sessionResources.speechRecognizer = nil
    }

    public func requestPermissions() async -> Bool {
        let micGranted = await ensureMicrophonePermission()
        let speechGranted = await ensureSpeechPermission()
        return micGranted && speechGranted
    }

    public func startRecording(localeIdentifier: String) async throws {
        if isRecording {
            cancelRecording()
        }

        guard await ensureMicrophonePermission() else {
            throw RambleError.microphonePermissionDenied
        }

        guard await ensureSpeechPermission() else {
            throw RambleError.speechPermissionDenied
        }

        let trimmedLocale = localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let locale = trimmedLocale.isEmpty ? Locale.current : Locale(identifier: trimmedLocale)
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(),
              recognizer.isAvailable else {
            throw RambleError.speechRecognizerUnavailable
        }

        // Instantiate AVAudioEngine strictly on demand when recording begins.
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            throw RambleError.speechRecognizerUnavailable
        }

        let sessionID = UUID()
        activeSessionID = sessionID
        activeLocale = locale
        accumulator = SpeechTranscriptAccumulator()
        allowOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        currentTaskCompleted = false
        currentTaskProducedSpeech = false
        consecutiveEmptyTaskErrors = 0
        silentSince = nil
        isRollingOver = false

        let router = sessionResources.bufferRouter
        router.beginBufferingForInitialSegment()

        Self.installAudioTap(
            on: inputNode,
            format: recordingFormat,
            router: router
        ) { [weak self] level in
            Task { @MainActor [weak self] in
                self?.handleAudioLevel(level, sessionID: sessionID)
            }
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            router.stop()
            inputNode.removeTap(onBus: 0)
            engine.stop()
            throw error
        }

        sessionResources.audioEngine = engine
        sessionResources.speechRecognizer = recognizer
        isRecording = true

        startRecognitionSegment(sessionID: sessionID, recognizer: recognizer)
    }

    public func stopRecording() async throws -> String {
        guard isRecording else {
            throw RambleError.emptyTranscript
        }

        let sessionID = activeSessionID
        isRecording = false

        rolloverMonitorTask?.cancel()
        rolloverMonitorTask = nil

        // Detach request before stopping the engine or ending audio so no tap buffer is appended after endAudio().
        sessionResources.bufferRouter.stop()

        // Immediately stop audio capture and remove the tap so the mic indicator turns off right away.
        teardownAudioEngine()

        // Signal end of audio so Speech can emit the finalized transcription for the active segment.
        sessionResources.recognitionRequest?.endAudio()

        if !currentTaskCompleted, sessionResources.recognitionTask != nil {
            await waitForCurrentTaskCompletion(
                sessionID: sessionID,
                timeoutMilliseconds: Self.stopFinalizationTimeoutMs
            )
        }

        let resolved = accumulator.combinedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        cleanupRecognitionObjects()

        guard !resolved.isEmpty else {
            throw RambleError.emptyTranscript
        }
        return resolved
    }

    public func cancelRecording() {
        activeSessionID = UUID()
        activeTaskID = UUID()
        isRecording = false
        isRollingOver = false

        rolloverMonitorTask?.cancel()
        rolloverMonitorTask = nil

        sessionResources.bufferRouter.stop()
        teardownAudioEngine()

        sessionResources.recognitionRequest?.endAudio()
        sessionResources.recognitionTask?.cancel()
        cleanupRecognitionObjects()

        accumulator = SpeechTranscriptAccumulator()
        silentSince = nil
        resumeAllTaskWaiters()
    }

    // MARK: - Segment Lifecycle & Continuous Rollover

    private func startRecognitionSegment(sessionID: UUID, recognizer: SFSpeechRecognizer) {
        let request = makeRecognitionRequest(for: recognizer)
        let taskID = UUID()
        activeTaskID = taskID
        currentTaskCompleted = false
        currentTaskProducedSpeech = false
        activeTaskStartedAt = Date()

        let recognizerBox = SendableBox(recognizer)
        let requestBox = SendableBox(request)
        let task = Self.startRecognitionTask(
            recognizerBox: recognizerBox,
            requestBox: requestBox
        ) { [weak self] update, error in
            Task { @MainActor [weak self] in
                self?.handleRecognitionCallback(
                    update: update,
                    error: error,
                    sessionID: sessionID,
                    taskID: taskID
                )
            }
        }

        sessionResources.recognitionRequest = request
        sessionResources.recognitionTask = task
        sessionResources.speechRecognizer = recognizer

        // Activate request and replay any PCM frames buffered during rollover/startup.
        sessionResources.bufferRouter.activate(request)

        startRolloverMonitor(sessionID: sessionID, taskID: taskID)
    }

    private func makeRecognitionRequest(for recognizer: SFSpeechRecognizer) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(macOS 13.0, *) {
            request.addsPunctuation = true
        }
        if allowOnDeviceRecognition, recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        return request
    }

    private func startRolloverMonitor(sessionID: UUID, taskID: UUID) {
        rolloverMonitorTask?.cancel()
        rolloverMonitorTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.softRolloverSeconds))
            guard !Task.isCancelled else { return }

            while !Task.isCancelled {
                guard let self,
                      self.isRecording,
                      !self.isRollingOver,
                      self.activeSessionID == sessionID,
                      self.activeTaskID == taskID else {
                    return
                }

                let now = Date()
                let taskAge = now.timeIntervalSince(self.activeTaskStartedAt)
                let quietDuration = self.silentSince.map { now.timeIntervalSince($0) } ?? 0

                if taskAge >= Self.hardRolloverSeconds || quietDuration >= Self.rolloverSilenceSeconds {
                    await self.rolloverActiveSegment(sessionID: sessionID)
                    return
                }

                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func rolloverActiveSegment(sessionID: UUID) async {
        guard isRecording, !isRollingOver, activeSessionID == sessionID else { return }
        isRollingOver = true
        rolloverMonitorTask?.cancel()
        rolloverMonitorTask = nil

        let outgoingRequest = sessionResources.bufferRouter.beginRollover()
        outgoingRequest?.endAudio()

        if !currentTaskCompleted, sessionResources.recognitionTask != nil {
            await waitForCurrentTaskCompletion(
                sessionID: sessionID,
                timeoutMilliseconds: Self.rolloverFinalizationTimeoutMs
            )
        }

        guard isRecording, activeSessionID == sessionID else {
            isRollingOver = false
            return
        }

        finalizeOutgoingSegmentState()

        guard let recognizer = resolveActiveRecognizer() else {
            isRollingOver = false
            return
        }

        startRecognitionSegment(sessionID: sessionID, recognizer: recognizer)
        isRollingOver = false
    }

    private func restartAfterTaskEnded(sessionID: UUID, failedWithoutSpeech: Bool) async {
        guard isRecording, !isRollingOver, activeSessionID == sessionID else { return }
        isRollingOver = true
        rolloverMonitorTask?.cancel()
        rolloverMonitorTask = nil

        _ = sessionResources.bufferRouter.beginRollover()
        let taskAge = Date().timeIntervalSince(activeTaskStartedAt)
        finalizeOutgoingSegmentState()

        if failedWithoutSpeech {
            consecutiveEmptyTaskErrors += 1
            // If an on-device task failed almost immediately, local speech assets may be unavailable;
            // fall back to standard recognition while keeping on-device enabled for normal silence timeouts.
            if taskAge < 1.5, allowOnDeviceRecognition {
                allowOnDeviceRecognition = false
            }
            if taskAge < 1.5 {
                let backoffMs = min(400, 100 * consecutiveEmptyTaskErrors)
                try? await Task.sleep(for: .milliseconds(backoffMs))
            }
        }

        guard isRecording, activeSessionID == sessionID, let recognizer = resolveActiveRecognizer() else {
            isRollingOver = false
            return
        }

        startRecognitionSegment(sessionID: sessionID, recognizer: recognizer)
        isRollingOver = false
    }

    private func finalizeOutgoingSegmentState() {
        accumulator.commitCurrentTask()
        activeTaskID = UUID()
        sessionResources.recognitionTask?.cancel()
        sessionResources.recognitionTask = nil
        sessionResources.recognitionRequest = nil
    }

    private func resolveActiveRecognizer() -> SFSpeechRecognizer? {
        if let existing = sessionResources.speechRecognizer, existing.isAvailable {
            return existing
        }
        if let fresh = SFSpeechRecognizer(locale: activeLocale) ?? SFSpeechRecognizer(), fresh.isAvailable {
            sessionResources.speechRecognizer = fresh
            return fresh
        }
        return sessionResources.speechRecognizer
    }

    // MARK: - Permissions

    private func ensureMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private func ensureSpeechPermission() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            let status = await Self.requestSpeechAuthorization()
            return status == .authorized
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    nonisolated private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    // MARK: - Nonisolated Audio Tap & Recognition Task Helpers

    /// Creates the `AVAudioNodeTapBlock` outside `@MainActor` isolation so Swift 6 does not
    /// inject an actor-isolation check that traps on CoreAudio's real-time audio thread.
    nonisolated private static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        router: AudioBufferRouter,
        onLevel: @Sendable @escaping (Float) -> Void
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            router.append(buffer)
            let level = normalizedRMSLevel(from: buffer)
            onLevel(level)
        }
    }

    /// Creates the `SFSpeechRecognitionTask` result handler outside `@MainActor` isolation
    /// because Apple Speech invokes `resultHandler` on a background queue.
    nonisolated private static func startRecognitionTask(
        recognizerBox: SendableBox<SFSpeechRecognizer>,
        requestBox: SendableBox<SFSpeechAudioBufferRecognitionRequest>,
        onCallback: @Sendable @escaping (_ update: RecognitionUpdate?, _ error: Error?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizerBox.value.recognitionTask(with: requestBox.value) { result, error in
            let now = Date()
            let update: RecognitionUpdate? = result.map { res in
                let segments = res.bestTranscription.segments
                let hasConfidence = segments.contains { $0.confidence > 0 }
                let hasMetadata = res.speechRecognitionMetadata != nil
                return RecognitionUpdate(
                    transcript: res.bestTranscription.formattedString,
                    firstSegmentTimestamp: segments.first?.timestamp,
                    endSegmentTimestamp: segments.last.map { $0.timestamp + $0.duration },
                    isUtteranceSealed: !segments.isEmpty && (hasConfidence || hasMetadata),
                    isFinal: res.isFinal,
                    receivedAt: now
                )
            }
            onCallback(update, error)
        }
    }

    nonisolated static func normalizedRMSLevel(from buffer: AVAudioPCMBuffer) -> Float {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }

        var sumSquares: Float = 0

        if let floatChannels = buffer.floatChannelData {
            let samples = floatChannels[0]
            for index in 0..<frameLength {
                let sample = samples[index]
                sumSquares += sample * sample
            }
        } else if let int16Channels = buffer.int16ChannelData {
            let samples = int16Channels[0]
            let scale = 1.0 / Float(Int16.max)
            for index in 0..<frameLength {
                let sample = Float(samples[index]) * scale
                sumSquares += sample * sample
            }
        } else if let int32Channels = buffer.int32ChannelData {
            let samples = int32Channels[0]
            let scale = 1.0 / Float(Int32.max)
            for index in 0..<frameLength {
                let sample = Float(samples[index]) * scale
                sumSquares += sample * sample
            }
        } else {
            return 0
        }

        let rms = sqrt(sumSquares / Float(frameLength))
        let minDb: Float = -55.0
        let maxDb: Float = -10.0
        let db = 20.0 * log10(max(rms, 1e-6))
        let normalized = (db - minDb) / (maxDb - minDb)
        return min(1.0, max(0.0, normalized))
    }

    // MARK: - MainActor Callbacks & Teardown

    private func handleAudioLevel(_ level: Float, sessionID: UUID) {
        guard isRecording, sessionID == activeSessionID else { return }
        if level < Self.silenceLevelThreshold {
            if silentSince == nil {
                silentSince = Date()
            }
        } else {
            silentSince = nil
        }
        onAudioLevel?(level)
    }

    private func handleRecognitionCallback(
        update: RecognitionUpdate?,
        error: Error?,
        sessionID: UUID,
        taskID: UUID
    ) {
        guard sessionID == activeSessionID, taskID == activeTaskID else { return }

        if let update {
            let combined = accumulator.apply(update)
            if !update.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                currentTaskProducedSpeech = true
                consecutiveEmptyTaskErrors = 0
            }

            if isRecording, !combined.isEmpty {
                onPartialTranscript?(combined)
            }

            if update.isFinal {
                currentTaskCompleted = true
                resumeAllTaskWaiters()
                if isRecording, !isRollingOver {
                    Task { @MainActor [weak self] in
                        await self?.restartAfterTaskEnded(sessionID: sessionID, failedWithoutSpeech: false)
                    }
                }
                return
            }

            if error == nil,
               isRecording,
               !isRollingOver,
               update.isUtteranceSealed,
               Date().timeIntervalSince(activeTaskStartedAt) >= Self.softRolloverSeconds {
                Task { @MainActor [weak self] in
                    await self?.rolloverActiveSegment(sessionID: sessionID)
                }
                return
            }
        }

        if error != nil {
            currentTaskCompleted = true
            resumeAllTaskWaiters()
            if isRecording, !isRollingOver {
                let failedWithoutSpeech = !currentTaskProducedSpeech
                Task { @MainActor [weak self] in
                    await self?.restartAfterTaskEnded(
                        sessionID: sessionID,
                        failedWithoutSpeech: failedWithoutSpeech
                    )
                }
            }
        }
    }

    private func teardownAudioEngine() {
        guard let engine = sessionResources.audioEngine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        sessionResources.audioEngine = nil
    }

    private func cleanupRecognitionObjects() {
        sessionResources.recognitionTask?.finish()
        sessionResources.recognitionTask = nil
        sessionResources.recognitionRequest = nil
        sessionResources.speechRecognizer = nil
    }

    private func waitForCurrentTaskCompletion(sessionID: UUID, timeoutMilliseconds: Int) async {
        guard activeSessionID == sessionID, !currentTaskCompleted else { return }
        let waiterID = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            guard activeSessionID == sessionID, !currentTaskCompleted else {
                continuation.resume()
                return
            }

            taskWaiters[waiterID] = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(timeoutMilliseconds))
                self?.resumeTaskWaiter(id: waiterID)
            }
        }
    }

    private func resumeTaskWaiter(id: UUID) {
        if let waiter = taskWaiters.removeValue(forKey: id) {
            waiter.resume()
        }
    }

    private func resumeAllTaskWaiters() {
        let waiters = Array(taskWaiters.values)
        taskWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

// MARK: - Pause & Rollover Transcript Accumulator

nonisolated struct RecognitionUpdate: Sendable, Equatable {
    var transcript: String
    var firstSegmentTimestamp: TimeInterval?
    var endSegmentTimestamp: TimeInterval?
    var isUtteranceSealed: Bool
    var isFinal: Bool
    var receivedAt: Date

    init(
        transcript: String,
        firstSegmentTimestamp: TimeInterval? = nil,
        endSegmentTimestamp: TimeInterval? = nil,
        isUtteranceSealed: Bool = false,
        isFinal: Bool = false,
        receivedAt: Date = Date()
    ) {
        self.transcript = transcript
        self.firstSegmentTimestamp = firstSegmentTimestamp
        self.endSegmentTimestamp = endSegmentTimestamp
        self.isUtteranceSealed = isUtteranceSealed
        self.isFinal = isFinal
        self.receivedAt = receivedAt
    }
}

/// Preserves dictated text across both:
/// 1. Intra-task utterance resets after pauses (common with on-device `SFSpeechRecognizer`), and
/// 2. Multi-task segment rollovers during extended dictation sessions (>1 minute or post-silence restarts).
nonisolated struct SpeechTranscriptAccumulator: Sendable {
    /// Pause threshold used as a fallback signal when segment timestamps reset or are omitted.
    private static let unsealedPauseResetSeconds: TimeInterval = 0.85

    private(set) var completedTasksChunks: [String] = []
    private var committedUtterances: [String] = []
    private var currentUtterance: String = ""
    private var currentFirstTimestamp: TimeInterval?
    private var currentEndTimestamp: TimeInterval?
    private var taskInitialTimestamp: TimeInterval?
    private var currentUtteranceSealed: Bool = false
    private var lastWordChangeAt: Date?

    init() {}

    var combinedTranscript: String {
        Self.joinChunks(completedTasksChunks + committedUtterances + [currentUtterance])
    }

    @discardableResult
    mutating func apply(_ update: RecognitionUpdate) -> String {
        let trimmed = update.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return combinedTranscript
        }

        if taskInitialTimestamp == nil {
            taskInitialTimestamp = update.firstSegmentTimestamp
        }

        let newWords = Self.normalizedWords(trimmed)

        // Check whether this update restates the full task from the beginning (e.g. a finalized
        // result stitching earlier utterances and the latest utterance into one string).
        if !committedUtterances.isEmpty,
           shouldSupersedeCommittedUtterances(
               update: update,
               newWords: newWords
           ) {
            committedUtterances.removeAll()
            updateCurrentUtterance(with: update, trimmed: trimmed, newWords: newWords)
            return combinedTranscript
        }

        if !currentUtterance.isEmpty,
           shouldCommitCurrentUtteranceBeforeApplying(
               update: update,
               newWords: newWords
           ) {
            committedUtterances.append(currentUtterance)
            currentUtterance = ""
            currentFirstTimestamp = nil
            currentEndTimestamp = nil
            currentUtteranceSealed = false
        }

        updateCurrentUtterance(with: update, trimmed: trimmed, newWords: newWords)
        return combinedTranscript
    }

    mutating func commitCurrentTask() {
        let taskText = Self.joinChunks(committedUtterances + [currentUtterance])
        if !taskText.isEmpty {
            completedTasksChunks.append(taskText)
        }
        committedUtterances.removeAll()
        currentUtterance = ""
        currentFirstTimestamp = nil
        currentEndTimestamp = nil
        taskInitialTimestamp = nil
        currentUtteranceSealed = false
        lastWordChangeAt = nil
    }

    // MARK: - Private Heuristics

    private mutating func updateCurrentUtterance(
        with update: RecognitionUpdate,
        trimmed: String,
        newWords: [String]
    ) {
        let prevWords = Self.normalizedWords(currentUtterance)
        if newWords != prevWords || lastWordChangeAt == nil {
            lastWordChangeAt = update.receivedAt
        }
        currentUtterance = trimmed
        if let firstTS = update.firstSegmentTimestamp {
            currentFirstTimestamp = firstTS
        }
        if let endTS = update.endSegmentTimestamp {
            currentEndTimestamp = endTS
        }
        currentUtteranceSealed = update.isUtteranceSealed
    }

    private func shouldSupersedeCommittedUtterances(
        update: RecognitionUpdate,
        newWords: [String]
    ) -> Bool {
        let committedJoined = Self.joinChunks(committedUtterances)
        let committedWords = Self.normalizedWords(committedJoined)
        let currentWords = Self.normalizedWords(currentUtterance)
        guard !committedWords.isEmpty, newWords.starts(with: committedWords) else {
            return false
        }

        let hasAdditionalWords = newWords.count > committedWords.count
            || (currentWords.isEmpty && newWords.count == committedWords.count)
        guard hasAdditionalWords else {
            return false
        }

        if let firstTS = update.firstSegmentTimestamp, let initialTS = taskInitialTimestamp {
            return firstTS <= initialTS + 0.5
        }
        return true
    }

    private func shouldCommitCurrentUtteranceBeforeApplying(
        update: RecognitionUpdate,
        newWords: [String]
    ) -> Bool {
        let prevWords = Self.normalizedWords(currentUtterance)
        guard !prevWords.isEmpty, !newWords.isEmpty else {
            return false
        }

        // 1. Explicit timeline jump: the new transcription's first segment begins at or after
        //    the end of the previous utterance, proving earlier audio was dropped from bestTranscription.
        if let prevFirst = currentFirstTimestamp,
           let prevEnd = currentEndTimestamp,
           let newFirst = update.firstSegmentTimestamp,
           prevEnd > prevFirst + 0.1,
           newFirst >= prevEnd - 0.15,
           newFirst > prevFirst + 0.4 {
            return true
        }

        // If the new string extends the current utterance from the same prefix, keep updating in place.
        if newWords.starts(with: prevWords) {
            // Edge case: identical single/short phrase spoken a second time after a sealed pause
            // when segment timestamps reset to 0.
            let pauseElapsed = lastWordChangeAt.map { update.receivedAt.timeIntervalSince($0) } ?? 0
            if newWords == prevWords,
               currentUtteranceSealed,
               !update.isUtteranceSealed,
               !update.isFinal,
               pauseElapsed >= 0.6 {
                return true
            }
            return false
        }

        // If timestamps did not reset to zero and both hypotheses span the same audio window,
        // SFSpeechRecognizer is revising the same spoken phrase in place rather than resetting.
        if let prevFirst = currentFirstTimestamp,
           let prevEnd = currentEndTimestamp,
           let newFirst = update.firstSegmentTimestamp,
           let newEnd = update.endSegmentTimestamp,
           prevFirst > 0,
           abs(newFirst - prevFirst) <= 0.2,
           abs(newEnd - prevEnd) <= 0.35 {
            return false
        }

        let pauseElapsed = lastWordChangeAt.map { update.receivedAt.timeIntervalSince($0) } ?? 0
        let sharedPrefix = Self.commonPrefixLength(prevWords, newWords)
        let prevDigitWords = prevWords.filter { Self.containsDigits($0) }.count
        let newDigitWords = newWords.filter { Self.containsDigits($0) }.count
        let isNumberNormalization = newDigitWords > prevDigitWords
            && (sharedPrefix >= 1 || pauseElapsed < Self.unsealedPauseResetSeconds || update.isFinal)

        if isNumberNormalization {
            return false
        }

        // 2. On-device pause seal: once the recognizer seals an utterance (confidence > 0 or metadata)
        //    during a pause, a subsequent result that drops prior words is a fresh utterance unless
        //    speech continued immediately (<0.6s) revising only the trailing word.
        if currentUtteranceSealed {
            if pauseElapsed < 0.6,
               newWords.count >= prevWords.count,
               sharedPrefix >= max(1, prevWords.count - 1) {
                return false
            }
            return true
        }

        // 3. Fallback for unsealed pause resets (when confidence stays 0 and timestamps reset to 0):
        //    require an actual pause so immediate ASR revisions replace cleanly.
        if pauseElapsed >= Self.unsealedPauseResetSeconds,
           newWords.count < prevWords.count,
           sharedPrefix < 2 {
            return true
        }

        return false
    }

    private static func commonPrefixLength(_ lhs: [String], _ rhs: [String]) -> Int {
        var count = 0
        for (a, b) in zip(lhs, rhs) {
            guard a == b else { break }
            count += 1
        }
        return count
    }

    private static func containsDigits(_ text: String) -> Bool {
        text.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
    }

    static func normalizedWords(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    static func joinChunks(_ chunks: [String]) -> String {
        chunks
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

// MARK: - Supporting Types

extension SpeechTranscriber {
    nonisolated final class SendableBox<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) {
            self.value = value
        }
    }

    /// Routes real-time CoreAudio tap buffers to the active `SFSpeechAudioBufferRecognitionRequest`,
    /// queuing cloned buffers in memory during brief task rollovers so zero audio frames are lost
    /// and no buffers are ever appended to a request after `endAudio()`.
    nonisolated final class AudioBufferRouter: @unchecked Sendable {
        /// ~2.5 seconds of 1024-frame buffers at 48 kHz during task rollover.
        private static let maxPendingBuffers = 120

        private let lock = NSLock()
        private var activeRequest: SFSpeechAudioBufferRecognitionRequest?
        private var isBuffering = false
        private var pendingBuffers: [AVAudioPCMBuffer] = []

        init() {}

        func beginBufferingForInitialSegment() {
            lock.lock()
            activeRequest = nil
            isBuffering = true
            pendingBuffers.removeAll(keepingCapacity: true)
            lock.unlock()
        }

        func beginRollover() -> SFSpeechAudioBufferRecognitionRequest? {
            lock.lock()
            let outgoing = activeRequest
            activeRequest = nil
            isBuffering = true
            lock.unlock()
            return outgoing
        }

        func activate(_ request: SFSpeechAudioBufferRecognitionRequest) {
            lock.lock()
            let queued = pendingBuffers
            pendingBuffers.removeAll(keepingCapacity: true)
            isBuffering = false
            activeRequest = request
            for buffer in queued {
                request.append(buffer)
            }
            lock.unlock()
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.lock()
            if let activeRequest {
                activeRequest.append(buffer)
                lock.unlock()
                return
            }

            guard isBuffering else {
                lock.unlock()
                return
            }

            if let copy = Self.clonePCMBuffer(buffer) {
                if pendingBuffers.count >= Self.maxPendingBuffers {
                    pendingBuffers.removeFirst()
                }
                pendingBuffers.append(copy)
            }
            lock.unlock()
        }

        func stop() {
            lock.lock()
            activeRequest = nil
            isBuffering = false
            pendingBuffers.removeAll()
            lock.unlock()
        }

        var pendingBufferCountForTesting: Int {
            lock.lock()
            defer { lock.unlock() }
            return pendingBuffers.count
        }

        static func clonePCMBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            guard source.frameLength > 0,
                  let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
                return nil
            }
            copy.frameLength = source.frameLength

            let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
            let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for index in 0..<min(srcList.count, dstList.count) {
                let byteCount = min(Int(srcList[index].mDataByteSize), Int(dstList[index].mDataByteSize))
                if let srcData = srcList[index].mData, let dstData = dstList[index].mData, byteCount > 0 {
                    memcpy(dstData, srcData, byteCount)
                    dstList[index].mDataByteSize = UInt32(byteCount)
                }
            }
            return copy
        }
    }

    nonisolated final class SessionResources: @unchecked Sendable {
        let bufferRouter = AudioBufferRouter()
        var audioEngine: AVAudioEngine?
        var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
        var recognitionTask: SFSpeechRecognitionTask?
        var speechRecognizer: SFSpeechRecognizer?
    }
}
