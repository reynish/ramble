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
        let trimmedRaw = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else {
            throw RambleError.emptyTranscript
        }

        let prompts = PromptBuilder.buildPrompts(
            rawTranscript: trimmedRaw,
            context: context,
            profile: profile,
            rubrics: rubrics,
            feedbackExamples: feedbackExamples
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

            let cleaned = postProcess(
                rawModelOutput,
                rawTranscript: trimmedRaw,
                category: context.category
            )
            guard !cleaned.isEmpty else {
                throw RambleError.networkError("AI backend returned empty output after post-processing.")
            }
            return cleaned
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if useFallbackCleanupOnFailure {
                let fallback = PromptBuilder.heuristicFallbackCleanup(trimmedRaw, category: context.category)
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

    private func postProcess(
        _ output: String,
        rawTranscript: String,
        category: AppCategory
    ) -> String {
        var text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        text = stripXMLWrappers(text)

        if category != .codeEditor {
            text = stripOuterCodeFenceIfAccidental(text)
        }

        text = stripOuterQuotesIfAccidental(text, rawTranscript: rawTranscript)
        text = stripXMLWrappers(text)

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func stripXMLWrappers(_ input: String) -> String {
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

    private func stripOuterCodeFenceIfAccidental(_ input: String) -> String {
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

    private func stripOuterQuotesIfAccidental(_ input: String, rawTranscript: String) -> String {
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
}
