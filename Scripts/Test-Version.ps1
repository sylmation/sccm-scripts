<#
.SYNOPSIS
    Checks that the manifest version and the changelog agree and that this change is documented.
.DESCRIPTION
    Run on every pull request. It fails when the released changelog sections have
    drifted from the module version, or when the Unreleased section is empty, which
    would leave the next release with no notes.
#>
[CmdletBinding()]
param(
    # Join-Path takes one child on Windows PowerShell, so the paths are nested.
    [string]$ManifestPath = (Join-Path (Join-Path $PSScriptRoot '..') 'SCCMServerPackaging/SCCMServerPackaging.psd1'),
    [string]$ChangelogPath = (Join-Path (Join-Path $PSScriptRoot '..') 'CHANGELOG.md'),
    [switch]$RequireUnreleased
)

$ErrorActionPreference = 'Stop'

$manifest = Get-Content -LiteralPath $ManifestPath -Raw
if ($manifest -notmatch "ModuleVersion\s*=\s*'(\d+\.\d+\.\d+)'") {
    throw "No three part ModuleVersion was found in '$ManifestPath'."
}
$version = $Matches[1]

$lines = [string[]](Get-Content -LiteralPath $ChangelogPath)
$released = @($lines | Where-Object { $_ -match '^##\s+(\d+\.\d+\.\d+)' } |
        ForEach-Object { ($_ -replace '^##\s+', '') -replace '\s+-.*$', '' })
if (-not $released) { throw "'$ChangelogPath' has no version section." }
if ($released[0] -ne $version) {
    throw "The module version is $version but the newest changelog section is $($released[0]); " +
    'the release workflow writes both, so they should never differ in a pull request.'
}

$start = -1
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match '^##\s+Unreleased\s*$') { $start = $i; break }
}
if ($start -lt 0) { throw "'$ChangelogPath' has no '## Unreleased' section." }

if ($RequireUnreleased) {
    $end = $lines.Count
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^##\s') { $end = $i; break }
    }
    # A range like 5..4 counts backwards, so an empty section has to be caught first.
    if ($end -le ($start + 1) -or -not ($lines[($start + 1)..($end - 1)] -join "`n").Trim()) {
        throw 'The Unreleased section is empty; describe this change there so the release has notes.'
    }
}

"Version $version matches the changelog."
