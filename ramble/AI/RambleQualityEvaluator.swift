import Foundation

/// Evaluates whether refined dictation output satisfies Ramble's structural, editorial,
/// proper-noun, near-miss cleanup, and cutoff-completion quality criteria for long-form rambles.
nonisolated public enum RambleQualityEvaluator {
    public struct ThemeRequirement: Sendable, Equatable {
        public let name: String
        /// At least one keyword/phrase in `anyOf` must appear (case-insensitive) in the output.
        public let anyOf: [String]

        public init(name: String, anyOf: [String]) {
            self.name = name
            self.anyOf = anyOf
        }
    }

    public struct EvaluationReport: Sendable, Equatable {
        public let markdownHeadingCount: Int
        public let headingsFound: [String]
        public let missingThemes: [String]
        public let missingProperNouns: [String]
        public let leakedNearMisses: [String]
        public let leakedMetaScaffolding: [String]
        public let leakedAssistantCommentary: [String]
        public let hasDanglingCutoffEnding: Bool
        public let missingCutoffResolution: Bool
        public let wordCount: Int
        public let minimumHeadingCount: Int

        public var passedAllChecks: Bool {
            markdownHeadingCount >= minimumHeadingCount
                && missingThemes.isEmpty
                && missingProperNouns.isEmpty
                && leakedNearMisses.isEmpty
                && leakedMetaScaffolding.isEmpty
                && leakedAssistantCommentary.isEmpty
                && !hasDanglingCutoffEnding
                && !missingCutoffResolution
                && wordCount > 0
        }

        public var failureReasons: [String] {
            var reasons: [String] = []
            if markdownHeadingCount < minimumHeadingCount {
                reasons.append("Expected at least \(minimumHeadingCount) section headings, found \(markdownHeadingCount).")
            }
            if !missingThemes.isEmpty {
                reasons.append("Missing consolidated themes: \(missingThemes.joined(separator: ", ")).")
            }
            if !missingProperNouns.isEmpty {
                reasons.append("Missing expected proper nouns/terms: \(missingProperNouns.joined(separator: ", ")).")
            }
            if !leakedNearMisses.isEmpty {
                reasons.append("Unresolved ASR phonetic near-misses still present: \(leakedNearMisses.joined(separator: ", ")).")
            }
            if !leakedMetaScaffolding.isEmpty {
                reasons.append("Leaked spoken editorial meta-requests: \(leakedMetaScaffolding.joined(separator: ", ")).")
            }
            if !leakedAssistantCommentary.isEmpty {
                reasons.append("Leaked AI assistant commentary: \(leakedAssistantCommentary.joined(separator: ", ")).")
            }
            if hasDanglingCutoffEnding {
                reasons.append("Output ends with an unfinished/cut-off trailing clause.")
            }
            if missingCutoffResolution {
                reasons.append("Final section dropped the cut-off thought instead of completing it.")
            }
            return reasons
        }
    }

    public static func evaluateStructuredRamble(
        output: String,
        rawTranscript: String,
        minimumHeadings: Int = 3,
        requiredThemes: [ThemeRequirement] = [],
        expectedProperNouns: [String] = [],
        forbiddenNearMisses: [String] = [],
        requiredCutoffResolutionKeywords: [String] = [],
        additionalForbiddenPhrases: [String] = []
    ) -> EvaluationReport {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedLower = normalizeTypography(trimmed).lowercased()
        let headings = extractMarkdownHeadings(from: trimmed)

        let missingThemes = requiredThemes.compactMap { theme -> String? in
            let matched = theme.anyOf.contains { candidate in
                normalizedLower.contains(normalizeTypography(candidate).lowercased())
            }
            return matched ? nil : theme.name
        }

        let missingProperNouns = expectedProperNouns.filter { noun in
            !normalizeTypography(trimmed).localizedCaseInsensitiveContains(normalizeTypography(noun))
        }

        let leakedNearMisses = forbiddenNearMisses.filter { nearMiss in
            normalizedLower.contains(normalizeTypography(nearMiss).lowercased())
        }

        let defaultMetaScaffolding = [
            "can you shape this",
            "can you put this into",
            "can you format this",
            "shape this as a message",
            "shape this into a message",
            "i wanted to add that",
            "oh, i wanted to add",
            "oh i wanted to add",
        ] + additionalForbiddenPhrases

        let leakedMeta = defaultMetaScaffolding.filter { phrase in
            normalizedLower.contains(normalizeTypography(phrase).lowercased())
        }

        let rawLower = normalizeTypography(rawTranscript).lowercased()
        let commentaryPatterns = [
            "here is the cleaned",
            "here's the cleaned",
            "here is a structured",
            "here's a structured",
            "here is a cleaner",
            "here's a cleaner",
            "your last sentence cut off",
            "the last sentence cut off",
            "your dictation cut off",
            "the transcript cut off",
            "so i completed that thought",
            "i completed that final thought",
            "i completed the cut-off",
            "let me know if you want a tighter version",
            "let me know if you'd like a tighter version",
            "let me know if you'd like any changes",
            "let me know if you had a different finish in mind",
            "feel free to adjust",
            "want me to tighten",
        ]
        var leakedCommentary = commentaryPatterns.filter { phrase in
            normalizedLower.contains(phrase) && !rawLower.contains(phrase)
        }

        // Catch standalone "Note: ... cut off" editor footnotes
        for line in trimmed.components(separatedBy: .newlines) {
            let lineLower = normalizeTypography(line)
                .trimmingCharacters(in: CharacterSet(charactersIn: " *_()[]"))
                .lowercased()
            if lineLower.hasPrefix("note:"),
               (lineLower.contains("cut off") || lineLower.contains("mid-sentence") || lineLower.contains("mid sentence")),
               !rawLower.contains("note:") {
                leakedCommentary.append("note: <cutoff footnote>")
                break
            }
        }

        let words = trimmed.split(whereSeparator: \.isWhitespace)
        let dangling = hasIncompleteTrailingClause(trimmed)

        let missingCutoffResolution: Bool
        if requiredCutoffResolutionKeywords.isEmpty {
            missingCutoffResolution = false
        } else {
            let tailWindow = String(normalizedLower.suffix(420))
            let matchedTail = requiredCutoffResolutionKeywords.contains { keyword in
                tailWindow.contains(normalizeTypography(keyword).lowercased())
            }
            missingCutoffResolution = !matchedTail
        }

        return EvaluationReport(
            markdownHeadingCount: headings.count,
            headingsFound: headings,
            missingThemes: missingThemes,
            missingProperNouns: missingProperNouns,
            leakedNearMisses: leakedNearMisses,
            leakedMetaScaffolding: leakedMeta,
            leakedAssistantCommentary: leakedCommentary,
            hasDanglingCutoffEnding: dangling,
            missingCutoffResolution: missingCutoffResolution,
            wordCount: words.count,
            minimumHeadingCount: minimumHeadings
        )
    }

    /// Extracts CommonMark ATX headings (`# Heading` with mandatory space after `#`) and standalone
    /// bold section headers (`**Heading**`, `__Heading__`, or Slack `*Heading*` on its own line).
    /// Excludes `#hashtags`/`#channels`, inline `**Note:** text`, and full bold sentences ending in `.`.
    public static func extractMarkdownHeadings(from text: String) -> [String] {
        var headings: [String] = []
        let lines = text.components(separatedBy: .newlines)

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            // 1. ATX headings: # .. #### followed by at least one space (excludes #channel / #123)
            if line.hasPrefix("#") {
                let hashes = line.prefix { $0 == "#" }
                if (1...4).contains(hashes.count) {
                    let afterHashes = line.dropFirst(hashes.count)
                    if afterHashes.first == " " || afterHashes.first == "\t" {
                        let clean = afterHashes
                            .trimmingCharacters(in: .whitespaces)
                            .trimmingCharacters(in: CharacterSet(charactersIn: "*_"))
                        if !clean.isEmpty {
                            headings.append(clean)
                            continue
                        }
                    }
                }
            }

            // 2. Standalone bold section header: **Heading**, __Heading__, or Slack *Heading*
            if let extracted = extractStandaloneBoldHeading(from: line) {
                headings.append(extracted)
            }
        }

        return headings
    }

    private static func extractStandaloneBoldHeading(from trimmedLine: String) -> String? {
        let inner: String
        if trimmedLine.hasPrefix("**"), trimmedLine.hasSuffix("**"), trimmedLine.count > 4 {
            let candidate = String(trimmedLine.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
            guard !candidate.contains("**") else { return nil }
            inner = candidate
        } else if trimmedLine.hasPrefix("__"), trimmedLine.hasSuffix("__"), trimmedLine.count > 4 {
            let candidate = String(trimmedLine.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
            guard !candidate.contains("__") else { return nil }
            inner = candidate
        } else if trimmedLine.hasPrefix("*"), trimmedLine.hasSuffix("*"),
                  !trimmedLine.hasPrefix("**"), !trimmedLine.hasSuffix("**"),
                  trimmedLine.count > 2 {
            let candidate = String(trimmedLine.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            guard !candidate.contains("*") else { return nil }
            inner = candidate
        } else {
            return nil
        }

        guard !inner.isEmpty, inner.count <= 90 else { return nil }
        // A full standalone sentence ending in a period is bold emphasis, not a section title.
        guard !inner.hasSuffix(".") else { return nil }
        return inner
    }

    public static func hasIncompleteTrailingClause(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        // Strip trailing Markdown emphasis/code delimiters (**bold.**, *italic*., `code`.) before checking sentence punctuation.
        let unwrappedTail = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "*_` "))
        guard let lastChar = unwrappedTail.last else { return true }

        let terminalPunctuation: Set<Character> = [".", "!", "?", "\"", "”", "'", "’", ")", "]"]
        guard terminalPunctuation.contains(lastChar) else {
            return true
        }

        let withoutTrailingPunctuation = unwrappedTail
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?\"”'’) ]*_`"))
            .lowercased()

        let danglingSuffixes = [
            "being able to",
            "going to",
            "wanted to",
            "trying to",
            "in order to",
            "closest we got to",
            "closest anyone got to",
            "main reason we need to",
            "because of the",
            "and also",
            "such as",
        ]

        return danglingSuffixes.contains { withoutTrailingPunctuation.hasSuffix($0) }
    }

    public static func normalizeTypography(_ value: String) -> String {
        value
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "–", with: "-")
    }
}
