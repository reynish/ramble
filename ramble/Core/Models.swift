import Carbon
import CoreGraphics
import Foundation

// MARK: - App Category & Context

nonisolated public enum AppCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case chat
    case codeEditor
    case browser
    case email
    case document
    case terminal
    case general

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .chat: return "Chat & Messaging"
        case .codeEditor: return "Code Editor & IDE"
        case .browser: return "Web Browser"
        case .email: return "Email"
        case .document: return "Document & Notes"
        case .terminal: return "Terminal & Shell"
        case .general: return "General"
        }
    }

    public var symbolName: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right.fill"
        case .codeEditor: return "chevron.left.forwardslash.chevron.right"
        case .browser: return "globe"
        case .email: return "envelope.fill"
        case .document: return "doc.text.fill"
        case .terminal: return "terminal.fill"
        case .general: return "app.fill"
        }
    }

    public var defaultStyleInstruction: String {
        switch self {
        case .chat:
            return "Keep tone natural, conversational, and concise suitable for Slack/Teams/Messages. Avoid stiff corporate salutations unless dictated. Use short paragraphs."
        case .codeEditor:
            return "Preserve technical terms, identifiers, camelCase/snake_case symbol names, CLI flags, and code comments accurately. Prefer concise technical phrasing."
        case .browser:
            return "Use clear, well-punctuated prose appropriate for web forms, search inputs, comments, or web apps."
        case .email:
            return "Format as polished email prose with clear paragraph breaks, proper greeting, and sign-off when appropriate."
        case .document:
            return "Use structured, articulate prose with clean punctuation, headings or bullet lists when clearly enumerated by the speaker."
        case .terminal:
            return "Keep output compact and literal. Preserve command names, flags, paths, and technical terms without adding trailing periods to shell commands."
        case .general:
            return "Clean up filler words, false starts, and repetitions while preserving the speaker's natural voice and exact meaning."
        }
    }
}

nonisolated public struct CapturedAppContext: Codable, Equatable, Sendable {
    public var bundleIdentifier: String?
    public var appName: String?
    public var processIdentifier: Int32?
    public var windowTitle: String?
    public var focusedElementRole: String?
    public var selectedText: String?
    public var surroundingText: String?
    public var category: AppCategory

    public init(
        bundleIdentifier: String? = nil,
        appName: String? = nil,
        processIdentifier: Int32? = nil,
        windowTitle: String? = nil,
        focusedElementRole: String? = nil,
        selectedText: String? = nil,
        surroundingText: String? = nil,
        category: AppCategory = .general
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.processIdentifier = processIdentifier
        self.windowTitle = windowTitle
        self.focusedElementRole = focusedElementRole
        self.selectedText = selectedText
        self.surroundingText = surroundingText
        self.category = category
    }

    public var hasRichContext: Bool {
        if let s = surroundingText, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let sel = selectedText, !sel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }
}

nonisolated public struct AppWritingProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// Optional specific bundle ID (e.g., "com.tinyspeck.slackmacgap"). If empty/nil, applies to `category`.
    public var bundleIdentifier: String?
    public var displayName: String
    public var category: AppCategory
    public var styleInstruction: String
    public var customVocabulary: [String]
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        bundleIdentifier: String? = nil,
        displayName: String,
        category: AppCategory,
        styleInstruction: String,
        customVocabulary: [String] = [],
        isEnabled: Bool = true
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.category = category
        self.styleInstruction = styleInstruction
        self.customVocabulary = customVocabulary
        self.isEnabled = isEnabled
    }

    public static var defaults: [AppWritingProfile] {
        AppCategory.allCases.map { category in
            AppWritingProfile(
                bundleIdentifier: nil,
                displayName: category.displayName,
                category: category,
                styleInstruction: category.defaultStyleInstruction,
                customVocabulary: [],
                isEnabled: true
            )
        }
    }
}

// MARK: - AI Backends

nonisolated public enum AIBackendKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case localCLI
    case customServer
    case cloudAPI

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .localCLI: return "Local AI CLI Tool"
        case .customServer: return "Local Model Server (URL)"
        case .cloudAPI: return "Cloud Provider API"
        }
    }

    public var subtitle: String {
        switch self {
        case .localCLI: return "Reuse existing local subscriptions (e.g. Claude Code, Codex CLI)"
        case .customServer: return "Connect via custom endpoint (e.g. Ollama, LiteLLM, LM Studio)"
        case .cloudAPI: return "Use API key for OpenAI, Anthropic, OpenRouter, Kimi/Moonshot"
        }
    }
}

nonisolated public enum CloudProviderPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAI
    case anthropic
    case openRouter
    case moonshotKimi
    case customOpenAICompatible

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic (Claude)"
        case .openRouter: return "OpenRouter"
        case .moonshotKimi: return "Kimi / Moonshot AI"
        case .customOpenAICompatible: return "Custom OpenAI-Compatible"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .moonshotKimi: return "https://api.moonshot.ai/v1"
        case .customOpenAICompatible: return "https://api.openai.com/v1"
        }
    }

    public var defaultModel: String {
        switch self {
        case .openAI: return "gpt-4o-mini"
        case .anthropic: return "claude-3-5-haiku-latest"
        case .openRouter: return "openai/gpt-4o-mini"
        case .moonshotKimi: return "kimi-k2-0711-preview"
        case .customOpenAICompatible: return "gpt-4o-mini"
        }
    }
}

nonisolated public struct AIBackendConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: AIBackendKind
    public var cloudPreset: CloudProviderPreset
    public var baseURL: String
    public var model: String
    /// Executable path or command name for `.localCLI`, e.g. `/opt/homebrew/bin/claude` or `claude`.
    public var cliExecutablePath: String
    /// Arguments passed before prompt or with `{{PROMPT}}` placeholder. If `{{PROMPT}}` is absent, prompt is piped via stdin.
    public var cliArguments: [String]
    /// Keychain account identifier used to look up API key securely.
    public var keychainAccount: String
    public var timeoutSeconds: Double
    public var temperature: Double

    public init(
        id: UUID = UUID(),
        name: String,
        kind: AIBackendKind,
        cloudPreset: CloudProviderPreset = .openAI,
        baseURL: String = "",
        model: String = "",
        cliExecutablePath: String = "claude",
        cliArguments: [String] = ["-p", "--output-format", "text"],
        keychainAccount: String? = nil,
        timeoutSeconds: Double = 25,
        temperature: Double = 0.2
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.cloudPreset = cloudPreset
        self.baseURL = baseURL
        self.model = model
        self.cliExecutablePath = cliExecutablePath
        self.cliArguments = cliArguments
        self.keychainAccount = keychainAccount ?? "backend-\(id.uuidString)"
        self.timeoutSeconds = timeoutSeconds
        self.temperature = temperature
    }

    public static var starterPresets: [AIBackendConfig] {
        [
            AIBackendConfig(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
                name: "Claude CLI (Local Subscription)",
                kind: .localCLI,
                model: "haiku",
                cliExecutablePath: "/opt/homebrew/bin/claude",
                cliArguments: ["-p", "--model", "haiku", "--output-format", "text"],
                timeoutSeconds: 30
            ),
            AIBackendConfig(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000002")!,
                name: "Ollama (Local Server)",
                kind: .customServer,
                baseURL: "http://127.0.0.1:11434/v1",
                model: "llama3.2",
                timeoutSeconds: 25
            ),
            AIBackendConfig(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000003")!,
                name: "LiteLLM Proxy (Local/Team URL)",
                kind: .customServer,
                baseURL: "http://127.0.0.1:4000/v1",
                model: "gpt-4o-mini",
                timeoutSeconds: 25
            ),
            AIBackendConfig(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000004")!,
                name: "OpenAI API",
                kind: .cloudAPI,
                cloudPreset: .openAI,
                baseURL: CloudProviderPreset.openAI.defaultBaseURL,
                model: CloudProviderPreset.openAI.defaultModel
            ),
            AIBackendConfig(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000005")!,
                name: "OpenRouter API",
                kind: .cloudAPI,
                cloudPreset: .openRouter,
                baseURL: CloudProviderPreset.openRouter.defaultBaseURL,
                model: CloudProviderPreset.openRouter.defaultModel
            ),
            AIBackendConfig(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000006")!,
                name: "Kimi / Moonshot API",
                kind: .cloudAPI,
                cloudPreset: .moonshotKimi,
                baseURL: CloudProviderPreset.moonshotKimi.defaultBaseURL,
                model: CloudProviderPreset.moonshotKimi.defaultModel
            ),
        ]
    }
}

nonisolated public struct ConnectionTestResult: Equatable, Sendable {
    public var succeeded: Bool
    public var latencyMilliseconds: Int
    public var message: String
    public var discoveredModels: [String]

    public init(
        succeeded: Bool,
        latencyMilliseconds: Int,
        message: String,
        discoveredModels: [String] = []
    ) {
        self.succeeded = succeeded
        self.latencyMilliseconds = latencyMilliseconds
        self.message = message
        self.discoveredModels = discoveredModels
    }
}

// MARK: - Hotkey Configuration

nonisolated public enum HotkeyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case pushToTalk
    case toggle

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pushToTalk: return "Push-to-Talk (Hold)"
        case .toggle: return "Toggle (Press Start / Stop)"
        }
    }

    public var explanation: String {
        switch self {
        case .pushToTalk:
            return "Hold hotkey to listen; release to transcribe, refine, and insert."
        case .toggle:
            return "Press hotkey once to start recording, press again to finish (Esc cancels)."
        }
    }
}

nonisolated public struct HotkeyShortcut: Codable, Equatable, Sendable {
    /// Virtual key code (e.g. `kVK_RightOption` = 61, `kVK_Space` = 49).
    public var keyCode: UInt16
    /// Raw `CGEventFlags` bitmask for required modifiers when `isModifierOnly == false`.
    public var modifierFlagsRaw: UInt64
    /// True when triggered by a single modifier key such as Right Option (`kVK_RightOption`).
    public var isModifierOnly: Bool
    public var displayLabel: String

    public init(
        keyCode: UInt16,
        modifierFlagsRaw: UInt64 = 0,
        isModifierOnly: Bool = false,
        displayLabel: String
    ) {
        self.keyCode = keyCode
        self.modifierFlagsRaw = modifierFlagsRaw
        self.isModifierOnly = isModifierOnly
        self.displayLabel = displayLabel
    }

    /// Default push-to-talk shortcut: Right Option (`⌥`).
    public static let defaultRightOption = HotkeyShortcut(
        keyCode: UInt16(kVK_RightOption),
        modifierFlagsRaw: 0,
        isModifierOnly: true,
        displayLabel: "Right ⌥ Option"
    )

    /// Popular key-combo alternative: Option + Space (`⌥Space`).
    public static let optionSpace = HotkeyShortcut(
        keyCode: UInt16(kVK_Space),
        modifierFlagsRaw: CGEventFlags.maskAlternate.rawValue,
        isModifierOnly: false,
        displayLabel: "⌥ Space"
    )

    /// Control + Space (`⌃Space`) alternative.
    public static let controlSpace = HotkeyShortcut(
        keyCode: UInt16(kVK_Space),
        modifierFlagsRaw: CGEventFlags.maskControl.rawValue,
        isModifierOnly: false,
        displayLabel: "⌃ Space"
    )

    /// Right Command (`⌘`) modifier-only alternative.
    public static let rightCommand = HotkeyShortcut(
        keyCode: UInt16(kVK_RightCommand),
        modifierFlagsRaw: 0,
        isModifierOnly: true,
        displayLabel: "Right ⌘ Command"
    )

    public static let presets: [HotkeyShortcut] = [
        .defaultRightOption,
        .optionSpace,
        .controlSpace,
        .rightCommand,
    ]
}

// MARK: - Dictation History & Pipeline State

nonisolated public struct DictationEntry: Codable, Equatable, Identifiable, Sendable {
    public static let embeddingDimension: Int = 512

    public var id: UUID
    public var createdAt: Date
    public var rawTranscript: String
    public var refinedText: String
    public var appBundleID: String?
    public var appName: String?
    public var appCategory: AppCategory
    public var windowTitle: String?
    public var surroundingContext: String?
    public var backendName: String
    public var modelName: String
    public var durationSeconds: Double
    public var wordCount: Int
    /// Optional semantic similarity score populated during vector search (`0.0 ... 1.0`).
    public var similarityScore: Double?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        rawTranscript: String,
        refinedText: String,
        appBundleID: String? = nil,
        appName: String? = nil,
        appCategory: AppCategory = .general,
        windowTitle: String? = nil,
        surroundingContext: String? = nil,
        backendName: String,
        modelName: String,
        durationSeconds: Double,
        wordCount: Int? = nil,
        similarityScore: Double? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.rawTranscript = rawTranscript
        self.refinedText = refinedText
        self.appBundleID = appBundleID
        self.appName = appName
        self.appCategory = appCategory
        self.windowTitle = windowTitle
        self.surroundingContext = surroundingContext
        self.backendName = backendName
        self.modelName = modelName
        self.durationSeconds = durationSeconds
        self.wordCount = wordCount ?? refinedText.split(whereSeparator: \.isWhitespace).count
        self.similarityScore = similarityScore
    }
}

nonisolated public struct HistoryStats: Equatable, Sendable {
    public var totalEntries: Int
    public var totalWords: Int
    public var totalRecordingSeconds: Double

    public init(totalEntries: Int = 0, totalWords: Int = 0, totalRecordingSeconds: Double = 0) {
        self.totalEntries = totalEntries
        self.totalWords = totalWords
        self.totalRecordingSeconds = totalRecordingSeconds
    }

    public var estimatedMinutesSaved: Double {
        // Average typing ~40 WPM vs speaking ~140 WPM
        let typingMinutes = Double(totalWords) / 40.0
        let speakingMinutes = totalRecordingSeconds / 60.0
        return max(0, typingMinutes - speakingMinutes)
    }
}

nonisolated public enum PipelineState: Equatable, Sendable {
    case idle
    case recording(audioLevel: Float, partialTranscript: String, targetApp: String?)
    case transcribing(targetApp: String?)
    case refining(rawTranscript: String, backendName: String, targetApp: String?)
    case inserting(refinedText: String, targetApp: String?)
    case completed(refinedText: String)
    case error(String)

    public var isActive: Bool {
        switch self {
        case .idle, .completed, .error:
            return false
        case .recording, .transcribing, .refining, .inserting:
            return true
        }
    }
}

nonisolated public struct TursoSyncConfig: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var remoteURL: String
    public var keychainTokenAccount: String

    public init(
        isEnabled: Bool = false,
        remoteURL: String = "",
        keychainTokenAccount: String = "turso-sync-auth-token"
    ) {
        self.isEnabled = isEnabled
        self.remoteURL = remoteURL
        self.keychainTokenAccount = keychainTokenAccount
    }
}
