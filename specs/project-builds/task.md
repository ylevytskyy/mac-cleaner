# Task: project-builds

Status: open
Template: full
Lane: feature
Modules: none
Design: none
Ticket: none
Base: origin/main @ 2ce90ed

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

## Existing behavior inventory

| # | Behavior (kind) | Old location | New location | Status | Evidence |
|---|---|---|---|---|---|
| I1 | app_builds finds, groups and deletes the same builds; its search and project-name helpers become shared (side effect) | `mac-cleaner.sh` _app_builds_find, _app_build_project | `mac-cleaner.sh` _projects_find, _app_build_project | open | |
| I2 | Every other category, flag and total is unchanged (side effect) | `mac-cleaner.sh` | same | open | |

## Done criteria

| # | Check (what is observed) | Command or observation | Bar | Evidence |
|---|---|---|---|---|
| D1 | Every scenario of the spec, on the real script in a temporary HOME | `python3 -I specs/project-builds/smoke.py` | exit 0, 0 failed | |
| D2 | The scenarios can fail: each safety condition removed in turn | `python3 -I specs/project-builds/mutants.py` | every broken copy fails a scenario; exit 0 | |
| D3 | Existing suites | `python3 -I specs/app-builds/smoke.py && python3 -I specs/accuracy-speed/smoke.py && python3 -I specs/audit-fixes/smoke.py && python3 -I specs/editor-caches/smoke.py` | exit 0 | |
| D4 | Syntax | `zsh -n mac-cleaner.sh` | exit 0 | |
| D5 | Scan of the real projects | `./mac-cleaner.sh --scan --only project_builds` | exit 0, no ERROR, nothing deleted | |
| D6 | Dry run on the real projects, every prompt answered y | `yes y \| ./mac-cleaner.sh --dry-run --only project_builds` | exit 0, no ERROR, no "cleaned", every folder still there | |

## Checklists
### Before the first edit
- [x] Goal quotes the request; scope says what is out
- [x] Inventory written, or "Not applicable" with a reason
- [x] Every done criterion has a command and a bar
- [x] Module items added below (`modules/`); a design task pastes `templates/design-check.md`
- [ ] `scripts/check-task.sh` run once on this open file: criteria locked

### Build
- [ ] Scenarios seen failing on the previous script for the right reason, then green

### Verify
- [ ] Security report lines recorded (`pipeline/security.md`)
- [ ] Every criterion row points at an evidence row that ran its command
- [ ] Refute pass walked this file row by row (`pipeline/task-file.md`)

### Close
- [ ] `scripts/check-task.sh` on this file exits 0

## Evidence log
| # | Command | Grade | Verdict | Log | State |
|---|---|---|---|---|---|

## Criteria changes

## Refute pass
Refute pass: by independent · report: `evidence/refute.json` · pending

## Open items and blockers
