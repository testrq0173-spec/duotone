; Inno Setup script for Duotone.
; Build: cargo build --release, then
;   iscc installer\duotone.iss
; Output: installer\Output\Duotone-setup-<version>.exe
; ARM64: cargo build --release --target aarch64-pc-windows-msvc, then
;   iscc /DArm64 installer\duotone.iss  ->  Duotone-setup-<version>-arm64.exe

#define AppName "Duotone"
; A nightly build passes its own: iscc /DAppVersion=0.2.34-nightly.20261110
#ifndef AppVersion
  #define AppVersion "1.3.1"
#endif
#define AppExe "Duotone.exe"
#ifdef Arm64
  #define Arch "arm64"
  #define Suffix "-arm64"
  #define BinDir "..\target\aarch64-pc-windows-msvc\release"
#else
  #define Arch "x64compatible"
  #define Suffix ""
  #define BinDir "..\target\release"
#endif

[Setup]
; The same as when the app was called Suroor, so this replaces it.
AppId={{A5BEA1DC-F498-4292-B5FC-81A11F7649FA}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=joshdev07
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
UsePreviousAppDir=no
UsePreviousGroup=no
; Per-user install by default (no UAC prompt); the user can pick all-users instead.
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed={#Arch}
ArchitecturesInstallIn64BitMode={#Arch}
MinVersion=10.0
OutputBaseFilename=Duotone-setup-{#AppVersion}{#Suffix}
Compression=lzma2/ultra
SolidCompression=yes
WizardStyle=modern
SetupIconFile=..\assets\icon\icon.ico
UninstallDisplayIcon={app}\{#AppExe}
CloseApplications=yes

#ifdef Arm64
[Messages]
; Setup shows this when the processor isn't allowed, and on ARM64 that only happens on an
; Intel or AMD PC, where the default "doesn't support this version of Windows" misleads (#117).
WindowsVersionNotSupported=This is the Duotone installer for Windows on ARM PCs, and this PC has an Intel or AMD processor.%n%nDownload Duotone-setup-{#AppVersion}.exe instead, the one without -arm64 in its name.
#endif

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#BinDir}\duotone.exe"; DestDir: "{app}"; DestName: "{#AppExe}"; Flags: ignoreversion
Source: "..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\NOTICE.txt"; DestDir: "{app}"; Flags: ignoreversion

[InstallDelete]
; The app under its old name.
Type: files; Name: "{autopf}\Suroor\Suroor.exe"
Type: files; Name: "{autopf}\Suroor\LICENSE"
Type: files; Name: "{autopf}\Suroor\NOTICE.txt"
Type: files; Name: "{autopf}\Suroor\unins000.*"
Type: dirifempty; Name: "{autopf}\Suroor"
Type: files; Name: "{autoprograms}\Suroor\*.lnk"
Type: dirifempty; Name: "{autoprograms}\Suroor"
Type: files; Name: "{autodesktop}\Suroor.lnk"

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{group}\Uninstall {#AppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Registry]
; duotone:// links (jam invites). HKA is HKCU for per-user installs, HKLM for all-users.
; The installed app also re-registers itself under HKCU on launch.
Root: HKA; Subkey: "Software\Classes\duotone"; ValueType: string; ValueName: ""; ValueData: "URL:duotone Protocol"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\duotone"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\duotone\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\{#AppExe}"",0"
Root: HKA; Subkey: "Software\Classes\duotone\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#AppExe}"" ""%1"""
; Settings › General › Open when you sign in writes this value; it goes with the app.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "duotone"; Flags: uninsdeletevalue dontcreatekey

; Under the old name. Opening at sign-in, when it's on, is written anew by the app.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "suroor"; Flags: deletevalue dontcreatekey
Root: HKA; Subkey: "Software\Classes\suroor"; ValueType: none; Flags: deletekey dontcreatekey

[UninstallDelete]
; Installers downloaded by the in-app updater.
Type: filesandordirs; Name: "{userappdata}\duotone\data\updates"
; The app's own Start menu shortcut on an all-users install, for a custom app icon.
Type: files; Name: "{userprograms}\{#AppName}\{#AppName}.lnk"
Type: dirifempty; Name: "{userprograms}\{#AppName}"

[Run]
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
