# ChillIt IDE

[Русская версия](README.ru.md)

ChillIt IDE is a native desktop editor becoming a multi-language IDE for Windows and macOS. It is written in Swift and uses [AlloyUI](https://github.com/Damirka1/AlloyUI) for its window, controls, and editor. The goal is to make local files usable quickly and keep typing responsive during project loading, indexing, and builds.

## Current status

The Windows prototype builds and runs. It opens local files and folders from a path field or a launch argument, browses one folder at a time, and keeps multiple files open in tabs. It supports editing, undo, Swift syntax highlighting from AlloyUI, and two built-in themes. The selected theme persists across launches.

The editor supports UTF-8 with or without a byte-order mark and preserves the file's original LF or CRLF line endings. File reads and saves run in the background. Before saving, ChillIt compares the disk contents with the version it opened and reports a conflict if it detects an external change. Save your work before quitting. Session recovery, project import, language servers, and debugging are planned work. The prototype has been verified on Windows. macOS verification is pending.

## Build and run

Use Swift 6.3 or later. On Windows, install Visual Studio 2022 Build Tools with the C++ workload and Windows SDK, and install the LunarG Vulkan SDK. Set `VULKAN_SDK` to the SDK location and use a graphics driver with Vulkan support. The planned macOS baseline is macOS 26 or later on Apple Silicon with Metal 4 support and Xcode with a Swift 6.3+ toolchain.

ChillIt uses a local Swift Package dependency named `../AlloyUI`. From the ChillIt IDE directory, clone it if that sibling directory is missing. The `dev` branch contains the Windows build fix and UI extensions required by the prototype. If the directory already exists, use a checkout that includes [AlloyUI commit c93d5a5](https://github.com/Damirka1/AlloyUI/commit/c93d5a5).

```powershell
git clone --branch dev https://github.com/Damirka1/AlloyUI.git ../AlloyUI
swift run -c release ChillItIDE
```

Pass a folder or file to open at launch. In the window use `Ctrl+O` to focus the path field, Enter to open the path, and `Ctrl+S` to save the active file.

```powershell
swift run -c release ChillItIDE ./Sources
swift run -c release ChillItIDE ./Package.swift
swift test -c release
```

## Planned project support

| Language | Project or workspace | Planned tooling |
| --- | --- | --- |
| Swift | Swift Package Manager and Xcode `.xcodeproj` | SourceKit-LSP and Swift-compatible LLDB |
| Kotlin | Gradle projects targeting the JVM | Kotlin Language Server and a JVM debug adapter |
| Java | Gradle projects targeting the JVM | Eclipse JDT LS and Java Debug Server |
| C# | SDK-style .NET projects in `.sln` or `.slnx` | Roslyn, NetCoreDbg, and NuGet |
| C++ | CMake projects | clangd and LLDB |
| Python | Scripts and projects using `pyproject.toml` | Pyright and debugpy |

The 1.0 goal is to open and create the listed projects and provide contextual completion, build or run actions, and debugging with ordinary and conditional breakpoints for all six languages. Full Xcode project creation, builds, and debugging are planned for macOS with Xcode. NuGet ships with the first C# integration and covers package search, installation, updates, removal, restoration, and both project-level and centrally managed dependencies.

The editor roadmap also covers workspace search, session recovery, a terminal, Git, and a test panel. Android projects using Gradle and the Android Gradle Plugin are planned after 1.0. That stage includes builds, launch, and debugging on an emulator or device.

## Performance targets

These are proposed p95 targets for release builds on reference machines with SSDs. Benchmark results are pending.

| Scenario | Target |
| --- | ---: |
| Cold launch to a window ready for input | ≤ 1 s |
| Open a local 100 KiB UTF-8 file | ≤ 100 ms |
| Open a local 5 MiB UTF-8 file | ≤ 300 ms |
| Input event to visible text change during indexing | ≤ 32 ms |

## Source layout

| Path | Responsibility |
| --- | --- |
| `Sources/ChillItCore/` | Document encoding, directory listing, file loading, and saving |
| `Sources/ChillItIDE/` | AlloyApp entry point, workspace UI, and background file operations |
| `Tests/ChillItCoreTests/` | File-format, directory-listing, and external-change tests |
