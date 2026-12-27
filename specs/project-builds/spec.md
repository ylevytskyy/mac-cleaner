# Build folders in project folders

Status: approved by the user on 2026-12-27 (the safety exception, the four folder
kinds and the rules below). Points marked "assumption" or "added" were decided during the build.

## Goal

Add the category `project_builds` (group `dev`). It finds build folders inside local
projects that the project's own tools recreate, and deletes the ones the user confirms.

## Terms

- **Build folder**: one of the four kinds in condition 2.
- **Project**: as in `specs/app-builds/spec.md`: the git repository that holds the folder, or
  the first two folders below the search root when that repository is the root itself.
- **In use**: a running program has the folder, or anything in it, open, as its working
  directory or as its program file. A folder with a file changed in the last 5 minutes also
  counts (assumption: a build tool such as Gradle holds no file open between its steps).

## Safety rule exception

This is the sixth exception to "no dynamic path construction for `rm -rf`". It cannot be
widened by other categories. All of these conditions must hold for every deleted path:

1. The search root is the hardcoded `$HOME/Documents/Projects`. No flag or environment
   variable other than `HOME` changes it. If `Documents` or `Projects` is a symlink, the
   category is skipped.
2. The path is one of these folders, and the marker is a regular file (not a symlink).
   `X` is a folder below the root, never the root itself:

   | Kind | Folder | Marker |
   |---|---|---|
   | Rust debug build | `X/target/debug` | `X/Cargo.toml` |
   | Android intermediates | `X/build/intermediates` | `X/build.gradle` or `X/build.gradle.kts` |
   | Android native build | `X/.cxx` | `X/build.gradle` or `X/build.gradle.kts` |
   | Swift package build | `X/.build` | `X/Package.swift` |
   | CocoaPods | `X/Pods` | `X/Podfile.lock` |

3. No folder above it is named `rnd`, `node_modules`, `Pods`, `vendor`, `DerivedData`,
   `intermediates`, `.git`, `.claude`, `.build` or `.cxx` (in any letter case).
4. Neither the folder nor any folder between it and the root is a symlink.
5. Git proves that nothing in the folder is tracked, with the same checks as `app_builds`.
   Every repository above the folder is asked, not only the nearest one, and names are
   compared without letter case. A folder outside a repository, or one git reports an error
   for, is left alone. If git is missing, the category is skipped.
6. The folder holds no git repository of its own, bare ones included, because that could be somebody's work.
   Swift's own package copies (`checkouts` and `repositories`) are the only exception.
7. The folder is not in use. If open files cannot be listed, or the folder's name holds a
   character that `lsof` prints differently (such as a control character, an invisible
   formatting character or a backslash), it is
   left alone (assumption).
8. A Swift `.build` holds only what Swift itself puts there for a debug build: its known
   files and folders, and no `.app`, `.xcarchive`, `.ipa`, `.dmg` or `.pkg` outside the
   package copies. The package copies and the rest of `artifacts` (binary packages that Swift
   downloads) are not inspected. Swift keeps debug and release builds in the same folder, so a folder with
   anything else, such as a release build, stays as a whole. (Added after the approval, to
   keep its rule that release builds and finished apps are left alone.)

All conditions are checked when the folder is found and again before it is deleted. The
in-use check comes last. A program that opens the folder in the moment between that check
and the deletion is not noticed.

`lsof` shows only the user's own programs. One that another user runs, for example with
`sudo`, is noticed only if it changed a file in the last 5 minutes.
There is no age limit: projects built every day would never qualify.

## Confirmation

- Each project lists the size and path of every build folder before its prompt. A folder in
  use, or with more than a debug build, is listed as kept, with the reason. A virtual machine is named as
  "Docker or another virtual machine": it holds the files of every folder that a container
  shares.
- One y/N prompt per project. `--yes` does not skip it, and end of input declines.
- `--dry-run` still prompts and deletes nothing. `--scan` never prompts and counts only
  folders that could be deleted.

## Definition of done

`python3 -I specs/project-builds/smoke.py` exits with 0, and
`python3 -I specs/project-builds/mutants.py` shows that removing any single condition makes
a scenario fail. Every existing suite keeps its result. On the real Mac `--scan` and
`--dry-run` with this category exit with 0 and delete nothing.

## Open questions

None.

## Deliberately does NOT do

- Delete finished apps, `build/outputs`, release mappings, `target/release` or Swift release
  builds. Android intermediates of release builds are deleted: the
  approved folder holds debug and release ones together (assumption, not named in the approval).
- Delete emulators, simulators or `node_modules`.
- Delete Xcode build folders with a custom name or Rust test variants: they have no standard
  name, and one held a token file.
- Change what `app_builds` finds or deletes.

## Alternatives considered

- **A 7-day age limit, as in `app_builds`.** Rejected: the largest folder is rebuilt daily.
- **`cargo clean`, `./gradlew clean`, `swift package clean`.** Rejected: they run code from the
  project, and `cargo clean` also deletes release builds.
- **Any git-ignored folder.** Rejected: ignored does not mean disposable.

## Next implementation step

Make `--scan --only project_builds` report the four kinds.
