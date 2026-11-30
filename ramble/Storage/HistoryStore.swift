import Foundation
import Libsql

/// Persistent dictation history & evaluation feedback store backed by local libSQL
/// (with optional Turso embedded-replica sync) and native `F32_BLOB(512)` DiskANN vector indexing.
@MainActor
public final class HistoryStore: HistoryStoring {
    public let databasePath: String

    private let database: Database
    private let connection: Connection
    private let embeddingService: any EmbeddingGenerating
    private let isRemoteSyncEnabled: Bool

    private static let entrySelectColumns = """
    id, created_at, raw_transcript, refined_text, app_bundle_id, app_name,
    app_category, window_title, surrounding_context, backend_name, model_name,
    duration_seconds, word_count, document_url, focused_element_role,
    focused_element_label, inferred_task, selected_text, focused_field_context,
    conversation_context, accessibility_node_count, applied_profile_name,
    applied_style_instruction, applied_rubrics_json, applied_feedback_count,
    applied_vocabulary_json
    """

    private static let qualifiedEntrySelectColumns = """
    d.id, d.created_at, d.raw_transcript, d.refined_text, d.app_bundle_id, d.app_name,
    d.app_category, d.window_title, d.surrounding_context, d.backend_name, d.model_name,
    d.duration_seconds, d.word_count, d.document_url, d.focused_element_role,
    d.focused_element_label, d.inferred_task, d.selected_text, d.focused_field_context,
    d.conversation_context, d.accessibility_node_count, d.applied_profile_name,
    d.applied_style_instruction, d.applied_rubrics_json, d.applied_feedback_count,
    d.applied_vocabulary_json
    """

    nonisolated public static func defaultDatabasePath() -> String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Ramble", isDirectory: true)
            .appendingPathComponent("ramble_history.db", isDirectory: false)
            .path
    }

    public init(
        databasePath: String = HistoryStore.defaultDatabasePath(),
        embeddingService: any EmbeddingGenerating = EmbeddingService(),
        tursoConfig: TursoSyncConfig = TursoSyncConfig(),
        tursoAuthToken: String? = nil
    ) throws {
        self.databasePath = databasePath
        self.embeddingService = embeddingService

        let isInMemory = databasePath == ":memory:" || databasePath.hasPrefix("file::memory:")
        if !isInMemory {
            let parentURL = URL(fileURLWithPath: databasePath).deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
            } catch {
                throw RambleError.storageError("Failed to create storage directory: \(error.localizedDescription)")
            }
        }

        let remoteURL = tursoConfig.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let loadedToken = tursoAuthToken ?? KeychainHelper.loadSecret(account: tursoConfig.keychainTokenAccount)
        let resolvedToken = loadedToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let shouldEnableSync = tursoConfig.isEnabled && !isInMemory && !remoteURL.isEmpty && !resolvedToken.isEmpty

        do {
            if shouldEnableSync {
                self.database = try Database(
                    path: databasePath,
                    url: remoteURL,
                    authToken: resolvedToken,
                    syncInterval: 60
                )
                self.isRemoteSyncEnabled = true
            } else {
                self.database = try Database(databasePath)
                self.isRemoteSyncEnabled = false
            }

            self.connection = try self.database.connect()
            try initializeSchema()
        } catch let error as RambleError {
            throw error
        } catch {
            throw RambleError.storageError(error.localizedDescription)
        }
    }

    // MARK: - Schema & Migrations

    private func initializeSchema() throws {
        let schemaSQL = """
        CREATE TABLE IF NOT EXISTS dictation_entries (
            row_id INTEGER PRIMARY KEY AUTOINCREMENT,
            id TEXT NOT NULL UNIQUE,
            created_at REAL NOT NULL,
            raw_transcript TEXT NOT NULL,
            refined_text TEXT NOT NULL,
            app_bundle_id TEXT,
            app_name TEXT,
            app_category TEXT NOT NULL,
            window_title TEXT,
            surrounding_context TEXT,
            backend_name TEXT NOT NULL,
            model_name TEXT NOT NULL,
            duration_seconds REAL NOT NULL,
            word_count INTEGER NOT NULL,
            document_url TEXT,
            focused_element_role TEXT,
            focused_element_label TEXT,
            inferred_task TEXT,
            selected_text TEXT,
            focused_field_context TEXT,
            conversation_context TEXT,
            accessibility_node_count INTEGER NOT NULL DEFAULT 0,
            applied_profile_name TEXT,
            applied_style_instruction TEXT,
            applied_rubrics_json TEXT NOT NULL DEFAULT '[]',
            applied_feedback_count INTEGER NOT NULL DEFAULT 0,
            applied_vocabulary_json TEXT NOT NULL DEFAULT '[]',
            embedding F32_BLOB(512)
        );
        CREATE INDEX IF NOT EXISTS idx_dictation_created_at ON dictation_entries(created_at DESC);
        CREATE INDEX IF NOT EXISTS idx_dictation_embedding ON dictation_entries(libsql_vector_idx(embedding));

        CREATE TABLE IF NOT EXISTS dictation_evaluations (
            row_id INTEGER PRIMARY KEY AUTOINCREMENT,
            id TEXT NOT NULL UNIQUE,
            entry_id TEXT NOT NULL UNIQUE,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            rating TEXT NOT NULL,
            feedback_notes TEXT NOT NULL,
            corrected_output TEXT,
            rubric_grades_json TEXT NOT NULL DEFAULT '[]',
            apply_to_future_runs INTEGER NOT NULL DEFAULT 1,
            app_bundle_id TEXT,
            app_name TEXT,
            app_category TEXT NOT NULL,
            inferred_task TEXT,
            raw_transcript TEXT NOT NULL,
            refined_text TEXT NOT NULL,
            embedding F32_BLOB(512)
        );
        CREATE INDEX IF NOT EXISTS idx_eval_updated_at ON dictation_evaluations(updated_at DESC);
        CREATE INDEX IF NOT EXISTS idx_eval_embedding ON dictation_evaluations(libsql_vector_idx(embedding));
        """
        try connection.executeBatch(schemaSQL)
        try migrateExistingColumnsIfNeeded()
    }

    private func migrateExistingColumnsIfNeeded() throws {
        let existingColumns = try existingColumnNames(in: "dictation_entries")
        let requiredMigrations: [(name: String, definition: String)] = [
            ("document_url", "TEXT"),
            ("focused_element_role", "TEXT"),
            ("focused_element_label", "TEXT"),
            ("inferred_task", "TEXT"),
            ("selected_text", "TEXT"),
            ("focused_field_context", "TEXT"),
            ("conversation_context", "TEXT"),
            ("accessibility_node_count", "INTEGER NOT NULL DEFAULT 0"),
            ("applied_profile_name", "TEXT"),
            ("applied_style_instruction", "TEXT"),
            ("applied_rubrics_json", "TEXT NOT NULL DEFAULT '[]'"),
            ("applied_feedback_count", "INTEGER NOT NULL DEFAULT 0"),
            ("applied_vocabulary_json", "TEXT NOT NULL DEFAULT '[]'"),
        ]

        for column in requiredMigrations where !existingColumns.contains(column.name) {
            try connection.execute(
                "ALTER TABLE dictation_entries ADD COLUMN \(column.name) \(column.definition)",
                []
            )
        }
    }

    private func existingColumnNames(in tableName: String) throws -> Set<String> {
        let rows = try connection.query("PRAGMA table_info(\(tableName))", [])
        var names = Set<String>()
        for row in rows {
            if let colName = try extractString(row, at: 1) {
                names.insert(colName)
            }
        }
        return names
    }

    // MARK: - HistoryStoring

    public func save(entry: DictationEntry) throws {
        try mapStorageError {
            let embeddingInput = [
                entry.refinedText,
                entry.rawTranscript,
                entry.appName ?? "",
                entry.windowTitle ?? "",
                entry.inferredTask ?? "",
                entry.focusedElementLabel ?? "",
            ]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

            let vector = embeddingService.embed(text: embeddingInput)
            let vectorText = EmbeddingService.vectorLiteral(vector)
            let rubricsJSON = encodeJSONString(entry.appliedRubricNames) ?? "[]"
            let vocabularyJSON = encodeJSONString(entry.appliedVocabulary) ?? "[]"

            let sql = """
            INSERT INTO dictation_entries (
                id, created_at, raw_transcript, refined_text,
                app_bundle_id, app_name, app_category, window_title, surrounding_context,
                backend_name, model_name, duration_seconds, word_count,
                document_url, focused_element_role, focused_element_label, inferred_task,
                selected_text, focused_field_context, conversation_context,
                accessibility_node_count, applied_profile_name, applied_style_instruction,
                applied_rubrics_json, applied_feedback_count, applied_vocabulary_json, embedding
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, vector32(?))
            ON CONFLICT(id) DO UPDATE SET
                created_at = excluded.created_at,
                raw_transcript = excluded.raw_transcript,
                refined_text = excluded.refined_text,
                app_bundle_id = excluded.app_bundle_id,
                app_name = excluded.app_name,
                app_category = excluded.app_category,
                window_title = excluded.window_title,
                surrounding_context = excluded.surrounding_context,
                backend_name = excluded.backend_name,
                model_name = excluded.model_name,
                duration_seconds = excluded.duration_seconds,
                word_count = excluded.word_count,
                document_url = excluded.document_url,
                focused_element_role = excluded.focused_element_role,
                focused_element_label = excluded.focused_element_label,
                inferred_task = excluded.inferred_task,
                selected_text = excluded.selected_text,
                focused_field_context = excluded.focused_field_context,
                conversation_context = excluded.conversation_context,
                accessibility_node_count = excluded.accessibility_node_count,
                applied_profile_name = excluded.applied_profile_name,
                applied_style_instruction = excluded.applied_style_instruction,
                applied_rubrics_json = excluded.applied_rubrics_json,
                applied_feedback_count = excluded.applied_feedback_count,
                applied_vocabulary_json = excluded.applied_vocabulary_json,
                embedding = excluded.embedding
            """

            let params: [ValueRepresentable] = [
                entry.id.uuidString,
                entry.createdAt.timeIntervalSince1970,
                entry.rawTranscript,
                entry.refinedText,
                nullableText(entry.appBundleID),
                nullableText(entry.appName),
                entry.appCategory.rawValue,
                nullableText(entry.windowTitle),
                nullableText(entry.surroundingContext),
                entry.backendName,
                entry.modelName,
                entry.durationSeconds,
                entry.wordCount,
                nullableText(entry.documentURL),
                nullableText(entry.focusedElementRole),
                nullableText(entry.focusedElementLabel),
                nullableText(entry.inferredTask),
                nullableText(entry.selectedText),
                nullableText(entry.focusedFieldContext),
                nullableText(entry.conversationContext),
                entry.accessibilityNodeCount,
                nullableText(entry.appliedProfileName),
                nullableText(entry.appliedStyleInstruction),
                rubricsJSON,
                entry.appliedFeedbackCount,
                vocabularyJSON,
                vectorText,
            ]

            try connection.execute(sql, params)
        }

        if let evaluation = entry.evaluation {
            try saveEvaluation(evaluation, for: entry)
        }
    }

    public func fetchRecent(limit: Int, category: AppCategory?) throws -> [DictationEntry] {
        guard limit > 0 else { return [] }

        return try mapStorageError {
            var sql = """
            SELECT \(Self.entrySelectColumns)
            FROM dictation_entries
            """
            var params: [ValueRepresentable] = []

            if let category {
                sql += "\nWHERE app_category = ?"
                params.append(category.rawValue)
            }

            sql += "\nORDER BY created_at DESC\nLIMIT ?"
            params.append(limit)

            let rows = try connection.query(sql, params)
            let decoded = try decodeEntries(from: rows, includesSimilarity: false)
            return try attachEvaluations(to: decoded)
        }
    }

    public func searchKeyword(query: String, limit: Int, category: AppCategory?) throws -> [DictationEntry] {
        guard limit > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return try fetchRecent(limit: limit, category: category)
        }

        return try mapStorageError {
            let escapedPattern = "%\(escapeLikePattern(trimmed))%"
            var sql = """
            SELECT \(Self.entrySelectColumns)
            FROM dictation_entries
            WHERE (
                LOWER(refined_text) LIKE LOWER(?) ESCAPE '\\'
                OR LOWER(raw_transcript) LIKE LOWER(?) ESCAPE '\\'
                OR LOWER(COALESCE(app_name, '')) LIKE LOWER(?) ESCAPE '\\'
                OR LOWER(COALESCE(window_title, '')) LIKE LOWER(?) ESCAPE '\\'
                OR LOWER(COALESCE(inferred_task, '')) LIKE LOWER(?) ESCAPE '\\'
                OR LOWER(COALESCE(conversation_context, '')) LIKE LOWER(?) ESCAPE '\\'
            )
            """

            var params: [ValueRepresentable] = [
                escapedPattern,
                escapedPattern,
                escapedPattern,
                escapedPattern,
                escapedPattern,
                escapedPattern,
            ]

            if let category {
                sql += "\nAND app_category = ?"
                params.append(category.rawValue)
            }

            sql += "\nORDER BY created_at DESC\nLIMIT ?"
            params.append(limit)

            let rows = try connection.query(sql, params)
            let decoded = try decodeEntries(from: rows, includesSimilarity: false)
            return try attachEvaluations(to: decoded)
        }
    }

    public func searchSemantic(query: String, limit: Int, category: AppCategory?) throws -> [DictationEntry] {
        guard limit > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return try fetchRecent(limit: limit, category: category)
        }

        let rowCount = try totalRowCount()
        guard rowCount > 0 else {
            return try searchKeyword(query: trimmed, limit: limit, category: category)
        }

        let queryVector = embeddingService.embed(text: trimmed)
        let vectorText = EmbeddingService.vectorLiteral(queryVector)
        let candidateCount = category == nil ? limit : max(limit * 10, 200)

        do {
            var sql = """
            SELECT \(Self.qualifiedEntrySelectColumns),
                   vector_distance_cos(d.embedding, vector32(?)) AS distance
            FROM vector_top_k('idx_dictation_embedding', vector32(?), ?) AS vt
            JOIN dictation_entries AS d ON d.row_id = vt.id
            """
            var params: [ValueRepresentable] = [
                vectorText,
                vectorText,
                candidateCount,
            ]

            if let category {
                sql += "\nWHERE d.app_category = ?"
                params.append(category.rawValue)
            }

            sql += "\nORDER BY distance ASC, d.created_at DESC\nLIMIT ?"
            params.append(limit)

            let rows = try connection.query(sql, params)
            let decoded = try decodeEntries(from: rows, includesSimilarity: true)
            return try attachEvaluations(to: decoded)
        } catch {
            return try searchKeyword(query: trimmed, limit: limit, category: category)
        }
    }

    // MARK: - Evaluations & Feedback Retrieval

    public func saveEvaluation(_ evaluation: RunEvaluation, for entry: DictationEntry) throws {
        try mapStorageError {
            let embeddingInput = [
                entry.rawTranscript,
                entry.inferredTask ?? "",
                entry.appName ?? "",
                evaluation.feedbackNotes,
                evaluation.correctedOutput ?? "",
            ]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

            let vector = embeddingService.embed(text: embeddingInput)
            let vectorText = EmbeddingService.vectorLiteral(vector)
            let gradesJSON = encodeJSONString(evaluation.rubricGrades) ?? "[]"
            let cleanedCorrected = evaluation.correctedOutput?
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let sql = """
            INSERT INTO dictation_evaluations (
                id, entry_id, created_at, updated_at, rating, feedback_notes,
                corrected_output, rubric_grades_json, apply_to_future_runs,
                app_bundle_id, app_name, app_category, inferred_task,
                raw_transcript, refined_text, embedding
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, vector32(?))
            ON CONFLICT(entry_id) DO UPDATE SET
                updated_at = excluded.updated_at,
                rating = excluded.rating,
                feedback_notes = excluded.feedback_notes,
                corrected_output = excluded.corrected_output,
                rubric_grades_json = excluded.rubric_grades_json,
                apply_to_future_runs = excluded.apply_to_future_runs,
                app_bundle_id = excluded.app_bundle_id,
                app_name = excluded.app_name,
                app_category = excluded.app_category,
                inferred_task = excluded.inferred_task,
                raw_transcript = excluded.raw_transcript,
                refined_text = excluded.refined_text,
                embedding = excluded.embedding
            """

            let params: [ValueRepresentable] = [
                evaluation.id.uuidString,
                entry.id.uuidString,
                evaluation.createdAt.timeIntervalSince1970,
                evaluation.updatedAt.timeIntervalSince1970,
                evaluation.rating.rawValue,
                evaluation.feedbackNotes.trimmingCharacters(in: .whitespacesAndNewlines),
                nullableText((cleanedCorrected?.isEmpty == false) ? cleanedCorrected : nil),
                gradesJSON,
                evaluation.applyToFutureRuns ? 1 : 0,
                nullableText(entry.appBundleID),
                nullableText(entry.appName),
                entry.appCategory.rawValue,
                nullableText(entry.inferredTask),
                entry.rawTranscript,
                entry.refinedText,
                vectorText,
            ]

            try connection.execute(sql, params)
        }
    }

    public func deleteEvaluation(entryID: UUID) throws {
        try mapStorageError {
            try connection.execute(
                "DELETE FROM dictation_evaluations WHERE entry_id = ?",
                [entryID.uuidString]
            )
        }
    }

    public func fetchFeedbackExamples(limit: Int, category: AppCategory?) throws -> [FeedbackExample] {
        guard limit > 0 else { return [] }

        return try mapStorageError {
            var sql = """
            SELECT id, entry_id, updated_at, rating, feedback_notes, corrected_output,
                   rubric_grades_json, apply_to_future_runs, app_bundle_id, app_name,
                   app_category, inferred_task, raw_transcript, refined_text
            FROM dictation_evaluations
            """
            var params: [ValueRepresentable] = []

            if let category {
                sql += "\nWHERE app_category = ?"
                params.append(category.rawValue)
            }

            sql += "\nORDER BY updated_at DESC\nLIMIT ?"
            params.append(limit)

            let rows = try connection.query(sql, params)
            return try decodeFeedbackExamples(from: rows, includesDistance: false)
        }
    }

    public func fetchRelevantFeedback(
        rawTranscript: String,
        context: CapturedAppContext,
        limit: Int
    ) throws -> [FeedbackExample] {
        guard limit > 0 else { return [] }

        let queryText = [
            rawTranscript,
            context.inferredTask ?? "",
            context.appName ?? "",
            context.windowTitle ?? "",
            context.focusedElementLabel ?? "",
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n")

        let queryVector = embeddingService.embed(text: queryText)
        let vectorText = EmbeddingService.vectorLiteral(queryVector)

        let candidates: [FeedbackExample] = try mapStorageError {
            do {
                let sql = """
                SELECT id, entry_id, updated_at, rating, feedback_notes, corrected_output,
                       rubric_grades_json, apply_to_future_runs, app_bundle_id, app_name,
                       app_category, inferred_task, raw_transcript, refined_text,
                       vector_distance_cos(embedding, vector32(?)) AS distance
                FROM dictation_evaluations
                WHERE apply_to_future_runs = 1
                ORDER BY updated_at DESC
                LIMIT 100
                """
                let rows = try connection.query(sql, [vectorText])
                return try decodeFeedbackExamples(from: rows, includesDistance: true)
            } catch {
                let sql = """
                SELECT id, entry_id, updated_at, rating, feedback_notes, corrected_output,
                       rubric_grades_json, apply_to_future_runs, app_bundle_id, app_name,
                       app_category, inferred_task, raw_transcript, refined_text
                FROM dictation_evaluations
                WHERE apply_to_future_runs = 1
                ORDER BY updated_at DESC
                LIMIT 100
                """
                let rows = try connection.query(sql, [])
                return try decodeFeedbackExamples(from: rows, includesDistance: false)
            }
        }

        let targetBundle = context.bundleIdentifier?.lowercased()
        let scored = candidates.compactMap { item -> FeedbackExample? in
            let hasNotes = !item.feedbackNotes.isEmpty
            let hasCorrection = (item.correctedOutput?.isEmpty == false)
            let hasRubricSignal = !item.failedRubrics.isEmpty || !item.passedRubrics.isEmpty
            let isApprovedExample = (item.rating == .good)
            guard hasNotes || hasCorrection || hasRubricSignal || isApprovedExample else {
                return nil
            }

            var score = item.relevanceScore
            if let targetBundle,
               !targetBundle.isEmpty,
               item.appBundleID?.lowercased() == targetBundle {
                score += 0.35
            }
            if item.appCategory == context.category {
                score += 0.20
            }
            if hasNotes || hasCorrection {
                score += 0.15
            }

            var updated = item
            updated.relevanceScore = score
            return updated
        }

        let sorted = scored.sorted { lhs, rhs in
            if abs(lhs.relevanceScore - rhs.relevanceScore) > 0.01 {
                return lhs.relevanceScore > rhs.relevanceScore
            }
            return lhs.createdAt > rhs.createdAt
        }

        return Array(sorted.prefix(limit))
    }

    public func delete(id: UUID) throws {
        try mapStorageError {
            try connection.execute("DELETE FROM dictation_evaluations WHERE entry_id = ?", [id.uuidString])
            try connection.execute("DELETE FROM dictation_entries WHERE id = ?", [id.uuidString])
        }
    }

    public func clearAll() throws {
        try mapStorageError {
            try connection.execute("DELETE FROM dictation_evaluations", [])
            try connection.execute("DELETE FROM dictation_entries", [])
        }
    }

    public func computeStats() throws -> HistoryStats {
        try mapStorageError {
            var totalEntries = 0
            var totalWords = 0
            var totalSeconds = 0.0
            var evaluatedCount = 0
            var activeLessonsCount = 0

            let entryRows = try connection.query(
                "SELECT COUNT(*), COALESCE(SUM(word_count), 0), COALESCE(SUM(duration_seconds), 0.0) FROM dictation_entries",
                []
            )
            for row in entryRows {
                totalEntries = try extractInt(row, at: 0)
                totalWords = try extractInt(row, at: 1)
                totalSeconds = try extractDouble(row, at: 2)
            }

            let evalRows = try connection.query(
                "SELECT COUNT(*), COALESCE(SUM(CASE WHEN apply_to_future_runs = 1 THEN 1 ELSE 0 END), 0) FROM dictation_evaluations",
                []
            )
            for row in evalRows {
                evaluatedCount = try extractInt(row, at: 0)
                activeLessonsCount = try extractInt(row, at: 1)
            }

            return HistoryStats(
                totalEntries: totalEntries,
                totalWords: totalWords,
                totalRecordingSeconds: totalSeconds,
                evaluatedEntries: evaluatedCount,
                activeFeedbackLessons: activeLessonsCount
            )
        }
    }

    /// Triggers an immediate embedded-replica sync with Turso if remote sync is configured.
    public func syncIfConfigured() throws {
        guard isRemoteSyncEnabled else { return }
        try mapStorageError {
            try database.sync()
        }
    }

    // MARK: - Private Helpers

    private func totalRowCount() throws -> Int {
        try mapStorageError {
            let rows = try connection.query("SELECT COUNT(*) FROM dictation_entries", [])
            for row in rows {
                return try extractInt(row, at: 0)
            }
            return 0
        }
    }

    private func attachEvaluations(to entries: [DictationEntry]) throws -> [DictationEntry] {
        guard !entries.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: entries.count).joined(separator: ", ")
        let sql = """
        SELECT id, entry_id, created_at, updated_at, rating, feedback_notes,
               corrected_output, rubric_grades_json, apply_to_future_runs
        FROM dictation_evaluations
        WHERE entry_id IN (\(placeholders))
        """
        let params: [ValueRepresentable] = entries.map { $0.id.uuidString as ValueRepresentable }
        let rows = try connection.query(sql, params)

        var evaluationsByEntryID: [UUID: RunEvaluation] = [:]
        for row in rows {
            let id = UUID(uuidString: try extractString(row, at: 0) ?? "") ?? UUID()
            guard let entryIDStr = try extractString(row, at: 1),
                  let entryID = UUID(uuidString: entryIDStr) else {
                continue
            }
            let createdAt = Date(timeIntervalSince1970: try extractDouble(row, at: 2))
            let updatedAt = Date(timeIntervalSince1970: try extractDouble(row, at: 3))
            let ratingRaw = try extractString(row, at: 4) ?? EvaluationRating.good.rawValue
            let rating = EvaluationRating(rawValue: ratingRaw) ?? .good
            let feedbackNotes = try extractString(row, at: 5) ?? ""
            let correctedOutput = try extractString(row, at: 6)
            let gradesJSON = try extractString(row, at: 7) ?? "[]"
            let applyToFuture = (try extractInt(row, at: 8)) != 0
            let grades = decodeJSON([RubricEvaluationItem].self, from: gradesJSON) ?? []

            evaluationsByEntryID[entryID] = RunEvaluation(
                id: id,
                entryID: entryID,
                createdAt: createdAt,
                updatedAt: updatedAt,
                rating: rating,
                feedbackNotes: feedbackNotes,
                correctedOutput: correctedOutput,
                rubricGrades: grades,
                applyToFutureRuns: applyToFuture
            )
        }

        return entries.map { entry in
            var copy = entry
            copy.evaluation = evaluationsByEntryID[entry.id]
            return copy
        }
    }

    private func decodeEntries<S: Sequence>(from rows: S, includesSimilarity: Bool) throws -> [DictationEntry] where S.Element == Row {
        var entries: [DictationEntry] = []
        for row in rows {
            let idString = try extractString(row, at: 0) ?? ""
            let id = UUID(uuidString: idString) ?? UUID()
            let createdAtSeconds = try extractDouble(row, at: 1)
            let rawTranscript = try extractString(row, at: 2) ?? ""
            let refinedText = try extractString(row, at: 3) ?? ""
            let appBundleID = try extractString(row, at: 4)
            let appName = try extractString(row, at: 5)
            let categoryRaw = try extractString(row, at: 6) ?? AppCategory.general.rawValue
            let category = AppCategory(rawValue: categoryRaw) ?? .general
            let windowTitle = try extractString(row, at: 7)
            let surroundingContext = try extractString(row, at: 8)
            let backendName = try extractString(row, at: 9) ?? ""
            let modelName = try extractString(row, at: 10) ?? ""
            let durationSeconds = try extractDouble(row, at: 11)
            let wordCount = try extractInt(row, at: 12)
            let documentURL = try extractString(row, at: 13)
            let focusedElementRole = try extractString(row, at: 14)
            let focusedElementLabel = try extractString(row, at: 15)
            let inferredTask = try extractString(row, at: 16)
            let selectedText = try extractString(row, at: 17)
            let focusedFieldContext = try extractString(row, at: 18)
            let conversationContext = try extractString(row, at: 19)
            let accessibilityNodeCount = try extractInt(row, at: 20)
            let appliedProfileName = try extractString(row, at: 21)
            let appliedStyleInstruction = try extractString(row, at: 22)
            let appliedRubricsJSON = try extractString(row, at: 23) ?? "[]"
            let appliedFeedbackCount = try extractInt(row, at: 24)
            let appliedVocabularyJSON = try extractString(row, at: 25) ?? "[]"

            let appliedRubricNames = decodeJSON([String].self, from: appliedRubricsJSON) ?? []
            let appliedVocabulary = decodeJSON([String].self, from: appliedVocabularyJSON) ?? []

            let similarityScore: Double?
            if includesSimilarity {
                let distance = try extractDouble(row, at: 26)
                if distance.isFinite {
                    similarityScore = max(0.0, min(1.0, 1.0 - distance))
                } else {
                    similarityScore = nil
                }
            } else {
                similarityScore = nil
            }

            entries.append(
                DictationEntry(
                    id: id,
                    createdAt: Date(timeIntervalSince1970: createdAtSeconds),
                    rawTranscript: rawTranscript,
                    refinedText: refinedText,
                    appBundleID: appBundleID,
                    appName: appName,
                    appCategory: category,
                    windowTitle: windowTitle,
                    documentURL: documentURL,
                    focusedElementRole: focusedElementRole,
                    focusedElementLabel: focusedElementLabel,
                    inferredTask: inferredTask,
                    selectedText: selectedText,
                    focusedFieldContext: focusedFieldContext,
                    conversationContext: conversationContext,
                    surroundingContext: surroundingContext,
                    accessibilityNodeCount: accessibilityNodeCount,
                    appliedProfileName: appliedProfileName,
                    appliedStyleInstruction: appliedStyleInstruction,
                    appliedRubricNames: appliedRubricNames,
                    appliedVocabulary: appliedVocabulary,
                    appliedFeedbackCount: appliedFeedbackCount,
                    backendName: backendName,
                    modelName: modelName,
                    durationSeconds: durationSeconds,
                    wordCount: wordCount,
                    similarityScore: similarityScore
                )
            )
        }
        return entries
    }

    private func decodeFeedbackExamples<S: Sequence>(from rows: S, includesDistance: Bool) throws -> [FeedbackExample] where S.Element == Row {
        var items: [FeedbackExample] = []
        for row in rows {
            let id = UUID(uuidString: try extractString(row, at: 0) ?? "") ?? UUID()
            let entryID = UUID(uuidString: try extractString(row, at: 1) ?? "") ?? UUID()
            let updatedAt = Date(timeIntervalSince1970: try extractDouble(row, at: 2))
            let ratingRaw = try extractString(row, at: 3) ?? EvaluationRating.good.rawValue
            let rating = EvaluationRating(rawValue: ratingRaw) ?? .good
            let feedbackNotes = try extractString(row, at: 4) ?? ""
            let correctedOutput = try extractString(row, at: 5)
            let gradesJSON = try extractString(row, at: 6) ?? "[]"
            let appBundleID = try extractString(row, at: 8)
            let appName = try extractString(row, at: 9)
            let categoryRaw = try extractString(row, at: 10) ?? AppCategory.general.rawValue
            let category = AppCategory(rawValue: categoryRaw) ?? .general
            let inferredTask = try extractString(row, at: 11)
            let rawTranscript = try extractString(row, at: 12) ?? ""
            let refinedText = try extractString(row, at: 13) ?? ""

            let grades = decodeJSON([RubricEvaluationItem].self, from: gradesJSON) ?? []
            let failedRubrics = grades
                .filter { $0.grade == .fail || $0.grade == .partial }
                .map { "\($0.rubricName) (\($0.grade.displayName))" }
            let passedRubrics = grades
                .filter { $0.grade == .pass }
                .map(\.rubricName)

            let similarity: Double
            if includesDistance {
                let distance = try extractDouble(row, at: 14)
                similarity = distance.isFinite ? max(0.0, min(1.0, 1.0 - distance)) : 0.5
            } else {
                similarity = 0.5
            }

            items.append(
                FeedbackExample(
                    id: id,
                    entryID: entryID,
                    createdAt: updatedAt,
                    appName: appName,
                    appBundleID: appBundleID,
                    appCategory: category,
                    inferredTask: inferredTask,
                    rawTranscript: rawTranscript,
                    modelOutput: refinedText,
                    rating: rating,
                    feedbackNotes: feedbackNotes,
                    correctedOutput: correctedOutput,
                    failedRubrics: failedRubrics,
                    passedRubrics: passedRubrics,
                    relevanceScore: similarity
                )
            )
        }
        return items
    }

    private func encodeJSONString<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func decodeJSON<T: Decodable>(_ type: T.Type, from json: String) -> T? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func nullableText(_ value: String?) -> ValueRepresentable {
        value.map { $0 as ValueRepresentable } ?? Value.null
    }

    private func escapeLikePattern(_ query: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(query.count)
        for char in query {
            if char == "\\" || char == "%" || char == "_" {
                escaped.append("\\")
            }
            escaped.append(char)
        }
        return escaped
    }

    private func extractString(_ row: Row, at index: Int32) throws -> String? {
        switch try row.get(index) {
        case .text(let value):
            return value
        case .null:
            return nil
        case .integer(let value):
            return String(value)
        case .real(let value):
            return String(value)
        case .blob(let data):
            return String(data: data, encoding: .utf8)
        }
    }

    private func extractInt(_ row: Row, at index: Int32) throws -> Int {
        switch try row.get(index) {
        case .integer(let value):
            return Int(value)
        case .real(let value):
            return Int(value)
        case .text(let value):
            return Int(value) ?? 0
        case .null, .blob:
            return 0
        }
    }

    private func extractDouble(_ row: Row, at index: Int32) throws -> Double {
        switch try row.get(index) {
        case .real(let value):
            return value
        case .integer(let value):
            return Double(value)
        case .text(let value):
            return Double(value) ?? 0.0
        case .null, .blob:
            return 0.0
        }
    }

    private func mapStorageError<T>(_ work: () throws -> T) throws -> T {
        do {
            return try work()
        } catch let error as RambleError {
            throw error
        } catch {
            throw RambleError.storageError(error.localizedDescription)
        }
    }
}
