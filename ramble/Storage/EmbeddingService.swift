import Foundation
import NaturalLanguage

/// Thread-safe lock box so non-Sendable Apple `NLEmbedding` instances can be
/// lazily loaded and invoked safely from a `Sendable` `EmbeddingService`.
nonisolated private final class NLEmbeddingCache: @unchecked Sendable {
    private let lock = NSLock()
    private var didLoadSentence = false
    private var cachedSentenceEmbedding: NLEmbedding?
    private var didLoadWord = false
    private var cachedWordEmbedding: NLEmbedding?

    func sentenceVector(for text: String) -> [Double]? {
        lock.lock()
        defer { lock.unlock() }

        if !didLoadSentence {
            cachedSentenceEmbedding = NLEmbedding.sentenceEmbedding(for: .english)
            didLoadSentence = true
        }
        return cachedSentenceEmbedding?.vector(for: text)
    }

    func wordVectors(for tokens: [String]) -> [[Double]] {
        lock.lock()
        defer { lock.unlock() }

        if !didLoadWord {
            cachedWordEmbedding = NLEmbedding.wordEmbedding(for: .english)
            didLoadWord = true
        }
        guard let wordEmbedding = cachedWordEmbedding else { return [] }

        var vectors: [[Double]] = []
        vectors.reserveCapacity(tokens.count)
        for token in tokens {
            if let vector = wordEmbedding.vector(for: token) {
                vectors.append(vector)
            } else {
                let lower = token.lowercased()
                if lower != token, let vector = wordEmbedding.vector(for: lower) {
                    vectors.append(vector)
                }
            }
        }
        return vectors
    }
}

/// On-device semantic text embedder producing normalized 512-dimensional `Float` vectors
/// for libSQL `F32_BLOB(512)` storage and cosine similarity search.
nonisolated public final class EmbeddingService: EmbeddingGenerating, Sendable {
    public let dimension: Int = DictationEntry.embeddingDimension

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private let cache = NLEmbeddingCache()

    public init() {}

    /// Generates an L2-normalized `dimension`-length embedding vector for `text`.
    /// Falls back cleanly from Apple's sentence embedding to word mean-pooling and
    /// finally deterministic signed feature hashing when NLP assets are unavailable.
    private static let singlePassMaxCharacters = 450

    public func embed(text: String) -> [Float] {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return unitFallbackVector()
        }

        // Apple's NLEmbedding.sentenceEmbedding truncates multi-paragraph inputs silently to the opening clause;
        // embed short entries/queries in a single pass and mean-pool ~400-char sentence spans on long rambles.
        if normalized.count <= Self.singlePassMaxCharacters,
           let sentenceVector = cache.sentenceVector(for: normalized),
           let fitted = fitAndNormalize(sentenceVector) {
            return fitted
        }

        let sentences = extractSentences(normalized, limit: 40)
        if !sentences.isEmpty {
            var sentenceVectors: [[Double]] = []
            sentenceVectors.reserveCapacity(sentences.count)
            for sentence in sentences {
                if let vec = cache.sentenceVector(for: sentence) {
                    sentenceVectors.append(vec)
                }
            }
            if let pooled = meanPool(sentenceVectors),
               let fitted = fitAndNormalize(pooled) {
                return fitted
            }
        }

        let tokens = extractWordTokens(from: normalized)
        if !tokens.isEmpty {
            let wordVectors = cache.wordVectors(for: tokens)
            if let pooled = meanPool(wordVectors),
               let fitted = fitAndNormalize(pooled) {
                return fitted
            }
        }

        return deterministicHashedVector(for: normalized, tokens: tokens)
    }

    /// Formats a float vector as a libSQL-compatible vector literal (`"[0.123456,-0.234567,...]"`),
    /// replacing any non-finite values (`NaN`, `Inf`) with `0`.
    public static func vectorLiteral(_ vector: [Float]) -> String {
        let formatted = vector.map { value -> String in
            let safeValue = value.isFinite ? value : 0.0
            return String(format: "%.6f", locale: posixLocale, safeValue)
        }
        return "[\(formatted.joined(separator: ","))]"
    }

    // MARK: - Private Helpers

    private func unitFallbackVector() -> [Float] {
        var vector = [Float](repeating: 0, count: dimension)
        if dimension > 0 {
            vector[0] = 1.0
        }
        return vector
    }

    private func extractSentences(_ text: String, limit: Int) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let sentence = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty {
                sentences.append(sentence)
            }
            return sentences.count < limit
        }
        return sentences
    }

    private func extractWordTokens(from text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var tokens: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let token = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty {
                tokens.append(token)
            }
            return true
        }
        return tokens
    }

    private func meanPool(_ vectors: [[Double]]) -> [Double]? {
        guard let first = vectors.first, !first.isEmpty else { return nil }
        let width = first.count
        var sum = [Double](repeating: 0, count: width)
        var validCount = 0

        for vec in vectors where vec.count == width {
            var allFinite = true
            for value in vec where !value.isFinite {
                allFinite = false
                break
            }
            guard allFinite else { continue }
            for index in 0..<width {
                sum[index] += vec[index]
            }
            validCount += 1
        }

        guard validCount > 0 else { return nil }
        let divisor = Double(validCount)
        return sum.map { $0 / divisor }
    }

    private func fitAndNormalize(_ raw: [Double]) -> [Float]? {
        guard !raw.isEmpty, dimension > 0 else { return nil }

        var fitted = [Float](repeating: 0, count: dimension)
        if raw.count <= dimension {
            for (index, value) in raw.enumerated() where value.isFinite {
                fitted[index] = Float(value)
            }
        } else {
            // Fold excess dimensions rather than truncating so no signal is dropped.
            for (index, value) in raw.enumerated() where value.isFinite {
                fitted[index % dimension] += Float(value)
            }
        }

        return l2Normalize(fitted)
    }

    private func l2Normalize(_ vector: [Float]) -> [Float]? {
        var sumSquares: Double = 0
        for value in vector {
            guard value.isFinite else { return nil }
            let d = Double(value)
            sumSquares += d * d
        }

        let norm = sumSquares.squareRoot()
        guard norm > 1e-8 else { return nil }

        let scale = Float(1.0 / norm)
        return vector.map { $0 * scale }
    }

    /// Deterministic 512-dim signed feature hashing using FNV-1a 64-bit hashes over
    /// word unigrams, word bigrams, and character 3-grams.
    private func deterministicHashedVector(for text: String, tokens: [String]) -> [Float] {
        var vector = [Float](repeating: 0, count: dimension)
        let lowercased = text.lowercased()
        let lowerTokens = tokens.isEmpty
            ? lowercased.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            : tokens.map { $0.lowercased() }

        for token in lowerTokens where !token.isEmpty {
            addHashedFeature("w:\(token)", weight: 2.0, to: &vector)

            // Per-token padded character 3-grams preserve morphological similarity.
            let padded = "^\(token)$"
            let chars = Array(padded)
            if chars.count >= 3 {
                for i in 0...(chars.count - 3) {
                    let trigram = String(chars[i..<(i + 3)])
                    addHashedFeature("c3:\(trigram)", weight: 1.0, to: &vector)
                }
            }
        }

        if lowerTokens.count >= 2 {
            for i in 0..<(lowerTokens.count - 1) {
                let bigram = "\(lowerTokens[i])_\(lowerTokens[i + 1])"
                addHashedFeature("b:\(bigram)", weight: 1.5, to: &vector)
            }
        }

        // Fallback character 3-grams across full normalized text if no alphanumeric tokens were found.
        if lowerTokens.isEmpty {
            let chars = Array("^\(lowercased)$")
            if chars.count >= 3 {
                for i in 0...(chars.count - 3) {
                    let trigram = String(chars[i..<(i + 3)])
                    addHashedFeature("c3:\(trigram)", weight: 1.0, to: &vector)
                }
            } else {
                addHashedFeature("raw:\(lowercased)", weight: 1.0, to: &vector)
            }
        }

        return l2Normalize(vector) ?? unitFallbackVector()
    }

    private func addHashedFeature(_ feature: String, weight: Float, to vector: inout [Float]) {
        guard dimension > 0 else { return }
        let hash = fnv1a64(feature)
        let index = Int(hash % UInt64(dimension))
        let sign: Float = ((hash >> 63) & 1) == 0 ? 1.0 : -1.0
        vector[index] += sign * weight
    }

    /// 64-bit FNV-1a hash (stable across processes and platforms unlike Swift's randomized `Hasher`).
    private func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x00000100000001b3
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= prime
        }
        return hash
    }
}
