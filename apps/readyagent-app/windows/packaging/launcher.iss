{ Inno normally deletes the previous file before MoveFile and retries for
  four seconds. Keep it in place until the same-directory rename succeeds. }
const
  MoveReplaceExisting = 1;
  LauncherTimeoutMs = 45000;

var
  LauncherFailed, WaitingForLauncher, LauncherCancelled: Boolean;

function MoveLauncher(FromPath, ToPath: String; Flags: Cardinal): Boolean;
  external 'MoveFileExW@kernel32.dll stdcall';
function LauncherTicks: Int64;
  external 'GetTickCount64@kernel32.dll stdcall';

procedure RegisterExtraCloseApplicationsResources;
begin
  RegisterExtraCloseApplicationsResource(False, ExpandConstant('{app}\{#MyAppExeName}'));
end;

procedure CancelButtonClick(CurPageID: Integer; var Cancel, Confirm: Boolean);
begin
  if LauncherFailed then begin
    Cancel := True;
    Confirm := False;
  end else if WaitingForLauncher then begin
    Cancel := MsgBox('要取消安装吗？', mbConfirmation, MB_YESNO) = IDYES;
    Confirm := False;
    LauncherCancelled := Cancel;
  end;
end;

function MatchesLauncher(const Path: String): Boolean;
begin
  Result := FileExists(Path) and
    (CompareText(GetSHA256OfFile(Path), '{#LauncherHash}') = 0);
end;

function CanReuseLauncher(const Target: String): Boolean;
begin
  { Only the existing file is optional. An exclusive lock can prevent
    reading it before we reach the normal replacement retry loop. }
  try
    Result := MatchesLauncher(Target);
  except
    Log('Cannot reuse existing launcher: ' + GetExceptionMessage);
    Result := False;
  end;
end;

procedure TryPublishLauncher(const Staged, Target: String;
    const Progress: TOutputProgressWizardPage);
var
  Started, Elapsed: Int64;
  ErrorCode, Tick: Integer;
begin
  Started := LauncherTicks;
  repeat
    if not MatchesLauncher(Staged) then
      RaiseException('主程序临时文件校验失败。');
    if MoveLauncher(Staged, Target, MoveReplaceExisting) then Exit;
    ErrorCode := DLLGetLastError;
    Elapsed := LauncherTicks - Started;
    Log(Format('ReadyAgent.exe rename failed: win32=%d elapsed=%dms', [ErrorCode, Elapsed]));
    if ((ErrorCode <> 5) and (ErrorCode <> 32) and (ErrorCode <> 33)) or
        (Elapsed >= LauncherTimeoutMs) then
      RaiseException(Format('Windows 无法替换 ReadyAgent.exe（%d）。%s', [ErrorCode, SysErrorMessage(ErrorCode)]));
    if not WaitingForLauncher then begin
      WaitingForLauncher := True;
      Progress.Show;
      Progress.SetText('正在等待 Windows 允许更新 ReadyAgent.exe…', Target);
    end;
    { SetProgress pumps wizard messages while waiting for a transient lock. }
    for Tick := 1 to 10 do begin
      Progress.SetProgress(LauncherTicks - Started, LauncherTimeoutMs);
      if LauncherCancelled then RaiseException('安装已取消。');
      Sleep(100);
    end;
  until False;
end;

procedure InstallLauncher;
var
  Source, Target, Staged, Failure: String;
  Progress: TOutputProgressWizardPage;
begin
  Source := ExpandConstant('{tmp}\{#MyAppExeName}');
  Target := ExpandConstant('{app}\{#MyAppExeName}');
  Staged := Target + '.' + ExtractFileName(ExpandConstant('{tmp}'));
  try
    if not MatchesLauncher(Source) then
      RaiseException('安装包中的主程序缺失或校验失败。');
    if not CanReuseLauncher(Target) then begin
      { Never overwrite a pre-existing staging file. Only a successful
        same-directory rename can change the live launcher. }
      if not FileCopy(Source, Staged, True) then
        RaiseException('无法在安装目录创建临时文件，请检查写入权限和磁盘空间。');
      try
        Progress := CreateOutputProgressPage('正在安装 ReadyAgent', '');
        TryPublishLauncher(Staged, Target, Progress);
      finally
        if WaitingForLauncher then begin
          WaitingForLauncher := False;
          Progress.Hide;
        end;
        if FileExists(Staged) and not DeleteFile(Staged) then
          Log('Could not remove temporary launcher: ' + Staged);
      end;
      if not MatchesLauncher(Target) then
        RaiseException('ReadyAgent.exe 安装后校验失败。');
    end else
      Log('ReadyAgent.exe already matches, no replacement needed');
    Log('Verified installed ReadyAgent.exe SHA-256');
    Exit;
  except
    Failure := GetExceptionMessage;
  end;
  LauncherFailed := True;
  Log('Launcher installation failed: ' + Failure);
  if LauncherCancelled then Exit;
  SuppressibleMsgBox(Failure + #13#10 + '安装无法继续，请查看安装日志。',
    mbError, MB_OK, IDOK);
  { Inno catches AfterInstall exceptions and continues. The cancellation
    handler requires a visible wizard even for /VERYSILENT. }
  if not WizardForm.Visible then WizardForm.Show;
  WizardForm.Close;
end;

function GetCustomSetupExitCode: Integer;
begin
  if LauncherFailed then Result := 5 else Result := 0;
end;

function CanLaunch: Boolean;
begin
  Result := not LauncherFailed;
end;
