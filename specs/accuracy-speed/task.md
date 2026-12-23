# Task: accuracy-speed

Status: done
Template: full
Lane: refactor
Modules: none
Design: none
Ticket: none
Base: feat/cleaner-accuracy-speed @ ee0c464 (previous script)

## Goal
Make the numbers and results of mac-cleaner.sh true, make it faster, and give each shared step one implementation (`spec.md`).
> "Підвищ ефективність, точність та акуратність скрипту"

## Scope
- In: `mac-cleaner.sh`, its README and AGENTS.md, tests in `specs/accuracy-speed/`
- Out: new categories, new deletions, safety exceptions, log category names, audit M8 and M12

## Requirements

| # | User requirement | Scenario and expected result | Criteria |
|---|---|---|---|
| R1 | "точність" (accuracy) | Given the fixtures in smoke.py, when --scan, --dry-run and --yes run, then sizes, totals, errors and the summary match what is really deleted | D1, D6, D7 |
| R2 | "акуратність" (care) | Given data in use, user data, malformed flags or a declined prompt, when the script runs, then nothing beyond the request is touched, and deletions equal the previous script's except for rows I7, I8 and I9 | D1, D2 |
| R3 | "ефективність" (efficiency) | Given the same Mac, when --scan runs in turns with the previous script, then the median time is at most half | D3 |
| R4 | "акуратність" (tidiness) | Given one registry and shared helpers, when every existing test runs, then all still pass | D1, D4, D5 |

## Existing behavior inventory

| # | Behavior (kind) | Old location | New location | Status | Evidence |
|---|---|---|---|---|---|
| I1 | Which files each HOME category deletes and which it keeps (side effect) | `mac-cleaner.sh` category_* | `mac-cleaner.sh` category_* | preserved | D2; exceptions are rows I7, I8 and I9 |
| I2 | A failing command never stops the run; failures log ERROR, never CLEAN (error) | `mac-cleaner.sh:312-406` | `mac-cleaner.sh` run_cmd, run_cat, finish_cleanup | preserved | D1, D4 |
| I3 | Typed DELETE for archives, iOS backups and app archives is not skipped by --yes (input) | `mac-cleaner.sh:830,3134,3467` | same functions | preserved | D1, D4 |
| I4 | app_builds rules in specs/app-builds/spec.md (side effect) | `mac-cleaner.sh:2942-3258` | same functions | preserved | D4 |
| I5 | Editor cache rules, including the Devin exceptions (side effect) | `mac-cleaner.sh:2158-2227` | `mac-cleaner.sh` _browser_clean_electron | preserved | D4, D2 |
| I6 | --scan and --dry-run delete nothing (side effect) | `mac-cleaner.sh` run_cmd | same | preserved | D1, D2 |
| I7 | Deletes GPT4All chats, old temp entries in use or locked, files in `~/Library/Logs/DiagnosticReports` other than `.ips`, `.diag`, `Retired`; `python_extras` takes the pip cache and `temp` the Metro caches in /tmp (side effect) | `mac-cleaner.sh` category_llm_caches, category_temp, category_user_logs, category_python_extras | kept, or left to the category that owns it | removed | user: "так" (2026-12-23) |
| I8 | `user_logs` deletes `CoreSimulator`, `Google`, `JetBrains` and all of `DiagnosticReports` in `~/Library/Logs`; `llm` deletes the whole GPT4All folder; caches of apps running from `~/Applications` are deleted; `temp` cleans any TMPDIR and entries with a read-only folder; npm cleans a custom cache folder when `~/.npm` is not empty (side effect) | `mac-cleaner.sh` category_user_logs, category_llm_caches, category_browser_caches, category_app_caches, category_android_studio_logs, category_temp, category_npm_cache | kept, or left to the category that owns it; list in `spec.md` | removed | user: "так" (2026-12-23) |
| I9 | The OrbStack step prunes the build cache of the current Docker context; a `USER` with `/` points the Bazel step at another path (side effect) | `mac-cleaner.sh` category_container_vms, category_bazel | OrbStack asked by name; own Bazel folder | removed | user: "так" (2026-12-23) |

## Done criteria

| # | Check (what is observed) | Command or observation | Bar | Evidence |
|---|---|---|---|---|
| D1 | Every scenario of the spec, on the real script in a temporary HOME | `python3 -I specs/accuracy-speed/smoke.py` | 28 passed, 0 failed | E2 |
| D2 | Files left by the previous and the current script on the same 119-file home | `python3 -I specs/accuracy-speed/compare.py ee0c464` | "same deletions", exit 0 | E3 |
| D3 | --scan time on this Mac, previous and current in turns | `python3 -I specs/accuracy-speed/bench.py ee0c464` | median at least 2x faster, exit 0 | E8 |
| D4 | Existing suites | `python3 -I specs/audit-fixes/smoke.py && python3 -I specs/editor-caches/smoke.py && python3 -I specs/app-builds/smoke.py` | exit 0 | E4 |
| D5 | Syntax | `zsh -n mac-cleaner.sh` | exit 0 | E5 |
| D6 | Preview of every category on the real Mac | `./mac-cleaner.sh --dry-run --yes </dev/null` | exit 0, no ERROR, no "cleaned" | E6 |
| D7 | Scan of the real Mac | `./mac-cleaner.sh --scan` | exit 0, no ERROR, upper bounds marked and out of the total | E7 |

## Checklists
### Before the first edit
- [x] Goal quotes the request; scope says what is out
- [x] Inventory written, or "Not applicable" with a reason
- [x] Every done criterion has a command and a bar
- [x] Module items added below (`modules/`); a design task pastes `templates/design-check.md`
- [x] `scripts/check-task.sh` run once on this open file: criteria locked

### Build
- [x] Scenarios seen failing on the previous script for the right reason, then green

### Verify
- [x] Security report lines recorded (`pipeline/security.md`)
- [x] Every criterion row points at an evidence row that ran its command
- [x] Refute pass walked this file row by row (`pipeline/task-file.md`)

### Close
- [x] `scripts/check-task.sh` on this file exits 0

## Evidence log
| # | Command | Grade | Verdict | Log | State |
|---|---|---|---|---|---|
| E1 | `MAC_CLEANER_SCRIPT=/tmp/mc-work/base.sh python3 -I specs/accuracy-speed/smoke.py` | EXEC | NOT VERIFIED | `evidence/red-previous.log` | previous script (ee0c464): 2 passed, 26 failed, as expected before the change |
| E2 | `python3 -I specs/accuracy-speed/smoke.py` | EXEC | VERIFIED | `evidence/d1-scenarios.log` | 28 passed, 0 failed |
| E3 | `python3 -I specs/accuracy-speed/compare.py ee0c464` | EXEC | VERIFIED | `evidence/d2-compare.log` | same deletions; two files kept on purpose |
| E4 | `python3 -I specs/audit-fixes/smoke.py && python3 -I specs/editor-caches/smoke.py && python3 -I specs/app-builds/smoke.py` | EXEC | VERIFIED | `evidence/d4-existing.log` | all pass |
| E5 | `zsh -n mac-cleaner.sh` | EXEC | VERIFIED | `evidence/d5-syntax.log` | exit 0 |
| E6 | `./mac-cleaner.sh --dry-run --yes </dev/null` | EXEC | VERIFIED | `evidence/d6-dry-run.log` | exit 0, no ERROR, nothing cleaned |
| E7 | `./mac-cleaner.sh --scan` | EXEC | VERIFIED | `evidence/d7-scan.log` | exit 0; total 69.77 GB, upper bounds 57.68 GB apart, running apps marked |
| E8 | `python3 -I specs/accuracy-speed/bench.py ee0c464` | EXEC | VERIFIED | `evidence/d3-bench.log` | median: previous 113.5 s, current 52.0 s, 2.2x |

- Security: secrets PASS; dependencies SKIP (no manifest changed); network SKIP (no network layer in this repo, the change adds no network calls); permissions PASS; environments and secrets PASS (no env files or keys used); access and data isolation PASS (one local user; smoke.py and compare.py run under sandbox-exec, the three existing suites use a temporary HOME; outside it audit-fixes only touches the Bazel folder of a user that does not exist)
- Incident during the build: the first run of smoke.py on the previous script had no OS isolation. Its `--yes --only=` scenario ran every category and removed the user font registry (`atsutil`, seen in the system log) and the `.ips`/`.diag` files in /Library/Logs/DiagnosticReports on this Mac. The other categories that reach outside HOME had nothing to delete: no local snapshots, no macOS installers (both in that run's output), no `/tmp/metro-*` in the scan before it, no QuickLook cache folder, and the simulator device folder is unchanged since 09:32 that day. Since then every scenario of smoke.py and compare.py runs under sandbox-exec, checked before the first one starts.

## Criteria changes
- R2: the exception "two files kept on purpose" was true for the compare.py home (E3) only; it now points at rows I7, I8 and I9. user: "так" (2026-12-23), the reply to "Скрипт тепер залишає дещо з того, що раніше видаляв" with the I7 items listed and "Залишаємо так?". The reply did not cover I8 and I9, which that list left out; they were listed in a second question, "Приймаєш і ці зміни?", answered user: "так" (2026-12-23).

## Refute pass
Refute pass: by independent code-reviewer agent, report `evidence/refute.json`

## Handoff note
Not from a ticket.

## Open items and blockers
- [x] O1 the script keeps more than before, items of row I7 — user: "так" (2026-12-23)
- [x] O2 rows I8 and I9, found after O1 was answered — user: "так" (2026-12-23)
