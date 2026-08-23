<#
.SYNOPSIS
    Bumps the module version and turns the Unreleased changelog entries into a version section.
.DESCRIPTION
    Run by the release workflow after a pull request lands on main. It emits the new
    version and the release notes so the workflow can tag and describe the release
    without parsing the changelog a second time.
.EXAMPLE
    .\Scripts\Update-Version.ps1 -Bump minor
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateSet('major', 'minor', 'patch')][string]$Bump = 'patch',
    # Join-Path takes one child on Windows PowerShell, so the paths are nested.
    [string]$ManifestPath = (Join-Path (Join-Path $PSScriptRoot '..') 'SCCMServerPackaging/SCCMServerPackaging.psd1'),
    [string]$ChangelogPath = (Join-Path (Join-Path $PSScriptRoot '..') 'CHANGELOG.md'),
    [datetime]$Date = (Get-Date)
)

$ErrorActionPreference = 'Stop'

$manifest = Get-Content -LiteralPath $ManifestPath -Raw
if ($manifest -notmatch "ModuleVersion\s*=\s*'(\d+)\.(\d+)\.(\d+)'") {
    throw "No three part ModuleVersion was found in '$ManifestPath'."
}
$major = [int]$Matches[1]
$minor = [int]$Matches[2]
$patch = [int]$Matches[3]

switch ($Bump) {
    'major' { $major++; $minor = 0; $patch = 0 }
    'minor' { $minor++; $patch = 0 }
    'patch' { $patch++ }
}
$version = "$major.$minor.$patch"

$lines = [string[]](Get-Content -LiteralPath $ChangelogPath)
$start = -1
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match '^##\s+Unreleased\s*$') { $start = $i; break }
}
if ($start -lt 0) { throw "'$ChangelogPath' has no '## Unreleased' section." }

$end = $lines.Count
for ($i = $start + 1; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -match '^##\s') { $end = $i; break }
}

# A range like 5..4 counts backwards, so an empty section has to be caught first.
$notes = if ($end -gt ($start + 1)) { ($lines[($start + 1)..($end - 1)] -join "`n").Trim() } else { '' }
if (-not $notes) { throw 'The Unreleased section is empty, so there is nothing to release.' }

# The Unreleased heading stays behind for the next pull request to write under.
$updated = @()
$updated += $lines[0..$start]
$updated += ''
$updated += "## $version - $($Date.ToString('yyyy-MM-dd'))"
$updated += $lines[($start + 1)..($lines.Count - 1)]

if ($PSCmdlet.ShouldProcess($ManifestPath, "Set the module version to $version")) {
    $manifest = $manifest -replace "ModuleVersion\s*=\s*'\d+\.\d+\.\d+'", "ModuleVersion     = '$version'"
    Set-Content -LiteralPath $ManifestPath -Value $manifest -NoNewline
}
if ($PSCmdlet.ShouldProcess($ChangelogPath, "Add the $version section")) {
    Set-Content -LiteralPath $ChangelogPath -Value ($updated -join "`n")
}

[pscustomobject]@{
    Version = $version
    Notes   = $notes
}
