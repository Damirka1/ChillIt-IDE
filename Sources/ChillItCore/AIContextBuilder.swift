import Foundation

/// A single message in an OpenAI-compatible chat request.
public struct AIChatMessage: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case system
        case user
        case assistant
    }

    public var role: Role
    public var content: String

    public init(role: Role, content: String) {
        self.role = role
        self.content = content
    }
}

/// Snapshot of the active editor state passed to AI features without touching UI widgets off-main-thread.
public struct AIEditorContext: Equatable, Sendable {
    public var fileName: String
    public var relativePath: String
    public var language: String
    public var fullText: String
    public var cursorLine: Int
    public var cursorColumn: Int
    public var selectedText: String?
    public var selectionStartLine: Int?
    public var selectionEndLine: Int?

    public var selectedLines: String? {
        guard let text = selectedText, !text.isEmpty, let start = selectionStartLine, let end = selectionEndLine else { return nil }
        let last = max(start, end - (text.last?.isNewline == true ? 1 : 0))
        return last == start ? "\(start + 1)" : "\(start + 1)–\(last + 1)"
    }

    /// Agents can read files on demand. Include the live selection even before the file is saved.
    public func agentContext(maxBytes: Int) -> String {
        var context = "Active editor: \(relativePath), cursor line \(cursorLine + 1)."
        if let text = selectedText, !text.isEmpty {
            let excerpt = AIContextBuilder.clipHead(text, maxBytes: maxBytes)
            let location = selectedLines.map { " (\($0))" } ?? ""
            let note = excerpt == text ? "" : " (truncated)"
            context += "\nSelected code\(location)\(note):\n```\(language)\n\(excerpt)\n```"
        }
        return context
    }

    public init(
        fileName: String,
        relativePath: String,
        language: String,
        fullText: String,
        cursorLine: Int = 0,
        cursorColumn: Int = 0,
        selectedText: String? = nil,
        selectionStartLine: Int? = nil,
        selectionEndLine: Int? = nil
    ) {
        self.fileName = fileName
        self.relativePath = relativePath
        self.language = language
        self.fullText = fullText
        self.cursorLine = cursorLine
        self.cursorColumn = cursorColumn
        self.selectedText = selectedText
        self.selectionStartLine = selectionStartLine
        self.selectionEndLine = selectionEndLine
    }
}

/// A file explicitly attached to a chat message via `@` mention or file picker.
public struct AIAttachedFile: Equatable, Sendable {
    public var relativePath: String
    public var language: String
    public var content: String

    public init(relativePath: String, language: String, content: String) {
        self.relativePath = relativePath
        self.language = language
        self.content = content
    }
}

/// Segment of an assistant response parsed for rich rendering (prose vs fenced code blocks).
public enum AIResponseSegment: Equatable, Sendable {
    case text(String)
    case code(language: String, content: String)
}

/// Builds token-budgeted prompts for Chat, Inline Completion, and Inline Edit,
/// scaling cleanly across 128K (Qwen 4 35B A3B), 256K (Gemma 4 27B A4B), and 1M (DeepSeek) contexts.
public enum AIContextBuilder {
    /// Fast O(1) token estimate (~3.6 UTF-8 bytes per token for code/prose mix).
    public static func estimateTokens(_ text: String) -> Int {
        max(0, (text.utf8.count + 3) / 4)
    }

    /// Clips a string to roughly `maxBytes` from the start or end on UTF-8 / line boundaries.
    public static func clipTail(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes, maxBytes > 0 else { return text }
        let startOffset = text.utf8.count - maxBytes
        let idx = text.utf8.index(text.utf8.startIndex, offsetBy: startOffset)
        let aligned = String.Index(idx, within: text) ?? text.startIndex
        var slice = text[aligned...]
        if let newline = slice.firstIndex(of: "\n") {
            slice = slice[slice.index(after: newline)...]
        }
        return String(slice)
    }

    public static func clipHead(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes, maxBytes > 0 else { return text }
        let idx = text.utf8.index(text.utf8.startIndex, offsetBy: maxBytes)
        var aligned = idx
        while String.Index(aligned, within: text) == nil { text.utf8.formIndex(before: &aligned) }
        var slice = text[..<aligned]
        if let newline = slice.lastIndex(of: "\n") {
            slice = slice[..<newline]
        }
        return String(slice)
    }

    /// The lines around `focus` (inclusive line range) that fit in `maxBytes`, growing evenly up
    /// and down, so a question about code deep in a large file still sends that code. Returns
    /// the excerpt and its first line (0-based); the whole text when it fits.
    public static func clipAround(_ text: String, focus: ClosedRange<Int>, maxBytes: Int) -> (text: String, firstLine: Int) {
        guard text.utf8.count > maxBytes, maxBytes > 0 else { return (text, 0) }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard !lines.isEmpty else { return (text, 0) }
        let lo = max(0, min(lines.count - 1, focus.lowerBound))
        let hi = max(lo, min(lines.count - 1, focus.upperBound))
        var first = lo, last = lo
        var used = lines[lo].utf8.count + 1
        // The focus range itself first (a selection), then context on both sides.
        while last < hi, used + lines[last + 1].utf8.count + 1 <= maxBytes {
            last += 1
            used += lines[last].utf8.count + 1
        }
        var growDown = true
        while true {
            let canUp = first > 0 && used + lines[first - 1].utf8.count + 1 <= maxBytes
            let canDown = last + 1 < lines.count && used + lines[last + 1].utf8.count + 1 <= maxBytes
            if !canUp && !canDown { break }
            if (growDown && canDown) || !canUp {
                last += 1
                used += lines[last].utf8.count + 1
            } else {
                first -= 1
                used += lines[first].utf8.count + 1
            }
            growDown.toggle()
        }
        return (lines[first...last].joined(separator: "\n"), first)
    }

    /// Finds an active `@query` file mention ending at `caret` (character offset), when `@` is at
    /// the start of the text or preceded by whitespace / punctuation.
    public static func activeFileMention(in text: String, caret: Int) -> (range: Range<Int>, query: String)? {
        let chars = Array(text)
        let clamped = max(0, min(chars.count, caret))
        var i = clamped
        while i > 0 {
            let c = chars[i - 1]
            if c == "@" {
                if i == 1 || chars[i - 2].isWhitespace || "([{,;:\"'".contains(chars[i - 2]) {
                    let query = String(chars[i..<clamped])
                    return (range: (i - 1)..<clamped, query: query)
                }
                return nil
            }
            if c.isWhitespace { return nil }
            i -= 1
        }
        return nil
    }

    /// Builds chat messages with system instructions, optional active-file context, and history
    /// trimmed to fit comfortably inside `profile.contextWindow - profile.maxOutputTokens`.
    public static func buildChatMessages(
        profile: AIModelProfile,
        history: [AIChatMessage],
        editorContext: AIEditorContext?,
        includeFileContext: Bool,
        fileContextBytes: Int = 24 * 1024,
        attachedFiles: [AIAttachedFile] = []
    ) -> [AIChatMessage] {
        let usableTokens = max(2048, Int(Double(profile.contextWindow - profile.maxOutputTokens) * 0.85))
        // Prompt reading dominates the wait for the first token: send the code around the cursor.
        let maxFileBytes = min(usableTokens * 2, max(4_096, fileContextBytes))

        var systemParts: [String] = [
            "You are an expert software engineering assistant integrated into ChillIt IDE.",
            "Give concise, accurate, idiomatic answers. When providing code, use fenced markdown code blocks with the language tag.",
            "Match the language of the user's message."
        ]

        if includeFileContext, let ctx = editorContext {
            var block = "\n\nActive file: `\(ctx.relativePath)` (language: \(ctx.language), cursor: line \(ctx.cursorLine + 1), col \(ctx.cursorColumn + 1))."
            if let sel = ctx.selectedText, !sel.isEmpty {
                let clippedSel = clipHead(sel, maxBytes: min(maxFileBytes / 2, 48_000))
                let lineDesc: String
                if let s = ctx.selectionStartLine, let e = ctx.selectionEndLine {
                    lineDesc = " (lines \(s + 1)-\(e + 1))"
                } else {
                    lineDesc = ""
                }
                block += "\nSelected code\(lineDesc):\n```\(ctx.language)\n\(clippedSel)\n```"
            }
            if !ctx.fullText.isEmpty {
                let focus = (ctx.selectionStartLine ?? ctx.cursorLine)...(ctx.selectionEndLine ?? ctx.cursorLine)
                let excerpt = clipAround(ctx.fullText, focus: focus, maxBytes: maxFileBytes)
                if excerpt.text.utf8.count < ctx.fullText.utf8.count {
                    let lastLine = excerpt.firstLine + excerpt.text.split(separator: "\n", omittingEmptySubsequences: false).count
                    block += "\nFile excerpt around the cursor (lines \(excerpt.firstLine + 1)-\(lastLine) of a larger file):\n```\(ctx.language)\n\(excerpt.text)\n```"
                } else {
                    block += "\nFull file content:\n```\(ctx.language)\n\(excerpt.text)\n```"
                }
            }
            systemParts.append(block)
        }

        if !attachedFiles.isEmpty {
            let perFileBytes = max(4_096, maxFileBytes / max(1, attachedFiles.count))
            for file in attachedFiles {
                let clipped = clipHead(file.content, maxBytes: perFileBytes)
                let note = clipped.utf8.count < file.content.utf8.count ? " (truncated)" : ""
                systemParts.append("\n\nReferenced file: `\(file.relativePath)`\(note):\n```\(file.language)\n\(clipped)\n```")
            }
        }

        let systemMessage = AIChatMessage(role: .system, content: systemParts.joined(separator: " "))
        var usedTokens = estimateTokens(systemMessage.content)

        // Keep newest history turns within the remaining token budget.
        var keptReverse: [AIChatMessage] = []
        for message in history.reversed() {
            let cost = estimateTokens(message.content) + 8
            if usedTokens + cost > usableTokens && !keptReverse.isEmpty {
                break
            }
            keptReverse.append(message)
            usedTokens += cost
        }

        return [systemMessage] + keptReverse.reversed()
    }

    /// Builds a low-latency inline completion prompt with bounded prefix/suffix around the cursor.
    public static func buildInlineCompletionMessages(
        fileName: String,
        language: String,
        prefix: String,
        suffix: String,
        contextWindow: Int
    ) -> [AIChatMessage] {
        // Keep completion prompt tight for fast TTFT even on 128K/256K models.
        let prefixBudget = min(12_000, max(2_000, contextWindow / 16))
        let suffixBudget = min(4_000, max(1_000, contextWindow / 48))
        let clippedPrefix = clipTail(prefix, maxBytes: prefixBudget)
        let clippedSuffix = clipHead(suffix, maxBytes: suffixBudget)

        let system = """
        You are an ultra-fast inline code completion engine inside ChillIt IDE.
        Output ONLY the exact code to insert at <CURSOR>.
        Rules:
        - Do NOT wrap output in markdown fences (no ```).
        - Do NOT repeat code already present immediately before <CURSOR> or after <CURSOR>.
        - Do NOT add explanations or comments unless completing a comment.
        - Keep the completion concise (1 to 6 lines max) and syntactically valid for \(language).
        """

        let user = """
        File: \(fileName) (\(language))
        <PREFIX>
        \(clippedPrefix)<CURSOR>\(clippedSuffix)
        </PREFIX>
        Complete at <CURSOR>:
        """

        return [
            AIChatMessage(role: .system, content: system),
            AIChatMessage(role: .user, content: user)
        ]
    }

    /// Builds an inline edit-by-prompt request that returns clean replacement code only.
    public static func buildInlineEditMessages(
        fileName: String,
        language: String,
        instruction: String,
        selectedCode: String,
        surroundingBefore: String,
        surroundingAfter: String,
        contextWindow: Int
    ) -> [AIChatMessage] {
        let contextBudget = min(16_000, max(4_000, contextWindow / 12))
        let before = clipTail(surroundingBefore, maxBytes: contextBudget)
        let after = clipHead(surroundingAfter, maxBytes: contextBudget / 2)

        let system = """
        You are an inline code editing engine in ChillIt IDE.
        Rewrite or generate ONLY the replacement code for the target region according to the user's instruction.
        Rules:
        - Output ONLY raw code with no markdown fences and no explanation.
        - Preserve indentation style and surrounding conventions.
        - Do not include the surrounding before/after context in your output.
        """

        let user: String
        if selectedCode.isEmpty {
            user = """
            File: \(fileName) (\(language))
            Instruction: \(instruction)

            Context before cursor:
            \(before)

            Context after cursor:
            \(after)

            Output ONLY the code to insert at the cursor:
            """
        } else {
            user = """
            File: \(fileName) (\(language))
            Instruction: \(instruction)

            Context before selection:
            \(before)

            Target code to replace:
            \(selectedCode)

            Context after selection:
            \(after)

            Output ONLY the replacement code:
            """
        }

        return [
            AIChatMessage(role: .system, content: system),
            AIChatMessage(role: .user, content: user)
        ]
    }

    /// Strips accidental markdown fences, `<CURSOR>` markers, and duplicate prefix/suffix overlaps
    /// from an inline completion or inline edit response.
    public static func sanitizeCodeOutput(_ raw: String, prefix: String = "", suffix: String = "") -> String {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")

        // Strip leading/trailing markdown code fence if model emitted one.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            var lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if !lines.isEmpty && lines[0].hasPrefix("```") {
                lines.removeFirst()
            }
            if !lines.isEmpty && lines.last?.trimmingCharacters(in: .whitespaces) == "```" {
                lines.removeLast()
            }
            text = lines.joined(separator: "\n")
        }

        text = text.replacingOccurrences(of: "<CURSOR>", with: "")

        // Remove accidental repetition of the current line's prefix.
        if !prefix.isEmpty {
            let currentLinePrefix = prefix.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
            if !currentLinePrefix.isEmpty, text.hasPrefix(currentLinePrefix) {
                text.removeFirst(currentLinePrefix.count)
            }
        }

        // Remove trailing overlap with the start of suffix on the same line.
        if !suffix.isEmpty, !text.isEmpty {
            let nextLinePart = suffix.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            if !nextLinePart.isEmpty {
                let maxOverlap = min(text.count, nextLinePart.count)
                if maxOverlap > 0 {
                    for len in stride(from: maxOverlap, through: 1, by: -1) {
                        if text.hasSuffix(nextLinePart.prefix(len)) {
                            text.removeLast(len)
                            break
                        }
                    }
                }
            }
        }

        return text
    }

    /// Parses markdown assistant text into prose and fenced code blocks so the UI can render
    /// syntax-tinted blocks with Copy / Insert / Apply actions.
    public static func parseResponseSegments(_ markdown: String) -> [AIResponseSegment] {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        var segments: [AIResponseSegment] = []
        var textLines: [Substring] = []
        var codeLines: [Substring] = []
        var inCode = false
        var codeLang = ""

        func flushText() {
            let joined = textLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty {
                segments.append(.text(joined))
            }
            textLines.removeAll(keepingCapacity: true)
        }

        func flushCode() {
            let joined = codeLines.joined(separator: "\n")
            segments.append(.code(language: codeLang, content: joined))
            codeLines.removeAll(keepingCapacity: true)
            codeLang = ""
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if !inCode {
                    flushText()
                    inCode = true
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                } else {
                    flushCode()
                    inCode = false
                }
            } else if inCode {
                codeLines.append(line)
            } else {
                textLines.append(line)
            }
        }

        if inCode {
            flushCode()
        } else {
            flushText()
        }

        return segments
    }
}

extension AIContextBuilder {
    /// Re-indents generated code for where it goes: removes the indentation all its non-empty
    /// lines share and puts `baseIndent` in front instead. When the code starts mid-line
    /// (`startsMidLine`), the first line is inserted as is and only the following lines get
    /// `baseIndent`. Models often drop or add a level, so pasted code would not line up.
    public static func reindent(_ code: String, baseIndent: String, startsMidLine: Bool = false) -> String {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard !lines.isEmpty else { return code }
        let considered = startsMidLine ? Array(lines.dropFirst()) : lines
        let shared = considered
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.prefix { $0 == " " || $0 == "\t" }.count }
            .min() ?? 0
        return lines.enumerated().map { index, line in
            if index == 0 && startsMidLine { return String(line.drop { $0 == " " || $0 == "\t" }) }
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
            return baseIndent + String(line.dropFirst(min(shared, line.prefix { $0 == " " || $0 == "\t" }.count)))
        }.joined(separator: "\n")
    }

    /// Leading spaces and tabs of a line.
    public static func indentation(of line: String) -> String {
        String(line.prefix { $0 == " " || $0 == "\t" })
    }
}
