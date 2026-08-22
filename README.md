# sccm-scripts

PowerShell tooling that creates SCCM **packages** (packaging mode, not applications) from a
software source folder, complete with generated install, uninstall and upgrade scripts.

## Layout

| Path | Purpose |
| --- | --- |
| `Start-PackageTool.ps1` | Launcher that imports the module and opens the GUI. |
| `PCXLab.SCCMPackaging/PCXLab.SCCMPackaging.psm1` | The module: source inspection, script generation, ConfigMgr package creation, WinForms GUI. |
| `PCXLab.SCCMPackaging/Templates/` | Templates for the generated `Install.ps1`, `Uninstall.ps1` and `Upgrade.ps1`. |

## Requirements

- Windows PowerShell 5.1 (the ConfigMgr module is not supported on PowerShell 7).
- The ConfigMgr console installed on the machine running the tool (provides the
  `ConfigurationManager` module and the `CMSite` provider).
- Read/write access to the package source share and rights to create packages in the site.

## Usage

```powershell
.\Start-PackageTool.ps1
```

Point the tool at the package source folder. Company, product, version and package name are
derived from the folder structure and stay editable:

```
\\<server>\Package_Source\Applications\<Company>\<Product> <Version>
                                       ^company     ^product ^version
```

`\\192.168.25.214\Package_Source\Applications\Tim Kosse\FileZilla 2.12.1.0` therefore gives the
package name `PKG Tim Kosse FileZilla 2.12.1.0`. When the folder name does not carry a version,
the version and publisher are read from the installer itself (MSI property table, or the file
version resource of an EXE).

Everything the GUI does is also available without it:

```powershell
Import-Module .\PCXLab.SCCMPackaging\PCXLab.SCCMPackaging.psd1

New-PCXPackage -SourcePath '\\192.168.25.214\Package_Source\Applications\Tim Kosse\FileZilla 2.12.1.0' `
               -DistributionPointGroupName 'All Mangalore DPs' `
               -IncludeUpgrade
```

`Get-PCXSourceMetadata` (inspect only) and `New-PCXPackageScript` (generate scripts without
touching the site) are useful for dry runs; `New-PCXPackage` also supports `-WhatIf`.

## What gets created

In the source folder:

- `Install.ps1` – runs the detected installer silently (`/qn /norestart` for MSI, a switch guessed
  from the installer engine for EXE), logs to `C:\Windows\Logs\PCXLab` and returns the installer's
  exit code so `3010` still reaches SCCM as a soft reboot.
- `Uninstall.ps1` – removes the MSI product code, or falls back to the registry uninstall string
  for the matching display name. Exits `0` when nothing is installed.
- `Upgrade.ps1` (optional) – removes older versions then calls `Install.ps1`; exits `0` when an
  equal or newer version is already present.

In ConfigMgr:

- A package pointed at the source folder, with manufacturer and version filled in.
- One standard program per generated script, run hidden, with administrative rights, whether or
  not a user is logged on, using the UNC source (`Install.ps1`, `Uninstall.ps1`, `Upgrade.ps1`).
- Content distribution to the selected distribution point group.

Deployments themselves are intentionally not created — advertise the program to the target
collection once the content has finished distributing.
