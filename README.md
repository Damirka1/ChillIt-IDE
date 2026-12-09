# ChillIt IDE

[Русская версия](README.ru.md)

ChillIt IDE is a native multi-language IDE for macOS and Windows. It is written in Swift and uses [AlloyUI](https://github.com/Damirka1/AlloyUI) for its window, controls, and editor (Metal on macOS, Vulkan on Windows). The goal is to open local projects quickly and keep typing responsive during loading, indexing, and builds.

## Features

**Editor and workspace**
- Project tree with context menu, inline rename, and deletion to the Trash / Recycle Bin.
- Tabs, Find/Replace (`Ctrl+F` / `Ctrl+H`), Go to File (`Ctrl+O`), and Find in Files (`Ctrl+Shift+F`).
- UTF-8 with or without BOM, LF/CRLF preservation, background reads and saves, and external-change conflict detection.
- Settings: themes, soft wrap, autosave. The open session is restored on the next launch.
- New Project wizard with seven templates: Swift Package, Python, C# Console (.NET), C++ (CMake), Kotlin (Gradle), Java (Gradle), and an empty project.

**Language intelligence (LSP)**: diagnostics, completion, and go-to-definition through the language server installed for each language.

**Run and debug**
- Run configurations are detected automatically for Swift packages, Python scripts, .NET, CMake, Gradle, and Xcode projects.
- Debugging uses DAP with ordinary and conditional breakpoints, a call stack, variables, and a debug console.

**Tool windows**
- Integrated terminal (POSIX PTY on macOS, ConPTY on Windows).
- Git: commit panel, Git Log with a branch graph, branch and text filters, commit details, and a visual diff viewer.
- Test Runner for `swift test`, `pytest`, `dotnet test`, Gradle `test`, and `ctest`, with a tree of suites and tests, durations, failure output, jump to the failing line, and rerun of all or failed tests.
- NuGet: search, install, update, remove, and restore packages, including central package management through `Directory.Packages.props`.
- Monitoring: live CPU, memory, and thread metrics of the running or debugged process.

## Language support

| Language | Projects | Language server | Debugger |
| --- | --- | --- | --- |
| Swift | Swift Package Manager; Xcode `.xcodeproj` on macOS | SourceKit-LSP | `lldb-dap` |
| C++ / C | CMake (built into `build/`) | clangd | `lldb-dap` |
| C# | SDK-style `.csproj` in `.sln` / `.slnx` | csharp-ls | `netcoredbg` |
| Java | Gradle (JVM) | Eclipse JDT LS | Java Debug Server through JDT LS |
| Kotlin | Gradle (JVM) | Kotlin Language Server | `kotlin-debug-adapter` |
| Python | Scripts, `pyproject.toml` projects, `.venv` | Pyright | `debugpy` |

Xcode projects (macOS only) list their schemes and targets, build through `xcodebuild`, and run or debug the macOS executable or app the scheme produces.

The language servers, debug adapters, and SDKs above are external tools. ChillIt looks them up on `PATH`. If a tool is missing, ChillIt shows how to install it. You can point to custom locations with these variables:

| Variable | Purpose |
| --- | --- |
| `CHILLIT_JDTLS` | Path to the `jdtls` launcher |
| `CHILLIT_JAVA_DEBUG_JAR` | Java Debug Server plugin JAR (`com.microsoft.java.debug.plugin-*.jar`) |
| `CHILLIT_KOTLIN_DAP` | Path to `kotlin-debug-adapter` |
| `JAVA_HOME` | JDK used for Gradle and the JVM debuggers |

## Build and run

Use Swift 6.3 or later.

- **macOS**: macOS 26 or later on Apple Silicon and Xcode with a Swift 6.3+ toolchain.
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

On macOS the shortcuts use `Cmd` instead of `Ctrl`.

## Roadmap

- Android projects (Gradle with the Android Gradle Plugin) with launch and debugging on an emulator or a device, after 1.0.
- Creating new Xcode projects from the wizard.
- Performance benchmarks against the targets below.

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
| `Sources/ChillItCore/` | UI-independent logic: files and encodings, workspace index and search, Git, LSP and DAP clients, run configurations, test runners, NuGet, Xcode projects, process metrics, and the PTY |
| `Sources/ChillItIDE/` | AlloyApp entry point, workspace window, editor chrome, and tool panels |
| `Tests/ChillItCoreTests/` | Unit tests for `ChillItCore` |
