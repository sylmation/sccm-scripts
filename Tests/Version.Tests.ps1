BeforeAll {
    $root = Join-Path $PSScriptRoot '..'
    $script:UpdateScript = Join-Path $root 'Scripts/Update-Version.ps1'
    $script:TestScript = Join-Path $root 'Scripts/Test-Version.ps1'

    function New-VersionFixture {
        param(
            [string]$Version = '1.2.3',
            [string]$Unreleased = "### Added`n`n- A thing.",
            [string]$LatestSection = '## 1.2.3 - 2026-01-01'
        )

        $root = Join-Path ([System.IO.Path]::GetTempPath()) ("spkg-version-{0}" -f [guid]::NewGuid())
        New-Item -ItemType Directory -Path $root -Force | Out-Null

        $manifest = Join-Path $root 'module.psd1'
        Set-Content -LiteralPath $manifest -NoNewline -Value @"
@{
    ModuleVersion     = '$Version'
    RootModule        = 'module.psm1'
}
"@

        # With no entries the next heading follows the Unreleased heading directly.
        $body = if ($Unreleased) { "`n`n$Unreleased`n" } else { '' }
        $changelog = Join-Path $root 'CHANGELOG.md'
        Set-Content -LiteralPath $changelog -Value @"
# Changelog

## Unreleased$body
$LatestSection

- Older history.
"@

        [pscustomobject]@{ Manifest = $manifest; Changelog = $changelog }
    }
}

Describe 'Update-Version' {
    It 'increases the <part> part' -ForEach @(
        @{ Part = 'patch'; Expected = '1.2.4' }
        @{ Part = 'minor'; Expected = '1.3.0' }
        @{ Part = 'major'; Expected = '2.0.0' }
    ) {
        $fixture = New-VersionFixture
        $result = & $UpdateScript -Bump $Part -ManifestPath $fixture.Manifest -ChangelogPath $fixture.Changelog

        $result.Version | Should -Be $Expected
        Get-Content -LiteralPath $fixture.Manifest -Raw | Should -BeLike "*ModuleVersion     = '$Expected'*"
    }

    It 'moves the unreleased entries into a dated section and leaves the heading behind' {
        $fixture = New-VersionFixture
        $result = & $UpdateScript -ManifestPath $fixture.Manifest -ChangelogPath $fixture.Changelog `
            -Date ([datetime]'2026-03-04')

        $result.Notes | Should -Be "### Added`n`n- A thing."
        $changelog = Get-Content -LiteralPath $fixture.Changelog -Raw
        $changelog | Should -BeLike "*## Unreleased`n`n## 1.2.4 - 2026-03-04`n`n### Added*"
        $changelog | Should -BeLike '*## 1.2.3 - 2026-01-01*'
    }

    It 'refuses to release nothing, even with the next heading on the very next line' {
        $fixture = New-VersionFixture -Unreleased ''
        { & $UpdateScript -ManifestPath $fixture.Manifest -ChangelogPath $fixture.Changelog } |
            Should -Throw '*nothing to release*'
    }

    It 'changes no file with -WhatIf' {
        $fixture = New-VersionFixture
        $before = Get-Content -LiteralPath $fixture.Manifest -Raw

        & $UpdateScript -ManifestPath $fixture.Manifest -ChangelogPath $fixture.Changelog -WhatIf | Out-Null

        Get-Content -LiteralPath $fixture.Manifest -Raw | Should -Be $before
    }
}

Describe 'Test-Version' {
    It 'accepts a manifest that matches the newest changelog section' {
        $fixture = New-VersionFixture
        { & $TestScript -ManifestPath $fixture.Manifest -ChangelogPath $fixture.Changelog -RequireUnreleased } |
            Should -Not -Throw
    }

    It 'rejects a version that has drifted from the changelog' {
        $fixture = New-VersionFixture -LatestSection '## 1.1.0 - 2025-12-01'
        { & $TestScript -ManifestPath $fixture.Manifest -ChangelogPath $fixture.Changelog } |
            Should -Throw '*newest changelog section is 1.1.0*'
    }

    It 'rejects an empty unreleased section only when it is required' {
        $fixture = New-VersionFixture -Unreleased ''

        { & $TestScript -ManifestPath $fixture.Manifest -ChangelogPath $fixture.Changelog } |
            Should -Not -Throw
        { & $TestScript -ManifestPath $fixture.Manifest -ChangelogPath $fixture.Changelog -RequireUnreleased } |
            Should -Throw '*Unreleased section is empty*'
    }
}

Describe 'The repository itself' {
    It 'has a manifest version that matches its changelog' {
        { & $TestScript } | Should -Not -Throw
    }
}
