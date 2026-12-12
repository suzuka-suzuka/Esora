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
VersionInfoDescription=絵空 Esora 安装程序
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
SignTool=esora
SignedUninstaller=yes

[Languages]
Name: "zhCN"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"

[Files]
Source: "{#BundleDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\絵空 Esora"; Filename: "{app}\esora.exe"; WorkingDir: "{app}"
Name: "{userdesktop}\絵空 Esora"; Filename: "{app}\esora.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\esora.exe"; WorkingDir: "{app}"; Description: "{cm:LaunchProgram,絵空 Esora}"; Flags: postinstall nowait skipifsilent
