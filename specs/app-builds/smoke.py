"""End-to-end checks for the app_builds category (see spec.md).

Each scenario runs the real mac-cleaner.sh with its own temporary HOME and
--only app_builds. Nothing outside the temporary folder is deleted.

Run: python3 -I specs/app-builds/smoke.py [scenario ...]
Set MAC_CLEANER_SCRIPT to check another copy of the script.
"""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


SCRIPT = Path(
    os.environ.get("MAC_CLEANER_SCRIPT")
    or Path(__file__).resolve().parents[2] / "mac-cleaner.sh"
)
DAY = 86400


def age(target, days):
    stamp = time.time() - days * DAY
    os.utime(target, (stamp, stamp))


class Sandbox:
    def __init__(self, root):
        self.home = root / "home"
        self.projects = self.home / "Documents/Projects"
        self.projects.mkdir(parents=True)
        self.env = {
            "HOME": str(self.home),
            "PATH": "/usr/bin:/bin",
            "LANG": "en_US.UTF-8",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
        }

    def git(self, repo, *args):
        subprocess.run(
            ["git", "-C", str(repo), *args],
            env=self.env, check=True, capture_output=True,
        )

    def repo(self, name):
        folder = self.projects / name
        folder.mkdir(parents=True, exist_ok=True)
        self.git(folder, "init", "-q")
        return folder

    def build(self, target, days=30, size=8192):
        """Create a build file, or an archive when the name ends in .xcarchive."""
        if target.suffix == ".xcarchive":
            (target / "dSYMs").mkdir(parents=True)
            (target / "dSYMs/app").write_bytes(b"x" * size)
            (target / "Info.plist").write_text("plist")
            for item in ("Info.plist", "dSYMs/app", "dSYMs"):
                age(target / item, days)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(b"x" * size)
        age(target, days)
        return target

    @property
    def log(self):
        log_file = self.home / ".mac-cleaner.log"
        return log_file.read_text() if log_file.exists() else ""

    def run(self, *args, input=""):
        result = subprocess.run(
            ["/bin/zsh", str(SCRIPT), "--only", "app_builds", *args],
            env=self.env, input=input, text=True, capture_output=True, timeout=60,
        )
        out = result.stdout + result.stderr
        expect(result.returncode == 0, f"exit code {result.returncode}, expected 0", out)
        return out


def expect(condition, message, out=""):
    if not condition:
        raise AssertionError(message + (f"\n--- output ---\n{out[-3000:]}" if out else ""))


def scan_reports_only_builds_in_allowed_locations(sb):
    repo = sb.repo("alpha")
    allowed = [
        "builds/a.apk",
        "builds/b.aab",
        "builds/c.ipa",
        "builds/d.xcarchive",
        "android/app/build/outputs/apk/debug/e.apk",
        "android/app/build/outputs/apk/qa/release/f.apk",
        "android/app/build/outputs/bundle/release/g.aab",
        "android/app/release/h.apk",
        "ios/build/export/i.ipa",
        "ios/build/j.xcarchive",
    ]
    for name in allowed:
        sb.build(repo / name, size=1024 * 1024)
    for name in (
        "firmware/backup.apk",
        "rnd/builds/rollback.apk",
        "RND/builds/rollback2.apk",
        "node_modules/pkg/builds/x.apk",
        "android/app/build/intermediates/apk/debug/x.apk",
        "android/app/build/outputs/apk/a/b/c/deep.apk",
        "builds/nested/x.apk",
        "builds/notes.txt",
        "ios/Archives/x.xcarchive",
    ):
        sb.build(repo / name, size=50 * 1024 * 1024 if name.startswith("rnd") else 8192)
    out = sb.run("--scan")
    row = [line for line in out.splitlines() if "App builds" in line]
    expect(len(row) == 1, "scan has no App builds row", out)
    # Ten builds of 1 MB each, plus a few KB of archive metadata.
    expect("10.0" in row[0] and "MB" in row[0], "scan total is not the ten allowed builds", out)
    expect(all((repo / name).exists() for name in allowed), "scan deleted a build", out)


def no_builds_found(sb):
    out = sb.run("--scan")
    expect("App builds" not in out, "scan counted a build that must be kept", out)


def scan_ignores_builds_tracked_by_git(sb):
    repo = sb.repo("alpha")
    tracked = sb.build(repo / "builds/fixture.apk")
    archive = sb.build(repo / "builds/fixture.xcarchive")
    magic = sb.build(repo / "builds/[ab].apk")
    sb.git(repo, "--literal-pathspecs", "add", "-f", str(tracked), str(archive), str(magic))
    no_builds_found(sb)


def scan_ignores_builds_outside_a_repository(sb):
    sb.build(sb.projects / "loose/builds/a.apk")
    no_builds_found(sb)


def scan_ignores_builds_when_git_reports_an_error(sb):
    repo = sb.repo("alpha")
    sb.build(repo / "builds/a.apk")
    (repo / ".git/index").write_bytes(b"not an index")
    no_builds_found(sb)


def scan_ignores_builds_from_the_last_7_days(sb):
    repo = sb.repo("alpha")
    sb.build(repo / "builds/a.apk", days=6.9)
    sb.build(repo / "builds/future.apk", days=-2)
    sb.build(repo / "builds/b.xcarchive", days=6.9)
    touched = sb.build(repo / "builds/c.xcarchive", days=30)
    age(touched / "Info.plist", 1)
    no_builds_found(sb)


def scan_counts_builds_older_than_7_days(sb):
    sb.build(sb.repo("alpha") / "builds/a.apk", days=7.1)
    expect("App builds" in sb.run("--scan"), "scan missed a 7.1-day-old build")


def scan_ignores_symlinks(sb):
    repo = sb.repo("alpha")
    outside = sb.build(sb.home / "outside/builds/a.apk")
    (repo / "builds").mkdir()
    (repo / "builds/link.apk").symlink_to(outside)
    (repo / "builds/link.xcarchive").symlink_to(outside.parent)
    (repo / "app").symlink_to(outside.parent.parent)
    no_builds_found(sb)


def scan_skips_a_symlinked_search_root(sb):
    repo = sb.repo("alpha")
    sb.build(repo / "builds/a.apk")
    real = sb.home / "real-projects"
    sb.projects.rename(real)
    sb.projects.symlink_to(real)
    no_builds_found(sb)
    expect("reason=symlinked_root" in sb.log, "symlinked root was not logged", sb.log)


def scan_works_without_a_projects_folder(sb):
    sb.projects.rmdir()
    no_builds_found(sb)


def two_projects(sb):
    alpha, beta = sb.repo("alpha"), sb.repo("beta")
    return {
        "alpha_apk": sb.build(alpha / "builds/a.apk"),
        "alpha_ipa": sb.build(alpha / "ios/build/export/a.ipa"),
        "alpha_archive": sb.build(alpha / "ios/build/a.xcarchive"),
        "beta_apk": sb.build(beta / "builds/b.apk"),
    }


def left(builds):
    return {name for name, item in builds.items() if item.exists()}


def lists_every_build_before_the_first_prompt(sb):
    builds = two_projects(sb)
    recent = sb.build(sb.projects / "alpha/builds/new.apk", days=1)
    out = sb.run()
    before_prompt = out.split("[y/N]")[0]
    for item in (builds["alpha_apk"], builds["alpha_ipa"], builds["alpha_archive"]):
        line = [l for l in before_prompt.splitlines() if str(item.relative_to(sb.projects)) in l]
        expect(len(line) == 1, f"{item.name} is not listed before the prompt", out)
        date = time.strftime("%Y-%m-%d", time.localtime(item.stat().st_mtime))
        expect(date in line[0] and "KB" in line[0], f"{item.name} has no date or size", out)
    kept = [l for l in before_prompt.splitlines() if "builds/new.apk" in l]
    expect(len(kept) == 1 and "kept" in kept[0], "the recent build is not listed as kept", out)
    expect(recent.exists(), "the recent build was deleted", out)


def end_of_input_declines_even_with_yes(sb):
    builds = two_projects(sb)
    out = sb.run("--yes")
    expect(left(builds) == set(builds), "--yes deleted a build without an answer", out)
    expect("category=app_builds" in sb.log and "DECLINE" in sb.log, "no DECLINE logged", sb.log)


def build_files_are_confirmed_per_project(sb):
    builds = two_projects(sb)
    # alpha files: yes. alpha archives: no DELETE. beta files: no.
    out = sb.run("--yes", input="y\nno\nn\n")
    expect(left(builds) == {"alpha_archive", "beta_apk"}, "wrong builds were deleted", out)
    expect((sb.projects / "alpha/builds").is_dir(), "a parent folder was deleted", out)
    expect("CLEAN" in sb.log and "freed_total=0 " not in sb.log, "freed bytes not logged", sb.log)


def archives_need_the_exact_word_delete(sb):
    builds = two_projects(sb)
    out = sb.run("--yes", input="n\ndelete\nn\n")
    expect(left(builds) == set(builds), "lowercase delete was accepted", out)
    out = sb.run("--yes", input="n\nDELETE\nn\n")
    expect(left(builds) == set(builds) - {"alpha_archive"}, "DELETE removed the wrong items", out)


def dry_run_deletes_nothing(sb):
    builds = two_projects(sb)
    out = sb.run("--dry-run", input="y\nDELETE\ny\n")
    expect(left(builds) == set(builds), "dry run deleted a build", out)
    expect(out.count("[dry-run] /bin/rm") == 4, "dry run did not print all four commands", out)


def recent_builds_survive_confirmation(sb):
    repo = sb.repo("alpha")
    old = sb.build(repo / "builds/old.apk")
    new = sb.build(repo / "builds/new.apk", days=1)
    out = sb.run(input="y\n")
    expect(not old.exists() and new.exists(), "the 7-day rule was not applied", out)


def unusual_names_are_handled_literally(sb):
    repo = sb.repo("al pha")
    odd = [sb.build(repo / "builds" / name) for name in
           ("-rf.apk", "a b.apk", "$(touch pwned).apk", "quote'.apk", "*.apk", "line\nbreak.apk")]
    keep = sb.build(repo / "other/keep.apk")
    out = sb.run(input="y\n")
    expect(not any(item.exists() for item in odd), "an oddly named build was not deleted", out)
    expect(keep.exists(), "a build outside the allowed locations was deleted", out)
    expect("line\nbreak" not in out + sb.log, "a raw newline reached the output or the log", out)


def repository_at_the_search_root_groups_by_two_folders(sb):
    sb.git(sb.projects, "init", "-q")
    one = sb.build(sb.projects / "client/one/builds/a.apk")
    two = sb.build(sb.projects / "client/two/builds/b.apk")
    out = sb.run(input="y\nn\n")
    expect(not one.exists() and two.exists(), "projects were not asked about separately", out)
    expect("client/one" in out and "client/two" in out, "project names are missing", out)


def failed_delete_is_an_error_and_the_run_continues(sb):
    builds = two_projects(sb)
    locked = builds["alpha_apk"].parent
    locked.chmod(0o555)
    try:
        out = sb.run(input="y\nno\ny\n")
    finally:
        locked.chmod(0o755)
    expect(left(builds) == {"alpha_apk", "alpha_archive"}, "the run did not continue", out)
    expect("ERROR" in sb.log and "partial=true" in sb.log, "the failure was not logged", sb.log)
    expect("END" in sb.log, "the run did not finish", sb.log)


def second_run_finds_nothing(sb):
    two_projects(sb)
    sb.run(input="y\nDELETE\ny\n")
    out = sb.run()
    expect("[y/N]" not in out and "none found" in out, "the second run found builds", out)


def build_changed_during_the_prompt_is_kept(sb):
    for change in ("rewritten", "tracked", "symlinked", "folder_symlinked"):
        repo = sb.repo(change)
        item = sb.build(repo / "builds/a.apk")
        # A repository, so that only the symlink check can protect this build.
        outside = sb.build(sb.home / f"outside-{change}/a.apk")
        sb.git(outside.parent, "init", "-q")
        process = subprocess.Popen(
            ["/bin/zsh", str(SCRIPT), "--only", "app_builds"], env=sb.env, text=True,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        )
        out = ""
        while "[y/N]" not in out:
            char = process.stdout.read(1)
            expect(char != "", f"{change}: the script ended before its prompt", out)
            out += char
        if change == "rewritten":
            item.write_bytes(b"new build")
        elif change == "tracked":
            sb.git(repo, "add", "-f", "builds/a.apk")
        elif change == "symlinked":
            item.unlink()
            item.symlink_to(outside)
        else:
            item.parent.rename(repo / "moved")
            item.parent.symlink_to(outside.parent)
        out += process.communicate("y\n", timeout=60)[0]
        expect(process.returncode == 0, f"{change}: exit code {process.returncode}", out)
        expect(os.path.lexists(item), f"{change}: the changed build was deleted", out)
        expect(outside.exists(), f"{change}: a file outside the project was deleted", out)
        expect("changed since it was listed" in out, f"{change}: no message shown", out)
        # Remove this project so the next case has exactly one prompt.
        repo.rename(sb.home / f"done-{change}")


def commit(sb, repo, *names):
    sb.git(repo, "add", "-f", *names)
    sb.git(repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid",
           "commit", "-q", "-m", "fixture")


def tracked_folder_renamed_only_by_case_is_kept(sb):
    repo = sb.repo("alpha")
    sb.git(repo, "config", "core.ignorecase", "true")
    sb.build(repo / "Builds/a.apk")
    sb.build(repo / "Builds/b.xcarchive")
    commit(sb, repo, "Builds")
    (repo / "Builds").rename(repo / "tmp")
    (repo / "tmp").rename(repo / "builds")
    no_builds_found(sb)


def tracked_file_renamed_only_by_case_is_kept(sb):
    repo = sb.repo("alpha")
    sb.git(repo, "config", "core.ignorecase", "true")
    item = sb.build(repo / "builds/a.apk")
    commit(sb, repo, "builds/a.apk")
    item.rename(repo / "builds/tmp")
    (repo / "builds/tmp").rename(repo / "builds/A.apk")
    no_builds_found(sb)


def tracked_build_is_kept_when_core_worktree_is_wrong(sb):
    repo = sb.repo("alpha")
    sb.build(repo / "builds/a.apk")
    commit(sb, repo, "builds/a.apk")
    elsewhere = sb.home / "elsewhere"
    elsewhere.mkdir()
    sb.git(repo, "config", "core.worktree", str(elsewhere))
    no_builds_found(sb)


def tracked_build_is_kept_when_the_repository_is_marked_bare(sb):
    repo = sb.repo("alpha")
    sb.build(repo / "builds/a.apk")
    commit(sb, repo, "builds/a.apk")
    sb.git(repo, "config", "core.bare", "true")
    no_builds_found(sb)


def inherited_git_variables_do_not_hide_a_tracked_build(sb):
    repo, other = sb.repo("alpha"), sb.repo("other")
    sb.build(repo / "builds/a.apk")
    commit(sb, repo, "builds/a.apk")
    sb.env.update(GIT_DIR=str(other / ".git"), GIT_WORK_TREE=str(repo))
    no_builds_found(sb)


def archive_with_its_own_git_history_is_kept(sb):
    repo = sb.repo("alpha")
    archive = sb.build(repo / "builds/a.xcarchive")
    sb.git(archive, "init", "-q")
    commit(sb, archive, "dSYMs")
    for folder, _, names in os.walk(archive):
        for name in names:
            age(Path(folder) / name, 30)
        age(folder, 30)
    no_builds_found(sb)


def archive_with_recently_changed_contents_is_kept(sb):
    repo = sb.repo("alpha")
    archive = sb.build(repo / "builds/a.xcarchive")
    age(archive / "dSYMs/app", 1)
    age(archive / "dSYMs", 30)
    no_builds_found(sb)


def unusual_folder_names_cannot_forge_output(sb):
    names = ("evil\nINJECTED run=deadbeef END", "-n", "back\\tslash", 'quo"te')
    for name in names:
        sb.build(sb.repo(name) / "builds/a.apk")
    out = sb.run()
    both = out + sb.log
    expect(not any(l.startswith("INJECTED") for l in both.splitlines()), "a line was forged", both)
    expect("from -n?" in out, "the project named -n has no name", out)
    expect("back\\tslash" in out and "\t" not in both, "a backslash was interpreted", both)
    expect('project="quo\\"te"' in sb.log, "a quote was not escaped in the log", sb.log)


def every_excluded_folder_is_ignored(sb):
    repo = sb.repo("alpha")
    for name in ("rnd", "node_modules", "Pods", "vendor", "DerivedData",
                 "intermediates", ".claude", ".build", ".cxx"):
        sb.build(repo / name / "builds/a.apk")
        sb.build(repo / "x" / name.upper() / "builds/a.apk")
    no_builds_found(sb)


def scan_skips_a_symlinked_documents_folder(sb):
    sb.build(sb.repo("alpha") / "builds/a.apk")
    documents = sb.home / "Documents"
    documents.rename(sb.home / "real-documents")
    documents.symlink_to(sb.home / "real-documents")
    no_builds_found(sb)
    expect("reason=symlinked_root" in sb.log, "symlinked Documents was not logged", sb.log)


def missing_git_skips_the_category(sb):
    sb.build(sb.repo("alpha") / "builds/a.apk")
    tools = sb.home / "tools"
    tools.mkdir()
    for tool in Path("/usr/bin").iterdir():
        if tool.name != "git":
            (tools / tool.name).symlink_to(tool)
    sb.env["PATH"] = f"{tools}:/bin"
    no_builds_found(sb)
    expect("reason=tool_not_installed" in sb.log, "missing git was not logged", sb.log)


def inherited_pathspec_settings_do_not_hide_builds(sb):
    sb.build(sb.repo("alpha") / "builds/a.apk")
    for name in ("LITERAL", "GLOB", "NOGLOB", "ICASE"):
        variable = f"GIT_{name}_PATHSPECS"
        sb.env[variable] = "1"
        out = sb.run("--scan")
        del sb.env[variable]
        expect("App builds" in out, f"{variable} hid an untracked build", out)


def inherited_git_index_does_not_hide_a_tracked_build(sb):
    repo = sb.repo("alpha")
    sb.build(repo / "builds/a.apk")
    commit(sb, repo, "builds/a.apk")
    sb.env["GIT_INDEX_FILE"] = str(sb.home / "empty-index")
    no_builds_found(sb)


def repository_fsmonitor_command_is_not_run(sb):
    repo = sb.repo("alpha")
    sb.build(repo / "builds/a.apk")
    marker, hook = sb.home / "hook-ran", sb.home / "hook"
    hook.write_text(f'#!/bin/sh\n/usr/bin/touch "{marker}"\n')
    hook.chmod(0o755)
    sb.git(repo, "config", "core.fsmonitor", str(hook))
    expect("App builds" in sb.run("--scan"), "the untracked build was not found")
    expect(not marker.exists(), "a command from the repository settings was run")


SCENARIOS = [
    scan_reports_only_builds_in_allowed_locations,
    scan_ignores_builds_tracked_by_git,
    scan_ignores_builds_outside_a_repository,
    scan_ignores_builds_when_git_reports_an_error,
    scan_ignores_builds_from_the_last_7_days,
    scan_counts_builds_older_than_7_days,
    scan_ignores_symlinks,
    scan_skips_a_symlinked_search_root,
    scan_works_without_a_projects_folder,
    lists_every_build_before_the_first_prompt,
    end_of_input_declines_even_with_yes,
    build_files_are_confirmed_per_project,
    archives_need_the_exact_word_delete,
    dry_run_deletes_nothing,
    recent_builds_survive_confirmation,
    unusual_names_are_handled_literally,
    repository_at_the_search_root_groups_by_two_folders,
    failed_delete_is_an_error_and_the_run_continues,
    second_run_finds_nothing,
    build_changed_during_the_prompt_is_kept,
    tracked_folder_renamed_only_by_case_is_kept,
    tracked_file_renamed_only_by_case_is_kept,
    tracked_build_is_kept_when_core_worktree_is_wrong,
    tracked_build_is_kept_when_the_repository_is_marked_bare,
    inherited_git_variables_do_not_hide_a_tracked_build,
    archive_with_its_own_git_history_is_kept,
    archive_with_recently_changed_contents_is_kept,
    unusual_folder_names_cannot_forge_output,
    every_excluded_folder_is_ignored,
    scan_skips_a_symlinked_documents_folder,
    missing_git_skips_the_category,
    inherited_pathspec_settings_do_not_hide_builds,
    inherited_git_index_does_not_hide_a_tracked_build,
    repository_fsmonitor_command_is_not_run,
]


def main():
    wanted = set(sys.argv[1:])
    unknown = wanted - {scenario.__name__ for scenario in SCENARIOS}
    if unknown:
        sys.exit(f"Unknown scenarios: {', '.join(sorted(unknown))}")
    failed = 0
    for scenario in SCENARIOS:
        if wanted and scenario.__name__ not in wanted:
            continue
        with tempfile.TemporaryDirectory(prefix="mac-cleaner-app-builds-") as folder:
            try:
                scenario(Sandbox(Path(folder)))
                print(f"PASS {scenario.__name__}")
            except AssertionError as error:
                failed += 1
                print(f"FAIL {scenario.__name__}: {error}")
    sys.exit(1 if failed else 0)


main()
