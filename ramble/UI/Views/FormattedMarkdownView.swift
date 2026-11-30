import AppKit
import Foundation
import SwiftUI

/// Renders Markdown-formatted dictation output (CommonMark `# ` headings, standalone bold section headers,
/// ordered/unordered nested lists, horizontal rules, fenced code blocks, and inline formatting).
public struct FormattedMarkdownView: View {
    public let markdown: String
    private let blocks: [Block]

    public init(markdown: String) {
        self.markdown = markdown
        self.blocks = Self.parseBlocks(from: markdown)
    }

    private enum Block: Equatable {
        case heading(level: Int, text: String)
        case sectionHeader(String)
        case listItem(indentLevel: Int, marker: String, text: String)
        case codeBlock(language: String, code: String)
        case thematicBreak
        case paragraph(String)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                switch block {
                case .heading(let level, let text):
                    Text(Self.inlineAttributed(text))
                        .font(level <= 2 ? .headline : .subheadline.weight(.semibold))
                        .padding(.top, index == 0 ? 0 : 4)
                case .sectionHeader(let text):
                    Text(Self.inlineAttributed(text))
                        .font(.subheadline.weight(.bold))
                        .padding(.top, index == 0 ? 0 : 4)
                case .listItem(let indent, let marker, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(marker)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(Self.inlineAttributed(text))
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, CGFloat(indent) * 14)
                case .codeBlock(_, let code):
                    Text(code)
                        .font(.callout.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                case .thematicBreak:
                    Divider()
                        .padding(.vertical, 2)
                case .paragraph(let text):
                    Text(Self.inlineAttributed(text))
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Detects whether text contains genuine Markdown block or inline syntax (excluding `#channel` / `#123`).
    nonisolated public static func containsMarkdownSyntax(_ text: String) -> Bool {
        if text.contains("**") || text.contains("__") || text.contains("```") {
            return true
        }
        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if isATXHeading(trimmed) != nil
                || parseListItem(rawLine) != nil
                || isStandaloneSectionHeader(trimmed) != nil {
                return true
            }
        }
        return false
    }

    private static func inlineAttributed(_ raw: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let parsed = try? AttributedString(markdown: raw, options: options) {
            return parsed
        }
        return AttributedString(raw)
    }

    private static func parseBlocks(from input: String) -> [Block] {
        let lines = input.components(separatedBy: .newlines)
        var blocks: [Block] = []
        var paragraphBuffer: [String] = []
        var inCodeFence = false
        var fenceLanguage = ""
        var codeBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            blocks.append(.paragraph(paragraphBuffer.joined(separator: "\n")))
            paragraphBuffer.removeAll()
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCodeFence {
                    blocks.append(.codeBlock(language: fenceLanguage, code: codeBuffer.joined(separator: "\n")))
                    codeBuffer.removeAll()
                    fenceLanguage = ""
                    inCodeFence = false
                } else {
                    flushParagraph()
                    fenceLanguage = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    inCodeFence = true
                }
                continue
            }

            if inCodeFence {
                codeBuffer.append(rawLine)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.thematicBreak)
                continue
            }

            if let (level, headingText) = isATXHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: level, text: headingText))
                continue
            }

            if let headerText = isStandaloneSectionHeader(trimmed) {
                flushParagraph()
                blocks.append(.sectionHeader(headerText))
                continue
            }

            if let item = parseListItem(rawLine) {
                flushParagraph()
                blocks.append(.listItem(indentLevel: item.indent, marker: item.marker, text: item.text))
                continue
            }

            paragraphBuffer.append(trimmed)
        }

        if inCodeFence, !codeBuffer.isEmpty {
            blocks.append(.codeBlock(language: fenceLanguage, code: codeBuffer.joined(separator: "\n")))
        }
        flushParagraph()
        return blocks
    }

    nonisolated private static func isATXHeading(_ trimmed: String) -> (level: Int, text: String)? {
        guard trimmed.hasPrefix("#") else { return nil }
        let hashes = trimmed.prefix { $0 == "#" }
        guard (1...4).contains(hashes.count) else { return nil }
        let after = trimmed.dropFirst(hashes.count)
        // CommonMark requires whitespace after `#` — avoids rendering `#eng-release` or `#418` as headings.
        guard after.first == " " || after.first == "\t" else { return nil }
        let clean = after.trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? nil : (hashes.count, clean)
    }

    nonisolated private static func isStandaloneSectionHeader(_ trimmed: String) -> String? {
        let inner: String
        if trimmed.hasPrefix("**"), trimmed.hasSuffix("**"), trimmed.count > 4 {
            let candidate = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
            guard !candidate.contains("**") else { return nil }
            inner = candidate
        } else if trimmed.hasPrefix("__"), trimmed.hasSuffix("__"), trimmed.count > 4 {
            let candidate = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
            guard !candidate.contains("__") else { return nil }
            inner = candidate
        } else if trimmed.hasPrefix("*"), trimmed.hasSuffix("*"),
                  !trimmed.hasPrefix("**"), !trimmed.hasSuffix("**"),
                  trimmed.count > 2 {
            let candidate = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            guard !candidate.contains("*"), !candidate.hasSuffix(".") else { return nil }
            inner = candidate
        } else {
            return nil
        }

        guard !inner.isEmpty, inner.count <= 100, !inner.hasSuffix(".") else { return nil }
        return inner
    }

    nonisolated private static func parseListItem(_ rawLine: String) -> (indent: Int, marker: String, text: String)? {
        let leadingSpaces = rawLine.prefix { $0 == " " || $0 == "\t" }.reduce(0) { acc, ch in
            acc + (ch == "\t" ? 2 : 1)
        }
        let indentLevel = min(4, leadingSpaces / 2)
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

        for prefix in ["- ", "* ", "+ ", "• "] {
            if trimmed.hasPrefix(prefix) {
                let rest = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty {
                    return (indentLevel, "•", rest)
                }
            }
        }

        // Ordered list: digits followed by `. ` or `) `
        let digits = trimmed.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let afterDigits = trimmed.dropFirst(digits.count)
            if afterDigits.hasPrefix(". ") || afterDigits.hasPrefix(") ") {
                let rest = String(afterDigits.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty {
                    return (indentLevel, "\(digits).", rest)
                }
            }
        }

        return nil
    }
}
