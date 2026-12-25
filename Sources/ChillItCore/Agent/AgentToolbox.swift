import Foundation

/// What the agent may do in this turn.
public struct AgentPermissions: Sendable, Equatable {
    public var mode: AgentMode
    public var allowProcesses: Bool
    public var allowNetwork: Bool

    public init(mode: AgentMode = .changes, allowProcesses: Bool = false, allowNetwork: Bool = false) {
        self.mode = mode
        self.allowProcesses = allowProcesses
        self.allowNetwork = allowNetwork
    }

    public func allows(_ effect: AgentToolEffect) -> Bool {
        switch effect {
        case .read, .userInteraction: return true
        case .fileWrite, .openProjectDraft: return mode == .changes
        case .process: return mode == .changes && allowProcesses
        case .network: return allowNetwork
        }
    }
}

/// A checklist step from update_plan.
public struct AgentPlanStep: Sendable, Equatable, Codable {
    public enum Status: String, Sendable, Codable { case pending, inProgress = "in_progress", done, skipped }
    public var step: String
    public var status: Status
}

/// The agent's tools over one project: specs for the model and their execution. Ported from Chiller's BuiltinTools.
public final class AgentToolbox: @unchecked Sendable {
    public let workspace: AgentWorkspace
    public let project: AgentProject
    public let processes: AgentProcesses
    let debugger: AgentDebugger
    public let web: AgentWeb
    /// The server's image model; generate_image is offered only with one. Set it before a run, not during one.
    public var images: AgentImageService? {
        get { lock.locked { imageService } }
        set { lock.locked { imageService = newValue; cachedSpecs = nil } }
    }
    private var imageService: AgentImageService?
    private var projectAgent: OpenProjectAgent?
    public var openProject: OpenProjectAgent? {
        get { lock.withLock { projectAgent } }
        set { lock.withLock { projectAgent = newValue } }
    }
    /// The IDE's language servers; without them the agent only reads text. Set it before a run, not during one.
    public var code: (any AgentCodeService)? {
        get { lock.locked { codeService } }
        set { lock.locked { codeService = newValue; cachedSpecs = nil } }
    }
    private var codeService: (any AgentCodeService)?
    /// The user's MCP servers. Set it before a run, not during one.
    public var mcp: MCPHub? {
        get { lock.locked { mcpHub } }
        set { lock.locked { mcpHub = newValue } }
    }
    private var mcpHub: MCPHub?
    /// Where runs of the project's tests are remembered; a copy of the project has none. Set it before a run, not during one.
    public var testHistory: TestHistory? {
        get { lock.locked { history } }
        set { lock.locked { history = newValue } }
    }
    private var history: TestHistory?
    /// Gets every finished run of tests, on any thread. Set it before a run, not during one.
    public var onTests: (@Sendable (TestTarget, TestAction, TestRunReport) -> Void)? {
        get { lock.locked { testsHandler } }
        set { lock.locked { testsHandler = newValue } }
    }
    private var testsHandler: (@Sendable (TestTarget, TestAction, TestRunReport) -> Void)?
    /// Files the current run changed that are still there.
    var changedPaths: Set<String> { lock.locked { changedFiles } }
    private var changedFiles: Set<String> = []
    private var cachedSpecs: [AgentToolSpec]?
    /// Answers ask_user; nil answers that no one can be asked.
    public var askUser: (@Sendable (String, [String]) async -> String)?

    private let lock = NSLock()
    private var artifacts: [String: String] = [:]
    private var imagesThisRun = 0
    public private(set) var plan: [AgentPlanStep] = []

    static let artifactThreshold = 24_000
    static let artifactPreview = 6_000
    static let longOldTextLines = 30
    static let pathArgument = "Folder or file, relative to the project; subfolders are included"
    static let globArgument = "File name pattern such as *.py, applied in every subfolder. To limit to a folder use path, not a glob like src/*"

    public init(root: URL, limits: AgentReadLimits = AgentReadLimits(), images: AgentImageService? = nil, web: AgentWeb = AgentWeb()) {
        workspace = AgentWorkspace(root: root, limits: limits)
        project = AgentProject(root: root)
        processes = AgentProcesses(workspace: workspace)
        debugger = AgentDebugger(workspace: workspace)
        self.web = web
        self.imageService = images
    }

    /// Clears per-run state (images counted per turn, plan); background programs are stopped by `finishRun`.
    public func startRun() {
        lock.locked {
            imagesThisRun = 0
            plan = []
            changedFiles = []
        }
        processes.begin()
    }

    public func finishRun() {
        processes.stopAll()
        debugger.stop()
        code?.finishRun()
    }

    // MARK: - Specs

    public var specs: [AgentToolSpec] {
        let extra = (openProject?.active == true ? OpenProjectAgent.specs : []) + (mcp?.specs ?? [])
        if let cached = lock.locked({ cachedSpecs }) { return cached + extra }
        let made = makeSpecs()
        lock.locked { cachedSpecs = made }
        return made + extra
    }

    private func makeSpecs() -> [AgentToolSpec] {
        typealias S = AgentSchema
        func spec(_ name: String, _ description: String, _ effect: AgentToolEffect, _ properties: [(String, JSONValue)], _ required: String...) -> AgentToolSpec {
            AgentToolSpec(name: name, description: description, parameters: S.object(properties, required: required), effect: effect)
        }
        let editItem = S.object([
            ("op", S.enumeration(["replace", "insert", "delete"])),
            ("start_line", S.integer("For replace and delete: the first line")),
            ("end_line", S.integer("For replace and delete: the last line")),
            ("before_line", S.integer("For insert only: the new lines go before this line; omit it for replace and delete")),
            ("content", S.string())
        ], required: ["op"])
        let planItem = S.object([("step", S.string()), ("status", S.enumeration(["pending", "in_progress", "done", "skipped"]))], required: ["step", "status"])
        var list: [AgentToolSpec] = [
            spec("list_files", "List project files respecting ignore rules. Results are bounded; copy returned nextCursor to cursor to continue.", .read,
                 [("path", S.string(Self.pathArgument)), ("glob", S.string(Self.globArgument)), ("limit", S.integer()), ("cursor", S.string())]),
            spec("search_text", "Search text in project; literal by default. Optional context adds surrounding lines. Copy returned nextCursor to cursor, keeping the same query options.", .read,
                 [("query", S.string()), ("path", S.string(Self.pathArgument)), ("glob", S.string(Self.globArgument)), ("regex", S.boolean()),
                  ("limit", S.integer()), ("context", S.integer()), ("cursor", S.string())], "query"),
            spec("git_status", "Show bounded read-only Git status, including untracked and tracked changes.", .read, []),
            spec("git_diff", "Show a bounded read-only Git diff. No external diff or text conversion is used.", .read, [("staged", S.boolean()), ("path", S.string())]),
            spec("git_log", "Show up to 30 recent commits, optionally from a simple revision name.", .read, [("limit", S.integer()), ("revision", S.string())]),
            spec("git_show", "Read one file from a commit or branch. This does not access the working-tree file.", .read, [("revision", S.string()), ("path", S.string())], "revision", "path"),
            spec("web_search", "Search the public web for up to five results. Sends the query to DuckDuckGo when network permission is enabled.", .network,
                 [("query", S.boundedString(300)), ("limit", S.boundedInteger(1, 5))], "query"),
            spec("web_fetch", "Fetch bounded HTML, plain text, or JSON from a public URL when network permission is enabled. Redirect destinations are revalidated.", .network,
                 [("url", S.boundedString(2048))], "url"),
            spec("find_symbols", "Find lexical class, function, and type declarations in supported source files; this is not semantic/LSP navigation.", .read,
                 [("query", S.string()), ("path", S.string()), ("limit", S.integer())], "query"),
            spec("show_file", "Present an existing workspace file to the user, with an image preview when supported. This does not send image pixels to the model.", .read, [("path", S.string())], "path"),
            spec("read_file", "Read numbered lines and obtain snapshot_id. Copy snapshot_id exactly for edits.", .read,
                 [("path", S.string()), ("start_line", S.integer("First line to read, 1-based")), ("end_line", S.integer("Last line to read, inclusive"))], "path"),
            spec("edit_file", "Edit read lines of the exact snapshot by line number. 1-based inclusive ranges. For small changes replace_text is simpler. All edits use the original snapshot. The returned snapshot_id can be used for further edits without re-reading.", .fileWrite,
                 [("path", S.string()), ("snapshot_id", S.string()), ("edits", S.array(editItem, maxItems: 32))], "path", "snapshot_id", "edits"),
            spec("replace_text", "Replace exact text in a file you have read. Copy old_text from read_file output without the line-number prefix, including indentation. Must match exactly expected_count times (default 1); otherwise nothing changes. Prefer this for small changes. Returns snapshot_id for further edits.", .fileWrite,
                 [("path", S.string()), ("snapshot_id", S.string("From read_file or from the last edit of this file")),
                  ("old_text", S.string("Exact current text copied from read_file, without the \"12 | \" prefixes")), ("new_text", S.string("Text that replaces old_text")),
                  ("expected_count", S.integer("How many times the whole old_text occurs in the file; omit it when old_text occurs once"))], "path", "snapshot_id", "old_text", "new_text"),
            spec("create_file", "Create a new UTF-8 file, safely creating missing parent directories. Never overwrites existing files; to replace one use write_file. Returns snapshot_id for further edits.", .fileWrite,
                 [("path", S.string()), ("content", S.string())], "path", "content"),
            spec("write_file", "Replace the whole content of an existing file, e.g. to rewrite it from scratch. Every line of the current version must have been read or written by you. For small changes replace_text is cheaper. Returns snapshot_id for further edits.", .fileWrite,
                 [("path", S.string()), ("snapshot_id", S.string("From read_file, create_file or the last edit of this file")), ("content", S.string("The complete new content of the file"))], "path", "snapshot_id", "content"),
            spec("append_file", "Add lines to the end of a file, e.g. the next part of a long file written in parts. Existing lines are not changed. Returns snapshot_id for the next part.", .fileWrite,
                 [("path", S.string()), ("snapshot_id", S.string("From create_file, read_file or the last edit of this file")), ("content", S.string("Lines that follow the current last line"))], "path", "snapshot_id", "content"),
            spec("create_directory", "Create a directory and missing parents inside the workspace; succeeds if the directory already exists, refuses files and symlinks.", .fileWrite, [("path", S.string())], "path"),
            spec("move_file", "Move one file without overwriting destination; snapshot required.", .fileWrite,
                 [("path", S.string()), ("snapshot_id", S.string()), ("destination", S.string())], "path", "snapshot_id", "destination"),
            spec("delete_file", "Delete one read file with a recoverable checkpoint; snapshot required.", .fileWrite, [("path", S.string()), ("snapshot_id", S.string())], "path", "snapshot_id"),
            spec("run_process", "Run an executable with argument array. Explicit process permission required. cwd is relative. Shell commands require explicit shell argv.", .process,
                 [("argv", S.array(S.string(), "Program and its arguments as separate items, e.g. [\"python\", \"checks.py\"]")), ("cwd", S.string()), ("timeout_ms", S.integer()),
                  ("background", S.boolean("true only for servers and watchers that keep running; read their output with read_process"))], "argv"),
            spec("read_process", "Read new process output using cursor; inspect exit code before claiming checks passed.", .read, [("process_id", S.string()), ("cursor", S.integer())], "process_id"),
            spec("stop_process", "Stop a process by its opaque id.", .process, [("process_id", S.string())], "process_id"),
            spec("read_artifact", "Read a large saved result or attachment: offset/limit for a part (limit up to 65536; next_offset says there is more). With query, find matching lines instead (literal, case-insensitive) with their offsets, then read around a match.", .read,
                 [("artifact_id", S.string()), ("offset", S.integer()), ("limit", S.integer()), ("query", S.string())], "artifact_id"),
            spec("update_plan", "Keep a short checklist for a multi-step task. Send the whole list each time; at most one step in_progress. Mark a step done as soon as it is finished; mark a step you cannot or will not do as skipped and say why in its text. Before the final answer every step must be done or skipped. Does not change the project.", .read,
                 [("steps", S.array(planItem, maxItems: 20))], "steps"),
            spec("ask_user", "Ask the user a necessary question, optionally with choices.", .userInteraction, [("question", S.string()), ("options", S.array(S.string()))], "question")
        ]
        func make(_ name: String, _ description: String, _ effect: AgentToolEffect, _ properties: [(String, JSONValue)], _ required: [String]) -> AgentToolSpec {
            AgentToolSpec(name: name, description: description, parameters: S.object(properties, required: required), effect: effect)
        }
        list += debugSpecs(make)
        if codeService != nil { list += codeSpecs(make) }
        list += testSpecs(make)
        if let images = imageService {
            var properties: [(String, JSONValue)] = [("prompt", S.boundedString(4000)), ("path", S.string()), ("size", S.boundedString(16))]
            if images.supportsEditing { properties.append(("reference_image", S.string())) }
            list.append(AgentToolSpec(
                name: "generate_image",
                description: "Generate an image with the image model (\(images.model)) and save it as a NEW file in the project; never overwrites, so pick a new path ending in .png. " +
                    (images.supportsEditing ? "To change an existing picture pass reference_image: a project image path; the model edits it and the result goes to path. " : "") +
                    "Takes 15-60 s; at most \(AgentImageService.maxImagesPerRun) per turn. Describe subject, style and composition in the prompt. Then show_file is not needed: the result is shown to the user.",
                parameters: S.object(properties, required: ["prompt", "path"]), effect: .fileWrite))
        }
        return list
    }

    // MARK: - Execution

    /// Runs one call. Never throws: every failure becomes a structured result the model can act on.
    public func execute(_ call: AgentToolCall, permissions: AgentPermissions, offered: Set<String>?) async -> AgentToolResult {
        guard let spec = specs.first(where: { $0.name == call.name }) else {
            return .failure("UNKNOWN_TOOL", "There is no tool named \(call.name)", recovery: "Use one of the tools you were given")
        }
        if let offered, !offered.contains(call.name) {
            return .failure("TOOL_NOT_IN_PROFILE", "\(call.name) is not available with this model profile", recovery: "Use one of the tools you were given")
        }
        if !permissions.allows(spec.effect) {
            switch spec.effect {
            case .fileWrite where permissions.mode == .plan, .process where permissions.mode == .plan:
                return .failure("PERMISSION_DENIED", "Plan mode permits reads and questions only", recovery: "Describe the change in your answer; the user can switch to Changes mode")
            case .process:
                return .failure("PERMISSION_DENIED", "Process permission is off", recovery: "Ask the user to enable running programs, or answer without running anything")
            case .network:
                return .failure("PERMISSION_DENIED", "Web permission is off", recovery: "Ask the user to enable web access, or answer from what you know and say so")
            default:
                return .failure("PERMISSION_DENIED", "Not permitted in this turn")
            }
        }
        let arguments: [String: JSONValue]
        let raw = call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            arguments = [:]
        } else if let value = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)), let object = value.objectValue {
            arguments = object
        } else {
            return .failure("INVALID_ARGUMENTS", "Arguments must be one JSON object", recovery: "Send the arguments as a JSON object matching the tool schema")
        }
        do {
            let hub = call.name.hasPrefix(MCPHub.prefix) ? mcp : nil
            // An MCP server checks its arguments itself.
            if hub == nil { try AgentSchema.validate(arguments, schema: spec.parameters) }
            var result = if let hub { try await hub.call(call.name, arguments) } else { try await run(call.name, AgentArguments(values: arguments)) }
            let text = result.modelText
            // A read is already bounded by the read limits; anything else this large is kept as an artifact and the
            // model gets a preview and the id to page through it.
            if text.count > Self.artifactThreshold && call.name != "read_file" {
                let id = "a" + String(UUID().uuidString.prefix(8)).lowercased()
                lock.locked { artifacts[id] = text }
                result.data = ["summary": "Result saved as artifact; read it in pages with read_artifact", "artifact_id": .string(id),
                               "preview": .string(String(text.prefix(Self.artifactPreview)))]
                result.truncated = true
            }
            return result
        } catch let error as AgentToolError {
            return .failure(error.code, error.message, recovery: error.recovery ?? (error.code.contains("SNAPSHOT") ? "Read the file again" : nil))
        } catch is CancellationError {
            return .failure("CANCELLED", "The request was stopped")
        } catch {
            return .failure("TOOL_FAILED", "Tool failed: \(error.localizedDescription)", recovery: "Inspect path, permissions and arguments")
        }
    }

    private func changed(_ change: AgentFileChange, snapshotID: String?) -> AgentToolResult {
        lock.locked {
            if let old = change.movedFrom { changedFiles.remove(old) }
            if change.after == nil { changedFiles.remove(change.path) } else { changedFiles.insert(change.path) }
        }
        return .success(AgentWorkspace.modelJSON(change, snapshotID: snapshotID), change: change)
    }

    private func run(_ name: String, _ args: AgentArguments) async throws -> AgentToolResult {
        let root = workspace.root
        switch name {
        case "op_list_projects", "op_search", "op_read", "op_form", "op_draft", "op_breakdown":
            guard let agent = openProject else { throw OPError.consent }
            return try await agent.run(name, args)
        case "list_files":
            return try project.listFiles(path: args.string("path", default: "."), glob: args.optionalString("glob"),
                                         limit: args.int("limit", 200), cursor: args.optionalString("cursor"), workspace: workspace)
        case "search_text":
            return try project.searchText(query: try args.string("query"), path: args.string("path", default: "."), glob: args.optionalString("glob"),
                                          regex: args.bool("regex"), limit: args.int("limit", 50), context: args.int("context", 0),
                                          cursor: args.optionalString("cursor"), workspace: workspace)
        case "find_symbols":
            return try project.findSymbols(query: try args.string("query"), path: args.optionalString("path"), limit: args.int("limit", 30), workspace: workspace)
        case "read_file":
            return .success(try workspace.read(path: try args.string("path"), startLine: args.int("start_line", 1), endLine: args.optionalInt("end_line")))
        case "show_file":
            let url = try workspace.resolve(try args.string("path"), mustExist: true)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let isImage = AgentImageService.extensions[url.pathExtension.lowercased()] != nil
            return .success(["file": ["path": .string(workspace.relative(url)), "bytes": .number(Double(size)), "kind": .string(isImage ? "image" : "file")],
                             "shown": true])
        case "replace_text":
            let oldText = try args.string("old_text")
            do {
                let result = try workspace.replaceText(path: try args.string("path"), snapshotID: try args.string("snapshot_id"), oldText: oldText,
                                                       newText: try args.string("new_text"), expectedCount: args.int("expected_count", 1))
                return changed(result.change, snapshotID: result.snapshotID)
            } catch let error as AgentToolError where error.code == "NO_MATCH" {
                let count = oldText.split(separator: "\n", omittingEmptySubsequences: false).count
                guard count > Self.longOldTextLines else { throw error }
                // Small models fail to copy a long block exactly; a way without a long copy helps more than a retry.
                let hint = "old_text has \(count) lines; a block this long is easier to change with edit_file (op replace, start_line and end_line from read_file) than to copy exactly"
                throw AgentToolError(error.code, error.message, recovery: [error.recovery, hint].compactMap { $0 }.joined(separator: ". "))
            }
        case "edit_file":
            let edits = try args.array("edits").map { item -> AgentWorkspace.FileEdit in
                let o = AgentArguments(values: item.objectValue ?? [:])
                return AgentWorkspace.FileEdit(op: try o.string("op"), startLine: o.optionalInt("start_line"), endLine: o.optionalInt("end_line"),
                                               beforeLine: o.optionalInt("before_line"), content: o.string("content", default: ""))
            }
            let result = try workspace.edit(path: try args.string("path"), snapshotID: try args.string("snapshot_id"), edits: edits)
            return changed(result.change, snapshotID: result.snapshotID)
        case "create_file":
            let result = try workspace.create(path: try args.string("path"), content: try args.string("content"))
            return changed(result.change, snapshotID: result.snapshotID)
        case "write_file":
            let result = try workspace.writeFile(path: try args.string("path"), snapshotID: try args.string("snapshot_id"), content: try args.string("content"))
            return changed(result.change, snapshotID: result.snapshotID)
        case "append_file":
            let result = try workspace.append(path: try args.string("path"), snapshotID: try args.string("snapshot_id"), content: try args.string("content"))
            return changed(result.change, snapshotID: result.snapshotID)
        case "create_directory":
            return .success(try workspace.createDirectory(path: try args.string("path")))
        case "move_file":
            return changed(try workspace.move(path: try args.string("path"), snapshotID: try args.string("snapshot_id"), destination: try args.string("destination")), snapshotID: nil)
        case "delete_file":
            return changed(try workspace.delete(path: try args.string("path"), snapshotID: try args.string("snapshot_id")), snapshotID: nil)
        case "run_process":
            let argv = args.array("argv").compactMap(\.stringValue)
            let processes = self.processes
            let cwd = args.string("cwd", default: ".")
            let timeout = args.int("timeout_ms", 60_000)
            let background = args.bool("background")
            // The wait blocks a thread, not the cooperative pool. Stop ends the program right away.
            let value = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, Error>) in
                    Thread { continuation.resume(with: Result { try processes.start(argv: argv, cwd: cwd, timeoutMs: timeout, background: background) }) }.start()
                }
            } onCancel: { processes.stopAll() }
            return .success(value)
        case "read_process":
            return try processes.read(id: try args.string("process_id"), cursor: args.int("cursor", 0))
        case "stop_process":
            return .success(try processes.stop(id: try args.string("process_id")))
        case "git_status":
            return try AgentGit.run(["status", "--short", "--branch", "--untracked-files=all"], in: root)
        case "git_diff":
            var arguments = ["diff", "--no-ext-diff", "--no-textconv"]
            if args.bool("staged") { arguments.append("--staged") }
            if let path = args.optionalString("path") { arguments += ["--", workspace.relative(try workspace.resolve(path, mustExist: false))] }
            return try AgentGit.run(arguments, in: root)
        case "git_log":
            var arguments = ["log", "--oneline", "--decorate", "-n", String(min(max(args.int("limit", 10), 1), 30))]
            if let revision = args.optionalString("revision") { arguments.append(try AgentGit.checkedRevision(revision)) }
            return try AgentGit.run(arguments, in: root)
        case "git_show":
            let revision = try AgentGit.checkedRevision(try args.string("revision"))
            let path = workspace.relative(try workspace.resolve(try args.string("path"), mustExist: false))
            return try AgentGit.run(["show", "\(revision):\(path)"], in: root)
        case "web_search":
            return try await web.search(query: try args.string("query"), limit: args.int("limit", 5))
        case "web_fetch":
            return try await web.fetch(url: try args.string("url"))
        case "read_artifact":
            return try readArtifact(args)
        case "update_plan":
            return try updatePlan(args)
        case "ask_user":
            guard let askUser else {
                throw AgentToolError("NO_USER", "No one can answer questions in this run", recovery: "Make a reasonable assumption, state it, and continue")
            }
            let answer = await askUser(try args.string("question"), args.array("options").compactMap(\.stringValue))
            return .success(["answer": .string(answer)])
        case "go_to_definition", "find_usages", "get_problems", "run_tests":
            return try await runCodeTool(name, args)
        case "debug_start", "debug_step", "debug_evaluate", "debug_stop":
            return try await runDebugTool(name, args)
        case "generate_image":
            return try await generateImage(args)
        default:
            throw AgentToolError("UNKNOWN_TOOL", "Unregistered tool")
        }
    }

    private func readArtifact(_ args: AgentArguments) throws -> AgentToolResult {
        let id = try args.string("artifact_id")
        guard let text = lock.locked({ artifacts[id] }) else {
            throw AgentToolError("UNKNOWN_ARTIFACT", "artifact_id \(id) is unknown", recovery: "Use the artifact_id a tool result gave")
        }
        if let query = args.optionalString("query"), !query.isEmpty {
            guard query.count <= 200 else { throw AgentToolError("INVALID_ARGUMENTS", "query must be 1-200 characters") }
            var matches: [JSONValue] = []
            var offset = 0
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                if line.range(of: query, options: .caseInsensitive) != nil {
                    matches.append(["line": .number(Double(index + 1)), "offset": .number(Double(offset)), "text": .string(String(line.prefix(300)))])
                    if matches.count >= 50 { break }
                }
                offset += line.count + 1
            }
            return .success(["matches": .array(matches)])
        }
        let offset = max(0, args.int("offset", 0))
        let limit = min(max(args.int("limit", 16_384), 1), 65_536)
        let content = String(text.dropFirst(offset).prefix(limit))
        var data: [String: JSONValue] = ["content": .string(content), "offset": .number(Double(offset))]
        if offset + content.count < text.count { data["next_offset"] = .number(Double(offset + content.count)) } else { data["end"] = true }
        return .success(.object(data))
    }

    private func updatePlan(_ args: AgentArguments) throws -> AgentToolResult {
        let steps = args.array("steps").compactMap { item -> AgentPlanStep? in
            guard let step = item["step"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let status = item["status"]?.stringValue.flatMap(AgentPlanStep.Status.init(rawValue:)) else { return nil }
            return AgentPlanStep(step: String(step.prefix(200)), status: status)
        }
        guard !steps.isEmpty, steps.allSatisfy({ !$0.step.isEmpty }) else { throw AgentToolError("INVALID_ARGUMENTS", "Provide 1–20 non-empty steps") }
        guard steps.filter({ $0.status == .inProgress }).count <= 1 else {
            throw AgentToolError("INVALID_ARGUMENTS", "At most one step can be in_progress", recovery: "Mark finished steps done and keep one in_progress")
        }
        lock.locked { plan = steps }
        let closed: Set<AgentPlanStep.Status> = [.done, .skipped]
        return .success(["done": .number(Double(steps.filter { $0.status == .done }.count)),
                         "skipped": .number(Double(steps.filter { $0.status == .skipped }.count)),
                         "total": .number(Double(steps.count)),
                         "next": .string(steps.first { !closed.contains($0.status) }?.step ?? "all steps closed")])
    }

    private func generateImage(_ args: AgentArguments) async throws -> AgentToolResult {
        guard let images = self.images else { throw AgentToolError("UNSUPPORTED", "No image model is configured") }
        let prompt = try args.string("prompt").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { throw AgentToolError("INVALID_ARGUMENTS", "prompt must not be empty") }
        let path = try args.string("path")
        let ext = (path as NSString).pathExtension.lowercased()
        guard AgentImageService.extensions[ext] != nil else {
            throw AgentToolError("INVALID_ARGUMENTS", "path must end in .png, .jpg, .jpeg or .webp", recovery: "Use a path like images/logo.png")
        }
        let target = try workspace.resolve(path, mustExist: false, forWrite: true)
        if FileManager.default.fileExists(atPath: target.path) {
            throw AgentToolError("ALREADY_EXISTS", "Destination already exists", recovery: "Choose a new file name, e.g. add -2 before the extension")
        }
        let size = args.string("size", default: AgentImageService.defaultSize)
        guard size.range(of: #"^\d{2,4}x\d{2,4}$"#, options: .regularExpression) != nil else {
            throw AgentToolError("INVALID_ARGUMENTS", "size must look like 1024x1024")
        }
        var reference: AgentImageService.Image?
        if let value = args.optionalString("reference_image"), !value.isEmpty {
            guard images.supportsEditing else {
                throw AgentToolError("UNSUPPORTED", "The image model cannot edit images", recovery: "Generate a new image from a text prompt instead")
            }
            let url = try workspace.resolve(value, mustExist: true)
            let bytes = try FileIOGate.read(url)
            guard bytes.count <= AgentImageService.maxReferenceBytes, let mime = AgentImageService.mimeType(bytes) else {
                throw AgentToolError("NOT_AN_IMAGE", "reference_image is not a PNG, JPEG or WebP image up to 20 MiB", recovery: "Pass an image file path")
            }
            reference = AgentImageService.Image(bytes: bytes, mimeType: mime)
        }
        let allowed = lock.locked { () -> Bool in
            guard imagesThisRun < AgentImageService.maxImagesPerRun else { return false }
            imagesThisRun += 1
            return true
        }
        guard allowed else {
            throw AgentToolError("LIMIT_REACHED", "At most \(AgentImageService.maxImagesPerRun) images per turn", recovery: "Show the user what you have and ask before making more")
        }
        let started = Date()
        let image = try await images.generate(prompt: prompt, size: size, reference: reference)
        let seconds = Date().timeIntervalSince(started)
        // The file type follows the bytes the model returned; a mismatching extension is corrected and reported.
        let finalPath = AgentImageService.extensions[ext] == image.mimeType ? path
            : (path as NSString).deletingPathExtension + "." + AgentImageService.fileExtension(image.mimeType)
        let change = try workspace.createBinary(path: finalPath, bytes: image.bytes)
        var data: [String: JSONValue] = ["path": .string(change.path), "model": .string(images.model), "size": .string(size),
                                         "edited": .bool(reference != nil), "bytes": .number(Double(image.bytes.count)),
                                         "seconds": .number((seconds * 10).rounded() / 10), "model_can_view": false, "shown": true]
        if let (width, height) = AgentImageService.pngSize(image.bytes) {
            data["width"] = .number(Double(width))
            data["height"] = .number(Double(height))
        }
        if finalPath != path { data["note"] = .string("Saved as \(change.path): the model returned \(image.mimeType)") }
        return .success(.object(data), change: change)
    }
}
