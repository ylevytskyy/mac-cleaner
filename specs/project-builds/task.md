# Task: project-builds

Status: done
Template: full
Lane: feature
Modules: none
Design: none
Ticket: none
Base: origin/main @ 2ce90ed, main @ 413975a merged in

## Goal
Add a category that deletes rebuildable build folders in `~/Documents/Projects`, as a fifth safety exception (`spec.md`).
> "shouldn't you update the clean up script?" and "Yes, add it" (2026-12-27), the reply to "Add a "project build folders" category to the cleaner, as a fifth safety exception?"

## Scope
- In: `mac-cleaner.sh`, README, `docs/superpowers/specs/2026-04-22-mac-cleaner-design.md`, `specs/project-builds/`, the exception count in AGENTS.md
- Out: emulators, simulators, `node_modules`, custom Xcode build folders, Rust test variants, any real deletion on this Mac

## Requirements
The user's words are the reply above; each row is a rule from the proposal it accepted.

| # | User requirement | Scenario and expected result | Criteria |
|---|---|---|---|
| R1 | Covers only Rust target/debug, Android build/intermediates and .cxx, Swift .build and iOS Pods, each beside its marker file | Given the kinds with and without markers and other folders, when --scan runs, then only the marked kinds are counted | D1, D2 |
| R2 | Asks yes or no for each project, and --yes does not skip that | Given two projects, when --yes runs without input, then nothing is deleted; with "y, n" only the first project's folders go | D1, D2 |
| R3 | Git must confirm that nothing inside is tracked | Given a tracked file inside, no repository or a git error, when the category runs, then the folder stays | D1, D2 |
| R4 | Skips folders that a running program is using, and checks again right before deleting | Given an open file, or a folder that changes during the prompt, when the user answers y, then the folder stays | D1, D2 |
| R5 | Never follows symlinks, and leaves finished apps, release builds and mappings alone | Given symlinked folders and outputs next to intermediates, when the user answers y, then those stay | D1, D2 |
| R6 | No 7-day age limit | Given a folder changed an hour ago, when --scan runs, then it is counted | D1 |
| R7 | A dry run on the real projects before anything is deleted | Given this Mac, when --dry-run runs, then it lists the folders and deletes nothing | D5, D6 |
| R8 | Only folders under `~/Documents/Projects` | Given a symlinked root or a folder behind a symlink, when --scan runs, then nothing outside the root is counted | D1, D2 |

## Existing behavior inventory

| # | Behavior (kind) | Old location | New location | Status | Evidence |
|---|---|---|---|---|---|
| I1 | app_builds finds, groups and deletes the same builds; its search and project-name helpers become shared (side effect) | `mac-cleaner.sh` _app_builds_find, _app_build_project | `mac-cleaner.sh` _projects_find, _app_build_project | preserved | D3 |
| I2 | Every other category, flag and total is unchanged (side effect) | `mac-cleaner.sh` | same | preserved | D3 |

## Done criteria

| # | Check (what is observed) | Command or observation | Bar | Evidence |
|---|---|---|---|---|
| D1 | Every scenario of the spec, on the real script in a temporary HOME | `python3 -I specs/project-builds/smoke.py` | exit 0, 0 failed | E1 |
| D2 | The scenarios can fail: each safety condition removed in turn | `python3 -I specs/project-builds/mutants.py` | every broken copy fails a scenario; exit 0 | E2 |
| D3 | Existing suites | `python3 -I specs/app-builds/smoke.py && python3 -I specs/accuracy-speed/smoke.py && python3 -I specs/audit-fixes/smoke.py && python3 -I specs/editor-caches/smoke.py` | exit 0 | E3 |
| D4 | Syntax | `zsh -n mac-cleaner.sh` | exit 0 | E4 |
| D5 | Scan of the real projects | `./mac-cleaner.sh --scan --only project_builds` | exit 0, no ERROR, nothing deleted | E5 |
| D6 | Dry run on the real projects, every prompt answered y | `./mac-cleaner.sh --dry-run --only project_builds < <(yes y)` | exit 0, no ERROR, no "cleaned", every folder still there | E7 |
| D7 | The suites that came with main | `python3 -I specs/running-apps/smoke.py && python3 -I specs/dev-leftovers/smoke.py && python3 -I specs/dev-leftovers/mutants.py` | exit 0 | E8 |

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
| E1 | `python3 -I specs/project-builds/smoke.py` | EXEC | VERIFIED | `evidence/d1-scenarios.log` | 37 passed, 0 failed |
| E2 | `python3 -I specs/project-builds/mutants.py` | EXEC | VERIFIED | `evidence/d2-mutants.log` | 32 of 32 mutants killed |
| E3 | `python3 -I specs/app-builds/smoke.py && python3 -I specs/accuracy-speed/smoke.py && python3 -I specs/audit-fixes/smoke.py && python3 -I specs/editor-caches/smoke.py` | EXEC | VERIFIED | `evidence/d3-existing.log` | all pass; one expected category count changed from 67 to 68 |
| E4 | `zsh -n mac-cleaner.sh` | EXEC | VERIFIED | `evidence/d4-syntax.log` | exit 0 |
| E5 | `./mac-cleaner.sh --scan --only project_builds` | EXEC | VERIFIED | `evidence/d5-scan.log` | exit 0, 2.31 GB, no ERROR |
| E6 | `yes y \| ./mac-cleaner.sh --dry-run --only project_builds` | EXEC | NOT VERIFIED | `evidence/d6-dry-run.log` | exit 141 from `yes` (broken pipe, the runner uses pipefail); output is complete, no ERROR, every folder still there |
| E7 | `./mac-cleaner.sh --dry-run --only project_builds < <(yes y)` | EXEC | VERIFIED | `evidence/d6-equivalent.log` | same check without the pipe: exit 0, no ERROR, nothing cleaned, every listed folder still there |
| E8 | `python3 -I specs/running-apps/smoke.py && python3 -I specs/dev-leftovers/smoke.py && python3 -I specs/dev-leftovers/mutants.py` | EXEC | VERIFIED | `evidence/d7-main-suites.log` | 3 and 13 scenarios pass, 14 of 14 mutants caught |

- Red runs before the code: `evidence/red-inuse-prompts.log`, `evidence/red-review.log`, `evidence/red-second-review.log`, `evidence/red-fifth-review.log`. The first of them ends in a traceback of the test helper, fixed since. The first scan scenarios failed with "Unknown category". The git and symlink scenarios were written after their checks, so E2 is their proof.
- App builds, old and new script on the real projects: identical `--dry-run` output with 18 builds (run by hand, no receipt).
- Security: secrets PASS; dependencies SKIP (no manifest changed); network SKIP (no network calls added); permissions PASS; environments and secrets PASS (none used); access and data isolation PASS (own projects only, conditions 1 to 8 of the spec).

## Criteria changes
- The command of D6 changed from `yes y \| ./mac-cleaner.sh …` to `./mac-cleaner.sh … < <(yes y)`, because `yes` always ends with a broken pipe and the runner uses pipefail; the bar is the same. The gap was shown to the user in plain words, user: "так" (2026-12-27).
- D7 added when main was merged in: its suites did not exist when the criteria were locked.
- Since main counts the temp step as the fifth exception to safety rule 1, this category is the sixth. The rules the user approved are unchanged.
- R8 added after the second review: the rule was in Goal and spec condition 1, but had no row.
- Spec condition 8 (a Swift `.build` with more than a debug build stays) was added after the approval to keep R5. It keeps more than the approval asked for. To be named in the final message.
- Spec condition 7 names invisible formatting characters since the fifth review: `lsof` prints 128 characters as codes that zsh calls printable, so a folder in use under such a name was deleted. Checked by hand against the real `lsof` with every character that the file system accepts (297,332): the new check misses none.
- Not named in the approval: Android intermediates of release builds are deleted with the folder. To be named in the final message.

## Refute pass
Refute pass: by independent · report: `evidence/refute.json` 

## Open items and blockers
- [x] O1 the command of D6 could not exit with 0 in the evidence runner. Closed: the user accepted the command of E7 (see "Criteria changes"). Its bar "no cleaned" means no "→ cleaned" result line; the introduction of the category contains the word.
