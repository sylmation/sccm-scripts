# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[semantic versioning](https://semver.org/spec/v2.0.0.html).

## Unreleased

## 0.2.0 - 2026-08-23

### Added

- `-SilentArguments` and `-UninstallArguments` on `Get-SPkgPackagePlan`, `New-SPkgPackage` and
  `New-SPkgPackageScript`, and a matching **Silent Switches** field in the GUI, pre-filled with the
  detected value. The plan reports whether the switches were detected or overridden.
- Recognition of WiX Burn, InstallAware and Advanced Installer EXE wrappers on top of Inno Setup,
  NSIS and InstallShield.
- `{{SourceRoot}}` inside the switches, expanded by the generated scripts to their own folder, so a
  response or answer file shipped with the package is found wherever the client cached the content.
- `-Transform` and `-MsiProperty` for MSI packages, which build a checked `TRANSFORMS="..."` and
  `PROPERTY="value"` command line: the transform must live in the source folder and property names
  must be uppercase, or the plan blocks.
- Release automation: merging to `main` bumps `ModuleVersion`, turns the Unreleased entries into a
  dated section, tags `v<version>` and publishes a GitHub release with those notes. The part that
  increases is `patch` unless the pull request carries a `release:minor` or `release:major` label.
- A CI check (`Scripts/Test-Version.ps1`) that fails a pull request whose manifest version and
  changelog disagree, or which adds nothing to the Unreleased section.
- Plan blockers, separate from warnings: reasons creation is refused outright. The GUI disables
  **Create Package** while any are present and `New-SPkgPackage` throws.

### Changed

- An unrecognised installer engine no longer falls back to `/S`. Because these packages must
  install with no UI, an unknown engine is a blocker until the operator supplies the switches — the
  old guess could leave the installer waiting on its own interactive UI on a server.
- A missing installer is now a blocker rather than a warning.

## 0.1.0 - unreleased

First working version of the packaging tool. Nothing has been released before this, so everything
below is new.

### Added

- `SCCMServerPackaging` module and the `Start-PackageTool.ps1` launcher: a WinForms tool that takes
  a package source folder and creates an SCCM package (packaging mode) with one program per
  generated script.
- Metadata derivation from the `\\<server>\Package_Source\Applications\<Company>\<Product> <Version>`
  convention, falling back to the installer's own metadata — the MSI property table, or the version
  resource of an EXE.
- Installer detection that prefers MSI over EXE, and best-effort silent switches for Inno Setup,
  NSIS and InstallShield packages.
- Generated `Install.ps1`, `Uninstall.ps1` and optional `Upgrade.ps1` wrappers that log to
  `C:\Windows\Logs\ServerPackaging` and return the installer's exit code, so `3010` still reaches
  SCCM as a soft reboot.
- Content distribution to a selected distribution point group.
- Package preview: `Get-SPkgPackagePlan` works out the metadata, installer, scripts, program command
  lines, distribution target and warnings without creating anything; `Format-SPkgPackagePlan`
  renders it. The GUI shows it in a live preview pane and confirms it before creating, and
  `New-SPkgPackage` creates programs from the same plan so the two cannot diverge.
- Plan warnings for a missing installer, a missing version, a non-UNC source path, existing scripts
  that would be reused, and a package name that already exists in the site.
- Pester suite under `Tests/` and a GitHub Actions workflow running it plus PSScriptAnalyzer on
  `windows-latest` under both Windows PowerShell 5.1 and PowerShell 7.
- PowerShell 7 support: the GUI is created on a dedicated STA runspace when the caller is MTA, and
  the `ConfigurationManager` import retries with `-SkipEditionCheck` for builds marked as Desktop
  edition only. Client command lines still default to `powershell.exe`; use `-ClientShell pwsh.exe`
  where clients have PowerShell 7.

### Changed

- Renamed the module from `PCXLab.SCCMPackaging` to `SCCMServerPackaging`, the function prefix from
  `PCX` to `SPkg`, and the client log path from `C:\Windows\Logs\PCXLab` to
  `C:\Windows\Logs\ServerPackaging`. **This is a breaking rename**: update any scripts calling
  `Get-PCX*`/`New-PCX*`, and regenerate existing package scripts with `-Force` to move their logging
  to the new path.
- WinForms is now loaded only on Windows and failures are non-fatal, so the non-GUI functions can be
  imported and tested anywhere.

### Fixed

- Logging no longer throws under `Set-StrictMode -Version Latest` before a log path is configured,
  which previously stopped the GUI window from opening at all.
- Re-running against a source folder whose scripts already exist now still creates a program for
  each of them, instead of producing a package with missing programs.
- The MSI record COM object returned by `Fetch` is released along with the view, database and
  installer objects.
- The confirmation dialog rebuilds the plan from the current field values, so it cannot show a stale
  preview of edited metadata.
