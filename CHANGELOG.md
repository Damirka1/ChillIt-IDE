# Changelog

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
