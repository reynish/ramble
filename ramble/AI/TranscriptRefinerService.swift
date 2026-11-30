import Foundation

nonisolated public final class TranscriptRefinerService: TranscriptRefining, Sendable {
    private let localRefiner: LocalCLIRefiner
    private let remoteRefiner: RemoteAPIRefiner

    public init(
        localRefiner: LocalCLIRefiner = LocalCLIRefiner(),
        remoteRefiner: RemoteAPIRefiner = RemoteAPIRefiner()
    ) {
        self.localRefiner = localRefiner
        self.remoteRefiner = remoteRefiner
    }

    public func refine(
        rawTranscript: String,
        context: CapturedAppContext,
        profile: AppWritingProfile?,
        rubrics: [EvaluationRubric] = [],
        feedbackExamples: [FeedbackExample] = [],
        backend: AIBackendConfig,
        useFallbackCleanupOnFailure: Bool
    ) async throws -> String {
        try await refine(
            rawTranscript: rawTranscript,
            context: context,
            profile: profile,
            rubrics: rubrics,
            feedbackExamples: feedbackExamples,
            additionalVocabulary: [],
            backend: backend,
            useFallbackCleanupOnFailure: useFallbackCleanupOnFailure
        )
    }

    public func refine(
        rawTranscript: String,
        context: CapturedAppContext,
        profile: AppWritingProfile?,
        rubrics: [EvaluationRubric] = [],
        feedbackExamples: [FeedbackExample] = [],
        additionalVocabulary: [String] = [],
        backend: AIBackendConfig,
        useFallbackCleanupOnFailure: Bool
    ) async throws -> String {
        let trimmedRaw = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else {
            throw RambleError.emptyTranscript
        }

        let effectiveCategory = (profile?.isEnabled == true ? profile?.category : nil) ?? context.category
        let prompts = PromptBuilder.buildPrompts(
            rawTranscript: trimmedRaw,
            context: context,
            profile: profile,
            rubrics: rubrics,
            feedbackExamples: feedbackExamples,
            additionalVocabulary: additionalVocabulary
        )

        do {
            let rawModelOutput: String
            switch backend.kind {
            case .localCLI:
                rawModelOutput = try await localRefiner.refine(
                    systemPrompt: prompts.systemPrompt,
                    userPrompt: prompts.userPrompt,
                    backend: backend
                )
            case .customServer, .cloudAPI:
                rawModelOutput = try await remoteRefiner.refine(
                    systemPrompt: prompts.systemPrompt,
                    userPrompt: prompts.userPrompt,
                    backend: backend
                )
            }

            let cleaned = Self.postProcessOutput(
                rawModelOutput,
                rawTranscript: trimmedRaw,
                category: effectiveCategory
            )
            guard !cleaned.isEmpty else {
                throw RambleError.networkError("AI backend returned empty output after post-processing.")
            }
            return cleaned
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if useFallbackCleanupOnFailure {
                let fallback = PromptBuilder.heuristicFallbackCleanup(trimmedRaw, category: effectiveCategory)
                return fallback.isEmpty ? trimmedRaw : fallback
            }
            throw error
        }
    }

    public func testConnection(backend: AIBackendConfig) async -> ConnectionTestResult {
        switch backend.kind {
        case .localCLI:
            return await localRefiner.testCLI(backend: backend)
        case .customServer, .cloudAPI:
            return await remoteRefiner.testConnection(backend: backend)
        }
    }

    // MARK: - Output Post-Processing

    public static func postProcessOutput(
        _ output: String,
        rawTranscript: String,
        category: AppCategory
    ) -> String {
        var text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        text = stripXMLWrappers(text)
        // Run preamble stripping BEFORE outer code-fence / quote stripping so "Here's the cleaned text:\n```...```" unwraps both.
        text = stripLeadingAssistantPreamble(text, rawTranscript: rawTranscript)

        if category != .codeEditor {
            text = stripOuterCodeFenceIfAccidental(text)
        }

        text = stripOuterQuotesIfAccidental(text, rawTranscript: rawTranscript)
        text = stripXMLWrappers(text)
        text = stripLeadingAssistantPreamble(text, rawTranscript: rawTranscript)
        text = stripTrailingEditorCommentary(text, rawTranscript: rawTranscript)

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripXMLWrappers(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let tagNames = ["refined_text", "cleaned_text", "output", "raw_dictation"]

        var changed = true
        while changed {
            changed = false
            for tag in tagNames {
                let openTag = "<\(tag)>"
                let closeTag = "</\(tag)>"
                if let openRange = text.range(of: openTag, options: [.anchored, .caseInsensitive]),
                   let closeRange = text.range(of: closeTag, options: [.anchored, .backwards, .caseInsensitive]),
                   openRange.upperBound <= closeRange.lowerBound {
                    text = String(text[openRange.upperBound..<closeRange.lowerBound])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                }
            }
        }
        return text
    }

    private static func stripOuterCodeFenceIfAccidental(_ input: String) -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```"), text.hasSuffix("```"), text.count >= 6 else {
            return text
        }

        let fenceCount = text.components(separatedBy: "```").count - 1
        guard fenceCount == 2 else { return text }

        let withoutStart = text.dropFirst(3)
        guard let firstNewline = withoutStart.firstIndex(of: "\n") else {
            return text
        }
        let header = withoutStart[..<firstNewline].trimmingCharacters(in: .whitespaces)
        guard header.isEmpty || header.lowercased() == "text" || header.lowercased() == "markdown" else {
            return text
        }

        let bodyStart = withoutStart.index(after: firstNewline)
        let body = withoutStart[bodyStart...].dropLast(3)
        return String(body).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripOuterQuotesIfAccidental(_ input: String, rawTranscript: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { return text }

        let rawStartsQuoted = rawTranscript.hasPrefix("\"") || rawTranscript.hasPrefix("“")
        let rawEndsQuoted = rawTranscript.hasSuffix("\"") || rawTranscript.hasSuffix("”")
        guard !(rawStartsQuoted && rawEndsQuoted) else {
            return text
        }

        if text.hasPrefix("\""), text.hasSuffix("\""), text.filter({ $0 == "\"" }).count == 2 {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if text.hasPrefix("“"), text.hasSuffix("”"),
                  text.filter({ $0 == "“" }).count == 1,
                  text.filter({ $0 == "”" }).count == 1 {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return text
    }

    private static func stripLeadingAssistantPreamble(_ input: String, rawTranscript: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let normalizedRaw = normalizeForComparison(rawTranscript)

        var lines = trimmed.components(separatedBy: .newlines)
        let firstRaw = lines[0].trimmingCharacters(in: .whitespaces)

        // Case A: Whole first line is a preamble (optionally wrapped in **bold** / *italics*) ending in ":"
        if lines.count >= 2, isUnspokenAssistantPreamblePrefix(firstRaw, normalizedRaw: normalizedRaw) {
            lines.removeFirst()
            while let head = lines.first?.trimmingCharacters(in: .whitespaces), head.isEmpty {
                lines.removeFirst()
            }
            let rejoined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !rejoined.isEmpty {
                return rejoined
            }
        }

        // Case B: Inline preamble on the same line ("Sure! Here's a cleaner version: Hi Sarah, thanks...")
        if let colonIndex = firstRaw.firstIndex(of: ":") {
            let candidatePrefix = String(firstRaw[...colonIndex])
            let remainder = String(firstRaw[firstRaw.index(after: colonIndex)...])
                .trimmingCharacters(in: .whitespaces)
            if !remainder.isEmpty,
               candidatePrefix.count <= 110,
               isUnspokenAssistantPreamblePrefix(candidatePrefix, normalizedRaw: normalizedRaw) {
                lines[0] = remainder
                let rejoined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !rejoined.isEmpty {
                    return rejoined
                }
            }
        }

        return trimmed
    }

    private static func isUnspokenAssistantPreamblePrefix(_ rawCandidate: String, normalizedRaw: String) -> Bool {
        let unwrapped = rawCandidate
            .trimmingCharacters(in: CharacterSet(charactersIn: " *_#"))
        guard unwrapped.hasSuffix(":") else { return false }

        var candidate = normalizeForComparison(String(unwrapped.dropLast()))
        let conversationalOpeners = [
            "sure! ", "sure, ", "sure ", "certainly! ", "certainly, ", "certainly ",
            "okay! ", "okay, ", "ok, ", "alright, ", "of course! ", "of course, ",
        ]
        for opener in conversationalOpeners where candidate.hasPrefix(opener) {
            candidate = String(candidate.dropFirst(opener.count)).trimmingCharacters(in: .whitespaces)
            break
        }

        if candidate.isEmpty {
            // Bare "Sure:" or "Certainly:" when unspoken
            let bare = normalizeForComparison(String(unwrapped.dropLast()))
            return (bare == "sure" || bare == "certainly") && !normalizedRaw.contains(bare)
        }

        let leadIns = ["here is ", "here's ", "below is "]
        guard leadIns.contains(where: { candidate.hasPrefix($0) }) else { return false }

        let metaDescriptors = [
            "cleaned",
            "cleaner",
            "refined",
            "consolidated",
            "structured",
            "polished",
            "formatted",
            "edited",
            "tighter",
            "dictation",
            "transcript",
            "system prompt",
            "markdown",
            "version of your",
            "version of the",
        ]
        return metaDescriptors.contains { descriptor in
            candidate.contains(descriptor) && !normalizedRaw.contains(descriptor)
        }
    }

    private static func stripTrailingEditorCommentary(_ input: String, rawTranscript: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let normalizedRaw = normalizeForComparison(rawTranscript)

        var lines = trimmed.components(separatedBy: .newlines)
        var modified = true

        while modified {
            modified = false
            while let lastLine = lines.last?.trimmingCharacters(in: .whitespaces),
                  lastLine.isEmpty || lastLine == "---" || lastLine == "***" || lastLine == "___" {
                if lines.count > 1 {
                    lines.removeLast()
                } else {
                    break
                }
            }

            guard let lastLine = lines.last else { break }
            let trimmedLast = lastLine.trimmingCharacters(in: .whitespaces)
            let sentences = splitSentencesPreservingOrder(trimmedLast)

            if sentences.count >= 2 {
                // Strip only trailing commentary sentence(s) while preserving earlier content on the same line.
                var kept = sentences
                while kept.count >= 2,
                      let tailSentence = kept.last,
                      isUnspokenEditorCommentarySentence(tailSentence, normalizedRaw: normalizedRaw) {
                    kept.removeLast()
                }
                if kept.count < sentences.count {
                    lines[lines.count - 1] = kept.joined(separator: " ")
                    modified = true
                    continue
                }
            }

            // Whole final line is editor commentary (only remove if substantive content precedes it).
            if lines.count >= 2,
               isUnspokenEditorCommentarySentence(trimmedLast, normalizedRaw: normalizedRaw) {
                lines.removeLast()
                modified = true
            }
        }

        let rejoined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return rejoined.isEmpty ? trimmed : rejoined
    }

    private static func isUnspokenEditorCommentarySentence(_ sentence: String, normalizedRaw: String) -> Bool {
        let unwrapped = sentence
            .trimmingCharacters(in: CharacterSet(charactersIn: " *_()[]"))
        let normalizedSentence = normalizeForComparison(unwrapped)
        guard !normalizedSentence.isEmpty else { return false }

        let rawMarkers = [
            "your last sentence cut off",
            "the last sentence cut off",
            "your dictation cut off",
            "your dictation ended mid-sentence",
            "the transcript cut off",
            "the audio cut off",
            "so i completed that thought",
            "i completed that final thought",
            "i completed the cut-off",
            "let me know if you had a different finish in mind",
            "let me know if you want a tighter version",
            "let me know if you'd like a tighter version",
            "let me know if you'd like me to tighten",
            "feel free to adjust the tone",
        ]

        // Sentence must either start like an editor note or be a concise standalone editor sentence,
        // and the matched marker must NOT appear in the normalized raw transcript.
        for marker in rawMarkers {
            let normalizedMarker = normalizeForComparison(marker)
            if normalizedSentence.contains(normalizedMarker) && !normalizedRaw.contains(normalizedMarker) {
                return true
            }
        }

        // Explicit "Note: ... cut off / mid-sentence" editor footnote when unspoken
        if normalizedSentence.hasPrefix("note:") {
            let cutoffCues = ["cut off", "mid sentence", "incomplete sentence"]
            for cue in cutoffCues {
                if normalizedSentence.contains(cue) && !normalizedRaw.contains(cue) {
                    return true
                }
            }
        }

        return false
    }

    private static func splitSentencesPreservingOrder(_ line: String) -> [String] {
        // Split on sentence-ending punctuation followed by whitespace + uppercase/opening-paren/asterisk/bracket.
        let pattern = #"(?<=[.!?])\s+(?=[(*\["'“A-Z])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return [line]
        }
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        let matches = regex.matches(in: line, range: nsRange)
        guard !matches.isEmpty else { return [line] }

        var parts: [String] = []
        var cursor = line.startIndex
        for match in matches {
            guard let range = Range(match.range, in: line) else { continue }
            let segment = String(line[cursor..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !segment.isEmpty {
                parts.append(segment)
            }
            cursor = range.upperBound
        }
        let tail = String(line[cursor...]).trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty {
            parts.append(tail)
        }
        return parts.isEmpty ? [line] : parts
    }

    internal static func normalizeForComparison(_ input: String) -> String {
        var s = input.lowercased()
        s = s
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "—", with: " ")
            .replacingOccurrences(of: "–", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "midsentence", with: "mid sentence")

        if let regex = try? NSRegularExpression(pattern: #"\s+"#) {
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: " ")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
