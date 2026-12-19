$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$tools = Join-Path $env:RUNNER_TEMP 'ra-tools'
New-Item -ItemType Directory -Path $tools | Out-Null
Set-Location $tools

function Get-VerifiedDownload($Url, $Destination, $Sha256) {
    curl.exe --fail --silent --show-error --location --proto '=https' --retry 3 --output $Destination $Url
    if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $Destination -Algorithm SHA256).Hash -ne $Sha256) {
        throw "Failed to download or verify $Destination"
    }
}

Get-VerifiedDownload 'https://storage.googleapis.com/flutter_infra_release/releases/stable/windows/flutter_windows_3.41.9-stable.zip' 'flutter.zip' '03c3235aa9e4b6fffdbac2176f803731cf5a5c998a3a5e57f840b4b202afa4f6'
7z x -y -bso0 -bsp0 flutter.zip
if ($LASTEXITCODE -ne 0) { throw 'Failed to extract Flutter' }
"$tools\flutter\bin" >> $env:GITHUB_PATH

Get-VerifiedDownload 'https://github.com/vslavik/winsparkle/releases/download/v0.9.4/WinSparkle-0.9.4.zip' 'sparkle.zip' '6037df37fc263bd1650a1c4949681a9d40ffe991d01f35892a406cb5d103c976'
Expand-Archive sparkle.zip -DestinationPath sparkle
$header = Get-ChildItem sparkle -Filter winsparkle.h -Recurse -File | Select-Object -First 1
if (!$header) { throw 'Missing WinSparkle header' }
"WINSPARKLE_DIR=$($header.Directory.Parent.FullName)" >> $env:GITHUB_ENV

Get-VerifiedDownload 'https://github.com/jrsoftware/issrc/releases/download/is-6_7_4/innosetup-6.7.4.exe' 'inno.exe' 'a549929319f9120716677c685535ca4671e4b937b5fdc87e2585f32d8eb30e8c'
$setup = Start-Process .\inno.exe -Wait -PassThru -ArgumentList '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP- /CURRENTUSER /DIR="D:\ra-inno"'
if ($setup.ExitCode -ne 0 -or !(Test-Path 'D:\ra-inno\ISCC.exe')) { throw 'Inno Setup installation failed' }
Get-VerifiedDownload 'https://raw.githubusercontent.com/jrsoftware/issrc/72a1cb3303bf496058803e7cb78443f4ff0d5a6a/Files/Languages/ChineseSimplified.isl' 'D:\ra-inno\Languages\ChineseSimplified.isl' 'e0b0b350e2245f3c5e65586dfe43d574f6e7f06f2261149aba284954b3fc9a8d'
'D:\ra-inno' >> $env:GITHUB_PATH
