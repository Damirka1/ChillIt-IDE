# Changelog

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
