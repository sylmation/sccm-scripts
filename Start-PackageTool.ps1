<#
.SYNOPSIS
    Launches the Server Packaging Tool.
.EXAMPLE
    .\Start-PackageTool.ps1
.EXAMPLE
    .\Start-PackageTool.ps1 -SiteCode PS1
#>
[CmdletBinding()]
param([string]$SiteCode)

$modulePath = Join-Path $PSScriptRoot 'SCCMServerPackaging\SCCMServerPackaging.psd1'
Import-Module $modulePath -Force -ErrorAction Stop

Show-SPkgPackageTool -SiteCode $SiteCode
