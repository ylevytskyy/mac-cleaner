"""Scenarios for specs/dev-leftovers/spec.md.

They run the real mac-cleaner.sh in the sandbox of specs/accuracy-speed/smoke.py: a
temporary HOME, stubs for the tools, and no writes outside the temporary folder.

Run: python3 -I specs/dev-leftovers/smoke.py [scenario ...]
"""

import importlib.util
from pathlib import Path
import subprocess
import sys


sys.dont_write_bytecode = True   # keep __pycache__ out of the repository
_spec = importlib.util.spec_from_file_location(
    "accuracy_smoke", Path(__file__).resolve().parents[1] / "accuracy-speed/smoke.py")
base = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(base)
put, lock, stub, expect, log_has = base.put, base.lock, base.stub, base.expect, base.log_has
du, scan_total, row, MB = base.du, base.scan_total, base.row, base.MB


# ── Homebrew ─────────────────────────────────────────────────────────────

def brew_also_removes_downloads_of_installed_packages(sb):
    # Like the real brew: without --prune=all it keeps what installed packages came from.
    download = put(sb.home / "brewcache/installed.bottle", 3 * MB)
    stub(sb.bin, "brew", (
        'case "$*" in\n'
        '  --cache) echo "$HOME/brewcache" ;;\n'
        '  cleanup*-n*--prune=all*|cleanup*--prune=all*-n*)\n'
        '    echo "==> This operation would free approximately 3MB of disk space." ;;\n'
        '  cleanup*-n*) ;;\n'
        '  cleanup*--prune=all*) rm -f "$HOME/brewcache/installed.bottle" ;;\n'
        '  autoremove) touch "$HOME/autoremoved" ;;\n'
        'esac'))
    rc, out = sb.run("--scan", "--only", "brew")
    expect(rc == 0, f"rc={rc}", out)
    expect(scan_total(sb.log) == 3 * MB, "scan does not count these downloads", out)
    expect(download.exists(), "scan deleted something", out)
    rc, out = sb.run("--yes", "--only", "brew")
    expect(rc == 0, f"rc={rc}", out)
    expect(not download.exists(), "the download is still there", out)
    expect((sb.home / "autoremoved").exists(), "autoremove did not run", out)


# ── pnpm download cache ──────────────────────────────────────────────────

def pnpm_download_cache_goes_with_the_node_extras(sb):
    cache = put(sb.home / "Library/Caches/pnpm/v11/metadata/x", 2 * MB)
    logs = put(sb.home / ".npm/_logs/x")
    store = put(sb.home / "Library/pnpm/store/v11/x")
    want = du(sb.home / "Library/Caches/pnpm", sb.home / ".npm/_logs")
    rc, out = sb.run("--scan", "--only", "node_extras")
    expect(rc == 0 and scan_total(sb.log) == want, f"total {scan_total(sb.log)}, expected {want}", out)
    rc, out = sb.run("--yes", "--only", "node_extras")
    expect(rc == 0, f"rc={rc}", out)
    expect(not cache.exists() and not logs.exists(), "a cache is still there", out)
    expect(store.exists(), "the pnpm store was deleted", out)
    expect("~/Library/Caches/node-gyp, ~/.npm/_logs, ~/Library/Caches/pnpm\n" in out, "paths are not listed", out)


def running(sb, command, after=0):
    """A pgrep that sees one process, like the real -f, from call number after + 1 on."""
    (sb.home / "command.txt").write_text(command + "\n")
    stub(sb.bin, "pgrep", (
        'echo x >> "$HOME/pgrep-calls"\n'
        f'[ "$(/usr/bin/wc -l < "$HOME/pgrep-calls")" -gt {after} ] || exit 1\n'
        'case "$1" in -*f*) /usr/bin/grep -Eq -- "$2" "$HOME/command.txt" ;; *) exit 1 ;; esac'))


def pnpm_download_cache_stays_while_a_tool_runs_from_it(sb):
    tool = sb.home / "Library/Caches/pnpm/dlx/abc/node_modules/tool/bin.js"
    logs = sb.home / ".npm/_logs/x"
    # Some tools replace their own command line: then only the pnpm that started them is
    # left to see. Command lines from real processes, see spec.md.
    for command in (f"node {tool}", "pnpm dlx http-server -p 8080", "/opt/homebrew/bin/pnpm --silent dlx tool",
                    "node /opt/homebrew/lib/node_modules/pnpm/bin/pnpm.cjs dlx tool", "pnpx tool", "pnpm create vite"):
        put(tool), put(logs)
        running(sb, command)
        rc, out = sb.run("--yes", "--only", "node_extras")
        expect(rc == 0, f"rc={rc}", out)
        expect(tool.exists(), f"deleted while this runs: {command}", out)
        expect(not logs.exists(), "the other paths were not cleaned", out)
        expect("keeping ~/Library/Caches/pnpm" in out, "the user is not told", out)
    expect(log_has(sb.log, "SKIP", "category=node_extras", "reason=app_running"), "no SKIP line", sb.log)


def pnpm_download_cache_goes_while_another_pnpm_command_runs(sb):
    cache = put(sb.home / "Library/Caches/pnpm/v11/metadata/x")
    running(sb, "pnpm run dev")
    rc, out = sb.run("--yes", "--only", "node_extras")
    expect(rc == 0 and not cache.exists(), "a dev server keeps the cache", out)


def a_pnpm_tool_started_during_the_prompt_keeps_its_cache(sb):
    tool = put(sb.home / "Library/Caches/pnpm/dlx/abc/bin.js")
    logs = put(sb.home / ".npm/_logs/x")
    running(sb, "pnpm dlx tool", after=1)
    rc, out = sb.run("--only", "node_extras", input="y\n")
    expect(rc == 0, f"rc={rc}", out)
    expect(tool.exists(), "the cache was deleted", out)
    expect(not logs.exists(), "the other paths were not cleaned", out)


def pnpm_download_cache_stays_when_the_tool_itself_starts_the_cleaner(sb):
    # The real pgrep: by default it leaves out the processes that it was started from.
    (sb.bin / "pgrep").unlink()
    tool = put(sb.home / "Library/Caches/pnpm/dlx/abc/tool.sh")
    tool.write_text(f'/bin/zsh "{base.SCRIPT}" --yes --only node_extras\nexit $?\n')
    logs = put(sb.home / ".npm/_logs/x")
    r = subprocess.run(sb.isolated("/bin/sh", str(tool)), env=sb.env, stdin=subprocess.DEVNULL,
                       text=True, capture_output=True, timeout=60)
    expect(r.returncode == 0, f"rc={r.returncode}", r.stdout + r.stderr)
    expect(tool.exists(), "the tool deleted its own folder", r.stdout)
    expect(not logs.exists(), "the other paths were not cleaned", r.stdout)


def scan_marks_the_pnpm_cache_of_a_running_tool(sb):
    put(sb.home / "Library/Caches/pnpm/dlx/abc/bin.js", 2 * MB)
    logs = put(sb.home / ".npm/_logs/x")
    running(sb, "pnpm dlx tool")
    rc, out = sb.run("--scan", "--only", "node_extras")
    expect(rc == 0, f"rc={rc}", out)
    expect(scan_total(sb.log) == du(logs.parent), "a cache that stays is in the total", out)
    expect("is running, not in the total" in "".join(row(out, "pnpm download cache")), "no marked row", out)


# ── Xcode's copies of apps installed on devices ──────────────────────────

def coredevice_copies_go_and_everything_beside_them_stays(sb):
    caches = sb.home / "Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/Library/Caches"
    copies = caches / "AppInstallationBinaryDeltas"
    put(copies / "phone/App.app/App", 2 * MB)
    want = du(copies)
    kept = [
        put(caches / "other/x"),
        put(caches.parent / "Preferences/x.plist"),
        put(sb.home / "Library/Caches/Trae/x"),
        put(sb.home / "Library/Application Support/Trae/Cache/x"),
        put(sb.home / "Library/Application Support/Google/Chrome/OptGuideOnDeviceModel/weights.bin"),
    ]
    rc, out = sb.run("--scan", "--only", "coredevice")
    expect(rc == 0, f"rc={rc}", out)
    expect(scan_total(sb.log) == want, f"total {scan_total(sb.log)}, expected {want}", out)
    # The user keeps Trae and Chrome's AI model: the neighbouring categories run too.
    rc, out = sb.run("--yes", "--only", "coredevice,node_extras,browsers,app_caches")
    expect(rc == 0, f"rc={rc}", out)
    expect(not copies.exists(), "the copies are still there", out)
    expect(all(p.exists() for p in kept), f"deleted: {[str(p) for p in kept if not p.exists()]}", out)


# ── data inside idle simulators ──────────────────────────────────────────

IDLE = "11111111-AAAA-4AAA-8AAA-111111111111"
IDLE_TOO = "22222222-BBBB-4BBB-8BBB-222222222222"
BOOTED = "33333333-CCCC-4CCC-8CCC-333333333333"
FRESH = "44444444-DDDD-4DDD-8DDD-444444444444"


def simulators(sb, erase=":"):
    """Four simulators and an xcrun that lists and erases them like the real one."""
    devices = sb.home / "Library/Developer/CoreSimulator/Devices"
    for udid, size in ((IDLE, 60), (IDLE_TOO, 70), (BOOTED, 80), (FRESH, 1)):
        put(devices / udid / "data/app", size * MB)
        put(devices / udid / "device.plist")
    (sb.home / "devices.txt").write_text(
        "== Devices ==\n-- iOS 27.0 --\n"
        f"    shop (iPad Pro) ({IDLE}) (Shutdown) \n"
        f"    bank ({IDLE_TOO}) (Shutdown) \n"
        f"    fresh ({FRESH}) (Shutdown) \n"
        "-- iOS 27.1 --\n"
        f"    live ({BOOTED}) (Booted) \n")
    stub(sb.bin, "xcrun", f'''case "$*" in
  "simctl list devices available") cat "$HOME/devices.txt" ;;
  "simctl erase "*)
    echo "$3" >> "$HOME/erased"
    [ "$3" = {BOOTED} ] && exit 149
    {erase}
    rm -rf "$HOME/Library/Developer/CoreSimulator/Devices/$3/data" ;;
  *) echo "unexpected: $*" >> "$HOME/erased"; exit 1 ;;
esac''')
    return {udid: devices / udid / "data/app" for udid in (IDLE, IDLE_TOO, BOOTED, FRESH)}


def erased(sb):
    calls = sb.home / "erased"
    return calls.read_text().split() if calls.exists() else []


def only_the_simulator_that_got_a_yes_is_reset(sb):
    data = simulators(sb)
    size = du(data[IDLE].parent)
    rc, out = sb.run("--only", "sim_data", input="y\nn\n")
    expect(rc == 0, f"rc={rc}", out)
    expect(erased(sb) == [IDLE], f"reset: {erased(sb)}", out)
    expect("shop (iPad Pro)" in out and "bank" in out, "a simulator is not named", out)
    expect("live" not in out and "fresh" not in out, "a running or an empty simulator is offered", out)
    expect(log_has(sb.log, "CLEAN", "category=sim_data", IDLE, f"freed_bytes={size}"), "no CLEAN line", sb.log)
    expect(log_has(sb.log, "DECLINE", "category=sim_data", IDLE_TOO), "no DECLINE line", sb.log)


def neither_yes_nor_a_dry_run_resets_a_simulator(sb):
    data = simulators(sb)
    rc, out = sb.run("--yes", "--only", "sim_data")
    expect(rc == 0, f"rc={rc}", out)
    expect(erased(sb) == [], "--yes answered the prompt", out)
    expect(log_has(sb.log, "DECLINE", "category=sim_data", IDLE), "no DECLINE line", sb.log)
    rc, out = sb.run("--dry-run", "--only", "sim_data", input="y\ny\n")
    expect(rc == 0, f"rc={rc}", out)
    expect(erased(sb) == [] and all(p.exists() for p in data.values()), "the dry run reset something", out)
    expect(f"simctl erase {IDLE}" in out, "the dry run does not show the command", out)


def scan_counts_only_idle_simulators(sb):
    data = simulators(sb)
    rc, out = sb.run("--scan", "--only", "sim_data")
    want = du(data[IDLE].parent, data[IDLE_TOO].parent)
    expect(rc == 0, f"rc={rc}", out)
    expect(scan_total(sb.log) == want, f"total {scan_total(sb.log)}, expected {want}", out)
    expect(erased(sb) == [], "scan reset a simulator", out)


def a_failed_reset_is_an_error_and_the_next_simulator_is_still_offered(sb):
    simulators(sb, erase=f'[ "$3" = {IDLE} ] && exit 149')
    rc, out = sb.run("--only", "sim_data", input="y\ny\n")
    expect(rc == 0, f"rc={rc}", out)
    expect(erased(sb) == [IDLE, IDLE_TOO], f"asked to reset: {erased(sb)}", out)
    expect(log_has(sb.log, "ERROR", "category=sim_data", IDLE), "no ERROR line", sb.log)
    expect(not log_has(sb.log, "CLEAN", IDLE), "the failure is logged as CLEAN", sb.log)
    expect(log_has(sb.log, "CLEAN", "category=sim_data", IDLE_TOO), "the next one was not reset", sb.log)


def a_mac_without_xcode_skips_the_simulators(sb):
    simulators(sb)
    stub(sb.bin, "xcrun", 'echo "xcrun: error: unable to find utility simctl" >&2; exit 72')
    for flag in ("--scan", "--yes"):
        rc, out = sb.run(flag, "--only", "sim_data")
        expect(rc == 0, f"rc={rc}", out)
        expect("ERROR" not in sb.log, "reported as an error", sb.log)
    expect(log_has(sb.log, "SKIP", "category=sim_data", "reason=simctl_failed"), "no SKIP line", sb.log)


SCENARIOS = {f.__name__: f for f in (
    brew_also_removes_downloads_of_installed_packages,
    pnpm_download_cache_goes_with_the_node_extras,
    pnpm_download_cache_stays_while_a_tool_runs_from_it,
    pnpm_download_cache_goes_while_another_pnpm_command_runs,
    a_pnpm_tool_started_during_the_prompt_keeps_its_cache,
    pnpm_download_cache_stays_when_the_tool_itself_starts_the_cleaner,
    scan_marks_the_pnpm_cache_of_a_running_tool,
    coredevice_copies_go_and_everything_beside_them_stays,
    only_the_simulator_that_got_a_yes_is_reset,
    neither_yes_nor_a_dry_run_resets_a_simulator,
    scan_counts_only_idle_simulators,
    a_failed_reset_is_an_error_and_the_next_simulator_is_still_offered,
    a_mac_without_xcode_skips_the_simulators,
)}


if __name__ == "__main__":
    base.SCENARIOS = SCENARIOS
    sys.exit(base.main(sys.argv[1:]))
