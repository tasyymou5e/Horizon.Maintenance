# Running the Horizon Maintenance Toolkit

An operator's guide. If you just want to get going, read **Before you start**,
**First run**, and then the recipe in **Common jobs** that matches your problem.

---

## Contents

- [Before you start](#before-you-start)
- [Getting it onto the server](#getting-it-onto-the-server)
- [First run](#first-run)
- [The menu, item by item](#the-menu-item-by-item)
- [The database check and repair sub-menu](#the-database-check-and-repair-sub-menu)
- [The parent VM and ESXi host sub-menu](#the-parent-vm-and-esxi-host-sub-menu)
- [Horizon Advisor](#horizon-advisor)
- [The vdmadmin sub-menu](#the-vdmadmin-sub-menu)
- [The lmvutil sub-menu](#the-lmvutil-sub-menu)
- [The vdmutil sub-menu](#the-vdmutil-sub-menu)
- [The orphaned machine records (pae-VM) sub-menu](#the-orphaned-machine-records-pae-vm-sub-menu)
- [Common jobs](#common-jobs)
- [Unattended and scheduled runs](#unattended-and-scheduled-runs)
- [Where the output goes](#where-the-output-goes)
- [Reading the logs](#reading-the-logs)
- [Settings](#settings)
- [Troubleshooting](#troubleshooting)
- [What it will not do](#what-it-will-not-do)
- [Building from source](#building-from-source)

---

## Before you start

| Requirement | Why |
|---|---|
| **A Horizon Connection Server** | The utilities this drives live in `<HorizonRoot>\Server\tools\bin` — on a 2603 install that is `C:\Program Files\Omnissa\Horizon\Server\tools\bin` — and only exist on a Connection Server. Reporting tasks work anywhere; utility tasks do not. |
| **PowerShell 7.x** | `#Requires -Version 7.0`. Windows PowerShell 5.1 will refuse to run it. Check with `$PSVersionTable.PSVersion`. |
| **An elevated session** | Run PowerShell 7 as administrator. Without it the utilities, service control and ADAM access all fail. The toolkit warns loudly and keeps going rather than locking you out of the reporting tasks. |
| **A writable folder for the script** | It creates `instantclonelogs` beside itself. If that folder can't be created it exits **2** and tells you to use `-LogRoot`. |
| **Horizon administrator credentials** | For the REST API inventory. Prompted for, never stored. |
| **vCenter credentials** | For `iccleanup`, `IcUnprotect` and `IcMaint`. Prompted for, never stored. |
| **VMware PowerCLI** *(optional)* | Only for the vCenter orphan cross-reference report. Everything else works without it. |

**Take an ADAM backup before you change anything.** Menu item 2 does it in one
keystroke, and the guided repair offers it as its own first step. A pool
database repair has no undo; an `.ldf` export does.

### If you have a maintenance window, use it

The scan-and-repair and cleanup tasks touch live objects. Nothing here needs
downtime to *report*, but `--removeMachine`, `--disableDesktop`,
`iccleanup delete` and `IcMaint` all affect users.

---

## Getting it onto the server

`Invoke-HorizonMaintenance.ps1` is one self-contained file. Copy just that file
to the Connection Server — there is no install step, no module to register, and
nothing to add to `$env:PSModulePath`.

A sensible home: `C:\Admin\HorizonMaintenance\`. Anywhere writable will do.

If Windows blocks it because it came from another machine:

```bash
Unblock-File .\Invoke-HorizonMaintenance.ps1
```

If your execution policy blocks scripts, pass it per-run rather than changing
the machine policy:

```bash
pwsh -NoProfile -ExecutionPolicy Bypass -File .\Invoke-HorizonMaintenance.ps1
```

---

## First run

Open PowerShell 7 **as administrator**, change to the folder, and run:

```bash
pwsh -File .\Invoke-HorizonMaintenance.ps1
```

Then, in order:

1. **Press `1`** — prerequisite and environment check. Do this first, every
   time, on a server you haven't run it on before. It reports PowerShell
   version, elevation, the installed Horizon product, the tools folder it
   found, which utilities are present, which database utility this build ships
   (`horizondbchk.cmd`, `horizondbcheck.cmd`, or the older `viewdbchk.cmd`), the
   bundled JRE, every
   Horizon service and its state, free disk space, the log folder, and whether
   PowerCLI is installed. Read the `FAIL` lines before going further.
2. **Press `2`** — back up ADAM. Lands in `instantclonelogs\Exports\` as
   `adam-backup_<server>_<stamp>.ldf`.
3. **Press `1` again if item 1 reported a missing tools folder**, then use
   **item 16 → 1** to point it at the right path by hand.

Once item 1 is clean you can work from any menu item.

### Look before you leap

```bash
pwsh -File .\Invoke-HorizonMaintenance.ps1 -DryRun
```

In dry-run mode every report, scan, listing and inventory runs **for real**, and
every destructive action prints what it *would* do, logs it as `DryRun`, and
skips. It is the right way to see what a cleanup would touch on a pod you don't
know yet. You can also toggle it mid-session from **item 16 → 2**.

### Reading the built-in help

```bash
Get-Help .\Invoke-HorizonMaintenance.ps1 -Full
```

---

## The menu, item by item

Keys are case-insensitive. `Q` quits. Items marked `[destructive]` are drawn in
yellow — that is a colour cue only; each one still has its own confirmation
gate.

### HEALTH AND BACKUP

**`1` Prerequisite and environment check** — as described above. Read-only.
Writes its findings to the results log.

**`2` Back up the ADAM configuration** *(vdmexport)* — runs `vdmexport.exe`
into `Exports\adam-backup_<server>_<stamp>.ldf` and reports the file size. A
suspiciously small file is flagged as a warning rather than a pass.

**`3` Horizon service health and restart** — lists every Horizon service with
its state and start mode. Then offers to start or restart one: you pick it by
number, and a restart goes through the destructive confirmation (type `YES`)
because it drops sessions.

**`4` ADAM LDAP health and machine export** — prompts for `ADAM host:port`
(default `localhost:389`), binds to the RootDSE, reports the naming contexts,
counts the entries of each interesting class (pools, farms, machines,
Connection Servers), exports every machine entry to
`Results\ldap-machines_<stamp>.csv`, and runs a `repadmin` replication check.
That CSV is the authoritative Horizon-side machine list to compare against
vCenter. Read-only apart from the export.

### INSTANT-CLONE CLEANUP

All three `iccleanup`/`IcUnprotect` items first prompt for the vCenter
connection: **server**, **user in UPN form**, **whether to skip certificate
verification**, and then **`-clientId`**.

> **`-clientId` matters.** It scopes the utility to the internal VMs owned by
> one pod. On a vCenter shared between pods, running without it means the
> utility lists — and can delete — another pod's live internal VMs. The toolkit
> reads this pod's UUID for you (`pae-GUID` on
> `CN=Common,OU=Global,OU=Properties`) and offers it as the default; press Enter
> to accept, or `-` to deliberately go pod-wide. Skipping it logs a warning.

**`5` iccleanup — interactive session** *(recommended)* — shows the guidance
screen and the in-session command reference, then launches `iccleanup.cmd` with
the console still attached, so its own password prompt and its interactive
list/delete conversation work normally while every line is captured to a
process log. **This is the one to use for real cleanup work.**

The commands you type inside the utility:

| Command | Effect |
|---|---|
| `list` | internal VM groups, with index numbers |
| `list --detect` | only the groups with a missing priming tag or snapshot — the orphan shortlist |
| `delete -I <n>` | unprotect and delete the group at that index |
| `unprotect -I <n>` | clear protection without deleting |
| `output -F <file>` | write the listing to a file |
| `back` | leave the post-list context |
| `exit` | log out of vCenter and quit |

> **Run `list` before you use `-I`.** At the top level `-I` means
> `--includeFolders`; only in the post-`list` context does it mean `--index`.
> The same two characters either widen the search or pick a group to delete.

Output is buffered through PowerShell, so a prompt can appear a moment late.
Type anyway.

**`6` iccleanup — list internal objects** *(captured inventory)* — the same
utility driven from a script: it sends `list` (or `list --detect`, if you say
yes), has the utility write its own group listing to
`Results\iccleanup-groups_<stamp>.txt`, then `back` and `exit`. Read-only. Use
it to capture a repeatable inventory. If the build insists on a real console
for the password, it says so and tells you to use item 5.

**`7` iccleanup — scripted commands** `[destructive]` — same as item 6, but you
then type the utility commands to send, one per line, ending with a blank line.
You are in the post-`list` context, so `delete -I <n>` / `unprotect -I <n>`.
Anything targeting `--all` earns a warning as you type it; anything
state-changing triggers the destructive confirmation with the whole command
sequence shown as the target.

**`8` IcUnprotect — detect/unprotect/delete** `[destructive]` — the older
per-VM utility. Prompts for the action (`detect`, `unprotect` or `delete`;
default `detect`) and then the optional filters: `-vmName`, `-vmType`
(`template|replica|parent`), `-host`, `-datastore`, `-domain`, and
`-includeFolders`. `delete` goes through the destructive confirmation.

**`9` IcMaint — drain a host of parent VMs** `[destructive]` — puts one ESXi
host into instant-clone maintenance mode. Prompts for vCenter server, vCenter
user (UPN form), whether to skip certificate verification, the ESXi host name
**exactly as vCenter shows it** (an IP address is refused), and `ON` or `OFF`.
`ON` deletes the `cp-parent` VMs on that host and stops it accepting new
instant clones; pools that need a parent there re-create one after you set it
`OFF`. Use it before ESXi host maintenance, and remember to turn it back off.

IcMaint asks **"Please enter vCenter Password"** itself and reads it from the
console, so the toolkit hands it the console rather than capturing its output.
That means the process log for an IcMaint run holds the command line and exit
code but not the output, and it cannot run from `-Task`. For several hosts, use
item `18`.

### POOL AND MACHINE DATABASE

**`10` Database check and repair menu** — see the next section. The label shows
which utility this build has.

**`23` Orphaned machine records (pae-VM) cleanup** — finds machine records in
ADAM that neither Horizon nor vCenter knows about, in one pool, several, or all
(the default). Removes the ones you pick, after you confirm provisioning is
disabled, an ADAM backup, and a typed `DELETE`. Try item `10` first. See
[the pae-VM sub-menu](#the-orphaned-machine-records-pae-vm-sub-menu).

### REPORTING

**`11` REST API inventory and problem machines** — prompts for the Connection
Server FQDN, the Horizon admin domain and credentials, and whether to skip
certificate validation. Tries API versions `v1`–`v8` and uses the first that
answers, pages through `HAS_MORE_RECORDS`, and writes:

- `Results\api-pools_<stamp>.csv`
- `Results\api-machines_<stamp>.csv`
- `Results\api-problem-machines_<stamp>.csv` and `.txt`
- `Results\api-inventory_<stamp>.json`

The `.txt` is a bare machine-name list — it is the input format that menu
item **10 → 8** (bulk removal) reads. Read-only.

**`12` vCenter orphan cross-reference report** *(PowerCLI)* — connects to
vCenter, enumerates `cp-*` VMs, cross-references them against Horizon, and
writes `Results\orphan-candidates_<stamp>.csv`. Every row carries a **Verdict**
column saying what it thinks the VM is — an internal instant-clone object to
compare against the `iccleanup` list, a candidate orphaned desktop to verify, or
a VM that isn't in ADAM but was created less than *New-VM grace* days ago and is
**probably still provisioning**. Sort by `Verdict` and read that last group
first; it is the one that looks alarming and usually isn't. Read-only. Needs
PowerCLI; without it the task says so and stops.

### TOOLS AND HOUSEKEEPING

**`13` Run any Horizon utility with custom arguments** — pick a utility from
the discovered list, optionally see its help first, then type an argument
string. Arguments that look state-changing trigger the destructive
confirmation. This is the escape hatch for anything in the tools folder without
a sub-menu of its own. `vdmadmin.exe` (item `20`), `lmvutil.cmd` (item `21`) and
`vdmutil.cmd` (item `22`) have their own.

**`14` Log folder maintenance** — shows a per-folder file count and size table,
lets you change the retention setting, then offers to zip content older than
the cutoff into `Archive\logs-archived_<stamp>.zip` and delete the originals,
and to delete old archives. Also offers to open the folder in Explorer.

**`15` Full guided maintenance run** — walks steps 1–8 as yes/no questions, in
the order you'd actually want them: prereq check → ADAM backup → service health
→ ADAM/LDAP health → REST inventory → database scan → instant-clone listing →
vCenter orphan report. The first six default to **yes**, the last two to
**no**. Answer `n` to skip a step.

**`16` Settings** — see [Settings](#settings).

**`17` Session summary so far** — what this session has done, the pass/fail
tallies, and where the logs are.

### HOST PATCHING, UPGRADE AND ADMIN CLI

**`18` Parent VM and ESXi host maintenance** — a sub-menu: the *Disable
ParentVMs* guidance, a host report, and IcMaint `ON`/`OFF` across a list of
hosts. See [the sub-menu](#the-parent-vm-and-esxi-host-sub-menu).

**`19` Horizon Advisor pre-checks** — finds `Start-HorizonAdvisor.ps1` and runs
it. See [Horizon Advisor](#horizon-advisor).

**`20` vdmadmin command-line administration** — every documented `vdmadmin`
command option, `-A` to `-X`. See [the vdmadmin sub-menu](#the-vdmadmin-sub-menu).

**`21` Cloud Pod Architecture administration** — `lmvutil.cmd`: pod federation,
sites, global entitlements, home sites. See [the lmvutil sub-menu](#the-lmvutil-sub-menu).

**`22` True SSO and URL content redirection** — `vdmutil.cmd`: enrollment
servers, connectors, authenticators and URL redirection settings. See
[the vdmutil sub-menu](#the-vdmutil-sub-menu).

---

## The database check and repair sub-menu

Menu item `10`. Everything here runs `horizondbchk.cmd` — the name KB 2118050
uses. If that file is not there the toolkit tries `horizondbcheck.cmd`, then
`viewdbchk.cmd` (older VMware-branded builds), and shows the one it found in the
heading. File-name case doesn't matter: `horizonDbcheck.cmd` is found too.

| Key | Does | Utility switch |
|---|---|---|
| `1` | Show the utility help, captured to a process log. Blank = the command list; or name one command, e.g. `scanMachines` | `--help [--commandName]` |
| `2` | Scan all machines and auto-repair | `--scanMachines` |
| `3` | Find a desktop pool or farm | `--findDesktop` |
| `4` | Find a machine | `--findMachine` |
| `5` | Disable a pool — stops provisioning | `--disableDesktop` |
| `6` | Enable a pool | `--enableDesktop` |
| `7` | Remove **one** machine from the database `[destructive]` | `--removeMachine` |
| `8` | Remove **many** machines from a list file `[destructive]` | `--removeMachine` per name |
| `9` | Guided stuck-pool repair | the sequence below |
| `10` | Preset: scan every pool, remove up to 1000 without per-machine prompts `[destructive]` | `--scanMachines --limit 1000 --force --verbose` |
| `0` | Back | |

**Pool and machine names are the Horizon IDs, not the display names, and they
are case-sensitive.** Use `3` and `4` first if you aren't sure of a name.

### `2` Scan all machines and auto-repair

Prompts for:

- **a single pool or farm to limit to** (blank = all)
- **`--limit`**, the maximum machines to remove this pass. Blank uses the
  utility's own default, which is **1**. Set it deliberately.
- **`--force`** — skip the per-machine confirmation. With a `--limit` of N this
  removes up to N machines *without asking about any of them*. The prompt
  spells out the number.
- **`--noErrorCheck`** — report inconsistencies without probing vCenter and AD
- **`--verbose`**

Findings are written to `Results\dbchk-findings_<stamp>_scanMachines.txt`.

> **`--scanMachines` will not clear a machine in "Deleting" state.** That is
> documented utility behaviour, not a toolkit limitation. Those machines are
> reported so a human can deal with them — usually with `--removeMachine`
> (key `7`) once you've confirmed the VM is genuinely gone from vCenter.

### `7` Remove one machine

Prompts for the machine name, the owning pool (optional — blank lets the
utility find it), and then `--force` and `--noErrorCheck`. If you don't add
`--force`, the toolkit answers the utility's own per-machine prompts for you;
either way you first have to clear the destructive confirmation.

**This deletes the database record only. The VM itself stays in vCenter** — use
`iccleanup` or delete it by hand afterwards.

### `8` Remove many machines

Reads a plain-text list, one machine name per line; `#` comments and blank
lines are ignored. See [`Samples\machines-to-remove.txt`](Samples/machines-to-remove.txt)
for the exact format and the name form to use. Prompts for the owning pool,
then requires you to type **`REMOVE`** — not `YES` — because this one runs a
loop. Each name gets its own `--removeMachine ... --force` run and its own
process log.

### `9` Guided stuck-pool repair

The sequence for a pool that is stuck and won't provision. Prompts for the pool
name, shows you the plan, then asks before each step:

1. Back up ADAM *(default yes)*
2. Find the pool — `--findDesktop`
3. Disable the pool *(default yes)* — provisioning stops
4. Scan and auto-repair the machines in it *(default yes)*
5. Remove specific machines that are still stuck *(default no)*
6. Re-enable the pool *(default yes, and forced if step 3 disabled it)*

Step 6 is the one to not skip. If you disabled a pool and walked away, users
can't get new sessions from it.

### `10` Preset scan

Runs exactly this, with no prompts that could change it:

```bash
horizondbchk.cmd --scanMachines --limit 1000 --force --verbose
```

No `--desktopName`, so every pool is scanned. `--force` means the utility
removes up to 1000 inconsistent machine records **without asking about any of
them**, so the typed `YES` confirmation before it is the only gate. Take the
ADAM backup (item `2`) first. Machines in "Deleting" state are still not
removed. A clean run prints `Found 0 machine(s) with errors` and is recorded as
**Pass**.

The spelling was checked against horizondbchk 8.18.0 (Horizon 2603):
`--limit` and `--force` belong to `--scanMachines`, `--verbose` is a global
option, and `--noErrorCheck` only exists on `--removeMachine`. There is no
`--cleanPool` or `--poolId` switch.

---

## The parent VM and ESXi host sub-menu

Menu item `18`.

Horizon Console's **Settings → Servers → vCenter Servers → More → Disable
ParentVMs** switches parent VMs off for a whole vCenter. There is no REST API
call or command-line equivalent for that setting, so the toolkit cannot flip it
for you. What it can do is the per-host, documented route for patching ESXi
hosts that run instant clones: `IcMaint.cmd`.

| Key | Does |
|---|---|
| `1` | Explains the options: the Console setting, IcMaint per host, and the KB 80369 cluster attribute. Also notes that from Horizon 2306 no parent VM is created by default; one appears only when a host runs 12 or more VMs from the same pool. |
| `2` | Host report *(PowerCLI)*: per host, the connection state, the number of `cp-parent` VMs, the `InstantClone.Maintenance` annotation and the cluster's `InstantClone.SkipMaintenance`. Written to `Results\parentvm-hosts_<stamp>.csv`. Read-only. |
| `3` | `IcMaint -maintenance ON` for one or more hosts `[destructive]`. Type `DISABLE` to confirm. |
| `4` | `IcMaint -maintenance OFF` for one or more hosts. |
| `5` | Set or clear `InstantClone.SkipMaintenance` on a cluster *(PowerCLI)* — the KB 80369 opt-out. Typed confirmation. |
| `0` | Back |

For `3` and `4` the host list comes from typing names, a text file (one per
line, `#` comments allowed), or the host report. IP addresses are refused and
duplicates dropped. From the report, `ON` picks connected hosts that have
parent VMs and `OFF` picks hosts whose maintenance annotation is set; hosts in
a cluster with `SkipMaintenance = 1` are left out with a warning.

Each host gets its own IcMaint run, and IcMaint asks for the vCenter password
each time. If one host fails you are asked whether to carry on; the default is
to stop. Under `-DryRun` the command lines are logged and nothing runs.

---

## Horizon Advisor

Menu item `19`. Horizon Advisor is a separate Omnissa download. The toolkit
looks for `Start-HorizonAdvisor.ps1` in the **Horizon Advisor path** setting
(**16 → A**), beside the script and in its parent folder, and in your Downloads
folder, including one folder down in each. If
it finds only the `.zip` it tells you to extract it, and does not extract it
for you.

| Key | Does |
|---|---|
| `1` | Opens Advisor's own menu (Pre-Check, AD LDS Ops, Secure Gateway). |
| `2` | Unattended pre-check: `-Flow precheck -Validation server\|activedirectory\|vcenter\|ldap\|all`. Prompts for what that validation needs: target Horizon version (default `2603`), AD FQDN, vCenter FQDN and version, and optionally the Horizon admin user and domain and `-AcceptSelfSignedCertificate`. |
| `3` | `-Help` |
| `4` | Lists pre-check reports in `%ProgramData%\Omnissa\Horizon\logs\HorizonAdvisor\PreCheckReports`, newest first. |

**The admin password is never passed on the command line.** Advisor prompts for
it itself. Advisor is written for Windows PowerShell 5.1, so the toolkit runs it
in `powershell.exe` when that exists. If the script is marked as downloaded from
the internet, the toolkit says so; checking the Omnissa signature and running
`Unblock-File` is up to you, and it never bypasses the execution policy. Exit
code `0` is recorded as Pass.

---

## The vdmadmin sub-menu

Menu item `20`. One letter per `vdmadmin` command option, following *Horizon 8
Administration — vdmadmin Command Usage*:

| Key | Option | Examples of what it offers |
|---|---|---|
| `A` | Agent | status, version, log level, log files, DCT bundle, IP address override |
| `F` | Foreign security principals | update one user or all `[changes AD]` |
| `H` | Health monitors | list, one monitor, one instance (always XML) |
| `I` | Reports and events | list reports, run a report as XML or CSV, Syslog-format event logging |
| `L` | Dedicated machines | assign, unassign by machine or by user |
| `M` | Machines | information by machine, user or pool; mark for space reclamation |
| `N` | Domain filters | list, active, add, remove, remove all |
| `O` / `P` | Unentitled users | machines / policies, as text, XML or HTML |
| `Q` | Kiosk clients | defaults, list, add, update, remove, remove all, enable, disable |
| `R` | First user | agents before 5.1 only |
| `S` | Connection Server entry | remove a decommissioned server `[destructive]` |
| `T` | Secondary credentials | list, remove, remove all |
| `U` | User | entitlement and machine information |
| `V` | Machine lock | unlock or lock, by pool and machine or by vCenter path |
| `X` | LDAP | collisions, schema collisions, resolve, seize schema master |
| `?` | | authentication, safety and what is not offered |

**Read-only forms run straight away**, even under `-DryRun`, and save their
output in `Results\vdmadmin_<option>_..._<stamp>` as `.txt`, `.xml`, `.csv` or
`.html`. **Anything that changes state needs a typed confirmation.** `YES` for
most; `CLEAR`, `REMOVE ALL`, `RESOLVE` or `SEIZE` for the wide ones; the server's
own name for `-S`. `-S` refuses to remove the server you are running on.

**Authentication.** Every form asks whether to authenticate as another
administrator. If yes, it uses `-b <user> *`, so vdmadmin prompts for the
password itself. The run is then attached to the console and its output is not
captured. `-R` and `-T` do not take `-b`.

**Not offered**, because they put a password on the command line:
`-Q -password`, `-T -domainauth -add/-update`, and `-I -eventSyslog` with
`-user`/`-password`. Run those yourself if you need them.

The published syntax has a few mistakes: `-getDCT` and `-outfile` shown joined,
`-domain` and `-clientid` joined, `-markForSpaceReclamation` spelled two ways,
`-H` missing `-xml`, `-I -report` missing the required format, and `-T` shown
with `-b`. The toolkit uses the forms the utility actually accepts.

---

## The lmvutil sub-menu

Menu item `21`, following *Horizon Cloud Pod Architecture — lmvutil command
options*. Run it on a Connection Server in the pod you are administering.

**Account first.** The sub-menu asks once for an administrator user name (the
bare name, no `DOMAIN\` or `@`) and a domain, which defaults to your own. Every
command then runs as `lmvutil.cmd --authAs <user> --authDomain <domain>
--authPassword "*"`, so lmvutil prompts for the password itself. Press `K` to
change the account.

| Key | Area | What it offers |
|---|---|---|
| `F` | Pod federation | initialize, update pod name or description, unjoin, eject a pod, uninitialize |
| `S` | Sites | list, create, edit, assign a pod to a site, delete |
| `G` | Global entitlements | list, create, update, delete — desktop or application |
| `P` | Pool associations | list, add, remove a pool (by pool ID) |
| `U` | Users and groups | list entitlements by user, group or entitlement; add or remove a user or group |
| `H` | Home sites | create, delete, show for a user or group; resolve a user's effective home site |
| `L` | Listings | pods, sites, global entitlements, application entitlements, user assignments |
| `C` | Global Data Layer certificate | create and activate a pending certificate |
| `K` | | change the administrator account |
| `?` | | authentication, safety and what is not offered |

**Every run is attached to the console** because lmvutil reads the password
there, so output is shown but not saved to `Results\`. The command line, with
`"*"` in place of the password, is in the process log. Nothing runs under
`-Task`.

**Read-only forms run straight away**, even under `-DryRun`. **Changes need a
typed phrase**: `UNINITIALIZE`, `UNJOIN`, `EJECT`, `DELETE` or `ACTIVATE` for the
wide ones and `YES` for the rest.

**Not offered:** `--join`, because it takes the remote pod's password as
`--password`. Join a pod from Horizon Console, or run `lmvutil --join` yourself.

The published syntax spells `--deleteSite --sitename` in lower case; the
toolkit uses it as written. A global desktop entitlement needs `--isDedicated`
or `--isFloating` and a `--scope` of `ANY`, `SITE` or `LOCAL`.

---

## The vdmutil sub-menu

Menu item `22`, following the True SSO command-line reference and *Managing URL
Content Redirection Settings*. The account prompt, `K` and `?` work exactly as
in the lmvutil sub-menu.

| Key | Area | What it offers |
|---|---|---|
| `E` | True SSO enrollment servers | list all, list one, list one for a domain, add, remove |
| `C` | True SSO connectors | list, create, edit, delete |
| `A` | SAML authenticators | list, show one, set True SSO mode (`ENABLED`, `ALWAYS`, `DISABLED`) |
| `U` | URL content redirection | list, read, create, update, delete, enable, disable, add or remove a user or group |

Enrollment servers must be fully qualified names. Creating a connector needs a
template, a primary enrollment server, at least one certificate authority and a
mode. **Changes need a typed phrase**: `DELETE` for connector and URL setting
deletes, `REMOVE` for removing an enrollment server, `YES` otherwise.

The documented syntax removes a group from a URL setting with
`--removeGroupURLSetting --userGroup`, while adding one uses `--groupName`. The
toolkit follows the documentation.

---

## The orphaned machine records (pae-VM) sub-menu

Item `23`. Every desktop or RDS host in a pod has a `pae-VM` object under
`OU=Servers` in ADAM. When a delete goes wrong the object can outlive both the
Horizon machine and the vCenter VM. Deleting ADAM objects by hand is not a
supported procedure, so **run `horizondbchk` (item `10`) first** and use this
only for what it leaves behind. If in doubt, open a case with Omnissa.

Run it on a Connection Server, elevated, as an account that can read and write
ADAM. It reads the pod's own instance on `localhost:389`.

| Key | Does |
|---|---|
| `S` | Scan. Finds the Horizon partition and checks the schema, reads the `pae-VM` records and pool membership, asks which pool, asks you to confirm the accounts can see everything, then reads the Horizon REST inventory (machines and RDS servers, all pages) and one or more vCenters through PowerCLI. Writes `Results\paevm-orphans_<time>.csv`. Changes nothing. |
| `V` | Shows the last scan again. |
| `R` | Removes orphans from the last scan. **Destructive.** |
| `?` | How it decides, and the order to do things in. |
| `0` | Back. |

### What the scan checks before it reads a record

Nothing about the directory layout is assumed. Each scan reads it from the
server first:

1. **The partition.** The scan reads RootDSE and takes the naming context that
   really holds both `OU=Servers` and `OU=Server Groups`. On older pods that is
   `DC=vdi,DC=vmware,DC=int`; from Horizon 2503 new installs use
   `DC=vdi,DC=horizon,DC=internal`. Both work. The schema and configuration
   partitions are never considered. If two contexts hold both OUs, the one whose
   name starts `DC=vdi,` is used. The scan stops if none holds both, if more
   than one is still left, or if any of the checks fails. It does not fall
   back to a guess.
2. **The schema.** In the schema partition RootDSE names, the scan looks up
   the classes `pae-VM` and `pae-ServerPool` and the attributes `cn`,
   `whenCreated`, `pae-DisplayName`, `ipHostNumber`, `pae-MOID`, `pae-VmPath`
   and `pae-MemberDN`. It looks them up by `lDAPDisplayName` and checks each
   one is a class or an attribute as expected.
   - **Scan stops:** there is no `pae-VM` class, or the schema can't be read.
   - **Report only (`R` refused):** anything else on that list is missing.

   The schema master (`fSMORoleOwner`) is logged for reference. Nothing here
   changes the schema.

### Choosing a pool

After the records are read, the scan lists every pool (`pae-ServerPool` under
`OU=Server Groups`) with how many records it holds.

| Type | Scans |
|---|---|
| Enter or `A` | All pools. |
| `2`, or `1,3,5-7` | Those pools. |
| `N` | Records that no pool lists. |
| `2,N` | Both of the above. |

A pool's members come from its `pae-MemberDN` values. When a pool has more
values than the server returns in one read, the rest are read in ranges, so a
large pool is never cut short.

Horizon and vCenter are still read in full whatever you pick, so a machine
that moved to another pool is not mistaken for an orphan. `R` offers only the
records in the scope you scanned.

If pool membership can't be read, the scan covers all pools and is a report
only. Unattended runs always scan all pools.

### How a record is classed

A record is kept if any of these match:

- its `cn` matches a Horizon machine or RDS server id;
- any of its names matches a Horizon machine or RDS server. The names are the
  display name, `ipHostNumber`, and the last part of its VM path;
- its names or its MoRef match a VM in any vCenter you added.

An `ipHostNumber` that is an IP address rather than a host name is not used as
a name.

A record is also kept if:

- it has no name at all. It is listed for review and never removed.
- it was created inside the grace period (`OrphanAgeDays`, default 1).
  `whenCreated` is UTC, and so is the cutoff.

Only what is left is an **ORPHAN**. A record whose VM is in vCenter but not in
Horizon is a job for `horizondbchk`, not this.

The CSV and the screen list the records in the same order: orphans first,
numbered `1`, `2`, `3`… in the `No` column. The other columns are
`DisplayName`, `IpHostNumber`, `Pool`, `PoolId`, `WhenCreated`, `Orphan`,
`Verdict`, `InHorizon`, `InVCenter`, `NoName`, `MOID`, `VmPath`, `CN`, `DN`
and `PoolDN`.

Before it reads the inventories, the scan asks you to confirm the accounts can
see everything:

- The Horizon account has `MACHINE_VIEW` on every pool's access group.
- It has `MACHINE_VIEW` or `POOL_VIEW` on every farm's access group.
- It has `GLOBAL_CONFIG_VIEW` if there are unmanaged machines.
- Every vCenter account can see every VM.

The default is no. Answering no makes the scan a report only, because a scoped
account hides machines and hidden machines look orphaned.

The scan asks after each vCenter whether to add another. **Add every vCenter
the pod uses**, or machines on the ones you skipped look orphaned.

### When removal is refused

`R` refuses, and tells you why, when:

- **There is no usable scan.** There is no scan in this session, or the last
  one is more than 60 minutes old. Starting a new scan throws away the
  previous one, so a scan that fails or that you stop leaves nothing to
  remove from.
- **The scan is not trusted.** Any of these makes it a report only:
  - Something other than `pae-VM` is missing from the schema.
  - Pool membership couldn't be read.
  - You didn't confirm the accounts can see everything.
  - The REST login failed.
  - A REST page failed, or returned something that isn't JSON.
  - Horizon returned nothing.
  - A vCenter connection or `Get-VM` failed, or a vCenter returned no VMs.
  - No vCenter was added.
  - The CSV couldn't be written.
- **The run is `-DryRun` or unattended.** Under `-DryRun` each record is
  logged as `DryRun`.

### What removal does

1. **Pick the records.** Type numbers from the `No` column (`1,3,5-7`), or `A`
   for all. Blank cancels. A number that isn't in the list is refused and you
   are asked again.
2. **Confirm provisioning.** If any chosen record belongs to a pool, you are
   asked whether provisioning is disabled on those pools. The default is no,
   and no stops here with nothing deleted. The published manual cleanup
   disables provisioning before it deletes machine records.
3. **Type `DELETE`.**
4. **Backup.** Runs `vdmexport` to
   `Exports\adam-backup_<server>_paevm_<time>.ldf`. If the export fails or is
   under 1 KB, nothing is deleted.
5. **Delete, one record at a time.** Before each delete the record is checked
   again. Its DN must be directly under `OU=Servers`, its object class must
   include `pae-VM`, and it must have no child objects. Only that single
   object is deleted, never a tree. A failure is logged and you're asked
   whether to carry on.
6. **Log.** Every delete is a `Changed` line in the results log.

Nothing else in ADAM is changed. The pools' `pae-MemberDN` values are not
edited; the published procedure doesn't include that step.

Afterwards:

1. Re-enable provisioning.
2. Run item `10` (`--scanMachines`).
3. Check the pools in Horizon Console.
4. Remove the Active Directory computer accounts of deleted machines that are
   still there.

To undo, restore the backup. Treat this as a last resort: Omnissa documents it
as a full LDAP restore, not a per-record undo. The export is encrypted with the
data recovery password, so it is decrypted first:

```
vdmimport -d -p <data recovery password> -f <file> > decrypted.LDF
vdmimport -f decrypted.LDF
```

The documented procedure around those two commands is: uninstall every
Connection Server (and its AD LDS Instance VDMDS), install one Connection
Server, stop the Horizon Connection Server service, decrypt and import,
uninstall and reinstall the Connection Server package, check Horizon Console,
then reinstall the replicas. See "Restoring Horizon Connection Server
Configuration Data" in Horizon Administration.

---

## Common jobs

### "I have orphaned replicas and templates in vCenter"

1. Item `2` — back up ADAM.
2. Item `6` — capture a listing. Answer **yes** to `--detect` to see only the
   groups with a missing priming tag or snapshot. Read
   `Results\iccleanup-groups_<stamp>.txt`.
3. Item `12` — if PowerCLI is available, cross-reference against vCenter.
   Compare with the `ldap-machines` CSV from item `4`.
4. Item `5` — interactive session. `list`, confirm the index you want, then
   `delete -I <n>`. One index at a time. Not `--all`.
5. Verify in vCenter that the objects are gone.

### "A pool is stuck provisioning"

Item `10` → `9`, the guided repair. Take the ADAM backup it offers.

### "Machines are stuck in Deleting state"

`--scanMachines` won't clear those. Confirm in vCenter that the VM is actually
gone, then item `10` → `7` per machine, or build a list and use `10` → `8`.

### "Horizon has machine records for VMs that no longer exist anywhere"

1. Item `10` → `2` or `10` — let `horizondbchk` fix what it can.
2. Item `23` → `S`. Pick the pool (or Enter for all), confirm the accounts see
   everything, and add every vCenter. Check the scan says `trusted=True`.
3. Read the CSV. Check a few of the orphans by hand.
4. Disable provisioning on the pools concerned in Horizon Console.
5. `23` → `R`, pick them by `No`, confirm provisioning is off, type `DELETE`.
6. Re-enable provisioning, then run item `10` again.

### "I want to know what's broken without changing anything"

```bash
pwsh -File .\Invoke-HorizonMaintenance.ps1 -DryRun
```

Then items `1`, `4`, `11`, `12`, and `10` → `2`. All read-only; the scan's
repair half is skipped and logged.

### "I need to patch an ESXi host that has instant-clone parents on it"

1. Item `18` → `2` — host report, to see which hosts hold parent VMs.
2. Item `18` → `3` — `IcMaint ON` for the host (or `9` for a single host).
3. Check in vCenter that the `cp-parent` VMs are gone, then patch the host.
4. Item `18` → `4` — `IcMaint OFF`.

Before upgrading Horizon itself, run item `19` → `2` and read the pre-check
report.

### "I want a weekly health snapshot"

See the next section.

### "Something went wrong and I need to show someone"

`instantclonelogs\Sessions\` has the transcript, `Process\` has the exact
command line and full output of every utility invocation, and `Errors\` has
just the errors. Zip the whole `instantclonelogs` folder.

---

## Unattended and scheduled runs

`-Task` runs one task and exits:

```bash
pwsh -NoProfile -File .\Invoke-HorizonMaintenance.ps1 -Task ServiceHealth -NoBanner
```

| Task | Equivalent |
|---|---|
| `Menu` | the interactive menu — the default |
| `PrereqCheck` | item 1 |
| `AdamBackup` | item 2 |
| `ServiceHealth` | item 3 |
| `LdapCheck` | item 4 |
| `ApiInventory` | item 11 |
| `OrphanReport` | item 12 |
| `LogMaintenance` | item 14 |
| `DbChkScan` | `horizondbchk --scanMachines` |

### Any `-Task` run is non-interactive by design

The toolkit only treats a session as interactive when it starts with
`-Task Menu` on an interactive desktop. So an unattended run:

- prompts for nothing and takes the default answer everywhere, and
- **refuses every destructive action outright**, recording it as
  `Skipped: destructive action blocked (non-interactive)`.

That is what makes the reporting and backup tasks safe to schedule. It is also
why scheduling `DbChkScan` produces a *report* of what needs repairing rather
than performing the repair, and why scheduling a cleanup task would only
produce a log full of skips. Interactive repair is a deliberate design choice,
not an oversight.

The tasks worth scheduling: `ServiceHealth`, `LdapCheck`, `AdamBackup`,
`PrereqCheck`, `LogMaintenance`, and `ApiInventory` / `OrphanReport` if you
want the inventory CSVs on a schedule. `ApiInventory` and `OrphanReport` need
credentials, so they only work unattended if the defaults in `config.json`
cover everything they would otherwise ask for.

### Exit codes

| Code | Meaning |
|---|---|
| `0` | ran, no errors logged |
| `1` | ran, at least one error was logged |
| `2` | the log tree could not be created — nothing ran |

`Last Run Result` in Task Scheduler is therefore a real health signal, not just
"did PowerShell start".

### Registering the tasks

[`Samples\Register-NightlyHealthTask.ps1`](Samples/Register-NightlyHealthTask.ps1)
registers one daily task per reporting task, staggered, running as SYSTEM by
default:

```bash
.\Samples\Register-NightlyHealthTask.ps1 -ScriptPath C:\Admin\HorizonMaintenance\Invoke-HorizonMaintenance.ps1
```

It validates the task names you ask for against the generated script's own
`[ValidateSet(...)]`, refuses `Menu`, supports `-WhatIf`, and takes
`-Unregister` to remove them again. Run it elevated.

---

## Where the output goes

Everything lands under `instantclonelogs` beside the script, or wherever
`-LogRoot` points:

```
instantclonelogs\
  config.json      your settings, written on exit. No secrets, ever.
  Sessions\        session_<stamp>_<server>.log   one transcript per run
  Process\         <stamp>_<nnn>_<label>.log      one per utility invocation:
                                                  command line, exit code,
                                                  full captured output
  Results\         results_<stamp>_<server>.log   the pass/fail record
                   plus the report files below
  Errors\          errors_<stamp>_<server>.log    errors and warnings only
  Exports\         adam-backup_<server>_<stamp>.ldf
  Archive\         logs-archived_<stamp>.zip      what log maintenance moved
```

Report files written into `Results\`:

| File | From |
|---|---|
| `ldap-machines_<stamp>.csv` | item 4 |
| `iccleanup-groups_<stamp>.txt` | items 6, 7 — written by the utility itself |
| `iccleanup-objects_<stamp>.txt` | items 6, 7 — fallback, scraped from the captured output |
| `dbchk-findings_<stamp>_<operation>.txt` | the database sub-menu |
| `api-pools_<stamp>.csv` | item 11 |
| `api-machines_<stamp>.csv` | item 11 |
| `api-problem-machines_<stamp>.csv` / `.txt` | item 11 |
| `api-inventory_<stamp>.json` | item 11 |
| `orphan-candidates_<stamp>.csv` | item 12 |

### No secrets are written anywhere

Passwords are prompted for, held in a `SecureString` and zeroed after use.
Where one has to be handed to a utility it goes over stdin, and the process log
records only `Stdin : N scripted line(s)` — never the content. A REST API
bearer token lives in memory for the session and never reaches a log file or
the config. `config.json` has no key for a password, on purpose.

---

## Reading the logs

**Session log** — the narrative. Levels are `INFO`, `STEP`, `OK`, `WARN`,
`ERROR`, `DEBUG`, `INPUT`, `TOOL`. `TOOL` lines are what was launched.

**Process log** — one per utility invocation. The header gives the label, the
full command line, the working directory, the start time, and whether stdin was
the console or how many scripted lines were sent (`Stdin : 7 scripted line(s)`
— the count only, never the content). Then the complete captured stdout and
stderr, then the exit code. This is the file to read when a utility did
something you didn't expect, and the file to attach to a support case.

**Results log** — one line per checked item, with a status of `Pass`, `Fail`,
`Warn`, `Info`, `Skipped`, `Changed` or `DryRun`. `Skipped` means a
confirmation was declined or a non-interactive session refused it; `DryRun`
means it would have happened.

**Errors log** — `WARN` and `ERROR` only. Start here on a scheduled run that
exited `1`.

Useful one-liners:

```bash
Get-Content .\instantclonelogs\Errors\*.log -Tail 40
```

```bash
Get-ChildItem .\instantclonelogs\Process\ | Sort-Object LastWriteTime -Descending | Select-Object -First 5
```

```bash
Import-Csv .\instantclonelogs\Results\api-problem-machines_*.csv | Group-Object PoolName -NoElement
```

---

## Settings

Menu item `16`. Saved to `instantclonelogs\config.json` when you leave the
settings screen and again when the session exits.

| | |
|---|---|
| `1` Tools folder | Override auto-discovery. Validated, and re-runs the utility inventory. |
| `2` Dry-run mode | Toggle it mid-session. |
| `3` Default vCenter | Pre-fills the vCenter prompts. |
| `4` Default vCenter user | UPN form. |
| `5` Default API server | The Connection Server for the REST inventory. |
| `6` Default API domain | NetBIOS or FQDN. |
| `7` Log retention (days) | Used by log maintenance. Default 90. |
| `8` New-VM grace (days) | Used by the orphan report and item `23`. Default 1. **Orphan report:** a VM missing from ADAM but newer than this is reported as "probably still provisioning" rather than as an orphan, and still appears in the CSV. **Item `23`:** a `pae-VM` record created less than this many days ago is never an orphan. The check uses `whenCreated`, which is UTC. |
| `9` Re-run tool discovery | After installing or patching Horizon. |
| `0` Back | Saves. |

You can pre-seed the file instead of clicking through: copy
[`Samples\config.sample.json`](Samples/config.sample.json) to
`instantclonelogs\config.json` and edit it. Keys the toolkit doesn't recognise
are dropped on read, so a stale file can't inject anything.

---

## Troubleshooting

**"The term ... is not recognized" / it refuses to start**
You're in Windows PowerShell 5.1. Use `pwsh`, not `powershell`.

**"FATAL: ..." and exit code 2**
The log tree couldn't be created. Point `-LogRoot` somewhere writable.

**Item 1 says the tools folder was not found**
Auto-discovery checks the registry, then the Horizon service's own binary path,
then the well-known install locations —
`C:\Program Files\Omnissa\Horizon\Server\tools\bin` on 2603, and
`C:\Program Files\VMware\VMware View\Server\tools\bin` on a server upgraded
from a VMware-branded release — then a bounded directory scan. If your install
is somewhere unusual, pass `-ToolsPath 'D:\Horizon\Server\tools\bin'` or set
it in **16 → 1**.

**Item 1 says "Database check utility: FAIL"**
None of `horizondbchk.cmd`, `horizondbcheck.cmd` or `viewdbchk.cmd` is in the
tools folder it found. See what is really there:

```powershell
Get-ChildItem 'C:\Program Files\Omnissa\Horizon\Server\tools\bin' -Filter '*db*'
```

If the utility is there under some other name, add an entry for it to
`Source\Data\tools.psd1` and to `Get-IcDbChkToolName`, then rebuild.

**Item 1 says "Elevated session: FAIL"**
Close the window and start PowerShell 7 with *Run as administrator*. Reporting
tasks will still work; the utilities won't.

**A utility reports an authentication failure**
Check the user form — vCenter wants UPN (`administrator@vsphere.local`), the
Horizon API wants a domain plus username. For the *scripted* `iccleanup` items
(6 and 7), some builds read the password from the console only and won't accept
a piped one; the toolkit detects this and tells you to use item `5` instead.

**A utility reports a certificate failure**
Re-run and answer **yes** to skipping certificate verification, or fix the
trust properly.

**"That switch isn't in the usage text"**
The toolkit reads each utility's own help output and warns before sending a
switch it can't find there. In an interactive session it asks whether to send
it anyway; unattended, it refuses. This is how it survives switch drift
between Horizon builds and between the VMware- and Omnissa-branded releases. If
you know the switch is right for your build, say yes — and check the process
log afterwards.

**`iccleanup` seems to hang, or a prompt appears late**
Output is buffered through PowerShell. Type anyway.

**A destructive action was "blocked (non-interactive)"**
You used `-Task`, or the session isn't a real console. That's the design — see
[Unattended and scheduled runs](#unattended-and-scheduled-runs). Run it from
the menu instead.

**The scan found machines it won't remove**
They're in "Deleting" state. `--scanMachines` skips those by design. Use
`--removeMachine` (key `7` or `8`).

**Nothing appears in `Results\` for a task**
Check `Errors\`. A task that failed early still logs why.

**"Console required to read passwords" / IcMaint, vdmadmin, lmvutil or vdmutil exits at once**
The utility reads the password from a real console. Run the toolkit in a
PowerShell 7 window, not the ISE, a remote job or `-Task`. For IcMaint,
`vdmadmin -b user *` and `lmvutil`/`vdmutil --authPassword "*"` the toolkit
already attaches the console; if it still fails, run the logged command line by
hand in `cmd.exe`. Keep the quotes round `"*"`, or the Java launcher expands it
into file names.

**"I was told to purge a stuck pool with ADSI Edit" / `--cleanPool`**
`horizondbchk` has no `--cleanPool` or `--poolId` switch, and the toolkit does
not edit ADAM directly. Use the guided repair (`10` → `9`) and `--removeMachine`;
take an ADAM backup first. Records that survive that can be removed with item
`23`.

**Item 23 stops with "no single naming context holds OU=Servers and OU=Server Groups"**
The log line lists the naming contexts the server returned. The usual causes:

- this isn't a Connection Server;
- the session isn't elevated;
- the `VMwareVDMDS` instance isn't running.

If it lists two Horizon-looking partitions, the scan refuses to choose between
them. Don't work around that; find out why the instance has both.

**Item 23 stops with "schema check: …"**
- **No `pae-VM` class:** this isn't the ADAM layout the cleanup was written for.
  Stop there.
- **Anything else missing:** the scan runs as a report only. Open a case with
  Omnissa before removing anything by hand.

**Item 23 says the scan is not trusted**
The reason is in the log line and the `Warn` result. Most often:

- the visibility question was answered no;
- the REST account can't see every pool (use an account with the privileges
  the question lists);
- a vCenter was skipped;
- PowerCLI isn't installed.

Fix it and press `S` again. `R` only works from a trusted scan less than an
hour old.

**REST login refused: "user name contains \ or @"**
Type the bare user name. The domain has its own prompt, and nothing is sent to
the server until both are right.

**Item 23 lists real machines as orphans**
The accounts are scoped, or a vCenter is missing from the scan. Don't remove
anything. Rescan with a full-rights account and every vCenter.

**Horizon Advisor is not found**
Extract the Advisor zip, then set its folder in **16 → A** (Horizon Advisor
path) or enter it when item `19` asks.

---

## What it will not do

Worth knowing, so you don't wait for a prompt that isn't coming:

- **It never deletes anything without a typed confirmation.** `YES` for most
  things, `REMOVE` for the bulk machine removal. Pressing Enter cancels.
- **It never stores a password**, and never writes one to a log or to
  `config.json`.
- **It never performs a destructive action unattended.** No `-Force` switch
  exists on the launcher, and no combination of arguments will get one past the
  non-interactive gate.
- **It doesn't delete VMs from vCenter when it removes a database record.**
  Those are two separate jobs; `--removeMachine` does the first,
  `iccleanup` does the second.
- **It doesn't filter anything out in advance.** There's no exclusion list —
  every destructive action is per-object and individually confirmed.
- **It can't flip *Disable ParentVMs* in Horizon Console.** That setting has no
  API or command-line equivalent; item `18` uses IcMaint per host instead.
- **It doesn't edit ADAM directly** (no ADSI Edit purges), with one exception.
  Item `23` deletes single `pae-VM` objects under `OU=Servers`, and only ones
  with no child objects. It deletes them one at a time, only from a trusted
  scan, and only after you confirm provisioning is disabled, a `vdmexport`
  backup is verified, and you type `DELETE`. It never edits pools or the
  schema.
- **It doesn't run the `vdmadmin` forms that take a password on the command
  line.**
- **Item `23` never removes certain records**: one with no name, one created
  inside the grace period, or one whose VM still exists in vCenter. It never
  deletes the VM itself.
- **Item `23` never guesses the partition.** If the directory doesn't show
  exactly one partition holding `OU=Servers` and `OU=Server Groups`, the scan
  stops.
- **It never launches `vdmexport` or `vdmimport` just to read their usage
  text**, because neither has a documented help switch. Both run only for a
  real backup.
- **It doesn't extract, unblock or bypass the execution policy for Horizon
  Advisor**, and never passes Advisor a password.
- **It doesn't join a pod with `lmvutil --join`**, which needs the remote pod's
  password on the command line, and `lmvutil`/`vdmutil` never run unattended.

---

## Building from source

Only relevant if you're changing the toolkit. The shipped `.ps1` is generated;
edit `Source\` and rebuild:

```bash
pwsh -File .\build.ps1
```

See [README.md](README.md) for the tree layout, what each build step checks,
and how to run the tests and the analyzer.
