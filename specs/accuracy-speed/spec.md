# Faster, more accurate, tidier mac-cleaner

Status: assumptions marked below were chosen by the author from the audit
(`docs/audit/architecture-audit-2026-11-11.md`) and the real run log; the request was
"improve the efficiency, accuracy and tidiness of the script".

## Goal

The same categories and the same safety rules, but the script reports numbers that match what
really happens, stops reporting errors that are not errors, runs faster, and has one
implementation of each shared step.

## Evidence that it is needed (real Mac, real log)

- Run `f4c9b026` logged 1.6 TB freed on a 995 GB disk: `du` counts every APFS clone in
  `XCTestDevices` in full.
- `temp` ended in `ERROR` in all 7 finished or aborted real runs that reached it: one
  locked file from Microsoft AutoUpdate cannot be deleted. Its freed bytes were then lost.
- `user_logs` ended in `ERROR` in the last 5 real runs: macOS forbids deleting the folder
  `~/Library/Logs` itself.
- `--scan` promised 6.2 GB for pnpm (a prune freed 43 MB), 3.15 GB for Homebrew
  (`brew cleanup -n` says 429 MB), 1.67 GB for npm (half of it is `_npx`, which
  `npm cache clean` keeps), the whole Docker disk image, and counted pip twice.
- `--scan` took 97-105 s. The "du cache" never worked: every call ran in a subshell.

## Requirements

Accuracy
1. `--scan` counts each file once and only what the script would delete. When the tool alone
   decides (pnpm, VM disk images), the row is marked `≤` and stays out of the total. So does
   the row of a running app, which a real run skips.
2. `--dry-run` never says "cleaned" and never logs `CLEAN`: it says how much could be
   freed and logs `DRYRUN`.
3. Bytes freed before a failure count in every category, not only in some.
4. The summary of a real run also shows the measured change in free disk space.
5. `temp` and `user_logs` succeed when everything deletable was deleted.
6. A category whose tool is missing is skipped before the prompt.
7. iOS backups are listed with the device name and date.

Care
8. `temp` keeps an old entry that holds a socket, a pipe, a locked or read-only item, or anything changed in the
   last 7 days, and ignores a `TMPDIR` outside the system temp folders.
9. `user_logs` leaves the subfolders that have their own category to that category.
10. An empty or malformed `--only`/`--skip` is an error, not "clean everything".
    `--prepare-for-pnpm` respects `--skip`.
11. Running apps in `~/Applications` are recognised.
12. The Colima `fstrim` step runs only after a confirmed prune. The Bazel path ignores a
    `USER` that contains `/`. GPT4All chats are kept; only model files are deleted.
13. Closing the terminal or killing the script logs `ABORT`. A log that cannot be written (a
    full disk) gives a warning and does not stop the run.

Speed
14. `--scan` sizes all categories at the same time; the project search uses several
    `find` processes. Target: at least twice as fast as before on the same Mac.
15. Sizes are cached within a run until something is deleted.

Tidiness
16. One table defines the category keys, groups, order and descriptions.
17. The steps "show size, ask, delete, measure, log" have one implementation. Exceptions: the
    bespoke wrappers, and categories that ask once per item (browsers, container VMs, macOS
    installers, Time Machine) word their own prompt; sizing, results and totals are shared.

## Assumptions (author's choice, easy to reverse)

- Log format: existing lines keep their fields. Added: the event `DRYRUN`, the field
  `disk_free_delta_bytes` at the end of `END`, `SCAN` lines for every category, and
  `bound=upper` on upper-bound `SCAN` lines.
- `dev_dotcaches`, `python_extras`, `node_extras`, `llm_caches` and the eight bespoke
  wrappers keep their own flow, as `AGENTS.md` asks. Only their size, dry-run and result lines
  call the shared helpers.

- Kept now, deleted before: GPT4All chats; files in `~/Library/Logs/DiagnosticReports` other
  than `.ips`, `.diag` and `Retired`; old temp entries that are in use or locked. Left to the
  category that owns them: the pip cache (`python_extras` takes it only without pip) and
  `/tmp/metro-*`, `haste-map-*`, `react-*` (`expo_metro`, not `temp`). Accepted by the user on
  2026-12-23.
- Also kept now (accepted by the user on 2026-12-23, in a second question):
  - `user_logs` leaves `CoreSimulator`, `Google`, `JetBrains` and the whole `DiagnosticReports`
    in `~/Library/Logs` to the categories that own them.
  - GPT4All: everything except `.gguf` and `.bin` files at the top of its folder (settings, the
    index of local documents, models in subfolders).
  - Caches and logs of browsers, editors and Android Studio that run from `~/Applications`.
  - `temp`: a `TMPDIR` outside `/private/tmp` and `/private/var/folders`; an old entry with a
    read-only folder or another user's folder inside.
  - npm: with an empty `~/.npm/_cacache` the step is skipped, so a cache folder set in `.npmrc`
    is cleaned only by the nvm and Homebrew sweeps.
- Deleted now, kept before (accepted in the same reply): with another Docker context current, the OrbStack step prunes
  OrbStack's build cache (before: the build cache of the current context, whatever it was). A
  `USER` with `/` in it no longer hides the user's own Bazel folder.

## Deliberately does NOT do

- Add categories, delete anything new (two corrected targets are listed above), or change a
  safety exception.
- Rename log categories (audit M12): scripts may read them.
- Stop Gradle daemons of other versions (audit M8): that would kill running builds.

## Known small gaps

- `--scan` does not mark uv while another uv process holds its cache, or the wallpaper videos
  while the screensaver runs. A real run skips both.
- If the log becomes unwritable in the middle of a scan, each category warns once.
- `kill` during `--scan` stops the categories; a `du` that is already running ends by itself.

## Alternatives considered

- `docker system df` for the real Docker estimate: 85-103 s here, too slow for a scan.
- Measuring APFS clones exactly: needs a per-file system call over millions of files. The
  measured free-space change answers the question at no cost.
- Rewriting in another language: against the single-file design.

## Next implementation step

Smoke scenarios for the requirements above, seen failing on the previous script.
