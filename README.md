# HorizonMaintenance

A menu-driven maintenance toolkit for **Omnissa Horizon 8 (2603)** Connection
Servers, wrapping the supported utilities in `<HorizonRoot>\Server\tools\bin`
behind one console with prerequisite checks, guided prompting, switch
validation, typed confirmation for anything destructive, a dry-run mode and
structured logging.

Two ways to use it, from one set of sources:

| | |
|---|---|
| **Single file** | `Invoke-HorizonMaintenance.ps1` — self-contained, no install step. Copy it to a Connection Server and run it. This is what `build.ps1` produces, and what you ship. |
| **Module** | `Source\HorizonMaintenance.psd1` — import it and call the `Invoke-Ic*` commands directly, for automation or for working on the toolkit itself. |

Requires **PowerShell 7.x** on Windows. Some tasks need an elevated prompt;
the prerequisite check says which.

> **Operators: read [RUNNING.md](RUNNING.md) instead of this file.** It walks
> through every menu item, what each one asks for and writes, recipes for the
> common jobs, scheduled runs, and troubleshooting. This README is about the
> repository — the tree, the build, and the tests.

---

## Screenshots

Console output from v1.2.0 under PowerShell 7.4.6. Taken on a test host rather
than a Connection Server, so the prerequisite failures shown are expected.
More in [screenshots/](screenshots/README.md).

**Interactive menu**

![Interactive menu](screenshots/02-menu.png)

<details>
<summary>More: startup, quit summary, dry-run tasks</summary>

**Startup and tools-path prompt**

![Startup](screenshots/01-startup.png)

**Quit and session summary**

![Session summary](screenshots/03-quit-summary.png)

**Service health, dry run** (`-Task ServiceHealth -DryRun`)

![Service health dry run](screenshots/05-servicehealth-dryrun.png)

**Log maintenance, dry run** (`-Task LogMaintenance -DryRun`)

![Log maintenance dry run](screenshots/06-logmaintenance-dryrun.png)

</details>

---

## Quick start

Interactive, on a Connection Server:

```powershell
pwsh -File .\Invoke-HorizonMaintenance.ps1
```

Look before you leap — reporting runs for real, everything destructive is
logged and skipped:

```powershell
pwsh -File .\Invoke-HorizonMaintenance.ps1 -DryRun
```

One task, unattended:

```powershell
pwsh -File .\Invoke-HorizonMaintenance.ps1 -Task DbChkScan -NoBanner
```

Rebuild the single file after editing anything under `Source\`:

```powershell
.\build.ps1
```

### Launcher parameters

| Parameter | Effect |
|---|---|
| `-ToolsPath` | Full path to `<HorizonRoot>\Server\tools\bin`. Omit to auto-discover. |
| `-LogRoot` | Where to write the `instantclonelogs` tree. Defaults to a folder of that name beside the script. |
| `-Task` | Run one task and exit instead of showing the menu. See below. |
| `-DryRun` | Reporting runs for real; anything destructive is logged and skipped. |
| `-NoBanner` | Suppress the banner. |

Exit code: `0` no errors logged, `1` at least one error logged, `2` the log
tree could not be created. That makes `Last Run Result` in Task Scheduler a
real health signal.

### Tasks

`-Task` takes one of these. The set is generated from `Source\Data\menu.psd1`
at build time, so the launcher's `[ValidateSet(...)]` and the menu can never
disagree.

| Task | What it does |
|---|---|
| `Menu` | The interactive menu. The default. |
| `PrereqCheck` | Prerequisite and environment check |
| `AdamBackup` | Back up the ADAM configuration (`vdmexport`) |
| `ServiceHealth` | Horizon service health and restart |
| `LdapCheck` | ADAM LDAP health and machine export |
| `ApiInventory` | REST API inventory and problem machines |
| `OrphanReport` | vCenter orphan cross-reference report (PowerCLI) |
| `LogMaintenance` | Log folder maintenance |
| `DbChkScan` | `horizondbchk --scanMachines` |

**Any `-Task` run is non-interactive by design.** The toolkit only treats a
session as interactive when it starts with `-Task Menu` on an interactive
desktop. So an unattended run prompts for nothing, takes the default answer
everywhere, and refuses every destructive action outright — it records them as
`Skipped: destructive action blocked (non-interactive)` rather than guessing.
That is what makes the reporting and backup tasks safe to schedule, and why
scheduling a cleanup task would only produce a log full of skips.

---

## What it covers

| Utility / interface | Used for |
|---|---|
| `iccleanup.cmd` | Orphaned instant-clone internal VMs (`cp-replica-*`, `cp-template-*`, `cp-parent-*`): list, unprotect, delete |
| `IcUnprotect.cmd` | `-action detect \| unprotect \| delete` on internal VMs |
| `IcMaint.cmd` | Drain parent VMs from one or many ESXi hosts before patching, and return them to service (items 9 and 18) |
| `horizondbchk.cmd` / `viewdbchk.cmd` | Pool and machine database inconsistency scan and repair, including the preset `--scanMachines --limit 1000 --force --verbose` |
| `vdmexport.exe` / `vdmimport.exe` | ADAM (LDAP) configuration backup |
| `Start-HorizonAdvisor.ps1` | Horizon Advisor pre-upgrade checks and report listing (item 19) |
| `vdmadmin.exe` | Every documented command option, `-A` to `-X` (item 20) |
| `lmvutil.cmd` | Cloud Pod Architecture: federation, sites, global entitlements, pool associations, home sites (item 21) |
| `vdmutil.cmd` | True SSO enrollment servers, connectors and authenticators; URL content redirection settings (item 22) |
| Horizon REST API | Pool / machine / health inventory, problem-machine report |
| ADAM LDAP (`localhost:389`) | RootDSE bind, pool and Connection Server entry counts, machine export, client UUID |
| ADAM + REST + PowerCLI | Orphaned `pae-VM` machine records (item 23). Finds the Horizon partition and checks the schema at run time. Scans one pool, several, or all against Horizon and every vCenter. Removes a record only after you confirm provisioning is off and a `vdmexport` backup succeeds. |
| vCenter via PowerCLI | `cp-*` orphan cross-reference report (optional) |
| Windows services | Horizon service health and restart |

### Two things worth knowing before you use it

**`-I` means two different things to `iccleanup.cmd`.** At the top-level prompt
it is `--includeFolders`; at the post-`list` prompt it is `--index`. The same
two characters either widen the search or pick a group to delete. The toolkit
shows this on the guidance screen and prefers the long spellings everywhere.

**`iccleanup.cmd` has no help switch.** Passing it an unrecognised argument can
still make it connect to vCenter, so `Source\Data\tools.psd1` records its help
arguments as an empty array and the toolkit never guesses one. Switch
validation for the utilities that *do* print usage text works by reading that
text once per run and warning before sending a switch it cannot find in it —
which is how the toolkit survives the switch drift between Horizon builds and
between the VMware- and Omnissa-branded releases.

---

## Logs

Everything lands under `instantclonelogs` beside the script (or `-LogRoot`):

```
instantclonelogs\
  config.json            settings, written on exit
  Sessions\              one timestamped session transcript per run
  Process\               one log per external utility invocation, with its
                         command line, exit code and full captured output
  Results\               per-run results log, plus the reports each task
                         writes (findings, inventories, machine lists)
  Errors\                errors and warnings only, for triage
  Exports\               vdmexport output and LDAP machine exports
  Archive\               where log maintenance moves aged content
```

**Nothing secret is written anywhere.** Passwords are prompted for, held in a
`SecureString`, and zeroed after use; `config.json` has no key for one, on
purpose. Where a password has to be handed to a utility it goes over stdin,
and the process log records only `Stdin : N scripted line(s)` — never the
content. A REST API bearer token lives in memory for the session and never
reaches a log file or the config. The test suite asserts all of this.

---

## Repository layout

```
HorizonMaintenance\
  Invoke-HorizonMaintenance.ps1     GENERATED - the file you ship
  build.ps1                         regenerates it from Source\
  PSScriptAnalyzerSettings.psd1     lint rules, with a reason for each exclusion
  RUNNING.md                        the operator's guide - start here
  README.md                         this file: the repository, build and tests
  CHANGELOG.md

  Source\
    HorizonMaintenance.psd1         module manifest; ModuleVersion is authoritative
    HorizonMaintenance.psm1         dot-sources Private\ then Public\, exports the manifest list

    Data\                           behaviour that is data, not code
      menu.psd1                     the menu: groups, items, keys, notes, tasks
      patterns.psd1                 every regex the toolkit matches on
      tools.psd1                    the utilities, and how to ask each one for help
      defaults.psd1                 the shape of config.json - also the whitelist

    Private\                        internal; not exported
      IcContext.ps1                 $script:Ctx and the version constant
      IcData.ps1                    loads Data\*.psd1 (or the embedded copies) and validates them
      IcConfig.ps1                  config.json read/write
      IcLogging.ps1                 the log tree, Write-IcLog, Write-IcResult, Invoke-IcTask
      IcPrompt.ps1                  prompting, secrets, typed destructive confirmation
      IcProcess.ps1                 Invoke-IcTool: run a utility, capture everything
      IcDiscovery.ps1               find Horizon, inventory the utilities, service lookup
      IcToolHelp.ps1                read each utility's usage text; validate switches against it
      IcUi.ps1                      banner, menu rendering, guidance, session summary, exports
      IcRestClient.ps1              REST login/logout, version fallback, paging
      IcLdap.ps1                    ADAM queries: naming context, client UUID, machine names
      IcVCenter.ps1                 shared -vc / -uid / -skipCertVeri argument building
      IcDbChkPreset.ps1             the fixed horizondbchk scan preset
      IcParentVm.ps1                IcMaint batches, host lists, PowerCLI host report
      IcAdvisor.ps1                 find and run Horizon Advisor, list its reports
      IcVdmAdmin.ps1                vdmadmin argument builders and the gated runner
      IcVdmAdminMenu.ps1            one prompt flow per vdmadmin command option
      IcAdminCli.ps1                shared lmvutil/vdmutil runner: --authPassword * only, console-attached
      IcLmvUtil.ps1                 lmvutil argument builders and classification
      IcLmvUtilMenu.ps1             lmvutil prompt flows
      IcVdmUtil.ps1                 vdmutil argument builders and classification
      IcVdmUtilMenu.ps1             vdmutil prompt flows
      IcAdamSchema.ps1              RootDSE partition pick, schema check, ranged attribute reads
      IcPaeVm.ps1                   pae-VM read, pool choice, orphan decision, ADAM backup, leaf-only delete
      IcPaeVmCleanup.ps1            pae-VM scan and removal flows

    Public\                         one file per command, named after it
      Start-IcMaintenanceConsole.ps1    entry point: set up, dispatch, summarise, exit code
      Invoke-Ic*.ps1                    one per menu item or task

    Launcher\                       only used by build.ps1
      header.ps1                    help, param block, PS7 preferences
      footer.ps1                    the single statement that runs at load

  Tests\                            Pester 5
    _Common.ps1                     shared bootstrap; everything global, deliberately
    *.Tests.ps1
    Fixtures\                       real utility output and REST payloads
    PSScriptAnalyzerSettings.psd1   lint rules for test code

  Samples\
    config.sample.json              every key config.json accepts
    machines-to-remove.txt          input for the bulk machine-record removal
    Register-NightlyHealthTask.ps1  register the reporting tasks in Task Scheduler
```

### Why data files

The menu, the regexes, the utility list and the config shape are `.psd1` data,
not code. Adding a menu item is an edit to `menu.psd1`; `Get-IcMenuDefinition`
validates it at load and fails loudly on a duplicate key, a missing command, a
key that collides with the quit key, or a task name used twice. `Initialize-IcData`
reads these files through the PowerShell parser and
`HashtableAst.SafeGetValue()`, so they are data and nothing else — no
`Invoke-Expression`, and it works under ConstrainedLanguage.

In the generated single file the same four files are embedded verbatim in
`$script:IcEmbeddedData` and parsed the same way, which is why one `.ps1` needs
no install step.

---

## Working on it

```powershell
# Import the module and poke at it
Import-Module .\Source\HorizonMaintenance.psd1 -Force
Initialize-IcContext -ScriptRoot (Get-Location).Path
Get-IcMenuDefinition | Select-Object -ExpandProperty TaskNames

# Run the tests (Pester 5 required)
Invoke-Pester .\Tests

# Lint
Invoke-ScriptAnalyzer -Path .\Invoke-HorizonMaintenance.ps1 -Settings .\PSScriptAnalyzerSettings.psd1
Invoke-ScriptAnalyzer -Path .\Tests -Recurse -Settings .\Tests\PSScriptAnalyzerSettings.psd1

# Rebuild
.\build.ps1
```

`build.ps1` reads `Source\` and never modifies it. It runs ten steps and stops
at the first failure:

1. **Version parity** — `$script:ScriptVersion` in `Private\IcContext.ps1` must
   equal `ModuleVersion` in the manifest.
2. **Import the module** — validates syntax, the data files, the menu and the
   task list.
3. **Manifest export list** — every `Public\*.ps1` is exported, nothing
   exported is missing, and each file defines the function it is named after.
4. **Embed `Data\*.psd1`** — refuses a data file containing a line that starts
   with `'@`, which would close the here-string early and truncate the output
   silently.
5. **Generate the launcher parameter block** — the `[ValidateSet(...)]` on
   `-Task` and the `.PARAMETER Task` help come from `menu.psd1`.
6. **Concatenate** — Data → Private → Public → launcher.
7. **Parse and verify** — the output must parse, and no function may be defined
   twice. Then write it as UTF-8 with BOM and CRLF.
8. **PSScriptAnalyzer**.
9. **Pester** (skip with `-SkipTests`).
10. **Smoke test** — actually run the generated file for two tasks.

Useful switches: `-SkipTests`, `-SkipAnalyzer`, `-SkipSmokeTest`,
`-TreatAnalyzerWarningAsError`, `-OutputPath`.

### The one rule

`Invoke-HorizonMaintenance.ps1` in the root is **generated**. Edit `Source\`
and rebuild; anything you type into the generated file is lost on the next
build.

### Tests

Pester 5 runs `InModuleScope` blocks in the *module's* session state, where a
test file's own variables and functions do not exist. `Tests\_Common.ps1`
therefore puts its paths in `$global:IcTest` and declares its helpers as
`function global:` — that is the one scope both sides can see, and most of the
suite has to reach module-private commands. `Tests\PSScriptAnalyzerSettings.psd1`
excludes `PSAvoidGlobalVars` for that reason, and three other rules for
reasons written down in the file.

`Write-Host` goes to the information stream in PowerShell 7, so the rendering
tests capture it with `6>&1` and assert on the text an operator would actually
read — including that every menu note starts at the same column, and that a
missing `horizondbchk.cmd` renders as `(NOT FOUND)` rather than an empty pair
of brackets.

---

## Known limitations

- `Invoke-IcOrphanReport` needs VMware PowerCLI. Without it the task reports
  that and stops; nothing else is affected.
- The REST inventory tries API versions `v1`–`v8` and uses the first that
  answers. A newer Connection Server that has retired all of them would need
  the `ApiVersions` entry in `patterns.psd1` extended.
- There is no exclusion list. Every destructive action is per-object and
  individually confirmed, so nothing is filtered out in advance.
- Tested against Horizon 2406–2603 documentation and switch spellings. On an
  older build, expect the switch-validation warnings to tell you what changed.
- *Disable ParentVMs* (Horizon Console, per vCenter) has no API or CLI
  equivalent. The toolkit uses `IcMaint.cmd` per host instead.
- IcMaint and `vdmadmin -b user *` read passwords from the console, so those
  runs are attached to it: their output is not captured, and they never run
  unattended.
- The `vdmadmin` forms that take a password as an argument are not offered.
- `lmvutil` and `vdmutil` prompt for the password (`--authPassword "*"`), so
  every run is console-attached: output is not captured and nothing runs
  unattended. `lmvutil --join` is not offered because it needs `--password`.
- The lmvutil and vdmutil builders follow the published syntax, including its
  odd spellings (`--deleteSite --sitename`, `--removeGroupURLSetting
  --userGroup`). They have not been run against a live Connection Server.
- Item 23 has been tested with mocked ADSI, REST and PowerCLI only, not against
  a live pod.
  - It relies on these being true of the pod:
    - the partition holds `OU=Servers` and `OU=Server Groups`;
    - machine records are `pae-VM` objects;
    - pools list their members in `pae-MemberDN`.
  - The scan checks the schema before it relies on any of this.
  - The Horizon REST machine `id` is compared with the record's `cn`. That
    match is unverified, so a record is kept on a name or MoRef match as well.
- Item 23 deletes machine records only. It doesn't edit a pool's
  `pae-MemberDN` values, delete a subtree, or remove Active Directory computer
  accounts.

## References

- Instant-Clone Maintenance Utilities —
  <https://docs.omnissa.com/Desktops-and-Applications-in-Horizon-V2406/InstantCloneMaintenanceUtilities>
- Removing invalid instant-clone entries with `ViewDBChk` / `horizondbchk` (KB 2118050) —
  <https://kb.omnissa.com/s/article/2118050>
- Perform Maintenance on Instant Clone Hosts —
  <https://docs.omnissa.com/bundle/Desktops-and-Applications-in-HorizonV2312/page/PerformMaintenanceonInstantCloneHosts.html>
- Excluding a cluster from instant-clone maintenance handling (KB 80369) —
  <https://kb.omnissa.com/s/article/80369>
- Omnissa Horizon Advisor —
  <https://docs.omnissa.com/bundle/Horizon-AdministrationV2603/page/OmnissaHorizonAdvisor.html>
- vdmadmin command options —
  <https://docs.omnissa.com/Horizon-Administration-V2606/vdmadminCommandOptions>
- vdmadmin authentication —
  <https://docs.omnissa.com/Horizon-Administration-V2606/vdmadminCommandAuthentication>
- lmvutil command options and authentication —
  <https://docs.omnissa.com/Horizon-Cloud-Pod-Architecture/lmvutilCommandOptionsinaCloudPodArchitectureenvironment>,
  <https://docs.omnissa.com/Horizon-Cloud-Pod-Architecture/lmvutilCommandAuthenticationinaCloudPodArchitectureenvironment>
- Creating a global entitlement with lmvutil —
  <https://docs.omnissa.com/Horizon-Cloud-Pod-Architecture/CreatingaGlobalEntitlementwiththelmvutilCommand>
- True SSO command-line reference (vdmutil) —
  <https://docs.omnissa.com/Horizon-Administration-V2603/Command-lineReferenceforConfiguringTrueSSO>,
  <https://docs.omnissa.com/Horizon-Administration-V2603/ConfigureHorizonConnectionServerforTrueSSO>,
  <https://docs.omnissa.com/Horizon-Administration-V2603/CommandsforManagingEnrollmentServers>,
  <https://docs.omnissa.com/Horizon-Administration-V2603/CommandsforManagingConnectors>,
  <https://docs.omnissa.com/Horizon-Administration-V2603/CommandsforManagingAuthenticators>
- URL content redirection settings (vdmutil) —
  <https://docs.omnissa.com/Horizon-Remote-Desktop-Features-V2603/ManagingURLContentRedirectionSettingsinHorizon8>

## Need help with this in production?

Built and maintained by **Eric Orr** at [WCC Group](https://wccgroup.net), an independent consultancy for VDI (Omnissa Horizon, Citrix, Azure Virtual Desktop), hybrid cloud, infrastructure and Zero Trust security.

Want a second set of eyes on your environment, or help rolling this out? Get in touch at [wccgroup.net](https://wccgroup.net) or follow [WCC Group on LinkedIn](https://www.linkedin.com/company/wcc-group-llc/).
