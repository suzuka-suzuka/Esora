[Setup]
AppId={{85524E41-B348-4429-8C77-91C3E667DF09}
AppName=Esora
AppVersion={#AppVersion}
AppPublisher=suzuka-suzuka
AppPublisherURL=https://github.com/suzuka-suzuka/Esora
AppSupportURL=https://github.com/suzuka-suzuka/Esora/issues
AppUpdatesURL=https://github.com/suzuka-suzuka/Esora/releases/latest
VersionInfoVersion={#FileVersion}
VersionInfoProductVersion={#FileVersion}
VersionInfoDescription=Esora Setup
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
UninstallDisplayName=Esora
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
Name: "{group}\Esora"; Filename: "{app}\esora.exe"; WorkingDir: "{app}"; Check: not PortableUpdate
Name: "{userdesktop}\Esora"; Filename: "{app}\esora.exe"; WorkingDir: "{app}"; Tasks: desktopicon; Check: not PortableUpdate

[Run]
Filename: "{app}\esora.exe"; WorkingDir: "{app}"; Description: "{cm:LaunchProgram,Esora}"; Flags: postinstall nowait skipifsilent
Filename: "{app}\esora.exe"; WorkingDir: "{app}"; Flags: nowait skipifnotsilent; Check: RestartAfterUpdate

[Code]
const
  LegacyShortcutName = '絵空 Esora.lnk';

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

// 只清理指向本次安装的旧版快捷方式，保留用户改过目标或添加了参数的链接。
procedure RemoveLegacyShortcut(const Folder: String);
var
  Path, Target: String;
  Shell, Dir, Item, Link: Variant;
begin
  Path := AddBackslash(Folder) + LegacyShortcutName;
  if not FileExists(Path) then Exit;
  try
    // WScript.Shell 会按系统代码页转换文件名，英文系统读不到旧版日文名称。
    Shell := CreateOleObject('Shell.Application');
    Dir := Shell.NameSpace(Folder);
    Item := Dir.ParseName(LegacyShortcutName);
    Link := Item.GetLink;
    Target := Link.Path;
    if (CompareText(Target, ExpandConstant('{app}\esora.exe')) <> 0) or
       (Link.Arguments <> '') then begin
      Log('Keeping shortcut with a different target or arguments: ' + Path);
      Exit;
    end;
    if not DeleteFile(Path) then Log('Could not remove old shortcut: ' + Path);
  except
    Log('Could not inspect old shortcut: ' + GetExceptionMessage);
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep <> ssPostInstall then Exit;
  if PortableUpdate then Exit;
  RemoveLegacyShortcut(ExpandConstant('{group}'));
  RemoveLegacyShortcut(ExpandConstant('{userdesktop}'));
end;

function RestartAfterUpdate: Boolean;
begin
  Result := IsUpdate and (ExpandConstant('{param:ESORARESTART|0}') = '1');
end;
