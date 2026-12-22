# Run the bridge regression tests on Windows hosts where child processes
# cannot create reparse points. The Go tests move each real junction into
# place at the exact point of the simulated directory swap.
$ErrorActionPreference = 'Stop'
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$root = Join-Path $temp ("ra-links-" + [guid]::NewGuid().ToString("N"))
$previous = $env:READYAGENT_TEST_JUNCTIONS
$tests = @(
    'TestManagerRejectsSymlinkedManagedParent'
    'TestManagedFileMutationStaysBoundToOpenedDirectory'
    'TestManagerDoesNotFollowInterceptedManifestPath'
    'TestManagerRejectsSymlinkAndDirectoryIdentityChange'
    'TestFileTicketStoreRejectsSymlinkedRootAndUnknownTicketFields'
)
Push-Location -LiteralPath $PSScriptRoot
try {
    New-Item -ItemType Directory -Path $root | Out-Null
    foreach ($test in $tests) {
        $dir = Join-Path $root $test
        $outside = New-Item -ItemType Directory -Path (Join-Path $dir 'outside') -Force
        New-Item -ItemType Junction -Path (Join-Path $dir 'junction') -Target $outside.FullName | Out-Null
    }
    $env:READYAGENT_TEST_JUNCTIONS = $root
    go test -count=1 -p 1 ./internal/configuration ./internal/detect ./internal/credential ./internal/gatewaymodels ./internal/verify ./internal/launch ./internal/app ./internal/appx ./internal/rpc
    if ($LASTEXITCODE -ne 0) { throw "Bridge tests failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
    $env:READYAGENT_TEST_JUNCTIONS = $previous
    if (Test-Path -LiteralPath $root) {
        $resolved = (Resolve-Path -LiteralPath $root).Path
        if ($resolved -ne $root -or (Split-Path $resolved -Leaf) -notmatch '^ra-links-[0-9a-f]{32}$') {
            throw "Unexpected fixture path: $resolved"
        }
        foreach ($test in $tests) {
            $link = Join-Path (Join-Path $root $test) 'junction'
            if (Test-Path -LiteralPath $link) { [IO.Directory]::Delete($link) }
        }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
