; Inno Setup installer for LAN Sync (Windows x64).
; Устанавливается в пользовательский каталог LocalAppData\Programs\LAN Sync,
; поэтому встроенное автообновление (замена файлов в папке установки) работает
; без прав администратора. Версия передаётся параметром /DMyAppVersion=x.y.z.
#ifndef MyAppVersion
  #define MyAppVersion "3.10.0"
#endif

#define MyAppName "LAN Sync"
#define MyAppPublisher "LAN Sync"
#define MyAppExeName "lan_sync.exe"

[Setup]
AppId={{7C6E2D3A-4B8F-4D2E-9C71-5A1D8E3F6B20}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={localappdata}\Programs\LAN Sync
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\dist
OutputBaseFilename=lan-sync-setup-x64
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
SetupLogging=yes
UsePreviousAppDir=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "autostart"; Description: "Запускать LAN Sync вместе с Windows (свёрнутым в трей)"; GroupDescription: "Автозапуск:"; Flags: unchecked

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; AppUserModelID: "LANSync.App"
Name: "{group}\Удалить {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; AppUserModelID: "LANSync.App"; Tasks: desktopicon
Name: "{sendto}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Parameters: "--send ""%1"""; IconFilename: "{app}\{#MyAppExeName}"; Comment: "Отправить файл через LAN Sync"

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "LAN Sync"; ValueData: """{app}\{#MyAppExeName}"" --autostart"; Flags: uninsdeletevalue; Tasks: autostart
Root: HKCU; Subkey: "Software\Classes\*\shell\LANSync"; ValueType: string; ValueName: ""; ValueData: "Отправить в LAN Sync"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\*\shell\LANSync"; ValueType: string; ValueName: "Icon"; ValueData: "{app}\{#MyAppExeName},0"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\*\shell\LANSync\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#MyAppExeName}"" --send ""%1"""; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\lansync"; ValueType: string; ValueName: ""; ValueData: "URL:LANSync Protocol"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\lansync"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\lansync"; ValueType: string; ValueName: "FriendlyTypeName"; ValueData: "LAN Sync link"
Root: HKCU; Subkey: "Software\Classes\lansync\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#MyAppExeName},0"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\lansync\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#MyAppExeName}"" ""%1"""; Flags: uninsdeletekey

[Code]
procedure StopRunningApp();
var
  ResultCode: Integer;
begin
  // Приложение сворачивается в трей, поэтому обычный запрос закрытия окна
  // может не завершить процесс и заблокировать замену файлов. Сначала
  // пробуем мягко закрыть процесс, затем принудительно завершаем его.
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/IM lan_sync.exe /T', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Sleep(700);
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/IM lan_sync.exe /T /F', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Sleep(300);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  StopRunningApp();
  Result := '';
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
    StopRunningApp();
end;
