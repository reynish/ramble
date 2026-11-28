import AVFoundation
import Foundation
import Speech

/// On-demand microphone capture and Apple Speech framework transcription.
///
/// Privacy guarantee: `AVAudioEngine` is only instantiated and started inside
/// `startRecording(localeIdentifier:)`, and is immediately stopped with its input tap
/// removed inside `stopRecording()` and `cancelRecording()` so the macOS microphone
/// indicator turns off the instant recording ends.
@MainActor
public final class SpeechTranscriber: SpeechTranscribing {
    public private(set) var isRecording: Bool = false
    public var onPartialTranscript: ((String) -> Void)?
    public var onAudioLevel: ((Float) -> Void)?

    nonisolated private let sessionResources = SessionResources()
    private var activeSessionID = UUID()

    private var latestTranscript: String = ""
    private var finalTranscript: String?
    private var recognitionError: Error?

    private var stopWaiter: CheckedContinuation<Void, Never>?
    private var stopTimeoutTask: Task<Void, Never>?

    public init() {}

    deinit {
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

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(macOS 13.0, *) {
            request.addsPunctuation = true
        }
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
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
        latestTranscript = ""
        finalTranscript = nil
        recognitionError = nil

        let requestBox = SendableBox(request)
        Self.installAudioTap(
            on: inputNode,
            format: recordingFormat,
            requestBox: requestBox
        ) { [weak self] level in
            Task { @MainActor [weak self] in
                self?.handleAudioLevel(level, sessionID: sessionID)
            }
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            engine.stop()
            throw error
        }

        let recognizerBox = SendableBox(recognizer)
        let task = Self.startRecognitionTask(
            recognizerBox: recognizerBox,
            requestBox: requestBox
        ) { [weak self] transcript, isFinal, error in
            Task { @MainActor [weak self] in
                self?.handleRecognitionResult(
                    transcript: transcript,
                    isFinal: isFinal,
                    error: error,
                    sessionID: sessionID
                )
            }
        }

        sessionResources.audioEngine = engine
        sessionResources.recognitionRequest = request
        sessionResources.recognitionTask = task
        sessionResources.speechRecognizer = recognizer
        isRecording = true
    }

    public func stopRecording() async throws -> String {
        guard isRecording else {
            throw RambleError.emptyTranscript
        }

        let sessionID = activeSessionID
        isRecording = false

        // Immediately stop audio capture and remove the tap so the mic indicator turns off right away.
        teardownAudioEngine()

        // Signal end of audio so Speech can emit the finalized transcription.
        sessionResources.recognitionRequest?.endAudio()

        if finalTranscript == nil, recognitionError == nil, sessionResources.recognitionTask != nil {
            await waitForFinalResult(sessionID: sessionID, timeoutMilliseconds: 800)
        }

        let finalCandidate = (finalTranscript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let partialCandidate = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = finalCandidate.isEmpty ? partialCandidate : finalCandidate

        cleanupRecognitionObjects()

        guard !resolved.isEmpty else {
            throw RambleError.emptyTranscript
        }
        return resolved
    }

    public func cancelRecording() {
        activeSessionID = UUID()
        isRecording = false

        teardownAudioEngine()

        sessionResources.recognitionRequest?.endAudio()
        sessionResources.recognitionTask?.cancel()
        cleanupRecognitionObjects()

        latestTranscript = ""
        finalTranscript = nil
        recognitionError = nil

        resumeStopWaiterIfNeeded()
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
        requestBox: SendableBox<SFSpeechAudioBufferRecognitionRequest>,
        onLevel: @Sendable @escaping (Float) -> Void
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            requestBox.value.append(buffer)
            let level = normalizedRMSLevel(from: buffer)
            onLevel(level)
        }
    }

    /// Creates the `SFSpeechRecognitionTask` result handler outside `@MainActor` isolation
    /// because Apple Speech invokes `resultHandler` on a background queue.
    nonisolated private static func startRecognitionTask(
        recognizerBox: SendableBox<SFSpeechRecognizer>,
        requestBox: SendableBox<SFSpeechAudioBufferRecognitionRequest>,
        onResult: @Sendable @escaping (_ transcript: String?, _ isFinal: Bool, _ error: Error?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizerBox.value.recognitionTask(with: requestBox.value) { result, error in
            let transcript = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            onResult(transcript, isFinal, error)
        }
    }

    nonisolated private static func normalizedRMSLevel(from buffer: AVAudioPCMBuffer) -> Float {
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
        onAudioLevel?(level)
    }

    private func handleRecognitionResult(
        transcript: String?,
        isFinal: Bool,
        error: Error?,
        sessionID: UUID
    ) {
        guard sessionID == activeSessionID else { return }

        if let transcript, !transcript.isEmpty {
            latestTranscript = transcript
            if isRecording {
                onPartialTranscript?(transcript)
            }
        }

        if isFinal {
            finalTranscript = transcript ?? latestTranscript
            resumeStopWaiterIfNeeded()
            return
        }

        if let error {
            recognitionError = error
            resumeStopWaiterIfNeeded()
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

    private func waitForFinalResult(sessionID: UUID, timeoutMilliseconds: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            guard activeSessionID == sessionID,
                  finalTranscript == nil,
                  recognitionError == nil else {
                continuation.resume()
                return
            }

            stopWaiter = continuation
            stopTimeoutTask?.cancel()
            stopTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(timeoutMilliseconds))
                guard let self, self.activeSessionID == sessionID else { return }
                self.resumeStopWaiterIfNeeded()
            }
        }
    }

    private func resumeStopWaiterIfNeeded() {
        stopTimeoutTask?.cancel()
        stopTimeoutTask = nil
        if let waiter = stopWaiter {
            stopWaiter = nil
            waiter.resume()
        }
    }
}

// MARK: - Supporting Types

private extension SpeechTranscriber {
    nonisolated final class SendableBox<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) {
            self.value = value
        }
    }

    nonisolated final class SessionResources: @unchecked Sendable {
        var audioEngine: AVAudioEngine?
        var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
        var recognitionTask: SFSpeechRecognitionTask?
        var speechRecognizer: SFSpeechRecognizer?
    }
}
