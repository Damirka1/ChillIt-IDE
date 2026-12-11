#ifndef MyAppVersion
  #define MyAppVersion "0.1.0"
#endif
#ifndef MySourceDir
  #define MySourceDir "..\..\dist\ChillIt-windows-x64"
#endif
#ifndef MyOutputDir
  #define MyOutputDir "..\..\dist"
#endif
#ifndef MyIconFile
  #define MyIconFile "..\..\Assets\AppIcon\windows\ChillIt.ico"
#endif

[Setup]
AppId={{8F6A1D3E-7A42-4B8F-9C2E-6E4A7B1C9D01}
AppName=ChillIt IDE
AppVersion={#MyAppVersion}
AppVerName=ChillIt IDE {#MyAppVersion}
AppPublisher=ChillIt
DefaultDirName={autopf}\ChillIt IDE
DefaultGroupName=ChillIt IDE
UninstallDisplayIcon={app}\ChillItIDE.exe
SetupIconFile={#MyIconFile}
OutputDir={#MyOutputDir}
OutputBaseFilename=ChillIt-{#MyAppVersion}-windows-x64-setup
Compression=lzma2/ultra64
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequiredOverridesAllowed=dialog
WizardStyle=modern

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#MySourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\ChillIt IDE"; Filename: "{app}\ChillItIDE.exe"; IconFilename: "{app}\Assets\AppIcon\windows\ChillIt.ico"
Name: "{group}\Uninstall ChillIt IDE"; Filename: "{uninstallexe}"
Name: "{autodesktop}\ChillIt IDE"; Filename: "{app}\ChillItIDE.exe"; IconFilename: "{app}\Assets\AppIcon\windows\ChillIt.ico"; Tasks: desktopicon

[Run]
; Windows Defender checks each new, unsigned executable and its DLLs on its first start, which
; took ~5 s before the IDE's window. Starting them once here moves that wait into installation.
; `--warmup` makes the IDE exit right after loading; the bundled tools just print a version.
Filename: "{app}\ChillItIDE.exe"; Parameters: "--warmup"; StatusMsg: "Preparing ChillIt IDE for its first start..."; Flags: runhidden waituntilterminated
Filename: "{app}\ChillItTools\node\node.exe"; Parameters: "--version"; StatusMsg: "Preparing language servers..."; Flags: runhidden waituntilterminated skipifdoesntexist
Filename: "{app}\ChillItTools\clangd\bin\clangd.exe"; Parameters: "--version"; Flags: runhidden waituntilterminated skipifdoesntexist
Filename: "{app}\ChillItTools\netcoredbg\netcoredbg.exe"; Parameters: "--version"; Flags: runhidden waituntilterminated skipifdoesntexist
Filename: "{app}\ChillItTools\jre\bin\java.exe"; Parameters: "-version"; Flags: runhidden waituntilterminated skipifdoesntexist
Filename: "{app}\ChillItTools\jre-kotlin\bin\java.exe"; Parameters: "-version"; Flags: runhidden waituntilterminated skipifdoesntexist
Filename: "{app}\ChillItIDE.exe"; Description: "{cm:LaunchProgram,ChillIt IDE}"; Flags: nowait postinstall skipifsilent
