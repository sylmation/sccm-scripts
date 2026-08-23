# sccm-scripts

PowerShell tooling that creates SCCM **packages** (packaging mode, not applications) from a
software source folder, complete with generated install, uninstall and upgrade scripts.

## Layout

| Path | Purpose |
| --- | --- |
| `Start-PackageTool.ps1` | Launcher that imports the module and opens the GUI. |
| `SCCMServerPackaging/SCCMServerPackaging.psm1` | The module: source inspection, script generation, ConfigMgr package creation, WinForms GUI. |
| `SCCMServerPackaging/Templates/` | Templates for the generated `Install.ps1`, `Uninstall.ps1` and `Upgrade.ps1`. |
| `Tests/` | Pester tests for everything that does not need a ConfigMgr site. |
| `Scripts/` | Repository maintenance: version bump and changelog checks used by CI and the release workflow. |
| `CHANGELOG.md` | Notable changes per version. |

## Requirements

- Windows PowerShell 5.1 **or** PowerShell 7 (`pwsh.exe`) on Windows.
- The ConfigMgr console installed on the machine running the tool (provides the
  `ConfigurationManager` module and the `CMSite` provider), version 2010 or later for
  PowerShell 7. From 2103 the module also requires .NET Framework 4.7.2 or later.
- Read/write access to the package source share and rights to create packages in the site.

No modules have to be installed from the gallery: `ConfigurationManager` comes with the console and
is imported from `SMS_ADMIN_UI_PATH`, and WinForms and the Windows Installer COM API are part of
Windows. `Pester` 5.5+ and `PSScriptAnalyzer` 1.21+ are needed only to run the tests.

### PowerShell 7 notes

The ConfigMgr cmdlet library supports PowerShell 7 from version 2010 onwards, and none of the
cmdlets used here are on Microsoft's [unsupported
list](https://learn.microsoft.com/en-us/powershell/sccm/overview?view=sccm-ps#cmdlets-that-dont-support-powershell-version-7)
(which is the `Import-CM*`/`Export-CM*` and reporting service point cmdlets). Two PowerShell 7
differences are handled by the module:

- `pwsh.exe` starts in a multi threaded apartment, and WinForms requires STA, so the GUI is
  created on a dedicated STA runspace when the caller is not already STA.
- Some builds ship `ConfigurationManager.psd1` marked as Desktop edition only, so the import
  retries with `-SkipEditionCheck`.

The program command lines that SCCM runs on clients still use `powershell.exe`, because PowerShell
7 is not present on a stock Windows client. Pass `-ClientShell pwsh.exe` to `New-SPkgPackage` if
your clients do have it.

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
Import-Module .\SCCMServerPackaging\SCCMServerPackaging.psd1

New-SPkgPackage -SourcePath '\\192.168.25.214\Package_Source\Applications\Tim Kosse\FileZilla 2.12.1.0' `
               -DistributionPointGroupName 'All Mangalore DPs' `
               -IncludeUpgrade
```

`Get-SPkgSourceMetadata` (inspect only) and `New-SPkgPackageScript` (generate scripts without
touching the site) are useful for dry runs; `New-SPkgPackage` also supports `-WhatIf`.

## Silent switches

Every package installs without UI — a program that shows a dialog on a server with nobody logged
on just runs until SCCM times it out — so the tool refuses to create a package it cannot install
silently.

MSI packages use `/qn /norestart`. For an EXE the engine is identified from the binary and its
documented switch used:

| Engine | Switches |
| --- | --- |
| Inno Setup | `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART` |
| NSIS | `/S` |
| InstallShield | `/s /v"/qn"` |
| WiX Burn | `/quiet /norestart` |
| InstallAware | `/s` |
| Advanced Installer EXE | `/exenoui /qn` |

An engine that is not in that list is **not** guessed at. The plan reports it as a blocker, the
GUI disables **Create Package**, and `New-SPkgPackage` throws until switches are supplied:

```powershell
New-SPkgPackage -SourcePath '\\srv\Package_Source\Applications\Contoso\Widget 3.1' `
               -SilentArguments '/quiet /norestart' `
               -UninstallArguments '/uninstall /quiet'
```

The GUI has the same thing as an editable **Silent Switches** field, pre-filled with the detected
value. `-UninstallArguments` defaults to the install switches and only matters for EXE installers,
since MSIs are removed by product code.

### Response files and other installation options

When the installer takes a file of answers, put that file in the source folder — it becomes part of
the package content — and point at it with `{{SourceRoot}}`, which the generated script expands to
wherever the client cached the content:

```powershell
-SilentArguments '/VERYSILENT /LOADINF="{{SourceRoot}}\setup.inf"'
```

That works in the GUI's Silent Switches field too. Do not use a plain relative path: it resolves
against the working directory, which is not the script's folder when anyone runs it by hand.

For an MSI, transforms and public properties have their own parameters, so the paths and quoting
are built (and checked) for you:

```powershell
New-SPkgPackage -SourcePath '\\srv\Package_Source\Applications\Contoso\Widget 3.1' `
               -Transform 'custom.mst' `
               -MsiProperty @{ ALLUSERS = '1'; REBOOT = 'ReallySuppress' }
```

The transform has to sit inside the source folder, and property names have to be uppercase — MSI
only honours public properties from the command line. Anything else is a blocker. Both end up
appended to the install command line and visible in the preview; the uninstall command line is
unaffected, since the product is removed by product code.

## Preview

The GUI shows a read-only preview of the whole package — derived metadata, detected installer and
silent switches, which scripts would be written or kept, the exact program command lines, and the
distribution target — and refreshes it whenever the source path, upgrade checkbox or distribution
point group changes. **Create Package** re-shows the same plan for confirmation before anything is
created. Warnings appear for a missing version, a non-UNC source path, existing scripts that will
be reused, and a package name that already exists in the site; a missing installer or unknown
silent switches are reported as blockers instead, which stop creation entirely.

The same plan is available from the console:

```powershell
Get-SPkgPackagePlan -SourcePath '\\192.168.25.214\Package_Source\Applications\Tim Kosse\FileZilla 2.12.1.0' `
                    -DistributionPointGroupName 'All Mangalore DPs' -IncludeUpgrade |
    Format-SPkgPackagePlan
```

Add `-SkipSiteCheck` to skip the duplicate-package lookup when the ConfigMgr console is not
available. `New-SPkgPackage` builds the same plan internally, so the preview is exactly what gets
created rather than a separate rendering of it.

## Tests

```powershell
Install-Module Pester -MinimumVersion 5.5.0 -Scope CurrentUser
Invoke-Pester -Path .\Tests
```

`Tests/SCCMServerPackaging.Tests.ps1` covers the parts that do not need a site: metadata derivation,
installer detection, silent-switch resolution and overrides, script generation (including the
keep-existing, `-Force` and `-WhatIf` behaviour), the package plan with its warnings and blockers,
and that the manifest exports match the module. They build throwaway source folders under the temp
directory, so they run on Linux and macOS as well as Windows.

CI (`.github/workflows/ci.yml`) runs Pester and PSScriptAnalyzer on `windows-latest` under both
Windows PowerShell 5.1 and PowerShell 7; analyzer errors fail the build and warnings are printed.
Everything that talks to the CMSite provider is still only exercisable against a real site.

## Releases

Every pull request describes its change under `## Unreleased` in `CHANGELOG.md`; CI fails the pull
request if that section is empty or if the manifest version and the changelog have drifted apart.

When the pull request lands on `main`, `.github/workflows/release.yml` bumps `ModuleVersion`, turns
the Unreleased entries into a dated version section, commits, tags `v<version>` and publishes a
GitHub release with those entries as the notes. The bump is `patch` unless the pull request carries
a `release:minor` or `release:major` label. Run the workflow by hand (Actions → Release) to choose
the part explicitly, or locally to see the result:

```powershell
.\Scripts\Update-Version.ps1 -Bump minor -WhatIf
```

## What gets created

In the source folder:

- `Install.ps1` – runs the installer with the silent switches above, logs to
  `C:\Windows\Logs\ServerPackaging` and returns the installer's exit code so `3010` still reaches
  SCCM as a soft reboot.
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
