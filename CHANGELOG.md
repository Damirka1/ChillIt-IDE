# Changelog

## 0.9.3 — 2026-12-25

### Added

- **Find the Cause with AI** for a failed test, in the Tests panel and in the menu of the test's icon. The agent runs the test under the debugger, looks at the real values, finds where they go wrong, fixes the code and runs the test again. The chat shows each stop and value.
- The agent can debug: it sets breakpoints, also conditional ones, steps, evaluates expressions and pauses a program that hangs. It works with pytest tests and with the programs the IDE can debug, and needs the permission to run programs.
- **What broke the test?** A failed test says when it last passed and shows the files that changed between that run and its first failure, also without commits and without Git. When nothing changed, it says that the test is unstable. The agent gets the same changes. The setting for the local history turns this off too.
- The Tests panel shows the results of the tests that the agent runs.
- **From a task to a pull request.** **Give to the agent** on an OpenProject task makes a branch and a copy of the project, and the agent does the task there, asks when something is unclear and runs the tests. Your files stay as they are.
- A chat with its own copy of the project shows its changes file by file and opens a pull request with them: one commit in your name and the agent's summary as the text, which you can edit, with a mention that OpenProject links to the task. The dialog says how the tests went and which unpushed commits would come along. Later changes go to the same pull request.
- The agent runs the tests also in its own copy of the project.

### Fixed

- Python tests run again on Windows: without coverage pytest got its arguments in the wrong places and ended with code 4.
- **Debug Tests** next to a pytest test debugs that test and not the selected run configuration.
- The mark on the line of a failed assertion appears and goes away with the result, not one run later.
- A click on the icon of a test runs it and no longer folds its code.
- Changes taken from an agent's copy leave out caches such as `__pycache__` that the project does not ignore.
- Pull requests show all their files when some have Windows line ends.
- Dates of commits are in the user's time zone on Windows.
- A pull request without a description can be created on Windows, and as a draft it stays a draft.

## 0.9.2 — 2026-12-24

### Added

- **The IDE tells about new versions.** It looks for one when it starts and once a day, shows one notification, and keeps a button in the title bar. The button downloads the update, checks it and opens the installer. Check for Updates… is in the main menu, and the automatic check can be turned off in Settings → Appearance.

### Changed

- The prompt in the side panel looks like the one in the chat mode: the text first, then the options with icons, in as few lines as they need. A long file name no longer pushes the options onto lines of their own.
- The description of a pull request is shown as formatted text with code blocks.

### Fixed

- Long names of projects and branches no longer cover the run buttons, and long paths no longer cover the status bar.
- Search results show the text around the match, TODO shows the comment of a long line, and the hierarchy shows the file and line first.
- The HTTP client shows the whole reason when there is no answer, and a long request name no longer hides the status.
- The buttons and results in the Tests panel, the title of the Git log and the number of problems are no longer cut or covered.
- A project without a repository on GitHub gets a clear message in Pull Requests.

## 0.9.1 — 2026-12-24

### Changed

- **The chat looks new**: answers have headings, bold text, nested lists, quotes and tables, and their code has the colors of the editor. A long line of code goes on below its beginning.
- The prompt of the chat mode is one box with everything about the question below the text: files, Ask or Agent, what the agent may do, thinking and the model.
- The buttons of a message show under the pointer and below the last answer only.

### Fixed

- The prompt of the chat mode is at the bottom of a wide window instead of in its middle.
- Answers of the AI Assistant show code inside bold text without its backticks, and the first line of a list item lines up with the others.
- The status bar no longer shows the position in the hidden editor in the chat mode.

## 0.9.0 — 2026-12-23

### Added

- **Chats are kept**: every project has its own chats with the AI Assistant, and they are still there after a restart, with the draft, the changed files and what the agent remembers. The history menu opens, renames and deletes them.
- **Chats work in the background**: open another chat or project while the agent works. A notification says when an answer is ready or the agent asks something; two agents never change the same project at once.
- **Chat mode** (`Cmd+3` on macOS, `Alt+3` elsewhere): a large chat in place of the editor, your chats by project on the left with a search through what was said, and the files a chat changed on the right with their diff and an undo for each. Opening a file brings the editor back.
- **More of Git**: Amend in the Commit window changes the last commit; stash the selected files under a name and bring them back; a right click on a commit in the log cherry-picks or reverts it, starts a branch there, or opens an interactive rebase that reorders, renames, joins and drops commits.
- **Split editor** (`Cmd+\` / `Ctrl+\`): two files next to each other or one under the other, also from the menu of a tab. A click chooses the half the commands go to; the split comes back after a restart.
- **Code templates**: `fori`, `iter`, `trycatch`, `main`, `test` and others with Tab, which then goes from one place to fill in to the next. Your own ones are in a file (Edit Code Templates in Search Everywhere). Completions of the language servers have places to fill in too.
- **Bookmarks and TODO**: `F11` marks a line; the TODO window lists the bookmarks and the `TODO` and `FIXME` comments of the project.
- **`.editorconfig`**: indentation, line endings, trailing spaces, the final newline and the line length of each file. A file indented with tabs keeps getting tabs.
- A new name of a file in the project tree updates the imports of it when the language server supports that.
- **Exception breakpoints**: the debugger stops at uncaught exceptions, at every exception or at none (the button in the Debug window), and writes what was thrown to the console.
- **Call and type hierarchies** (`Ctrl+Alt+H`, `Ctrl+Shift+H`): who calls a function and what it calls, the types above and under a type, as a tree that opens level by level.
- **Test coverage**: With Coverage in the Test Runner colors the line numbers by what the tests ran and lists the files with their shares (Swift, pytest with `coverage`, .NET with `coverlet.collector`, Gradle with JaCoCo).
- **Agents in parallel**: an agent can work in its own copy of the project (`git worktree`, in the menu of the chat mode button), so several of them change one project at once. Take the changes into the project when you like them; what was not taken stays on a branch.
- **MCP servers for the agent**: list them in `mcp.json` (Edit MCP Servers in Search Everywhere, or the model menu of the chat) in the format other programs use. Their tools work while programs are allowed.
- **Pull requests**: the open ones of the repository with their checks, reviews and changes by file; check one out or open a new one from the current branch (Pull Requests in the branch menu). Uses the GitHub CLI `gh` and its sign-in.
- **HTTP client**: `▶` next to a request in an `.http` file sends it and shows the answer. Variables and environments (`http-client.env.json`) work as in JetBrains IDEs; response scripts are not run.
- **The agent uses the language servers**: it goes to definitions, finds usages and reads the errors of a file, and runs the project's tests (Swift, pytest, .NET, Gradle, CTest). Before it says it is done it checks the files it changed for errors and, when it may start programs, runs the tests.
- **Git conflicts**: a bar above a conflicted file goes through the conflicts and takes your version, theirs or both; the Commit window continues, skips or aborts a merge, rebase, cherry-pick or revert. Pull with Merge or Rebase says when it stopped at conflicts.
- **Replace in files**: Find in Files has whole words, regular expressions and a replacement with a preview; the bar in the editor has the same options. Files such as `.github/workflows/ci.yml` are searched too.
- Files in Windows-1251, Windows-1252, CP866 and UTF-16 and files with mixed line endings open and are saved as they were.
- The project tree, Git status and open files follow changes made by other programs at once.
- A completed name brings its import when the language server offers one.
- Breakpoints stay with their line of code while you edit and are kept between launches.
- Closing the window or a tab with unsaved changes asks what to do with them.
- Open files with the same name show their folder in the tab.
- Several lines pasted into a shell that supports it are inserted without running one by one.

### Changed

- Undo takes back words instead of single letters, and reloading a file from disk keeps the undo history.
- Chinese, Japanese and Korean characters and emoji are drawn on Windows and Linux and take two cells in the terminal.
- The window no longer redraws while nothing happens.

### Fixed

- A folder given with a slash at its end no longer freezes the window.
- Swift tools start when the IDE itself was started with `swift run`.
- Rolling back or staging a file such as `[id].tsx` no longer touches files its name matches as a pattern.
- A merge can be committed after its conflicts are resolved, and Git works before the first commit.
- The terminal no longer crashes when it is resized under a full-screen program.
- Closing the window asks first when the AI Assistant is still working.
- Stop in the AI Assistant ends the running program with everything it started, and the agent cannot reach `.git` under another spelling or through a folder link.
- A language server that crashed starts again by itself.
- A file deleted on disk can be saved again.
- Run does not start when saving a file failed.
- Signing in to OpenProject again works while a program started during the last sign-in is running.
- The last picture of an Android device's screen no longer waits for the next change.
- On Linux a closed pipe no longer ends the IDE, and files are shown in the file manager.
- Applying a rename or another previewed change leaves a file alone when it changed on disk while the preview was open, and says so.
- The status bar no longer stays at "Saving…", "Pushing…" or "Opening…" after the action failed, and does not switch to a file saved in the background.
- A rename is reported when it is applied, not when its preview opens.
- The preview of a change and Local History name the two versions they compare instead of HEAD and Working Tree.
- Projects in `/tmp` and `/var` on macOS show Git status, diagnostics and open files correctly, and C and C++ completions there bring their `#include`.

## 0.8.2 — 2026-12-20

### Fixed

- Go to Declaration into a file outside the project opens it as a tab instead of replacing the project with its folder, so Back works and the project no longer reopens in that file.
- Generated library interfaces and system temporary folders no longer appear in recent projects; existing entries are hidden.
- The recent projects list on the start page scrolls.
- On macOS a double click on the title bar's buttons no longer resizes the window, and the second click is not lost.

## 0.8.1 — 2026-12-18

### Added

- **Documentation on hover**: rest the pointer on a name to see its signature and the comment above its declaration; `F1` / `Ctrl+Q` shows the same for the name under the caret. Language servers answer first; without one, ChillIt reads the comments (`//`, `/* */`, `#`, `--`, `<!-- -->`, Python docstrings) in the file and the project, in any language. Settings → Editor → Documentation on hover.
- OpenProject tasks: a click selects a row, card or bar, a double click opens it, and the context menu changes the status or copies the number, title and link.
- On Linux the Android device's screen is shown with the system's FFmpeg.
- A proprietary license and third-party notices.

### Changed

- Dropping a Kanban card or a Gantt bar saves at once. The editor opens only when the server asks for more, such as a required field.
- PDF files are drawn as separate sheets on a darker desk with their real relative sizes, and render in the background. On Linux they need `poppler-utils`.

### Fixed

- The border between the Markdown source and its preview can be dragged.
- Icons missing from the packaged macOS app, such as the plus in New task, and the same icon for Run and Logcat.
- Text clipped at the edge of a lifted Kanban card, a card flying home over the rest of the window, and a huge arrow flashing over the Gantt chart.
- Selecting a task no longer scrolls the table back to the top.

## 0.8.0 — 2026-12-17

### Added

- **Linux (x64)**: ChillIt IDE runs on Linux with an SDL3 window and Vulkan rendering, and ships as an AppImage and a tar.gz with the same bundled language servers and debuggers as on macOS and Windows.
- On Linux the terminal runs your `$SHELL` in a POSIX pseudo-terminal, process monitoring reads `/proc`, keys and tokens go to the Secret Service through `secret-tool`, and deleted files go to the Trash through `gio`.
- Linux-style round window buttons in the title bar.

## 0.7.1 — 2026-12-17

### Fixed

- The code editor now clips rows at the left edge of the minimap so long lines never draw underneath it.
- Horizontal scrolling and the `End` key recalculate maximum line width when LSP inlay hints or trailing annotations arrive, keeping extra breathing room to the left of the minimap.

## 0.7.0 — 2026-12-17

### Added

- **Database** tool window on the right: open or create local SQLite files (bundled, no Java or network required) and connect to PostgreSQL, SQL Server, MySQL and MariaDB via a bundled JDBC bridge. Pinned JDBC drivers are downloaded on demand with a live progress bar, cancellation and SHA-256 verification, or installed from a local `.jar` file. Passwords are stored in the macOS Keychain or Windows Credential Manager.
- Schema browser tree (`connection → schema → tables / views → columns` with PK and NOT NULL markers), instant filter, and context actions (**View data**, **Generate SELECT**, **Show DDL**, **Copy qualified name**, **Ask AI about schema…**).
- **SQL Console** tabs alongside source code: dialect-aware syntax highlighting and statement splitting for SQLite, PostgreSQL (dollar quoting, nested comments), SQL Server (`GO` batches), MySQL and MariaDB (`DELIMITER`, `#` comments), `Ctrl+Enter` / `Cmd+Enter` to run the selection or statement at the cursor, `Ctrl+Shift+Enter` / `Cmd+Shift+Enter` to run the full script, `Ctrl+Space` metadata-backed completion, query history, destructive SQL warnings (`DROP`, `TRUNCATE`, `UPDATE`/`DELETE` without `WHERE`), `Auto` / `Manual` transaction modes with `Commit` and `Rollback`, and opening `.sql` files directly in a console.
- **Inline cell editing** in table results: double-click, press `Enter`/`F2` or start typing to edit directly inside the cell, with a floating action bar (`✓`, `NULL`, per-cell revert `↺`, `✕`), `Esc` to cancel, `Tab`/`Shift+Tab` to move across cells, row insert/delete, optimistic conflict detection with rollback, local filtering/sorting, pagination, and CSV / JSON / TSV export.
- **Database AI actions** (**Generate SQL**, **Explain SQL**, **Fix SQL error**, **Optimize query**, **Generate models**, **Draft migration**) in an isolated chat that never pulls in project files or agent tools and never executes SQL automatically.
- **Settings → Proxy**: global HTTP and SOCKS5 proxy configuration (**System**, **Manual**, **Direct**, optional credentials stored in the system keychain, bypass host list) applied across JDBC driver downloads, AI Assistant, OpenProject and child tools.
- Horizontal scrollbar in the code editor, horizontal scrolling with `Shift+Wheel` or trackpad, and code block folding with thin gutter chevrons.
- **Settings → Keymap**: choose the JetBrains or VS Code preset and rebind any shortcut; new shortcuts for Go to Implementation, Type Declaration, Next/Previous Method, structural editing, tabs, panels, tree, build and debugger.
- Multiple terminals in tabs, search in terminal output, keyboard and mouse selection, copying, and clickable links in both Terminal and Run consoles.

### Changed

- The editor minimap is narrower (`64 pt`) and the horizontal viewport now reserves space for the minimap, overview ruler and scrollbar so long lines are never covered when scrolled to the end.
- Dropdown chevrons rotate smoothly when open, and project tree disclosure icons match the editor's fold chevrons.

### Fixed

- Crisp rasterized UI glyphs replace blurry vector icons.
- The terminal starts its shell reliably when visible on launch, clears selection after copying, and shows a blinking bar caret.

## 0.6.0 — 2026-12-16

### Added

- The interface speaks Russian as well as English. By default it follows the language of the computer; **Settings → Appearance → Interface language** chooses one, and a button next to it restarts the IDE with the same project.
- Text in the AI chat can be selected with the mouse and copied, across messages too. Every message can be copied and deleted, an answer can be asked for again, and a question can be edited and sent again. The model no longer sees what was deleted. When the agent changed files, asking again offers to undo them first.
- Buttons explain themselves when the pointer rests on them, with their shortcut.
- Run configurations for Swift packages, Gradle builds and CMake projects below the opened folder, named with their path.
- Android apps run from the toolbar: the IDE finds the application modules of a Gradle project, builds the debug APK, starts the chosen emulator if it is off, installs and opens the app, and shows its log in the Run panel. The device is chosen next to the run configuration and remembered per project.
- The **Android** panel on the right shows the screen of the emulator or of a phone connected over USB. The mouse touches, the wheel scrolls, the right button is Back, and the keyboard types English text. Buttons below it are Back, Home, recent apps, volume, rotation, and power. Nothing is installed on the device. The emulator starts without its own window and turns off with the IDE; a switch in **Settings → Run and Debug** brings the separate window back.
- The device's screen opens in its own window with the button at the bottom right of the Android panel, and returns with the same button or when that window closes.
- The **Files** tab of the Android panel browses the device and copies files and folders both ways. Files dropped from Finder or Explorer go to the open folder, or to the folder under the pointer; on macOS files can also be dragged out. An APK dropped on the device's screen is installed, other files go to Download.
- The **Logcat** panel shows the device's log, by default only the lines of the project's app. Another app or all of Android can be chosen, lines are filtered by level and by text, `tag:Name` searches in tags, and `-word` hides lines.
- Android apps can be debugged, Java, Kotlin and Compose alike: breakpoints with conditions, hit counts and log messages, steps, the call stack, variables with their values changed in place, watches, and a stop where the app crashes. Nothing else has to be installed.
- **Settings → SDKs** has an Android SDK folder. An empty field uses `local.properties`, `ANDROID_HOME`, or the folder Android Studio installs to.
- **Start work** on an OpenProject task creates its branch (`feature/1842-…`, also from Russian titles), moves the task to "In progress", and attaches its text to the AI chat. The plan is shown first, and the branch name can be edited.
- Commits made on a task's branch get its number, and commits of the open repository that name the task appear in its **Activity**.
- The time you work on a task's branch is measured on your computer, without pauses over five minutes. **Log time** on the task offers it day by day; nothing is sent until you press the button.
- **Break down with AI** splits an OpenProject task into subtasks with estimates and an order of work, based on the project's code. The list is reviewed first: subject, type, story points, estimate and description can be edited, subtasks can be left out, and dates follow from the order. Confirming creates them together with their relations, shows the progress, and opens them on the Gantt chart.
- Dragging a task on the Gantt chart shows which other tasks move with it and by how many days, and which ones scheduled by hand would overlap. The same list stands above the task before it is saved.
- **Write with AI**, the bulb next to the commit buttons, writes the message from the selected changes, in the style of the recent commits. Contents of files that usually hold secrets (`.env`, keys, credentials) are not sent.
- **Today** in the OpenProject tab gathers what to say at the daily meeting: your tasks for today, late ones, ones waiting for unfinished tasks, your commits since the last working day, and measured time that is not logged yet. A text for the team chat stands next to it; it can be edited, rewritten by AI, and copied.
- The AI agent finds OpenProject tasks by parent or any ancestor, status, type, assignee and dates, lists a whole project without a search word, and reads up to 20 tasks at once. Results name the parent, progress, story points and the place where the words were found.
- A right click on a task in the Gantt chart or on the board opens a menu: start work, log time, break down with AI, open in the browser.
- OpenProject sign-in in the browser through OpenProject's own OAuth server, without Keycloak.
- `Scripts/run-macos.sh` builds the IDE, signs it with your Apple Development certificate and starts it, so the Keychain does not ask for the password after every build.
- The OpenProject sign-in survives a restart: the refresh token is kept in the macOS Keychain or Windows Credential Manager.

### Changed

- The Android panel and Logcat appear only in projects with an Android app. **Settings → View → Android & Logcat** shows them always or never.
- Saving an OpenProject task shows that it is in progress and asks the server once less.
- AI API keys entered in Settings are kept in the macOS Keychain or Windows Credential Manager. Keys saved by earlier versions move there at the first launch.
- The OpenProject board creates only the cards around the visible part, so long lanes stay fast.
- Building needs Swift 6.4 or later, releases are built with 6.4.3. Earlier versions could leave stale code after a change in AlloyUI, which crashed the app.
- The window no longer redraws while it waits to save the session, to dismiss a notification, or for the next words of an AI answer.

### Fixed

- The AI chat no longer pulls back to the end while you scroll up during an answer, nor when the answer is finished.
- Code in AI answers keeps its indentation when a long line wraps.
- The window buttons on macOS stand in the middle of the title bar.
- The **Relations** tab of an OpenProject task was always empty with OpenProject 16 and later.
- A remembered Xcode run configuration is selected again after a restart.

### Removed

- AI keys and addresses are no longer read from `.env` files. Enter them in Settings → AI.

## 0.5.1 — 2026-12-15

### Added

- Self-hosted AI server from `.env`: the Qwen and Gemma profiles read `LLM_URL` and `LLM_API`, add `/v1` when missing, and pick the server model whose context length matches (128K Qwen, 256K Gemma). The local Qwen profile is the default.
- AI chat shows how long the server has been reading the prompt, the latest thoughts while a reasoning model thinks, and renders headings, lists, bold and inline code.
- AI chat context setting: code around the cursor (24 or 64 KB) or the whole file; a "Thinking in chat" switch for reasoning models.
- Apply in AI chat shows the change as a diff before applying it (undoable, with a Local History snapshot).

### Fixed

- AI answers stream on Windows instead of appearing only when complete.
- Chat answers start several times sooner: the code around the cursor is sent instead of the start of the file (an 86 KB file took 12 s before the first token).
- Inline completion and Ctrl+K edits ask reasoning models to answer directly, so completions no longer come back empty after the token budget is spent on thinking.
- A busy AI server (HTTP 429/503) is retried before streaming starts; completions skip the request quietly.
- Inserted, applied and Ctrl+K code is re-indented to its target, and whole-line replacements keep their line break.
- Shortcut hints use the platform's keys (Ctrl+K, Ctrl+Enter, Alt+Right on Windows) and name Enter, Tab and Backspace in words outside macOS.

### Downloads

- Windows x64 installer and portable ZIP.
- macOS Apple Silicon DMG.

## 0.5.0 — 2026-12-14

### Added

- AI Assistant integration: right-panel AI chat (`Cmd+Shift+I`) with high-FPS batched SSE streaming (`tok/s` telemetry, `reasoning_content` preview, Copy / Insert / Apply code block actions), debounced inline ghost-text autocomplete (`Tab` accept, `Option+Right` accept word, `Esc` dismiss, `Option+\` manual trigger), `Cmd+K` inline edit-by-prompt overlay with undoable replacement, `.env` API key loading, and an **AI** Settings page with OpenAI-compatible profiles for DeepSeek V4.1 Flash, vLLM, and llama.cpp (including Qwen 4 35B A3B 128K and Gemma 4 27B A4B 256K presets).
- Inline variable values while debugging: live DAP local values shown at the end of visible source lines with changed-value highlights and truncation.
- Debugger value inspector: hover popups (with 350 ms delay) and clickable inline values showing lazy-expanded object trees, paged large collections, Text/JSON/Hex-Dec-Bin view modes, Copy Value/Expression, Set Value (DAP `setVariable`/`setExpression`), a Watches section in the Debug pane, and resizable/pinnable floating inspector windows.
- Breakpoint gutter hover feedback: position-aware `pointingHand` cursor, ghost breakpoint preview dot on empty lines, and subtle highlight over existing breakpoints.
- Project tree view dropdown with grouped sections (**Views** / **Projects**), per-ecosystem project icons, test-project flask badges, and middle-truncated labels without the `Project · ` prefix.
- Indent guides aligned strictly before line text (never touching glyphs), unbroken across blank lines inside blocks, with active-block highlighting.
- LSP inlay hints for inferred types and parameter names with full inline column mapping and separate type/parameter toggles.
- Sticky scroll header pinning up to 5 enclosing scopes (types, functions, blocks) at the top of the editor via LSP `documentSymbol` with a syntax-based fallback and click-to-jump navigation.
- Run and debug tests directly from gutter icons (`▶`, `✓`, `✗`) with inline failure summaries and assertion markers below failed test lines.
- Local History: content-addressed SHA-256 snapshot store outside the project with automatic snapshots on save, external edits, rename, delete, git rollback, Replace All, and refactorings, plus file/folder history browser, diff viewer, revert, and deleted-file restore.
- Git in editor: live gutter diff bars and overview ruler marks without saving, hunk popup with Rollback and Stage Hunk, delayed inline git blame on the active line, full-gutter Annotate mode, and Next/Previous change navigation.
- Structural selection (`Ctrl+W` / `Ctrl+Shift+W`, macOS `⌥↑` / `⌥↓`) using LSP `textDocument/selectionRange` with a syntax fallback across words, expressions, strings, arguments, brackets, lines, and blocks.
- Refactoring preview dialog for Rename and Code Actions with per-file checkboxes, side-by-side diffs, file create/rename/delete operations, pre-apply Local History snapshots, and inline rename popup.
- Paged large-file and log viewer mode above a configurable size threshold (default 20 MB) with background sparse line indexing, LRU page cache, Tail auto-follow, streaming substring/regex line filtering preserving original line numbers, log level highlighting (`ERROR`/`WARN`/`INFO`/`DEBUG`), and a 1 GB benchmark mode (`-bench.largeFile`).
- Semantic minimap showing cached syntax-colored code strips, LSP/syntax section headings (`MARK:`/`#region`, types, functions), Git diff ticks, diagnostic markers, and interactive click-and-drag viewport scrolling.
- Multi-cursor editing (`Alt+Click`, `Alt+J` add next occurrence, `Ctrl+Shift+L`/`⌘⇧L` select all occurrences, `Ctrl+Alt+Up/Down` column cursors, `Esc` collapse) with single-undo batch edits, overlap merging, macOS native text input support, and line-per-cursor paste.
- CodeLens usages open in a popup next to the link, with the author of the last change to the declaration ("You, uncommitted" for local edits); the lens sits on the bottom of its row.
- Breakpoint settings popup next to the gutter dot: enabled, condition, hit count, and log message (logpoints); disabled breakpoints are rings and conditional ones show a question mark.
- Ctrl+wheel (Cmd+wheel on macOS) over the editor changes the font size.
- Run turns into Rerun while a program runs, and Stop prints "Process stopped by user" in the console.
- Long dropdown menus (branches, run configurations) scroll.

### Performance

- Typing in a 5 MB file: about 18 ms per key instead of about 4 s; minimap sections, gutter test detection, and the git diff no longer scan the file on the main thread, and the editor no longer joins the document on every edit.
- Opening a 5 MB file: about 250 ms instead of 5-6 s (byte-level line scanning, language server messages sent off the main thread).
- Startup no longer waits up to 3 s for a console when one is already attached.

## 0.4.0 — 2026-12-14

### Added

- Project view switcher: workspace, All Files, Sources, Tests, and each detected project (Swift, .NET, Gradle, Maven, CMake, Python, Node, Xcode and more), remembered per project.
- Focus on Folder in the project tree's context menu scopes the tree to one directory.
- C# solutions are resolved for the language server, with LSP semantic highlighting.
- Clickable usage counts above declarations.
- Go to Definition on external C# symbols opens read-only metadata tabs.
- Shared and per-language syntax colors for the light and dark themes.
- Nested bracket colors, matching pair and word occurrence highlights, and TODO/FIXME task markers across languages.

### Fixed

- csharp-ls no longer crashes on loose C# files outside a project.

### Downloads

- Windows x64 installer and portable ZIP.
- macOS Apple Silicon DMG.

## 0.3.1 — 2026-12-11

### Fixed

- The macOS app downloaded from GitHub no longer crashes at launch: fonts and shaders are found in the app's Contents/Resources.

### Downloads

- Windows x64 installer and portable ZIP.
- macOS Apple Silicon DMG.

## 0.3.0 — 2026-12-11

### Added

- Native Markdown with Editor, Split, and Preview modes, live updates, and source-aware scrolling in both directions.
- Markdown headings, lists, emphasis, highlighted fenced code, inline code, links, quotes, tables, rules, and relative images.
- Native PDF tabs with page scrolling, zoom, and the current page number; unreadable PDFs show an error without opening as text.
- Pinned tabs, middle-click closing, tab context actions, and compact multiple-row overflow.
- Per-project open tabs, pins, run configurations, panel layout, and terminals.
- Startup splash screen and Windows installer warm-up.

### Fixed

- Closing an unselected tab preserves the tab strip's scroll position.
- Long tab names are shortened in the middle, and compact tabs retain the soft theme colors.
- Markdown scrolling reuses measured block geometry and only renders visible blocks, avoiding repeated document layout on wheel input.
- Markdown scroll anchors survive window resizing, soft wrapping, mode changes, and edits.

### Downloads

- Windows x64 installer and portable ZIP.
- macOS Apple Silicon DMG.
