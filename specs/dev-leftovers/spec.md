# Leftovers of mobile and Node development

Status: assumptions marked (A) were chosen by the author. The request, after a manual cleanup of
this Mac: "delete everything except: Trae, Chrome's built-in AI model" and "update the script".

## Goal
The script finds by itself the large leftovers that the manual cleanup of 2026-12-27 had to delete
by hand, where the safety rules allow it.

## Evidence that it is needed (real Mac, 2026-12-27)
| Leftover | Freed by hand | Before this change |
|---|---|---|
| Copies of apps that Xcode installed on devices (CoreDevice) | 7.5 GB | not covered |
| Homebrew downloads of installed packages | 2.9 GB | `--scan` showed nothing: `brew cleanup -s` keeps them |
| pnpm download cache (with the smaller dotslash cache) | 2.2 GB | not covered, on the `app_caches` denylist |
| Data inside idle simulators | no exact figure | only simulators of deleted runtimes |

## Behavior
1. `brew` runs `brew cleanup -s --prune=all`, and `--scan` asks Homebrew with the same options.
2. `node_extras` also deletes `~/Library/Caches/pnpm`. While a tool started by `pnpm dlx`,
   `pnpm create` or `pnpx` runs, that folder is kept, the user is told, and the other paths are
   still cleaned. The check looks for the tool and for the pnpm that started it, because a tool may
   replace its own command line (`http-server` does). It also counts a tool that started the
   cleaner itself, and runs again right before deletion.
   `--scan` shows the folder in its own row, outside the total.
3. New category `coredevice`: `~/Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/Library/Caches/AppInstallationBinaryDeltas`.
4. New category `sim_data`: every simulator that is shut down and holds at least 50 MB (A: a reset
   one holds 18 MB) gets its own y/N, then `xcrun simctl erase <id>`. Name and id stay; apps, logins
   and files inside go. `--yes` never answers this prompt. Running simulators are not offered.

## Definition of done
The scenarios of `smoke.py` pass on the real script in a temporary HOME, the existing suites still
pass, and `--dry-run` and `--scan` finish on the real Mac without ERROR.

## Safety
No new exception to the rule on `rm -rf`: the two new paths are literal, and simulators are reset by
`xcrun`, which refuses a running one. Ids come from `xcrun simctl list`.

## Open questions
None for this change.

## Deliberately does NOT do
Each of these was deleted by hand, but the safety rules exclude it. The user confirmed on 2026-12-27
that they stay out:
- unused Android NDK versions, old Chrome copies in `/private/var/folders` (paths are not literal);
- screenshots in project folders and AI chat history (user data, not a cache).
Also kept: the dotslash cache (excluded on purpose in cb5c930) and the 7-day limit of `temp`.

## Alternatives considered
- Simulators through `--yes`: rejected, logins and test data are not regenerable.
- Erase all simulators at once: rejected, each belongs to a different project.
- `rm -rf "$(brew --cache)"`: rejected, a path from a variable; Homebrew does the same itself.

## Next implementation step
Write the first failing scenario (`brew`).
