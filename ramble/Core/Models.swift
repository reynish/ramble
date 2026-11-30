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
            return "Keep tone natural, conversational, and concise suitable for chat apps. Avoid stiff corporate salutations unless dictated. Use short paragraphs for brief replies; when consolidating a multi-theme ramble, organize distinct takeaways under concise section headings or bullets matching the target chat app's formatting."
        case .codeEditor:
            return "Preserve technical terms, identifiers, camelCase/snake_case symbol names, CLI flags, and code comments accurately. Prefer concise technical phrasing."
        case .browser:
            return "Use clear, well-punctuated prose appropriate for web forms, search inputs, comments, or web apps."
        case .email:
            return "Format as polished email prose with clear paragraph breaks, proper greeting, and sign-off when appropriate. When consolidating a multi-theme ramble, group distinct topics under clear plain-text section subheadings or bullet points."
        case .document:
            return "Use structured, articulate prose with clean punctuation, headings or bullet lists when clearly enumerated by the speaker or when consolidating a multi-theme ramble."
        case .terminal:
            return "Keep output compact and literal. Preserve command names, flags, paths, and technical terms without adding trailing periods to shell commands."
        case .general:
            return "Clean up filler words, false starts, and repetitions while preserving the speaker's natural voice and exact meaning. Consolidate multi-theme rambles into structured sections with Markdown headings."
        }
    }

    /// Previous built-in default style instructions used to upgrade unmodified persisted profiles cleanly.
    public var legacyDefaultStyleInstructions: Set<String> {
        switch self {
        case .chat:
            return [
                "Keep tone natural, conversational, and concise suitable for Slack/Teams/Messages. Avoid stiff corporate salutations unless dictated. Use short paragraphs.",
                "Keep tone natural, conversational, and concise suitable for Slack/Teams/Messages. Avoid stiff corporate salutations unless dictated. Use short paragraphs for brief replies; when consolidating a long multi-point ramble or debrief, organize distinct takeaways under concise **Bold Markdown** headings or bullets."
            ]
        case .codeEditor:
            return []
        case .browser:
            return [
                "Use clear, well-punctuated prose appropriate for web forms, search inputs, comments, or web apps. Consolidate multi-point rambles into structured Markdown sections when appropriate."
            ]
        case .email:
            return [
                "Format as polished email prose with clear paragraph breaks, proper greeting, and sign-off when appropriate.",
                "Format as polished email prose with clear paragraph breaks, proper greeting, and sign-off when appropriate. When consolidating a long multi-point ramble, organize distinct themes under concise **Bold Markdown** subheadings or bullets."
            ]
        case .document:
            return [
                "Use structured, articulate prose with clean punctuation, headings or bullet lists when clearly enumerated by the speaker.",
                "Use structured, articulate prose with clean punctuation, **Bold Markdown** section headings, or bullet lists—especially when consolidating multi-point rambles or notes."
            ]
        case .terminal:
            return []
        case .general:
            return [
                "Clean up filler words, false starts, and repetitions while preserving the speaker's natural voice and exact meaning.",
                "Clean up filler words, false starts, and repetitions while preserving the speaker's natural voice and meaning. Consolidate long multi-point rambles into structured paragraphs with **Bold Markdown** headings."
            ]
        }
    }
}

nonisolated public struct CapturedAppContext: Codable, Equatable, Sendable {
    public var bundleIdentifier: String?
    public var appName: String?
    public var processIdentifier: Int32?
    public var windowTitle: String?
    public var documentURL: String?
    public var focusedElementRole: String?
    public var focusedElementSubrole: String?
    public var focusedElementLabel: String?
    public var focusedValueExcerpt: String?
    public var selectedText: String?
    /// Nearby UI / chat thread / document text collected from surrounding Accessibility nodes.
    public var conversationContext: String?
    /// Combined surrounding context (nearby thread/UI + focused input draft) for backward-compatible prompt & preview usage.
    public var surroundingText: String?
    /// Human-readable summary of what task the user appears to be performing in the target app.
    public var inferredTask: String?
    /// Number of Accessibility nodes inspected during capture.
    public var accessibilityNodeCount: Int
    public var category: AppCategory

    public init(
        bundleIdentifier: String? = nil,
        appName: String? = nil,
        processIdentifier: Int32? = nil,
        windowTitle: String? = nil,
        documentURL: String? = nil,
        focusedElementRole: String? = nil,
        focusedElementSubrole: String? = nil,
        focusedElementLabel: String? = nil,
        focusedValueExcerpt: String? = nil,
        selectedText: String? = nil,
        conversationContext: String? = nil,
        surroundingText: String? = nil,
        inferredTask: String? = nil,
        accessibilityNodeCount: Int = 0,
        category: AppCategory = .general
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.processIdentifier = processIdentifier
        self.windowTitle = windowTitle
        self.documentURL = documentURL
        self.focusedElementRole = focusedElementRole
        self.focusedElementSubrole = focusedElementSubrole
        self.focusedElementLabel = focusedElementLabel
        self.focusedValueExcerpt = focusedValueExcerpt
        self.selectedText = selectedText
        self.conversationContext = conversationContext
        self.surroundingText = surroundingText
        self.inferredTask = inferredTask
        self.accessibilityNodeCount = accessibilityNodeCount
        self.category = category
    }

    public var hasRichContext: Bool {
        let candidates = [surroundingText, conversationContext, focusedValueExcerpt, selectedText, focusedElementLabel, documentURL]
        return candidates.contains { value in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return !trimmed.isEmpty
        }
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

// MARK: - Evaluation Rubrics & Run Feedback

nonisolated public struct EvaluationRubric: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var criteria: String
    /// `nil` applies across all categories; non-nil scopes rubric to a specific app category.
    public var targetCategory: AppCategory?
    /// Optional bundle identifier scope (e.g. "com.tinyspeck.slackmacgap").
    public var bundleIdentifier: String?
    /// Relative importance from 1 (minor) to 5 (critical).
    public var weight: Int
    public var isEnabled: Bool
    /// When `true`, only injected on structured multi-point ramble candidates (excluded from short dictations, Terminal, and Code Editor).
    public var appliesOnlyToLongRambles: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        criteria: String,
        targetCategory: AppCategory? = nil,
        bundleIdentifier: String? = nil,
        weight: Int = 4,
        isEnabled: Bool = true,
        appliesOnlyToLongRambles: Bool = false
    ) {
        self.id = id
        self.name = name
        self.criteria = criteria
        self.targetCategory = targetCategory
        self.bundleIdentifier = bundleIdentifier
        self.weight = min(5, max(1, weight))
        self.isEnabled = isEnabled
        self.appliesOnlyToLongRambles = appliesOnlyToLongRambles
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, criteria, targetCategory, bundleIdentifier, weight, isEnabled, appliesOnlyToLongRambles
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.criteria = try container.decode(String.self, forKey: .criteria)
        self.targetCategory = try container.decodeIfPresent(AppCategory.self, forKey: .targetCategory)
        self.bundleIdentifier = try container.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        let rawWeight = try container.decode(Int.self, forKey: .weight)
        self.weight = min(5, max(1, rawWeight))
        self.isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        self.appliesOnlyToLongRambles = try container.decodeIfPresent(Bool.self, forKey: .appliesOnlyToLongRambles) ?? false
    }

    public var scopeLabel: String {
        if let bundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !bundle.isEmpty {
            return bundle
        }
        if let targetCategory {
            return targetCategory.displayName
        }
        return "All Apps"
    }

    public static var defaults: [EvaluationRubric] {
        [
            EvaluationRubric(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000001")!,
                name: "Tone & App Register",
                criteria: "Match formality, brevity, and voice to the active app and user task (casual in messaging, polished in email, literal in terminal/code).",
                targetCategory: nil,
                weight: 4,
                isEnabled: true
            ),
            EvaluationRubric(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000002")!,
                name: "Intent & Self-Correction Fidelity",
                criteria: "Preserve speaker meaning and resolve mid-sentence revisions naturally without answering dictated questions or adding commentary.",
                targetCategory: nil,
                weight: 5,
                isEnabled: true
            ),
            EvaluationRubric(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000003")!,
                name: "Context Terms & Proper Nouns",
                criteria: "Use captured Accessibility context (chat participants, window title, selected text, code symbols) to spell names and terms accurately.",
                targetCategory: nil,
                weight: 5,
                isEnabled: true
            ),
            EvaluationRubric(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000004")!,
                name: "Filler & Disfluency Cleanup",
                criteria: "Remove spoken fillers (um, uh, like, you know), stutters, and false starts cleanly while keeping the speaker's authentic voice and concrete details.",
                targetCategory: nil,
                weight: 3,
                isEnabled: true
            ),
            EvaluationRubric(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000005")!,
                name: "Thread Continuity",
                criteria: "Fit seamlessly into the active chat thread without echoing prior messages or adding stiff email salutations/sign-offs.",
                targetCategory: .chat,
                weight: 4,
                isEnabled: true
            ),
            EvaluationRubric(
                id: UUID(uuidString: "20000000-0000-0000-0000-000000000006")!,
                name: "Ramble Consolidation & Markdown Structure",
                criteria: "Consolidate multi-theme rambles into coherent sections using the target app's heading format, fold in late additions, strip self-referential shaping requests, and cleanly finish cut-off trailing clauses without editor commentary.",
                targetCategory: nil,
                weight: 4,
                isEnabled: true,
                appliesOnlyToLongRambles: true
            ),
        ]
    }
}

nonisolated public enum EvaluationRating: String, Codable, CaseIterable, Identifiable, Sendable {
    case good
    case mixed
    case bad

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .good: return "Good"
        case .mixed: return "Needs Tweaks"
        case .bad: return "Bad"
        }
    }

    public var symbolName: String {
        switch self {
        case .good: return "hand.thumbsup.fill"
        case .mixed: return "exclamationmark.bubble.fill"
        case .bad: return "hand.thumbsdown.fill"
        }
    }
}

nonisolated public enum RubricGrade: String, Codable, CaseIterable, Identifiable, Sendable {
    case pass
    case partial
    case fail

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pass: return "Pass"
        case .partial: return "Partial"
        case .fail: return "Fail"
        }
    }

    public var symbolName: String {
        switch self {
        case .pass: return "checkmark.circle.fill"
        case .partial: return "minus.circle.fill"
        case .fail: return "xmark.circle.fill"
        }
    }
}

nonisolated public struct RubricEvaluationItem: Codable, Equatable, Identifiable, Sendable {
    public var rubricID: UUID
    public var rubricName: String
    public var grade: RubricGrade

    public var id: UUID { rubricID }

    public init(rubricID: UUID, rubricName: String, grade: RubricGrade) {
        self.rubricID = rubricID
        self.rubricName = rubricName
        self.grade = grade
    }
}

nonisolated public struct RunEvaluation: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var entryID: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var rating: EvaluationRating
    /// Plain-text user feedback explaining what was good and/or bad in this run.
    public var feedbackNotes: String
    /// Optional corrected/ideal output provided by the user for few-shot tuning.
    public var correctedOutput: String?
    public var rubricGrades: [RubricEvaluationItem]
    public var applyToFutureRuns: Bool

    public init(
        id: UUID = UUID(),
        entryID: UUID,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        rating: EvaluationRating,
        feedbackNotes: String,
        correctedOutput: String? = nil,
        rubricGrades: [RubricEvaluationItem] = [],
        applyToFutureRuns: Bool = true
    ) {
        self.id = id
        self.entryID = entryID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.rating = rating
        self.feedbackNotes = feedbackNotes
        self.correctedOutput = correctedOutput
        self.rubricGrades = rubricGrades
        self.applyToFutureRuns = applyToFutureRuns
    }

    public var hasSubstantiveFeedback: Bool {
        if !feedbackNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let corrected = correctedOutput, !corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return !rubricGrades.isEmpty
    }
}

nonisolated public struct FeedbackExample: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var entryID: UUID
    public var createdAt: Date
    public var appName: String?
    public var appBundleID: String?
    public var appCategory: AppCategory
    public var inferredTask: String?
    public var rawTranscript: String
    public var modelOutput: String
    public var rating: EvaluationRating
    public var feedbackNotes: String
    public var correctedOutput: String?
    public var failedRubrics: [String]
    public var passedRubrics: [String]
    public var relevanceScore: Double

    public init(
        id: UUID = UUID(),
        entryID: UUID,
        createdAt: Date = Date(),
        appName: String? = nil,
        appBundleID: String? = nil,
        appCategory: AppCategory = .general,
        inferredTask: String? = nil,
        rawTranscript: String,
        modelOutput: String,
        rating: EvaluationRating,
        feedbackNotes: String,
        correctedOutput: String? = nil,
        failedRubrics: [String] = [],
        passedRubrics: [String] = [],
        relevanceScore: Double = 0
    ) {
        self.id = id
        self.entryID = entryID
        self.createdAt = createdAt
        self.appName = appName
        self.appBundleID = appBundleID
        self.appCategory = appCategory
        self.inferredTask = inferredTask
        self.rawTranscript = rawTranscript
        self.modelOutput = modelOutput
        self.rating = rating
        self.feedbackNotes = feedbackNotes
        self.correctedOutput = correctedOutput
        self.failedRubrics = failedRubrics
        self.passedRubrics = passedRubrics
        self.relevanceScore = relevanceScore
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
    public var documentURL: String?
    public var focusedElementRole: String?
    public var focusedElementLabel: String?
    public var inferredTask: String?
    public var selectedText: String?
    public var focusedFieldContext: String?
    public var conversationContext: String?
    public var surroundingContext: String?
    public var accessibilityNodeCount: Int
    public var appliedProfileName: String?
    public var appliedStyleInstruction: String?
    public var appliedRubricNames: [String]
    public var appliedVocabulary: [String]
    public var appliedFeedbackCount: Int
    public var backendName: String
    public var modelName: String
    public var durationSeconds: Double
    public var wordCount: Int
    /// Optional semantic similarity score populated during vector search (`0.0 ... 1.0`).
    public var similarityScore: Double?
    /// Optional user evaluation & plain-text feedback attached to this run.
    public var evaluation: RunEvaluation?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        rawTranscript: String,
        refinedText: String,
        appBundleID: String? = nil,
        appName: String? = nil,
        appCategory: AppCategory = .general,
        windowTitle: String? = nil,
        documentURL: String? = nil,
        focusedElementRole: String? = nil,
        focusedElementLabel: String? = nil,
        inferredTask: String? = nil,
        selectedText: String? = nil,
        focusedFieldContext: String? = nil,
        conversationContext: String? = nil,
        surroundingContext: String? = nil,
        accessibilityNodeCount: Int = 0,
        appliedProfileName: String? = nil,
        appliedStyleInstruction: String? = nil,
        appliedRubricNames: [String] = [],
        appliedVocabulary: [String] = [],
        appliedFeedbackCount: Int = 0,
        backendName: String,
        modelName: String,
        durationSeconds: Double,
        wordCount: Int? = nil,
        similarityScore: Double? = nil,
        evaluation: RunEvaluation? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.rawTranscript = rawTranscript
        self.refinedText = refinedText
        self.appBundleID = appBundleID
        self.appName = appName
        self.appCategory = appCategory
        self.windowTitle = windowTitle
        self.documentURL = documentURL
        self.focusedElementRole = focusedElementRole
        self.focusedElementLabel = focusedElementLabel
        self.inferredTask = inferredTask
        self.selectedText = selectedText
        self.focusedFieldContext = focusedFieldContext
        self.conversationContext = conversationContext
        self.surroundingContext = surroundingContext
        self.accessibilityNodeCount = accessibilityNodeCount
        self.appliedProfileName = appliedProfileName
        self.appliedStyleInstruction = appliedStyleInstruction
        self.appliedRubricNames = appliedRubricNames
        self.appliedVocabulary = appliedVocabulary
        self.appliedFeedbackCount = appliedFeedbackCount
        self.backendName = backendName
        self.modelName = modelName
        self.durationSeconds = durationSeconds
        self.wordCount = wordCount ?? refinedText.split(whereSeparator: \.isWhitespace).count
        self.similarityScore = similarityScore
        self.evaluation = evaluation
    }

    public var hasCapturedAccessibilityDetails: Bool {
        let texts = [
            conversationContext,
            surroundingContext,
            focusedFieldContext,
            selectedText,
            focusedElementLabel,
            documentURL,
        ]
        return texts.contains { value in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
            return !trimmed.isEmpty
        }
    }

    public func reconstructedContext() -> CapturedAppContext {
        CapturedAppContext(
            bundleIdentifier: appBundleID,
            appName: appName,
            windowTitle: windowTitle,
            documentURL: documentURL,
            focusedElementRole: focusedElementRole,
            focusedElementLabel: focusedElementLabel,
            focusedValueExcerpt: focusedFieldContext,
            selectedText: selectedText,
            conversationContext: conversationContext,
            surroundingText: surroundingContext,
            inferredTask: inferredTask,
            accessibilityNodeCount: accessibilityNodeCount,
            category: appCategory
        )
    }
}

nonisolated public struct HistoryStats: Equatable, Sendable {
    public var totalEntries: Int
    public var totalWords: Int
    public var totalRecordingSeconds: Double
    public var evaluatedEntries: Int
    public var activeFeedbackLessons: Int

    public init(
        totalEntries: Int = 0,
        totalWords: Int = 0,
        totalRecordingSeconds: Double = 0,
        evaluatedEntries: Int = 0,
        activeFeedbackLessons: Int = 0
    ) {
        self.totalEntries = totalEntries
        self.totalWords = totalWords
        self.totalRecordingSeconds = totalRecordingSeconds
        self.evaluatedEntries = evaluatedEntries
        self.activeFeedbackLessons = activeFeedbackLessons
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
