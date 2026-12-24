# Verify without running the returned installer. The original ZIP's checksum
# describes the unsigned bytes and must never be carried into the update feed.
$ErrorActionPreference = 'Stop'
if ($env:VERSION -cnotmatch '\A[0-9]+\.[0-9]+\.[0-9]+\z') { throw 'Invalid version' }
$name = "ReadyAgent_$($env:VERSION)_windows_x64.exe"
$file = Get-Item -LiteralPath (Join-Path 'signed' $name)
$info = $file.VersionInfo
if ($info.ProductName.TrimEnd(' ') -cne 'ReadyAgent' -or $info.ProductVersion.TrimEnd(' ') -cne $env:VERSION) {
    throw 'Unexpected installer metadata'
}
Write-Host "Reading Authenticode signer for $name"
$signature = Get-AuthenticodeSignature -LiteralPath $file.FullName
$cert = $signature.SignerCertificate
if (!$cert -or $signature.SignatureType -ne 'Authenticode') { throw 'Missing Authenticode signature' }
$fingerprint = $cert.GetCertHashString([System.Security.Cryptography.HashAlgorithmName]::SHA256)
$testThumbprint = '78BB25B94D11343747B1A8300427A964859190A7'
if ($env:POLICY -ceq 'test-signing') {
    if ($cert.Thumbprint -ne $testThumbprint -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
        throw 'Unexpected test signer or runner'
    }
    # Trust only this pinned self-signed test leaf on the disposable runner,
    # only during verification. Never install it on a user's machine.
    # CurrentUser\Root prompts on the interactive desktop, unavailable in CI.
    $store = [System.Security.Cryptography.X509Certificates.X509Store]::new('Root', 'LocalMachine')
    $store.Open('ReadWrite')
    try {
        if ($store.Certificates.Contains($cert)) { throw 'Test signer already trusted' }
        Write-Host 'Verifying with the pinned test certificate on the disposable runner'
        $store.Add($cert)
        try { $signature = Get-AuthenticodeSignature -LiteralPath $file.FullName }
        finally { $store.Remove($cert) }
        if ($store.Certificates.Contains($cert)) { throw 'Test certificate cleanup failed' }
        Write-Host 'Removed temporary test trust'
    } finally { $store.Dispose() }
} elseif ($env:POLICY -ceq 'release-signing') {
    if ($cert.Thumbprint -eq $testThumbprint -or $fingerprint -ne $env:RELEASE_CERT -or
        !$signature.TimeStamperCertificate) { throw 'Wrong release signer or missing timestamp' }
} else { throw 'Unknown signing policy' }
if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Thumbprint -ne $cert.Thumbprint) {
    throw "Authenticode check failed: $($signature.StatusMessage)"
}
$hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $name`n" | Set-Content -LiteralPath 'signed/SHA256SUMS' -Encoding ascii -NoNewline
Write-Host "Verified $env:POLICY $name (Authenticode: $($signature.Status), certificate SHA-256: $fingerprint, file SHA-256: $hash)"
"Verified $env:POLICY • $name • certificate SHA-256 $fingerprint • file SHA-256 $hash" >> $env:GITHUB_STEP_SUMMARY
