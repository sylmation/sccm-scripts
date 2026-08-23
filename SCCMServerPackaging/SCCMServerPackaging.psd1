@{
    RootModule        = 'SCCMServerPackaging.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = 'e8a2b6c4-1f3d-4a57-9c0b-5d8f2a7b1e64'
    Author            = 'Server Packaging'
    CompanyName       = 'Server Packaging'
    Description       = 'GUI driven creation of SCCM packages (packaging mode) with generated install, uninstall and upgrade scripts. Runs on Windows PowerShell 5.1 and PowerShell 7.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Show-SPkgPackageTool',
        'New-SPkgPackage',
        'New-SPkgPackageScript',
        'Get-SPkgPackagePlan',
        'Format-SPkgPackagePlan',
        'Get-SPkgSourceMetadata',
        'Get-SPkgInstaller',
        'Get-SPkgDistributionPointGroup',
        'Connect-SPkgConfigMgr',
        'Set-SPkgLogPath'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags = @('SCCM', 'ConfigMgr', 'MECM', 'Packaging')
        }
    }
}
