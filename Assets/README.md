# Иконки ChillIt IDE

Набор включает системную иконку приложения, глифы интерфейса и цветные иконки файлов и папок. [Контактный лист](preview.png) показывает каждую иконку в её базовом размере и с увеличением 4× на фонах `#FFFFFF`, `#EBECF0`, `#1E1F22` и `#2B2D30`.

## Иконка приложения

Выбран [Orbit](AppIcon/concepts/01-orbit.svg). Открытая дуга образует C, короткая черта внутри напоминает курсор терминала, а акцентная точка добавляет движение. Дуга и черта остаются различимыми при 16 px. В [малой версии](AppIcon/AppIcon-small.svg) штрихи толще, а акцентная точка убрана. Подложка использует холодный градиент от `#2458E5` через `#3574F0` к `#36C5F0`.

Другие эскизы — [скобки с волной](AppIcon/concepts/02-braces-and-wave.svg) и [ледяной кристалл с приглашением терминала](AppIcon/concepts/03-ice-terminal.svg). У Orbit меньше деталей внутри знака, поэтому его проще различить на панели задач.

- [Windows ICO](AppIcon/windows/ChillIt.ico) содержит отдельные 32-битные PNG для размеров 16, 20, 24, 32, 40, 48, 64 и 256 px. Подложка почти заполняет холст.
- [PNG](AppIcon/png) включает размеры от 16 до 1024 px, перечисленные в манифесте.
- [macOS iconset](AppIcon/macos/AppIcon.iconset) содержит десять стандартных слотов. Подложка 824 × 824 на холсте 1024 × 1024 дополнена мягкой тенью. На macOS скрипт собирает `AppIcon.icns`, если доступна утилита `iconutil`.

## Интерфейсные глифы

Для режима `template` используйте чёрные PNG из `Icons/png/` и задавайте цвет через тему. Основная сетка 16 × 16 использует контур 1 px. Иконки боковой полосы `tool-*` имеют сетку 20 × 20 и контур 1.25 px. Системные кнопки `window-*` имеют размер 10 × 10, крестик вкладки `close` — 12 × 12. Окончания и стыки скруглены. Рекомендуемый нейтральный цвет `#6C707E` для светлой темы и `#868A91` для тёмной.

Цветные статусы находятся в `Icons/status/light/` и `Icons/status/dark/`. Для них используйте режим `original`. Индикатор загрузки содержит восемь отдельных кадров в порядке от `spinner-1` до `spinner-8`.

| Роль | Светлая | Тёмная |
| --- | --- | --- |
| Ошибка и точки останова | `#DB3B4B` | `#DB5C5C` |
| Предупреждение и подсказка | `#FFAF0F` | `#F2C55C` |
| Успех и проверка | `#208A3C` | `#5FB865` |
| Информация и загрузка | `#3574F0` | `#548AF7` |

## Цветные иконки файлов и папок

Используйте режим `original` и выбирайте PNG из `FileIcons/png/light/` или `FileIcons/png/dark/`. Сетка 16 × 16. Символы языков нарисованы контурами. Для файлов сначала проверяйте полное имя, затем наиболее длинное подходящее расширение. Для неизвестного файла используйте `text`.

| Иконка | Расширения и имена файлов | Опорный цвет |
| --- | --- | --- |
| `swift` | `.swift` | `#E85D2F` |
| `kotlin` | `.kt`, `.kts` | `#7F52FF` |
| `java` | `.java` | `#D65A5A` |
| `csharp` | `.cs`, `.csx` | `#2E9E5B` |
| `cpp` | `.cpp`, `.cc`, `.cxx`, `.hpp` | `#3574F0` |
| `c` | `.c` | `#5B6BC0` |
| `header` | `.h`, `.hh` | `#8A93A6` |
| `python` | `.py`, `.pyi` | `#2E7EB8` |
| `json` | `.json` | `#8E54E9` |
| `markdown` | `.md` | `#4E7EC7` |
| `yaml` | `.yml`, `.yaml` | `#C0504D` |
| `xml` | `.xml`, `.plist` | `#E8912D` |
| `html` | `.html`, `.htm` | `#E34C26` |
| `css` | `.css` | `#2965F1` |
| `javascript` | `.js`, `.mjs` | `#D4B106` |
| `typescript` | `.ts` | `#3178C6` |
| `shell` | `.sh`, `.bash`, `.zsh` | `#4E5157` |
| `powershell` | `.ps1`, `.psm1` | `#2671BE` |
| `gradle` | `.gradle`, `.gradle.kts` | `#02303A` |
| `cmake` | `CMakeLists.txt`, `.cmake` | `#064F8C` |
| `sln` | `.sln`, `.slnx`, `.csproj` | `#68217A` |
| `package-swift` | `Package.swift` | `#E85D2F` |
| `config` | `.toml`, `.ini`, `.editorconfig`, `.env` | `#6C707E` |
| `git` | `.gitignore`, `.gitattributes` | `#F05033` |
| `image` | `.png`, `.jpg`, `.gif`, `.svg`, `.ico` | `#2E9E5B` |
| `text` | `.txt`, `.log`, прочие файлы | `#6C707E` |
| `binary` | `.exe`, `.dll`, `.bin` | `#6C707E` |

| Иконка папки | Применение |
| --- | --- |
| `folder`, `folder-open` | Обычная папка в закрытом или открытом состоянии |
| `folder-source` | `Sources`, `src`, `source` |
| `folder-test` | `Tests`, `test`, `spec`, `specs` |
| `folder-resources` | `Resources`, `assets`, `res` |
| `folder-build` | `.build`, `build`, `out`, `DerivedData` |
| `folder-git` | `.git` |
| `folder-module` | Папка, которую модель проекта определила как модуль |

## Подключение и пересборка

[manifest.json](manifest.json) указывает имена, базовые размеры, режимы отображения и относительные пути от папки `Assets/`. В `png` ключи `1x`, `1.5x` и `2x` соответствуют отсутствию суффикса, `@1.5x` и `@2x`. Исходные SVG находятся в `Icons/svg/`, `Icons/status-svg/` и `FileIcons/svg/`. Правила сопоставления файлов и папок хранятся в [mapping.json](FileIcons/mapping.json).

Требуется Python 3.10+ и локальное окружение с `resvg-py` и Pillow. Настройка на Windows из корня репозитория:

```powershell
$iconVenv = Join-Path $env:TEMP 'chillit-icon-venv'
python -m venv $iconVenv
& "$iconVenv\Scripts\python.exe" -m pip install resvg-py==0.5.0 Pillow==12.3.0
& "$iconVenv\Scripts\python.exe" Assets/scripts/build-assets.py
```

После настройки последняя команда пересобирает PNG, ICO, iconset, манифест и контактный лист. На macOS вызовите `Assets/scripts/build-assets.py` интерпретатором из локального venv по тому же принципу. Скрипт проверяет размеры и прозрачность PNG, цвет template-глифов, соответствие всех кадров ICO PNG-исходникам и полноту манифеста.
