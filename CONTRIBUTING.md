# Contributing

Issues and PRs are welcome — especially new target groups in `src/targets.json`.

## Environment

- Windows 10 / 11, built-in Windows PowerShell 5.1+ (no extra modules, no build step).
- Administrator required for full inventory (some Run-key hives and service details need elevation). The `bat` entry self-elevates via UAC.
- This is not an antivirus and does not scan the filesystem — it only touches the four autostart surfaces: processes, services, registry Run keys, scheduled tasks.

## Repository layout

```
流氓后台清理.bat     # thin ASCII shell: UAC self-elevation + launch engine
src/Cleanup.ps1     # engine: inventory, diff, drift, clean, disable, self-test
src/targets.json    # config-driven disposal rules (groups)
docs/design.md      # design: resurrection mechanisms, categories, safety model
data/baseline.json  # generated snapshot (git-ignored, machine-local)
logs/, backups/     # generated audit log + rollback evidence (git-ignored)
```

## Hard encoding rules (break these and scripts stop working)

- `*.bat` / `*.cmd`: **UTF-8 without BOM + CRLF**. A leading BOM corrupts the first line under `cmd.exe`.
- `*.ps1`: **UTF-8 with BOM (or pure ASCII) + CRLF**. PowerShell 5.1 reads BOM-less files as ANSI and Chinese strings/regex break.
- `*.json` / `*.md`: UTF-8 (JSON without BOM); line endings enforced by `.gitattributes`.
- Inside the engine, services are always managed via `sc.exe` — bare `sc` in PowerShell is an alias of `Set-Content`.

## Testing

```powershell
# End-to-end rollback drill (plant → clean → verify → restore from evidence → remove):
powershell -NoProfile -ExecutionPolicy Bypass -File src\Cleanup.ps1 -SelfTest

# Read-only sweep on your own machine (safe, zero writes):
powershell -NoProfile -ExecutionPolicy Bypass -File src\Cleanup.ps1 -Mode Report
```

CI is not set up; the self-test runs against a live Windows session and must be executed on a real machine.

## Adding a target group

PRs adding groups to `src/targets.json` should:

1. Target **one software product per group** (`id` = stable lowercase id, e.g. `quark`).
2. Explain the resurrection mechanism you observed in `notes` (self-repair rebuild? updater double-registration? store upgrade reset?).
3. Keep the group atomic — everything the software recreates (processes, Run keys, tasks, services) belongs in the same group so one pass removes all of it.
4. Prefer `prefix`/`regex` matches only when the vendor's naming is genuinely systematic; otherwise use `exact`.
5. Use `category: watch` with `expected.startMode` for things that should merely be monitored, not cleaned.
6. Never list anything covered by the built-in redline (Defender, firewall, WSL, 1Password, audio stack, shell/input, Windows Search/SysMain, Lenovo Fn keys) — the engine refuses those at the code level regardless of configuration.

Please do not commit `logs/`, `backups/` or `data/baseline.json` — they are machine-local runtime artifacts (and the baseline contains your personal software inventory).

## License

By contributing you agree that your contributions are licensed under the MIT License.
