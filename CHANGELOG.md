# Changelog

The version number that matters is the one in
`Source\HorizonMaintenance.psd1` — `build.ps1` refuses to build unless
`$script:ScriptVersion` in `Source\Private\IcContext.ps1` matches it exactly.

---

## 1.2.0 — 2026-09-13

### New menu group: HOST PATCHING, UPGRADE AND ADMIN CLI

- **`18` Parent VM and ESXi host maintenance** (`Invoke-IcParentVmMenu`).
  Explains *Disable ParentVMs*, which is a Horizon Console setting with no API
  or CLI equivalent, and provides the documented per-host route: `IcMaint.cmd
  -maintenance ON|OFF` for a list of hosts, a PowerCLI host report
  (`parentvm-hosts_<stamp>.csv`), and the KB 80369 `InstantClone.SkipMaintenance`
  cluster attribute.
- **`19` Horizon Advisor pre-checks** (`Invoke-IcHorizonAdvisor`). Finds
  `Start-HorizonAdvisor.ps1`, opens its menu, runs `-Flow precheck -Validation …`
  unattended, shows `-Help`, and lists the pre-check reports. No password is
  ever passed; the zip is not extracted, the script is not unblocked, and the
  execution policy is not bypassed. New setting: `HorizonAdvisorPath`
  (Settings → `A`).
- **`20` vdmadmin command-line administration** (`Invoke-IcVdmAdminMenu`). One
  prompt flow for each of the command options `-A -F -H -I -L -M -N -O -P -Q -R
  -S -T -U -V -X`. Read-only forms run and save their output; state-changing
  forms need a typed confirmation. `-b` is only ever `-b <user> *`. Forms that
  take a password as an argument are not offered. The builders use the forms
  the utility accepts where the published syntax is wrong.
- **`21` Cloud Pod Architecture administration** (`Invoke-IcLmvUtilMenu`).
  `lmvutil.cmd` sub-menus for pod federation (initialize, update, unjoin,
  eject, uninitialize), sites, global desktop and application entitlements,
  pool associations, user and group entitlements, home sites, listings, and
  the Global Data Layer certificate. `--join` is not offered, because it takes
  the other pod's password as an argument.
- **`22` True SSO and URL content redirection** (`Invoke-IcVdmUtilMenu`).
  `vdmutil.cmd` sub-menus for True SSO enrollment servers, connectors and SAML
  authenticators, and every URL content redirection setting command.
- Both utilities sign in only with `--authAs <user> --authDomain <domain>
  --authPassword "*"`, so the utility prompts for the password. The shared
  runner (`Invoke-IcAdminCli`) refuses any other authentication block. Runs are
  console-attached and never unattended; state changes need a typed phrase
  (`UNJOIN`, `EJECT`, `UNINITIALIZE`, `DELETE`, `REMOVE`, `ACTIVATE` or `YES`).

### Orphaned machine records

- **`23` Orphaned machine records (pae-VM) cleanup** (`Invoke-IcPaeVmCleanupMenu`),
  in POOL AND MACHINE DATABASE. Built from `Remove-HorizonOrphanPaeVM.ps1`,
  which is left unchanged.
  - **Scan (`S`)** reads the `pae-VM` objects under `OU=Servers`. It then reads
    the Horizon machines and RDS servers, following `HAS_MORE_RECORDS`, and the
    VMs from as many vCenters as the operator adds. It writes
    `paevm-orphans_<time>.csv`.
  - **Remove (`R`)** works only from a trusted scan less than 60 minutes old.
    It takes a numbered selection, a typed `DELETE` and a verified `vdmexport`
    backup, then deletes one record at a time.
  - **Compared with the script:**
    - A failed or empty inventory now blocks removal, instead of making
      everything look orphaned.
    - Records with no name, or inside the grace period, are never removed.
    - Matches use names and MoRef across all vCenters.
    - The REST session is logged out on error.
    - Dry-run and `-Task` never delete.
- **Partition and schema found at run time** (`Private\IcAdamSchema.ps1`).
  - **Partition.** The scan reads RootDSE and uses the one naming context that
    holds both `OU=Servers` and `OU=Server Groups`, so it works with both
    `DC=vdi,DC=vmware,DC=int` and `DC=vdi,DC=horizon,DC=internal`, the name
    used from 2503. It skips the schema and configuration partitions. If more
    than one context qualifies, only a single `DC=vdi,` context is accepted;
    otherwise it stops rather than picking one.
  - **Schema.** It checks that `pae-VM`, `pae-ServerPool` and every attribute
    it reads are in the schema. A missing `pae-VM` stops the scan; anything
    else missing makes it a report only.
- **Pool choice.** The scan lists the pools with record counts. Enter or `A`
  scans all of them; numbers or ranges scan chosen pools; `N` scans records no
  pool lists. Pool members are read from `pae-MemberDN`, following ranged
  retrieval when a pool has more values than one read returns. Horizon and
  vCenter are still read in full. Unattended runs scan every pool.
- **Visibility confirmation.** Before reading the inventories, the scan asks
  the operator to confirm the accounts can see everything:
  - `MACHINE_VIEW` on every pool's access group;
  - `MACHINE_VIEW` or `POOL_VIEW` on every farm's access group;
  - `GLOBAL_CONFIG_VIEW` for unmanaged machines;
  - every VM in each vCenter.

  The default is no, and no makes the scan a report only.
- **Classification.**
  - The grace period is compared in UTC, because `whenCreated` is UTC.
  - `ipHostNumber` is used as a name only when it isn't an IP address.
  - The CSV has `No` and `IpHostNumber` columns. Orphans are listed first and
    numbered, and `R` selects by that number.
  - Starting a scan throws away the previous report, so a failed rescan can't
    be removed from.
- **Before a delete.**
  - `R` asks for confirmation that provisioning is disabled on the chosen
    records' pools. The default is no, and no stops with nothing deleted.
  - Each delete re-checks three things: the DN is directly under
    `OU=Servers`, the object class is `pae-VM`, and the object has no
    children.
  - Only the single object is removed. Pool `pae-MemberDN` values are not
    edited, and no subtree is deleted.
- **REST client.**
  - A user name containing `\` or `@` is refused before anything is sent. The
    domain is prompted for separately.
  - A failure or a non-JSON reply on any page, not just the first, is logged
    as a warning, and it makes the inventory untrusted.
- The notes (`?`) and the restore steps cover the encrypted `vdmexport` file:
  `vdmimport -d -p <password> -f <file> > decrypted.LDF`, then
  `vdmimport -f decrypted.LDF`. `vdmexport` and `vdmimport` are no longer
  launched just to read usage text.

### Command lines

- `ConvertTo-IcCommandLine` now quotes arguments containing `*` or `?`. The
  Java launcher behind the `.cmd` utilities expands an unquoted `*` into file
  names, which would have turned `--authPassword *` into a directory listing.
  Native tools such as `vdmadmin.exe` strip the quotes, so they are unaffected.

### Database check

- **Preset `10` in the database sub-menu:** `horizondbchk.cmd --scanMachines
  --limit 1000 --force --verbose`, run exactly as written after a typed
  confirmation. Verified against horizondbchk 8.18.0.
- Output containing `Found 0 machine(s) with errors` is now recorded as
  **Pass** rather than a warning (the word "errors" used to match the problem
  pattern).
- Auto-answered prompts now send `yes`, not `y`. horizondbchk compares the
  whole word, so `y` was taken as no.
- A destructive `Invoke-IcDbChk` call with no `-Target` no longer fails
  parameter binding in the confirmation; it shows "all pools".

### IcMaint

- **IcMaint now runs attached to the console** (`Invoke-IcTool -Console`). It
  reads the vCenter password with `System.console()`, so with redirected
  output it could not prompt and failed. Menu item `9` uses the same runner
  and refuses IP addresses as host names.

### Tests

- Six new test files: `IcDbChk`, `IcParentVm`, `IcAdvisor`, `IcVdmAdmin`,
  `IcLmvUtil`, `IcVdmUtil`. They cover the preset command line, confirmation
  gating, host-list parsing and selection, the IcMaint batch under dry-run,
  unattended, success and failure, the Advisor argument rules, every vdmadmin,
  lmvutil and vdmutil builder, the quoting of `*`, and that no password
  argument is ever built.
- `IcPaeVm` (124 tests) covers:
  - name matching and the orphan decision table;
  - the UTC grace period, and an IP-valued `ipHostNumber`;
  - pool choice and `No` numbering, and selection by number;
  - the visibility and provisioning prompts;
  - inventory trust rules, and that a failed rescan clears the report;
  - the ADAM backup check;
  - the DN, object class and child-object guards, and every gate in front of
    a delete.
- `IcAdamSchema` (46 tests) runs against fake ADSI objects and covers:
  - choosing the naming context, including both partition names, none, and
    more than one;
  - reading the schema and each outcome of the `pae-VM` schema check;
  - parsing `;range=` names, and reading pool members in ranges until the
    last chunk;
  - that a read which stops early throws;
  - that every directory object is disposed.
- `IcRestClient` adds tests for the user-name refusal, a failure on a later
  page, and a non-JSON reply.
- Suite total: 628, all passing.

---

## 1.1.0 — 2026-09-12

### Restructured into a module tree with a build script

No behaviour change. `Invoke-HorizonMaintenance.ps1` went from one 3,176-line
file to `Source\`, and `build.ps1` puts it back together.

- **`Source\Data\*.psd1`** — the menu, every regex, the utility inventory and
  the config shape are now data files rather than literals buried in code.
  `Initialize-IcData` reads them through the PowerShell parser
  (`HashtableAst.SafeGetValue()`), so they are data and nothing else: no
  `Invoke-Expression`, and it works under ConstrainedLanguage.
- **`Source\Private\*.ps1`** (12 files) and **`Source\Public\*.ps1`** (20, one
  command per file, each named after the function it defines).
- **`build.ps1`** — regenerates the shippable single file from `Source\` in
  dependency order (Data → Private → Public → launcher) and verifies it in ten
  steps: version parity, module import, manifest export list, data embedding,
  launcher parameter generation, concatenation, parse and duplicate-function
  check, PSScriptAnalyzer, Pester, and a live smoke test of the generated file.
  It only ever reads `Source\`.
- **The launcher's `-Task` `[ValidateSet(...)]` is generated from
  `menu.psd1`**, so the accepted task names and the menu cannot drift apart.
- **The four data files are embedded verbatim** in the generated file as
  `$script:IcEmbeddedData`, which is what keeps the deliverable a single `.ps1`
  with no install step. The build refuses a data file containing a line that
  starts with `'@`, because that would close the here-string early and truncate
  the output silently.
- **Pester 5 suite** — 8 test files plus a shared bootstrap, and 6 fixtures of
  real utility output and REST payloads. Covers the data files and their
  validation, menu rendering and dispatch, Horizon discovery, the log tree, the
  REST client, usage-text capture and switch validation, every regex, and the
  build's own invariants.
- **`Samples\`** — `config.sample.json`, `machines-to-remove.txt`, and
  `Register-NightlyHealthTask.ps1`.
- **`RUNNING.md`** — the operator's guide: every menu item, what it prompts for
  and what it writes, recipes for the common jobs, scheduled runs, how to read
  the logs, and troubleshooting. `README.md` is now about the repository.
- **`PSScriptAnalyzerSettings.psd1`** for the toolkit and a separate one for
  `Tests\`, each exclusion with a written reason.
- **`$Ctx.HorizonRoot` was derived one level too shallow.** Setting the tools
  folder from `-ToolsPath`, from `config.json`, or from the settings screen
  stripped two path components off `<root>\Server\tools\bin` instead of
  three, landing on `<root>\Server`. Auto-discovery set it correctly, so the
  two disagreed, and `Invoke-IcPrereqCheck` looked for the bundled JRE in the
  wrong place whenever the path came from anywhere but discovery. The
  arithmetic now lives in one private `Get-IcRootFromToolsPath` with a test
  of its own. Found by the Pester suite.
- **The database utility is also found as `horizondbcheck.cmd`.** That name
  was reported for a 2603 Connection Server at
  `C:\Program Files\Omnissa\Horizon\Server\Tools\Bin`. Before, only
  `horizondbchk.cmd` and `viewdbchk.cmd` counted, so menu item 10 showed
  `(NOT FOUND)` and a scheduled `-Task DbChkScan` exited `0` without scanning
  anything. The names are now listed once, in `Get-IcDbChkToolName`, in order
  `horizondbchk.cmd` → `horizondbcheck.cmd` → `viewdbchk.cmd`. The "not found"
  messages list all three. `DbChkScan` now logs an error when none is present.
- **Two fixes made while carving:** `Get-IcTaskNameCompletion` now returns
  `[string[]]` as declared, and the generated parameter block is emitted with
  block indentation rather than alignment-style continuation.

### Aligned with the official documentation

Checked against the Omnissa *Instant-Clone Maintenance Utilities* guide (v2406)
and KB 2118050.

- **`iccleanup.cmd`'s `-I` overload is now documented and avoided.** `-I` is
  `--index` at the post-`list` prompt but `--includeFolders` at the top level.
  The toolkit shows this on the guidance screen and uses the long spellings.
- **`iccleanup.cmd` is never sent a help switch.** It has no non-interactive
  help mode, and an unrecognised argument can still make it connect to vCenter,
  so its `HelpArgs` in `tools.psd1` is an empty array on purpose.
- **`horizondbchk` `--limit` defaults to 1**, is documented as such, and no
  longer overflows `[int]`.
- **`--scanMachines` does not clear machines in "Deleting" state**, so that
  state is reported as a problem for a human rather than assumed handled.
- Corrected switch spellings, prompt grammar and guidance text throughout;
  added the `pae-GUID` client-UUID lookup path
  (`CN=Common,OU=Global,OU=Properties,<vdi partition>`), `IcUnprotect.cmd
  -action detect|unprotect|delete`, and `IcMaint.cmd` host maintenance mode.
- **`--help` output is no longer misread as a rejected command line.**
- Fixed the menu note-column misalignment on item 8.
- `pae-GUID` is now decoded whether it arrives as a string or a byte array.
- Removed a dead `elseif ($true)` branch in `Invoke-IcTool` and a duplicated
  free-space check in `Invoke-IcPrereqCheck`.

---

## 1.0.0 — 2026-09-12

First version. One self-contained `Invoke-HorizonMaintenance.ps1` for
PowerShell 7 on an Omnissa Horizon 8 (2603) Connection Server.

- Menu-driven console over the supported utilities in
  `<HorizonRoot>\Server\tools\bin`: `iccleanup.cmd`, `IcUnprotect.cmd`,
  `IcMaint.cmd`, `horizondbchk.cmd` / `viewdbchk.cmd`, `vdmexport.exe`, and an
  escape hatch for any other utility with custom arguments.
- Horizon REST API inventory with `v1`–`v8` version fallback and
  `HAS_MORE_RECORDS` paging; ADAM LDAP health checks against `localhost:389`;
  optional vCenter orphan cross-reference via PowerCLI.
- Automatic discovery of the Horizon installation (registry hints, then the
  service binary path, then well-known locations, then a bounded scan) and of
  which utilities are actually present.
- Switch validation against each utility's own usage text, so a spelling that
  changed between builds produces a warning instead of a failed run.
- Typed-phrase confirmation for every destructive action, and a `-DryRun` mode
  in which reporting runs for real and everything destructive is logged and
  skipped.
- `-Task` for unattended single-task runs. Those are non-interactive by
  construction: nothing prompts, defaults apply, and destructive actions are
  refused outright.
- Structured logging under `instantclonelogs`: session transcripts, one process
  log per utility invocation with its command line and full output, results and
  report files, an errors-only log, exports, and an archive folder.
- Exit codes `0` / `1` / `2` (no errors / at least one error logged / log tree
  could not be created) so a scheduled run reports its own health.
- Secrets are prompted for, held in a `SecureString`, handed to utilities over
  stdin, and zeroed after use. Process logs record only the number of scripted
  stdin lines, never the content, and `config.json` has no key for a password.
