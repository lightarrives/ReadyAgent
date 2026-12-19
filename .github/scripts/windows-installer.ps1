$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$app = Join-Path $env:GITHUB_WORKSPACE 'src/apps/readyagent-app'
$output = Join-Path $env:GITHUB_WORKSPACE 'output'
New-Item -ItemType Directory -Path $output | Out-Null
Set-Location $app
& ./scripts/prepare_webview2_windows.ps1
Set-Location windows/packaging
ISCC.exe /Qp "/DMyAppVersion=$env:VERSION" "/O$output" installer.iss
if ($LASTEXITCODE -ne 0) { throw 'Inno Setup compilation failed' }

$name = "ReadyAgent_$($env:VERSION)_windows_x64.exe"
$file = Join-Path $output $name
$install = Join-Path $env:RUNNER_TEMP 'ra-install'
$setup = Start-Process $file -ArgumentList "/VERYSILENT /SP- /SUPPRESSMSGBOXES /NORESTART /DIR=`"$install`"" -Wait -PassThru
if ($setup.ExitCode -ne 0) { throw "Test installation failed with code $($setup.ExitCode)" }

$info = (Get-Item "$install/ReadyAgent.exe").VersionInfo
$version = "$($info.FileMajorPart).$($info.FileMinorPart).$($info.FileBuildPart)"
if ($version -ne $env:VERSION -or $info.FilePrivatePart -ne [int]$env:BUILD_NUMBER) {
    throw "Unexpected installed application version: $version+$($info.FilePrivatePart)"
}
foreach ($part in 'WinSparkle.dll','WebView2Loader.dll','local-agent/node/node.exe','local-agent/community-runtime/dist/desktop/community.js') {
    if (!(Test-Path -LiteralPath "$install/$part" -PathType Leaf)) { throw "Missing $part" }
}
python "$app/scripts/bundle_local_bridge_windows.py" "$install/readyagent-local-bridge.exe" --verify-only
if ($LASTEXITCODE -ne 0) { throw 'Installed bridge verification failed' }
$report = Get-Content "$install/local-agent/manifest.json" -Raw | ConvertFrom-Json
if ($report.arch -ne 'x64' -or !$report.checks.node -or !$report.checks.office -or !$report.checks.isolation) {
    throw 'Local runtime verification failed'
}
$hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $name" | Set-Content (Join-Path $output 'SHA256SUMS') -Encoding ascii
"Windows x64 install and bridge checks passed. SHA-256: $hash" >> $env:GITHUB_STEP_SUMMARY
