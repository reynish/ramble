import Foundation
import Libsql

/// Persistent dictation history store backed by local libSQL (with optional Turso embedded-replica sync)
/// and native `F32_BLOB(512)` DiskANN vector indexing for semantic search.
@MainActor
public final class HistoryStore: HistoryStoring {
    public let databasePath: String

    private let database: Database
    private let connection: Connection
    private let embeddingService: any EmbeddingGenerating
    private let isRemoteSyncEnabled: Bool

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

    // MARK: - Schema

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
            embedding F32_BLOB(512)
        );
        CREATE INDEX IF NOT EXISTS idx_dictation_created_at ON dictation_entries(created_at DESC);
        CREATE INDEX IF NOT EXISTS idx_dictation_embedding ON dictation_entries(libsql_vector_idx(embedding));
        """
        try connection.executeBatch(schemaSQL)
    }

    // MARK: - HistoryStoring

    public func save(entry: DictationEntry) throws {
        try mapStorageError {
            let embeddingInput = "\(entry.refinedText)\n\(entry.appName ?? "") \(entry.windowTitle ?? "")"
            let vector = embeddingService.embed(text: embeddingInput)
            let vectorText = EmbeddingService.vectorLiteral(vector)

            let sql = """
            INSERT INTO dictation_entries (
                id, created_at, raw_transcript, refined_text,
                app_bundle_id, app_name, app_category, window_title, surrounding_context,
                backend_name, model_name, duration_seconds, word_count, embedding
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, vector32(?))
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
                vectorText,
            ]

            try connection.execute(sql, params)
        }
    }

    public func fetchRecent(limit: Int, category: AppCategory?) throws -> [DictationEntry] {
        guard limit > 0 else { return [] }

        return try mapStorageError {
            var sql = """
            SELECT id, created_at, raw_transcript, refined_text, app_bundle_id, app_name,
                   app_category, window_title, surrounding_context, backend_name, model_name,
                   duration_seconds, word_count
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
            return try decodeEntries(from: rows, includesSimilarity: false)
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
            SELECT id, created_at, raw_transcript, refined_text, app_bundle_id, app_name,
                   app_category, window_title, surrounding_context, backend_name, model_name,
                   duration_seconds, word_count
            FROM dictation_entries
            WHERE (
                LOWER(refined_text) LIKE LOWER(?) ESCAPE '\\'
                OR LOWER(raw_transcript) LIKE LOWER(?) ESCAPE '\\'
                OR LOWER(COALESCE(app_name, '')) LIKE LOWER(?) ESCAPE '\\'
                OR LOWER(COALESCE(window_title, '')) LIKE LOWER(?) ESCAPE '\\'
            )
            """

            var params: [ValueRepresentable] = [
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
            return try decodeEntries(from: rows, includesSimilarity: false)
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
        // Over-fetch when filtering by category so top-k isn't exhausted by other categories.
        let candidateCount = category == nil ? limit : max(limit * 10, 200)

        do {
            var sql = """
            SELECT d.id, d.created_at, d.raw_transcript, d.refined_text, d.app_bundle_id, d.app_name,
                   d.app_category, d.window_title, d.surrounding_context, d.backend_name, d.model_name,
                   d.duration_seconds, d.word_count,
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
            return try decodeEntries(from: rows, includesSimilarity: true)
        } catch {
            // Gracefully fall back if vector_top_k fails on an empty/uninitialized index.
            return try searchKeyword(query: trimmed, limit: limit, category: category)
        }
    }

    public func delete(id: UUID) throws {
        try mapStorageError {
            try connection.execute("DELETE FROM dictation_entries WHERE id = ?", [id.uuidString])
        }
    }

    public func clearAll() throws {
        try mapStorageError {
            try connection.execute("DELETE FROM dictation_entries", [])
        }
    }

    public func computeStats() throws -> HistoryStats {
        try mapStorageError {
            let sql = """
            SELECT COUNT(*), COALESCE(SUM(word_count), 0), COALESCE(SUM(duration_seconds), 0.0)
            FROM dictation_entries
            """
            let rows = try connection.query(sql, [])
            for row in rows {
                let totalEntries = try extractInt(row, at: 0)
                let totalWords = try extractInt(row, at: 1)
                let totalSeconds = try extractDouble(row, at: 2)
                return HistoryStats(
                    totalEntries: totalEntries,
                    totalWords: totalWords,
                    totalRecordingSeconds: totalSeconds
                )
            }
            return HistoryStats()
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

            let similarityScore: Double?
            if includesSimilarity {
                let distance = try extractDouble(row, at: 13)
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
                    surroundingContext: surroundingContext,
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
