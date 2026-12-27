"""Scenarios for specs/accuracy-speed/spec.md.

Each scenario runs the real mac-cleaner.sh with its own temporary HOME and a PATH
that holds only stubs and system tools. A temporary HOME is not enough: some
categories work outside it (/Library/Logs, the font database, simulators), and a
script that misreads its flags runs all of them. So macOS itself (sandbox-exec)
forbids every write outside the temporary folder and the tools that change the
system through a daemon. If that protection does not work, no scenario starts.

Run: python3 -I specs/accuracy-speed/smoke.py [scenario ...]
Set MAC_CLEANER_SCRIPT to check another copy of the script.
"""

import importlib.util
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time


HERE = Path(__file__).resolve()
sys.dont_write_bytecode = True   # keep __pycache__ out of the repository
SCRIPT = Path(os.environ.get("MAC_CLEANER_SCRIPT") or HERE.parents[2] / "mac-cleaner.sh")

# Reuse the sandbox of the audit scenarios.
_spec = importlib.util.spec_from_file_location("audit_smoke", HERE.parents[1] / "audit-fixes/smoke.py")
audit = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(audit)
audit.SCRIPT = SCRIPT
put, lock, stub, expect, log_has = audit.put, audit.lock, audit.stub, audit.expect, audit.log_has

KB, MB = 1024, 1024 * 1024
DAY = 86400


PROFILE = """(version 1)
(allow default)
(deny file-write*)
(allow file-write* (subpath (param "ROOT")) (subpath "/dev"))
(deny process-exec (literal "/usr/bin/atsutil") (literal "/usr/bin/qlmanage")
  (literal "/usr/bin/xcrun") (literal "/usr/bin/tmutil") (literal "/usr/bin/sudo"))
"""


class Sandbox(audit.Sandbox):
    checked = False

    def __init__(self, root):
        super().__init__(root)
        # zsh writes here-documents to /tmp unless told otherwise.
        self.env["TMPPREFIX"] = str(root / "tmp/zsh")
        self.check_isolation()
        stub(self.bin, "pkill", "exit 1")
        # The temp category walks the real /private/tmp: hide it.
        stub(self.bin, "find", '[ "$1" = /private/tmp ] && exit 0\nexec /usr/bin/find "$@"')


    def isolated(self, *command):
        return ["/usr/bin/sandbox-exec", "-D", f"ROOT={self.root.resolve()}", "-p", PROFILE, *command]

    def check_isolation(self):
        """Stop everything if a write outside the folder or a system tool gets through."""
        if Sandbox.checked:
            return
        with tempfile.TemporaryDirectory(prefix="mac-cleaner-outside-") as outside:
            probe = Path(outside) / "probe"
            wrote = subprocess.run(self.isolated("/usr/bin/touch", str(probe)), capture_output=True)
            tool = subprocess.run(self.isolated("/usr/bin/xcrun", "--version"), capture_output=True)
            inside = subprocess.run(self.isolated("/usr/bin/touch", str(self.root / "probe")), capture_output=True)
            if wrote.returncode == 0 or probe.exists() or tool.returncode == 0 or inside.returncode != 0:
                sys.exit("sandbox-exec does not isolate the scenarios on this Mac, stopping")
        Sandbox.checked = True

    def run(self, *args, input=""):
        r = subprocess.run(
            self.isolated("/bin/zsh", str(audit.SCRIPT), *args),
            env=self.env, input=input, text=True, capture_output=True, timeout=120,
        )
        return r.returncode, r.stdout + r.stderr


def du(*paths):
    total = 0
    for p in paths:
        out = subprocess.run(["/usr/bin/du", "-sk", str(p)], capture_output=True, text=True).stdout
        total += int(out.split()[0]) * KB
    return total


def scan_total(log):
    return int(re.search(r"SCAN_END.*reclaimable_total=(\d+)", log).group(1))


def age(path, days):
    stamp = time.time() - days * DAY
    os.utime(path, (stamp, stamp), follow_symlinks=False)


def age_tree(path, days):
    for item in sorted(path.rglob("*"), reverse=True):
        age(item, days)
    age(path, days)


def row(out, name):
    return [line for line in out.splitlines() if name in line]


# ── accuracy: --scan ─────────────────────────────────────────────────────

def scan_counts_pip_cache_once(sb):
    pip = sb.home / "Library/Caches/pip"
    put(pip / "wheel", 3 * MB)
    stub(sb.bin, "pip3", 'echo "$HOME/Library/Caches/pip"')
    rc, out = sb.run("--scan", "--only", "python")
    expect(rc == 0, f"rc={rc}", out)
    expect(scan_total(sb.log) == du(pip), "pip cache was not counted exactly once", out)


def scan_counts_log_folders_once(sb):
    logs = sb.home / "Library/Logs"
    put(logs / "App/a.log", 1 * MB)
    put(logs / "CoreSimulator/b.log", 2 * MB)
    put(logs / "Google/AndroidStudio1/c.log", 2 * MB)
    put(logs / "DiagnosticReports/d.ips", 2 * MB)
    rc, out = sb.run("--scan", "--only", "user_logs,coresimulator_logs,android_studio_logs")
    expect(rc == 0, f"rc={rc}", out)
    want = du(logs / "App", logs / "CoreSimulator", logs / "Google")
    expect(scan_total(sb.log) == want, f"total {scan_total(sb.log)}, expected {want}", out)

    # An old Metro cache in /tmp belongs to expo_metro, so temp leaves it out.
    tmp = Path("/private/tmp")
    metro = tmp / f"metro-aa-smoke-{os.getpid()}"
    stub(sb.bin, "find", f'[ "$1" = {tmp} ] && {{ printf "%s\\0" {metro}; exit 0; }}\nexec /usr/bin/find "$@"')
    (sb.home / ".mac-cleaner.log").unlink()
    try:
        put(metro / "x", 1 * MB)
        age_tree(metro, 30)
        want = du(*tmp.glob("metro-*"), *tmp.glob("haste-map-*"), *tmp.glob("react-*"))
        rc, out = sb.run("--scan", "--only", "expo_metro,temp")
        expect(rc == 0, f"rc={rc}", out)
        expect(scan_total(sb.log) == want, f"total {scan_total(sb.log)}, expected {want}", out)
    finally:
        shutil.rmtree(metro)


def scan_npm_counts_only_what_npm_deletes(sb):
    npm = sb.home / ".npm"
    put(npm / "_cacache/blob", 1 * MB)
    put(npm / "_npx/tool", 5 * MB)
    stub(sb.bin, "npm", "exit 0")
    rc, out = sb.run("--scan", "--only", "npm")
    expect(rc == 0, f"rc={rc}", out)
    expect(scan_total(sb.log) == du(npm / "_cacache"), "npm total includes files npm keeps", out)


def scan_keeps_upper_bounds_out_of_the_total(sb):
    put(sb.home / "Library/pnpm/store/v11/blob", 4 * MB)
    put(sb.home / ".cache/pre-commit/x", 1 * MB)
    stub(sb.bin, "pnpm", "exit 0")
    rc, out = sb.run("--scan", "--only", "pnpm,python_extras")
    expect(rc == 0, f"rc={rc}", out)
    expect(scan_total(sb.log) == du(sb.home / ".cache/pre-commit"), "pnpm store is in the total", out)
    expect("≤" in "".join(row(out, "pnpm store")), "pnpm row is not marked as an upper bound", out)


def scan_asks_brew_how_much_it_would_free(sb):
    put(sb.home / "brewcache/f", 8 * MB)
    stub(sb.bin, "brew", (
        'case "$*" in\n'
        '  --cache) echo "$HOME/brewcache" ;;\n'
        '  *-n*) echo "==> This operation would free approximately 2.5MB of disk space." ;;\n'
        '  *) echo "unexpected: $*" >> "$HOME/brew-calls" ;;\n'
        'esac'))
    rc, out = sb.run("--scan", "--only", "brew")
    expect(rc == 0, f"rc={rc}", out)
    expect(scan_total(sb.log) == int(2.5 * MB), "Homebrew total is not brew's own estimate", out)
    expect(not (sb.home / "brew-calls").exists(), "scan ran a brew command that changes things", out)


def scan_skips_android_studio_caches_while_it_runs(sb):
    google = sb.home / "Library/Caches/Google"
    put(google / "AndroidStudio2026.1/x", 4 * MB)
    put(google / "Chrome/x", 1 * MB)
    stub(sb.bin, "pgrep", 'case "$*" in *"Android Studio"*) exit 0 ;; esac; exit 1')
    rc, out = sb.run("--scan", "--only", "app_caches")
    expect(rc == 0, f"rc={rc}", out)
    expect(scan_total(sb.log) == du(google / "Chrome"), "scan counted caches that would be skipped", out)


def scan_survives_a_newline_in_a_folder_name(sb):
    put(sb.home / "Library/Caches/odd\nname/x", 1 * MB)
    put(sb.home / ".Trash/y", 1 * MB)
    rc, out = sb.run("--scan", "--only", "app_caches,trash")
    expect(rc == 0, f"rc={rc}", out)
    expect(row(out, "Total Reclaimable"), "scan stopped before the total", out)
    expect(scan_total(sb.log) == du(sb.home / "Library/Caches/odd\nname", sb.home / ".Trash"), "wrong total", out)


def scan_rows_follow_the_list_order(sb):
    put(sb.home / ".Trash/y", 1 * MB)
    put(sb.home / ".cache/clangd/x", 1 * MB)
    put(sb.home / ".gradle/caches/x", 1 * MB)
    put(sb.home / ".bun/install/cache/x", 1 * MB)
    names = ["Bun cache", "Gradle caches", "clangd index", "Trash"]
    for _ in range(3):
        rc, out = sb.run("--scan")
        expect(rc == 0, f"rc={rc}", out)
        seen = [n for line in out.splitlines() for n in names if line.strip().startswith(n)]
        expect(seen == names, f"row order {seen}", out)
    expect("ERROR" not in sb.log, "scan logged an error", sb.log)


# ── accuracy: --dry-run and results ──────────────────────────────────────

def dry_run_reports_what_could_be_freed(sb):
    kept = [
        put(sb.home / ".cache/clangd/x", 1 * MB),
        put(sb.home / "Library/Caches/com.example.app/x", 1 * MB),
        put(sb.home / ".cache/pre-commit/x", 1 * MB),
        put(sb.home / "Library/Application Support/discord/Cache/x", 1 * MB),
    ]
    rc, out = sb.run("--dry-run", "--yes", "--only", "clangd,app_caches,python_extras,browsers")
    expect(rc == 0, f"rc={rc}", out)
    expect(all(p.exists() for p in kept), "dry run deleted something", out)
    expect(not log_has(sb.log, "CLEAN"), "dry run logged CLEAN", sb.log)
    expect("cleaned, freed" not in out, "dry run says it cleaned something", out)
    expect(log_has(sb.log, "DRYRUN", "category=app_caches", f"size_bytes={du(kept[1].parent)}"), "no DRYRUN line", sb.log)
    summary = out.split("Summary")[-1]
    expect("4.0" in summary and "MB" in summary and "4 categories" in summary, "summary has no total", out)

    # The nvm step and the npm step clean the same cache: it counts once. A size that
    # is only a limit (pnpm keeps what projects use) stays out of the total.
    put(sb.home / ".npm/_cacache/x", 3 * MB)
    put(sb.home / "Library/pnpm/store/v11/x", 9 * MB)
    node = sb.home / ".nvm/versions/node/v1/bin"
    node.mkdir(parents=True)
    stub(node, "npm", "exit 0")
    stub(sb.bin, "npm", "exit 0")
    stub(sb.bin, "pnpm", "exit 0")
    rc, out = sb.run("--dry-run", "--yes", "--only", "npm,npm_nvm,pnpm")
    expect(rc == 0, f"rc={rc}", out)
    summary = out.split("Summary")[-1]
    expect("Up to 3.0" in summary and "1 categories" in summary, "npm cache not counted exactly once", out)
    expect("part of 9.0" in summary, "summary does not name the upper bound", out)


def partial_bytes_count_in_every_category(sb):
    lock(sb.home / ".cargo/registry/src/locked")
    put(sb.home / ".cargo/registry/cache/big", 1 * MB)
    lock(sb.home / "Library/Application Support/discord/Cache/locked")
    put(sb.home / "Library/Application Support/discord/GPUCache/big", 1 * MB)
    rc, out = sb.run("--yes", "--only", "cargo,browsers")
    expect(rc == 0, f"rc={rc}", out)
    for name in ("category=cargo_registry", "browser=discord"):
        errors = [l for l in sb.log.splitlines() if " ERROR " in l and name in l]
        expect(len(errors) == 1 and "partial=true" in errors[0], f"{name}: {errors}", sb.log)
    expect(audit.end_freed(sb.log) >= 2 * MB, "partial bytes are missing from the total", sb.log)
    expect("category=browsers rc=" not in sb.log, "browser failure was logged twice", sb.log)


def summary_shows_the_real_change_in_free_space(sb):
    put(sb.home / ".cache/clangd/x", 8 * MB)
    # Free space grows by 1 MB although 8 MB of files go: they were clones.
    stub(sb.bin, "df", (
        'n=$(cat "$HOME/df-n" 2>/dev/null || echo 0); echo $((n+1)) > "$HOME/df-n"\n'
        'echo "Filesystem 1024-blocks Used Available Capacity Mounted"\n'
        'if [ "$n" = 0 ]; then echo "/dev/disk 9999999 1 1048576 1% /"; else echo "/dev/disk 9999999 1 1049600 1% /"; fi'))
    rc, out = sb.run("--yes", "--only", "clangd")
    expect(rc == 0, f"rc={rc}", out)
    summary = out.split("Summary")[-1]
    expect("1.00 GB" in summary and "+1.00 MB" in summary, "summary lacks measured free space", out)
    expect(log_has(sb.log, "END", "disk_free_delta_bytes=1048576"), "END lacks the measured change", sb.log)


def container_prune_counts_as_a_category(sb):
    # The Docker disk image may have been moved: not found is not the same as empty.
    # OrbStack is asked by name: the current docker context may be another engine's.
    stub(sb.bin, "docker", '[ "$1" = info ] || echo "$*" >> "$HOME/docker-calls"')
    stub(sb.bin, "orb", "exit 0")
    put(sb.home / ".orbstack/data/data.img", 1 * MB)
    # Lima keeps its downloads in ~/Library/Caches on macOS, where app_caches sees them too.
    put(sb.home / "Library/Caches/lima/download/x", 1 * MB)
    stub(sb.bin, "limactl", 'echo "$*" >> "$HOME/lima-calls"; rm -rf "$HOME/Library/Caches/lima"')
    for only in ("containers,app_caches", "containers", "app_caches"):
        rc, out = sb.run("--scan", "--only", only)
        expect(rc == 0 and MB <= scan_total(sb.log) < 1.5 * MB, f"{only}: the Lima cache is not counted once", out)
        (sb.home / ".mac-cleaner.log").unlink()
    rc, out = sb.run("--dry-run", "--yes", "--only", "containers,app_caches")
    expect("already counted in an earlier step" in out, "dry run counts the Lima cache twice", out)
    (sb.home / ".mac-cleaner.log").unlink()
    rc, out = sb.run("--yes", "--only", "containers")
    expect(rc == 0, f"rc={rc}", out)
    expect(log_has(sb.log, "END", "categories_cleaned=1"), "containers not counted", sb.log)
    expect((sb.home / "lima-calls").exists(), "Lima was not pruned", out)
    calls = (sb.home / "docker-calls").read_text().splitlines()
    expect("system prune -a -f" in calls, f"Docker was not pruned: {calls}", out)
    expect("--context orbstack builder prune -a -f" in calls and "builder prune -a -f" not in calls,
           f"OrbStack was not asked by name: {calls}", out)
    rc, out = sb.run("--yes", "--only", "containers")
    expect(log_has(sb.log, "SKIP", "tool=lima reason=empty"), "an empty cache was not skipped", sb.log)


# ── accuracy: false errors ───────────────────────────────────────────────

def user_logs_succeed_with_a_protected_folder(sb):
    logs = sb.home / "Library/Logs"
    gone = put(logs / "App/a.log", 1 * MB)
    hidden = put(logs / ".hidden.log")
    owned = [put(logs / name / "x") for name in ("CoreSimulator", "DiagnosticReports", "Google", "JetBrains")]
    # The same ACL macOS puts on ~/Library/Logs.
    subprocess.run(["/bin/chmod", "+a", "group:everyone deny delete", str(logs)], check=True)
    rc, out = sb.run("--yes", "--only", "user_logs")
    expect(rc == 0, f"rc={rc}", out)
    expect(not log_has(sb.log, "ERROR"), "user_logs reported an error", sb.log)
    expect(log_has(sb.log, "CLEAN", "category=user_logs"), "no CLEAN line", sb.log)
    expect(not gone.exists() and not hidden.exists(), "logs were kept", out)
    expect(logs.exists() and all(p.exists() for p in owned), "deleted folders of other categories", out)


def temp_keeps_what_is_in_use_or_locked(sb):
    tmp = sb.root / "tmp"
    old = put(tmp / "old/data", 2 * MB).parent
    recent_inside = put(tmp / "venv/bin/python").parents[1]
    locked = put(tmp / "updater/file.pkg").parent
    with_socket = tmp / "agent"
    with_socket.mkdir()
    here = os.getcwd()
    server = socket.socket(socket.AF_UNIX)
    os.chdir(with_socket)
    server.bind("s")
    os.chdir(here)
    for item in (old, recent_inside, locked, with_socket):
        age_tree(item, 30)
    os.utime(recent_inside / "bin/python")
    age(recent_inside / "bin", 30)
    age(recent_inside, 30)
    pipe = tmp / "debug-pipe"
    os.mkfifo(pipe)
    age(pipe, 30)
    fresh = put(tmp / "fresh/data").parent
    unreadable = put(tmp / "unreadable/data").parent
    # rm cannot empty a read-only folder, so nothing in this entry may go.
    half = put(tmp / "gopath/output.bin").parent
    put(half / "mod/dep/src.go")
    # Thousands of old entries are normal here: they must not cost a process each.
    many = [put(tmp / f"many-{i}", 1) for i in range(1200)] + [put(tmp / "two\nlines"), put(tmp / "sp ace [x]*")]
    for item in [unreadable, half, *many]:
        age_tree(item, 30)
    unreadable.chmod(0)
    (half / "mod/dep").chmod(0o555)
    start = time.time()
    for _ in range(300):
        subprocess.run(["/usr/bin/true"])
    limit = 8 * (time.time() - start) + 10
    subprocess.run(["/usr/bin/chflags", "uchg", str(locked / "file.pkg")], check=True)
    try:
        size = du(old, *many)
        start = time.time()
        rc, out = sb.run("--yes", "--only", "temp")
        took = time.time() - start
        expect(rc == 0, f"rc={rc}", out)
        expect(not log_has(sb.log, "ERROR"), "temp reported an error", sb.log)
        expect(log_has(sb.log, "CLEAN", "category=temp", f"freed_bytes={size}"), "wrong CLEAN line", sb.log)
        expect(not any(p.exists() for p in [old, *many]), "old entry was kept", out)
        expect(took < limit, f"{len(many)} entries took {took:.1f} s, limit {limit:.1f} s", out)
        for item in (recent_inside, locked, with_socket, pipe, fresh, unreadable, half / "output.bin"):
            expect(item.exists(), f"{item.name} was deleted", out)
        expect((recent_inside / "bin/python").exists(), "recent file was deleted", out)
    finally:
        subprocess.run(["/usr/bin/chflags", "nouchg", str(locked / "file.pkg")])
        server.close()


def temp_counts_bytes_freed_before_a_failure(sb):
    tmp = sb.root / "tmp"
    put(tmp / "big/data", 1 * MB)
    put(tmp / "stuck/data")
    for name in ("big", "stuck"):
        age_tree(tmp / name, 30)
    # An access list is the one lock that the script cannot see in advance.
    subprocess.run(["/bin/chmod", "+a", "group:everyone deny delete_child,delete", str(tmp / "stuck")], check=True)
    subprocess.run(["/bin/chmod", "+a", "group:everyone deny delete", str(tmp / "stuck/data")], check=True)
    try:
        rc, out = sb.run("--yes", "--only", "temp")
    finally:
        subprocess.run(["/bin/chmod", "-RN", str(tmp / "stuck")])
    expect(rc == 0, f"rc={rc}", out)
    expect(log_has(sb.log, "ERROR", "category=temp", "partial=true"), "no partial ERROR", sb.log)
    expect(audit.end_freed(sb.log) >= 1 * MB, "freed bytes were lost", sb.log)


def temp_ignores_a_tmpdir_outside_the_temp_folders(sb):
    # "/." hides the sandbox prefix rule: HOME itself lives in the temp folder, so
    # point TMPDIR at a real folder that is not one, with nothing old to delete.
    target = Path("/usr/share")
    sb.env["TMPDIR"] = str(target)
    rc, out = sb.run("--yes", "--dry-run", "--only", "temp")
    expect(rc == 0, f"rc={rc}", out)
    expect(log_has(sb.log, "SKIP", "category=temp", "reason=unexpected_tmpdir"), "TMPDIR was accepted", sb.log)


def missing_tool_is_skipped_before_the_prompt(sb):
    put(sb.home / "Library/Caches/ccache/x", 1 * MB)
    put(sb.home / "Library/Caches/composer/x", 1 * MB)
    rc, out = sb.run("--yes", "--only", "ccache,composer")
    expect(rc == 0, f"rc={rc}", out)
    expect("Clean this?" not in out, "asked although the tool is missing", out)
    expect(not log_has(sb.log, "CLEAN"), "logged CLEAN although the tool is missing", sb.log)
    expect(log_has(sb.log, "SKIP", "category=ccache", "tool_not_installed"), "no SKIP line", sb.log)
    rc, out = sb.run("--scan", "--only", "ccache,composer")
    expect(scan_total(sb.log) == 0, "scan promised space the script cannot free", out)

    # A log that cannot be written (a full disk) must not stop the cleaner.
    log = sb.home / ".mac-cleaner.log"
    log.unlink()
    log.mkdir()
    gone = put(sb.home / ".cache/clangd/x")
    rc, out = sb.run("--yes", "--only", "clangd")
    expect(rc == 0 and not gone.exists(), f"rc={rc}, an unwritable log stopped the run", out)
    expect(out.count("without a log") == 1, "no warning about the log", out)


def ios_backups_show_device_name_and_date(sb):
    base = sb.home / "Library/Application Support/MobileSync/Backup"
    named = put(base / "0000-AAAA/Manifest.db").parent
    with open(named / "Info.plist", "wb") as f:
        import datetime
        plistlib.dump({"Device Name": "Test iPhone", "Last Backup Date": datetime.datetime(2025, 3, 4)}, f)
    put(base / "0000-BBBB/Manifest.db")
    rc, out = sb.run("--only", "ios_backups", input="n\n")
    expect(rc == 0, f"rc={rc}", out)
    line = row(out, "Test iPhone")
    expect(line and "2025" in line[0], "device name or date is missing", out)
    expect(row(out, "0000-BBBB") and "Will Create" not in out, "backup without Info.plist is shown badly", out)

    # --yes answers y/N, never the typed DELETE.
    archive = put(sb.home / "Library/Developer/Xcode/Archives/A.xcarchive/x")
    rc, out = sb.run("--yes", "--only", "archives,ios_backups", input="y\ndelete\n")
    expect(rc == 0, f"rc={rc}", out)
    expect(archive.exists() and (named / "Manifest.db").exists(), "deleted without a typed DELETE", out)
    expect(out.count("did not type DELETE") == 2, "one DELETE prompt is missing", out)
    rc, out = sb.run("--yes", "--only", "archives,ios_backups", input="DELETE\nDELETE\n")
    expect(rc == 0, f"rc={rc}", out)
    expect(not archive.exists() and not named.exists(), "typed DELETE did not delete", out)


# ── care ─────────────────────────────────────────────────────────────────

def empty_or_malformed_filters_are_errors(sb):
    kept = put(sb.home / ".Trash/x")
    for args in (["--only="], ["--only", ""], ["--only", ","], ["--skip="], ["--skip", "npm yarn"], ["--only", "nope"]):
        rc, out = sb.run("--yes", *args)
        expect(rc == 2, f"{args}: rc={rc}, expected 2", out)
        expect(kept.exists(), f"{args} cleaned everything", out)


def prepare_for_pnpm_respects_skip(sb):
    npm = put(sb.home / ".npm/_cacache/x")
    yarn = put(sb.home / "Library/Caches/Yarn/x")
    stub(sb.bin, "npm", 'case "$1" in cache) rm -rf "$HOME/.npm/_cacache" ;; esac')
    stub(sb.bin, "yarn", 'case "$1" in --version) echo 1.22.0 ;; cache) rm -rf "$HOME/Library/Caches/Yarn" ;; esac')
    rc, out = sb.run("--yes", "--prepare-for-pnpm", "--skip", "npm")
    expect(rc == 0, f"rc={rc}", out)
    expect(npm.exists(), "--skip npm was ignored", out)
    expect(not yarn.exists(), "yarn cache was not cleaned", out)


def apps_in_the_home_applications_folder_are_detected(sb):
    kept = [
        put(sb.home / "Library/Application Support/Google/Chrome/Default/GPUCache/x"),
        put(sb.home / "Library/Application Support/Code/Cache/x"),
        put(sb.home / "Library/Containers/com.tinyspeck.slackmacgap/Data/Library/Application Support/Slack/Cache/x"),
    ]
    for app in ("Google Chrome", "Visual Studio Code", "Slack"):
        with open(sb.root / "processes", "a") as f:
            f.write(f"/Users/someone/Applications/{app}.app/Contents/MacOS/x\n")
    stub(sb.bin, "pgrep", f'[ "$1" = -af ] || exit 1\n/usr/bin/grep -Eq -- "$2" "{sb.root}/processes"')
    rc, out = sb.run("--yes", "--only", "browsers")
    expect(rc == 0, f"rc={rc}", out)
    expect(all(p.exists() for p in kept), "cleaned the cache of a running app", out)
    expect(out.count("is running") == 3, "running apps were not reported", out)
    (sb.home / ".mac-cleaner.log").unlink()
    rc, out = sb.run("--scan", "--only", "browsers")
    expect(rc == 0 and scan_total(sb.log) == 0, "scan promises caches that a real run would skip", out)
    expect("Google Chrome is running" in "".join(row(out, "Browser: Google Chrome")), "scan hides the running app", out)

    # Firefox Nightly has another app name, but the same process name.
    lib = sb.home / "Library"
    nightly = put(lib / "Caches/Firefox/Profiles/n.default/cache2/x")
    stub(sb.bin, "pgrep", '[ "$*" = "-ax firefox" ]')
    rc, out = sb.run("--yes", "--only", "browsers")
    expect(rc == 0 and nightly.exists(), "cleaned Firefox Nightly while it runs", out)

    # Every category with a running-app check, while everything runs.
    kept = [put(lib / name) for name in (
        "Developer/CoreSimulator/Caches/x", "Logs/CoreSimulator/x", "Developer/XCTestDevices/D/x",
        "Caches/com.apple.dt.Xcode/x", "Caches/com.apple.Music/x", "Logs/Google/AndroidStudio1/x",
        "Containers/com.apple.mail/Data/Library/Mail Downloads/x", "Caches/Google/AndroidStudio1/x",
        "Application Support/com.apple.wallpaper/aerials/videos/x",
        "Containers/com.apple.Safari/Data/Library/Caches/com.apple.Safari/x",
        "Caches/Firefox/Profiles/a.default/cache2/x", "Application Support/Devin/Cache/x",
    )]
    stub(sb.bin, "pgrep", "exit 0")
    rc, out = sb.run("--yes", "--only", "coresimulator,coresimulator_logs,xctest,xcode_dt,music,"
                     "mail_downloads,android_studio_logs,wallpaper,browsers,app_caches")
    expect(rc == 0, f"rc={rc}", out)
    gone = [str(p) for p in kept if not p.exists()]
    expect(not gone, f"cleaned while the app runs: {gone}", out)

    # Android Studio starts while the prompt waits.
    other = put(lib / "Caches/com.example.app/x")
    stub(sb.bin, "pgrep", 'case "$*" in *"Android Studio"*) [ -e "$HOME/started" ] && exit 0; touch "$HOME/started" ;; esac\nexit 1')
    rc, out = sb.run("--yes", "--only", "app_caches")
    expect(rc == 0, f"rc={rc}", out)
    expect((lib / "Caches/Google/AndroidStudio1/x").exists(), "cleaned Android Studio that has just started", out)
    expect(not other.exists(), "the other caches were not cleaned", out)


def colima_trim_needs_a_confirmed_prune(sb):
    stub(sb.bin, "colima", 'echo "$*" >> "$HOME/colima-calls"')
    put(sb.home / ".colima/_lima/colima/diffdisk", 1 * MB)
    calls = sb.home / "colima-calls"
    rc, out = sb.run("--only", "containers", input="n\nn\n")
    expect(rc == 0, f"rc={rc}", out)
    expect(not calls.exists(), "colima ran after the prompt was declined", out)
    rc, out = sb.run("--yes", "--only", "containers")
    expect("fstrim" in calls.read_text(), "fstrim did not run after a prune", out)


def bazel_ignores_a_user_name_with_a_slash(sb):
    stub(sb.bin, "bazel", "exit 0")
    stub(sb.bin, "id", f'case "$1" in -un) echo {audit.NO_USER} ;; *) exec /usr/bin/id "$@" ;; esac')
    put(sb.home / "Library/Caches/bazel/x")
    sb.env["USER"] = "x/../../victim"
    rc, out = sb.run("--yes", "--dry-run", "--only", "bazel")
    expect(rc == 0, f"rc={rc}", out)
    expect("victim" not in out, "USER leads the bazel path elsewhere", out)
    expect("Library/Caches/bazel" in out, "bazel cache was not offered", out)


def gpt4all_chats_are_kept(sb):
    base = sb.home / "Library/Application Support/nomic.ai/GPT4All"
    chat = put(base / "gpt4all-1234.chat")
    model = put(base / "llama.gguf", 1 * MB)
    rc, out = sb.run("--yes", "--only", "llm")
    expect(rc == 0, f"rc={rc}", out)
    expect(chat.exists(), "chat history was deleted", out)
    expect(not model.exists(), "model file was kept", out)


def a_closed_terminal_leaves_an_abort_line(sb):
    put(sb.home / ".Trash/x")
    for sig in (signal.SIGHUP, signal.SIGTERM):
        proc = subprocess.Popen(
            sb.isolated("/bin/zsh", str(SCRIPT), "--only", "trash"), env=sb.env,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        )
        seen = b""
        while b"Clean this?" not in seen:
            chunk = os.read(proc.stdout.fileno(), 4096)
            expect(chunk, "script ended before the prompt", seen.decode())
            seen += chunk
        before = sb.log.count(" ABORT ")
        proc.send_signal(sig)
        time.sleep(0.3)
        proc.stdin.close()
        proc.wait(timeout=20)
        proc.stdout.close()
        expect(sb.log.count(" ABORT ") == before + 1, f"no ABORT line after {sig.name}", sb.log)
        expect((sb.home / ".Trash/x").exists(), "deleted after the signal", sb.log)

    # "kill" during --scan also stops the categories that it started.
    calls = sb.home / "go-calls"
    stub(sb.bin, "go", 'echo "$2" >> "$HOME/go-calls"; sleep 1; echo "$HOME/$2"')
    stub(sb.bin, "pkill", '[ "$1" = -P ] && exec /usr/bin/pkill "$@"; exit 1')
    proc = subprocess.Popen(sb.isolated("/bin/zsh", str(SCRIPT), "--scan", "--only", "go"), env=sb.env,
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(200):
        if calls.exists():
            break
        time.sleep(0.05)
    proc.send_signal(signal.SIGTERM)
    proc.wait(timeout=20)
    time.sleep(2.5)
    expect(calls.read_text().split() == ["GOMODCACHE"], f"the scan went on after kill: {calls.read_text()}", sb.log)


# ── tidiness that a caller can see ───────────────────────────────────────

def list_and_filters_share_one_registry(sb):
    rc, out = sb.run("--list")
    expect(rc == 0, f"rc={rc}", out)
    table, groups = out.split("Groups:")
    rows = [l.split() for l in table.split("───\n")[-1].splitlines() if l.strip()]
    keys = [r[0] for r in rows]
    used = {g for r in rows for g in r[1].split(",")}
    described = {l.split()[0] for l in groups.splitlines() if l.strip()}
    expect(len(keys) == len(set(keys)) == 68, f"{len(keys)} keys", out)
    expect(used == described, f"groups differ: {used ^ described}", out)
    for name in keys + sorted(described):
        others = ",".join(k for k in keys if k != name)
        rc, text = sb.run("--scan", "--only", name, "--skip", others)
        expect(rc == 0, f"{name} is listed but not accepted", text)
    expect("ERROR" not in sb.log, "a listed category cannot run", sb.log)


def every_category_survives_a_dry_run_on_an_empty_home(sb):
    (sb.home / "Documents/Projects").mkdir(parents=True)
    rc, out = sb.run("--dry-run", "--yes", "--skip", "system_maintenance,macos_installers,timemachine")
    expect(rc == 0, f"rc={rc}", out)
    expect(not log_has(sb.log, "ERROR"), "a category failed", sb.log)
    expect(log_has(sb.log, "END"), "run did not finish", sb.log)
    stray = [l for l in out.splitlines() if re.match(r"^[a-z_0-9]+=", l)]
    expect(not stray, f"debug output leaked: {stray}", out)


def bazel_prints_no_stray_variables(sb):
    stub(sb.bin, "bazel", "exit 0")
    stub(sb.bin, "id", f'case "$1" in -un) echo {audit.NO_USER} ;; *) exec /usr/bin/id "$@" ;; esac')
    system = Path(f"/private/var/tmp/_bazel_{audit.NO_USER}")
    expect(not system.exists(), f"{system} exists, stopping")
    put(sb.home / "Library/Caches/bazel/x")
    system.mkdir()
    try:
        put(system / "x")
        rc, out = sb.run("--yes", "--dry-run", "--only", "bazel")
        expect(rc == 0, f"rc={rc}", out)
        expect(not re.search(r"^rel=", out, re.M), "prints a variable", out)
    finally:
        shutil.rmtree(system)


SCENARIOS = {f.__name__: f for f in (
    scan_counts_pip_cache_once, scan_counts_log_folders_once,
    scan_npm_counts_only_what_npm_deletes, scan_keeps_upper_bounds_out_of_the_total,
    scan_asks_brew_how_much_it_would_free, scan_skips_android_studio_caches_while_it_runs,
    scan_survives_a_newline_in_a_folder_name, scan_rows_follow_the_list_order,
    dry_run_reports_what_could_be_freed, partial_bytes_count_in_every_category,
    summary_shows_the_real_change_in_free_space, container_prune_counts_as_a_category,
    user_logs_succeed_with_a_protected_folder, temp_keeps_what_is_in_use_or_locked,
    temp_counts_bytes_freed_before_a_failure, temp_ignores_a_tmpdir_outside_the_temp_folders,
    missing_tool_is_skipped_before_the_prompt, ios_backups_show_device_name_and_date,
    empty_or_malformed_filters_are_errors, prepare_for_pnpm_respects_skip,
    apps_in_the_home_applications_folder_are_detected, colima_trim_needs_a_confirmed_prune,
    bazel_ignores_a_user_name_with_a_slash, gpt4all_chats_are_kept,
    a_closed_terminal_leaves_an_abort_line, list_and_filters_share_one_registry,
    every_category_survives_a_dry_run_on_an_empty_home, bazel_prints_no_stray_variables,
)}


def main(names):
    failed = 0
    for name in names or SCENARIOS:
        root = Path(tempfile.mkdtemp(prefix="mac-cleaner-acc-"))
        try:
            SCENARIOS[name](Sandbox(root))
            print(f"PASS {name}")
        except (AssertionError, subprocess.TimeoutExpired) as e:
            failed += 1
            print(f"FAIL {name}: {e}")
        finally:
            audit.unlock_all(root)
            shutil.rmtree(root, ignore_errors=True)
    print(f"\n{len(names or SCENARIOS) - failed} passed, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
