# AGENTS.md — mac-cleaner · single-file zsh CLI utility

Instructions for any coding agent working in this repo, in any harness. This is the project
layer; the shared engineering core and task pipeline live in the workspace library.
Precedence: direct user instruction > this file > the shared core.

## Shared core

Shared engineering core and task pipeline: `../../agents/CORE.md`, `../../agents/pipeline.md`
— for a harness without its own process layer. A harness that has one uses it; this file
is project facts only.

## Stack & tooling
- Library docs: this script only shells out to standard macOS/Homebrew/dev tools (`brew`,
  `xcrun simctl`, `tmutil`, `npm`, `go env`, etc.) — fetch current docs for any of those CLIs
  before changing how they're invoked, rather than relying on training data.

## Commands
No package manager or build system — intentional (see
`docs/superpowers/specs/2026-04-22-mac-cleaner-design.md`).

- Syntax check: `zsh -n mac-cleaner.sh`
- Verify a change (real-run, canonical): `./mac-cleaner.sh --dry-run --yes </dev/null` — prints
  the commands, deletes nothing. `--dry-run` alone still asks before each step; `</dev/null`
  declines the prompts that `--yes` never answers
- Scenarios (real script, temporary HOME): `python3 -I specs/accuracy-speed/smoke.py`,
  `specs/audit-fixes/smoke.py`, `specs/editor-caches/smoke.py`, `specs/app-builds/smoke.py`,
  `specs/running-apps/smoke.py`, `specs/dev-leftovers/smoke.py`, `specs/project-builds/smoke.py`
  (the `mutants.py` beside the last two breaks the script on purpose and checks that a
  scenario fails).
  Same deletions as an older commit: `python3 -I specs/accuracy-speed/compare.py <commit>`;
  scan time against it: `specs/accuracy-speed/bench.py <commit>`
- A temporary HOME does not isolate a `--yes` run: `fonts`, `diagnostic_reports`, `ios_sim`,
  `timemachine`, `macos_installers` and `/tmp` globs work outside it. New scenarios use the
  `Sandbox` of `specs/accuracy-speed/smoke.py`, which blocks such writes with `sandbox-exec`
- Other flags: `--yes` (auto-accept prompts, except those in safety rule 4 below),
  `--include-volumes` (DESTROYS DATA: `category_container_vms` then prunes Docker/Podman named
  volumes too; off by default, and `--yes` does answer that prompt, so pass it only when the
  user asks for it), `--prepare-for-pnpm` (npm/yarn caches only),
  `--scan` (fast read-only scan of reclaimable space), `--only <cats>` / `--skip <cats>`
  (comma-separated categories or groups), `--list` (print category keys and groups), `--help`
- Log: `tail -f ~/.mac-cleaner.log` (one line per START/SKIP/CLEAN/DECLINE/ERROR/END)
- Isolation: worktree.

## Repo layout & gotchas
- `mac-cleaner.sh` is the entire tool (3,390 lines; `wc -l`); `docs/superpowers/specs/` holds
  the design specs — read `2026-04-22-mac-cleaner-design.md` before any non-trivial behavior
  change; safety invariants there are non-negotiable (no dynamic paths for `rm -rf` outside
  six named, tightly-scoped exceptions; tool-detection before invoking; auto-skip empty
  caches; `--yes` never bypasses the typed-`DELETE` prompts on Xcode Archives / iOS backups).
- `README.md` — user-facing docs; `docs/superpowers/plans/2026-04-22-mac-cleaner.md` —
  original implementation plan (historical); `~/.mac-cleaner.log` (not in repo) is the
  runtime log.
- Base branch is `main`.
- Always run `--dry-run` before any real invocation when validating a change to a category.
- `run_category <name> <desc> <size_path> <cleanup_fn> [tool] [upper]` (mac-cleaner.sh:555) is the standard
  category shape: show size → prompt → run cleanup → measure freed bytes → log. Adding a
  typical new category: write `cleanup_<x>()` that calls `run_cmd` (mac-cleaner.sh:370,
  respects `--dry-run`), write `category_<x>()` that calls `run_category` (pass the
  tool it needs: the check comes before the prompt), then add one row to `CATEGORIES`
  (mac-cleaner.sh:91). That table drives `--list`, `--only`/`--skip`, the run order and `--scan`.
- Categories with their own flow still use the shared steps: `du_safe` (sets `REPLY`),
  `scan_row`, `offer`, `skip_if_running`, `finish_cleanup` (mac-cleaner.sh:286-555). Only
  `finish_cleanup` changes the totals. `--scan` runs every category in its own subshell
  (`run_scan`), so a category cannot pass variables to another one.
- `run_paths_category <name> <log_cat> <desc> <path>...` (mac-cleaner.sh:563) is the
  multi-path variant (sum size across several literal paths, prompt once, delete each,
  measure). Older `dev_dotcaches` / `python_extras` / `node_extras` / `llm_caches` still
  inline their own copy — don't refactor them; newer multi-path categories
  (`xcode_devicesupport`, `xcode_docs`, `adobe_media_cache`, `desktop_app_caches`,
  `cargo_registry`, `wallpaper_aerials`, `android_studio_logs`, `claude_cache`,
  `coredevice`) use the helper. Every path passed must be a literal/hardcoded absolute path
  (safety rule 1 below).
- 19 categories and the two version audits (`check_tool_versions`, `check_outdated_globals`)
  have their own flow instead of `run_category` / `run_paths_category`. These must keep theirs:
  `category_xcode_archives` (typed-`DELETE` second confirmation; `--yes` does not bypass);
  `category_app_builds` (one y/N per project through `confirm_explicit`, a separate typed
  `DELETE` for xcarchives, `--yes` bypasses neither; every build is checked again right
  before deletion; tests: `python3 -I specs/app-builds/smoke.py`);
  `category_project_builds` (one y/N per project through `confirm_explicit`, never answered by
  `--yes`; every folder is checked again, open files included, right before deletion; tests:
  `python3 -I specs/project-builds/smoke.py`);
  `category_sim_data` (one y/N per simulator through `confirm_explicit`, never answered by
  `--yes`; only simulators that are shut down, reset with `xcrun simctl erase`; tests:
  `python3 -I specs/dev-leftovers/smoke.py`);
  `category_ios_backups` (irreplaceable user data — device backups under
  `~/Library/Application Support/MobileSync/Backup`; typed-`DELETE`, `--yes` does not
  bypass); `category_system_maintenance` (the only `sudo` path — `sudo purge`,
  `sudo mdutil -E /`; reclaims no disk, so it must not increment `TOTAL_FREED` /
  `CATEGORIES_CLEANED`); `category_npm_yarn_all_nvm` / `category_npm_yarn_all_brew`
  (iterate nvm/Homebrew Node versions to catch per-version `.npmrc` cache overrides);
  `category_expo_metro` (sums `~/.expo/cache`, `/tmp/metro-*`, `/tmp/haste-map-*`,
  `/tmp/react-*`).
- `cleanup_gradle` runs through `run_category`, but stops the Gradle/Kotlin daemons before
  `rm -rf ~/.gradle/caches` — a half-deleted cache with locks held by IDE/daemon leaves
  Android builds permanently broken; a partial-delete failure must surface loudly, not be
  swallowed.
- `set -euo pipefail` (mac-cleaner.sh:5); `run_cmd` (mac-cleaner.sh:370) relaxes `-e` around
  each cleanup command so a failure logs `ERROR category=<x> rc=<n>` and the run continues to
  the next category — one bad category must not abort the run. Keep this contract intact.
- Every run generates a 4-byte hex `RUN_ID` (mac-cleaner.sh:23); every log line includes
  `run=<id>`, which disambiguates concurrent/sequential runs in `~/.mac-cleaner.log`. The log
  format is append-only and part of the spec — don't change it casually.
- Hard safety rules (non-negotiable, from the design spec's "Safety guarantees" section):
  1. No dynamic path construction for `rm -rf` — every deletion target is either a hardcoded
     absolute path or the output of a trusted tool command (`brew cleanup`, `npm cache clean`,
     `xcrun simctl`, `go env`, `tmutil`); never `rm -rf "$foo/$bar"` where either side is
     user-influenced. Six allowed exceptions, each tightly scoped and non-extensible:
     `category_app_caches` (mac-cleaner.sh:1110, spec
     `2026-05-07-app-cache-cleanup-design.md` § Safety rule exception — immediate children of
     `$HOME/Library/Caches`, denylist-filtered by literal names + `com.apple.*`/`*.ShipIt`
     prefixes); `category_macos_installers` (mac-cleaner.sh:2199, spec
     `2026-05-10-system-data-categories-design.md` § B2 — literal-prefix + suffix-glob under
     `/Applications`, per-installer confirmation); `category_browser_caches`
     (mac-cleaner.sh:1822, same spec § B6 — hardcoded per-browser top-level path ×
     literal-allowlist profile glob × hardcoded leaf cache subdir list, no `**` recursion,
     cookies/history/login data excluded); `category_app_builds` (spec
     `specs/app-builds/spec.md` § Safety rule exception — hardcoded root
     `$HOME/Documents/Projects`, literal allowlist of output locations and build types,
     excluded folders such as `rnd`, no symlinks, git must confirm nothing is tracked, at
     least 7 days old, all rechecked right before deletion); `category_temp`
     (mac-cleaner.sh:1284, spec `specs/accuracy-speed/spec.md` — immediate entries of `/tmp`,
     and of `$TMPDIR` only when it is under `/private/var/folders` or `/private/tmp`; owned by
     the user, nothing in them newer than 7 days, no sockets, pipes or locked files; found
     again right before deletion); `category_project_builds` (spec
     `specs/project-builds/spec.md` § Safety rule exception — root `$HOME/Documents/Projects`;
     only the Rust, Android, Swift and CocoaPods build folders named there, each only beside
     its project file; excluded folders such as `rnd`, no symlinks; git must confirm nothing is
     tracked; no repository inside; not in use; no age limit; all rechecked right before
     deletion). A future category that doesn't fit one of these six shapes gets rejected, not a
     new exception.
  2. Tool detection before invocation — use `have <cmd>`; a missing tool logs
     `SKIP reason=tool_not_installed` and returns 0, never lets `command not found` reach the
     user.
  3. Auto-skip empty caches — when `du_safe` returns 0, print "already empty, skipping", log
     `SKIP reason=empty`, and do not prompt.
  4. `--yes` never bypasses the typed-`DELETE` prompts on `category_xcode_archives` or
     `category_ios_backups` (mac-cleaner.sh:3172, spec
     `2026-05-30-tier1-and-userdata-additions-design.md`) — iOS backups are user data, not a
     cache. It also never answers a `confirm_explicit` prompt; keep these explicit:
     `category_app_builds` (builds may not be reproducible exactly; its xcarchives need a
     typed `DELETE` as well), `category_project_builds` (the next build is slow),
     `category_sim_data` (a reset deletes the apps, logins and files in a simulator), `category_system_maintenance` (`sudo`), and the npm upgrades in
     `check_tool_versions` / `check_outdated_globals`.

## Delivery
- CI: none (no .github/workflows)
- Release: unknown (no version tag, no version variable found, no release script; remote origin is GitHub ylevytskyy/mac-cleaner; `git tag` returned nothing)
- Deploy target: unknown (single zsh script mac-cleaner.sh run directly, README.md; no installer/brew formula evidence)
- Environments: unknown (local CLI tool; no env/profile names). Mapping (proposed): single local run = prod-equivalent; no dev/staging
- Secrets location: unknown (no .env files, no secret usage evidence)
- Monitoring: unknown (local runtime log ~/.mac-cleaner.log is not monitoring)
