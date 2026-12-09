# ChillIt IDE

[English version](README.md)

ChillIt IDE — нативная многоязычная IDE для macOS и Windows. Приложение написано на Swift. Окно, элементы управления и редактор построены на [AlloyUI](https://github.com/Damirka1/AlloyUI) (Metal на macOS, Vulkan на Windows). Цель — быстро открывать локальные проекты и сохранять отзывчивость ввода при загрузке, индексации и сборке.

## Возможности

**Редактор и рабочее пространство**
- Дерево проекта с контекстным меню, переименованием на месте и удалением в Корзину.
- Вкладки, поиск и замена (`Ctrl+F` / `Ctrl+H`), переход к файлу (`Ctrl+O`) и поиск по проекту (`Ctrl+Shift+F`).
- UTF-8 с BOM и без, сохранение переводов строк LF/CRLF, фоновое чтение и запись, обнаружение конфликтов с внешними изменениями.
- Настройки: темы, перенос строк, автосохранение. Открытая сессия восстанавливается при следующем запуске.
- Мастер нового проекта с семью шаблонами: Swift Package, Python, C# Console (.NET), C++ (CMake), Kotlin (Gradle), Java (Gradle) и пустой проект.

**Языковые возможности (LSP)**: диагностика, автодополнение и переход к определению через языковой сервер, установленный для каждого языка.

**Запуск и отладка**
- Конфигурации запуска определяются автоматически для Swift-пакетов, Python-скриптов, .NET, CMake, Gradle и Xcode-проектов.
- Отладка работает через DAP с обычными и условными точками останова, стеком вызовов, переменными и консолью отладки.

**Панели инструментов**
- Встроенный терминал (POSIX PTY на macOS, ConPTY на Windows).
- Git: панель коммита, Git Log с графом веток, фильтры по ветке и тексту, детали коммита и визуальный просмотр diff.
- Test Runner для `swift test`, `pytest`, `dotnet test`, Gradle `test` и `ctest`: дерево сьютов и тестов, длительность, вывод ошибки, переход к строке с ошибкой, перезапуск всех или упавших тестов.
- NuGet: поиск, установка, обновление, удаление и восстановление пакетов, включая централизованное управление версиями через `Directory.Packages.props`.
- Monitoring: живые метрики CPU, памяти и потоков запущенного или отлаживаемого процесса.

## Поддержка языков

| Язык | Проекты | Языковой сервер | Отладчик |
| --- | --- | --- | --- |
| Swift | Swift Package Manager; Xcode `.xcodeproj` на macOS | SourceKit-LSP | `lldb-dap` |
| C++ / C | CMake (сборка в `build/`) | clangd | `lldb-dap` |
| C# | SDK-style `.csproj` в `.sln` / `.slnx` | csharp-ls | `netcoredbg` |
| Java | Gradle (JVM) | Eclipse JDT LS | Java Debug Server через JDT LS |
| Kotlin | Gradle (JVM) | Kotlin Language Server | `kotlin-debug-adapter` |
| Python | Скрипты, проекты с `pyproject.toml`, `.venv` | Pyright | `debugpy` |

Для Xcode-проектов (только macOS) IDE показывает схемы и таргеты, собирает их через `xcodebuild`, а затем запускает или отлаживает исполняемый файл или приложение macOS, которое собирает схема.

### SDK и встроенные инструменты

SDK в поставку не входят. Их выбирают в **Настройки → SDKs**: интерпретатор Python, .NET SDK, JDK, CMake и инструментарий Swift или LLVM. Каждый процесс, который запускает IDE (терминал, сборка, тесты, отладка, NuGet, языковые серверы), получает выбранные SDK первыми в `PATH`, а также `JAVA_HOME` и `DOTNET_ROOT`. Если поле пустое, SDK ищется в `PATH`.

Языковые серверы и отладчики встроены, отдельно ставить ничего не нужно: Pyright (вместе с Node.js), clangd, csharp-ls, Eclipse JDT LS с Java Debug Server, Kotlin Language Server и Kotlin Debug Adapter, debugpy и netcoredbg. JDT LS и инструменты Kotlin работают на встроенных Temurin JRE (25 для JDT LS, 21 для Kotlin), поэтому проект может использовать JDK любой версии. SourceKit-LSP и `lldb-dap` входят в инструментарий Swift или Xcode.

Чтобы собрать набор инструментов, запустите скрипт ниже. Он скачивает закреплённые версии, сверяет контрольные суммы и распаковывает всё в `Tools/<платформа>` (`macos-arm64` или `windows-x64`). ChillIt находит эту папку при запуске из исходников, в `ChillItTools` рядом с исполняемым файлом или в `Contents/Resources/ChillItTools` пакета приложения.

```bash
swift Scripts/fetch-tools.swift
```

Если инструмента нет во встроенном наборе, ChillIt ищет его в `PATH`. Эти переменные окружения переопределяют поиск:

| Переменная | Назначение |
| --- | --- |
| `CHILLIT_JDTLS` | Путь к запускающему скрипту `jdtls` |
| `CHILLIT_JAVA_DEBUG_JAR` | JAR плагина Java Debug Server (`com.microsoft.java.debug.plugin-*.jar`) |
| `CHILLIT_KOTLIN_DAP` | Путь к `kotlin-debug-adapter` |
| `CHILLIT_TOOLS` | Папка со встроенными инструментами |

## Сборка и запуск

Нужен Swift 6.3 или новее.

- **macOS**: macOS 26 или новее на Apple Silicon и Xcode с инструментарием Swift 6.3+.
- **Windows**: Visual Studio 2022 Build Tools с компонентами C++ и Windows SDK, а также LunarG Vulkan SDK. Укажите путь к нему в `VULKAN_SDK` и используйте графический драйвер с поддержкой Vulkan.

ChillIt использует локальную копию AlloyUI из ветки `dev`. `Package.swift` ищет её в `ALLOYUI_PATH`, затем в `../AlloyUI`, затем в `../Mobile/IOS/AlloyUI`.

```bash
git clone --branch dev https://github.com/Damirka1/AlloyUI.git ../AlloyUI
swift run -c release ChillItIDE
```

Чтобы открыть папку или файл при запуске, передайте путь аргументом. Тесты запускаются командой `swift test`.

```bash
swift run -c release ChillItIDE ./Sources
swift test
```

На macOS вместо `Ctrl` в сочетаниях клавиш используется `Cmd`.

### Приложение для macOS

Скрипт ниже собирает `dist/ChillIt.app` для Apple Silicon со встроенными инструментами и иконкой и подписывает его ad hoc. С флагом `--dmg` он также создаёт образ диска. Чтобы подписать приложение для распространения, укажите в `CODESIGN_IDENTITY` сертификат Developer ID. Для нотаризации образа дополнительно задайте в `NOTARY_PROFILE` профиль `notarytool` из связки ключей.

```bash
Scripts/package-macos.sh --dmg
```

Скрипт собирает приложение с `--build-system native`. Сборщик по умолчанию `swiftbuild` игнорирует условия платформ у Vulkan-зависимостей AlloyUI и линкует MoltenVK в бинарник для macOS, хотя ChillIt рисует через Metal.

## Дальнейшие планы

- Android-проекты (Gradle с Android Gradle Plugin) с запуском и отладкой на эмуляторе или устройстве — после версии 1.0.
- Создание новых Xcode-проектов из мастера.
- Замеры производительности относительно целей ниже.

## Цели по скорости

Предварительные цели по p95 для релизной сборки на эталонных машинах с SSD. Результаты измерений ещё предстоит получить.

| Сценарий | Цель |
| --- | ---: |
| Холодный старт до окна, готового к вводу | ≤ 1 с |
| Открытие локального UTF-8 файла на 100 КиБ | ≤ 100 мс |
| Открытие локального UTF-8 файла на 5 МиБ | ≤ 300 мс |
| От события ввода до видимого изменения текста во время индексации | ≤ 32 мс |

## Структура исходников

| Путь | Назначение |
| --- | --- |
| `Sources/ChillItCore/` | Логика без UI: файлы и кодировки, индекс и поиск по проекту, Git, клиенты LSP и DAP, конфигурации запуска, запуск тестов, NuGet, Xcode-проекты, метрики процессов и PTY |
| `Sources/ChillItIDE/` | Точка входа AlloyApp, окно рабочего пространства, оформление редактора и панели инструментов |
| `Tests/ChillItCoreTests/` | Юнит-тесты для `ChillItCore` |
