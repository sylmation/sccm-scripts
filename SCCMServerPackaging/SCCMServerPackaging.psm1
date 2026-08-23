#Requires -Version 5.1
Set-StrictMode -Version Latest

# WinForms only exists on Windows; the rest of the module (metadata, script
# generation, planning) is loadable anywhere, which is what the tests use.
$isWindowsHost = -not (Get-Variable -Name IsWindows -ErrorAction SilentlyContinue) -or $IsWindows
if ($isWindowsHost) {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
    }
    catch {
        Write-Warning "WinForms is unavailable, so the GUI cannot be shown: $($_.Exception.Message)"
    }
}

$script:ModuleRoot = $PSScriptRoot
$script:TemplateRoot = Join-Path $PSScriptRoot 'Templates'
$script:LogPath = $null

#region Logging

function Write-SPkgLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('Info', 'Warning', 'Error')][string]$Level = 'Info'
    )

    $line = '{0} [{1}] {2}' -f (Get-Date -Format 's'), $Level.ToUpper(), $Message
    switch ($Level) {
        'Warning' { Write-Warning $Message }
        'Error' { Write-Error $Message }
        default { Write-Verbose $Message -Verbose }
    }

    if ($script:LogPath) {
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8
    }
}

function Set-SPkgLogPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $directory = Split-Path -Path $Path -Parent
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -Path $directory -ItemType Directory -Force | Out-Null
    }
    $script:LogPath = $Path
}

#endregion

#region Source inspection

function Get-SPkgMsiProperty {
    <#
    .SYNOPSIS
        Reads a property out of an MSI database without installing it.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Property
    )

    $installer = $null
    $database = $null
    $view = $null
    $record = $null
    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.GetType().InvokeMember(
            'OpenDatabase', 'InvokeMethod', $null, $installer, @($Path, 0))
        $query = "SELECT Value FROM Property WHERE Property = '$Property'"
        $view = $database.GetType().InvokeMember(
            'OpenView', 'InvokeMethod', $null, $database, @($query))
        $view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null) | Out-Null
        $record = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
        if ($null -eq $record) { return $null }
        return $record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, @(1))
    }
    catch {
        Write-SPkgLog -Message "Unable to read MSI property '$Property' from '$Path': $($_.Exception.Message)" -Level Warning
        return $null
    }
    finally {
        foreach ($comObject in @($record, $view, $database, $installer)) {
            if ($comObject) {
                [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($comObject)
            }
        }
    }
}

function Get-SPkgInstaller {
    <#
    .SYNOPSIS
        Finds the primary installer inside a package source folder.
    .DESCRIPTION
        MSI files win over EXE files. When several candidates exist the largest
        file is used, which in practice is the real payload rather than a helper.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SourcePath)

    $files = Get-ChildItem -LiteralPath $SourcePath -File -Recurse -ErrorAction Stop |
        Where-Object { $_.Extension -in '.msi', '.exe' }

    if (-not $files) { return $null }

    $msi = $files | Where-Object Extension -EQ '.msi' | Sort-Object Length -Descending | Select-Object -First 1
    if ($msi) {
        return [pscustomobject]@{
            Path        = $msi.FullName
            FileName    = $msi.Name
            Type        = 'MSI'
            ProductCode = Get-SPkgMsiProperty -Path $msi.FullName -Property 'ProductCode'
            ProductName = Get-SPkgMsiProperty -Path $msi.FullName -Property 'ProductName'
            Version     = Get-SPkgMsiProperty -Path $msi.FullName -Property 'ProductVersion'
            Publisher   = Get-SPkgMsiProperty -Path $msi.FullName -Property 'Manufacturer'
        }
    }

    $exe = $files | Sort-Object Length -Descending | Select-Object -First 1
    $info = $exe.VersionInfo
    return [pscustomobject]@{
        Path        = $exe.FullName
        FileName    = $exe.Name
        Type        = 'EXE'
        ProductCode = $null
        ProductName = $info.ProductName
        Version     = $info.ProductVersion
        Publisher   = $info.CompanyName
    }
}

function Get-SPkgSourceMetadata {
    <#
    .SYNOPSIS
        Derives package metadata from a package source path.
    .DESCRIPTION
        The source share follows the convention
        \\<server>\Package_Source\Applications\<Company>\<Product> <Version>
        so company, product and version are read from the folder names first and
        only fall back to installer metadata when the convention is not followed.
    .EXAMPLE
        Get-SPkgSourceMetadata -SourcePath '\\srv\Package_Source\Applications\Tim Kosse\FileZilla 2.12.1.0'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [string]$PackageNamePrefix = 'PKG'
    )

    if (-not (Test-Path -LiteralPath $SourcePath)) {
        throw "Source path '$SourcePath' was not found."
    }

    $leaf = Split-Path -Path $SourcePath.TrimEnd('\') -Leaf
    $company = Split-Path -Path (Split-Path -Path $SourcePath.TrimEnd('\') -Parent) -Leaf

    $product = $leaf
    $version = $null
    if ($leaf -match '^(?<product>.+?)[ _-]+(?<version>\d+(\.\d+){1,3})$') {
        $product = $Matches['product'].Trim()
        $version = $Matches['version']
    }

    $installer = Get-SPkgInstaller -SourcePath $SourcePath
    if ($installer) {
        if (-not $version -and $installer.Version) { $version = $installer.Version }
        if (-not $product -and $installer.ProductName) { $product = $installer.ProductName }
        if (-not $company -and $installer.Publisher) { $company = $installer.Publisher }
    }

    $packageName = (@($PackageNamePrefix, $company, $product, $version) |
        Where-Object { $_ }) -join ' '

    [pscustomobject]@{
        SourcePath  = $SourcePath
        PackageName = $packageName
        Company     = $company
        Product     = $product
        Version     = $version
        Installer   = $installer
    }
}

#endregion

#region Script generation

# Silent switches per installer engine. An engine that is not in here has no
# known-good silent switch, so the operator has to supply one: a package that
# might show a dialog is useless on a server with nobody logged on.
$script:SilentArgumentTable = [ordered]@{
    'Inno Setup'    = @{ Signature = 'Inno Setup'; Arguments = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' }
    'NSIS'          = @{ Signature = 'Nullsoft\.NSIS'; Arguments = '/S' }
    'InstallShield' = @{ Signature = 'InstallShield'; Arguments = '/s /v"/qn"' }
    'WiX Burn'      = @{ Signature = 'wixburn|WixBundle'; Arguments = '/quiet /norestart' }
    'InstallAware'  = @{ Signature = 'InstallAware'; Arguments = '/s' }
    'MSI wrapper'   = @{ Signature = 'Advanced Installer'; Arguments = '/exenoui /qn' }
}

function Get-SPkgInstallerEngine {
    <#
    .SYNOPSIS
        Identifies the engine that built an EXE installer, or 'Unknown'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $text = [System.Text.Encoding]::ASCII.GetString($bytes)

    foreach ($engine in $script:SilentArgumentTable.Keys) {
        if ($text -match $script:SilentArgumentTable[$engine].Signature) { return $engine }
    }
    'Unknown'
}

function Get-SPkgSilentArgument {
    <#
    .SYNOPSIS
        Silent switch for a non-MSI installer, or $null when the engine is unknown.
    .DESCRIPTION
        Returns nothing for an unrecognised installer rather than guessing: a
        wrong switch is usually treated as an unknown argument and the installer
        falls back to its interactive UI, which on a server means a deployment
        that hangs until it times out.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)

    $engine = Get-SPkgInstallerEngine -Path $Path
    if ($engine -eq 'Unknown') { return $null }
    $script:SilentArgumentTable[$engine].Arguments
}

function Resolve-SPkgSilentArgument {
    <#
    .SYNOPSIS
        Works out the silent switches for an installer and where they came from.
    #>
    [CmdletBinding()]
    param(
        [pscustomobject]$Installer,
        [string]$SilentArguments
    )

    if (-not $Installer) {
        return [pscustomobject]@{ Arguments = $null; Engine = $null; Source = 'None' }
    }

    if ($Installer.Type -eq 'MSI') {
        $engine = 'Windows Installer'
        $detected = '/qn /norestart'
    }
    else {
        $engine = Get-SPkgInstallerEngine -Path $Installer.Path
        $detected = Get-SPkgSilentArgument -Path $Installer.Path
    }

    if ($SilentArguments) {
        return [pscustomobject]@{
            Arguments = $SilentArguments
            Engine    = $engine
            Source    = if ($SilentArguments -eq $detected) { 'Detected' } else { 'Override' }
        }
    }

    [pscustomobject]@{
        Arguments = $detected
        Engine    = $engine
        Source    = if ($detected) { 'Detected' } else { 'Unknown' }
    }
}

function Resolve-SPkgSourceRelativePath {
    <#
    .SYNOPSIS
        Rewrites a path inside the source folder as %SourceRoot%\..., or $null when it is missing.
    .DESCRIPTION
        A response file or transform travels with the package content, so the
        generated script has to find it wherever the client cached that content
        rather than at the path it had on the packaging machine.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$Path
    )

    $candidate = if ([System.IO.Path]::IsPathRooted($Path)) { $Path } else { Join-Path $SourcePath $Path }
    if (-not (Test-Path -LiteralPath $candidate)) { return $null }

    $full = (Resolve-Path -LiteralPath $candidate).Path
    $root = $SourcePath.TrimEnd('\', '/')
    if ($full.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
        return '%SourceRoot%' + $full.Substring($root.Length)
    }
    $full
}

function Resolve-SPkgInstallArgument {
    <#
    .SYNOPSIS
        Builds the install and uninstall command lines, and the reasons they cannot be built.
    .DESCRIPTION
        Shared by the plan and by script generation so that the preview shows the
        arguments that actually end up in the generated scripts, transforms and
        MSI properties included.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [pscustomobject]$Installer,
        [string]$SilentArguments,
        [string]$UninstallArguments,
        [string]$Transform,
        [hashtable]$MsiProperty
    )

    $blockers = [System.Collections.Generic.List[string]]::new()
    $silent = Resolve-SPkgSilentArgument -Installer $Installer -SilentArguments $SilentArguments
    $arguments = ConvertTo-SPkgSourceRootToken -Arguments $silent.Arguments

    if ($Installer -and -not $arguments) {
        $blockers.Add("The installer engine behind '$($Installer.FileName)' was not recognised, so the " +
            'silent switches have to be supplied before this can be packaged.')
    }

    if ($Transform -or $MsiProperty) {
        if ($Installer -and $Installer.Type -ne 'MSI') {
            $blockers.Add('Transforms and MSI properties only apply to an MSI; pass the equivalent ' +
                'switches for this installer through -SilentArguments instead.')
        }
        else {
            $extras = [System.Collections.Generic.List[string]]::new()
            if ($Transform) {
                $resolved = Resolve-SPkgSourceRelativePath -SourcePath $SourcePath -Path $Transform
                if ($resolved) {
                    $extras.Add("TRANSFORMS=`"$resolved`"")
                }
                else {
                    $blockers.Add("The transform '$Transform' was not found; it has to sit inside the " +
                        'source folder so that it travels with the package content.')
                }
            }
            foreach ($name in @(if ($MsiProperty) { $MsiProperty.Keys | Sort-Object })) {
                # Only public properties survive the command line, and those are uppercase.
                if ($name -cnotmatch '^[A-Z][A-Z0-9_.]*$') {
                    $blockers.Add("'$name' is not a public MSI property name; those are uppercase.")
                    continue
                }
                $extras.Add("$name=`"$($MsiProperty[$name])`"")
            }
            if ($extras) { $arguments = "$arguments $($extras -join ' ')".Trim() }
        }
    }

    $uninstall = if ($UninstallArguments) {
        ConvertTo-SPkgSourceRootToken -Arguments $UninstallArguments
    }
    else {
        ConvertTo-SPkgSourceRootToken -Arguments $silent.Arguments
    }

    [pscustomobject]@{
        Arguments          = $arguments
        UninstallArguments = $uninstall
        Engine             = $silent.Engine
        Source             = $silent.Source
        Blockers           = @($blockers)
    }
}

function ConvertTo-SPkgSourceRootToken {
    <#
    .SYNOPSIS
        Normalises the operator facing {{SourceRoot}} to the %SourceRoot% the scripts expand.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Arguments)

    if (-not $Arguments) { return $null }
    $Arguments.Replace('{{SourceRoot}}', '%SourceRoot%')
}

function New-SPkgPackageScript {
    <#
    .SYNOPSIS
        Writes Install.ps1, Uninstall.ps1 and (optionally) Upgrade.ps1 into the source folder.
    .DESCRIPTION
        The generated scripts are what the SCCM program command lines call, so
        they are self-contained: they resolve their own folder, log to
        C:\Windows\Logs\ServerPackaging and return the installer exit code untouched so
        that 3010 still surfaces as a soft reboot in SCCM.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][pscustomobject]$Metadata,
        [string]$SilentArguments,
        [string]$UninstallArguments,
        [string]$Transform,
        [hashtable]$MsiProperty,
        [switch]$IncludeUpgrade,
        [switch]$Force
    )

    $installer = $Metadata.Installer
    if (-not $installer) {
        throw "No .msi or .exe installer was found under '$($Metadata.SourcePath)'."
    }

    $relativePath = $installer.Path.Substring($Metadata.SourcePath.TrimEnd('\').Length).TrimStart('\')
    $resolved = Resolve-SPkgInstallArgument -SourcePath $Metadata.SourcePath -Installer $installer `
        -SilentArguments $SilentArguments -UninstallArguments $UninstallArguments `
        -Transform $Transform -MsiProperty $MsiProperty
    if ($resolved.Blockers) {
        throw "These scripts cannot be generated: $($resolved.Blockers -join ' ')"
    }

    $tokens = @{
        '{{PackageName}}'        = $Metadata.PackageName
        '{{Company}}'            = [string]$Metadata.Company
        '{{Product}}'            = [string]$Metadata.Product
        '{{Version}}'            = [string]$Metadata.Version
        '{{InstallerType}}'      = $installer.Type
        '{{InstallerFile}}'      = $relativePath
        '{{ProductCode}}'        = [string]$installer.ProductCode
        # The scripts hold the arguments in single quoted literals.
        '{{SilentArguments}}'    = $resolved.Arguments.Replace("'", "''")
        '{{UninstallArguments}}' = $resolved.UninstallArguments.Replace("'", "''")
        '{{GeneratedOn}}'        = (Get-Date -Format 'u')
    }

    $templates = [ordered]@{
        'Install.ps1'   = 'Install.ps1.template'
        'Uninstall.ps1' = 'Uninstall.ps1.template'
    }
    if ($IncludeUpgrade) { $templates['Upgrade.ps1'] = 'Upgrade.ps1.template' }

    # Existing scripts are still emitted so that the caller creates a program for
    # every expected script, not only the ones written on this run.
    foreach ($name in $templates.Keys) {
        $destination = Join-Path $Metadata.SourcePath $name
        if ((Test-Path -LiteralPath $destination) -and -not $Force) {
            Write-SPkgLog -Message "Keeping the existing '$destination'. Use -Force to overwrite." -Level Warning
            $destination
            continue
        }

        $content = Get-Content -LiteralPath (Join-Path $script:TemplateRoot $templates[$name]) -Raw
        foreach ($token in $tokens.Keys) {
            $content = $content.Replace($token, $tokens[$token])
        }

        if ($PSCmdlet.ShouldProcess($destination, 'Write package script')) {
            Set-Content -LiteralPath $destination -Value $content -Encoding UTF8
            Write-SPkgLog -Message "Wrote $destination"
        }
        $destination
    }
}

#endregion

#region Preview

function Get-SPkgPackagePlan {
    <#
    .SYNOPSIS
        Works out exactly what New-SPkgPackage would create, without creating anything.
    .DESCRIPTION
        Returns the derived metadata, the detected installer, the scripts that
        would be written (and whether an existing one would be kept) and the
        program command lines, so the operator can check the whole package
        before it lands in the site.
    .EXAMPLE
        Get-SPkgPackagePlan -SourcePath '\\srv\Package_Source\Applications\Tim Kosse\FileZilla 2.12.1.0' |
            Format-SPkgPackagePlan
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [string]$PackageName,
        [string]$Company,
        [string]$Product,
        [string]$Version,
        [string]$DistributionPointGroupName,
        [string]$SilentArguments,
        [string]$UninstallArguments,
        [string]$Transform,
        [hashtable]$MsiProperty,
        [switch]$IncludeUpgrade,
        [switch]$Force,
        [string]$SiteCode,
        [ValidateNotNullOrEmpty()][string]$ClientShell = 'powershell.exe',
        [switch]$SkipSiteCheck
    )

    $metadata = Get-SPkgSourceMetadata -SourcePath $SourcePath
    if ($PackageName) { $metadata.PackageName = $PackageName }
    if ($Company) { $metadata.Company = $Company }
    if ($Product) { $metadata.Product = $Product }
    if ($Version) { $metadata.Version = $Version }

    $warnings = [System.Collections.Generic.List[string]]::new()
    # Blockers are the reasons New-SPkgPackage would refuse to create anything,
    # as opposed to warnings, which are worth reading but not fatal.
    $blockers = [System.Collections.Generic.List[string]]::new()
    $installer = $metadata.Installer
    if (-not $installer) {
        $blockers.Add("No .msi or .exe installer was found under '$($metadata.SourcePath)'.")
    }
    if (-not $metadata.Version) {
        $warnings.Add('No version could be derived from the folder name or the installer.')
    }
    if ($metadata.SourcePath -notmatch '^\\\\') {
        $warnings.Add('The source path is not a UNC path; the site server will not be able to reach it.')
    }

    $silent = Resolve-SPkgInstallArgument -SourcePath $metadata.SourcePath -Installer $installer `
        -SilentArguments $SilentArguments -UninstallArguments $UninstallArguments `
        -Transform $Transform -MsiProperty $MsiProperty
    foreach ($blocker in $silent.Blockers) { $blockers.Add($blocker) }

    $scriptNames = [System.Collections.Generic.List[string]]::new()
    $scriptNames.Add('Install.ps1')
    $scriptNames.Add('Uninstall.ps1')
    if ($IncludeUpgrade) { $scriptNames.Add('Upgrade.ps1') }

    $scripts = foreach ($name in $scriptNames) {
        $destination = Join-Path $metadata.SourcePath $name
        $exists = Test-Path -LiteralPath $destination
        [pscustomobject]@{
            Name   = $name
            Path   = $destination
            Exists = $exists
            Action = if (-not $exists) { 'Create' } elseif ($Force) { 'Overwrite' } else { 'Keep existing' }
        }
    }
    if ($scripts | Where-Object { $_.Action -eq 'Keep existing' }) {
        $warnings.Add('Some scripts already exist and will be reused as-is; pass -Force to regenerate them.')
    }

    $programs = foreach ($script in $scripts) {
        $action = [System.IO.Path]::GetFileNameWithoutExtension($script.Name)
        [pscustomobject]@{
            ScriptName  = $script.Name
            Name        = "$action $($metadata.Product) $($metadata.Version)"
            CommandLine = "$ClientShell -ExecutionPolicy Bypass -NoProfile -WindowStyle Hidden -File `".\$($script.Name)`""
        }
    }

    $existingPackage = $null
    if (-not $SkipSiteCheck) {
        $location = Get-Location
        try {
            Connect-SPkgConfigMgr -SiteCode $SiteCode | Out-Null
            $existingPackage = Get-CMPackage -Name $metadata.PackageName -Fast -ErrorAction SilentlyContinue
            if ($existingPackage) {
                $warnings.Add("A package named '$($metadata.PackageName)' already exists ($($existingPackage.PackageID)); creation will fail.")
            }
        }
        catch {
            $warnings.Add("Could not check the site for an existing package: $($_.Exception.Message)")
        }
        finally {
            Set-Location $location
        }
    }

    [pscustomobject]@{
        PackageName                = $metadata.PackageName
        SourcePath                 = $metadata.SourcePath
        Company                    = $metadata.Company
        Product                    = $metadata.Product
        Version                    = $metadata.Version
        Installer                  = $installer
        InstallerEngine            = $silent.Engine
        SilentArguments            = $silent.Arguments
        SilentArgumentSource       = $silent.Source
        UninstallArguments         = $silent.UninstallArguments
        Scripts                    = @($scripts)
        Programs                   = @($programs)
        DistributionPointGroupName = $DistributionPointGroupName
        ExistingPackage            = $existingPackage
        Warnings                   = @($warnings)
        Blockers                   = @($blockers)
        Metadata                   = $metadata
    }
}

function Format-SPkgPackagePlan {
    <#
    .SYNOPSIS
        Renders a package plan as readable text for the preview pane or console.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory, ValueFromPipeline)][pscustomobject]$Plan)

    process {
        $lines = [System.Collections.Generic.List[string]]::new()
        $lines.Add('PACKAGE')
        $lines.Add("  Name       : $($Plan.PackageName)")
        $lines.Add("  Manufacturer: $($Plan.Company)")
        $lines.Add("  Version    : $($Plan.Version)")
        $lines.Add("  Source     : $($Plan.SourcePath)")
        $lines.Add('')

        $lines.Add('INSTALLER')
        if ($Plan.Installer) {
            $lines.Add("  $($Plan.Installer.Type) $($Plan.Installer.FileName) ($($Plan.InstallerEngine))")
            if ($Plan.Installer.ProductCode) { $lines.Add("  ProductCode: $($Plan.Installer.ProductCode)") }
            $lines.Add("  Install silently with  : $(if ($Plan.SilentArguments) { "$($Plan.SilentArguments)  [$($Plan.SilentArgumentSource)]" } else { 'UNKNOWN - supply the silent switches' })")
            $lines.Add("  Uninstall silently with: $($Plan.UninstallArguments)")
        }
        else {
            $lines.Add('  None detected.')
        }
        $lines.Add('')

        $lines.Add('SCRIPTS')
        foreach ($script in $Plan.Scripts) {
            $lines.Add("  [$($script.Action)] $($script.Path)")
        }
        $lines.Add('')

        $lines.Add('PROGRAMS')
        foreach ($program in $Plan.Programs) {
            $lines.Add("  $($program.Name)")
            $lines.Add("    $($program.CommandLine)")
        }
        $lines.Add('')

        $lines.Add('DISTRIBUTION')
        $lines.Add("  $(if ($Plan.DistributionPointGroupName) { $Plan.DistributionPointGroupName } else { 'None - content will not be distributed.' })")
        $lines.Add('  No deployment to a collection is created.')

        if ($Plan.Blockers) {
            $lines.Add('')
            $lines.Add('BLOCKERS - nothing will be created until these are resolved')
            foreach ($blocker in $Plan.Blockers) { $lines.Add("  X $blocker") }
        }

        if ($Plan.Warnings) {
            $lines.Add('')
            $lines.Add('WARNINGS')
            foreach ($warning in $Plan.Warnings) { $lines.Add("  ! $warning") }
        }

        $lines -join [Environment]::NewLine
    }
}

#endregion

#region ConfigMgr

function Connect-SPkgConfigMgr {
    <#
    .SYNOPSIS
        Imports the ConfigurationManager module and switches to the site drive.
    .DESCRIPTION
        The cmdlet library supports PowerShell 7 from ConfigMgr 2010 onwards, but
        some builds still declare the module as Desktop edition only, so the
        import falls back to -SkipEditionCheck.
    #>
    [CmdletBinding()]
    param([string]$SiteCode, [string]$SiteServer = $env:COMPUTERNAME)

    if (-not (Get-Module -Name ConfigurationManager)) {
        if (-not $env:SMS_ADMIN_UI_PATH) {
            throw 'SMS_ADMIN_UI_PATH is not set; the ConfigMgr console does not appear to be installed.'
        }
        $modulePath = Join-Path (Split-Path $env:SMS_ADMIN_UI_PATH -Parent) 'ConfigurationManager.psd1'
        if (-not (Test-Path -LiteralPath $modulePath)) {
            throw 'The ConfigMgr console (and its PowerShell module) is not installed on this machine.'
        }
        try {
            Import-Module $modulePath -ErrorAction Stop
        }
        catch {
            Write-SPkgLog -Message "Retrying the ConfigurationManager import with -SkipEditionCheck: $($_.Exception.Message)" -Level Warning
            Import-Module $modulePath -SkipEditionCheck -ErrorAction Stop
        }
    }

    if (-not $SiteCode) {
        $SiteCode = (Get-PSDrive -PSProvider CMSite | Select-Object -First 1).Name
    }
    if (-not $SiteCode) {
        throw 'No ConfigMgr site drive is available; pass -SiteCode explicitly.'
    }

    if (-not (Get-PSDrive -Name $SiteCode -ErrorAction SilentlyContinue)) {
        New-PSDrive -Name $SiteCode -PSProvider CMSite -Root $SiteServer -Scope Script | Out-Null
    }

    Set-Location "$($SiteCode):\"
    $SiteCode
}

function Get-SPkgDistributionPointGroup {
    [CmdletBinding()]
    param([string]$SiteCode)

    $location = Get-Location
    try {
        Connect-SPkgConfigMgr -SiteCode $SiteCode | Out-Null
        Get-CMDistributionPointGroup | Select-Object -ExpandProperty Name | Sort-Object
    }
    catch {
        Write-SPkgLog -Message "Unable to enumerate distribution point groups: $($_.Exception.Message)" -Level Warning
        @()
    }
    finally {
        Set-Location $location
    }
}

function New-SPkgPackage {
    <#
    .SYNOPSIS
        Creates an SCCM package (packaging mode) with install/uninstall/upgrade programs.
    .DESCRIPTION
        Generates the deployment scripts in the source folder, creates the
        package and one standard program per script, then distributes the
        content to the requested distribution point group.
    .EXAMPLE
        New-SPkgPackage -SourcePath '\\srv\Package_Source\Applications\Tim Kosse\FileZilla 2.12.1.0' `
                       -DistributionPointGroupName 'All Mangalore DPs' -IncludeUpgrade
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [string]$PackageName,
        [string]$Company,
        [string]$Product,
        [string]$Version,
        [string]$DistributionPointGroupName,
        [string]$SilentArguments,
        [string]$UninstallArguments,
        [string]$Transform,
        [hashtable]$MsiProperty,
        [switch]$IncludeUpgrade,
        [switch]$Force,
        [string]$SiteCode,
        [ValidateNotNullOrEmpty()][string]$ClientShell = 'powershell.exe'
    )

    # The plan has already folded any transform and MSI properties into its
    # arguments, so the script generation below takes those and not the raw ones.
    $plan = Get-SPkgPackagePlan -SourcePath $SourcePath -PackageName $PackageName -Company $Company `
        -Product $Product -Version $Version -DistributionPointGroupName $DistributionPointGroupName `
        -SilentArguments $SilentArguments -UninstallArguments $UninstallArguments `
        -Transform $Transform -MsiProperty $MsiProperty `
        -IncludeUpgrade:$IncludeUpgrade -Force:$Force -ClientShell $ClientShell -SkipSiteCheck
    $metadata = $plan.Metadata

    if ($plan.Blockers) {
        throw "This package cannot be created: $($plan.Blockers -join ' ')"
    }

    Set-SPkgLogPath -Path (Join-Path $env:TEMP ('SCCMServerPackaging-{0}.log' -f (Get-Date -Format 'yyyyMMdd')))

    $scripts = New-SPkgPackageScript -Metadata $metadata -SilentArguments $plan.SilentArguments `
        -UninstallArguments $plan.UninstallArguments -IncludeUpgrade:$IncludeUpgrade -Force:$Force

    $location = Get-Location
    try {
        Connect-SPkgConfigMgr -SiteCode $SiteCode | Out-Null

        if (Get-CMPackage -Name $metadata.PackageName -Fast -ErrorAction SilentlyContinue) {
            throw "A package named '$($metadata.PackageName)' already exists."
        }

        if (-not $PSCmdlet.ShouldProcess($metadata.PackageName, 'Create ConfigMgr package')) { return }

        $package = New-CMPackage -Name $metadata.PackageName `
            -Manufacturer $metadata.Company `
            -Version $metadata.Version `
            -Path $metadata.SourcePath `
            -Description "Created by Server Packaging Tool on $(Get-Date -Format 'u')"

        Write-SPkgLog -Message "Created package $($package.PackageID) - $($metadata.PackageName)"

        foreach ($script in $scripts) {
            $scriptName = Split-Path -Path $script -Leaf
            $program = $plan.Programs | Where-Object ScriptName -EQ $scriptName | Select-Object -First 1
            if (-not $program) { continue }
            New-CMProgram -PackageId $package.PackageID `
                -StandardProgramName $program.Name `
                -CommandLine $program.CommandLine `
                -RunType Hidden `
                -ProgramRunType WhetherOrNotUserIsLoggedOn `
                -RunMode RunWithAdministrativeRights `
                -DriveMode RunWithUnc | Out-Null
            Write-SPkgLog -Message "Created program '$($program.Name)' for $($package.PackageID)"
        }

        if ($DistributionPointGroupName) {
            Start-CMContentDistribution -PackageId $package.PackageID `
                -DistributionPointGroupName $DistributionPointGroupName
            Write-SPkgLog -Message "Distributed $($package.PackageID) to '$DistributionPointGroupName'"
        }

        [pscustomobject]@{
            PackageID   = $package.PackageID
            PackageName = $metadata.PackageName
            SourcePath  = $metadata.SourcePath
            Scripts     = $scripts
        }
    }
    finally {
        Set-Location $location
    }
}

#endregion

#region GUI

function Show-SPkgPackageTool {
    <#
    .SYNOPSIS
        Shows the Server Packaging Tool window.
    .DESCRIPTION
        The operator picks (or types) the package source path; company, product,
        version and package name are populated from it and stay editable.

        WinForms needs a single threaded apartment. pwsh.exe starts in MTA, so
        the window is created on a dedicated STA thread when the current one is
        not already STA.
    #>
    [CmdletBinding()]
    param([string]$SiteCode)

    if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
        Write-SPkgLog -Message 'Current runspace is MTA; showing the window on a dedicated STA thread.'
        Show-SPkgPackageToolSta -SiteCode $SiteCode
        return
    }

    $form = New-Object System.Windows.Forms.Form -Property @{
        Text            = 'Server Packaging Tool'
        ClientSize      = New-Object System.Drawing.Size(460, 762)
        StartPosition   = 'CenterScreen'
        FormBorderStyle = 'FixedDialog'
        MaximizeBox     = $false
        Font            = New-Object System.Drawing.Font('Segoe UI', 9)
    }

    $y = 15
    $controls = @{}
    foreach ($field in 'Source Path', 'Package Name', 'Company', 'Product', 'Version', 'Silent Switches') {
        $label = New-Object System.Windows.Forms.Label -Property @{
            Text     = "$($field):"
            Location = New-Object System.Drawing.Point(15, $y)
            AutoSize = $true
        }
        $textBoxWidth = if ($field -eq 'Source Path') { 340 } else { 425 }
        $textBox = New-Object System.Windows.Forms.TextBox -Property @{
            Location = New-Object System.Drawing.Point(15, ($y + 20))
            Size     = New-Object System.Drawing.Size($textBoxWidth, 24)
        }
        $form.Controls.AddRange(@($label, $textBox))
        $controls[$field] = $textBox
        $y += 62
    }

    $browse = New-Object System.Windows.Forms.Button -Property @{
        Text     = '...'
        Location = New-Object System.Drawing.Point(365, 33)
        Size     = New-Object System.Drawing.Size(75, 25)
    }
    $form.Controls.Add($browse)

    $groupLabel = New-Object System.Windows.Forms.Label -Property @{
        Text     = 'Distribution Point Group:'
        Location = New-Object System.Drawing.Point(15, $y)
        AutoSize = $true
    }
    $groupBox = New-Object System.Windows.Forms.ComboBox -Property @{
        Location      = New-Object System.Drawing.Point(15, ($y + 20))
        Size          = New-Object System.Drawing.Size(425, 24)
        DropDownStyle = 'DropDown'
    }
    $y += 62

    $upgradeCheck = New-Object System.Windows.Forms.CheckBox -Property @{
        Text     = 'Create upgrade script and program'
        Location = New-Object System.Drawing.Point(15, $y)
        AutoSize = $true
    }
    $y += 30

    $preview = New-Object System.Windows.Forms.Button -Property @{
        Text     = 'Refresh Preview'
        Location = New-Object System.Drawing.Point(15, $y)
        Size     = New-Object System.Drawing.Size(205, 32)
    }
    $create = New-Object System.Windows.Forms.Button -Property @{
        Text     = 'Create Package'
        Location = New-Object System.Drawing.Point(235, $y)
        Size     = New-Object System.Drawing.Size(205, 32)
    }
    $y += 40

    $status = New-Object System.Windows.Forms.Label -Property @{
        Location  = New-Object System.Drawing.Point(15, $y)
        Size      = New-Object System.Drawing.Size(425, 40)
        ForeColor = [System.Drawing.Color]::DimGray
    }
    $y += 45

    $previewLabel = New-Object System.Windows.Forms.Label -Property @{
        Text     = 'Preview (nothing is created until you click Create Package):'
        Location = New-Object System.Drawing.Point(15, $y)
        AutoSize = $true
    }
    $previewBox = New-Object System.Windows.Forms.TextBox -Property @{
        Location   = New-Object System.Drawing.Point(15, ($y + 20))
        Size       = New-Object System.Drawing.Size(425, 155)
        Multiline  = $true
        ReadOnly   = $true
        WordWrap   = $false
        ScrollBars = 'Both'
        BackColor  = [System.Drawing.Color]::White
        Font       = New-Object System.Drawing.Font('Consolas', 8.5)
    }

    $form.Controls.AddRange(@($groupLabel, $groupBox, $upgradeCheck, $preview, $create, $status,
            $previewLabel, $previewBox))

    $currentPlan = [ref]$null

    $refreshPreview = {
        $sourcePath = $controls['Source Path'].Text.Trim()
        if (-not $sourcePath) { return }
        $status.ForeColor = [System.Drawing.Color]::DimGray
        try {
            $plan = Get-SPkgPackagePlan -SourcePath $sourcePath `
                -PackageName $controls['Package Name'].Text.Trim() `
                -Company $controls['Company'].Text.Trim() `
                -Product $controls['Product'].Text.Trim() `
                -Version $controls['Version'].Text.Trim() `
                -SilentArguments $controls['Silent Switches'].Text.Trim() `
                -DistributionPointGroupName $groupBox.Text.Trim() `
                -IncludeUpgrade:$upgradeCheck.Checked `
                -SiteCode $SiteCode
            $currentPlan.Value = $plan
            if (-not $controls['Silent Switches'].Text.Trim() -and $plan.SilentArguments) {
                $controls['Silent Switches'].Text = $plan.SilentArguments
            }
            $previewBox.Text = Format-SPkgPackagePlan -Plan $plan
            # A package that could show UI must not be creatable, so the button
            # follows the plan rather than the operator's optimism.
            $create.Enabled = -not $plan.Blockers
            if ($plan.Blockers) {
                $status.ForeColor = [System.Drawing.Color]::Firebrick
                $status.Text = $plan.Blockers[0]
            }
            elseif ($plan.Warnings) {
                $status.ForeColor = [System.Drawing.Color]::DarkOrange
                $status.Text = "Preview ready with $($plan.Warnings.Count) warning(s)."
            }
            else {
                $status.Text = 'Preview ready.'
            }
        }
        catch {
            $currentPlan.Value = $null
            $previewBox.Text = ''
            $create.Enabled = $false
            $status.ForeColor = [System.Drawing.Color]::Firebrick
            $status.Text = $_.Exception.Message
        }
    }

    $populate = {
        $sourcePath = $controls['Source Path'].Text.Trim()
        if (-not $sourcePath) { return }
        try {
            $metadata = Get-SPkgSourceMetadata -SourcePath $sourcePath
            $controls['Package Name'].Text = $metadata.PackageName
            $controls['Company'].Text = $metadata.Company
            $controls['Product'].Text = $metadata.Product
            $controls['Version'].Text = $metadata.Version
            $controls['Silent Switches'].Text = [string](Resolve-SPkgSilentArgument -Installer $metadata.Installer).Arguments
            $status.Text = if ($metadata.Installer) {
                "Detected $($metadata.Installer.Type) installer: $($metadata.Installer.FileName)"
            }
            else {
                'No .msi or .exe installer found in the source folder.'
            }
            & $refreshPreview
        }
        catch {
            $status.Text = $_.Exception.Message
        }
    }

    $browse.Add_Click({
            $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
            $dialog.Description = 'Select the package source folder'
            if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                $controls['Source Path'].Text = $dialog.SelectedPath
                & $populate
            }
        })
    $controls['Source Path'].Add_Leave($populate)
    foreach ($field in 'Package Name', 'Company', 'Product', 'Version', 'Silent Switches') {
        $controls[$field].Add_Leave($refreshPreview)
    }
    $preview.Add_Click($refreshPreview)
    $upgradeCheck.Add_CheckedChanged($refreshPreview)
    $groupBox.Add_SelectedIndexChanged($refreshPreview)
    $groupBox.Add_Leave($refreshPreview)

    $create.Add_Click({
            # Rebuilt unconditionally so the confirmed plan reflects the current
            # field values rather than the last previewed ones.
            & $refreshPreview
            if (-not $currentPlan.Value -or $currentPlan.Value.Blockers) { return }

            $confirmation = [System.Windows.Forms.MessageBox]::Show(
                (Format-SPkgPackagePlan -Plan $currentPlan.Value),
                'Create this package?',
                [System.Windows.Forms.MessageBoxButtons]::OKCancel,
                [System.Windows.Forms.MessageBoxIcon]::Question)
            if ($confirmation -ne [System.Windows.Forms.DialogResult]::OK) {
                $status.Text = 'Cancelled.'
                return
            }

            $status.ForeColor = [System.Drawing.Color]::DimGray
            $status.Text = 'Creating package...'
            $form.Refresh()
            try {
                $result = New-SPkgPackage -SourcePath $controls['Source Path'].Text.Trim() `
                    -PackageName $controls['Package Name'].Text.Trim() `
                    -Company $controls['Company'].Text.Trim() `
                    -Product $controls['Product'].Text.Trim() `
                    -Version $controls['Version'].Text.Trim() `
                    -SilentArguments $controls['Silent Switches'].Text.Trim() `
                    -DistributionPointGroupName $groupBox.Text.Trim() `
                    -IncludeUpgrade:$upgradeCheck.Checked `
                    -SiteCode $SiteCode
                $status.Text = "Created $($result.PackageID) - $($result.PackageName)"
            }
            catch {
                $status.ForeColor = [System.Drawing.Color]::Firebrick
                $status.Text = $_.Exception.Message
            }
        })

    foreach ($group in Get-SPkgDistributionPointGroup -SiteCode $SiteCode) {
        $groupBox.Items.Add($group) | Out-Null
    }
    if ($groupBox.Items.Count -gt 0) { $groupBox.SelectedIndex = 0 }

    [void]$form.ShowDialog()
    $form.Dispose()
}

function Show-SPkgPackageToolSta {
    <#
    .SYNOPSIS
        Runs Show-SPkgPackageTool in an STA runspace.
    #>
    [CmdletBinding()]
    param([string]$SiteCode)

    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.ApartmentState = [System.Threading.ApartmentState]::STA
    $runspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
    $runspace.Open()

    $shell = [powershell]::Create()
    $shell.Runspace = $runspace
    [void]$shell.AddScript({
            param($ModulePath, $SiteCode)
            Import-Module $ModulePath -Force
            Show-SPkgPackageTool -SiteCode $SiteCode
        }).AddArgument((Join-Path $script:ModuleRoot 'SCCMServerPackaging.psd1')).AddArgument($SiteCode)

    try {
        $shell.Invoke()
        foreach ($record in $shell.Streams.Error) {
            Write-SPkgLog -Message $record.ToString() -Level Warning
        }
    }
    finally {
        $shell.Dispose()
        $runspace.Dispose()
    }
}

#endregion

Export-ModuleMember -Function Show-SPkgPackageTool, New-SPkgPackage, New-SPkgPackageScript,
Get-SPkgPackagePlan, Format-SPkgPackagePlan, Get-SPkgSourceMetadata, Get-SPkgInstaller,
Get-SPkgDistributionPointGroup, Connect-SPkgConfigMgr, Set-SPkgLogPath
