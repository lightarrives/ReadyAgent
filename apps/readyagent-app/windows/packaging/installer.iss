; F18 桌面更新 · ReadyAgent Windows 安装器（Inno Setup）。
;
; 用法（在 Windows 上，已装 Inno Setup 6）：
;   iscc /DMyAppVersion=1.0.0 installer.iss
;   产出：Output\ReadyAgent_1.0.0_windows_x64.exe
;
; 该安装器由 WinSparkle 在检测到更新后下载并运行，完成自动更新。
; 默认从 ..\..\build\windows\x64\runner\Release 取 flutter build windows --release 的产物。
; 可用 /DMySourceDir=<目录> 覆盖产物路径。
;
; 版本号默认自动从已构建的 ReadyAgent.exe 读取（含构建号，如 1.0.0.10008），GUI 点 Compile
; 也能拿到真实版本；如需自定义版本字符串：iscc /DMyAppVersion=1.0.1 installer.iss

#ifndef MySourceDir
  #define MySourceDir AddBackslash(ExtractFileDir(ExtractFileDir(RemoveBackslash(SourcePath)))) + "build\windows\x64\runner\Release"
#endif

#if !FileExists(MySourceDir + "\readyagent-local-bridge.exe")
  #error 缺少 readyagent-local-bridge.exe，请先运行 flutter build windows --release（Go 需加入 PATH）
#endif

#if !FileExists(MySourceDir + "\WinSparkle.dll")
  #error 缺少 WinSparkle.dll，请配置 Windows 更新 SDK 后重新运行 flutter build windows --release
#endif

#if !FileExists(MySourceDir + "\msvcp140.dll") || !FileExists(MySourceDir + "\vcruntime140.dll") || !FileExists(MySourceDir + "\vcruntime140_1.dll")
  #error 缺少 Release VC++ 运行库，请重新运行 flutter build windows --release；运行库必须随应用分发
#endif

#define HelperDir "community-runtime"
#if !FileExists(MySourceDir + "\local-agent\community-runtime\dist\desktop\community.js")
  #error 缺少社区运行组件，请重新构建桌面端
#endif
#if !FileExists(MySourceDir + "\local-agent\manifest.json") || !FileExists(MySourceDir + "\local-agent\node\node.exe") || !FileExists(MySourceDir + "\local-agent\" + HelperDir + "\native\readyagent-local-sandbox.exe") || !FileExists(MySourceDir + "\local-agent\" + HelperDir + "\native\readyagent-windows-path.node")
  #error 缺少 Local Agent 运行组件，请重新运行 flutter build windows --release
#endif
#if !FileExists(MySourceDir + "\data\flutter_assets\packages\readyagent_client\assets\file_preview\viewer.html") || !FileExists(MySourceDir + "\WebView2Loader.dll")
  #error 缺少文件预览组件，请重新运行 flutter build windows --release
#endif
#if !FileExists(MySourceDir + "\data\flutter_assets\packages\readyagent_client\assets\file_preview\video.html")
  #error 缺少本地视频播放器，请刷新 Flutter 资源清单并重新构建 Windows 客户端
#endif

#ifndef MyWebView2Installer
  #define MyWebView2Installer "..\..\build\windows-dependencies\MicrosoftEdgeWebview2Setup.exe"
#endif
#if !FileExists(MyWebView2Installer)
  #error 缺少 WebView2 在线安装引导程序，请先运行 scripts/prepare_webview2_windows.ps1
#endif

#ifndef MyAppVersion
  #define MyAppExeFull MySourceDir + "\ReadyAgent.exe"
  #if !FileExists(MyAppExeFull)
    #error 找不到 ReadyAgent.exe，请先运行 flutter build windows --release（或用 /DMyAppVersion=x.y.z 指定版本）
  #endif
  #define MyAppVersion GetFileVersion(MyAppExeFull)
#endif

#define MyAppName "ReadyAgent"
#define MyAppPublisher "LightArrives"
#define MyAppExeName "ReadyAgent.exe"
#define LauncherHash GetSHA256OfFile(MySourceDir + "\" + MyAppExeName)

[Setup]
; 保留既有 AppId，确保旧版本可以原位升级。
AppId={{B9176F5C-0428-51DC-8398-2B43190465AE}
SetupMutex=ReadyAgent.Setup.B9176F5C-0428-51DC-8398-2B43190465AE
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\{#MyAppName}
PrivilegesRequired=admin
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputDir=Output
OutputBaseFilename=ReadyAgent_{#MyAppVersion}_windows_x64
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
; 升级时关闭/重启正在运行的应用，避免文件占用导致更新失败。
CloseApplications=yes
RestartApplications=yes
SetupLogging=yes
; 把版本号写进生成的 setup.exe 文件属性（资源管理器 → 属性 → 详细信息 → 文件版本）。
; VersionInfoVersion 需为数字版本（如 1.0.1）；MyAppVersion 含非数字后缀时此处会报错。
VersionInfoVersion={#MyAppVersion}
VersionInfoProductVersion={#MyAppVersion}
VersionInfoProductName={#MyAppName}
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription={#MyAppName} Setup
; 未做 Authenticode 代码签名：安装/更新首启会触发 SmartScreen「未知发布者」提示（见 F18 §6.2）。

[Languages]
Name: "chinesesimplified"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Messages]
chinesesimplified.ErrorRenamingTemp=Windows 无法在安装目录中重命名文件。请勿跳过。若重试仍失败，请取消安装并查看安装日志。%n
english.ErrorRenamingTemp=Windows could not rename a file in the installation folder. Do not skip it. If retry fails, cancel setup and check the setup log.%n

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[InstallDelete]
Type: filesandordirs; Name: "{app}\local-agent\community-runtime\node_modules\tesseract.js"
Type: filesandordirs; Name: "{app}\local-agent\community-runtime\node_modules\tesseract.js-core"
Type: filesandordirs; Name: "{app}\local-agent\community-runtime\native\python-win32-x64"
Type: filesandordirs; Name: "{app}\local-agent\community-runtime\native\ms-playwright-win32-x64"
Type: filesandordirs; Name: "{app}\local-agent\community-runtime\node_modules\@deepseek-ai"
; Remove only the retired helper in the program installation on upgrade.
Type: filesandordirs; Name: "{app}\local-agent\dsh-runtime"

[Files]
; Keep the existing launcher until its verified replacement can be published.
Source: "{#MySourceDir}\{#MyAppExeName}"; DestDir: "{tmp}"; Flags: ignoreversion deleteafterinstall; AfterInstall: InstallLauncher
; Package only the canonical bridge, even if a previous build left a temporary copy.
Source: "{#MySourceDir}\readyagent-local-bridge.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#MySourceDir}\*"; DestDir: "{app}"; Excludes: "readyagent-local-bridge.exe,\{#MyAppExeName},\bridge-build-*,\local-agent\dsh-runtime\*,\.local-agent-*,\.previous-local-agent-*,\concrt*.dll,\msvcp*.dll,\vcruntime*.dll"; Flags: ignoreversion recursesubdirs createallsubdirs
; Use the version of each bundled x64 VC++ library as its minimum.
#define VcFindHandle
#define VcFindResult
#sub AddVcLibrary
  #define VcName FindGetFileName(VcFindHandle)
  #if (Pos("concrt", LowerCase(VcName)) == 1) || (Pos("msvcp", LowerCase(VcName)) == 1) || (Pos("vcruntime", LowerCase(VcName)) == 1)
Source: "{#MySourceDir}\{#VcName}"; DestDir: "{app}"; Flags: replacesameversion; Check: NeedsLocalVcLibrary('{#VcName}', '{#GetVersionNumbersString(MySourceDir + "\" + VcName)}')
  #endif
#endsub
#for {VcFindHandle = VcFindResult = FindFirst(MySourceDir + "\*.dll", 0); VcFindResult; VcFindResult = FindNext(VcFindHandle)} AddVcLibrary
#if VcFindHandle
  #expr FindClose(VcFindHandle)
#endif
Source: "{#MyWebView2Installer}"; DestDir: "{tmp}"; DestName: "MicrosoftEdgeWebview2Setup.exe"; Flags: dontcopy

[Registry]
Root: HKLM; Subkey: "Software\Classes\readyagent-community"; ValueType: string; ValueData: "URL:ReadyAgent Community"; Flags: uninsdeletekey
Root: HKLM; Subkey: "Software\Classes\readyagent-community"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKLM; Subkey: "Software\Classes\readyagent-community\shell\open\command"; ValueType: string; ValueData: """{app}\{#MyAppExeName}"" --return-from-beebridge"

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
; 更新器退出旧客户端后，在原用户的会话中启动新版。
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent; Check: CanLaunch

; Launch from the interactive desktop after a silent updater installation.
Filename: "{win}\explorer.exe"; Parameters: """{app}\{#MyAppExeName}"""; Flags: nowait runasoriginaluser; Check: IsUpdaterInstall

[UninstallDelete]
Type: files; Name: "{app}\{#MyAppExeName}"

[Code]
#include "launcher.iss"

function NeedsLocalVcLibrary(const Name, Minimum: String): Boolean;
var
  Installed, Required: Int64;
begin
  { An app-local DLL takes precedence over System32. Let Inno check its
    version and contents, repairing it when needed. }
  Result := True;
  if FileExists(ExpandConstant('{app}\') + Name) then Exit;
  if not GetPackedVersion(ExpandConstant('{sys}\') + Name, Installed) then Exit;
  if not StrToVersion(Minimum, Required) then Exit;
  if ComparePackedVersion(Installed, Required) >= 0 then begin
    Log('Using installed x64 VC++ runtime: ' + Name);
    Result := False;
  end;
end;

function IsUpdaterInstall: Boolean;
begin
  Result := CanLaunch and WizardSilent and (ExpandConstant('{param:READYAGENTUPDATE|0}') = '1');
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  RuntimeDir: String;
  ExitCode: Integer;
begin
  if CurStep <> ssPostInstall then Exit;
  RuntimeDir := ExpandConstant('{app}\local-agent');
  { Only public, bundled program files. Users' workspaces/credentials are outside
    this tree. AppContainers need their own read/execute ACE; Users RX does not
    suffice, and ordinary users cannot set DACLs on administrator-owned installs.
    Numeric SID avoids localized group names. Preserve all other permissions. }
  if not DirExists(RuntimeDir) then
    RaiseException('本地运行组件目录缺失，安装无法完成。');
  if not Exec(ExpandConstant('{sys}\icacls.exe'),
      '"' + RuntimeDir + '" /grant "*S-1-15-2-1:(OI)(CI)(RX)" /Q',
      '', SW_HIDE, ewWaitUntilTerminated, ExitCode) then
    RaiseException('无法设置本地运行组件读取权限，安装无法完成。');
  if ExitCode <> 0 then
    RaiseException('设置本地运行组件读取权限失败（' + IntToStr(ExitCode) + '），安装无法完成。');
end;

const
  { Keep the tested runtime version, immutable Microsoft URL and SHA-256 together. }
  WebView2UpgradeUrl = 'https://msedge.sf.dl.delivery.mp.microsoft.com/filestreamingservice/files/58f85fae-b5f5-4443-9b8d-6d4cf627d6f6/MicrosoftEdgeWebView2RuntimeInstallerX64.exe';
  WebView2UpgradeHash = '45769D66809A9652050F8A91AB5329881B65CC4123FE7C733841DEEFBEF91BF6';
  WebView2UpgradeFile = 'MicrosoftEdgeWebView2RuntimeInstallerX64.exe';

function MachineWebView2Version: Int64;
var
  Version: String;
begin
  { HKCU could belong to a different account after elevation. }
  Result := 0;
  if RegQueryStringValue(HKLM32,
      'SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}',
      'pv', Version) then
    if not StrToVersion(Version, Result) then Result := 0;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Installed, Tested: Int64;
  Installer: String;
  ExitCode: Integer;
begin
  Result := '';
  Installed := MachineWebView2Version;
  Tested := PackVersionComponents(158, 0, 4370, 45);
  if ComparePackedVersion(Installed, Tested) >= 0 then Exit;
  if Installed = 0 then begin
    Installer := 'MicrosoftEdgeWebview2Setup.exe';
    ExtractTemporaryFile(Installer);
  end else begin
    Installer := WebView2UpgradeFile;
    WizardForm.PreparingLabel.Caption := '正在从 Microsoft 下载 WebView2 运行组件更新…';
    try
      DownloadTemporaryFile(WebView2UpgradeUrl, Installer, WebView2UpgradeHash, nil);
    except
      Result := '无法下载或校验 WebView2 更新，请检查网络后重试。' + #13#10 + GetExceptionMessage;
      Exit;
    end;
  end;
  if not Exec(ExpandConstant('{tmp}\') + Installer, '/silent /install',
      '', SW_HIDE, ewWaitUntilTerminated, ExitCode) then begin
    Result := '无法启动 Microsoft WebView2 安装程序，请重试。';
    Exit;
  end;
  if ExitCode = 3010 then begin
    NeedsRestart := True;
    Result := 'WebView2 更新需要重启 Windows 后继续安装。';
    Exit;
  end;
  { A concurrent Evergreen update can also have supplied the required version. }
  if ComparePackedVersion(MachineWebView2Version, Tested) < 0 then
    Result := 'WebView2 运行组件未更新完成（' + IntToStr(ExitCode) +
              '），请检查网络或设备更新策略后重试安装。';
end;
