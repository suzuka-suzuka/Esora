[Setup]
AppId={{85524E41-B348-4429-8C77-91C3E667DF09}
AppName=絵空 Esora
AppVersion={#AppVersion}
AppPublisher=suzuka-suzuka
AppPublisherURL=https://github.com/suzuka-suzuka/Esora
AppSupportURL=https://github.com/suzuka-suzuka/Esora/issues
AppUpdatesURL=https://github.com/suzuka-suzuka/Esora/releases/latest
VersionInfoVersion={#FileVersion}
VersionInfoProductVersion={#FileVersion}
VersionInfoDescription=絵空 Esora Setup
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
DefaultDirName={localappdata}\Programs\Esora
DefaultGroupName=Esora
DisableProgramGroupPage=yes
DisableDirPage=auto
WizardStyle=modern dynamic
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\esora.exe
UninstallDisplayName=絵空 Esora
OutputBaseFilename=Esora-v{#AppVersion}-windows-x64-setup
Compression=lzma2
SolidCompression=yes
CloseApplications=yes
RestartApplications=no
Uninstallable=not PortableUpdate
CreateUninstallRegKey=not PortableUpdate
SignTool=esora
SignedUninstaller=yes

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "zhCN"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"
Name: "zhTW"; MessagesFile: "compiler:Languages\ChineseTraditional.isl"
Name: "ja"; MessagesFile: "compiler:Languages\Japanese.isl"

[CustomMessages]
en.MissingUpdateTarget=Cannot find the Esora installation to update. Run the installer manually.
zhCN.MissingUpdateTarget=找不到要更新的 Esora，请手动运行安装程序。
zhTW.MissingUpdateTarget=找不到要更新的 Esora，請手動執行安裝程式。
ja.MissingUpdateTarget=更新する Esora が見つかりません。インストーラーを手動で実行してください。

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"

[InstallDelete]
; 覆盖安装时清理旧版随包发布的 3D 渲染资源。
Type: filesandordirs; Name: "{app}\data\flutter_assets\packages\flutter_scene"; Check: IsEsoraDirectory(ExpandConstant('{app}'))
Type: filesandordirs; Name: "{app}\data\flutter_assets\packages\flutter_vrm"; Check: IsEsoraDirectory(ExpandConstant('{app}'))

[Files]
Source: "{#BundleDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\絵空 Esora"; Filename: "{app}\esora.exe"; WorkingDir: "{app}"; Check: not PortableUpdate
Name: "{userdesktop}\絵空 Esora"; Filename: "{app}\esora.exe"; WorkingDir: "{app}"; Tasks: desktopicon; Check: not PortableUpdate

[Run]
Filename: "{app}\esora.exe"; WorkingDir: "{app}"; Description: "{cm:LaunchProgram,絵空 Esora}"; Flags: postinstall nowait skipifsilent
Filename: "{app}\esora.exe"; WorkingDir: "{app}"; Flags: nowait skipifnotsilent; Check: RestartAfterUpdate

[Code]
function IsUpdate: Boolean;
begin
  Result := ExpandConstant('{param:ESORAUPDATE|0}') = '1';
end;

function IsEsoraDirectory(Target: String): Boolean;
begin
  Result := (Target <> '') and FileExists(AddBackslash(Target) + 'esora.exe')
    and FileExists(AddBackslash(Target) + 'data\app.so');
end;

function InitializeSetup: Boolean;
begin
  Result := True;
  if not IsUpdate then Exit;
  Result := IsEsoraDirectory(ExpandConstant('{param:DIR|}'));
  if not Result then
    MsgBox(CustomMessage('MissingUpdateTarget'), mbError, MB_OK);
end;

// 只有从已登记的安装目录发起更新时才维护卸载信息和快捷方式。
// 免安装版即使和安装版同时存在，也只替换自己的文件。
function PortableUpdate: Boolean;
var
  Installed: String;
begin
  Result := IsUpdate;
  if not Result then Exit;
  if RegQueryStringValue(HKCU,
      'Software\Microsoft\Windows\CurrentVersion\Uninstall\{85524E41-B348-4429-8C77-91C3E667DF09}_is1',
      'InstallLocation', Installed) then
    Result := CompareText(AddBackslash(Installed), AddBackslash(ExpandConstant('{param:DIR|}'))) <> 0;
end;

function RestartAfterUpdate: Boolean;
begin
  Result := IsUpdate and (ExpandConstant('{param:ESORARESTART|0}') = '1');
end;
