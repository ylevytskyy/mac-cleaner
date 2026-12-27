# Task: dev-leftovers

Status: done
Template: full
Lane: feature
Modules: none
Design: none
Ticket: none
Base: feat/cleaner-accuracy-speed @ cffff17

## Goal
Teach mac-cleaner.sh the leftovers that were deleted by hand, where its safety rules allow it (`spec.md`).
> "delete everything except: Trae, Chrome's built-in AI model"
> "update the script"

## Scope
- In: `mac-cleaner.sh` (brew, node_extras, new coredevice and sim_data), README, design doc, tests
- Out: Trae, Chrome's AI model, NDK versions, Chrome copies, screenshots, chat history, new safety exceptions

## Requirements

| # | User requirement | Scenario and expected result | Criteria |
|---|---|---|---|
| R1 | "update the script" | Given the leftovers of spec.md, when --scan, --dry-run and a confirmed run are used, then they are shown and deleted, and neighbouring data stays | D1, D4, D5 |
| R3 | "delete everything" + "update the script" | Given the other locations deleted by hand (old NDK versions, old Chrome copies, project screenshots, AI chat history), when the script runs, then it offers them too | D6 |
| R2 | "except: Trae, Chrome's built-in AI model" | Given both on disk, when every changed category runs, then both stay | D1 |

## Existing behavior inventory

| # | Behavior (kind) | Old location | New location | Status | Evidence |
|---|---|---|---|---|---|
| I1 | brew: --scan shows Homebrew's own estimate and changes nothing; a run also does autoremove (output, side effect) | `mac-cleaner.sh:685-690,749-769` | same functions | preserved | D1, D2 |
| I2 | node_extras deletes node-gyp and npm logs after one prompt, ERROR on failure (side effect) | `mac-cleaner.sh:2056-2078` | same function | preserved | D1, D2 |
| I3 | ios_sim deletes only simulators of deleted runtimes (side effect) | `mac-cleaner.sh:890-940` | same functions, unchanged | preserved | D4 |
| I4 | --yes never answers typed DELETE, app builds, sudo and npm upgrade prompts (input) | `mac-cleaner.sh:356-364` | same function, unchanged | preserved | D1, D2 |

## Done criteria

| # | Check (what is observed) | Command or observation | Bar | Evidence |
|---|---|---|---|---|
| D1 | Every scenario of the spec, on the real script in a temporary HOME | `python3 -I specs/dev-leftovers/smoke.py` | 0 failed, exit 0 | E1 |
| D2 | Existing suites | `python3 -I specs/audit-fixes/smoke.py && python3 -I specs/accuracy-speed/smoke.py && python3 -I specs/editor-caches/smoke.py && python3 -I specs/app-builds/smoke.py` | exit 0 | E2 |
| D3 | Syntax | `zsh -n mac-cleaner.sh` | exit 0 | E3 |
| D4 | Preview of every category on the real Mac | `./mac-cleaner.sh --dry-run --yes </dev/null` | exit 0, no ERROR, nothing deleted | E4 |
| D5 | Scan of the real Mac | `./mac-cleaner.sh --scan` | exit 0, no ERROR | E5 |
| D6 | The locations of R3 are offered by the script, or the user accepts that they stay out | the user's answer | a quoted decision | accepted: "ok" (2026-12-27) |

## Checklists
### Before the first edit
- [x] Goal quotes the request; scope says what is out
- [x] Inventory written, or "Not applicable" with a reason
- [x] Every done criterion has a command and a bar
- [x] Module items added below (`modules/`); a design task pastes `templates/design-check.md`
- [x] `scripts/check-task.sh` run once on this open file: criteria locked

### Build
- [x] Each scenario seen failing for the right reason, then green

### Verify
- [x] Security report lines recorded (`pipeline/security.md`)
- [x] Every criterion row points at an evidence row that ran its command
- [x] Refute pass walked this file row by row (`pipeline/task-file.md`)

### Close
- [x] `scripts/check-task.sh` on this file exits 0

## Evidence log
| # | Command | Grade | Verdict | Log | State |
|---|---|---|---|---|---|
| E1 | `python3 -I specs/dev-leftovers/smoke.py` | EXEC | VERIFIED | `evidence/smoke.log` | 96504be |
| E2 | `python3 -I specs/audit-fixes/smoke.py && python3 -I specs/accuracy-speed/smoke.py && python3 -I specs/editor-caches/smoke.py && python3 -I specs/app-builds/smoke.py` | EXEC | VERIFIED | `evidence/existing.log` | 96504be |
| E3 | `zsh -n mac-cleaner.sh` | EXEC | VERIFIED | `evidence/syntax.log` | 96504be |
| E4 | `./mac-cleaner.sh --dry-run --yes </dev/null` | EXEC | VERIFIED | `evidence/dry-run.log` | 96504be |
| E5 | `./mac-cleaner.sh --scan` | EXEC | VERIFIED | `evidence/scan.log` | 96504be |
| E6 | `python3 -I specs/dev-leftovers/mutants.py` | EXEC | VERIFIED | `evidence/mutants.log` | 96504be |
| E7 | `python3 -I specs/accuracy-speed/compare.py ee0c464` | EXEC | VERIFIED | `evidence/compare.log` | 96504be |
| E8 | `git diff --check cffff17 && bash /Users/lion/.claude/skills/security-review/scripts/security-check.sh --base cffff17` | EXEC | VERIFIED | `evidence/security.log` | 96504be |

Red runs before the code: `evidence/red-brew.log`, `red-pnpm.log`, `red-pnpm-running.log`,
`red-coredevice.log`, `red-sim.log`, `red-paths.log`. The scenarios added after the simulator
code are proven by E6: each safety condition removed makes its scenario fail.
`evidence/red-pnpm-guard.log` and `evidence/red-pnpm-ancestor.log` are the red runs for the findings
of the first review and of the pull request review.

On the real Mac D4 and D5 had little to show, because the manual cleanup came first. So the
simulator reset was also run for real on a temporary simulator (`evidence/real-simulator.txt`):
running, it was not offered and `simctl erase` refused it (rc 149); shut down, it was the only one
offered, 447 MB became 17 MB, and the other simulators stayed. `brew cleanup --prune=all -s` and
the deletion of the CoreDevice folder were run by hand in the cleanup that led to this task.

Security:
- secrets PASS — scanner.
- dependencies SKIP — no manifest or lockfile changed.
- network SKIP — a local tool; the change adds no network call.
- permissions PASS — no new permission; no `sudo`.
- environments and secrets PASS — no keys, environments or secret reads.
- access and data isolation PASS — runs as the user; two literal paths; simulator ids come from `xcrun simctl list` and must match a 36-character pattern; simulator data always asks (E1, E6).

## Criteria changes
D6 and R3 added after the first review: the request can be read as covering every location that was deleted by hand.

Narrowing accepted (R3, D6). Asked: "Should the script stay away from old Android NDKs, old Chrome
copies, project screenshots and AI chat history? Its safety rules exclude them today. I recommend
leaving it that way". user: "ok" (2026-12-27)

## Refute pass
Refute pass: by independent · report: `evidence/refute.json`

## Open items and blockers
None.
