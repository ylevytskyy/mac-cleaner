"""Same deletions as the previous script, except for the differences listed below.

Builds two identical homes that hold a file for every category that only touches
HOME, runs the previous and the current script on them, and compares what is left
and what each category logged.

Run: python3 -I specs/accuracy-speed/compare.py <commit of the previous script>
"""

import importlib.util
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve()
sys.dont_write_bytecode = True   # keep __pycache__ out of the repository
ROOT = HERE.parents[2]
_spec = importlib.util.spec_from_file_location("acc_smoke", HERE.with_name("smoke.py"))
smoke = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(smoke)
put, stub, audit = smoke.put, smoke.stub, smoke.audit

AS = "Library/Application Support"
FILES = [
    # deleted by a category
    ".npm/_cacache/a", ".npm/_logs/a", "Library/Caches/Yarn/a", "Library/pnpm/store/v3/a",
    ".bun/install/cache/a", "Library/Caches/deno/a", "Library/Caches/node-gyp/a", ".cache/uv/a",
    "Library/Caches/pip/a", ".cache/pre-commit/a", "Library/Caches/pypoetry/a", ".cache/pypoetry/a",
    "brewcache/a", "Library/Developer/Xcode/DerivedData/P/a", "Library/Developer/Xcode/DerivedData/.hidden",
    "Library/Developer/CoreSimulator/Caches/a", "Library/Logs/CoreSimulator/a",
    "Library/Developer/XCTestDevices/D/a", "Library/Developer/XCPGDevices/D/a",
    "Library/Caches/com.apple.dt.Xcode/a", "Library/Developer/Xcode/DeviceLogs/a",
    "Library/Developer/Xcode/iOS DeviceSupport/a", "Library/Developer/Xcode/tvOS DeviceSupport/a",
    "Library/Developer/Xcode/DocumentationCache/a", "Library/Developer/Shared/Documentation/DocSets/a",
    "Library/Caches/com.apple.dt.Instruments/a", "Library/Caches/CocoaPods/a", ".gradle/caches/a",
    ".android/build-cache/a", "Library/Logs/Google/AndroidStudio1/a", "Library/Logs/JetBrains/a",
    ".expo/cache/a", "Library/Caches/org.swift.swiftpm/a", ".cache/clangd/a", "Library/Caches/ccache/a",
    "Library/Caches/Mozilla.sccache/a", ".cargo/registry/cache/a", ".cargo/registry/src/a",
    "gomod/a", "gobuild/a", "Library/Caches/composer/a", "Library/Caches/bazel/a", "Library/Caches/JetBrains/a",
    f"{AS}/Google/Chrome/Default/Code Cache/a", f"{AS}/Google/Chrome/Profile 1/GPUCache/a",
    f"{AS}/Google/Chrome/ShaderCache/a", f"{AS}/Arc/User Data/Default/Cache/Cache_Data/a",
    f"{AS}/Microsoft Edge/Default/GPUCache/a", f"{AS}/BraveSoftware/Brave-Browser/Default/GPUCache/a",
    "Library/Containers/com.apple.Safari/Data/Library/Caches/com.apple.Safari/a",
    "Library/Caches/Firefox/Profiles/x.default-release/cache2/a", "Library/Caches/Firefox/Profiles/x.default/startupCache/a",
    f"Library/Containers/com.tinyspeck.slackmacgap/Data/{AS}/Slack/Service Worker/a",
    f"{AS}/Code/CachedData/a", f"{AS}/Code/CachedExtensionVSIXs/a", f"{AS}/Code - Insiders/Cache/a",
    f"{AS}/Cursor/GPUCache/a", f"{AS}/Windsurf/Cache/a", f"{AS}/Devin/Cache/a", f"{AS}/Devin - Next/Cache/a",
    f"{AS}/discord/Service Worker/a", f"{AS}/Microsoft/Teams/Cache/a", f"{AS}/Notion/Cache/a",
    ".claude/cache/a", ".claude/shell-snapshots/a", ".ollama/models/a", ".cache/huggingface/hub/a",
    ".lmstudio/models/a", f"{AS}/nomic.ai/GPT4All/m.gguf", "pinokio/cache/a",
    f"{AS}/Adobe/Common/Media Cache Files/a", f"{AS}/Figma/Desktop/a", f"{AS}/Steam/appcache/a",
    "Library/Caches/com.example.app/a", "Library/Caches/Google/AndroidStudio1/a", "Library/Caches/Google/Chrome/a",
    ".m2/repository/a", ".gradle/wrapper/dists/a", ".nuget/packages/a", ".cache/zig/a",
    "Library/Logs/App/a", "Library/Logs/a.log", f"{AS}/CrashReporter/a",
    "Library/Caches/com.apple.Music/a", "Library/Containers/com.apple.mail/Data/Library/Mail Downloads/a",
    "Library/Containers/com.apple.Maps/Data/Library/Caches/com.apple.Maps/MapTiles/a",
    "Library/Logs/DiagnosticReports/a.ips", "Library/Logs/DiagnosticReports/Retired/a",
    "Library/IntelligencePlatform/a", f"{AS}/com.apple.wallpaper/aerials/videos/a",
    f"{AS}/com.apple.wallpaper/aerials/thumbnails/a", "Library/Caches/com.apple.SoftwareUpdate/a",
    ".Trash/a", ".Trash/.b", "Library/Caches/lima/a", ".colima/_cache/a",
    # kept by every category
    ".npm/_npx/keep", ".npmrc", ".expo/state.json", ".gradle/gradle.properties", ".claude/projects/keep",
    "Library/Caches/com.apple.finder/keep", "Library/Caches/App.ShipIt/keep", "Library/Caches/Google/Other/keep",
    "Library/Caches/ssu/keep", "Library/Caches/loose-file", f"{AS}/Google/Chrome/Default/Cookies",
    f"{AS}/Google/Chrome/Default/Service Worker/Database/keep", f"{AS}/Code/User/settings.json",
    f"{AS}/Devin/Service Worker/keep", f"{AS}/com.apple.wallpaper/aerials/manifest/keep",
    f"{AS}/MobileSync/Backup/dev/keep", "Library/Developer/Xcode/Archives/A.xcarchive/keep",
    "Library/Developer/Xcode/UserData/keep", "pinokio/api/keep", ".cargo/bin/keep", "Documents/keep",
    f"{AS}/nomic.ai/GPT4All/gpt4all-1.chat", "Library/Logs/DiagnosticReports/a.crash",
]
# What may differ, and why.
KEPT_NOW = {
    f"{AS}/nomic.ai/GPT4All/gpt4all-1.chat": "chat history is user data",
    "Library/Logs/DiagnosticReports/a.crash": "that folder belongs to diagnostic_reports",
}
# These reach outside HOME.
SKIP = "macos_installers,timemachine,system_maintenance,tool_versions,npm_globals"

STUBS = {
    "npm": 'case "$1" in cache) rm -rf "$HOME/.npm/_cacache" ;; esac',
    "yarn": 'case "$1" in --version) echo 1.22 ;; cache) rm -rf "$HOME/Library/Caches/Yarn" ;; esac',
    "pnpm": 'case "$2" in path) echo "$HOME/Library/pnpm/store/v11" ;; esac',
    "deno": 'rm -rf "$HOME/Library/Caches/deno"',
    "uv": 'case "$2" in dir) echo "$HOME/.cache/uv" ;; clean) rm -rf "$HOME/.cache/uv" ;; esac',
    "pip3": 'case "$2" in dir) echo "$HOME/Library/Caches/pip" ;; purge) rm -rf "$HOME/Library/Caches/pip" ;; esac',
    "brew": 'case "$*" in --cache) echo "$HOME/brewcache" ;; "cleanup -s"|"cleanup -s --prune=all") rm -rf "$HOME/brewcache" ;; esac',
    "swift": 'rm -rf "$HOME/Library/Caches/org.swift.swiftpm"',
    "ccache": 'rm -rf "$HOME/Library/Caches/ccache"',
    "sccache": "exit 0", "bazel": "exit 0", "gradle": "exit 0", "xcrun": "exit 0",
    "qlmanage": "exit 0", "atsutil": "exit 0", "colima": "exit 0",
    "limactl": 'rm -rf "$HOME/Library/Caches/lima"',
    "composer": 'rm -rf "$HOME/Library/Caches/composer"',
    "go": 'case "$*" in "env GOMODCACHE") echo "$HOME/gomod" ;; "env GOCACHE") echo "$HOME/gobuild" ;;'
          ' "clean -modcache") rm -rf "$HOME/gomod" ;; "clean -cache") rm -rf "$HOME/gobuild" ;; esac',
    # Not in the group that may clean /Library/Logs.
    "id": 'case "$1" in -Gn) echo staff ;; *) exec /usr/bin/id "$@" ;; esac',
}


def snapshot(home):
    return {str(p.relative_to(home)) for p in home.rglob("*") if p.is_file()} - {".mac-cleaner.log"}


def run(script, flags):
    root = Path(tempfile.mkdtemp(prefix="mac-cleaner-cmp-"))
    try:
        sb = smoke.Sandbox(root)
        for name, body in STUBS.items():
            stub(sb.bin, name, body)
        for name in FILES:
            put(sb.home / name, 64 * 1024)
        audit.SCRIPT = script
        rc, out = sb.run(*flags, "--skip", SKIP)
        assert rc == 0, out[-3000:]
        events = set()
        for line in sb.log.splitlines():
            m = re.search(r" (CLEAN|ERROR) .*?category=(.*?)(?= freed_bytes| rc=|$)", line)
            if m:
                events.add(m.groups())
        return snapshot(sb.home), events, out
    finally:
        shutil.rmtree(root, ignore_errors=True)


def main(commit):
    previous = Path(tempfile.mkdtemp(prefix="mac-cleaner-prev-")) / "mac-cleaner.sh"
    previous.write_bytes(subprocess.run(
        ["git", "-C", str(ROOT), "show", f"{commit}:mac-cleaner.sh"], check=True, capture_output=True).stdout)
    current = smoke.SCRIPT
    bad = 0
    try:
        old_left, old_events, _ = run(previous, ["--yes"])
        new_left, new_events, new_out = run(current, ["--yes"])
        print(f"files: {len(FILES)}; left by previous: {len(old_left)}; left by current: {len(new_left)}")
        for name in sorted(new_left - old_left):
            reason = KEPT_NOW.get(name)
            print(f"  kept now: {name} ({reason or 'UNEXPECTED'})")
            bad += reason is None
        for name in sorted(old_left - new_left):
            print(f"  DELETED NOW, kept before: {name}")
            bad += 1
        for name in sorted(set(KEPT_NOW) - (new_left - old_left)):
            print(f"  expected to be kept now, but is not: {name}")
            bad += 1
        keep = {n for n in FILES if n.split("/")[-1].startswith("keep")}
        if not keep <= new_left:
            print(f"  protected files deleted: {keep - new_left}")
            bad += 1
        errors = {e for e in new_events if e[0] == "ERROR"}
        if errors:
            print(f"  errors: {errors}\n{new_out[-2000:]}")
            bad += 1
        lost = {n for e, n in old_events if e == "CLEAN"} - {n for e, n in new_events if e == "CLEAN"}
        print(f"  CLEAN categories: previous {len(old_events)}, current {len(new_events)}, missing now: {sorted(lost)}")
        bad += bool(lost)
        for flags in (["--dry-run", "--yes"], ["--scan"]):
            left, _, _ = run(current, flags)
            if left != set(FILES):
                print(f"  {flags} changed files: {set(FILES) ^ left}")
                bad += 1
    finally:
        shutil.rmtree(previous.parent)
    print("same deletions" if not bad else f"{bad} unexpected differences")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
