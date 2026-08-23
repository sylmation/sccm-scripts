#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.5.0' }
<#
    Covers the parts of the module that do not talk to a ConfigMgr site:
    metadata derivation, installer detection, script generation and the package
    plan. Anything touching the CMSite provider needs a real site and is out of
    scope here.
#>

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:ManifestPath = Join-Path $script:RepoRoot 'SCCMServerPackaging/SCCMServerPackaging.psd1'
    Import-Module $script:ManifestPath -Force

    function New-TestSource {
        <#
            Builds \<root>\Applications\<Company>\<Product> <Version> with the
            requested installer files inside it and returns the leaf folder.
        #>
        param(
            [string]$Company = 'Tim Kosse',
            [string]$Leaf = 'FileZilla 2.12.1.0',
            # The payload carries an Inno Setup marker so that the silent
            # switches resolve; an unrecognised engine is a packaging blocker.
            [hashtable]$Files = @{ 'setup.exe' = 'Inno Setup installer payload' }
        )

        $path = Join-Path ([System.IO.Path]::GetTempPath()) ("spkg-{0}" -f [guid]::NewGuid())
        $path = Join-Path (Join-Path (Join-Path $path 'Applications') $Company) $Leaf
        New-Item -Path $path -ItemType Directory -Force | Out-Null
        foreach ($name in $Files.Keys) {
            Set-Content -LiteralPath (Join-Path $path $name) -Value $Files[$name] -NoNewline
        }
        $path
    }
}

Describe 'Get-SPkgSourceMetadata' {
    It 'derives company, product and version from the folder convention' {
        $source = New-TestSource
        $metadata = Get-SPkgSourceMetadata -SourcePath $source

        $metadata.Company | Should -Be 'Tim Kosse'
        $metadata.Product | Should -Be 'FileZilla'
        $metadata.Version | Should -Be '2.12.1.0'
        $metadata.PackageName | Should -Be 'PKG Tim Kosse FileZilla 2.12.1.0'
    }

    It 'honours a custom package name prefix' {
        $source = New-TestSource
        (Get-SPkgSourceMetadata -SourcePath $source -PackageNamePrefix 'APP').PackageName |
            Should -Be 'APP Tim Kosse FileZilla 2.12.1.0'
    }

    It 'keeps the whole leaf as the product when it carries no version' {
        $source = New-TestSource -Leaf 'FileZilla'
        $metadata = Get-SPkgSourceMetadata -SourcePath $source

        $metadata.Product | Should -Be 'FileZilla'
        $metadata.PackageName | Should -Be 'PKG Tim Kosse FileZilla'
    }

    It 'accepts a two part version' {
        (Get-SPkgSourceMetadata -SourcePath (New-TestSource -Leaf '7-Zip 24.09')).Version |
            Should -Be '24.09'
    }

    It 'throws when the source path does not exist' {
        { Get-SPkgSourceMetadata -SourcePath (Join-Path ([System.IO.Path]::GetTempPath()) 'no-such-source') } |
            Should -Throw '*was not found*'
    }
}

Describe 'Get-SPkgInstaller' {
    It 'prefers an MSI over an EXE' {
        $source = New-TestSource -Files @{ 'setup.exe' = 'a much longer exe payload'; 'setup.msi' = 'msi' }
        $installer = Get-SPkgInstaller -SourcePath $source

        $installer.Type | Should -Be 'MSI'
        $installer.FileName | Should -Be 'setup.msi'
    }

    It 'picks the largest EXE when there is no MSI' {
        $source = New-TestSource -Files @{ 'helper.exe' = 'x'; 'setup.exe' = 'a much longer exe payload' }
        (Get-SPkgInstaller -SourcePath $source).FileName | Should -Be 'setup.exe'
    }

    It 'finds an installer in a subfolder' {
        $source = New-TestSource -Files @{}
        New-Item -Path (Join-Path $source 'Files') -ItemType Directory | Out-Null
        Set-Content -LiteralPath (Join-Path $source 'Files/setup.exe') -Value 'payload'

        (Get-SPkgInstaller -SourcePath $source).FileName | Should -Be 'setup.exe'
    }

    It 'returns nothing when the folder holds no installer' {
        Get-SPkgInstaller -SourcePath (New-TestSource -Files @{ 'readme.txt' = 'nothing here' }) |
            Should -BeNullOrEmpty
    }
}

Describe 'Get-SPkgSilentArgument' {
    It 'recognises <Marker>' -ForEach @(
        @{ Marker = 'Inno Setup'; Expected = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' }
        @{ Marker = 'Nullsoft.NSIS.exehead'; Expected = '/S' }
        @{ Marker = 'InstallShield'; Expected = '/s /v"/qn"' }
        @{ Marker = 'wixburn'; Expected = '/quiet /norestart' }
        @{ Marker = 'InstallAware'; Expected = '/s' }
    ) {
        $path = Join-Path ([System.IO.Path]::GetTempPath()) ("spkg-{0}.exe" -f [guid]::NewGuid())
        Set-Content -LiteralPath $path -Value $Marker -NoNewline

        InModuleScope SCCMServerPackaging -Parameters @{ Path = $path } {
            param($Path)
            Get-SPkgSilentArgument -Path $Path
        } | Should -Be $Expected
    }

    It 'returns nothing rather than guessing for an unknown engine' {
        $path = Join-Path ([System.IO.Path]::GetTempPath()) ("spkg-{0}.exe" -f [guid]::NewGuid())
        Set-Content -LiteralPath $path -Value 'an unknown installer engine' -NoNewline

        InModuleScope SCCMServerPackaging -Parameters @{ Path = $path } {
            param($Path)
            Get-SPkgSilentArgument -Path $Path
        } | Should -BeNullOrEmpty
    }
}

Describe 'New-SPkgPackageScript' {
    It 'writes install and uninstall scripts with every token replaced' {
        $source = New-TestSource
        $metadata = Get-SPkgSourceMetadata -SourcePath $source
        $written = New-SPkgPackageScript -Metadata $metadata

        $written | Should -HaveCount 2
        foreach ($path in $written) {
            Test-Path -LiteralPath $path | Should -BeTrue
            Get-Content -LiteralPath $path -Raw | Should -Not -Match '\{\{\w+\}\}'
        }
        Get-Content -LiteralPath (Join-Path $source 'Install.ps1') -Raw |
            Should -Match 'FileZilla'
    }

    It 'adds the upgrade script only when asked' {
        $source = New-TestSource
        $metadata = Get-SPkgSourceMetadata -SourcePath $source

        (New-SPkgPackageScript -Metadata $metadata -IncludeUpgrade) | Should -HaveCount 3
        Test-Path -LiteralPath (Join-Path $source 'Upgrade.ps1') | Should -BeTrue
    }

    It 'keeps an existing script but still returns its path' {
        $source = New-TestSource
        $metadata = Get-SPkgSourceMetadata -SourcePath $source
        $install = Join-Path $source 'Install.ps1'
        Set-Content -LiteralPath $install -Value 'do not touch me' -NoNewline

        $written = New-SPkgPackageScript -Metadata $metadata -WarningAction SilentlyContinue

        $written | Should -Contain $install
        Get-Content -LiteralPath $install -Raw | Should -Be 'do not touch me'
    }

    It 'overwrites an existing script with -Force' {
        $source = New-TestSource
        $metadata = Get-SPkgSourceMetadata -SourcePath $source
        $install = Join-Path $source 'Install.ps1'
        Set-Content -LiteralPath $install -Value 'do not touch me'

        New-SPkgPackageScript -Metadata $metadata -Force | Out-Null

        Get-Content -LiteralPath $install -Raw | Should -Not -Be 'do not touch me'
    }

    It 'writes nothing with -WhatIf' {
        $source = New-TestSource
        $metadata = Get-SPkgSourceMetadata -SourcePath $source

        New-SPkgPackageScript -Metadata $metadata -WhatIf | Out-Null

        Test-Path -LiteralPath (Join-Path $source 'Install.ps1') | Should -BeFalse
    }

    It 'throws when the source folder holds no installer' {
        $metadata = Get-SPkgSourceMetadata -SourcePath (New-TestSource -Files @{ 'readme.txt' = 'x' })
        { New-SPkgPackageScript -Metadata $metadata } | Should -Throw '*installer was found*'
    }

    It 'refuses to generate scripts for an installer with no known silent switches' {
        $metadata = Get-SPkgSourceMetadata -SourcePath (New-TestSource -Files @{ 'setup.exe' = 'mystery engine' })
        { New-SPkgPackageScript -Metadata $metadata } | Should -Throw '*was not recognised*'
    }

    It 'accepts silent switches for an installer it cannot identify' {
        $source = New-TestSource -Files @{ 'setup.exe' = 'mystery engine' }
        $metadata = Get-SPkgSourceMetadata -SourcePath $source

        New-SPkgPackageScript -Metadata $metadata -SilentArguments '/quiet /norestart' | Out-Null

        Get-Content -LiteralPath (Join-Path $source 'Install.ps1') -Raw |
            Should -BeLike '*/quiet /norestart*'
    }

    It 'turns {{SourceRoot}} into the marker the script expands at runtime' {
        $source = New-TestSource
        Set-Content -LiteralPath (Join-Path $source 'setup.cfg') -Value 'options' -NoNewline

        New-SPkgPackageScript -Metadata (Get-SPkgSourceMetadata -SourcePath $source) `
            -SilentArguments '/VERYSILENT /LOADINF="{{SourceRoot}}\setup.cfg"' | Out-Null

        $install = Get-Content -LiteralPath (Join-Path $source 'Install.ps1') -Raw
        $install | Should -BeLike '*/LOADINF="%SourceRoot%\setup.cfg"*'
        $install | Should -BeLike "*Replace('%SourceRoot%', `$root)*"
    }

    It 'uses the install switches for the uninstaller unless told otherwise' {
        $default = New-TestSource
        New-SPkgPackageScript -Metadata (Get-SPkgSourceMetadata -SourcePath $default) | Out-Null
        Get-Content -LiteralPath (Join-Path $default 'Uninstall.ps1') -Raw |
            Should -BeLike '*/VERYSILENT /SUPPRESSMSGBOXES /NORESTART*'

        $overridden = New-TestSource
        New-SPkgPackageScript -Metadata (Get-SPkgSourceMetadata -SourcePath $overridden) `
            -UninstallArguments '/VERYSILENT /NORESTART /LOG' | Out-Null
        Get-Content -LiteralPath (Join-Path $overridden 'Uninstall.ps1') -Raw |
            Should -BeLike '*/VERYSILENT /NORESTART /LOG*'
    }
}

Describe 'Get-SPkgPackagePlan' {
    It 'plans the scripts, programs and distribution target' {
        $source = New-TestSource
        $plan = Get-SPkgPackagePlan -SourcePath $source -DistributionPointGroupName 'All DPs' `
            -IncludeUpgrade -SkipSiteCheck

        $plan.PackageName | Should -Be 'PKG Tim Kosse FileZilla 2.12.1.0'
        $plan.Scripts.Name | Should -Be @('Install.ps1', 'Uninstall.ps1', 'Upgrade.ps1')
        $plan.Scripts.Action | Should -Be @('Create', 'Create', 'Create')
        $plan.Programs[0].Name | Should -Be 'Install FileZilla 2.12.1.0'
        $plan.Programs[0].CommandLine |
            Should -Be 'powershell.exe -ExecutionPolicy Bypass -NoProfile -WindowStyle Hidden -File ".\Install.ps1"'
        $plan.DistributionPointGroupName | Should -Be 'All DPs'
        $plan.SilentArguments | Should -Be '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
        $plan.SilentArgumentSource | Should -Be 'Detected'
        $plan.InstallerEngine | Should -Be 'Inno Setup'
        $plan.Blockers | Should -BeNullOrEmpty
    }

    It 'takes silent switches from the caller and marks them as an override' {
        $plan = Get-SPkgPackagePlan -SourcePath (New-TestSource) -SilentArguments '/VERYSILENT /LOG' -SkipSiteCheck

        $plan.SilentArguments | Should -Be '/VERYSILENT /LOG'
        $plan.SilentArgumentSource | Should -Be 'Override'
        $plan.UninstallArguments | Should -Be '/VERYSILENT /LOG'
    }

    It 'blocks an installer whose silent switches are unknown' {
        $plan = Get-SPkgPackagePlan -SourcePath (New-TestSource -Files @{ 'setup.exe' = 'mystery engine' }) -SkipSiteCheck

        $plan.InstallerEngine | Should -Be 'Unknown'
        $plan.SilentArguments | Should -BeNullOrEmpty
        ($plan.Blockers -join '|') | Should -BeLike '*was not recognised*'
    }

    It 'clears the blocker once the switches are supplied' {
        $plan = Get-SPkgPackagePlan -SourcePath (New-TestSource -Files @{ 'setup.exe' = 'mystery engine' }) `
            -SilentArguments '/silent' -SkipSiteCheck

        $plan.Blockers | Should -BeNullOrEmpty
        $plan.SilentArguments | Should -Be '/silent'
    }

    It 'lets the caller override the derived metadata' {
        $plan = Get-SPkgPackagePlan -SourcePath (New-TestSource) -PackageName 'PKG Custom' `
            -Product 'FZ' -Version '9.9' -SkipSiteCheck

        $plan.PackageName | Should -Be 'PKG Custom'
        $plan.Programs[0].Name | Should -Be 'Install FZ 9.9'
    }

    It 'uses the requested client shell in the command lines' {
        $plan = Get-SPkgPackagePlan -SourcePath (New-TestSource) -ClientShell 'pwsh.exe' -SkipSiteCheck
        $plan.Programs[0].CommandLine | Should -BeLike 'pwsh.exe *'
    }

    It 'marks existing scripts as kept, or overwritten with -Force' {
        $source = New-TestSource
        Set-Content -LiteralPath (Join-Path $source 'Install.ps1') -Value 'existing'

        $plan = Get-SPkgPackagePlan -SourcePath $source -SkipSiteCheck
        ($plan.Scripts | Where-Object Name -EQ 'Install.ps1').Action | Should -Be 'Keep existing'
        $plan.Warnings | Should -Contain 'Some scripts already exist and will be reused as-is; pass -Force to regenerate them.'

        $forced = Get-SPkgPackagePlan -SourcePath $source -Force -SkipSiteCheck
        ($forced.Scripts | Where-Object Name -EQ 'Install.ps1').Action | Should -Be 'Overwrite'
    }

    It 'warns about a source path the site server cannot reach' {
        $plan = Get-SPkgPackagePlan -SourcePath (New-TestSource) -SkipSiteCheck
        $plan.Warnings | Should -Contain 'The source path is not a UNC path; the site server will not be able to reach it.'
    }

    It 'blocks when no installer is present' {
        $plan = Get-SPkgPackagePlan -SourcePath (New-TestSource -Files @{ 'readme.txt' = 'x' }) -SkipSiteCheck
        $plan.Installer | Should -BeNullOrEmpty
        ($plan.Blockers -join '|') | Should -BeLike '*No .msi or .exe installer was found*'
    }

    It 'creates no files' {
        $source = New-TestSource
        Get-SPkgPackagePlan -SourcePath $source -IncludeUpgrade -SkipSiteCheck | Out-Null

        Get-ChildItem -LiteralPath $source -Filter '*.ps1' | Should -BeNullOrEmpty
    }
}

Describe 'Transforms and MSI properties' {
    BeforeAll {
        function New-MsiSource {
            param([hashtable]$Extra = @{})
            New-TestSource -Files (@{ 'setup.msi' = 'msi payload' } + $Extra)
        }
    }

    It 'points the transform at the package content rather than the packaging machine' {
        $source = New-MsiSource -Extra @{ 'custom.mst' = 'transform' }
        $plan = Get-SPkgPackagePlan -SourcePath $source -Transform 'custom.mst' -SkipSiteCheck `
            -WarningAction SilentlyContinue

        $plan.SilentArguments | Should -BeLike '*TRANSFORMS="%SourceRoot%*custom.mst"*'
        $plan.Blockers | Should -BeNullOrEmpty
    }

    It 'appends public properties in a stable order' {
        $plan = Get-SPkgPackagePlan -SourcePath (New-MsiSource) -SkipSiteCheck -WarningAction SilentlyContinue `
            -MsiProperty @{ 'REBOOT' = 'ReallySuppress'; 'ALLUSERS' = '1' }

        $plan.SilentArguments | Should -Be '/qn /norestart ALLUSERS="1" REBOOT="ReallySuppress"'
    }

    It 'blocks a property name that is not public' {
        $plan = Get-SPkgPackagePlan -SourcePath (New-MsiSource) -SkipSiteCheck -WarningAction SilentlyContinue `
            -MsiProperty @{ 'InstallDir' = 'C:\Apps' }

        ($plan.Blockers -join '|') | Should -BeLike '*not a public MSI property*'
    }

    It 'blocks a transform that is not in the source folder' {
        $plan = Get-SPkgPackagePlan -SourcePath (New-MsiSource) -Transform 'missing.mst' -SkipSiteCheck `
            -WarningAction SilentlyContinue

        ($plan.Blockers -join '|') | Should -BeLike '*was not found*'
    }

    It 'blocks a transform against a non-MSI installer' {
        $plan = Get-SPkgPackagePlan -SourcePath (New-TestSource -Files @{ 'setup.exe' = 'Inno Setup' }) `
            -Transform 'custom.mst' -SkipSiteCheck

        ($plan.Blockers -join '|') | Should -BeLike '*only apply to an MSI*'
    }

    It 'keeps the transform out of the uninstall command line' {
        $source = New-MsiSource -Extra @{ 'custom.mst' = 'transform' }
        $plan = Get-SPkgPackagePlan -SourcePath $source -Transform 'custom.mst' -SkipSiteCheck `
            -WarningAction SilentlyContinue

        $plan.UninstallArguments | Should -Be '/qn /norestart'
    }
}

Describe 'Format-SPkgPackagePlan' {
    It 'renders every section and the warnings' {
        $text = Get-SPkgPackagePlan -SourcePath (New-TestSource) -SkipSiteCheck | Format-SPkgPackagePlan

        foreach ($section in 'PACKAGE', 'INSTALLER', 'SCRIPTS', 'PROGRAMS', 'DISTRIBUTION', 'WARNINGS') {
            $text | Should -BeLike "*$section*"
        }
        $text | Should -BeLike '*PKG Tim Kosse FileZilla 2.12.1.0*'
        $text | Should -BeLike '*No deployment to a collection is created.*'
        $text | Should -BeLike '*Install silently with*'
    }

    It 'renders the blockers' {
        $text = Get-SPkgPackagePlan -SourcePath (New-TestSource -Files @{ 'setup.exe' = 'mystery engine' }) -SkipSiteCheck |
            Format-SPkgPackagePlan

        $text | Should -BeLike '*BLOCKERS*'
    }
}

Describe 'Module manifest' {
    It 'exports exactly the functions the module exports' {
        $manifest = Import-PowerShellDataFile -Path $script:ManifestPath
        $exported = (Get-Module SCCMServerPackaging).ExportedFunctions.Keys

        $manifest.FunctionsToExport | Sort-Object | Should -Be ($exported | Sort-Object)
    }

    It 'points at the module file that exists' {
        $manifest = Import-PowerShellDataFile -Path $script:ManifestPath
        Test-Path -LiteralPath (Join-Path (Split-Path $script:ManifestPath -Parent) $manifest.RootModule) |
            Should -BeTrue
    }
}
