import Foundation
import Security

// MARK: - Service Protocols

@MainActor
public protocol HotkeyMonitoring: AnyObject {
    var shortcut: HotkeyShortcut { get set }
    var mode: HotkeyMode { get set }
    var isMonitoring: Bool { get }
    var onRecordingStartRequested: (() -> Void)? { get set }
    var onRecordingStopRequested: (() -> Void)? { get set }
    var onRecordingCancelRequested: (() -> Void)? { get set }

    func startMonitoring()
    func stopMonitoring()
    func syncRecordingState(isActive: Bool)
}

@MainActor
public protocol SpeechTranscribing: AnyObject {
    var isRecording: Bool { get }
    var onPartialTranscript: ((String) -> Void)? { get set }
    var onAudioLevel: ((Float) -> Void)? { get set }

    func requestPermissions() async -> Bool
    func startRecording(localeIdentifier: String) async throws
    func stopRecording() async throws -> String
    func cancelRecording()
}

@MainActor
public protocol ContextCapturing: AnyObject {
    var isAccessibilityTrusted: Bool { get }
    func promptForAccessibilityPermission()
    func captureActiveContext() -> CapturedAppContext
}

@MainActor
public protocol TextInserting: AnyObject {
    @discardableResult
    func insertText(_ text: String, into context: CapturedAppContext) async throws -> Bool
}

public protocol TranscriptRefining: Sendable {
    func refine(
        rawTranscript: String,
        context: CapturedAppContext,
        profile: AppWritingProfile?,
        rubrics: [EvaluationRubric],
        feedbackExamples: [FeedbackExample],
        additionalVocabulary: [String],
        backend: AIBackendConfig,
        useFallbackCleanupOnFailure: Bool
    ) async throws -> String

    func refine(
        rawTranscript: String,
        context: CapturedAppContext,
        profile: AppWritingProfile?,
        rubrics: [EvaluationRubric],
        feedbackExamples: [FeedbackExample],
        backend: AIBackendConfig,
        useFallbackCleanupOnFailure: Bool
    ) async throws -> String

    func testConnection(backend: AIBackendConfig) async -> ConnectionTestResult
}

public extension TranscriptRefining {
    func refine(
        rawTranscript: String,
        context: CapturedAppContext,
        profile: AppWritingProfile?,
        rubrics: [EvaluationRubric],
        feedbackExamples: [FeedbackExample],
        additionalVocabulary: [String],
        backend: AIBackendConfig,
        useFallbackCleanupOnFailure: Bool
    ) async throws -> String {
        try await refine(
            rawTranscript: rawTranscript,
            context: context,
            profile: profile,
            rubrics: rubrics,
            feedbackExamples: feedbackExamples,
            backend: backend,
            useFallbackCleanupOnFailure: useFallbackCleanupOnFailure
        )
    }

    func refine(
        rawTranscript: String,
        context: CapturedAppContext,
        profile: AppWritingProfile?,
        backend: AIBackendConfig,
        useFallbackCleanupOnFailure: Bool
    ) async throws -> String {
        try await refine(
            rawTranscript: rawTranscript,
            context: context,
            profile: profile,
            rubrics: [],
            feedbackExamples: [],
            additionalVocabulary: [],
            backend: backend,
            useFallbackCleanupOnFailure: useFallbackCleanupOnFailure
        )
    }
}

public protocol EmbeddingGenerating: Sendable {
    var dimension: Int { get }
    func embed(text: String) -> [Float]
}

@MainActor
public protocol HistoryStoring: AnyObject {
    func save(entry: DictationEntry) throws
    func fetchRecent(limit: Int, category: AppCategory?) throws -> [DictationEntry]
    func searchKeyword(query: String, limit: Int, category: AppCategory?) throws -> [DictationEntry]
    func searchSemantic(query: String, limit: Int, category: AppCategory?) throws -> [DictationEntry]
    func saveEvaluation(_ evaluation: RunEvaluation, for entry: DictationEntry) throws
    func deleteEvaluation(entryID: UUID) throws
    func fetchFeedbackExamples(limit: Int, category: AppCategory?) throws -> [FeedbackExample]
    func fetchRelevantFeedback(
        rawTranscript: String,
        context: CapturedAppContext,
        limit: Int
    ) throws -> [FeedbackExample]
    func delete(id: UUID) throws
    func clearAll() throws
    func computeStats() throws -> HistoryStats
}

// MARK: - Errors

nonisolated public enum RambleError: LocalizedError, Sendable {
    case microphonePermissionDenied
    case speechPermissionDenied
    case speechRecognizerUnavailable
    case emptyTranscript
    case missingAPIKey(backendName: String)
    case cliExecutableNotFound(path: String)
    case cliExecutionFailed(exitCode: Int32, stderr: String)
    case networkError(String)
    case invalidServerResponse(statusCode: Int, body: String)
    case timeout(seconds: Double)
    case storageError(String)
    case insertionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Microphone permission denied. Grant access in System Settings > Privacy & Security > Microphone."
        case .speechPermissionDenied:
            return "Speech Recognition permission denied. Grant access in System Settings > Privacy & Security > Speech Recognition."
        case .speechRecognizerUnavailable:
            return "macOS Speech recognizer is currently unavailable for the selected language."
        case .emptyTranscript:
            return "No speech detected during recording."
        case .missingAPIKey(let backendName):
            return "Missing API key for \(backendName). Add an API key in AI Backends settings."
        case .cliExecutableNotFound(let path):
            return "Local CLI tool not found at '\(path)'."
        case .cliExecutionFailed(let code, let stderr):
            return "Local CLI exited with code \(code): \(stderr)"
        case .networkError(let msg):
            return "Network request failed: \(msg)"
        case .invalidServerResponse(let statusCode, let body):
            return "AI backend returned HTTP \(statusCode): \(body)"
        case .timeout(let seconds):
            return "AI backend timed out after \(Int(seconds))s."
        case .storageError(let msg):
            return "History database error: \(msg)"
        case .insertionFailed(let msg):
            return "Could not insert text into target app: \(msg)"
        }
    }
}

// MARK: - Keychain Helper

nonisolated public enum KeychainHelper {
    public static let serviceName = "com.ramble.dictation.credentials"

    @discardableResult
    public static func saveSecret(_ secret: String, account: String) -> Bool {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            deleteSecret(account: account)
            return true
        }
        guard let data = trimmed.data(using: .utf8) else { return false }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)

        var insertQuery = query
        insertQuery[kSecValueData as String] = data
        insertQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(insertQuery as CFDictionary, nil)
        return status == errSecSuccess
    }

    public static func loadSecret(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public static func hasSecret(account: String) -> Bool {
        guard let val = loadSecret(account: account) else { return false }
        return !val.isEmpty
    }

    public static func deleteSecret(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
