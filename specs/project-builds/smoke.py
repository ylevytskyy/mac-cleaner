"""Scenarios for the project_builds category (see spec.md).

Each scenario runs the real mac-cleaner.sh with its own temporary HOME, inside the
sandbox of specs/accuracy-speed/smoke.py, which forbids writes outside that folder.

Run: python3 -I specs/project-builds/smoke.py [scenario ...]
Set MAC_CLEANER_SCRIPT to check another copy of the script.
"""

from concurrent.futures import ThreadPoolExecutor
import importlib.util
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading


HERE = Path(__file__).resolve()
sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location("speed_smoke", HERE.parents[1] / "accuracy-speed/smoke.py")
speed = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(speed)
put, stub, expect, age_tree, du = speed.put, speed.stub, speed.expect, speed.age_tree, speed.du
MB = 1024 * 1024
KEY = "project_builds"

# kind: (build folder, marker), both relative to the folder X of the spec
KINDS = {
    "rust": ("target/debug", "Cargo.toml"),
    "gradle": ("build/intermediates", "build.gradle"),
    "gradle_kts": ("build/intermediates", "build.gradle.kts"),
    "cxx": (".cxx", "build.gradle"),
    "cxx_kts": (".cxx", "build.gradle.kts"),
    "swift": (".build", "Package.swift"),
    "pods": ("Pods", "Podfile.lock"),
}


class Sandbox(speed.Sandbox):
    def __init__(self, root):
        super().__init__(root)
        self.projects = self.home / "Documents/Projects"
        self.projects.mkdir(parents=True)
        self.env.update(GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")

    def git(self, repo, *args):
        subprocess.run(["git", "-C", str(repo), *args], env=self.env, check=True, capture_output=True)

    def repo(self, name):
        folder = self.projects / name
        folder.mkdir(parents=True, exist_ok=True)
        self.git(folder, "init", "-q")
        return folder

    def add(self, module, kind, size=MB, hours=1, marker=True):
        """Create a build folder of this kind in module, and its marker. Returns the folder."""
        path, name = KINDS[kind]
        folder = module / path
        put(folder / "debug/deps/unit.o", size)
        if marker:
            put(module / name, 10)
        age_tree(folder, hours / 24)
        return folder

    def clean(self, *args, input=""):
        rc, out = self.run("--only", KEY, *args, input=input)
        expect(rc == 0, f"exit code {rc}, expected 0", out)
        return out

    def scanned(self):
        """Bytes that --scan reports for the category."""
        self.log_file().unlink(missing_ok=True)
        self.out = self.clean("--scan")
        row = re.search(rf"SCAN .*category={KEY} bytes=(\d+)", self.log)
        return int(row.group(1)) if row else 0

    def clean_with(self, during, *args, prompts=1):
        """Answer y to every prompt, but call during() while the first one is open."""
        self.log_file().unlink(missing_ok=True)
        run = subprocess.Popen(
            self.isolated("/bin/zsh", str(speed.audit.SCRIPT), "--only", KEY, *args),
            env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        timer = threading.Timer(60, run.kill)
        timer.start()
        try:
            out = b""
            while b"[y/N] " not in out:
                piece = os.read(run.stdout.fileno(), 65536)
                expect(piece, "the script ended without a prompt", out.decode())
                out += piece
            during()
            out += run.communicate(b"y\n" * prompts)[0]
        finally:
            timer.cancel()
            run.kill()
            run.wait()
        expect(run.returncode == 0, f"exit code {run.returncode}, expected 0", out.decode())
        return out.decode()

    @property
    def log(self):
        """The log without run ids."""
        return re.sub(r" +run=\w+", "", super().log)

    def log_file(self):
        return self.home / ".mac-cleaner.log"


# ── what is found ────────────────────────────────────────────────────────

def scan_counts_every_kind_beside_its_marker(sb):
    repo = sb.repo("alpha")
    folders = [sb.add(repo / f"app-{kind}" / "module", kind) for kind in KINDS]
    folders.append(sb.add(repo, "pods"))   # directly in the project folder
    got = sb.scanned()
    expect(got == du(*folders), f"{got} bytes, expected {du(*folders)}", sb.out)
    expect(all(f.exists() for f in folders), "scan deleted a folder", sb.out)


def scan_ignores_folders_without_a_marker(sb):
    repo = sb.repo("alpha")
    for kind in KINDS:
        sb.add(repo / f"app-{kind}", kind, marker=False)
        # A marker that is a symlink or a folder does not count, nor does another kind's.
        real = put(sb.home / "real-marker", 10)
        linked = repo / f"{kind}-linked"
        sb.add(linked, kind, marker=False)
        (linked / KINDS[kind][1]).symlink_to(real)
        folder = repo / f"{kind}-folder"
        sb.add(folder, kind, marker=False)
        (folder / KINDS[kind][1]).mkdir()
        other = repo / f"{kind}-other"
        sb.add(other, kind, marker=False)
        put(other / "package.json", 10)
    expect(sb.scanned() == 0, "a folder without its marker was counted", sb.out)


def scan_ignores_everything_else_a_build_leaves(sb):
    repo = sb.repo("alpha")
    put(repo / "Cargo.toml", 10)
    put(repo / "build.gradle", 10)
    for name in ("target/release/app", "target/perturb/debug/app", "build/outputs/apk/release/app.apk",
                 "build/outputs/mapping/release/mapping.txt", "build/generated/x", "node_modules/a/x",
                 "ios/build/dd/Build/x", "debug/x", "intermediates/x"):
        age_tree(put(repo / name, MB).parent, 1)
    expect(sb.scanned() == 0, "something other than the four kinds was counted", sb.out)


def scan_ignores_excluded_folders(sb):
    repo = sb.repo("alpha")
    for name in ("rnd", "node_modules", "Pods", "vendor", "DerivedData", "intermediates",
                 ".claude", ".build", ".cxx"):
        sb.add(repo / name / "module", "rust")
        sb.add(repo / "x" / name.upper() / "module", "swift")
    sb.add(sb.projects / "rnd/beta", "rust")
    expect(sb.scanned() == 0, "a folder inside an excluded folder was counted", sb.out)


def scan_ignores_a_build_folder_of_the_search_root_itself(sb):
    sb.git(sb.projects, "init", "-q")
    for kind in KINDS:
        sb.add(sb.projects, kind)
    expect(sb.scanned() == 0, "a build folder of the search root was counted", sb.out)


def scan_has_no_age_limit(sb):
    repo = sb.repo("alpha")
    folder = sb.add(repo, "rust", hours=0.2)
    expect(sb.scanned() == du(folder), "a folder changed 12 minutes ago was not counted", sb.out)


# ── git, symlinks, repositories inside ───────────────────────────────────

def commit(sb, repo, *names):
    sb.git(repo, "add", "-f", *names)
    sb.git(repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "fixture")


def scan_counts_ignored_folders_of_a_committed_project(sb):
    repo = sb.repo("alpha")
    folders = [sb.add(repo / f"app-{kind}", kind) for kind in KINDS]
    put(repo / ".gitignore").write_text("target/\nbuild/\n.cxx/\n.build/\nPods/\n")
    sb.git(repo, "add", ".")
    commit(sb, repo, ".gitignore")
    expect(sb.scanned() == du(*folders), "an ignored build folder was not counted", sb.out)


def scan_ignores_a_folder_with_a_tracked_file(sb):
    repo = sb.repo("alpha")
    for kind in KINDS:
        folder = sb.add(repo / f"app-{kind}", kind)
        commit(sb, repo, str(folder / "debug/deps/unit.o"))
    expect(sb.scanned() == 0, "a folder with a tracked file was counted", sb.out)


def scan_ignores_a_tracked_folder_renamed_only_by_case(sb):
    repo = sb.repo("alpha")
    sb.git(repo, "config", "core.ignorecase", "true")
    sb.add(repo, "pods")
    (repo / "Pods").rename(repo / "tmp")
    (repo / "tmp").rename(repo / "PODS")
    commit(sb, repo, "PODS")
    (repo / "PODS").rename(repo / "tmp")
    (repo / "tmp").rename(repo / "Pods")
    expect(sb.scanned() == 0, "a tracked folder was counted", sb.out)


def scan_ignores_folders_git_cannot_vouch_for(sb):
    sb.add(sb.projects / "no-repository", "rust")
    broken = sb.repo("broken")
    sb.add(broken, "rust")
    (broken / ".git/index").write_bytes(b"not an index")
    expect(sb.scanned() == 0, "a folder was counted without proof from git", sb.out)


def scan_ignores_files_tracked_under_another_name(sb):
    # Git folds the case of ASCII letters only.
    repo = sb.repo("alpha")
    sb.git(repo, "config", "core.ignorecase", "true")
    folder = sb.add(repo / "Ядро", "rust")
    commit(sb, repo, str(folder / "debug/deps/unit.o"))
    (repo / "Ядро").rename(repo / "tmp")
    (repo / "tmp").rename(repo / "ядро")
    # Tracked by the outer repository, while the inner one knows nothing about it.
    outer = sb.repo("outer")
    inner = sb.add(outer / "lib", "rust")
    commit(sb, outer, str(inner / "debug/deps/unit.o"))
    put(outer / "complete:", 10)
    commit(sb, outer, "complete:")
    sb.git(outer / "lib", "init", "-q")
    for lang in ("en_US.UTF-8", "C"):
        sb.env["LANG"] = lang
        expect(sb.scanned() == 0, f"a folder with a tracked file was counted, LANG={lang}", sb.out)


def scan_ignores_a_bare_repository_inside(sb):
    folder = sb.add(sb.repo("alpha"), "rust")
    (folder / "work.git").mkdir()
    sb.git(folder / "work.git", "init", "-q", "--bare")
    age_tree(folder, 1)
    expect(sb.scanned() == 0, "a folder with a bare repository inside was counted", sb.out)
    # A file named HEAD is not a repository.
    plain = sb.add(sb.repo("beta"), "rust")
    put(plain / "docs/HEAD", 10)
    age_tree(plain, 1)
    expect(sb.scanned() == du(plain), "a plain file named HEAD kept the folder", sb.out)


def scan_ignores_a_folder_that_cannot_be_read_completely(sb):
    folder = sb.add(sb.repo("alpha"), "rust")
    (folder / "secret").mkdir()
    age_tree(folder, 1)
    (folder / "secret").chmod(0)
    expect(sb.scanned() == 0, "an unreadable folder was counted", sb.out)


def scan_ignores_symlinks(sb):
    outside = sb.home / "outside"
    outside.mkdir()
    sb.git(outside, "init", "-q")
    sb.add(outside / "module", "rust")
    sb.add(outside / "app", "pods")
    repo = sb.repo("alpha")
    put(repo / "Podfile.lock", 10)
    (repo / "Pods").symlink_to(outside / "app/Pods")
    (repo / "linked").symlink_to(outside / "module")
    put(repo / "rust/Cargo.toml", 10)
    (repo / "rust/target").symlink_to(outside / "module/target")
    expect(sb.scanned() == 0, "a folder behind a symlink was counted", sb.out)


def scan_skips_a_symlinked_search_root(sb):
    sb.add(sb.repo("alpha"), "rust")
    for folder in (sb.projects, sb.home / "Documents"):
        real = sb.home / f"real-{folder.name}"
        folder.rename(real)
        folder.symlink_to(real)
        expect(sb.scanned() == 0, f"a symlinked {folder.name} was searched", sb.out)
        expect("reason=symlinked_root" in sb.log, "the symlinked root was not logged", sb.log)
        folder.unlink()
        real.rename(folder)


def scan_ignores_a_folder_with_a_repository_inside(sb):
    repo = sb.repo("alpha")
    for kind in KINDS:
        nested = sb.add(repo / f"app-{kind}", kind) / "debug/deps/work"
        nested.mkdir()
        sb.git(nested, "init", "-q")
        age_tree(repo / f"app-{kind}", 1)
    # A linked worktree has a .git file instead of a folder.
    put(sb.add(repo / "worktree", "rust") / "wt/.git", 10)
    age_tree(repo / "worktree", 1)
    expect(sb.scanned() == 0, "a folder with a git repository inside was counted", sb.out)


def scan_counts_swift_package_copies(sb):
    repo = sb.repo("alpha")
    folder = sb.add(repo, "swift")
    for name in ("checkouts/pkg", "index-build/checkouts/pkg"):
        (folder / name).mkdir(parents=True)
        sb.git(folder / name, "init", "-q")
    age_tree(folder, 1)
    expect(sb.scanned() == du(folder), "Swift's own package copies kept the folder", sb.out)
    # The same names mean nothing in another kind.
    rust = sb.add(sb.repo("beta"), "rust")
    (rust / "checkouts/pkg").mkdir(parents=True)
    sb.git(rust / "checkouts/pkg", "init", "-q")
    age_tree(rust, 1)
    expect(sb.scanned() == du(folder), "a repository in a Rust folder was ignored", sb.out)


def missing_git_skips_the_category(sb):
    sb.add(sb.repo("alpha"), "rust")
    tools = sb.root / "tools"
    tools.mkdir()
    for tool in Path("/usr/bin").iterdir():
        if tool.name != "git":
            (tools / tool.name).symlink_to(tool)
    sb.env["PATH"] = f"{sb.bin}:{tools}:/bin"
    expect(sb.scanned() == 0, "folders were counted without git", sb.out)
    expect("reason=tool_not_installed" in sb.log, "missing git was not logged", sb.log)


# ── in use ───────────────────────────────────────────────────────────────

class Program:
    """A program that runs in a folder until the with block ends."""

    def __init__(self, *command, cwd="/"):
        self.command, self.cwd, self.run = command, cwd, None

    def __enter__(self):
        self.run = subprocess.Popen(self.command, cwd=self.cwd, stdout=subprocess.PIPE, stdin=subprocess.PIPE)
        self.run.stdout.read(1)   # the program prints one character when it is ready

    def __exit__(self, *_):
        if self.run:
            self.run.kill()
            self.run.communicate()


def reader(path):
    return Program("/usr/bin/perl", "-e", '$|=1; open(F, "<", shift) or die; print "."; sleep 100', str(path))


def folders_in_use_are_kept(sb):
    repo = sb.repo("Проєкт one")
    opened = sb.add(repo / "opened", "rust")
    inside = sb.add(repo / "inside", "swift")
    started = sb.add(repo / "started", "rust")
    program = started / "app"
    shutil.copy("/usr/bin/perl", program)
    age_tree(started, 1)
    free = sb.add(repo / "free", "rust")
    neighbour = sb.add(repo / "neighbour", "rust")
    put(neighbour.parent / "debug-other/file", 10)
    wait = ("-e", '$|=1; print "."; sleep 100')
    with reader(opened / "debug/deps/unit.o"), Program("/usr/bin/perl", *wait, cwd=inside / "debug/deps"), \
            Program(str(program), *wait), reader(neighbour.parent / "debug-other/file"):
        expect(sb.scanned() == du(free, neighbour), "scan did not leave out exactly the folders in use", sb.out)
        out = sb.clean(input="y\ny\ny\n")
    for folder in (opened, inside, started):
        expect(folder.exists(), f"{folder.parent.name}: a folder in use was deleted", out)
        line = [x for x in out.splitlines() if str(folder.relative_to(sb.projects)) in x]
        expect(line and "kept: in use by" in line[0], "the listing does not say it is in use", out)
    expect("in use by perl" in out, "the program is not named", out)
    expect(not free.exists() and not neighbour.exists(), "a free folder was kept", out)


def a_virtual_machine_is_named_in_plain_words(sb):
    folder = sb.add(sb.repo("alpha"), "rust")
    stub(sb.bin, "lsof", f'/usr/sbin/lsof "$@"\nprintf "p1\\nccom.apple.Virtualization.VirtualMachine\\nn%s\\n" "{folder}/debug/deps/unit.o"')
    out = sb.clean(input="y\n")
    expect("in use by Docker or another virtual machine" in out, "the virtual machine is not named", out)
    expect(folder.exists(), "a folder in use was deleted", out)


def letter_case_does_not_hide_an_open_file(sb):
    folder = sb.add(sb.repo("alpha"), "rust")
    stub(sb.bin, "lsof", f'/usr/sbin/lsof "$@"\nprintf "p1\\ncother\\nn%s\\n" "{str(folder).upper()}/X"')
    expect(sb.scanned() == 0, "a folder in use was counted", sb.out)


def swift_folders_with_more_than_a_debug_build_are_kept(sb):
    repo = sb.repo("alpha")
    kept = []
    for name in ("release/tool", ".buildSystem_release", "arm64-apple-macosx/release/tool",
                 "out/Products/Release/tool", "out/Products/Release-iphoneos/lib.a", "out/Lib.xcframework/x",
                 "xcode/Build/Products/Release/tool", "Build/Products/Debug/tool", "index-build/x86_64-apple-macosx/release/x",
                 "MyApp-1.0.zip", "dist/tool.tar.gz", "MyApp.app/x",
                 # Files where Swift has folders.
                 "tool-arm64-apple-macosx.zip", "tool-aarch64-linux-gnu.tar.gz", "out", "index-build",
                 "checkouts", "repositories", "artifacts", "out/Products", "out/PCH", "out/v5", "out/tool.noindex",
                 "arm64-apple-macosx/debug", "out/Products/Debug-tool.zip",
                 "artifacts/MyApp.app/x", "artifacts/MyApp-1.0.dmg",
                 "debug/MyApp.app/x", "out/Products/Debug/deep/My.xcarchive/x", "debug/My.ipa", "debug/My.dmg", "debug/My.pkg"):
        folder = sb.add(repo / f"m{len(kept)}", "swift")
        put(folder / name, 10)
        age_tree(folder, 1)
        kept.append(folder)
    # Both layouts that Swift makes itself, as seen on a real Mac.
    gone = [sb.add(repo / name, "swift") for name in ("native", "swiftbuild")]
    for name in (".lock", "build.db", "debug.yaml", "plugin-tools.yaml", "workspace-state.json",
                 "arm64-apple-macosx/debug/tool", "index-build/arm64-apple-macosx/debug/x", "index-build/checkouts/a/x",
                 "checkouts/pkg/release/notes", "checkouts/pkg/Fixture.app/x", "artifacts/pkg/Lib.xcframework/x"):
        put(gone[0] / name, 10)
    for name in (".buildSystem_debug", "CACHEDIR.TAG", "manifest.pif", "out/PCH/x", "out/v5/records/x",
                 "out/ModuleCache.noindex/x", "out/SDKExplicitPrecompiledModules/x", "out/Products/Debug/tool",
                 "out/Products/Debug-iphonesimulator/tool"):
        put(gone[1] / name, 10)
    for folder in gone:
        age_tree(folder, 1)
    expect(sb.scanned() == du(*gone), "scan did not count exactly the debug builds", sb.out)
    out = sb.clean(input="y\n")
    expect(all(f.exists() for f in kept), "a release build or app was deleted", out)
    expect(not any(f.exists() for f in gone), "a debug build was kept", out)
    expect(out.count("kept: holds more than a debug build") == len(kept), "the reason is not shown", out)


def a_symlink_swapped_in_after_the_safety_check_is_kept(sb):
    repo = sb.repo("alpha")
    folder = sb.add(repo, "rust")
    flag = sb.root / "armed"
    stub(sb.bin, "lsof", f'[ -e "{flag}" ] && [ ! -e "{repo}/kept" ] && mv "{repo}/target" "{repo}/kept" && '
         f'ln -s "{repo}/kept" "{repo}/target"\nexec /usr/sbin/lsof "$@"')
    out = sb.clean_with(flag.touch)
    expect((folder / "debug/deps/unit.o").exists(), "deletion went through a symlink", out)


def a_folder_opened_during_the_last_checks_is_kept(sb):
    """The slow checks run before the in-use check, not after it."""
    folder = sb.add(sb.repo("alpha"), "rust")
    flag = sb.root / "armed"
    stub(sb.bin, "git", f'case "$*" in *--others*) [ -e "{flag}" ] && touch "{folder}/debug/deps/unit.o";; esac\nexec /usr/bin/git "$@"')
    out = sb.clean_with(flag.touch)
    expect(folder.exists(), "a folder written to during the last checks was deleted", out)


def a_folder_changed_minutes_ago_is_kept(sb):
    folder = sb.add(sb.repo("alpha"), "gradle", hours=5)
    speed.age(folder / "debug/deps/unit.o", 4 / 1440)
    expect(sb.scanned() == 0, "a folder that is being built was counted", sb.out)
    out = sb.clean(input="y\n")
    expect(folder.exists() and "kept: changed in the last 5 minutes" in out, "it was not kept", out)


def nothing_is_deleted_when_open_files_cannot_be_listed(sb):
    folder = sb.add(sb.repo("alpha"), "rust")
    for body in ("exit 1", "exit 0", "echo p1; echo cother; echo n/"):
        stub(sb.bin, "lsof", body)
        expect(sb.scanned() == 0, f"counted although lsof did: {body}", sb.out)
        out = sb.clean(input="y\n")
        expect(folder.exists(), f"deleted although lsof did: {body}", out)
        expect("kept: cannot check if it is in use" in out, "the reason is not shown", out)


def names_lsof_prints_differently_are_kept(sb):
    for name in ("back\\slash", "new\nline", "bell\a"):
        sb.add(sb.repo("alpha") / name, "rust")
    expect(sb.scanned() == 0, "a folder that cannot be matched was counted", sb.out)


def invisible_characters_do_not_hide_an_open_file(sb):
    # zsh counts these characters as printable, but lsof prints them as codes.
    repo = sb.repo("alpha")
    folders = [sb.add(repo / name, "rust") for name in ("a\u2068b\u2069", "word\u2060joiner", "flag\U000e0067")]
    emoji = sb.add(repo / "emoji \U0001f680", "rust")
    with reader(folders[0] / "debug/deps/unit.o"):
        expect(sb.scanned() == du(emoji), "scan counted a folder that lsof prints differently", sb.out)
        out = sb.clean(input="y\n")
    for folder in folders:
        expect(folder.exists(), "a folder that cannot be checked was deleted", out)
    expect(not emoji.exists(), "an ordinary name was kept", out)


# ── prompts and deletion ─────────────────────────────────────────────────

def yes_deletes_nothing_without_an_answer(sb):
    folders = [sb.add(sb.repo("alpha"), "rust"), sb.add(sb.repo("beta"), "swift")]
    out = sb.clean("--yes")
    expect(out.count("[y/N]") == 2, "expected one prompt per project", out)
    expect(all(f.exists() for f in folders), "--yes deleted a folder", out)
    expect(sb.log.count("DECLINE") == 2, "the declined projects are not logged", sb.log)


def each_project_has_its_own_answer(sb):
    alpha, beta = sb.repo("alpha"), sb.repo("beta")
    gone = [sb.add(alpha / f"app-{kind}", kind) for kind in KINDS]
    stays = sb.add(beta, "rust")
    size = du(*gone)
    out = sb.clean("--yes", input="y\nn\n")
    expect(not any(f.exists() for f in gone), "a confirmed folder was kept", out)
    expect(stays.exists(), "a folder of the declined project was deleted", out)
    for kind in KINDS:
        expect((alpha / f"app-{kind}" / KINDS[kind][1]).exists(), "a marker was deleted", out)
        expect(f"alpha/app-{kind}/{KINDS[kind][0]}" in out, "a folder was not listed", out)
    expect(f'CLEAN category={KEY} project="alpha" freed_bytes={size}' in sb.log, "wrong size in the log", sb.log)
    expect(f'DECLINE category={KEY} project="beta"' in sb.log, "the answer n was not logged", sb.log)


def finished_builds_next_to_a_deleted_folder_stay(sb):
    repo = sb.repo("alpha")
    rust, android = sb.add(repo / "core", "rust"), sb.add(repo / "app", "gradle")
    keep = [put(repo / name, 100) for name in (
        "core/target/release/app", "core/target/CACHEDIR.TAG", "app/build/outputs/apk/release/app.apk",
        "app/build/outputs/mapping/release/mapping.txt")]
    out = sb.clean(input="y\n")
    expect(not rust.exists() and not android.exists(), "a confirmed folder was kept", out)
    expect(all(f.exists() for f in keep), "a finished build was deleted", out)


def a_symlink_inside_a_folder_is_not_followed(sb):
    folder = sb.add(sb.repo("alpha"), "pods")
    outside = put(sb.home / "outside/file", 100)
    (folder / "link").symlink_to(outside.parent)
    age_tree(folder, 1)
    out = sb.clean(input="y\n")
    expect(not folder.exists() and outside.exists(), "deletion followed a symlink", out)


def dry_run_asks_and_deletes_nothing(sb):
    folder = sb.add(sb.repo("alpha"), "rust")
    out = sb.clean("--dry-run", "--yes", input="y\n")
    expect("[y/N]" in out and "[dry-run]" in out, "the dry run did not show the prompt and command", out)
    expect(folder.exists(), "the dry run deleted a folder", out)
    expect(f"DRYRUN category={KEY}" in sb.log and "CLEAN " not in sb.log, "wrong log", sb.log)


def no_build_folders_means_no_prompt(sb):
    sb.repo("alpha")
    out = sb.clean(input="y\n")
    expect("[y/N]" not in out and f"SKIP category={KEY} reason=empty" in sb.log, "not skipped as empty", out)
    shutil.rmtree(sb.projects)
    out = sb.clean(input="y\n")
    expect("[y/N]" not in out, "a missing Projects folder caused a prompt", out)


def a_folder_that_changes_during_the_prompt_is_kept(sb):
    changes = {
        "tracked": lambda repo, f: (sb.git(repo, "add", "-f", str(f / "debug/deps/unit.o"))),
        "marker": lambda repo, f: (repo / "Cargo.toml").unlink(),
        "repository": lambda repo, f: sb.git(f / "debug/deps", "init", "-q"),
        "recent": lambda repo, f: os.utime(f / "debug/deps/unit.o"),
        "symlink": lambda repo, f: (f.rename(sb.home / "moved"), f.symlink_to(sb.home / "moved")),
        # Inside the same repository only the symlink itself gives it away.
        "symlinked parent": lambda repo, f: (f.parent.rename(repo / "kept"), f.parent.symlink_to(repo / "kept")),
    }
    for name, change in changes.items():
        repo = sb.repo(f"p-{name}")
        folder = sb.add(repo, "rust")

        def during():
            change(repo, folder)
            if name == "repository":
                age_tree(folder, 1)
        out = sb.clean_with(during)
        expect((folder / "debug/deps/unit.o").exists(), f"{name}: the folder was deleted", out)
        expect("kept," in out and "SKIP" in sb.log, f"{name}: the reason was not shown and logged", out)
        shutil.rmtree(repo)


def a_folder_opened_during_the_prompt_is_kept(sb):
    repo = sb.repo("alpha")
    folder, other = sb.add(repo / "a", "rust"), sb.add(repo / "b", "rust")
    program = reader(folder / "debug/deps/unit.o")
    try:
        out = sb.clean_with(program.__enter__)
    finally:
        program.__exit__()
    expect(folder.exists(), "a folder opened during the prompt was deleted", out)
    expect(not other.exists(), "the other folder of the project was kept", out)
    expect("reason=in_use" in sb.log, "the reason was not logged", sb.log)


def a_failed_deletion_is_an_error(sb):
    folder = sb.add(sb.repo("alpha"), "rust")
    speed.audit.lock(folder / "locked")
    age_tree(folder, 1)
    out = sb.clean(input="y\n")
    expect(folder.exists() and "ERROR" in out, "the failure is not shown", out)
    expect(f'ERROR category={KEY} project="alpha"' in sb.log and "CLEAN " not in sb.log, "wrong log", sb.log)


SCENARIOS = [
    scan_counts_every_kind_beside_its_marker,
    scan_ignores_folders_without_a_marker,
    scan_ignores_everything_else_a_build_leaves,
    scan_ignores_excluded_folders,
    scan_ignores_a_build_folder_of_the_search_root_itself,
    scan_has_no_age_limit,
    scan_counts_ignored_folders_of_a_committed_project,
    scan_ignores_a_folder_with_a_tracked_file,
    scan_ignores_a_tracked_folder_renamed_only_by_case,
    scan_ignores_folders_git_cannot_vouch_for,
    scan_ignores_files_tracked_under_another_name,
    scan_ignores_a_bare_repository_inside,
    scan_ignores_a_folder_that_cannot_be_read_completely,
    scan_ignores_symlinks,
    scan_skips_a_symlinked_search_root,
    scan_ignores_a_folder_with_a_repository_inside,
    scan_counts_swift_package_copies,
    missing_git_skips_the_category,
    folders_in_use_are_kept,
    a_virtual_machine_is_named_in_plain_words,
    letter_case_does_not_hide_an_open_file,
    swift_folders_with_more_than_a_debug_build_are_kept,
    a_symlink_swapped_in_after_the_safety_check_is_kept,
    a_folder_opened_during_the_last_checks_is_kept,
    a_folder_changed_minutes_ago_is_kept,
    nothing_is_deleted_when_open_files_cannot_be_listed,
    names_lsof_prints_differently_are_kept,
    invisible_characters_do_not_hide_an_open_file,
    yes_deletes_nothing_without_an_answer,
    each_project_has_its_own_answer,
    finished_builds_next_to_a_deleted_folder_stay,
    a_symlink_inside_a_folder_is_not_followed,
    dry_run_asks_and_deletes_nothing,
    no_build_folders_means_no_prompt,
    a_folder_that_changes_during_the_prompt_is_kept,
    a_folder_opened_during_the_prompt_is_kept,
    a_failed_deletion_is_an_error,
]


def attempt(scenario):
    with tempfile.TemporaryDirectory(prefix="mac-cleaner-project-builds-") as folder:
        try:
            scenario(Sandbox(Path(folder).resolve()))
            return None
        except AssertionError as error:
            return str(error)
        finally:
            speed.audit.unlock_all(Path(folder))


def main():
    names = {s.__name__: s for s in SCENARIOS}
    unknown = set(sys.argv[1:]) - set(names)
    if unknown:
        sys.exit(f"Unknown scenarios: {', '.join(sorted(unknown))}")
    wanted = [s for s in SCENARIOS if len(sys.argv) == 1 or s.__name__ in sys.argv[1:]]
    failed = 0
    with ThreadPoolExecutor(max_workers=4) as pool:
        for scenario, error in zip(wanted, pool.map(attempt, wanted)):
            print(f"FAIL {scenario.__name__}: {error}" if error else f"PASS {scenario.__name__}")
            failed += bool(error)
    print(f"{len(wanted) - failed} passed, {failed} failed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
