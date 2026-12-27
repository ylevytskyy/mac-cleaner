"""An app that started the cleaner counts as running.

macOS pgrep leaves out the processes that it was started from. So a cleaner started by
Claude Code, or in the built-in terminal of an editor, did not see that app and deleted
files in use. Each scenario starts the real mac-cleaner.sh from a stand-in for the app and
uses the real pgrep, limited to the processes of the scenario: the apps that run on this
Mac must not decide the result.

Run: python3 -I specs/running-apps/smoke.py [scenario ...]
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
put, stub, expect, log_has = base.put, base.stub, base.expect, base.log_has


def started_by(sb, command, category):
    """Run the cleaner as a child of a process with this command line."""
    stub(sb.bin, "pgrep", 'exec /usr/bin/pgrep -g 0 "$@"')   # 0: the process group of pgrep
    app = sb.root / "app.sh"
    app.write_text(f'/bin/zsh "{base.SCRIPT}" --yes --only {category}\nexit $?\n')
    name, *rest = command
    r = subprocess.run(
        sb.isolated("/bin/bash", "-c", 'name="$1"; shift; exec -a "$name" /bin/bash "$@"', "start", name, str(app), *rest),
        env=sb.env, stdin=subprocess.DEVNULL, text=True, capture_output=True, timeout=60, start_new_session=True)
    expect(r.returncode == 0, f"rc={r.returncode}", r.stdout + r.stderr)
    return r.stdout


def claude_code_keeps_the_snapshots_of_the_session_that_runs_the_cleaner(sb):
    snapshot = put(sb.home / ".claude/shell-snapshots/snapshot-zsh.sh")
    cache = put(sb.home / ".claude/cache/x")
    out = started_by(sb, ["/Users/someone/.local/bin/claude", "--resume", "abc"], "claude")
    expect(snapshot.exists(), "the snapshots of the running session were deleted", out)
    expect(not cache.exists(), "the other Claude caches were not cleaned", out)
    expect(log_has(sb.log, "SKIP", "category=claude_cache", "reason=app_running"), "no SKIP line", sb.log)


def without_claude_code_the_snapshots_are_deleted(sb):
    snapshot = put(sb.home / ".claude/shell-snapshots/snapshot-zsh.sh")
    out = started_by(sb, ["-zsh"], "claude")
    expect(not snapshot.exists(), "old snapshots stay although Claude Code does not run", out)


def an_editor_keeps_its_caches_when_its_terminal_runs_the_cleaner(sb):
    cache = put(sb.home / "Library/Application Support/Cursor/Cache/data")
    out = started_by(sb, ["/Applications/Cursor.app/Contents/MacOS/Cursor"], "browsers")
    expect(cache.exists(), "the caches of the running editor were deleted", out)
    expect("Cursor is running" in out, "the user is not told", out)


SCENARIOS = {f.__name__: f for f in (
    claude_code_keeps_the_snapshots_of_the_session_that_runs_the_cleaner,
    without_claude_code_the_snapshots_are_deleted,
    an_editor_keeps_its_caches_when_its_terminal_runs_the_cleaner,
)}


if __name__ == "__main__":
    base.SCENARIOS = SCENARIOS
    sys.exit(base.main(sys.argv[1:]))
