# Screenshots

Captured 2026-12-11 by running `Invoke-HorizonMaintenance.ps1` (v1.2.0) under **PowerShell 7.4.6**.

> These were taken on a Linux test host, not a Horizon Connection Server, so the toolkit correctly
> reports that it is not elevated, finds no `tools\bin` folder, no Horizon services and no utilities.
> They show the console, menu, prerequisite checks, dry-run behaviour and session summary as an operator sees them.

| # | Command | Screenshot |
|---|---------|------------|
| 1 | `pwsh -File .\Invoke-HorizonMaintenance.ps1` - startup banner and tools-path prompt | ![](01-startup.png) |
| 2 | Interactive menu | ![](02-menu.png) |
| 3 | `Q` - quit and session summary | ![](03-quit-summary.png) |
| 4 | `-Task PrereqCheck` | ![](04-prereqcheck.png) |
| 5 | `-Task ServiceHealth -DryRun` | ![](05-servicehealth-dryrun.png) |
| 6 | `-Task LogMaintenance -DryRun` | ![](06-logmaintenance-dryrun.png) |
