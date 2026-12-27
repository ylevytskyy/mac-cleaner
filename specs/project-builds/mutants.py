"""Prove that the scenarios can fail: remove each safety condition in turn.

Every mutant is a copy of mac-cleaner.sh with one condition of spec.md removed. The
scenario named beside it must fail on that copy. Scenarios run in the same sandbox.

Run: python3 -I specs/project-builds/mutants.py
"""

from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve()
SCRIPT = HERE.parents[2] / "mac-cleaner.sh"
START = "# ── build folders in project folders"
SAFE = '_project_build_safe "$root" "$p"'

# condition: (scenario that must fail, [(text, replacement), ...])
MUTANTS = {
    "1 symlinked root": ("scan_skips_a_symlinked_search_root", [
        ('  [[ ! -L "$HOME/Documents" && ! -L "$root" ]] || return 1\n', ""),
        ('if [[ -L "$HOME/Documents" || -L "$root" ]]; then', "if false; then")]),
    "2 marker": ("scan_ignores_folders_without_a_marker", [
        ('  _project_build_marked "$p" || return 1\n', "")]),
    "2 marker is not a symlink": ("scan_ignores_folders_without_a_marker", [
        (' && ! -L "$dir/$file" ]]', " ]]")]),
    "2 folder below the root": ("scan_ignores_a_build_folder_of_the_search_root_itself", [
        ("(( start >= 2 )) || return 1", "(( start >= 1 )) || return 1")]),
    "3 excluded folders": ("scan_ignores_excluded_folders", [
        ("(( ! ${APP_BUILD_EXCLUDED[(Ie)${part:l}]} )) || return 1", ":"),
        ('    -o \\( -type d \\( "${APP_BUILD_EXCLUDED_FIND[@]}" \\) -prune \\)\n', "\n")]),
    "4 symlinks": ("a_folder_that_changes_during_the_prompt_is_kept", [
        ('[[ -d "$p" && ! -L "$p" ]] || return 1', ":"),
        ('[[ "${p:A}" == "${root:A}/$rel" ]] || return 1', ":"),
        ('if [[ "${p:A}" != "${root:A}/${p#$root/}" ]]; then', "if false; then")]),
    "5 git proof": ("scan_ignores_a_folder_with_a_tracked_file", [
        ('  _app_build_untracked "$p" || return 1\n', ""),
        ('  _project_build_unlisted "$p" || return 1\n', "")]),
    "5 every repository, any letter case": ("scan_ignores_files_tracked_under_another_name", [
        ('  _project_build_unlisted "$p" || return 1\n', "")]),
    "5 letter case in the C locale": ("scan_ignores_files_tracked_under_another_name", [
        ("  local LC_ALL=en_US.UTF-8   # in the C locale (L)", "  # (L)")]),
    "5 end mark": ("scan_ignores_files_tracked_under_another_name", [
        ('[[ "$name" == /end ]] && break', '[[ "$name" == /end || "$name" == complete: ]] && name=/end && break')]),
    "4 last symlink check": ("a_symlink_swapped_in_after_the_safety_check_is_kept", [
        ('if [[ "${p:A}" != "${root:A}/${p#$root/}" ]]; then', "if false; then")]),
    "5 error from git": ("scan_ignores_folders_git_cannot_vouch_for", [
        ('  _app_build_untracked "$p" || return 1\n', ""),
        ('[[ "$name" == /end ]] || return 1', ":")]),
    "5 missing git": ("missing_git_skips_the_category", [("if ! have git; then", "if false; then")]),
    "6 repository inside": ("scan_ignores_a_folder_with_a_repository_inside", [
        ('  _project_build_no_repository "$p"\n', "")]),
    "6 bare repository": ("scan_ignores_a_bare_repository_inside", [
        ("-o -type f -name HEAD -execdir /bin/test -d objects -a -d refs \\;", "")]),
    "6 and 7 unreadable folder": ("scan_ignores_a_folder_that_cannot_be_read_completely", [
        ("-print -quit 2>/dev/null)\" || return 1", "-print -quit 2>/dev/null)\" || true"),
        ("elif ! recent=\"$(/usr/bin/find -P \"$p\" -mmin -5 -print -quit 2>/dev/null)\" ||",
         "elif recent=\"$(/usr/bin/find -P \"$p\" -mmin -5 -print -quit 2>/dev/null || true)\" &&")]),
    "8 debug layout": ("swift_folders_with_more_than_a_debug_build_are_kept", [
        ('  _swift_debug_layout "$1" || return 0\n', "")]),
    "8 folders, not files": ("swift_folders_with_more_than_a_debug_build_are_kept", [
        ('  [[ -d "$dir" ]] || return 1\n', "")]),
    "8 folders, not files, one level down": ("swift_folders_with_more_than_a_debug_build_are_kept", [
        ('[[ -d "$dir/$name" ]] || return 1 ;;', ";;")]),
    "8 app": ("swift_folders_with_more_than_a_debug_build_are_kept", [("-iname '*.app' -o", "")]),
    "6 Swift exception only for Swift": ("scan_counts_swift_package_copies", [
        ('if [[ "${1:t}" == .build ]]; then own', "if true; then own")]),
    "7 open files": ("folders_in_use_are_kept", [
        ('elif [[ "${holders[i]}" != free ]]; then', "elif false; then")]),
    "7 changed minutes ago": ("a_folder_changed_minutes_ago_is_kept", [("-mmin -5", "-mmin -3")]),
    "7 letter case": ("letter_case_does_not_hide_an_open_file", [
        ("path = tolower(substr($0, 2))", "path = substr($0, 2)")]),
    "7 in-use check comes last": ("a_folder_opened_during_the_last_checks_is_kept", [
        ('    if ! _project_build_safe "$root" "$p"; then', '    _project_builds_busy "$p"\n    if ! _project_build_safe "$root" "$p"; then'),
        ("    # After the slow checks: a program may have started to use the folder meanwhile.\n    _project_builds_busy \"$p\"\n", "")]),
    "7 list cannot be trusted": ("nothing_is_deleted_when_open_files_cannot_be_listed", [
        ("if (!seen) exit 1", "")]),
    "7 names lsof prints differently": ("names_lsof_prints_differently_are_kept", [
        (' || [[ "$p" == *[^[:print:]]* || "$p" =~ \'[^[:print:]]\' || "$p" == *\\\\* ]]; then', "; then")]),
    "7 names only zsh calls printable": ("invisible_characters_do_not_hide_an_open_file", [
        (' || "$p" =~ \'[^[:print:]]\'', "")]),
    "recheck of the folder": ("a_folder_that_changes_during_the_prompt_is_kept", [
        (f"if ! {SAFE}; then", "if false; then")]),
    "recheck of its use": ("a_folder_opened_during_the_prompt_is_kept", [
        ('if [[ -n "${reply[1]}" ]]; then', "if false; then")]),
    "prompt despite --yes": ("yes_deletes_nothing_without_an_answer", [
        ('if confirm_explicit "Delete', 'if confirm "Delete')]),
    "dry run": ("dry_run_asks_and_deletes_nothing", [
        ('run_cmd "delete build folder" /bin/rm', "/bin/rm")]),
}


def check(item):
    name, (scenario, edits) = item
    head, tail = SCRIPT.read_text().split(START, 1)
    for old, new in edits:
        if tail.count(old) != 1:
            return f"STALE  {name}: {tail.count(old)} matches for {old.strip()!r}"
        tail = tail.replace(old, new)
    with tempfile.TemporaryDirectory(prefix="mac-cleaner-mutant-") as folder:
        copy = Path(folder) / "mac-cleaner.sh"
        copy.write_text(head + START + tail)
        copy.chmod(0o755)
        if subprocess.run(["/bin/zsh", "-n", str(copy)], capture_output=True).returncode:
            return f"STALE  {name}: the copy has a syntax error"
        run = subprocess.run(
            [sys.executable, "-I", str(HERE.with_name("smoke.py")), scenario],
            env={**os.environ, "MAC_CLEANER_SCRIPT": str(copy)}, capture_output=True, text=True)
    failed = [x for x in run.stdout.splitlines() if x.startswith(f"FAIL {scenario}")]
    if run.returncode == 1 and failed:
        return f"KILLED {name}: {failed[0].split(': ', 1)[1]}"
    return f"ALIVE  {name}: {scenario} did not fail\n{run.stdout}{run.stderr}"


def main():
    with ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(check, MUTANTS.items()))
    print("\n".join(results))
    killed = sum(r.startswith("KILLED") for r in results)
    print(f"{killed} of {len(results)} mutants killed")
    sys.exit(0 if killed == len(results) else 1)


if __name__ == "__main__":
    main()
