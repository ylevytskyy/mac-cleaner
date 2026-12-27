"""Prove that smoke.py notices when a safety condition disappears.

Each mutant is a copy of mac-cleaner.sh with one condition removed; the named scenario
must fail on it. Run: python3 -I specs/dev-leftovers/mutants.py
"""

import os
from pathlib import Path
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve()
SOURCE = (HERE.parents[2] / "mac-cleaner.sh").read_text()
MUTANTS = (
    ("--yes answers the simulator prompt", 'if ! confirm_explicit "Reset $name?', 'if ! confirm "Reset $name?',
     "neither_yes_nor_a_dry_run_resets_a_simulator"),
    ("a dry run resets simulators", 'run_cmd "xcrun simctl erase $udid" xcrun', "xcrun",
     "neither_yes_nor_a_dry_run_resets_a_simulator"),
    ("running simulators are offered", "(Shutdown\\) *$'", "([A-Za-z]+\\) *$'",
     "only_the_simulator_that_got_a_yes_is_reset"),
    ("reset simulators are offered again", "(( REPLY >= min )) || continue", ":",
     "only_the_simulator_that_got_a_yes_is_reset"),
    ("running simulators are counted by scan", "(Shutdown\\) *$'", "([A-Za-z]+\\) *$'",
     "scan_counts_only_idle_simulators"),
    ("a failed reset is ignored", 'xcrun simctl erase "$udid" || rc=$?', 'xcrun simctl erase "$udid" || true',
     "a_failed_reset_is_an_error_and_the_next_simulator_is_still_offered"),
    ("a missing simctl is an error", 'log SKIP "category=sim_data reason=simctl_failed"\n    return 0', "return 1",
     "a_mac_without_xcode_skips_the_simulators"),
    ("a running pnpm tool is ignored", 'pgrep -af "/Library/Caches/pnpm/|', 'false && pgrep -af "/Library/Caches/pnpm/|',
     "pnpm_download_cache_stays_while_a_tool_runs_from_it"),
    ("only the command line of the tool itself counts", '/Library/Caches/pnpm/|$pnpm( .*)? (dlx|create)( |$)|(^|[/ ])(pnpx|pnx)( |$)"', '/Library/Caches/pnpm/"',
     "pnpm_download_cache_stays_while_a_tool_runs_from_it"),
    ("a tool that starts the cleaner is not seen", 'pgrep -af "/Library/Caches/pnpm/|', 'pgrep -f "/Library/Caches/pnpm/|',
     "pnpm_download_cache_stays_when_the_tool_itself_starts_the_cleaner"),
    ("every pnpm command keeps the cache", "$pnpm( .*)? (dlx|create)( |$)", "$pnpm( .*)?( |$)",
     "pnpm_download_cache_goes_while_another_pnpm_command_runs"),
    ("no second look after the prompt", '[[ "$p" == "$pnpm_cache" ]] && _pnpm_tool_running', "false",
     "a_pnpm_tool_started_during_the_prompt_keeps_its_cache"),
    ("CoreDevice loses its whole cache folder", "/Library/Caches/AppInstallationBinaryDeltas", "/Library/Caches",
     "coredevice_copies_go_and_everything_beside_them_stays"),
    ("Homebrew keeps the downloads", "cleanup -s --prune=all || rc", "cleanup -s || rc",
     "brew_also_removes_downloads_of_installed_packages"),
)

alive = 0
with tempfile.TemporaryDirectory(prefix="mac-cleaner-mutants-") as folder:
    script = Path(folder) / "mac-cleaner.sh"
    for name, old, new, scenario in MUTANTS:
        if SOURCE.count(old) != 1:
            sys.exit(f"{name}: the text to change occurs {SOURCE.count(old)} times, expected 1")
        script.write_text(SOURCE.replace(old, new))
        run = subprocess.run([sys.executable, "-I", str(HERE.parent / "smoke.py"), scenario],
                             env=dict(os.environ, MAC_CLEANER_SCRIPT=str(script)), text=True, capture_output=True)
        caught = run.returncode == 1 and f"FAIL {scenario}" in run.stdout
        alive += not caught
        reason = run.stdout.splitlines()[0] if run.stdout else run.stderr[-200:]
        print(f"{'caught' if caught else 'ALIVE '}  {name}\n        {reason}")
print(f"\n{len(MUTANTS) - alive} caught, {alive} alive")
sys.exit(1 if alive else 0)
