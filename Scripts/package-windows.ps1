<#
.SYNOPSIS
    Builds ChillIt IDE (Windows x64, release), embeds the Windows .ico and version info,
    bundles language servers/debuggers, and produces a portable .zip and Inno Setup installer.

.EXAMPLE
    .\Scripts\package-windows.ps1
    .\Scripts\package-windows.ps1 -Version 0.1.0 -SkipTools
#>
[CmdletBinding()]
param(
    [string]$Version = $(if ($env:VERSION) { $env:VERSION } else { "0.1.0" }),
    [switch]$SkipTools,
    [switch]$SkipInstaller
)

$ErrorActionPreference = "Stop"

if ($Version -notmatch '^\d+(\.\d+)*') { throw "Invalid -Version '$Version' (expected e.g. 0.1.1)" }

function Step($Message) {
    Write-Host ""
    Write-Host "==> $Message" -ForegroundColor Cyan
}

$Root = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Dist = Join-Path $Root "dist"
$Stage = Join-Path $Dist "ChillIt-windows-x64"
$RcFile = Join-Path $Root "Scripts\windows\ChillIt.rc"
$ResFile = Join-Path $Dist "ChillIt.res"
$IssFile = Join-Path $Root "Scripts\windows\ChillIt.iss"

New-Item -ItemType Directory -Force -Path $Dist | Out-Null

# Compile .rc -> .res to embed ChillIt.ico and VERSIONINFO into ChillItIDE.exe.
$LinkerFlags = @()
# Always a path string: Get-Command gives a CommandInfo (.Source), Get-ChildItem a FileInfo (.FullName).
$RcExe = (Get-Command rc.exe -ErrorAction SilentlyContinue).Source
if (-not $RcExe) {
    $KitsBin = "C:\Program Files (x86)\Windows Kits\10\bin"
    if (Test-Path $KitsBin) {
        $Found = Get-ChildItem -Path $KitsBin -Filter rc.exe -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -like "*\x64\rc.exe" } |
            Sort-Object FullName -Descending |
            Select-Object -First 1
        if ($Found) { $RcExe = $Found.FullName }
    }
}

if ($RcExe -and (Test-Path $RcFile)) {
    Step "Compiling Windows icon & version resource ($Version)"
    # @() keeps this an array: a lone/empty result would make += concatenate strings forever.
    $Parts = @($Version -split '[^0-9]+' | Where-Object { $_ -ne "" })
    while ($Parts.Count -lt 4) { $Parts += "0" }
    $VersionCsv = ($Parts[0..3] -join ",")
    Write-Host "    rc.exe: $RcExe"
    # The version goes into a wrapper .rc (quoting /d values through PowerShell is fragile).
    $VersionRc = Join-Path (Split-Path $RcFile) "ChillIt.version.rc"
    @(
        "#define CHILLIT_VERSION_CSV $VersionCsv",
        "#define CHILLIT_VERSION_STR `"$Version`"",
        "#include `"ChillIt.rc`""
    ) | Set-Content -Path $VersionRc -Encoding ascii
    Push-Location (Split-Path $RcFile)
    try {
        & $RcExe /nologo /fo $ResFile $VersionRc
        if ($LASTEXITCODE -ne 0) { throw "rc.exe failed with exit code $LASTEXITCODE" }
    } finally {
        Pop-Location
        Remove-Item -Force $VersionRc -ErrorAction SilentlyContinue
    }
    $LinkerFlags = @("-Xlinker", $ResFile)
} else {
    Write-Warning "rc.exe not found; ChillItIDE.exe will be built without embedded .rc icon resource."
}

# GUI app: no console window on launch. Child processes get a hidden console from
# WindowsConsole.attachHiddenIfNeeded() at startup.
$LinkerFlags += @("-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup")

Step "Building ChillItIDE (release, windows-x64)"
Push-Location $Root
try {
    & swift build -c release --product ChillItIDE @LinkerFlags
    if ($LASTEXITCODE -ne 0) { throw "swift build failed with exit code $LASTEXITCODE" }
    $BinPath = (& swift build -c release --show-bin-path).Trim()
} finally {
    Pop-Location
}

Step "Assembling $Stage"
if (Test-Path $Stage) { Remove-Item -Recurse -Force $Stage }
New-Item -ItemType Directory -Force -Path $Stage | Out-Null

Copy-Item (Join-Path $BinPath "ChillItIDE.exe") -Destination $Stage
# The IDE compares it with the latest release (AppUpdate.swift).
Set-Content -Path (Join-Path $Stage "VERSION") -Value $Version -Encoding ascii
Get-ChildItem -Path $BinPath -Filter "*.dll" -ErrorAction SilentlyContinue | ForEach-Object {
    Copy-Item $_.FullName -Destination $Stage
}
# SwiftPM resource bundles: the native build system emits Module_Target.resources, Swift Build
# (default since Swift 6.4) emits Module_Target.bundle. Bundle.module looks for them next to the exe.
Get-ChildItem -Path $BinPath -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like "*.resources" -or $_.Name -like "*.bundle" } |
    ForEach-Object {
        Copy-Item $_.FullName -Destination (Join-Path $Stage $_.Name) -Recurse
    }
foreach ($Module in @("ChillItIDE_ChillItIDE", "AlloyUI_AlloyUI")) {
    if (-not (Get-ChildItem -Path $Stage -Directory -Filter "$Module.*")) {
        throw "Resource bundle $Module (.resources or .bundle) not found in $BinPath"
    }
}

# Bundle the Swift runtime (swiftCore, swift_Concurrency, Foundation, ICU, MSVC CRT) next to the exe.
# Without it ChillItIDE.exe binds to whatever Swift runtime is on the user's PATH; a different
# Swift version there fails at startup with "entry point $sScM6sharedScMvau not found".
Step "Bundling Swift runtime"
$RuntimeBin = $null
foreach ($Dir in ($env:PATH -split ';' | Where-Object { $_ })) {
    if (Test-Path (Join-Path $Dir "swiftCore.dll")) { $RuntimeBin = $Dir; break }
}
if (-not $RuntimeBin) {
    $RuntimeRoots = @(
        (Join-Path $env:LOCALAPPDATA "Programs\Swift\Runtimes"),
        (Join-Path $env:ProgramFiles "Swift\Runtimes")
    )
    $RuntimeBin = $RuntimeRoots |
        Where-Object { Test-Path $_ } |
        ForEach-Object { Get-ChildItem -Path $_ -Directory } |
        Sort-Object Name -Descending |
        ForEach-Object { Join-Path $_.FullName "usr\bin" } |
        Where-Object { Test-Path (Join-Path $_ "swiftCore.dll") } |
        Select-Object -First 1
}
if (-not $RuntimeBin) { throw "Swift runtime (swiftCore.dll) not found on PATH or in Swift\Runtimes" }
Write-Host "    $RuntimeBin"
Get-ChildItem -Path $RuntimeBin -Filter "*.dll" | ForEach-Object {
    Copy-Item $_.FullName -Destination $Stage -Force
}
foreach ($Required in @("swiftCore.dll", "swift_Concurrency.dll", "Foundation.dll")) {
    if (-not (Test-Path (Join-Path $Stage $Required))) { throw "Swift runtime bundle is missing $Required" }
}

Copy-Item (Join-Path $Root "Assets") -Destination (Join-Path $Stage "Assets") -Recurse
Copy-Item (Join-Path $Root "LICENSE"), (Join-Path $Root "THIRD_PARTY_NOTICES.md") -Destination $Stage

if (-not $SkipTools) {
    Step "Adding bundled tools (windows-x64)"
    $ToolsTarget = Join-Path $Stage "ChillItTools"
    $CachedTools = Join-Path $Root "Tools\windows-x64"
    if (Test-Path (Join-Path $CachedTools "tools.json")) {
        Copy-Item $CachedTools -Destination $ToolsTarget -Recurse
    } else {
        # Compile instead of `swift script.swift`: the interpreter's JIT on Windows
        # cannot resolve Foundation symbols.
        $FetchExe = Join-Path $Dist "fetch-tools.exe"
        & swiftc -O (Join-Path $Root "Scripts\fetch-tools.swift") -o $FetchExe
        if ($LASTEXITCODE -ne 0) { throw "compiling fetch-tools.swift failed with exit code $LASTEXITCODE" }
        & $FetchExe --output $ToolsTarget
        if ($LASTEXITCODE -ne 0) { throw "fetch-tools failed with exit code $LASTEXITCODE" }
    }
    Get-ChildItem -Path $ToolsTarget -Directory -Filter ".extract-*" -ErrorAction SilentlyContinue |
        Remove-Item -Recurse -Force
    # fetch-tools keeps its download cache next to the output folder, inside the stage.
    Remove-Item -Recurse -Force (Join-Path $Stage ".downloads") -ErrorAction SilentlyContinue
    & javac --release 17 -encoding UTF-8 -d (Join-Path $ToolsTarget "jdbc") (Join-Path $Root "Scripts/DatabaseBridge.java")
    if ($LASTEXITCODE -ne 0) { throw "compiling DatabaseBridge.java failed with exit code $LASTEXITCODE" }
}

Step "Creating portable ZIP"
$ZipPath = Join-Path $Dist "ChillIt-$Version-windows-x64.zip"
if (Test-Path $ZipPath) { Remove-Item -Force $ZipPath }
Compress-Archive -Path (Join-Path $Stage "*") -DestinationPath $ZipPath -CompressionLevel Optimal
Write-Host "    $ZipPath"

if (-not $SkipInstaller) {
    $Iscc = (Get-Command ISCC.exe -ErrorAction SilentlyContinue).Source
    if (-not $Iscc) {
        $Candidates = @(
            "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
            "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
        )
        foreach ($c in $Candidates) {
            if (Test-Path $c) { $Iscc = $c; break }
        }
    }
    if ($Iscc) {
        Step "Building Inno Setup installer"
        & $Iscc `
            "/DMyAppVersion=$Version" `
            "/DMySourceDir=$Stage" `
            "/DMyOutputDir=$Dist" `
            "/DMyIconFile=$(Join-Path $Root 'Assets\AppIcon\windows\ChillIt.ico')" `
            $IssFile
        if ($LASTEXITCODE -ne 0) { throw "ISCC.exe failed with exit code $LASTEXITCODE" }
        Write-Host "    $(Join-Path $Dist "ChillIt-$Version-windows-x64-setup.exe")"
    } else {
        Write-Warning "Inno Setup (ISCC.exe) not found; skipped installer build. Portable ZIP is ready."
    }
}
