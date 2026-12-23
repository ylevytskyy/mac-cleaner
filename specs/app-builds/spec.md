# App builds in project folders

Status: approved by the user on 2026-12-01 (the safety exception and the confirmation rules).

## Goal

Add the category `app_builds` (group `mobile`). It finds finished mobile app builds
stored inside local projects, and deletes the ones the user confirms.

## Terms

- **Build file**: a finished `.apk`, `.aab` or `.ipa` file.
- **Archive**: an `.xcarchive` directory. It may hold the only dSYMs for a shipped version.
- **Project**: the git repository that contains the build. When that repository is the
  search root itself (or is above it), the project is the first two folders below the root,
  or the first one if the build is not that deep.
- **Recent**: modified less than 7 days ago. For an archive, the newest item
  anywhere inside it counts, including the archive folder itself.

## Safety rule exception

This is the fourth exception to "no dynamic path construction for `rm -rf`". It cannot be
widened by other categories. All of these conditions must hold for every deleted path:

1. The search root is the hardcoded `$HOME/Documents/Projects`. No flag or environment
   variable other than `HOME` changes it. If `Documents` or `Projects` is a symlink, the
   category is skipped.
2. The path matches one of these output locations, relative to a folder below the root:

   | Location | Types |
   |---|---|
   | `builds/<file>` | apk, aab, ipa, xcarchive |
   | `build/outputs/{apk,bundle}/<variant>/<file>` | apk, aab |
   | `build/outputs/{apk,bundle}/<flavor>/<type>/<file>` | apk, aab |
   | `app/release/<file>` | apk, aab |
   | `build/export/<file>` | ipa |
   | `build/<file>` | xcarchive |

3. No folder in the path is named `rnd` (in any letter case), `node_modules`, `Pods`,
   `vendor`, `DerivedData`, `intermediates`, `.git`, `.claude`, `.build` or `.cxx`.
4. Neither the build nor any folder between it and the root is a symlink. Build files are
   regular files, and archives are directories.
5. Git proves that the build is untracked: its work tree contains the build, a
   case-insensitive search finds no tracked files there, and git lists the build among its
   untracked files. No output from git is not proof on its own. If git reports an error, or
   the build is not in a repository, the build is left alone. So is an archive that contains
   a `.git` entry. If git is missing, the category is skipped.
6. The build is not recent. If its date cannot be read, it is left alone.

Conditions 2-6 are checked when the build is found and again right before it is deleted.
Only the matched file or archive is deleted, never its parent folder. Build files are
deleted without a recursive flag.

Being git-ignored is not evidence that a file is disposable: firmware images and rollback
copies can be git-ignored too. This is why the locations are an allowlist.

## Confirmation

- Each project lists the path, size and date of every build before any prompt. Recent
  builds are listed as kept.
- Build files: one y/N prompt per project. `--yes` does not skip it.
- Archives: a separate step per project that requires typing `DELETE`. `--yes` does not
  skip it. It does not depend on the answer about build files.
- End of input (EOF) declines both.
- `--dry-run` still prompts and deletes nothing. `--scan` never prompts and counts only
  builds that could be deleted.

## Definition of done

`python3 -I specs/app-builds/smoke.py` exits with 0. It runs the real script with a
temporary `HOME` and covers every condition above that can be set up with files, plus
confirmation, EOF, dry run, scan, partial failure and a second run. It fails against the
script as it was before this change. `zsh -n mac-cleaner.sh` and the existing smoke tests
keep their baseline results. `--scan --only app_builds` and
`--dry-run --only app_builds </dev/null` on the real Mac exit with 0, list no `rnd` path
and delete nothing.

## Open questions

None.

## Deliberately does NOT do

- Delete whole Gradle or Xcode build folders, or Gradle intermediates.
- Search outside `~/Documents/Projects`, or delete builds stored on EAS, Firebase,
  TestFlight or any other service.
- Keep the newest build of each project: only the 7-day rule applies.
- Name any specific project in the script or the docs.
- Change the `archives` category, which covers Xcode's own archive folder.

## Alternatives considered

- **Hardcode each project's output folder.** This fits the original rule, but it misses new
  projects and puts private project names in the repository.
- **Delete any git-ignored file with a build extension.** Rejected because it would also
  match firmware images and rollback copies that are not build output.
- **Find and list only.** This needs no exception, but does not do the requested deletion.

## Next implementation step

Make `--scan --only app_builds` report only builds in the allowed locations.
