"""Time --scan of the previous and the current script on this Mac, in turns.

Read-only: --scan deletes nothing, and both copies log to a temporary file.

Run: python3 -I specs/accuracy-speed/bench.py <commit of the previous script> [rounds]
Exit code 0 means the current script is at least twice as fast (median).
"""

from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[2]
LOG_LINE = 'LOG_FILE="' + "$" + '{HOME}/.mac-cleaner.log"'


def main(commit, rounds=3):
    with tempfile.TemporaryDirectory(prefix="mac-cleaner-bench-") as folder:
        folder = Path(folder)
        old = subprocess.run(["git", "-C", str(ROOT), "show", f"{commit}:mac-cleaner.sh"],
                             check=True, capture_output=True, text=True).stdout
        sources = {"previous": old, "current": (ROOT / "mac-cleaner.sh").read_text()}
        times = {name: [] for name in sources}
        for name, text in sources.items():
            assert text.count(LOG_LINE) == 1, "log path line not found"
            (folder / f"{name}.sh").write_text(text.replace(LOG_LINE, f'LOG_FILE="{folder}/{name}.log"'))
        for i in range(rounds):
            for name in sources:
                start = time.time()
                r = subprocess.run(["/bin/zsh", str(folder / f"{name}.sh"), "--scan"],
                                   capture_output=True, text=True, stdin=subprocess.DEVNULL)
                times[name].append(time.time() - start)
                assert r.returncode == 0, r.stdout[-2000:] + r.stderr[-2000:]
                total = [l for l in r.stdout.splitlines() if "Total Reclaimable" in l]
                print(f"round {i + 1} {name:9} {times[name][-1]:6.1f} s  {' '.join(total[0].split())}", flush=True)
    a, b = (statistics.median(times[n]) for n in ("previous", "current"))
    print(f"median: previous {a:.1f} s, current {b:.1f} s, {a / b:.1f}x")
    return 0 if a / b >= 2 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 3))
