import Foundation
import Observation

@Observable
@MainActor
public final class AppSettingsStore {
    private enum Keys {
        static let hotkeyMode = "ramble.hotkeyMode"
        static let hotkeyShortcut = "ramble.hotkeyShortcut"
        static let speechLocale = "ramble.speechLocale"
        static let backends = "ramble.backends"
        static let selectedBackendID = "ramble.selectedBackendID"
        static let writingProfiles = "ramble.writingProfiles"
        static let evaluationRubrics = "ramble.evaluationRubrics"
        static let migratedDefaultRubricIDs = "ramble.migratedDefaultRubricIDs"
        static let fallbackCleanup = "ramble.fallbackCleanup"
        static let autoInsertText = "ramble.autoInsertText"
        static let tursoSync = "ramble.tursoSync"
    }

    private let defaults: UserDefaults

    public var hotkeyMode: HotkeyMode {
        didSet { defaults.set(hotkeyMode.rawValue, forKey: Keys.hotkeyMode) }
    }

    public var hotkeyShortcut: HotkeyShortcut {
        didSet { saveCodable(hotkeyShortcut, key: Keys.hotkeyShortcut) }
    }

    public var speechLocaleIdentifier: String {
        didSet { defaults.set(speechLocaleIdentifier, forKey: Keys.speechLocale) }
    }

    public var backends: [AIBackendConfig] {
        didSet { saveCodable(backends, key: Keys.backends) }
    }

    public var selectedBackendID: UUID {
        didSet { defaults.set(selectedBackendID.uuidString, forKey: Keys.selectedBackendID) }
    }

    public var writingProfiles: [AppWritingProfile] {
        didSet { saveCodable(writingProfiles, key: Keys.writingProfiles) }
    }

    public var evaluationRubrics: [EvaluationRubric] {
        didSet { saveCodable(evaluationRubrics, key: Keys.evaluationRubrics) }
    }

    public var useFallbackCleanupOnFailure: Bool {
        didSet { defaults.set(useFallbackCleanupOnFailure, forKey: Keys.fallbackCleanup) }
    }

    public var autoInsertText: Bool {
        didSet { defaults.set(autoInsertText, forKey: Keys.autoInsertText) }
    }

    public var tursoSyncConfig: TursoSyncConfig {
        didSet { saveCodable(tursoSyncConfig, key: Keys.tursoSync) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if let rawMode = defaults.string(forKey: Keys.hotkeyMode),
           let mode = HotkeyMode(rawValue: rawMode) {
            self.hotkeyMode = mode
        } else {
            self.hotkeyMode = .pushToTalk
        }

        self.hotkeyShortcut = Self.loadCodable(HotkeyShortcut.self, from: defaults, key: Keys.hotkeyShortcut)
            ?? .defaultRightOption

        self.speechLocaleIdentifier = defaults.string(forKey: Keys.speechLocale)
            ?? Locale.current.identifier

        let loadedBackends = Self.loadCodable([AIBackendConfig].self, from: defaults, key: Keys.backends)
            ?? Self.detectStarterBackends()
        self.backends = loadedBackends

        if let idStr = defaults.string(forKey: Keys.selectedBackendID),
           let id = UUID(uuidString: idStr),
           loadedBackends.contains(where: { $0.id == id }) {
            self.selectedBackendID = id
        } else {
            self.selectedBackendID = Self.pickInitialBackendID(from: loadedBackends)
        }

        if let persistedProfiles = Self.loadCodable([AppWritingProfile].self, from: defaults, key: Keys.writingProfiles) {
            let (migratedProfiles, profilesChanged) = Self.migratePersistedProfiles(persistedProfiles)
            self.writingProfiles = migratedProfiles
            if profilesChanged {
                Self.encodeAndSave(migratedProfiles, to: defaults, key: Keys.writingProfiles)
            }
        } else {
            self.writingProfiles = AppWritingProfile.defaults
        }

        if let persistedRubrics = Self.loadCodable([EvaluationRubric].self, from: defaults, key: Keys.evaluationRubrics) {
            let previouslyMigrated = Set(defaults.stringArray(forKey: Keys.migratedDefaultRubricIDs) ?? Self.legacyV1DefaultRubricIDs)
            let (migratedRubrics, rubricsChanged) = Self.migratePersistedRubrics(
                persistedRubrics,
                previouslyMigratedIDs: previouslyMigrated
            )
            self.evaluationRubrics = migratedRubrics
            if rubricsChanged {
                Self.encodeAndSave(migratedRubrics, to: defaults, key: Keys.evaluationRubrics)
            }
        } else {
            self.evaluationRubrics = EvaluationRubric.defaults
        }
        defaults.set(EvaluationRubric.defaults.map(\.id.uuidString), forKey: Keys.migratedDefaultRubricIDs)

        if defaults.object(forKey: Keys.fallbackCleanup) != nil {
            self.useFallbackCleanupOnFailure = defaults.bool(forKey: Keys.fallbackCleanup)
        } else {
            self.useFallbackCleanupOnFailure = true
        }

        if defaults.object(forKey: Keys.autoInsertText) != nil {
            self.autoInsertText = defaults.bool(forKey: Keys.autoInsertText)
        } else {
            self.autoInsertText = true
        }

        self.tursoSyncConfig = Self.loadCodable(TursoSyncConfig.self, from: defaults, key: Keys.tursoSync)
            ?? TursoSyncConfig()
    }

    public var activeBackend: AIBackendConfig {
        if let match = backends.first(where: { $0.id == selectedBackendID }) {
            return match
        }
        return backends.first ?? AIBackendConfig.starterPresets[0]
    }

    public func profile(for context: CapturedAppContext) -> AppWritingProfile? {
        if let bundleID = context.bundleIdentifier, !bundleID.isEmpty {
            if let exact = writingProfiles.first(where: {
                $0.isEnabled && ($0.bundleIdentifier?.caseInsensitiveCompare(bundleID) == .orderedSame)
            }) {
                return exact
            }
        }
        return writingProfiles.first(where: {
            $0.isEnabled && ($0.bundleIdentifier == nil || $0.bundleIdentifier?.isEmpty == true) && $0.category == context.category
        })
    }

    public func activeRubrics(for context: CapturedAppContext, rawTranscript: String? = nil) -> [EvaluationRubric] {
        let effectiveCategory = profile(for: context)?.category ?? context.category
        let isRambleCandidate: Bool
        if let rawTranscript {
            isRambleCandidate = PromptBuilder.isStructuredRambleCandidate(
                rawTranscript: rawTranscript,
                category: effectiveCategory
            )
        } else {
            isRambleCandidate = effectiveCategory != .terminal && effectiveCategory != .codeEditor
        }

        return evaluationRubrics.filter { rubric in
            guard rubric.isEnabled else { return false }
            if rubric.appliesOnlyToLongRambles && !isRambleCandidate {
                return false
            }
            if let rubricBundle = rubric.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rubricBundle.isEmpty {
                guard let contextBundle = context.bundleIdentifier else { return false }
                return rubricBundle.caseInsensitiveCompare(contextBundle) == .orderedSame
            }
            if let targetCategory = rubric.targetCategory {
                return targetCategory == context.category
            }
            return true
        }
    }

    public func upsertBackend(_ backend: AIBackendConfig) {
        if let idx = backends.firstIndex(where: { $0.id == backend.id }) {
            backends[idx] = backend
        } else {
            backends.append(backend)
        }
    }

    public func deleteBackend(id: UUID) {
        guard backends.count > 1 else { return }
        KeychainHelper.deleteSecret(account: backends.first(where: { $0.id == id })?.keychainAccount ?? "")
        backends.removeAll { $0.id == id }
        if selectedBackendID == id, let first = backends.first {
            selectedBackendID = first.id
        }
    }

    public func upsertProfile(_ profile: AppWritingProfile) {
        if let idx = writingProfiles.firstIndex(where: { $0.id == profile.id }) {
            writingProfiles[idx] = profile
        } else {
            writingProfiles.append(profile)
        }
    }

    public func deleteProfile(id: UUID) {
        writingProfiles.removeAll { $0.id == id }
    }

    public func appendRuleToMatchingProfile(_ ruleText: String, for context: CapturedAppContext) {
        let cleaned = ruleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        if let matched = profile(for: context),
           let idx = writingProfiles.firstIndex(where: { $0.id == matched.id }) {
            let current = writingProfiles[idx].styleInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
            if !current.contains(cleaned) {
                writingProfiles[idx].styleInstruction = current.isEmpty ? cleaned : "\(current)\n- \(cleaned)"
            }
            return
        }

        let newProfile = AppWritingProfile(
            bundleIdentifier: context.bundleIdentifier,
            displayName: context.appName ?? context.category.displayName,
            category: context.category,
            styleInstruction: "\(context.category.defaultStyleInstruction)\n- \(cleaned)"
        )
        writingProfiles.append(newProfile)
    }

    public func upsertRubric(_ rubric: EvaluationRubric) {
        if let idx = evaluationRubrics.firstIndex(where: { $0.id == rubric.id }) {
            evaluationRubrics[idx] = rubric
        } else {
            evaluationRubrics.append(rubric)
        }
    }

    public func deleteRubric(id: UUID) {
        evaluationRubrics.removeAll { $0.id == id }
    }

    public func resetDefaultRubrics() {
        evaluationRubrics = EvaluationRubric.defaults
        defaults.set(EvaluationRubric.defaults.map(\.id.uuidString), forKey: Keys.migratedDefaultRubricIDs)
    }

    // MARK: - Helpers

    private static let legacyV1DefaultRubricIDs: [String] = [
        "20000000-0000-0000-0000-000000000001",
        "20000000-0000-0000-0000-000000000002",
        "20000000-0000-0000-0000-000000000003",
        "20000000-0000-0000-0000-000000000004",
        "20000000-0000-0000-0000-000000000005",
    ]

    private static func migratePersistedProfiles(
        _ profiles: [AppWritingProfile]
    ) -> (profiles: [AppWritingProfile], changed: Bool) {
        var updated = profiles
        var changed = false
        for idx in updated.indices {
            let bundle = updated[idx].bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard bundle.isEmpty else { continue }
            let trimmedStyle = updated[idx].styleInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
            if updated[idx].category.legacyDefaultStyleInstructions.contains(trimmedStyle) {
                updated[idx].styleInstruction = updated[idx].category.defaultStyleInstruction
                changed = true
            }
        }
        return (updated, changed)
    }

    private static func migratePersistedRubrics(
        _ rubrics: [EvaluationRubric],
        previouslyMigratedIDs: Set<String>
    ) -> (rubrics: [EvaluationRubric], changed: Bool) {
        var updated = rubrics
        var changed = false
        let existingIDs = Set(updated.map(\.id))

        // Upgrade ramble-scoping flag on built-in rubric 0006 if saved before appliesOnlyToLongRambles existed.
        if let consolidateID = UUID(uuidString: "20000000-0000-0000-0000-000000000006"),
           let idx = updated.firstIndex(where: { $0.id == consolidateID }),
           !updated[idx].appliesOnlyToLongRambles {
            updated[idx].appliesOnlyToLongRambles = true
            changed = true
        }

        for builtIn in EvaluationRubric.defaults where !existingIDs.contains(builtIn.id) {
            guard !previouslyMigratedIDs.contains(builtIn.id.uuidString) else { continue }
            updated.append(builtIn)
            changed = true
        }
        return (updated, changed)
    }

    private static func encodeAndSave<T: Encodable>(_ value: T, to defaults: UserDefaults, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private func saveCodable<T: Encodable>(_ value: T, key: String) {
        Self.encodeAndSave(value, to: defaults, key: key)
    }

    private static func loadCodable<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func detectStarterBackends() -> [AIBackendConfig] {
        var presets = AIBackendConfig.starterPresets
        let candidateClaudePaths = [
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            (NSHomeDirectory() as NSString).appendingPathComponent(".local/bin/claude"),
        ]
        if let foundClaude = candidateClaudePaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }),
           let idx = presets.firstIndex(where: { $0.kind == .localCLI }) {
            presets[idx].cliExecutablePath = foundClaude
        }
        return presets
    }

    private static func pickInitialBackendID(from backends: [AIBackendConfig]) -> UUID {
        if let cli = backends.first(where: {
            $0.kind == .localCLI && FileManager.default.isExecutableFile(atPath: $0.cliExecutablePath)
        }) {
            return cli.id
        }
        return backends.first?.id ?? UUID()
    }
}
