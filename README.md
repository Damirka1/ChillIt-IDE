# Just Chill It — ChillIt IDE

[Русская версия](README.ru.md)

ChillIt IDE is a native multi-language IDE for macOS, Windows and Linux. It is written in Swift and uses [AlloyUI](https://github.com/Damirka1/AlloyUI) for its window, controls, and editor (Metal on macOS, Vulkan on Windows and Linux). The goal is to open local projects quickly and keep typing responsive during loading, indexing, and builds.

## Screenshots

The pictures show made-up projects and tasks.

**AI assistant**: next to the code it talks about, with Copy, Insert and Apply on every code block

![AI chat explaining grandTotal next to the Swift file it is about](docs/Screenshots/ai-assistant.png)

**Android**: the app runs on an emulator inside the IDE, with its log in Logcat below

![A Compose app on the emulator screen in the right panel and its log in the Logcat panel](docs/Screenshots/android.png)

**Run configurations**: found in every part of a project: Swift, Android, Gradle and CMake, also in subfolders

![Run menu with Swift, Android, Gradle and CMake configurations of one project](docs/Screenshots/run-configurations.png)

**Commit message written by AI**: from the selected changes, in the style of the recent commits

![Commit panel with one changed file and a message written by AI](docs/Screenshots/commit-message.png)

**Break down with AI**: a task becomes subtasks with types, story points, estimates, order and dates, reviewed before they are created

![Table of five proposed subtasks with type, story points, estimate and dates](docs/Screenshots/openproject-breakdown.png)

**Today**: what to say at the daily meeting: late tasks, tasks that wait, plans and commits

![Today page with overdue, waiting and planned tasks and a text for the team chat](docs/Screenshots/openproject-today.png)

**OpenProject Kanban board**: status lanes loaded per status, with workflow checks before a move

![Kanban board with New, In progress, In review and On hold lanes](docs/Screenshots/openproject-kanban.png)

**Dragging a card**: the card lifts, the target lane opens a slot, and the drop saves the new status at once

![A lifted task card over the In progress lane, which shows a dashed drop slot](docs/Screenshots/openproject-kanban-drag.png)

**Gantt chart**: dragging a bar shows which other tasks move with it and by how many days

![Gantt chart with a dragged bar, the shifted tasks behind it and a list of what moves](docs/Screenshots/openproject-gantt.png)

**Gantt in the dark theme**: with frozen task columns, weekends, today's line and dependency arrows

![Dark-theme Gantt chart in week zoom](docs/Screenshots/openproject-gantt-dark.png)

**CodeLens usages** next to the declaration, with the author of the last change

![Popup listing the two usages of Subtotal under its CodeLens link](docs/Screenshots/codelens-usages.png)

**Debugger value inspector** at a breakpoint in a C# program, with inline values

![C# debugger paused on a breakpoint with an expanded object in the value inspector](docs/Screenshots/debugger-inspector.png)

**Breakpoint settings** with a condition and a hit count

![Breakpoint card with Enabled, Condition, Hit count and Log message fields](docs/Screenshots/breakpoint-settings.png)

**Tailwind CSS completion** in an HTML file

![ChillIt IDE suggesting Tailwind CSS background classes in an HTML file](docs/Screenshots/tailwind-completion.png)

**Run/Debug Configurations** for a package.json script

![npm configuration with package, script, package manager, arguments, and environment fields](docs/Screenshots/npm-run-configuration.png)

**Node.js debugger** paused at a breakpoint

![Node.js breakpoint with the call stack and local variables visible](docs/Screenshots/node-debugging.png)

**Editor context menu** with two selected lines

![Editor context menu next to two selected lines](docs/Screenshots/editor-context-menu.png)

## Features

**Database** works with local SQLite files out of the box (no Java or network needed) and connects to PostgreSQL, SQL Server, MySQL and MariaDB through a bundled JDBC bridge. Pinned drivers download with a progress bar and SHA-256 verification or install offline from a local `.jar`, and credentials stay in the macOS Keychain or Windows Credential Manager. Browse schemas, tables, views and columns in the right panel, run dialect-aware SQL in console tabs (`Ctrl+Enter`, `Ctrl+Shift+Enter`, `Ctrl+Space` completion, `Auto`/`Manual` transactions), edit values inline right inside table cells (`Enter`, `Esc`, `Tab`, `NULL`, per-cell revert), export to CSV/JSON/TSV, and ask AI about schemas or errors in an isolated chat that never runs SQL automatically.

**OpenProject** supports browser sign-in through OpenProject itself or Keycloak device sign-in, project search and task editing. Use the checkmark below AI Assistant to connect. You can grant the agent temporary access to one project and review its drafts before saving. **Start work** creates the task's branch and moves the task to "In progress"; commits then carry its number, and the time spent on the branch can be logged. **Break down with AI** proposes subtasks with types, story points, estimates and order, dragging on the Gantt chart shows which tasks move along, and **Today** prepares the daily stand-up.

**Editor and workspace**
- Project tree with context menu, inline rename, and deletion to the Trash / Recycle Bin.
- Drag in the editor to select text, or drag across line numbers to select whole lines. The editor context menu includes Cut, Copy, Paste, Select All, Find, and Comment Line.
- Pinned tabs, middle-click closing, tab context actions, and compact multiple-row or scrolling overflow. Closing an unselected tab keeps the scroll position.
- Native Markdown with **Editor / Split / Preview**, live updates, synchronized scrolling, formatting, highlighted code, tables, links, and relative images.
- PDF tabs with scrollable pages, zoom, and the current page number.
- Each project remembers its open tabs, pins, run configuration, and layout.
- Tabs, Find/Replace (`Ctrl+F` / `Ctrl+H`), Go to File (`Ctrl+O`), and Find and Replace in Files (`Ctrl+Shift+F`) with whole words, regular expressions and a preview of the changes.
- Horizontal scrollbar (`Shift+Wheel` / trackpad), compact minimap that never overlaps the end of long lines, and code block folding.
- Customizable **Keymap** (JetBrains and VS Code presets), multiple terminal tabs with search and clickable links, and global **Proxy** settings (HTTP / SOCKS5) shared across driver downloads, AI Assistant, OpenProject and child tools.
- Recent Files (`Ctrl+E`), Go to Line (`Ctrl+L`, `line` or `line:column`), and up to 10 Recent Projects in the app menu, Welcome screen, macOS Dock menu, and Windows Taskbar/Start Jump List.
- Smart typing: brackets and quotes close themselves (and typing the closer steps over it), Enter after `{`, `(`, `[` or Python's `:` indents the next line, Tab/Shift+Tab indent and outdent the selected lines, Backspace removes a whole indent level and Home goes to the first non-blank character. Each can be turned off in Settings → Editor.
- Line commands on the caret's line or every selected line: Comment with Line Comment (`Ctrl+/`, in any language with line comments, also shell, YAML, SQL and similar files), Duplicate (`Ctrl+D`), Delete (`Ctrl+Backspace`) and Move Up/Down (`Alt+Shift+Up/Down`). Each is one undo step.
- UTF-8 with or without BOM, LF/CRLF preservation, background reads and saves, and external-change conflict detection.
- Settings window with categories: appearance and interface language (English or Russian), view (context-aware visibility for NuGet/Git panels and tool window button switches), editor, files (autosave, clean-ups on save, excluded folders), terminal, run and debug, per-language servers, SDKs and the keymap. The open session is restored on the next launch.
- New Project templates include React (Vite), Angular, Vanilla TypeScript (Vite), Swift Package, Python, C# Console (.NET), C++ (CMake), Kotlin (Gradle), Java (Gradle), a macOS SwiftUI app in an Xcode project (macOS only), and an empty project.
- Language servers restart with the new SDKs when Settings closes; the menu also has **Restart Language Servers**.
- Minimap with sections and Git/diagnostic marks, sticky scroll of enclosing scopes, indent guides, and `Ctrl`+wheel to change the font size.
- Multiple cursors (`Alt`+click, `Alt+J` next occurrence, `Ctrl+Shift+L` all occurrences, `Ctrl+Alt+Up/Down`) and structural selection (`Ctrl+W` / `Ctrl+Shift+W`).
- Call and type hierarchies from the language server.
- HTTP client: requests in `.http` files with variables and environments.
- Pull requests of a GitHub repository through the GitHub CLI: checks, changes by file, check out, create.
- Agents work in parallel in their own copies of a project (`git worktree`) and use the tools of MCP servers from `mcp.json`.
- **From a task to a pull request**: **Give to the agent** on an OpenProject task makes a branch and a copy of the project, and the agent does the task there and runs the tests. You look at the changes, edit the text and open the pull request; until then nothing is pushed. After a review the agent goes on in the same chat and **Update the pull request** adds a commit.
- Split editor (`Cmd+\` / `Ctrl+\`), code templates with Tab, bookmarks (`F11`) and a window with the TODO and FIXME comments of the project.
- Git in the editor: change bars in the gutter with Rollback and Stage Hunk, inline blame of the current line, Annotate, and the author of the last change next to the usage count.
- Local History: snapshots on save, rename, delete, rollback and refactoring, with a diff and restore, also for deleted files.
- Files above 20 MB open in a paged viewer with Tail and a line filter, for logs of any size.

**Language intelligence (LSP)** through the language server for each language:
- Web editing includes syntax highlighting for JavaScript, TypeScript, HTML, CSS, and SCSS. Tailwind CSS projects get class completion alongside the main language server.
- Diagnostics, completion, and Go to Declaration (`Ctrl+B` / `F12`).
- For external C# symbols, the bundled csharp-ls can open decompiled code in a read-only metadata tab. Use `Ctrl+F` to search it. No source files are added to the project.
- Semantic highlighting and clickable usage counts above declarations when supported by the language server. Toggle counts in Settings → Editor → CodeLens usage counts.
- In Settings → Color Scheme, choose All languages or override individual colors for one language. Pick a swatch or enter `#RRGGBB` and press Enter. Light and dark themes keep separate settings. Reset restores the inherited color.
- Settings → Editor → Highlighting controls nested bracket colors, matching pairs, case-sensitive whole-word occurrences, and TODO/FIXME/HACK markers. These features work locally without a language server. Choose bracket and marker colors in Color Scheme.
- Find Usages (`Alt+F7` / `Shift+F12`): a filterable list of every reference across the project.
- Rename Symbol (`Shift+F6` / `F2`): open files change in their editors and can be undone; other files are rewritten on disk with their encoding and line endings kept.
- Reformat File (`Ctrl+Alt+L`) with the server's formatter, for example clangd or SourceKit-LSP.
- Show Context Actions (`Alt+Enter`): the server's quick fixes and refactorings at the caret, such as clangd's fix-its.
- Quick Documentation on hover or with `F1` / `Ctrl+Q`: signature and doc comment of a symbol, in any language, also without a language server.
- File Structure (`Ctrl+F12`): classes, functions and fields of the file, with a filter.
- Go to Symbol (`Ctrl+Alt+O`, the Symbols tab of Search Everywhere): classes and functions across the project from every running language server.
- Parameter Info: the signature of the call being typed appears after `(` or `,` with the current parameter highlighted; `Ctrl+P` shows it on demand.

**AI assistant** for any OpenAI-compatible server (vLLM, llama.cpp, Ollama, LM Studio, DeepSeek):
- Chat panel (`Ctrl+Shift+I`) about the open file or selection. Answers stream with the model's thinking and Markdown; code blocks have Copy, Insert and Apply, and Apply shows a diff first.
- **Agent** mode changes files itself, with an undo for every answer. It finds definitions, usages and errors through the language servers and runs the project's tests before it says it is done.
- **The agent has a debugger.** For a failed test, **Find the Cause with AI** runs it under the debugger, looks at the real values where they go wrong, fixes the code and runs the test again. It sets breakpoints, steps and evaluates expressions; tests with pytest, and programs with every debugger of the IDE.
- Every project keeps its chats, also after a restart. They work in the background: a notification says when an answer is ready or the agent asks something.
- Chat mode (`Cmd+3` / `Alt+3`) puts the chat in place of the editor, with all chats by project on the left and the changed files with their diff on the right.
- Inline completions as ghost text: `Tab` accepts, `Alt+Right` takes the next word, `Alt+\` asks right away.
- `Ctrl+K` edits the selection from a prompt, with a preview before it is applied.
- Server addresses and API keys are set in Settings → AI. Keys are kept in the macOS Keychain or Windows Credential Manager, not in the settings file. For a self-hosted server the model is picked by its context length. The same page has profiles, the context size sent with chat, and a thinking switch.

**Run and debug**
- The debugger stops at uncaught or at all exceptions. The Test Runner measures coverage of Swift, Python, .NET and Gradle tests and shows it in the editor.
- Run configurations are detected for Swift packages, Python and Node.js scripts, .NET, CMake, Gradle, Xcode projects, and scripts in workspace `package.json` files, also when the project is in a folder below the opened one. The **Run/Debug Configurations** dialog lets you choose the npm script and package manager or use lock-file detection. Custom configurations are stored in `.chillit/run-configurations.json`.
- Android apps (Gradle with the Android Gradle Plugin) build, install, and start on a phone or an emulator chosen in the toolbar. The app's log goes to the Run panel. **Debug** works the same way for Java, Kotlin, and Compose, without extra tools. Requires the Android SDK; without a JDK in Settings or `JAVA_HOME`, the one in Android Studio is used.
- The **Android** panel shows and controls the screen of an emulator or a phone with USB debugging on; the screen can be moved to its own window. The **Files** tab copies files to and from the device, also by drag and drop (out of the IDE only on macOS). Both go through adb, and nothing is installed on the device. Typing from the computer is limited to English letters, digits, and signs.
- The **Logcat** panel shows the log of the project's app, of another app, or of the whole device, filtered by level and text (`tag:Name`, `-word`).
- Debug a JavaScript file or an npm script with the bundled `vscode-js-debug` adapter. Debugging uses DAP with ordinary and conditional breakpoints, a call stack, variables, and a debug console.
- While paused, values appear at the end of source lines; hover a variable or click its value to inspect it as a tree, text, JSON or hex, pin it in a window that follows each step, add it to Watches, or set a new value.
- Breakpoint settings next to the gutter dot (right-click): condition, hit count, log message (logpoint), enable or disable.
- Run or debug (pytest) a single test from the ▶ icon next to it; failures appear under the test.

**Tool windows**
- Integrated terminal for each project (POSIX PTY on macOS, ConPTY on Windows).
- Git: commit panel (with Commit & Push), Initialize Git Repository (`master` by default) for non-Git folders, Fetch / Pull (fast-forward with merge/rebase fallback) / Push, conflict resolution in the editor (mine, theirs or both) with Continue / Skip / Abort for merge, rebase, cherry-pick and revert (auto `-u` on first push), ahead/behind counters on the branch widget, Git Log with a branch graph, branch and text filters, commit details, and a visual diff viewer.
- Test Runner for `swift test`, `pytest`, `dotnet test`, Gradle `test`, and `ctest`, with a tree of suites and tests, durations, failure output, jump to the failing line, and rerun of all or failed tests.
- **What broke the test?** The IDE remembers the code of every test run, also without commits and without Git. A failed test says when it last passed, **What Changed** shows the files that changed before its first failure, and the agent gets them too. A test that fails with the same code is called unstable. The copies stay on the computer and go away after a month.
- NuGet (shown automatically in C# / F# `.NET` projects, configurable in Settings → View): search, install, update, remove, and restore packages, including central package management through `Directory.Packages.props`.
- Monitoring: live CPU, memory, and thread metrics of the running or debugged process.

Right-click a file in the Project tree for file-level Git actions. Right-click a commit in the log to cherry-pick or revert it, start a branch from it, or rebase interactively. Amend and stash are in the Commit window.

## Language support

| Language | Projects | Language server | Debugger |
| --- | --- | --- | --- |
| Swift | Swift Package Manager; Xcode `.xcodeproj` on macOS | SourceKit-LSP | `lldb-dap` |
| C++ / C | CMake (built into `build/`) | clangd | `lldb-dap` |
| C# | SDK-style `.csproj` in `.sln` / `.slnx` | csharp-ls | `netcoredbg` |
| Java | Gradle (JVM) | Eclipse JDT LS | Java Debug Server through JDT LS |
| Kotlin | Gradle (JVM) | Kotlin Language Server | `kotlin-debug-adapter` |
| Python | Scripts, `pyproject.toml` projects, `.venv` | Pyright | `debugpy` |
| JavaScript / TypeScript | Node.js, npm projects | TypeScript Language Server | `vscode-js-debug` for Node.js |
| HTML | Web projects | VS Code HTML Language Server | — |
| CSS / SCSS / Less | Web projects | VS Code CSS Language Server | — |
| Tailwind CSS | Projects with Tailwind CSS | Tailwind CSS Language Server | — |

Xcode projects (macOS only) list their schemes and targets, build through `xcodebuild`, and run or debug the macOS executable or app the scheme produces.

### SDKs and bundled tools

ChillIt does not ship SDKs. Choose them in **Settings → SDKs**: the Python interpreter, the .NET SDK, the JDK, CMake, a Swift or LLVM toolchain, and the Android SDK. Every process the IDE starts (terminal, builds, tests, debugging, NuGet, language servers) puts the chosen SDKs first on `PATH` and gets `JAVA_HOME` and `DOTNET_ROOT`. An empty field means the SDK is looked up on `PATH`.

The language servers and debug adapters are bundled, so nothing has to be installed separately: Pyright (with Node.js), clangd, csharp-ls, Eclipse JDT LS with the Java Debug Server, the Kotlin Language Server and Debug Adapter, debugpy, netcoredbg, TypeScript Language Server, the VS Code HTML and CSS language servers, Tailwind CSS Language Server, and `vscode-js-debug`. Node.js and npm are also bundled. The web project templates use npm from `PATH` when available and fall back to the bundled copy. JDT LS and the Kotlin tools run on bundled Temurin JREs (25 for JDT LS, 21 for the Kotlin tools), so projects can use any JDK version. SourceKit-LSP and `lldb-dap` come with the Swift toolchain or Xcode.

To create the bundle, run the following script. It downloads pinned versions, checks their checksums, and unpacks them into `Tools/<platform>` (`macos-arm64` or `windows-x64`). ChillIt finds that folder when it runs from the checkout, in `ChillItTools` next to the executable, or in `Contents/Resources/ChillItTools` of an app bundle.

```bash
swift Scripts/fetch-tools.swift
```

If a tool is not bundled, ChillIt looks it up on `PATH`. These variables override the lookup:

| Variable | Purpose |
| --- | --- |
| `CHILLIT_JDTLS` | Path to the `jdtls` launcher |
| `CHILLIT_JAVA_DEBUG_JAR` | Java Debug Server plugin JAR (`com.microsoft.java.debug.plugin-*.jar`) |
| `CHILLIT_KOTLIN_DAP` | Path to `kotlin-debug-adapter` |
| `CHILLIT_TOOLS` | Folder with bundled tools |

## Build and run

Use Swift 6.4 or later. Development and releases use 6.4.3 (`.swift-version`); on Windows it also fixes processes that kept each other's pipes open.

- **macOS**: macOS 26 or later on Apple Silicon and Xcode with a Swift 6.4+ toolchain.
- **Linux** (x64): SDL3 with its headers, the Vulkan loader and headers (`libvulkan-dev`), and SQLite (`libsqlite3-dev`). At run time a Vulkan graphics driver is needed; `secret-tool` keeps keys in the Secret Service, and `gio` moves deleted files to the Trash. `Scripts/package-linux.sh` builds an AppImage and a tar.gz.
- **Windows**: Visual Studio 2022 Build Tools with the C++ workload and Windows SDK, plus the LunarG Vulkan SDK. Set `VULKAN_SDK` to the SDK location and use a graphics driver that supports Vulkan.

ChillIt depends on a local copy of AlloyUI on the `dev` branch. `Package.swift` looks for it in `ALLOYUI_PATH`, then `../AlloyUI`, then `../Mobile/IOS/AlloyUI`.

```bash
git clone --branch dev https://github.com/Damirka1/AlloyUI.git ../AlloyUI
swift run -c release ChillItIDE
```

To open a folder or file at launch, pass it as an argument. To run the tests, use `swift test`.

```bash
swift run -c release ChillItIDE ./Sources
swift test
```

On macOS, use this script when you change the IDE and work in it. It signs the build with the Apple Development certificate that Xcode creates for you; after one **Always Allow** the Keychain knows the next builds too. Unsigned builds make it ask for the password again after every change.

```bash
Scripts/run-macos.sh
```

On macOS the shortcuts use `Cmd` instead of `Ctrl`.

### macOS app

The following script builds `dist/ChillIt.app` for Apple Silicon with the bundled tools and an icon, and signs it ad hoc. With `--dmg` it also creates a styled disk image with a background, Applications shortcut, and volume icon. To sign for distribution, set `CODESIGN_IDENTITY` to a Developer ID identity. To notarize the image, also set `NOTARY_PROFILE` to a `notarytool` keychain profile.

```bash
Scripts/package-macos.sh --dmg
```

ChillIt renders with Metal on macOS. It needs an AlloyUI `dev` checkout that includes [commit e5d586b](https://github.com/Damirka1/AlloyUI/commit/e5d586b618b0daeae058c710dca2f6a9673cf487), which lets the editor color single line numbers (used for test coverage). Older `dev` checkouts do not build.

### Windows package

On Windows (with Visual Studio 2022 Build Tools, Windows SDK, and Vulkan SDK), the script below builds a release `ChillItIDE.exe` with the embedded `.ico` and version info, bundles `Assets` and `ChillItTools`, creates a portable `.zip`, and builds an Inno Setup installer if `ISCC.exe` is installed:

```powershell
.\Scripts\package-windows.ps1 -Version 0.6.0
```

## Roadmap

- Benchmark results on Windows and on reference machines other than the one below.

## Performance targets

These are p95 targets for release builds on machines with SSDs. To measure them, run:

```bash
swift build -c release
```

```bash
swift Scripts/benchmark.swift --runs 10
```

The script creates a project with 30,000 files, then starts the app several times with `-bench.*` options. Each run opens the project, opens a 100 KiB or a 5 MiB Swift file and types while the project is still being indexed. The app writes its timings and quits; it does not change preferences, recent projects or the session. The script prints p50 and p95 for each scenario and exits with status 1 if a target is missed.

| Scenario | Target |
| --- | ---: |
| Cold launch to a window ready for input | ≤ 1 s |
| Open a local 100 KiB UTF-8 file | ≤ 100 ms |
| Open a local 5 MiB UTF-8 file | ≤ 300 ms |
| Input event to visible text change during indexing | ≤ 32 ms |

Results from 10 runs on an Apple M4 Mac with 16 GB of memory, release build, December 2026:

| Scenario | p50 | p95 |
| --- | ---: | ---: |
| Launch to a window ready for input | 140 ms | 159 ms |
| Open a local 100 KiB UTF-8 file | 28 ms | 95 ms |
| Open a local 5 MiB UTF-8 file | 160 ms | 162 ms |
| Input event to visible text change during indexing | 16 ms | 16 ms |

Launch is measured from process start, with the system file cache warm; the first launch after a fresh build took about 1 s. Typing is timed from the edit to the next frame, so it includes the wait for the display refresh (16.7 ms at 60 Hz).

## Source layout

| Path | Responsibility |
| --- | --- |
| `Sources/ChillItCore/` | UI-independent logic: files and encodings, workspace index and search, Git, LSP and DAP clients, run configurations, test runners, NuGet, Xcode projects, process metrics, and the PTY |
| `Sources/ChillItIDE/` | AlloyApp entry point, workspace window, editor chrome, and tool panels |
| `Tests/ChillItCoreTests/` | Unit tests for `ChillItCore` |

## License

ChillIt IDE is proprietary software: the source code is published for reference, not under an open-source license. Official builds may be downloaded and used free of charge, for personal and commercial work. See [LICENSE](LICENSE) for the terms and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for the bundled components and their licenses.
