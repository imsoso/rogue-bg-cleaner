# rogue-bg-cleaner · Design

Config-driven Windows cleanup engine for stubborn "rogue" background software, with
anti-resurrection monitoring (baseline diff + start-mode drift detection), hard redline
protection, and rollback evidence for every destructive action.

## 1. Goals and non-goals

**Goals**

| # | Goal | How |
| --- | --- | --- |
| G1 | Routine cleanup | Config-driven groups in `src/targets.json` covering processes, Run keys, scheduled tasks, services |
| G2 | Resurrection detection | Full autostart inventory → baseline snapshot → diff report (added / missing / changed), one-key disable of new items |
| G3 | Start-mode drift detection | Objects expected `Manual`/`Disabled` that got flipped back to `Auto` by an upgrade are reported |
| G4 | Auditability & rollback | Timestamped log per run; every deletion exports evidence (`sc qc`, `reg export`, task XML) to `backups/<timestamp>/` first |
| G5 | No collateral damage | Code-level redline (independent of config), whitelist discipline, unknown third-party Auto services are report-only, read-only by default |

**Non-goals**

- No resident real-time monitoring — this is a run-when-you-want tool.
- No defense against parent-service watchdog resurrection (a running manager service
  simply relaunches its updater; at the registry level there is nothing to remove).
  Such items belong in the `accepted` category.
- No repeated fighting of store-upgrade resets for apps that self-manage their service —
  accepted as known state, still surfaced by drift detection.
- No generic "memory optimization / boosting" (standby-list purging is an anti-optimization).

## 2. Resurrection mechanisms × countermeasures

Six ways these programs come back after being "removed", and what the engine does about each:

| # | Mechanism | Typical example | Countermeasure |
| --- | --- | --- | --- |
| 1 | Self-repair rebuild | Cloud-drive clients recreate their autostart Run key on next launch | Fixed disposal order — kill processes **first**, then tasks → Run keys → services — so nothing re-registers mid-pass; recurrence caught later by baseline diff |
| 2 | Updater double-registration | Updater writes both an HKCU Run key **and** a hidden hourly scheduled task | Group-based disposal: one group owns every trace; a single pass clears key + task together |
| 3 | Unconventional locations | Writing Run keys into `HKU\.DEFAULT` / `HKU\S-1-5-18` (invisible to Task Manager's startup tab) | Inventory covers non-standard hives (`Win32_StartupCommand` does not guarantee coverage) |
| 4 | Auto service on first launch / install | Vendor tools and IMEs installing services that start at boot | Third-party Auto-service enumeration; anything outside the baseline is reported before any action |
| 5 | Parent-service watchdog | A running management service relaunches its updater within seconds | Not disposable at registry level → `accepted` category; documented, monitored only |
| 6 | Store / app upgrade reset | An app upgrade flips its service start mode back to `Auto` (sometimes `Auto (Delayed)`) | Expected-start-mode drift detection; reported as known-accepted or drift, never fought blindly |

## 3. Disposal categories

Categories are set per group in `targets.json`; classification priority when inventorying is
`redline > target > system > thirdparty`.

- **clean** — actively disposed by `Clean` mode. If the software resurrects an item, the
  baseline diff catches it and you clean it again (or extend the group).
- **watch** — never touched proactively; only reported. Use `expected.startMode` to enable
  drift detection. Disposal requires explicit user action (`Disable` mode, interactive pick).
- **accepted** — user decided to live with it (e.g. an app-managed service). Recorded in the
  baseline as the *expected* state; changes are informational only, `Clean` refuses this group.
- **redline** — hard-protected in engine code, **not** in config, so a modified
  `targets.json` cannot override it. `Clean`/`Disable` re-check every single action against
  the redline list at the action layer as a final guard.

### Redline list (never touched, code-level)

- Services (substring match): Windows Defender family (`WinDefend`, `MsMpEng`, `MDCoreSvc`, `WdNisSvc`),
  firewall/kernel (`mpssvc`, `BFE`), indexing (`WSearch`, `SysMain`), WSL (`WSLService`),
  password manager (`1Password*`), audio chain (`RtkAudio*`, `RtkAudU*`, `Realtek*`, `Dolby*`, `AMD External Events*`),
  Lenovo Fn-key chain (`LenovoFnAndFunctionKeys*`, `FnHotkeyUtility`, `FnHotkeyCapsLKNumLK`).
- Run keys (value name or data substring): `RtkAudU`, `RtkAudio`, `Realtek`, `Dolby`, `AMD External`.
- Unknown third-party services in `Auto` start mode are **report-only** unless explicitly listed `clean`.

## 4. Inventory coverage (read-only)

Four autostart surfaces, enumerated in full on every run:

| Surface | Scope |
| --- | --- |
| Registry Run keys | `HKCU\Run`, `HKCU\RunOnce`, `HKLM\Run`, `HKLM\RunOnce`, `HKLM\Wow6432Node\Run`, `HKCU/HKLM\Policies\Explorer\Run`, `HKU\.DEFAULT\Run`, `HKU\S-1-5-18\Run` |
| Services | All services with state, start mode, delayed-auto flag, binary path; third-party detection via path + target-group back-reference |
| Scheduled tasks | All registered tasks incl. `Hidden=true`, by path and by name |
| Startup folders | User and common startup folder entries |

Each item is classified `redline / target / system / thirdparty`, snapshot-shaped, and either
matched against a target group or recorded into the baseline.

## 5. Modes

| Mode | Effect |
| --- | --- |
| `Report` | Read-only sweep: target-group hits + inventory summary + baseline diff + drift report. Zero writes (except its own log). |
| `Clean` | Disposes matching items group by group in the fixed order (process → task → runkey → service), exporting evidence before each destructive step. Redline re-checked per action. |
| `UpdateBaseline` | Writes the current inventory to `data/baseline.json` as the new known-good snapshot. |
| `Disable` | Lists items that are new vs. baseline; you pick by number; each is disabled reversibly (Run-key value removed after `reg export`, task disabled not deleted, service set to `Disabled` not deleted). |
| `-SelfTest` | End-to-end drill: plants a test Run key → runs the real cleaning pipeline → verifies deletion → restores from the exported evidence → verifies restore → removes the test key. Exits non-zero on any failure. |

Confirmations: `Clean` and `Disable` ask interactively unless `-Yes` is given;
`-Groups quark,wps` restricts the run to specific group ids.

## 6. Artifacts on disk

```
logs/run-<yyyyMMdd-HHmmss>.log      # structured per-run audit log (INFO/PASS/WARN/ERROR)
backups/<yyyyMMdd-HHmmss>/          # evidence exported BEFORE deletion:
  svc-<name>.qc.txt                 #   sc qc (rebuild recipe)
  svc-<name>.query.txt              #   sc query
  svc-<name>.qfailure.txt           #   sc qfailure (failure actions)
  runkey-<scope>-<name>.reg         #   whole-key reg export
  runkey-<scope>-<name>.txt         #   KEY=/NAME=/TYPE=/DATA= (single-value rollback source)
  task-<path>.xml                   #   schtasks /query /xml (includes Hidden, triggers, principal)
data/baseline.json                  # expected-state snapshot used by diff/drift
```

## 7. targets.json schema

```jsonc
{
  "meta": { "version": 1, "updatedAt": "2026-12-23" },
  "targets": [
    {
      "id": "quark",                 // stable group id, also usable with -Groups
      "category": "clean",           // clean | watch | accepted
      "notes": "why this group exists, which resurrection mechanism it addresses",
      "items": [
        {
          "type": "process",         // process | service | runkey | task
          "match": "exact",          // exact | prefix | regex
          "pattern": "QuarkUpdater",
          "scope":   "HKCU",         // runkey: HKCU | HKLM | HKU\.DEFAULT | HKU\S-1-5-18
                                     // task:   taskpath | taskname
          "action":  "delete",       // service only: delete | disable
          "expected": { "startMode": "Manual", "state": "Stopped" }  // watch drift
        }
      ]
    }
  ]
}
```

## 8. Encoding & platform notes (learned the hard way)

- `cmd` parses batch files line-by-line in the ANSI code page — a UTF-8 BOM corrupts the
  first line. Hence the entry `bat` is a pure-ASCII thin shell and all Chinese UI lives in
  the engine.
- PowerShell 5.1 reads BOM-less `.ps1` files as ANSI; Chinese messages and regex break.
  Hence engine files are UTF-8 **with BOM**.
- PowerShell's bare `sc` is an alias of `Set-Content`; service ops go through `sc.exe`.
- `ConvertTo-Json` degrades single-element arrays to objects and serializes enum values as
  numbers — the reader side wraps with `@()` and stringifies `RegistryValueKind` labels.
- `Out-File -Encoding utf8` in PS 5.1 writes a BOM; generated `baseline.json` is written
  with `[IO.File]::WriteAllText` + `UTF8Encoding($false)` instead.

## 9. License

MIT — see [LICENSE](../LICENSE).
