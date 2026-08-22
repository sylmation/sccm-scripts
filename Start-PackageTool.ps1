<#
.SYNOPSIS
    Launches the PCXLab SCCM Package Tool.
.EXAMPLE
    .\Start-PackageTool.ps1
.EXAMPLE
    .\Start-PackageTool.ps1 -SiteCode PS1
#>
[CmdletBinding()]
param([string]$SiteCode)

$modulePath = Join-Path $PSScriptRoot 'PCXLab.SCCMPackaging\PCXLab.SCCMPackaging.psd1'
Import-Module $modulePath -Force -ErrorAction Stop

Show-PCXPackageTool -SiteCode $SiteCode
