<div align="center">

# rogue-bg-cleaner

**One-click cleanup + anti-resurrection monitoring for stubborn "rogue" background software on Windows.**

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-lightgrey)
![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-blue)
![Build](https://img.shields.io/badge/build-no%20build%20step-success)

**English** | [简体中文](README.zh-CN.md)

<img src="docs/assets/demo-report.gif" alt="Report mode — live read-only sweep" width="800"/>

<sub>Report mode on a real machine: grouped targets → four-surface autostart inventory → baseline diff → start-mode drift check. Read-only throughout.</sub>

Kills the background processes / services / autostart entries that Chinese consumer
software (Baidu Netdisk, Quark, WPS, QQ Music…) keeps resurrecting — then *watches*
the system so you know the moment anything comes back.

</div>

## Why

You delete the autostart entry, and it's back tomorrow. These programs survive through
**six distinct resurrection mechanisms** — self-repair rebuilds, updater double-registration
(Run key **and** hidden hourly scheduled task), autostart in registry hives that Task
Manager can't even see (`HKU\.DEFAULT`, `S-1-5-18`), boot-start services, parent-service
watchdogs, and app upgrades silently flipping service start modes back to `Auto`.

Deleting one visible entry is a losing game. `rogue-bg-cleaner` instead:

- **Removes whole groups atomically** — every trace a product leaves (processes, tasks, Run
  keys, services) is declared in one config group and cleared in a fixed order
  (process → task → Run key → service) so nothing re-registers mid-pass.
- **Watches for resurrection** — a full four-surface autostart inventory is snapshotted into
  a baseline; every later run diffs against it and reports **added / missing / changed** items.
- **Detects start-mode drift** — things you set to `Manual`/`Disabled` that an upgrade
  flipped back to `Auto` get flagged.
- **Never deletes blind** — read-only by default; evidence (`sc qc`, `reg export`, task XML)
  is exported *before* every deletion; a code-level redline list (Defender, firewall, WSL,
  1Password, audio stack, Windows Search, Lenovo Fn keys…) is refused at the action layer no
  matter what the config says.

## Quick start

Requires Windows 10/11 with built-in PowerShell 5.1+. Administrator recommended (full
inventory needs elevation; the `bat` self-elevates via UAC).

```powershell
git clone https://github.com/imsoso/rogue-bg-cleaner.git
cd rogue-bg-cleaner

# 1. Read-only sweep: what's running, what's registered, what drifted (zero writes)
powershell -NoProfile -ExecutionPolicy Bypass -File src\Cleanup.ps1 -Mode Report

# 2. Verify the pipeline end-to-end (plant → clean → verify → restore from evidence):
powershell -NoProfile -ExecutionPolicy Bypass -File src\Cleanup.ps1 -SelfTest
```

…or just double-click `流氓后台清理.bat` for an interactive menu (it self-elevates).

> Console output is currently Chinese (zh-CN). No build step, no dependencies.

### Recommended workflow

```text
Report          → see the current state (read-only)
Clean -Groups … → remove chosen groups (evidence exported, rollback-ready)
UpdateBaseline  → snapshot "this is how it should look"
… days later …
Report          → anything NEW vs baseline? anything drifted to Auto?
Disable         → interactively disable newly appeared items (reversible)
```

**Netdisk one-click shortcut**: create a Windows shortcut to `流氓后台清理.bat` with arguments `-Mode Clean -Yes -Groups baidu,quark` — double-click it after using Baidu Netdisk / Quark to kill their background processes and autostart entries. Main programs and shell (right-click) extensions stay untouched.

## CLI reference

```text
powershell -NoProfile -ExecutionPolicy Bypass -File src\Cleanup.ps1 [parameters]
```

| Parameter | Values | Description |
| --- | --- | --- |
| `-Mode` | `Report` / `Clean` / `UpdateBaseline` / `Disable` | Omit for an interactive menu |
| `-Yes` | switch | Skip per-group confirmations in `Clean` / `Disable` |
| `-Groups` | e.g. `quark,wps` | Restrict the run to specific target-group ids |
| `-SelfTest` | switch | Rollback drill: plant → clean → verify → restore → re-delete. Non-zero exit on failure |

`Disable` is deliberately reversible: Run-key values are removed only after `reg export`,
scheduled tasks are **disabled** (not deleted), services are set to `Disabled` (not deleted).

## How it works

```mermaid
flowchart LR
    A["流氓后台清理.bat<br/>UAC elevation shell"] --> B["src/Cleanup.ps1<br/>engine"]
    C["src/targets.json<br/>grouped disposal rules"] --> B
    B --> D[("Windows<br/>processes · services<br/>Run keys · scheduled tasks")]
    B --> E["data/baseline.json<br/>snapshot → diff → drift"]
    B --> F["logs/ · backups/<br/>audit log · rollback evidence"]
```

Inventory coverage — all four autostart surfaces, including the ones Task Manager hides:

| Surface | Scope |
| --- | --- |
| Run keys | 9 hives: HKCU/HKLM `Run` + `RunOnce`, Wow6432Node, Policies `Run`, `HKU\.DEFAULT`, `HKU\S-1-5-18` |
| Services | All services: state, start mode, delayed-auto flag, binary path, third-party classification |
| Scheduled tasks | All tasks incl. `Hidden=true` ones (by path and by name) |
| Startup folders | Per-user + common |

The six resurrection mechanisms and the safety model are documented in
[docs/design.md](docs/design.md).

## Adding your own targets

Everything is config-driven. A group in `src/targets.json`:

```jsonc
{
  "id": "quark",
  "category": "clean",              // clean | watch | accepted
  "notes": "updater double-registers HKCU Run key + hidden hourly task",
  "items": [
    { "type": "process", "match": "exact",  "pattern": "QuarkUpdater" },
    { "type": "service", "match": "prefix", "pattern": "QuarkUpdater", "action": "delete" },
    { "type": "runkey",  "match": "prefix", "pattern": "QuarkUpdaterTaskUser", "scope": "HKCU" },
    { "type": "task",    "match": "prefix", "pattern": "\\QuarkUpdaterUser\\", "scope": "taskpath" }
  ]
}
```

PRs adding groups are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md) for the schema
rules and the encoding hard-rules (bat = UTF-8 no BOM + CRLF, ps1 = UTF-8 **with** BOM).

## Safety model

- **Read-only by default.** `Report` never writes outside its own log.
- **Evidence before deletion.** `Clean` exports `sc qc` / `reg export` / task XML into
  `backups/<timestamp>/` before touching anything, so every step is rollback-ready.
- **Code-level redline.** Defender, firewall (`mpssvc`/`BFE`), Windows Search, SysMain, WSL,
  1Password, Realtek/Dolby/AMD audio chain, Lenovo Fn keys — refused in code, independent of
  `targets.json`, re-checked per action.
- **Unknown third-party Auto services are report-only** unless explicitly listed as `clean`.
- `data/baseline.json`, `logs/`, `backups/` are machine-local and git-ignored — your
  software inventory never leaves your machine.

## License

[MIT](LICENSE)
