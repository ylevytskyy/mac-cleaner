#!/usr/bin/env zsh
# mac-cleaner — interactive macOS developer-cache cleaner
# Usage: ./mac-cleaner.sh [options] — see --help and --list

set -euo pipefail
setopt nullglob
zmodload zsh/datetime

# ── globals ──────────────────────────────────────────────
DRY_RUN=0
ASSUME_YES=0
PREPARE_PNPM=0
INCLUDE_VOLUMES=0
SCAN_ONLY=0
SCAN_TOTAL=0
SCAN_UPPER=0    # sum of the rows marked "≤", kept out of SCAN_TOTAL
SCAN_COUNT=0
LIST_CATEGORIES=0
ONLY_CATEGORIES=""
SKIP_CATEGORIES=""
typeset -A DU_CACHE
LOG_FILE="${HOME}/.mac-cleaner.log"
RUN_ID="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
SCRIPT_NAME="${${ZSH_ARGZERO:-$0}:t}"
TOTAL_FREED=0
CATEGORIES_CLEANED=0
DRY_TOTAL=0     # what a --dry-run could have freed, and in how many categories
DRY_COUNT=0
LOG_FAILED=0
SCAN_BLOCKED_BY=""   # --scan: the running app that keeps this category from being cleaned
DRY_UPPER=0     # sum of the sizes that are only an upper bound, kept out of DRY_TOTAL
typeset -A DRY_PATHS   # paths whose size is already in one of these totals
CLEANUP_SKIPPED=0

# ── colors ───────────────────────────────────────────────
if [[ -t 1 ]]; then
  C_RESET=$'\e[0m'; C_BOLD=$'\e[1m'; C_DIM=$'\e[2m'
  C_RED=$'\e[31m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_BLUE=$'\e[34m'
else
  C_RESET=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""
fi

handle_signal() {
  # handle_signal <exit code> <reason>
  trap - INT TERM HUP
  # Ctrl-C reaches the whole process group, "kill" only this process: stop the
  # categories that --scan started.
  if (( SCAN_ONLY )); then pkill -P $$ 2>/dev/null || true; fi
  log ABORT "freed_total=$TOTAL_FREED categories_cleaned=$CATEGORIES_CLEANED"
  printf '\n\n%sCleanup interrupted: %s.%s\n' "$C_YELLOW" "$2" "$C_RESET"
  if (( CATEGORIES_CLEANED > 0 )); then
    printf '  Freed %s%s%s across %d categories before interrupt\n' \
      "$C_GREEN" "$(human_size "$TOTAL_FREED")" "$C_RESET" "$CATEGORIES_CLEANED"
  fi
  exit "$1"
}
trap 'handle_signal 130 "Ctrl-C"' INT
trap 'handle_signal 143 "the script was told to stop"' TERM
trap 'handle_signal 129 "the terminal was closed"' HUP

usage() {
  cat <<EOF
mac-cleaner — interactive macOS developer-cache cleaner

Usage:
  ${SCRIPT_NAME} [options]

Flags:
  --scan              Fast read-only scan: show reclaimable space without cleaning.
                      Rows marked "≤" are upper bounds and are not in the total.
  --only <cats>       Clean only specified categories or groups (comma-separated).
  --skip <cats>       Skip specified categories or groups (comma-separated).
  --list              List all available category keys and groups, then exit.
  --dry-run           Show what would be deleted without deleting. Still prompts.
  --yes, -y           Skip y/N prompts (Xcode Archives & iOS backups still double-prompt;
                      app builds, project build folders, simulator data, sudo maintenance and
                      npm global upgrades always ask).
  --prepare-for-pnpm  Clean only npm/yarn caches across nvm + brew Node versions; skip everything else.
  --include-volumes   Also prune Docker/Podman named volumes (DESTROYS DATA). Off by default.
  --help, -h          This message.

Log: ${LOG_FILE}
EOF
}

# ── category registry ────────────────────────────────────
#
# The only list of categories: --list, the names accepted by --only / --skip and
# the run order all come from it. Row: key | groups (comma-separated) | function |
# description. Order: smaller/safer first → bigger dev-tool wins → version audit.
typeset -a CATEGORIES=(
  # Node / JavaScript
  "npm_nvm|node|category_npm_yarn_all_nvm|npm/yarn caches across all nvm Node versions"
  "npm_brew|node|category_npm_yarn_all_brew|npm/yarn caches across all brew Node formulas"
  "npm|node|category_npm_cache|npm package download & tarball cache (~/.npm/_cacache)"
  "yarn|node|category_yarn_cache|yarn classic & modern cache (~/Library/Caches/Yarn)"
  "pnpm|node|category_pnpm_store|pnpm content-addressable store"
  "bun|node|category_bun_cache|Bun package manager cache (~/.bun/install/cache)"
  "deno|node|category_deno_cache|Deno module, npm & compiler cache (~/Library/Caches/deno)"
  "node_extras|node|category_node_extras|node-gyp, npm logs"
  # Python
  "uv|python|category_uv_cache|uv Python package, wheel & venv cache (~/.cache/uv)"
  "pip|python|category_pip_cache|pip package cache"
  "python_extras|python|category_python_extras|pre-commit, Poetry"
  # Homebrew
  "brew|system|category_brew|Homebrew downloads, old versions, autoremove"
  # Xcode & iOS
  "deriveddata|xcode|category_xcode_derived|Xcode DerivedData"
  "archives|xcode|category_xcode_archives|Xcode Archives (double-prompted)"
  "ios_sim|xcode|category_ios_sim|iOS Simulator unavailable runtimes"
  "sim_data|xcode|category_sim_data|Apps and data inside idle simulators (always asks)"
  "coredevice|xcode|category_coredevice_deltas|Xcode copies of apps installed on devices"
  "coresimulator|xcode|category_coresimulator_caches|iOS Simulator dyld caches"
  "coresimulator_logs|xcode|category_coresimulator_logs|iOS Simulator runtime and crash logs"
  "xctest|xcode|category_xctest_xcpg_devices|Xcode test and playground devices"
  "xcode_dt|xcode|category_xcode_dt_cache|Xcode app cache"
  "xcode_logs|xcode|category_xcode_device_logs|Xcode iOS device logs"
  "xcode_previews|xcode|category_xcode_previews|SwiftUI preview simulator device sets"
  "xcode_devicesupport|xcode|category_xcode_devicesupport|Xcode per-OS-version debug symbols"
  "xcode_docs|xcode|category_xcode_docs|Xcode documentation caches and docsets"
  "instruments|xcode|category_instruments_cache|Xcode Instruments cache"
  # Mobile
  "cocoapods|mobile|category_cocoapods|CocoaPods cache"
  "gradle|mobile|category_gradle|Gradle caches (stops daemons first)"
  "android_build|mobile|category_android_build|Android build cache"
  "android_studio_logs|mobile|category_android_studio_logs|Android Studio & JetBrains IDE logs"
  "expo_metro|mobile|category_expo_metro|Expo and Metro bundler caches"
  "app_builds|mobile|category_app_builds|App builds in ~/Documents/Projects (always asks)"
  # Languages & dev tools
  "project_builds|dev|category_project_builds|Build folders in ~/Documents/Projects (always asks)"
  "swiftpm|dev|category_swiftpm|Swift Package Manager cache"
  "clangd|dev|category_clangd_index|clangd index"
  "ccache|dev|category_ccache|ccache compiler cache"
  "sccache|dev|category_sccache|sccache shared compiler cache"
  "cargo|dev|category_cargo_registry|Cargo package & git cache"
  "go|dev|category_go_caches|Go module & build cache"
  "composer|dev|category_composer|PHP Composer cache"
  "bazel|dev|category_bazel|Bazel cache"
  "jetbrains|dev|category_jetbrains_caches|JetBrains IDE caches"
  # Containers & VMs
  "containers|containers|category_container_vms|Docker, OrbStack, Colima, Lima, Podman VMs"
  # Browsers & web apps
  "browsers|browsers|category_browser_caches|Safari, Chrome, Arc, Edge, Brave, Firefox, Slack, Electron"
  # AI
  "claude|ai|category_claude_cache|Claude Code CLI temporary caches & snapshots"
  "llm|ai|category_llm_caches|Ollama, Hugging Face, PyTorch, Whisper, LM Studio"
  # Desktop apps & media
  "adobe|media,apps|category_adobe_media_cache|Adobe Premiere/After Effects media cache"
  "desktop_apps|apps|category_desktop_app_caches|Figma, Steam shader & app caches"
  # Generic caches, logs, system data & user data
  "app_caches|system|category_app_caches|macOS ~/Library/Caches immediate children (filtered)"
  "temp|system|category_temp|User-owned temp files older than 7 days"
  "dev_dotcaches|system|category_dev_dotcaches|Dev dotfolder caches (~/.cache, ~/.m2, etc.)"
  "user_logs|system|category_user_logs|App and crash logs (~/Library/Logs)"
  "quicklook|system|category_quicklook_cache|QuickLook thumbnail cache"
  "fonts|system|category_font_cache|User font cache"
  "music|system|category_apple_music_stream_cache|Apple Music stream cache"
  "mail_downloads|system|category_mail_downloads|Mail Downloads"
  "maps_tiles|system|category_apple_maps_tiles|Apple Maps tile cache"
  "diagnostic_reports|system|category_diagnostic_reports|macOS diagnostic & crash reports"
  "intelligence_platform|system|category_intelligence_platform|Apple Intelligence platform cache"
  "wallpaper|system|category_wallpaper_aerials|Wallpaper aerial videos and thumbnails"
  "software_update|system|category_macos_software_update|macOS Software Update cache"
  "timemachine|system|category_tm_local_snapshots|Time Machine local snapshots"
  "macos_installers|system|category_macos_installers|Stale macOS installers (/Applications)"
  "ios_backups|userdata|category_ios_backups|iOS device backups (double-prompted)"
  "trash|system|category_trash|macOS Trash (~/.Trash)"
  # Version audit & maintenance
  "tool_versions|audit|check_tool_versions|Audit npm, yarn, pnpm tool versions"
  "npm_globals|audit|check_outdated_globals|Audit outdated global npm packages"
  "system_maintenance|system|category_system_maintenance|Free inactive RAM (purge) & rebuild Spotlight (sudo)"
)

# Group | description. Every group used above needs a row here.
typeset -a CATEGORY_GROUPS=(
  "node|All Node/JS package manager caches (npm, yarn, pnpm, bun, deno)"
  "python|Python package and toolchain caches (pip, uv, poetry, pre-commit)"
  "xcode|All Xcode, iOS Simulator, and developer caches"
  "mobile|Android, Gradle, CocoaPods, and Expo caches"
  "dev|Language & build tools (Rust, Go, Swift, C++, Bazel, JetBrains)"
  "containers|Docker, OrbStack, Colima, Lima, Podman VM disks & caches"
  "browsers|Browser & Electron desktop app caches"
  "ai|Ollama, Hugging Face, PyTorch, Claude Code caches"
  "apps|Desktop application caches (Figma, Steam, Adobe)"
  "media|Media application caches (Adobe)"
  "system|macOS app caches, temp, logs, updates, snapshots, trash"
  "userdata|User personal data (iOS backups)"
  "audit|Tool version checks and outdated global packages"
)

list_categories() {
  local row
  local -a col
  cat <<EOF
mac-cleaner — Available Categories and Groups

Usage with --only / --skip:
  ./mac-cleaner.sh --only <key|group,...>
  ./mac-cleaner.sh --skip <key|group,...>

Key                   Group        Description
────────────────────  ───────────  ───────────────────────────────────────────────────
EOF
  for row in "${CATEGORIES[@]}"; do
    col=("${(@s:|:)row}")
    printf '%-21s %-12s %s\n' "$col[1]" "$col[2]" "$col[4]"
  done
  printf '\nGroups:\n'
  for row in "${CATEGORY_GROUPS[@]}"; do
    printf '  %-11s %s\n' "${row%%|*}" "${row#*|}"
  done
}

# set_category_filter <--only|--skip> <list> — check the names and store the filter.
# An empty list is an error: "--only $CATS" with CATS unset must not clean everything.
set_category_filter() {
  local flag="$1" list="$2" item
  local -a items=(${(s:,:)list})
  local -a known=("${(@)CATEGORIES%%|*}" "${(@)CATEGORY_GROUPS%%|*}")
  if (( ${#items} == 0 )); then
    echo "Error: $flag requires a category list" >&2
    exit 2
  fi
  for item in "${items[@]}"; do
    if (( ! ${known[(Ie)$item]} )); then
      echo "Unknown category: $item (see --list)" >&2
      exit 2
    fi
  done
  if [[ "$flag" == --only ]]; then ONLY_CATEGORIES="$list"; else SKIP_CATEGORIES="$list"; fi
}

while (( $# > 0 )); do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --yes|-y)  ASSUME_YES=1 ;;
    --prepare-for-pnpm) PREPARE_PNPM=1 ;;
    --include-volumes) INCLUDE_VOLUMES=1 ;;
    --scan)    SCAN_ONLY=1 ;;
    --list)    LIST_CATEGORIES=1 ;;
    --only|--skip)
      (( $# > 1 )) || { echo "Error: $1 requires a category list" >&2; exit 2; }
      set_category_filter "$1" "$2"
      shift
      ;;
    --only=*|--skip=*) set_category_filter "${1%%=*}" "${1#*=}" ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown flag: $1" >&2; usage; exit 2 ;;
  esac
  shift
done

if (( LIST_CATEGORIES )); then
  list_categories
  exit 0
fi

# ── helpers ──────────────────────────────────────────────

log() {
  # log <EVENT> <key=value>...
  local event="$1" ts=""; shift
  strftime -s ts '%Y-%m-%dT%H:%M:%S%z' "$EPOCHSECONDS"
  { printf '%s  %-7s run=%s %s\n' "$ts" "$event" "$RUN_ID" "$*" >> "$LOG_FILE" } 2>/dev/null && return 0
  # A full disk is a reason to clean, not to stop.
  (( LOG_FAILED )) || printf '  %sWARNING:%s cannot write to %s, going on without a log\n' \
    "$C_YELLOW" "$C_RESET" "$LOG_FILE" >&2
  LOG_FAILED=1
}

have() { command -v "$1" >/dev/null 2>&1; }

human_size() {
  # human_size <bytes>
  local b=$1
  if   (( b >= 1073741824 )); then printf '%.2f GB' "$(( b * 1.0 / 1073741824 ))"
  elif (( b >= 1048576 ));    then printf '%.2f MB' "$(( b * 1.0 / 1048576 ))"
  elif (( b >= 1024 ));       then printf '%.2f KB' "$(( b * 1.0 / 1024 ))"
  else                              printf '%d B'    "$b"
  fi
}

# du_safe <path>... — set REPLY to the total size of the paths in bytes. Missing
# paths count as 0. Sizes are cached until something is deleted. The result is in
# REPLY and not on stdout because a $(...) subshell would lose the cache.
du_safe() {
  local p="" out=""
  local -i total=0 i=0
  local -a todo=() lines=()
  for p in "$@"; do
    [[ -e "$p" && -z "${DU_CACHE[$p]:-}" ]] && todo+=("$p")
  done
  if (( ${#todo} > 1 )); then
    # One du for all paths prints one line per path, in order. Any other number
    # of lines (a newline in a name, a path that vanished) is measured one by one.
    lines=("${(@f)$(/usr/bin/du -sk -- "${todo[@]}" 2>/dev/null)}") || true
    if (( ${#lines} == ${#todo} )); then
      for (( i = 1; i <= ${#todo}; i++ )); do
        out="${lines[i]%%[^0-9]*}"
        DU_CACHE[${todo[i]}]=$(( ${out:-0} * 1024 ))
      done
    fi
  fi
  for p in "$@"; do
    [[ -e "$p" ]] || continue
    if [[ -z "${DU_CACHE[$p]:-}" ]]; then
      out="$(/usr/bin/du -sk -- "$p" 2>/dev/null)" || true
      out="${out%%[^0-9]*}"
      DU_CACHE[$p]=$(( ${out:-0} * 1024 ))
    fi
    total+=${DU_CACHE[$p]}
  done
  REPLY=$total
}

# is_file_locked <path> — returns 0 if another process currently holds an flock
# on <path>, 1 if unlocked, missing, or uncheckable.
is_file_locked() {
  setopt local_options no_err_exit
  local p="$1"   # not "path": zsh ties that name to PATH
  [[ -f "$p" ]] || return 1
  if [[ -x /usr/bin/perl ]]; then
    /usr/bin/perl -MFcntl=:flock -e '
      open my $fh, "<", $ARGV[0] or exit 1;
      exit(flock($fh, LOCK_EX | LOCK_NB) ? 1 : 0);
    ' "$p" 2>/dev/null
    return $?
  fi
  if have python3; then
    python3 -c '
import fcntl, sys
try:
    f = open(sys.argv[1], "rb")
except OSError:
    sys.exit(1)
try:
    fcntl.flock(f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    sys.exit(1)
except BlockingIOError:
    sys.exit(0)
' "$p" 2>/dev/null
    return $?
  fi
  return 1
}

confirm() {
  # confirm "<prompt>" — returns 0 if yes, 1 if no (safe on EOF)
  local prompt="$1"
  if (( ASSUME_YES )); then
    printf '  %s [y/N] %sy (auto)%s\n' "$prompt" "$C_DIM" "$C_RESET"
    return 0
  fi
  printf '  %s [y/N] ' "$prompt"
  local ans=""
  read -r ans || ans=""
  [[ "$ans" == "y" || "$ans" == "Y" ]]
}

confirm_explicit() {
  # confirm_explicit "<prompt>" — like confirm, but --yes does NOT auto-accept.
  # Used for sudo and global package upgrades; declines on EOF.
  local prompt="$1"
  printf '  %s [y/N] ' "$prompt"
  local ans=""
  read -r ans || ans=""
  [[ "$ans" == "y" || "$ans" == "Y" ]]
}

run_cmd() {
  # run_cmd <desc> <cmd...>  — respects DRY_RUN, returns cmd's rc
  # Commands use "zsh -f": without it every one of them would load ~/.zshenv.
  # local_options restores the caller's errexit state on return. A bare
  # `set -e` here would re-arm errexit inside run_cat's `set +e` region, and
  # the next failing call would then abort the whole run.
  setopt local_options no_err_exit
  local desc="$1"; shift
  if (( DRY_RUN )); then
    # A command that is a function of this script means nothing to the reader.
    (( ${+functions[$1]} )) && set -- "$desc"
    printf '  %s[dry-run]%s %s\n' "$C_DIM" "$C_RESET" "$*"
    return 0
  fi
  "$@"
  local rc=$?
  # Real deletion commands may invalidate cached sizes
  DU_CACHE=()
  return $rc
}

free_disk_bytes() {
  # Free space on the disk that holds HOME. Unlike the sum of file sizes, it is not
  # misled by APFS clones and snapshots, which share disk space.
  local kb
  kb="$(df -k "$HOME" 2>/dev/null | /usr/bin/awk 'NR == 2 { print $4 }')" || true
  [[ "$kb" == <-> ]] || kb=0
  echo $(( kb * 1024 ))
}

section() {
  printf '\n%s── %s %s%s\n' "$C_BOLD" "$1" "$(printf -- '─%.0s' {1..30})" "$C_RESET"
}

is_category_enabled() {
  # is_category_enabled <key> <groups> — apply --prepare-for-pnpm, --only, --skip
  local -a names=("$1" ${(s:,:)2})
  local -a only=(${(s:,:)ONLY_CATEGORIES}) skip=(${(s:,:)SKIP_CATEGORIES})
  if (( PREPARE_PNPM )); then only=(npm_nvm npm_brew npm yarn); fi
  # ${a:*b} keeps the elements of a that are also in b.
  local -a wanted=(${names:*only}) unwanted=(${names:*skip})
  (( ${#only} == 0 || ${#wanted} > 0 )) && (( ${#unwanted} == 0 ))
}

run_cat() {
  local key="$1" groups="$2" fn="$3"
  is_category_enabled "$key" "$groups" || return 0
  set +e
  "$fn"
  local rc=$?
  set -e
  if (( rc != 0 )); then
    printf '  %sERROR:%s category %s failed with code %d (continuing)\n' "$C_RED" "$C_RESET" "$key" "$rc"
    log ERROR "category=$key rc=$rc"
  fi
  return 0
}

# ── shared category steps ────────────────────────────────
#
# show size → ask → delete → measure → log. Every category goes through these
# helpers, including the ones with their own flow. <log_cat> is what follows
# "category=" in the log, so it may carry more fields ("app_builds kind=files").

scan_row() {
  # scan_row <label> <log_cat> <bytes> [upper] — one line of --scan. "upper": the
  # tool decides what goes, so the size is only a limit and stays out of the total.
  # So does a category that a running app blocks (SCAN_BLOCKED_BY).
  local label="$1" logcat="$2" bytes="$3" bound="${4:-}"
  (( bytes > 0 )) || return 0
  printf '  %-36s %s%10s%s%s\n' "$label" "$C_YELLOW" "${bound:+≤ }$(human_size "$bytes")" "$C_RESET" \
    "${SCAN_BLOCKED_BY:+  $SCAN_BLOCKED_BY is running, not in the total}"
  if [[ -n "$SCAN_BLOCKED_BY" ]]; then
    log SCAN "category=$logcat bytes=$bytes blocked=app_running"
    return 0
  elif [[ -n "$bound" ]]; then
    SCAN_UPPER=$(( SCAN_UPPER + bytes ))
  else
    SCAN_TOTAL=$(( SCAN_TOTAL + bytes ))
  fi
  SCAN_COUNT=$(( SCAN_COUNT + 1 ))
  log SCAN "category=$logcat bytes=$bytes${bound:+ bound=upper}"
}

runs() {
  # runs <-x|-f> <pattern> — true if such a process runs (-x: exact name, -f: command
  # line). -a: without it pgrep leaves out the processes that it was started from, such
  # as Claude Code or the editor whose terminal runs this script.
  pgrep "-a${1#-}" "$2" >/dev/null 2>&1
}

skip_if_running() {
  # skip_if_running <name> <log_cat> <app> <-x|-f> <pattern> — true (and logged) if
  # the app runs. --scan only reads, so it goes on and marks the row instead.
  local name="$1" logcat="$2" app="$3"; shift 3
  runs "$@" || return 1
  if (( SCAN_ONLY )); then
    SCAN_BLOCKED_BY="$app"
    return 1
  fi
  section "$name"
  printf '  %s%s is running. Close it and re-run.%s\n' "$C_YELLOW" "$app" "$C_RESET"
  log SKIP "category=$logcat reason=app_running app=${app// /}"
}

app_pattern() {
  # app_pattern <app name> — pgrep -f pattern for an app in /Applications or ~/Applications
  echo "^(/Applications|/Users/[^/]+/Applications)/$1[.]app/Contents/MacOS/"
}

offer() {
  # offer <log_cat> <bytes> [prompt] [upper] — show the size and ask. Fails (and
  # logs why) when there is nothing to clean or the user declines.
  local logcat="$1" bytes="$2" prompt="${3:-Clean this?}" bound="${4:-}"
  printf '  Size: %s%s%s%s\n' "${bound:+up to }" "$C_YELLOW" "$(human_size "$bytes")" "$C_RESET"
  if (( bytes == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=$logcat reason=empty"
    return 1
  fi
  confirm "$prompt" && return 0
  log DECLINE "category=$logcat size_bytes=$bytes"
  return 1
}

finish_cleanup() {
  # finish_cleanup <log_cat> <rc> <bytes before> <bytes after> [upper] [path]...
  # Report the result and add it to the totals. A failed cleanup is ERROR, never
  # CLEAN, but the bytes it did free still count toward TOTAL_FREED (not
  # CATEGORIES_CLEANED). In a dry run, paths that an earlier step already counted
  # are not counted again: a real run would find them empty.
  local logcat="$1" rc="$2" before="$3" after="$4" bound="${5:-}"
  shift $(( $# < 5 ? $# : 5 ))
  if (( DRY_RUN )); then
    local p
    local -i fresh=$before
    for p in "$@"; do
      if [[ -n "${DRY_PATHS[$p]:-}" ]]; then
        du_safe "$p"
        fresh=$(( fresh - REPLY ))
      fi
      DRY_PATHS[$p]=1
    done
    log DRYRUN "category=$logcat size_bytes=$before${bound:+ bound=upper}"
    if (( before == 0 )); then
      printf '  → dry run: the size is not known in advance\n'
    elif (( fresh <= 0 )); then
      printf '  → dry run: %s, already counted in an earlier step\n' "$(human_size "$before")"
    elif [[ -n "$bound" ]]; then
      DRY_UPPER=$(( DRY_UPPER + fresh ))
      printf '  → dry run: would free a part of %s\n' "$(human_size "$fresh")"
    else
      DRY_TOTAL=$(( DRY_TOTAL + fresh ))
      DRY_COUNT=$(( DRY_COUNT + 1 ))
      printf '  → dry run: would free up to %s\n' "$(human_size "$fresh")"
    fi
    return 0
  fi

  local freed=$(( before > after ? before - after : 0 ))
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  if (( rc != 0 )); then
    local partial=""
    (( freed > 0 )) && partial=", partially freed $(human_size "$freed")"
    printf '  %sERROR%s cleanup returned rc=%d%s (continuing)\n' "$C_RED" "$C_RESET" "$rc" "$partial"
    log ERROR "category=$logcat rc=$rc${partial:+ partial=true freed_bytes=$freed}"
    return 0
  fi
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=$logcat freed_bytes=$freed"
}

count_as_one_category() {
  # count_as_one_category <CATEGORIES_CLEANED before> <DRY_COUNT before> — for a
  # category that called finish_cleanup several times (one per browser, app, ...).
  if (( CATEGORIES_CLEANED > $1 )); then CATEGORIES_CLEANED=$(( $1 + 1 )); fi
  if (( DRY_COUNT > $2 )); then DRY_COUNT=$(( $2 + 1 )); fi
}

# The standard category.
# Usage: run_category <name> <description> <path-for-sizing or "-"> <cleanup-fn> [tool] [upper]
#   "-"    nothing to measure, the tool decides
#   tool   command the cleanup needs; without it the category is skipped, not offered
#   upper  the tool keeps part of what is measured (see scan_row)
run_category() {
  local name="$1" desc="$2" size_path="$3" cleanup_fn="$4" tool="${5:-}" bound="${6:-}"
  _run_category "$name" "$name" "$desc" "$cleanup_fn" "$tool" "$bound" "$size_path"
}

# The same for several paths: sum their size, prompt once, delete each.
# Every path must be a literal/hardcoded absolute path (safety rule 1).
# Usage: run_paths_category <name> <log_cat> <desc> <path>...
run_paths_category() {
  local name="$1" logcat="$2" desc="$3"; shift 3
  _run_category "$name" "$logcat" "$desc" _delete_paths "" "" "$@"
}

_delete_paths() {
  local p rc=0
  for p in "$@"; do
    [[ -e "$p" ]] || continue
    run_cmd "rm -rf ${p/#$HOME/~}" /bin/rm -rf -- "$p" || rc=$?
  done
  return $rc
}

# Usage: _run_category <name> <log_cat> <desc> <cleanup-fn> <tool> <upper> <path>...
# The cleanup function gets the paths as arguments. It may set CLEANUP_SKIPPED=1
# after logging the reason itself.
_run_category() {
  local name="$1" logcat="$2" desc="$3" cleanup_fn="$4" tool="$5" bound="$6"; shift 6
  local before=0 rc=0 sized=1
  if [[ "${1:-}" == "-" ]]; then sized=0; shift; fi

  if ! typeset -f "$cleanup_fn" >/dev/null; then
    echo "  internal error: cleanup fn '$cleanup_fn' not defined" >&2
    return 1
  fi

  if [[ -n "$tool" ]] && ! have "$tool"; then
    if (( ! SCAN_ONLY )); then
      section "$name"
      printf '  %s%s not installed, skipping%s\n' "$C_DIM" "$tool" "$C_RESET"
    fi
    log SKIP "category=$logcat reason=tool_not_installed"
    return 0
  fi

  if (( SCAN_ONLY )); then
    du_safe "$@"
    scan_row "$name" "$logcat" "$REPLY" "$bound"
    return 0
  fi

  section "$name"
  printf '  %s\n' "$desc"
  if (( sized )); then
    du_safe "$@"
    before=$REPLY
    offer "$logcat" "$before" "" "$bound" || return 0
  elif ! confirm "Clean this?"; then
    log DECLINE "category=$logcat size_bytes=0"
    return 0
  fi

  CLEANUP_SKIPPED=0
  "$cleanup_fn" "$@" || rc=$?
  (( CLEANUP_SKIPPED )) && return 0
  du_safe "$@"
  finish_cleanup "$logcat" "$rc" "$before" "$REPLY" "$bound" "$@"
}

# ── cleanup functions: package managers ──────────────────

cleanup_npm_cache() {
  run_cmd "npm cache clean --force" npm cache clean --force
}

cleanup_yarn_cache() {
  local v
  v="$(yarn --version 2>/dev/null || echo 0)"
  if [[ "${v%%.*}" == "1" ]]; then
    run_cmd "yarn cache clean" yarn cache clean
  else
    run_cmd "yarn cache clean --all" yarn cache clean --all
  fi
}

cleanup_pnpm_store() {
  # v3 legacy store: pnpm 5-8 stored at ~/Library/pnpm/store/v3.
  # pnpm 9+ migrated to v10/v11; v3 is permanently unreachable.
  # Guard rail: if v3 dir exists and is NOT the active store, offer to delete it.
  local v3="$HOME/Library/pnpm/store/v3" rc=0
  if [[ -d "$v3" ]]; then
    local active=""
    if have pnpm; then
      active="$(pnpm store path 2>/dev/null || true)"
    fi
    if [[ "$active" != "$v3" ]]; then
      local v3_size
      du_safe "$v3"
      v3_size=$REPLY
      if (( v3_size > 0 )); then
        printf '  %spnpm legacy v3 store found (orphaned by pnpm 9+):%s %s\n' \
          "$C_YELLOW" "$C_RESET" "$(human_size "$v3_size")"
        if confirm "  Remove orphaned pnpm v3 store?"; then
          local v3_rc=0
          _delete_paths "$v3" || v3_rc=$?
          if (( v3_rc )); then
            log ERROR "category=pnpm_store action=remove_v3_orphan rc=$v3_rc"
            rc=$v3_rc
          elif (( ! DRY_RUN )); then
            du_safe "$v3"
            log CLEAN "category=pnpm_store action=remove_v3_orphan freed_bytes=$(( v3_size - REPLY ))"
          fi
        else
          log DECLINE "category=pnpm_store action=remove_v3_orphan size_bytes=$v3_size"
        fi
      fi
    fi
  fi
  have pnpm || { log SKIP "category=pnpm_store reason=tool_not_installed"; return $rc; }
  run_cmd "pnpm store prune" pnpm store prune || rc=$?
  return $rc
}

cleanup_bun_cache() {
  # `bun pm cache rm` refuses to run unless cwd has a package.json (bun 1.x),
  # so it fails with rc=1 from an arbitrary directory. The cache path is fixed
  # and hardcoded, so remove it directly.
  if [[ -d "$HOME/.bun/install/cache" ]]; then
    run_cmd "rm -rf ~/.bun/install/cache" zsh -fc 'rm -rf "$HOME/.bun/install/cache"'
  fi
}

cleanup_deno_cache() {
  if have deno; then
    run_cmd "deno clean" deno clean
  elif [[ -d "$HOME/Library/Caches/deno" ]]; then
    run_cmd "rm -rf ~/Library/Caches/deno" zsh -fc 'rm -rf "$HOME/Library/Caches/deno"'
  fi
}

cleanup_brew() {
  local rc=0
  # Without --prune=all brew keeps the downloads of every installed package.
  run_cmd "brew cleanup -s --prune=all" brew cleanup -s --prune=all || rc=$?
  run_cmd "brew autoremove" brew autoremove || rc=$?
  return $rc
}

cleanup_npm_yarn_all_nvm() {
  # Each nvm-installed Node ships its own npm (and optionally yarn) with
  # potentially a different `cache` setting via per-version .npmrc.
  # Invoke each version's binaries so custom cache paths also get purged.
  local rc=0
  local nvm_dir="${NVM_DIR:-$HOME/.nvm}"
  local versions_dir="$nvm_dir/versions/node"
  local vpath vname vbin yarn_v
  for vpath in "$versions_dir"/*; do
    [[ -d "$vpath" ]] || continue
    vname="${vpath:t}"
    vbin="$vpath/bin"
    if [[ -x "$vbin/npm" ]]; then
      run_cmd "($vname) npm cache clean --force" "$vbin/npm" cache clean --force || rc=$?
    fi
    if [[ -x "$vbin/yarn" ]]; then
      yarn_v="$("$vbin/yarn" --version 2>/dev/null || echo 0)"
      if [[ "${yarn_v%%.*}" == "1" ]]; then
        run_cmd "($vname) yarn cache clean" "$vbin/yarn" cache clean || rc=$?
      else
        run_cmd "($vname) yarn cache clean --all" "$vbin/yarn" cache clean --all || rc=$?
      fi
    fi
  done
  return $rc
}

# Wrappers that call run_category with the right sizing path.
category_npm_cache() {
  # Only _cacache: "npm cache clean" keeps the rest of ~/.npm (_npx, _logs).
  run_category "npm cache" "npm package download & tarball cache" \
    "$HOME/.npm/_cacache" cleanup_npm_cache npm
}

category_yarn_cache() {
  local p="$HOME/Library/Caches/Yarn"
  run_category "yarn cache" "yarn (classic) global cache" "$p" cleanup_yarn_cache yarn
}

category_pnpm_store() {
  local p="$HOME/Library/pnpm/store" tool=pnpm
  [[ -d "$p" ]] || p="$HOME/.pnpm-store"
  # The orphaned v3 store can be removed even without pnpm.
  [[ -d "$HOME/Library/pnpm/store/v3" ]] && tool=""
  # Upper bound: "store prune" keeps every package that a project still uses.
  run_category "pnpm store" "pnpm content-addressable store; only packages no project uses are removed" \
    "$p" cleanup_pnpm_store "$tool" upper
}

category_bun_cache() {
  local p="$HOME/.bun/install/cache"
  run_category "Bun cache" "Bun package manager download & install cache" "$p" cleanup_bun_cache
}

category_deno_cache() {
  local p="$HOME/Library/Caches/deno"
  run_category "Deno cache" "Deno module, npm, and compiler cache" "$p" cleanup_deno_cache
}

category_brew() {
  local p="-" out="" bytes=0
  if have brew; then
    p="$(brew --cache 2>/dev/null)" || p="-"
    if (( SCAN_ONLY )); then
      # brew also counts the old versions outside its cache, so ask brew. The answer
      # takes seconds: fine next to the other scans, too slow for a prompt.
      if out="$(HOMEBREW_NO_AUTO_UPDATE=1 brew cleanup -s --prune=all -n 2>/dev/null)"; then
        if [[ "$out" =~ 'free approximately ([0-9.]+) ?([KMGT]?)B' ]]; then
          case "${match[2]}" in
            K) bytes=1024 ;; M) bytes=1048576 ;; G) bytes=1073741824 ;; T) bytes=1099511627776 ;; *) bytes=1 ;;
          esac
          printf -v bytes '%.0f' $(( match[1] * bytes ))
        fi
        scan_row "Homebrew" "Homebrew" "$bytes"
        return 0
      fi
    fi
  fi
  run_category "Homebrew" "old versions, downloads, autoremove unused" "${p:--}" cleanup_brew brew upper
}

category_npm_yarn_all_nvm() {
  if (( SCAN_ONLY )); then
    return 0
  fi
  local nvm_dir="${NVM_DIR:-$HOME/.nvm}"
  local versions_dir="$nvm_dir/versions/node"
  section "npm/yarn (all nvm Node versions)"
  if [[ ! -d "$versions_dir" ]]; then
    printf '  %snvm not found at %s, skipping%s\n' "$C_DIM" "$nvm_dir" "$C_RESET"
    log SKIP "category=npm_yarn_all_nvm reason=nvm_not_installed"
    return 0
  fi
  local count=0 vpath
  for vpath in "$versions_dir"/*; do
    [[ -d "$vpath" ]] && count=$(( count + 1 ))
  done
  if (( count == 0 )); then
    printf '  %sno Node versions installed under nvm, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=npm_yarn_all_nvm reason=no_versions"
    return 0
  fi
  printf '  Found %d nvm Node version(s); invokes each bundled npm/yarn.\n' "$count"
  printf '  Catches per-version .npmrc cache overrides the default categories miss.\n'

  # Shared default cache paths, sized to report freed bytes. Custom caches still
  # get "cache clean", but are not summed here.
  local before rc=0
  local -a shared=("$HOME/.npm/_cacache" "$HOME/Library/Caches/Yarn")
  du_safe "${shared[@]}"
  before=$REPLY
  printf '  Size (shared caches): %s%s%s\n' "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
  if ! confirm "Clean across all $count nvm version(s)?"; then
    log DECLINE "category=npm_yarn_all_nvm size_bytes=$before"
    return 0
  fi
  cleanup_npm_yarn_all_nvm || rc=$?
  du_safe "${shared[@]}"
  finish_cleanup "npm_yarn_all_nvm versions=$count" "$rc" "$before" "$REPLY" "" "${shared[@]}"
}

cleanup_npm_yarn_all_brew() {
  # Each brew-installed Node formula ships its own npm; corepack-shimmed yarn
  # may also live under that prefix's bin. Per-formula .npmrc may set a custom
  # cache path, so invoke each binary explicitly.
  local rc=0
  have brew || return 0
  local formulas formula prefix vbin yarn_v
  formulas="$(brew list --formula 2>/dev/null | grep -E '^node(@[0-9.]+)?$' || true)"
  [[ -n "$formulas" ]] || return 0
  while IFS= read -r formula; do
    [[ -n "$formula" ]] || continue
    prefix="$(brew --prefix "$formula" 2>/dev/null)"
    [[ -n "$prefix" && -d "$prefix" ]] || continue
    vbin="$prefix/bin"
    if [[ -x "$vbin/npm" ]]; then
      run_cmd "($formula) npm cache clean --force" "$vbin/npm" cache clean --force || rc=$?
    fi
    if [[ -x "$vbin/yarn" ]]; then
      yarn_v="$("$vbin/yarn" --version 2>/dev/null || echo 0)"
      if [[ "${yarn_v%%.*}" == "1" ]]; then
        run_cmd "($formula) yarn cache clean" "$vbin/yarn" cache clean || rc=$?
      else
        run_cmd "($formula) yarn cache clean --all" "$vbin/yarn" cache clean --all || rc=$?
      fi
    fi
  done <<< "$formulas"
  return $rc
}

category_npm_yarn_all_brew() {
  if (( SCAN_ONLY )); then
    return 0
  fi
  section "npm/yarn (all brew Node formulas)"
  if ! have brew; then
    printf '  %sbrew not installed, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=npm_yarn_all_brew reason=tool_not_installed"
    return 0
  fi
  local formulas
  formulas="$(brew list --formula 2>/dev/null | grep -E '^node(@[0-9.]+)?$' || true)"
  if [[ -z "$formulas" ]]; then
    printf '  %sno brew Node formulas installed, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=npm_yarn_all_brew reason=no_versions"
    return 0
  fi
  local count
  count="$(printf '%s\n' "$formulas" | wc -l | tr -d ' ')"
  printf '  Found %d brew Node formula(s); invokes each bundled npm/yarn.\n' "$count"
  printf '  Catches per-formula .npmrc cache overrides the default categories miss.\n'

  # Shared default cache paths, sized to report freed bytes. Custom caches still
  # get "cache clean", but are not summed here.
  local before rc=0
  local -a shared=("$HOME/.npm/_cacache" "$HOME/Library/Caches/Yarn")
  du_safe "${shared[@]}"
  before=$REPLY
  printf '  Size (shared caches): %s%s%s\n' "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
  if ! confirm "Clean across all $count brew Node formula(s)?"; then
    log DECLINE "category=npm_yarn_all_brew size_bytes=$before"
    return 0
  fi
  cleanup_npm_yarn_all_brew || rc=$?
  du_safe "${shared[@]}"
  finish_cleanup "npm_yarn_all_brew formulas=$count" "$rc" "$before" "$REPLY" "" "${shared[@]}"
}

# ── cleanup functions: Xcode & iOS ───────────────────────

cleanup_xcode_derived() {
  run_cmd "rm -rf ~/Library/Developer/Xcode/DerivedData/*" \
    zsh -fc 'rm -rf "$HOME/Library/Developer/Xcode/DerivedData/"*(DN)'
}

cleanup_xcode_archives() {
  run_cmd "rm -rf ~/Library/Developer/Xcode/Archives/*" \
    zsh -fc 'rm -rf "$HOME/Library/Developer/Xcode/Archives/"*(DN)'
}

cleanup_ios_sim() {
  run_cmd "xcrun simctl delete unavailable" xcrun simctl delete unavailable
}

cleanup_cocoapods() {
  run_cmd "rm -rf ~/Library/Caches/CocoaPods" \
    zsh -fc 'rm -rf "$HOME/Library/Caches/CocoaPods"'
}

category_xcode_derived() {
  run_category "Xcode DerivedData" "build intermediates, regenerated on next build" \
    "$HOME/Library/Developer/Xcode/DerivedData" cleanup_xcode_derived
}

# Archives needs a bespoke wrapper (double-prompt), not run_category.
category_xcode_archives() {
  local name="Xcode Archives"
  local p="$HOME/Library/Developer/Xcode/Archives"
  local before rc=0
  du_safe "$p"
  before=$REPLY
  if (( SCAN_ONLY )); then
    scan_row "$name" xcode_archives "$before"
    return 0
  fi

  section "$name"
  printf '  %sWARNING: archives are your App Store submission records.%s\n' "$C_RED" "$C_RESET"
  printf '  Location: %s\n' "$p"
  offer xcode_archives "$before" "Delete Xcode Archives?" || return 0

  # Second prompt: require the literal string DELETE even under --yes.
  printf '  %sType DELETE (all caps) to confirm:%s ' "$C_RED" "$C_RESET"
  local confirm_text=""
  read -r confirm_text || confirm_text=""
  if [[ "$confirm_text" != "DELETE" ]]; then
    printf '  aborted (did not type DELETE)\n'
    log DECLINE "category=xcode_archives stage=double_prompt"
    return 0
  fi

  cleanup_xcode_archives || rc=$?
  du_safe "$p"
  finish_cleanup xcode_archives "$rc" "$before" "$REPLY"
}

category_ios_sim() {
  # No meaningful size metric here — xcrun decides what to delete.
  run_category "iOS Simulators" "unavailable simulator devices (runtimes you uninstalled)" \
    "-" cleanup_ios_sim xcrun
}

category_cocoapods() {
  run_category "CocoaPods cache" "downloaded pod specs & sources" \
    "$HOME/Library/Caches/CocoaPods" cleanup_cocoapods
}

# ── cleanup functions: JVM / Android / JS tooling / misc ─

cleanup_gradle() {
  # Gradle daemon & Kotlin LSP hold file locks in ~/.gradle/caches; rm -rf
  # bails on the first locked file, leaving the cache half-deleted with the
  # metadata journal out of sync with jars-9/transforms-*. That is the shape
  # of "Android builds mysteriously fail after cleanup". Stop daemons first.
  if have gradle; then
    run_cmd "gradle --stop" gradle --stop || true
  else
    run_cmd "pkill -f GradleDaemon|KotlinCompileDaemon (best-effort)" \
      zsh -fc 'pkill -f "GradleDaemon|KotlinCompileDaemon" 2>/dev/null; true'
  fi

  local rc=0
  run_cmd "rm -rf ~/.gradle/caches" \
    zsh -fc 'rm -rf "$HOME/.gradle/caches"' || rc=$?

  if (( rc != 0 )); then
    printf '  %sWARNING:%s Gradle cache partially deleted — an IDE or daemon held file locks.\n' "$C_RED" "$C_RESET"
    printf '           Android builds will fail until this completes. Close Android Studio,\n'
    printf '           then re-run: %sgradle --stop && rm -rf ~/.gradle/caches%s\n' "$C_BOLD" "$C_RESET"
    log WARN "category=gradle partial_delete=true"
  fi
  return $rc
}

cleanup_android_build() {
  run_cmd "rm -rf ~/.android/build-cache" \
    zsh -fc 'rm -rf "$HOME/.android/build-cache"'
}

cleanup_expo_metro() {
  # ~/.expo is user-level state; some of it is caches, some is auth.
  # Safer: wipe the cache subdir only, not the whole ~/.expo.
  local rc=0
  run_cmd "rm -rf ~/.expo/cache" \
    zsh -fc 'rm -rf "$HOME/.expo/cache"' || rc=$?
  run_cmd "rm -rf /tmp/metro-*"      zsh -fc 'rm -rf /tmp/metro-*(N)' || rc=$?
  run_cmd "rm -rf /tmp/haste-map-*"  zsh -fc 'rm -rf /tmp/haste-map-*(N)' || rc=$?
  run_cmd "rm -rf /tmp/react-*"      zsh -fc 'rm -rf /tmp/react-*(N)' || rc=$?
  return $rc
}

cleanup_pip_cache() {
  if have pip3; then
    run_cmd "pip3 cache purge" pip3 cache purge
  else
    run_cmd "pip cache purge"  pip cache purge
  fi
}

cleanup_trash() {
  run_cmd "rm -rf ~/.Trash/*" \
    zsh -fc 'rm -rf "$HOME/.Trash/"*(DN)'
}

category_gradle() {
  run_category "Gradle caches" "~/.gradle/caches (regenerated on next build)" \
    "$HOME/.gradle/caches" cleanup_gradle
}

category_android_build() {
  run_category "Android build cache" "~/.android/build-cache" \
    "$HOME/.android/build-cache" cleanup_android_build
}

category_expo_metro() {
  local before rc=0
  local -a targets=("$HOME/.expo/cache" /tmp/metro-* /tmp/haste-map-* /tmp/react-*)
  du_safe "${targets[@]}"
  before=$REPLY
  if (( SCAN_ONLY )); then
    scan_row "Expo / Metro" expo_metro "$before"
    return 0
  fi
  section "Expo / Metro"
  printf '  ~/.expo/cache, /tmp/metro-*, /tmp/haste-map-*, /tmp/react-*\n'
  offer expo_metro "$before" || return 0
  cleanup_expo_metro || rc=$?
  du_safe "${targets[@]}"
  finish_cleanup expo_metro "$rc" "$before" "$REPLY"
}

uv_cache_dir() {
  local dir=""
  if [[ -n "${UV_CACHE_DIR:-}" ]]; then
    dir="$UV_CACHE_DIR"
  elif have uv; then
    dir="$(uv cache dir 2>/dev/null || true)"
  fi
  echo "${dir:-$HOME/.cache/uv}"
}

cleanup_uv_cache() {
  local cache_dir
  cache_dir="$(uv_cache_dir)"
  if is_file_locked "$cache_dir/.lock"; then
    printf '  %suv cache is currently in use by another uv process, skipping%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=uv reason=cache_in_use"
    CLEANUP_SKIPPED=1
    return 0
  fi
  if have uv; then
    run_cmd "uv cache clean" uv cache clean
  elif [[ -d "$HOME/.cache/uv" ]]; then
    run_cmd "rm -rf ~/.cache/uv" zsh -fc 'rm -rf "$HOME/.cache/uv"'
  fi
}

category_uv_cache() {
  local cache_dir
  cache_dir="$(uv_cache_dir)"
  if (( ! SCAN_ONLY )) && is_file_locked "$cache_dir/.lock"; then
    section "uv cache"
    printf '  %suv cache is currently in use by another uv process, skipping%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=uv reason=cache_in_use"
    return 0
  fi
  run_category "uv cache" "uv Python package, wheel, and environment cache" \
    "$cache_dir" cleanup_uv_cache
}

category_pip_cache() {
  local pip=pip3 p=""
  have pip3 || ! have pip || pip=pip
  have "$pip" && p="$("$pip" cache dir 2>/dev/null || true)"
  run_category "pip cache" "$pip cache" "${p:--}" cleanup_pip_cache "$pip"
}

category_trash() {
  run_category "Trash" "~/.Trash" "$HOME/.Trash" cleanup_trash
}

# ── cleanup functions: app caches, temp, dev dotcaches ───

# category_app_caches — deletes immediate children of ~/Library/Caches, except the
# names on the denylist and anything in Google/ other than AndroidStudio* and Chrome.
# One of the six allowed exceptions to the "no dynamic rm -rf" rule (AGENTS.md):
#   - Parent is hardcoded ($HOME/Library/Caches)
#   - Iteration is over immediate children only (no ** recursion)
#   - Every candidate is checked against a hardcoded denylist first
#   - The deletion target is the matched child's resolved absolute path
_android_studio_runs() {
  # _android_studio_runs <path>... — true (and reported) if its caches must stay
  (( $# )) && runs -f "$(app_pattern "Android Studio")" || return 1
  (( SCAN_ONLY )) && return 0
  printf '  %sAndroid Studio is running, keeping its caches. Close it to clear them.%s\n' "$C_YELLOW" "$C_RESET"
  log SKIP "category=app_caches reason=android_studio_running entry=Google/AndroidStudio*"
}

category_app_caches() {
  local CACHES_DIR="$HOME/Library/Caches"

  # Literal names to deny (exact match on child basename)
  local -a DENY_NAMES=(
    askpermissiond
    ccache
    chrome_crashpad_handler
    CloudKit
    "com.anthropic.claudefordesktop"
    "com.apple.Music"
    composer
    deno
    "Claude"
    "Docker Desktop"
    docker-secrets-engine
    dotslash
    eas-cli
    FamilyCircle
    familycircled
    Firefox
    GameKit
    GeoServices
    Homebrew
    io.sentry
    JetBrains
    Mozilla
    node-gyp
    org.swift.swiftpm
    PassKit
    pip
    pnpm
    pypoetry
    SentryCrash
    ssu
    TemporaryItems
    Trae
    "Viber Media S.à r.l"
    Yarn
    com.microsoft.autoupdate.fba
    com.raycast.macos
    com.google.GoogleUpdater
    com.plausiblelabs.crashreporter.data
    com.github.CopilotForXcode
    # Owned by other categories, which have their own prompt, --skip key and
    # pre-delete steps (sccache server stop, bazel shutdown). Spec 2026-05-07
    # § Reconciliation: each cache is governed by exactly one prompt.
    bazel               # category_bazel
    CocoaPods           # category_cocoapods
    go-build            # category_go_caches (default GOCACHE)
    Mozilla.sccache     # category_sccache
  )

  # What may be deleted is decided once, here: the size shown, the deletion and the
  # measurement afterwards all use the same list. Only folders count: top-level
  # files in ~/Library/Caches (profile pictures, INSTALLATION marker, etc.) are user
  # content or app state.
  local child name before rc=0
  local -a targets=() denied=() studio=()
  for child in "$CACHES_DIR"/*(N/); do
    name="${child:t}"
    if [[ "$name" == Google ]]; then
      studio=("$child"/AndroidStudio*(N))
      # Browser HTTP cache, no IDE-lock concern.
      [[ -e "$child/Chrome" ]] && targets+=("$child/Chrome")
    elif (( ${DENY_NAMES[(Ie)$name]} )) || [[ "$name" == com.apple.* || "$name" == *.ShipIt ]]; then
      denied+=("$name")
    elif (( SCAN_ONLY )) && [[ "$name" == lima ]] && have limactl && is_category_enabled containers containers; then
      :   # --scan: the containers category already counts it
    else
      targets+=("$child")
    fi
  done

  if (( ! SCAN_ONLY )); then
    section "macOS app caches"
    printf '  ~/Library/Caches — immediate children (denylist-filtered)\n'
  fi
  _android_studio_runs "${studio[@]}" && studio=()
  du_safe "${targets[@]}" "${studio[@]}"
  before=$REPLY
  if (( SCAN_ONLY )); then
    scan_row "macOS app caches" app_caches "$before"
    return 0
  fi
  offer app_caches "$before" || return 0

  for name in "${denied[@]}"; do
    log SKIP "category=app_caches reason=denylist entry=${(V)name}"
  done
  # Android Studio may have started while the prompt was waiting.
  if _android_studio_runs "${studio[@]}"; then
    studio=()
    du_safe "${targets[@]}"
    before=$REPLY
  fi
  targets+=("${studio[@]}")
  _delete_paths "${targets[@]}" || rc=$?
  du_safe "${targets[@]}"
  finish_cleanup app_caches "$rc" "$before" "$REPLY" "" "${targets[@]}"
}

# _temp_targets <parent> — put into "reply" the entries of a temp folder that may be
# deleted: owned by the user and older than 7 days. Sizing and deletion share this
# filter, so the size shown is what gets deleted. An old folder is kept if anything
# in it is newer (a virtualenv in use), is a socket or a pipe (programs talk through
# it), or cannot be deleted (locked, marked undeletable by macOS, a read-only folder,
# another user's folder).
_temp_targets() {
  local parent="$1" me
  local -a old=()
  me="$(id -un)"
  reply=()
  old=("${(@0)$(find "$parent" -mindepth 1 -maxdepth 1 -user "$me" -mtime +7 -print0 2>/dev/null)}")
  # expo_metro has its own prompt for its caches in /tmp.
  old=("${(@)old:#(|/private/tmp/(metro|haste-map|react)-*)}")
  # There can be thousands of entries: one find checks 500 of them at a time.
  while (( ${#old} )); do
    _temp_filter "$parent" "$me" "${(@)old[1,500]}"
    old=("${(@)old[501,-1]}")
  done
}

_temp_filter() {
  # _temp_filter <parent> <user> <entry>... — add the entries nobody needs to "reply"
  local parent="$1" me="$2" out hit entry; shift 2
  local -a busy=()
  local -i half=$(( $# / 2 ))
  if out="$(_temp_busy "$me" "$@")"; then
    for hit in "${(@0)out}"; do
      [[ -n "$hit" ]] || continue
      entry="${hit#$parent/}"
      busy+=("$parent/${entry%%/*}")
    done
    reply+=("${(@)@:|busy}")
  elif (( half )); then
    # Something could not be read: halve the list until only that entry is left.
    _temp_filter "$parent" "$me" "${(@)@[1,half]}"
    _temp_filter "$parent" "$me" "${(@)@[half+1,-1]}"
  fi
}
# _temp_busy <user> <entry>... — print the files that make an entry stay, NUL-separated
_temp_busy() {
  local me="$1"; shift
  /usr/bin/find "$@" \( -type d \( ! -user "$me" -o ! -perm -700 \) -prune -print0 \) \
    -o \( \( -type s -o -type p -o ! -mtime +7 -o -flags +uchg,schg,uappnd,sappnd,sunlnk \) -print0 \) 2>/dev/null
}

_temp_delete() {
  # _temp_delete <parent> — delete what _temp_targets finds right now
  local rc=0
  local -a reply=()
  _temp_targets "$1"
  while (( ${#reply} )); do
    /bin/rm -rf -- "${(@)reply[1,500]}" || rc=$?
    reply=("${(@)reply[501,-1]}")
  done
  return $rc
}
_temp_size() {
  # _temp_size <parent>... — set REPLY to the bytes that _temp_delete would free
  local parent
  local -i bytes=0
  local -a reply=()
  for parent in "$@"; do
    _temp_targets "$parent"
    while (( ${#reply} )); do
      du_safe "${(@)reply[1,500]}"
      bytes+=$REPLY
      reply=("${(@)reply[501,-1]}")
    done
  done
  REPLY=$bytes
}
category_temp() {
  # Symlinks resolved: /tmp is /private/tmp on macOS.
  local tmp_dir="/tmp" user_tmp="${TMPDIR:-}" parent before rc=0
  tmp_dir="${tmp_dir:A}"
  local -a parents=("$tmp_dir")
  if [[ -n "$user_tmp" ]]; then
    user_tmp="${user_tmp:A}"
    case "$user_tmp" in
      "$tmp_dir") ;;
      /private/var/folders/*|"$tmp_dir"/*) parents+=("$user_tmp") ;;
      *) log SKIP "category=temp reason=unexpected_tmpdir entry=${(V)user_tmp}" ;;
    esac
  fi

  _temp_size "${parents[@]}"
  before=$REPLY
  if (( SCAN_ONLY )); then
    scan_row "Temp directories" temp "$before"
    return 0
  fi

  section "Temp directories"
  printf '  /tmp and $TMPDIR — your entries older than 7 days; locked ones and ones in use are kept\n'
  offer temp "$before" || return 0
  for parent in "${parents[@]}"; do
    run_cmd "find $parent (user-owned, older than 7 days, not locked or in use) -exec rm -rf {} +" \
      _temp_delete "$parent" || rc=$?
  done
  if (( DRY_RUN )); then REPLY=0; else _temp_size "${parents[@]}"; fi
  finish_cleanup temp "$rc" "$before" "$REPLY"
}

category_dev_dotcaches() {
  # Hardcoded list of known-safe cache subpaths under $HOME.
  # Each entry is a full subpath; no globbing of $HOME.
  local -a DEV_DOTCACHE_PATHS=(
    "$HOME/.cache/puppeteer"
    "$HOME/.cache/chrome-devtools-mcp"
    "$HOME/.cache/node"
    "$HOME/.cache/prisma"
    "$HOME/.cache/mesa_shader_cache"
    "$HOME/.cache/pkg"
    "$HOME/.cache/vscode-ripgrep"
    "$HOME/.cache/gitstatus"
    "$HOME/.cache/tooling"
    "$HOME/.cache/zed"
    "$HOME/.cache/github-copilot"
    "$HOME/.cache/phpactor"
    "$HOME/.bundle/cache"
    "$HOME/.gem/specs"
    "$HOME/.gluestack/cache"
    "$HOME/.javacpp/cache"
    "$HOME/.lldb/module_cache"
    "$HOME/.m2/repository"
    "$HOME/.openjfx/cache"
    "$HOME/.pub-cache/hosted"
    "$HOME/.skiko"
    "$HOME/.yarn/berry/cache"
    "$HOME/.hawtjni"
    "$HOME/.android/cache"
    "$HOME/.expo/android-apk-cache"
    "$HOME/.expo/ios-simulator-app-cache"
    "$HOME/.net/Updates"
    "$HOME/.nuget/packages"
    "$HOME/.ivy2/cache"
    "$HOME/.sbt/boot"
    "$HOME/.gradle/wrapper/dists"
    "$HOME/.gradle/daemon"
    "$HOME/.terraform.d/plugin-cache"
    "$HOME/.cache/zig"
  )

  local total p rel rc=0
  du_safe "${DEV_DOTCACHE_PATHS[@]}"
  total=$REPLY
  if (( SCAN_ONLY )); then
    scan_row "Dev dotfolder caches" dev_dotcaches "$total"
    return 0
  fi

  section "Dev dotfolder caches"
  printf '  Hardcoded cache subpaths under ~/ (m2, pub, nuget, sbt, terraform, zig, etc.)\n'
  offer dev_dotcaches "$total" || return 0

  for p in "${DEV_DOTCACHE_PATHS[@]}"; do
    rel="${p/#$HOME/~}"
    if [[ ! -e "$p" ]]; then
      log SKIP "category=dev_dotcaches reason=missing entry=$rel"
      continue
    fi
    run_cmd "rm -rf $rel" /bin/rm -rf -- "$p" || rc=$?
  done

  du_safe "${DEV_DOTCACHE_PATHS[@]}"
  finish_cleanup dev_dotcaches "$rc" "$total" "$REPLY"
}

# ── cleanup functions: System Data categories ───────────
#
# These categories target buckets macOS reports as "System Data"
# (System Settings → General → Storage). Spec:
#   docs/superpowers/specs/2026-05-10-system-data-categories-design.md
#
# Convention: GUI apps the user interacts with (Xcode, Music, Mail,
# browsers) → skip-if-running. Background daemons (sccache, Bazel,
# Docker engine) → stop-then-clean inside the cleanup_* function.

# ── Xcode-family additions ──

cleanup_coresimulator_caches() {
  if have xcrun; then
    run_cmd "xcrun simctl shutdown all (best-effort)" xcrun simctl shutdown all || true
  fi
  run_cmd "rm -rf ~/Library/Developer/CoreSimulator/Caches/*" \
    zsh -fc 'rm -rf "$HOME/Library/Developer/CoreSimulator/Caches/"*(DN)'
}
category_coresimulator_caches() {
  skip_if_running "CoreSimulator caches" coresimulator_caches Simulator -x Simulator && return 0
  run_category "CoreSimulator caches" \
    "iOS Simulator dyld closures, regenerated on next sim boot" \
    "$HOME/Library/Developer/CoreSimulator/Caches" cleanup_coresimulator_caches
}

cleanup_coresimulator_logs() {
  run_cmd "rm -rf ~/Library/Logs/CoreSimulator/*" \
    zsh -fc 'rm -rf "$HOME/Library/Logs/CoreSimulator/"*(DN)'
}
category_coresimulator_logs() {
  skip_if_running "CoreSimulator logs" coresimulator_logs Simulator -x Simulator && return 0
  run_category "CoreSimulator logs" \
    "iOS Simulator runtime and crash logs (~/Library/Logs/CoreSimulator)" \
    "$HOME/Library/Logs/CoreSimulator" cleanup_coresimulator_logs
}

cleanup_xctest_xcpg_devices() {
  local rc=0
  run_cmd "rm -rf ~/Library/Developer/XCTestDevices/*" \
    zsh -fc 'rm -rf "$HOME/Library/Developer/XCTestDevices/"*(DN)' || rc=$?
  run_cmd "rm -rf ~/Library/Developer/XCPGDevices/*" \
    zsh -fc 'rm -rf "$HOME/Library/Developer/XCPGDevices/"*(DN)' || rc=$?
  return $rc
}
category_xctest_xcpg_devices() {
  local name="Xcode test/playground devices"
  skip_if_running "$name" xctest_xcpg_devices Xcode -x Xcode && return 0
  _run_category "$name" xctest_xcpg_devices \
    "~/Library/Developer/{XCTestDevices,XCPGDevices} — recreated on next test/preview run
  These are mostly APFS clones that share disk space: the real gain can be far below the size." \
    cleanup_xctest_xcpg_devices "" "" \
    "$HOME/Library/Developer/XCTestDevices" "$HOME/Library/Developer/XCPGDevices"
}

cleanup_xcode_dt_cache() {
  run_cmd "rm -rf ~/Library/Caches/com.apple.dt.Xcode/*" \
    zsh -fc 'rm -rf "$HOME/Library/Caches/com.apple.dt.Xcode/"*(DN)'
}
category_xcode_dt_cache() {
  skip_if_running "Xcode app cache" xcode_dt_cache Xcode -x Xcode && return 0
  run_category "Xcode app cache" \
    "~/Library/Caches/com.apple.dt.Xcode (separate from DerivedData)" \
    "$HOME/Library/Caches/com.apple.dt.Xcode" cleanup_xcode_dt_cache
}

cleanup_xcode_device_logs() {
  run_cmd "rm -rf ~/Library/Developer/Xcode/DeviceLogs/*" \
    zsh -fc 'rm -rf "$HOME/Library/Developer/Xcode/DeviceLogs/"*(DN)'
}
category_xcode_device_logs() {
  run_category "Xcode iOS device logs" \
    "historical crash logs from attached devices, re-collected on next attach" \
    "$HOME/Library/Developer/Xcode/DeviceLogs" cleanup_xcode_device_logs
}

# ── Language-toolchain additions ──

cleanup_swiftpm() {
  if have swift; then
    run_cmd "swift package purge-cache" swift package purge-cache
  else
    run_cmd "rm -rf ~/Library/Caches/org.swift.swiftpm" \
      zsh -fc 'rm -rf "$HOME/Library/Caches/org.swift.swiftpm"'
  fi
}
category_swiftpm() {
  run_category "SwiftPM cache" "~/Library/Caches/org.swift.swiftpm" \
    "$HOME/Library/Caches/org.swift.swiftpm" cleanup_swiftpm
}

cleanup_clangd_index() {
  run_cmd "rm -rf ~/.cache/clangd" \
    zsh -fc 'rm -rf "$HOME/.cache/clangd"'
}
category_clangd_index() {
  run_category "clangd index" "~/.cache/clangd, re-indexed on next open" \
    "$HOME/.cache/clangd" cleanup_clangd_index
}

cleanup_ccache() {
  run_cmd "ccache --clear" ccache --clear
}
category_ccache() {
  run_category "ccache" "compiler cache, refilled on miss" \
    "$HOME/Library/Caches/ccache" cleanup_ccache ccache
}

category_cargo_registry() {
  run_paths_category "Cargo registry" cargo_registry \
    "~/.cargo/registry/{cache,src} — re-downloaded on next build" \
    "$HOME/.cargo/registry/cache" "$HOME/.cargo/registry/src"
}

cleanup_go_caches() {
  local rc=0
  run_cmd "go clean -modcache" go clean -modcache || rc=$?
  run_cmd "go clean -cache"    go clean -cache || rc=$?
  return $rc
}
category_go_caches() {
  local key dir
  local -a dirs=()
  if have go; then
    for key in GOMODCACHE GOCACHE; do
      dir="$(go env "$key" 2>/dev/null || true)"
      if [[ -z "$dir" ]]; then
        if (( ! SCAN_ONLY )); then
          section "Go caches"
          printf '  %sgo env %s returned empty, skipping%s\n' "$C_YELLOW" "$key" "$C_RESET"
        fi
        log SKIP "category=go_caches reason=tool_error key=$key"
        return 0
      fi
      dirs+=("$dir")
    done
  fi
  local where="${(j:, :)dirs}"
  _run_category "Go caches" go_caches "module and build cache: ${where//$HOME/~}" \
    cleanup_go_caches go "" "${dirs[@]}"
}

cleanup_composer() {
  run_cmd "composer clear-cache" composer clear-cache
}
category_composer() {
  run_category "Composer cache" "PHP Composer package cache" \
    "$HOME/Library/Caches/composer" cleanup_composer composer
}

cleanup_sccache() {
  run_cmd "sccache --stop-server (best-effort)" sccache --stop-server || true
  run_cmd "rm -rf ~/Library/Caches/Mozilla.sccache" \
    zsh -fc 'rm -rf "$HOME/Library/Caches/Mozilla.sccache"'
}
category_sccache() {
  run_category "sccache" "Mozilla sccache disk cache (server stopped first)" \
    "$HOME/Library/Caches/Mozilla.sccache" cleanup_sccache sccache
}

cleanup_bazel() {
  local rc=0
  run_cmd "bazel shutdown (best-effort)" bazel shutdown || true
  _delete_paths "$@" || rc=$?
  if (( rc )); then
    printf '  %sWARNING:%s Bazel cache partially deleted — daemon or IDE held file locks.\n' "$C_RED" "$C_RESET"
    printf '           Close your IDE, then re-run: %sbazel shutdown && rm -rf %s%s\n' "$C_BOLD" "$1" "$C_RESET"
    log WARN "category=bazel partial_delete=true"
  fi
  return $rc
}
category_bazel() {
  # USER comes from the environment: a "/" in it must not lead the rm elsewhere.
  local user="${USER:-}"
  [[ -n "$user" && "$user" != */* ]] || user="$(id -un)"
  local system="/private/var/tmp/_bazel_$user"
  _run_category "Bazel cache" bazel "$system and ~/Library/Caches/bazel" \
    cleanup_bazel bazel "" "$system" "$HOME/Library/Caches/bazel"
}

# ── Container VMs (Tier 2 umbrella) ──
#
# NEVER rm a VM disk image file — corrupts the VM. Always use the tool's CLI.
# --include-volumes flag (off by default) gates Docker/Podman volume pruning.

_VM_PRUNED=0  # set by _vm_cleanup_one: 1 only when the prune was confirmed and succeeded
_vm_cleanup_one() {
  # _vm_cleanup_one <tool-name> <disk-image-path> <upper or ""> <prune-cmd...>
  # "upper": the prune frees only a part of the disk image.
  local tool="$1" disk="$2" bound="$3"; shift 3
  local before rc=0
  _VM_PRUNED=0
  du_safe "$disk"
  before=$REPLY
  if (( SCAN_ONLY )); then
    scan_row "Container VM: $tool" "container_vms tool=$tool" "$before" "$bound"
    return 0
  fi
  # The image of an engine may have been moved: "not found" is not "empty".
  if (( before == 0 )) && [[ -e "$disk" || -z "$bound" ]]; then
    printf '  %s%s: already empty, skipping%s\n' "$C_DIM" "$tool" "$C_RESET"
    log SKIP "category=container_vms tool=$tool reason=empty"
    return 0
  fi
  if (( before )); then
    printf '  %s%s%s — disk: %s, image size: %s%s%s%s\n' "$C_BOLD" "$tool" "$C_RESET" "$disk" \
      "$C_YELLOW" "$(human_size "$before")" "$C_RESET" "${bound:+ (only a part of it is freed)}"
  else
    printf '  %s%s%s — disk image not found at %s, size unknown\n' "$C_BOLD" "$tool" "$C_RESET" "$disk"
  fi
  if ! confirm "Prune $tool?"; then
    log DECLINE "category=container_vms tool=$tool size_bytes=$before"
    return 0
  fi
  run_cmd "$tool prune: $*" "$@" || rc=$?
  (( rc == 0 )) && _VM_PRUNED=1
  du_safe "$disk"
  finish_cleanup "container_vms tool=$tool" "$rc" "$before" "$REPLY" "$bound" "$disk"
}

category_container_vms() {
  if (( ! SCAN_ONLY )); then
    section "Container VM disk images"
    printf '  Docker / OrbStack / Colima / Lima / Podman — uses each tool'\''s prune command.\n'
    if (( INCLUDE_VOLUMES )); then
      printf '  %s--include-volumes ON: Docker/Podman will also prune named volumes.%s\n' \
        "$C_RED" "$C_RESET"
    else
      printf '  %s(volumes preserved; pass --include-volumes to also prune them)%s\n' \
        "$C_DIM" "$C_RESET"
    fi
  fi
  local any=0 cleaned=$CATEGORIES_CLEANED dry=$DRY_COUNT

  if have docker && docker info >/dev/null 2>&1; then
    any=1
    if (( INCLUDE_VOLUMES )); then
      _vm_cleanup_one docker \
        "$HOME/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw" upper \
        docker system prune -a -f --volumes
    else
      _vm_cleanup_one docker \
        "$HOME/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw" upper \
        docker system prune -a -f
    fi
    # Reclaim helper container actually shrinks Docker.raw on host.
    # Only after a confirmed, successful prune — never in --scan or on decline.
    if (( ! SCAN_ONLY && _VM_PRUNED )); then
      run_cmd "docker reclaim-space helper" \
        docker run --rm --privileged --pid=host docker/desktop-reclaim-space || true
    fi
  elif have docker; then
    any=1
    (( SCAN_ONLY )) || printf '  %sDocker is not running, skipping it%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=container_vms tool=docker reason=engine_not_running"
  else
    log SKIP "category=container_vms tool=docker reason=tool_not_installed"
  fi

  if have orb && have docker; then
    any=1
    # By name: the current docker context may belong to another engine.
    _vm_cleanup_one orbstack "$HOME/.orbstack/data/data.img" upper \
      docker --context orbstack builder prune -a -f
  else
    log SKIP "category=container_vms tool=orbstack reason=tool_not_installed"
  fi

  if have colima; then
    any=1
    _vm_cleanup_one colima "$HOME/.colima/_lima/colima/diffdisk" upper \
      colima prune
    # fstrim inside the VM releases blocks; restart needed for full reclaim.
    # Only after a confirmed, successful prune, like the Docker helper above.
    if (( ! SCAN_ONLY && _VM_PRUNED )); then
      run_cmd "colima ssh fstrim" colima ssh -- sudo fstrim -a || true
      printf '  %s(restart Colima with `colima stop && colima start` for full reclaim)%s\n' \
        "$C_DIM" "$C_RESET"
    fi
    # Colima downloaded rootfs/ISO image cache
    du_safe "$HOME/.colima/_cache"
    local col_sz=$REPLY col_rc=0
    if (( SCAN_ONLY )); then
      scan_row "Colima download cache" "container_vms tool=colima_cache" "$col_sz"
    elif (( col_sz > 0 )); then
      if confirm "Clean Colima download cache (~/.colima/_cache, $(human_size "$col_sz"))?"; then
        run_cmd "rm -rf ~/.colima/_cache/*" zsh -fc 'rm -rf "$HOME/.colima/_cache/"*(DN)' || col_rc=$?
        du_safe "$HOME/.colima/_cache"
        finish_cleanup "container_vms tool=colima_cache" "$col_rc" "$col_sz" "$REPLY"
      else
        log DECLINE "category=container_vms tool=colima_cache size_bytes=$col_sz"
      fi
    fi
  else
    log SKIP "category=container_vms tool=colima reason=tool_not_installed"
  fi

  if have limactl; then
    any=1
    _vm_cleanup_one lima "$HOME/Library/Caches/lima" "" limactl prune
  else
    log SKIP "category=container_vms tool=lima reason=tool_not_installed"
  fi

  if have podman; then
    any=1
    local podman_disk=""
    local cand
    for cand in "$HOME/.local/share/containers/podman/machine/applehv"/*-arm64.raw(N) \
                "$HOME/.local/share/containers/podman/machine/applehv"/*.raw(N); do
      [[ -e "$cand" ]] && { podman_disk="$cand"; break; }
    done
    [[ -z "$podman_disk" ]] && podman_disk="$HOME/.local/share/containers/podman"
    if (( INCLUDE_VOLUMES )); then
      _vm_cleanup_one podman "$podman_disk" upper podman system prune -a -f --volumes
    else
      _vm_cleanup_one podman "$podman_disk" upper podman system prune -a -f
    fi
  else
    log SKIP "category=container_vms tool=podman reason=tool_not_installed"
  fi

  if (( ! SCAN_ONLY && any == 0 )); then
    printf '  %sno container tools installed, skipping%s\n' "$C_DIM" "$C_RESET"
  fi
  count_as_one_category "$cleaned" "$dry"
}

# ── Browser caches (Tier 2) ──
#
# Per-browser hardcoded top-level + literal-allowlist profile glob + hardcoded
# leaf cache subpaths. Cookies, history, login data, and other site storage
# are explicitly NOT touched. Skip-if-running per browser to avoid disk_cache
# index corruption.

_browser_clean() {
  # _browser_clean <slug> <scan label> <display> <process> <data dir> <cache path>...
  # <process> is a pattern for the command line, or "=name" for an exact process name.
  local slug="$1" label="$2" display="$3" process="$4" base="$5"; shift 5
  local -a probe=(-f "$process")
  [[ "$process" == "="* ]] && probe=(-x "${process#=}")
  local logcat="browser_caches browser=$slug" before rc=0
  if [[ ! -d "$base" ]]; then
    log SKIP "category=$logcat reason=tool_not_installed"
    return 0
  fi
  SCAN_BLOCKED_BY=""
  if runs "${probe[@]}"; then
    if (( ! SCAN_ONLY )); then
      printf '  %s%s is running, skipping its caches.%s\n' "$C_YELLOW" "$display" "$C_RESET"
      log SKIP "category=$logcat reason=app_running"
      return 0
    fi
    SCAN_BLOCKED_BY="$display"
  fi
  du_safe "$@"
  before=$REPLY
  if (( before == 0 )); then
    log SKIP "category=$logcat reason=empty"
    return 0
  fi
  if (( SCAN_ONLY )); then
    scan_row "$label: $display" "$logcat" "$before"
    return 0
  fi
  printf '  %s%s%s — size: %s%s%s\n' "$C_BOLD" "$display" "$C_RESET" \
    "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
  if ! confirm "Clean $display caches?"; then
    log DECLINE "category=$logcat size_bytes=$before"
    return 0
  fi
  _delete_paths "$@" || rc=$?
  du_safe "$@"
  finish_cleanup "$logcat" "$rc" "$before" "$REPLY"
}

_browser_clean_chromium() {
  # _browser_clean_chromium <slug> <app name> <user-data-dir>
  local slug="$1" app="$2" udir="$3" prof leaf
  local -a targets=()
  for prof in "$udir"/Default(N/) "$udir"/Profile\ *(N/); do
    for leaf in "Cache/Cache_Data" "Code Cache" "GPUCache" "Service Worker/CacheStorage" \
                "Service Worker/ScriptCache" "DawnGraphiteCache" "DawnWebGPUCache"; do
      targets+=("$prof/$leaf")
    done
  done
  # Top-level (not per-profile) shader caches — Chromium gpu/graphite/skia.
  for leaf in "GrShaderCache" "GraphiteDawnCache" "ShaderCache"; do
    targets+=("$udir/$leaf")
  done
  _browser_clean "$slug" "Browser" "$app" "$(app_pattern "$app")" "$udir" "${targets[@]}"
}

_browser_clean_safari() {
  # Only the contents: the folder itself belongs to Safari's sandbox container.
  local cdir="$HOME/Library/Containers/com.apple.Safari/Data/Library/Caches/com.apple.Safari"
  _browser_clean safari "Browser" "Safari" "=Safari" "$cdir" "$cdir"/*(DN)
}

_browser_clean_firefox() {
  local root="$HOME/Library/Caches/Firefox/Profiles" prof process
  local -a targets=()
  for prof in "$root"/*.default-release(N/) "$root"/*.default(N/) "$root"/*.dev-edition-default(N/); do
    targets+=("$prof/cache2" "$prof/startupCache")
  done
  process="$(app_pattern Firefox)"
  # Every edition (Developer Edition, Nightly) runs as "firefox".
  runs -x firefox && process="=firefox"
  _browser_clean firefox "Browser" "Firefox" "$process" "$root" "${targets[@]}"
}

# Desktop apps built on Chromium (Electron): the same cache folder names under one
# base directory per app. Hardcoded base × hardcoded leaves.
_browser_clean_electron() {
  # _browser_clean_electron <slug> <display> <pgrep pattern> <base>
  local slug="$1" display="$2" pattern="$3" base="$4"
  local -a leaves=(
    "Cache"
    "Code Cache"
    "GPUCache"
    "Service Worker"
    "DawnGraphiteCache"
    "DawnWebGPUCache"
  )
  # Slack never had CachedData in its list.
  [[ "$slug" == slack ]] || leaves+=("CachedData")
  case "$slug" in
    vscode|vscode_insiders|cursor|windsurf|devin|devin_next)
      # Downloaded extension archives; installed extensions live elsewhere.
      leaves+=("CachedExtensionVSIXs")
      ;;
  esac
  case "$slug" in
    devin|devin_next)
      # Holds the state of web apps and conversations in these editors.
      leaves=("${(@)leaves:#Service Worker}")
      ;;
  esac
  _browser_clean "$slug" "App cache" "$display" "$pattern" "$base" "${(@)leaves/#/$base/}"
}

category_browser_caches() {
  if (( ! SCAN_ONLY )); then
    section "Browser & Electron-app caches"
    printf '  Safari, Chrome, Arc, Edge, Brave, Firefox, Slack,\n'
    printf '  VS Code, VS Code Insiders, Cursor, Windsurf, Devin, Devin - Next, Discord, Teams, Notion.\n'
    printf '  Caches only: cookies, history, logins, IndexedDB, and user data are NOT touched.\n'
  fi
  local support="$HOME/Library/Application Support"
  local cleaned=$CATEGORIES_CLEANED dry=$DRY_COUNT
  _browser_clean_safari
  _browser_clean_chromium chrome "Google Chrome" "$support/Google/Chrome"
  _browser_clean_chromium arc "Arc" "$support/Arc/User Data"
  _browser_clean_chromium edge "Microsoft Edge" "$support/Microsoft Edge"
  _browser_clean_chromium brave "Brave Browser" "$support/BraveSoftware/Brave-Browser"
  _browser_clean_firefox
  # Slack 5.x keeps its Chromium caches in its sandbox container.
  _browser_clean_electron slack "Slack" "$(app_pattern "Slack")" \
    "$HOME/Library/Containers/com.tinyspeck.slackmacgap/Data/Library/Application Support/Slack"
  _browser_clean_electron vscode "VS Code" "$(app_pattern "Visual Studio Code")" "$support/Code"
  _browser_clean_electron vscode_insiders "VS Code Insiders" \
    "$(app_pattern "Visual Studio Code - Insiders")" "$support/Code - Insiders"
  _browser_clean_electron cursor "Cursor" "$(app_pattern "Cursor")" "$support/Cursor"
  _browser_clean_electron windsurf "Windsurf" "$(app_pattern "Windsurf")" "$support/Windsurf"
  # For Devin its helper processes count too, not only the main one.
  _browser_clean_electron devin "Devin" "${$(app_pattern "Devin")%MacOS/}" "$support/Devin"
  _browser_clean_electron devin_next "Devin - Next" "${$(app_pattern "Devin - Next")%MacOS/}" "$support/Devin - Next"
  _browser_clean_electron discord "Discord" "$(app_pattern "Discord")" "$support/discord"
  _browser_clean_electron teams "Microsoft Teams" "$(app_pattern "Microsoft Teams")" "$support/Microsoft/Teams"
  _browser_clean_electron notion "Notion" "$(app_pattern "Notion")" "$support/Notion"
  count_as_one_category "$cleaned" "$dry"
}

# ── User-app additions ──

cleanup_apple_music_stream_cache() {
  run_cmd "rm -rf ~/Library/Caches/com.apple.Music/*" \
    zsh -fc 'rm -rf "$HOME/Library/Caches/com.apple.Music/"*(DN)'
}
category_apple_music_stream_cache() {
  skip_if_running "Apple Music stream cache" apple_music_stream_cache Music -x Music && return 0
  run_category "Apple Music stream cache" \
    "~/Library/Caches/com.apple.Music — does NOT contain downloaded songs" \
    "$HOME/Library/Caches/com.apple.Music" cleanup_apple_music_stream_cache
}

cleanup_mail_downloads() {
  run_cmd "rm -rf <Mail Downloads>/*" \
    zsh -fc 'rm -rf "$HOME/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/"*(DN)'
}
category_mail_downloads() {
  skip_if_running "Mail Downloads" mail_downloads Mail -x Mail && return 0
  run_category "Mail Downloads" \
    "extracted attachment copies; originals stay in mailbox .emlx files" \
    "$HOME/Library/Containers/com.apple.mail/Data/Library/Mail Downloads" cleanup_mail_downloads
}

cleanup_diagnostic_reports() {
  local rc=0
  run_cmd "rm -rf ~/Library/Logs/DiagnosticReports/Retired" \
    zsh -fc 'rm -rf "$HOME/Library/Logs/DiagnosticReports/Retired"' || rc=$?
  run_cmd "rm -f ~/Library/Logs/DiagnosticReports/*.ips ~/Library/Logs/DiagnosticReports/*.diag" \
    zsh -fc 'rm -f "$HOME/Library/Logs/DiagnosticReports/"*.ips(N) "$HOME/Library/Logs/DiagnosticReports/"*.diag(N)' || rc=$?
  if _can_clean_system_reports; then
    run_cmd "rm -rf /Library/Logs/DiagnosticReports/Retired" \
      zsh -fc 'rm -rf /Library/Logs/DiagnosticReports/Retired' || rc=$?
    run_cmd "rm -f /Library/Logs/DiagnosticReports/*.ips /Library/Logs/DiagnosticReports/*.diag" \
      zsh -fc 'rm -f /Library/Logs/DiagnosticReports/*.ips(N) /Library/Logs/DiagnosticReports/*.diag(N)' || rc=$?
  else
    log SKIP "category=diagnostic_reports reason=insufficient_perms group=_analyticsusers path=/Library/Logs/DiagnosticReports"
  fi
  return $rc
}
_can_clean_system_reports() { [[ " $(id -Gn) " == *" _analyticsusers "* ]]; }

category_diagnostic_reports() {
  # The same files that cleanup_diagnostic_reports deletes.
  local dir="$HOME/Library/Logs/DiagnosticReports" system="/Library/Logs/DiagnosticReports"
  local -a targets=("$dir"/Retired(N) "$dir"/*.(ips|diag)(N))
  if _can_clean_system_reports; then
    targets+=("$system"/Retired(N) "$system"/*.(ips|diag)(N))
  fi
  _run_category "Diagnostic reports" diagnostic_reports \
    "~/Library/Logs/DiagnosticReports + /Library/Logs/DiagnosticReports (.ips/.diag files)" \
    cleanup_diagnostic_reports "" "" "${targets[@]}"
}

# ── IDE log accumulation (G3, spec 2026-05-10-gaps) ──
#
# Android Studio creates a per-version log dir under ~/Library/Logs/Google/
# at every minor version and never prunes old ones. JetBrains companion
# path is included for completeness (auto-cleanup-180-day policy can
# fail when products are uninstalled before next-version upgrade).


category_android_studio_logs() {
  local name="Android Studio + JetBrains IDE logs"
  skip_if_running "$name" android_studio_logs "Android Studio" -f "$(app_pattern "Android Studio")" && return 0
  run_paths_category "$name" android_studio_logs \
    "~/Library/Logs/Google + ~/Library/Logs/JetBrains (all IDE versions); recreated on next IDE launch" \
    "$HOME/Library/Logs/Google" "$HOME/Library/Logs/JetBrains"
}

# ── Apple Intelligence + on-device ML (G1, spec 2026-05-10-gaps) ──

cleanup_intelligence_platform() {
  run_cmd "pkill -x intelligenceplatformd (best-effort)" \
    zsh -fc 'pkill -x intelligenceplatformd 2>/dev/null; true'
  run_cmd "rm -rf ~/Library/IntelligencePlatform/*" \
    zsh -fc 'rm -rf "$HOME/Library/IntelligencePlatform/"*(DN)'
}

category_intelligence_platform() {
  run_category "Apple Intelligence platform cache" \
    "knowledge graph + per-locale inference artifacts; daemon rebuilds within hours" \
    "$HOME/Library/IntelligencePlatform" cleanup_intelligence_platform
}

# ── Wallpaper aerials (G2, spec 2026-05-10-gaps) ──
#
# Two hardcoded subdirs under a hardcoded parent. Manifest is preserved
# (the re-download index). User-photo wallpaper cache (Path C in the spec)
# is permanently excluded — it contains user iPhone photos with EXIF.

category_wallpaper_aerials() {
  local name="Wallpaper aerials (videos + thumbnails)"
  local aerials="$HOME/Library/Application Support/com.apple.wallpaper/aerials"
  if (( ! SCAN_ONLY )) && runs -x ScreenSaverEngine; then
    section "$name"
    printf '  %sScreensaver is running, skipping (file handles in use).%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=wallpaper_aerials reason=screensaver_running"
    return 0
  fi
  run_paths_category "$name" wallpaper_aerials \
    "~/Library/Application Support/com.apple.wallpaper/aerials/{videos,thumbnails}
  Re-downloads on next screensaver activation (needs internet). The manifest index is kept." \
    "$aerials/videos" "$aerials/thumbnails"
}

# ── System-state additions (Tier 2) ──

category_tm_local_snapshots() {
  local count=0
  if have tmutil; then
    count="$(tmutil listlocalsnapshots / 2>/dev/null | grep -c '^com.apple.TimeMachine' || true)"
  fi
  if (( SCAN_ONLY )); then
    if (( count > 0 )); then
      printf '  %-36s %s%10s%s\n' "Time Machine ($count snapshots)" "$C_YELLOW" "APFS delta" "$C_RESET"
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=tm_local_snapshots count=$count"
    fi
    return 0
  fi
  section "Time Machine local snapshots"
  if ! have tmutil; then
    printf '  %stmutil not found, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=tm_local_snapshots reason=tool_not_installed"
    return 0
  fi
  if (( count == 0 )); then
    printf '  %sno local snapshots, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=tm_local_snapshots reason=empty count=0"
    return 0
  fi
  printf '  Found %s%d%s Time Machine local snapshot(s).\n' \
    "$C_YELLOW" "$count" "$C_RESET"
  printf '  %sThis removes the local 24h restore window.%s\n' "$C_RED" "$C_RESET"
  printf '  Network/external Time Machine backups are NOT affected.\n'
  if ! confirm "Thin all local snapshots?"; then
    log DECLINE "category=tm_local_snapshots count=$count"
    return 0
  fi
  run_cmd "tmutil stopbackup (best-effort)" tmutil stopbackup || true
  local before after rc=0
  before="$(free_disk_bytes)"
  run_cmd "tmutil thinlocalsnapshots / 999999999999 4" \
    tmutil thinlocalsnapshots / 999999999999 4 || rc=$?
  after="$(free_disk_bytes)"
  # Free space grows, so "after" and "before" swap places. A dry run cannot know the gain.
  (( DRY_RUN )) && after=0 before=0
  finish_cleanup tm_local_snapshots "$rc" "$after" "$before"
}

# ── LLM and additional app caches (spec 2026-05-13) ──

cleanup_jetbrains_caches() {
  run_cmd "rm -rf ~/Library/Caches/JetBrains" \
    zsh -fc 'rm -rf "$HOME/Library/Caches/JetBrains"'
}

category_jetbrains_caches() {
  run_category "JetBrains IDE caches" \
    "~/Library/Caches/JetBrains — IntelliJ, WebStorm, PyCharm, GoLand, RubyMine, etc. (re-indexed on next IDE launch)" \
    "$HOME/Library/Caches/JetBrains" cleanup_jetbrains_caches
}

cleanup_macos_software_update() {
  run_cmd "rm -rf ~/Library/Caches/com.apple.SoftwareUpdate/*" \
    zsh -fc 'rm -rf "$HOME/Library/Caches/com.apple.SoftwareUpdate/"*(DN)'
}

category_macos_software_update() {
  run_category "macOS Software Update cache (per-user)" \
    "~/Library/Caches/com.apple.SoftwareUpdate — leftover update download bundles" \
    "$HOME/Library/Caches/com.apple.SoftwareUpdate" cleanup_macos_software_update
}

cleanup_apple_maps_tiles() {
  local p="$HOME/Library/Containers/com.apple.Maps/Data/Library/Caches/com.apple.Maps/MapTiles"
  run_cmd "rm -rf <Maps>/MapTiles/*" zsh -fc "rm -rf ${(q)p}/*(DN)"
}

category_apple_maps_tiles() {
  local p="$HOME/Library/Containers/com.apple.Maps/Data/Library/Caches/com.apple.Maps/MapTiles"
  run_category "Apple Maps tile cache" \
    "~/Library/Containers/com.apple.Maps/.../MapTiles — refetched on next view" \
    "$p" cleanup_apple_maps_tiles
}

category_python_extras() {
  local -a PATHS=(
    "$HOME/.cache/pre-commit"
    "$HOME/Library/Caches/pypoetry"
    "$HOME/.cache/pypoetry"
  )
  # The pip category owns this cache; without pip only this category can clean it.
  have pip3 || have pip || PATHS+=("$HOME/Library/Caches/pip")
  local total p rel rc=0
  du_safe "${PATHS[@]}"
  total=$REPLY
  if (( SCAN_ONLY )); then
    scan_row "Python toolchain extras" python_extras "$total"
    return 0
  fi
  section "Python toolchain extras"
  printf '  pre-commit hook venvs, Poetry\n'
  offer python_extras "$total" || return 0
  for p in "${PATHS[@]}"; do
    [[ -e "$p" ]] || continue
    rel="${p/#$HOME/~}"
    run_cmd "rm -rf $rel" /bin/rm -rf -- "$p" || rc=$?
  done
  du_safe "${PATHS[@]}"
  finish_cleanup python_extras "$rc" "$total" "$REPLY"
}

_pnpm_tool_running() {
  # "pnpm dlx" (also "pnpx", "pnpm create") runs tools straight from this cache. Look for
  # the tool and for the pnpm that started it: a tool may replace its own command line.
  local pnpm='(^|[/ ])pnpm([.][cm]?js)?'
  runs -f "/Library/Caches/pnpm/|$pnpm( .*)? (dlx|create)( |$)|(^|[/ ])(pnpx|pnx)( |$)"
}

category_node_extras() {
  local pnpm_cache="$HOME/Library/Caches/pnpm"
  local -a PATHS=(
    "$HOME/Library/Caches/node-gyp"
    "$HOME/.npm/_logs"
  )
  local total p rel rc=0
  local busy=1 keep="A tool started by pnpm dlx is running: keeping ~/Library/Caches/pnpm."
  if ! _pnpm_tool_running; then
    PATHS+=("$pnpm_cache")
    busy=0
  fi
  du_safe "${PATHS[@]}"
  total=$REPLY
  if (( SCAN_ONLY )); then
    scan_row "Node toolchain extras" node_extras "$total"
    if (( busy )); then
      du_safe "$pnpm_cache"
      SCAN_BLOCKED_BY="A pnpm dlx tool"
      scan_row "pnpm download cache" "node_extras entry=pnpm" "$REPLY"
      SCAN_BLOCKED_BY=""
    fi
    return 0
  fi
  section "Node toolchain extras"
  local -a shown=("${(@)PATHS/#$HOME/~}")
  printf '  %s\n' "${(j:, :)shown}"
  if (( busy )); then
    printf '  %s\n' "$keep"
    log SKIP "category=node_extras reason=app_running entry=pnpm"
  fi
  offer node_extras "$total" || return 0
  for p in "${PATHS[@]}"; do
    [[ -e "$p" ]] || continue
    # Again: a tool may have started while the prompt waited.
    if [[ "$p" == "$pnpm_cache" ]] && _pnpm_tool_running; then
      printf '  %s\n' "$keep"
      log SKIP "category=node_extras reason=app_running entry=pnpm"
      continue
    fi
    rel="${p/#$HOME/~}"
    run_cmd "rm -rf $rel" /bin/rm -rf -- "$p" || rc=$?
  done
  du_safe "${PATHS[@]}"
  finish_cleanup node_extras "$rc" "$total" "$REPLY"
}

category_claude_cache() {
  local note=""
  local -a paths=(
    "$HOME/.claude/cache"
    "$HOME/.claude/paste-cache"
    "$HOME/.claude/debug"
  )
  # Live Claude Code sessions source ~/.claude/shell-snapshots on every Bash call.
  # The native install runs via ~/.local/bin/claude -> versions/<x.y.z>, so the
  # process name is the version; match "claude" as a path component in argv
  # too, plus the npm build (node .../claude-code/cli.js).
  if runs -x claude || runs -f '(^|/)claude( |$)|claude-code/cli[.]js'; then
    note="
  Claude Code is running: keeping ~/.claude/shell-snapshots, live sessions depend on it."
    log SKIP "category=claude_cache reason=app_running entry=shell-snapshots"
  else
    paths+=("$HOME/.claude/shell-snapshots")
  fi
  run_paths_category "Claude Code caches" "claude_cache" \
    "Claude Code CLI temporary caches, paste cache, and shell snapshots (~/.claude)$note" \
    "${paths[@]}"
}

# AI / LLM model caches. Largest single category by reclaim potential.
# All paths hardcoded. Pinokio scope: cache only — never api/ (installed apps)
# or drive/ (venv disk image). Ollama daemon hint is informational only.
category_llm_caches() {
  local -a LLM_PATHS=(
    "$HOME/.ollama/models"
    "$HOME/.cache/huggingface/hub"
    "$HOME/.cache/huggingface/datasets"
    "$HOME/.cache/huggingface/transformers"
    "$HOME/.cache/torch/hub"
    "$HOME/.cache/torch/kernels"
    "$HOME/.cache/whisper"
    "$HOME/.lmstudio/models"
    # Model files only: GPT4All keeps its chats (*.chat) in the same folder.
    "$HOME/Library/Application Support/nomic.ai/GPT4All/"*.(gguf|bin)(N.)
    "$HOME/pinokio/cache"
  )
  local total p sz rel rc=0
  du_safe "${LLM_PATHS[@]}"
  total=$REPLY
  if (( SCAN_ONLY )); then
    scan_row "AI / LLM model caches" llm_caches "$total"
    return 0
  fi
  section "AI / LLM model caches"
  printf '  Ollama, Hugging Face, PyTorch hub, Whisper, LM Studio, GPT4All, Pinokio cache\n'

  # Size of each folder: these can be huge, users want to see which.
  for p in "${LLM_PATHS[@]}"; do
    du_safe "$p"
    sz=$REPLY
    (( sz == 0 )) && continue
    printf '    %s%-58s%s %s%s%s\n' "$C_DIM" "${p/#$HOME/~}" "$C_RESET" \
      "$C_DIM" "$(human_size "$sz")" "$C_RESET"
  done

  # Ollama daemon hint — informational, no auto-stop (GUI-app posture).
  if [[ -e "$HOME/.ollama/models" ]] && runs -x ollama; then
    printf '  %sNote:%s Ollama daemon is running. Quit Ollama.app or run %slaunchctl stop com.ollama.Ollama%s for a clean delete.\n' \
      "$C_YELLOW" "$C_RESET" "$C_BOLD" "$C_RESET"
  fi

  offer llm_caches "$total" "Clean these LLM caches?" || return 0

  for p in "${LLM_PATHS[@]}"; do
    [[ -e "$p" ]] || continue
    rel="${p/#$HOME/~}"
    run_cmd "rm -rf $rel" /bin/rm -rf -- "$p" || rc=$?
  done

  du_safe "${LLM_PATHS[@]}"
  finish_cleanup llm_caches "$rc" "$total" "$REPLY"
}

category_macos_installers() {
  local -a installers=(/Applications/Install\ macOS\ *.app(N))
  if (( ${#installers} == 0 )); then
    if (( ! SCAN_ONLY )); then
      section "Stale macOS installers"
      printf '  /Applications/Install macOS *.app — 12-15 GB stub installers\n'
      printf '  %snone present, skipping%s\n' "$C_DIM" "$C_RESET"
    fi
    log SKIP "category=macos_installers reason=empty"
    return 0
  fi
  if (( SCAN_ONLY )); then
    du_safe "${installers[@]}"
    scan_row "macOS installers" macos_installers "$REPLY"
    return 0
  fi
  section "Stale macOS installers"
  printf '  /Applications/Install macOS *.app — 12-15 GB stub installers\n'
  local app name size rc cleaned=$CATEGORIES_CLEANED dry=$DRY_COUNT
  for app in "${installers[@]}"; do
    # Paranoid re-check that the path matches the literal pattern
    [[ "$app" == /Applications/Install\ macOS\ *.app ]] || continue
    name="${app:t}"
    du_safe "$app"
    size=$REPLY
    printf '  %s%s%s — %s%s%s\n' "$C_BOLD" "$name" "$C_RESET" \
      "$C_YELLOW" "$(human_size "$size")" "$C_RESET"
    if confirm "Delete \"$name\"?"; then
      rc=0
      _delete_paths "$app" || rc=$?
      du_safe "$app"
      finish_cleanup "macos_installers app=\"$name\"" "$rc" "$size" "$REPLY"
    else
      log DECLINE "category=macos_installers app=\"$name\" size_bytes=$size"
    fi
  done
  count_as_one_category "$cleaned" "$dry"
}

# ── app builds in project folders ────────────────────────
#
# Fourth exception to safety rule 1. Every condition is listed in
# specs/app-builds/spec.md § Safety rule exception. The search root is
# hardcoded, output locations are an allowlist, and each path is checked again
# right before it is deleted.

# Folders that are never searched, in lower case (spec, condition 3).
typeset -a APP_BUILD_EXCLUDED=(
  rnd node_modules pods vendor deriveddata intermediates .git .claude .build .cxx
)

# _app_build_location_ok <path relative to the search root>
# Pure path check: allowed output location and no excluded folder.
# Sets REPLY to the index of the first folder of the output location.
_app_build_location_ok() {
  local rel="$1" part start=0
  local -a parts=("${(@s:/:)rel}")
  local n=${#parts}
  (( n >= 3 )) || return 1
  for part in "${parts[@]}"; do
    (( ! ${APP_BUILD_EXCLUDED[(Ie)${part:l}]} )) || return 1
  done

  local ext="${parts[n]:e:l}" parent="${parts[n-1]}" grandparent="${parts[n-2]}"
  case "$ext" in
    apk|aab|ipa|xcarchive) ;;
    *) return 1 ;;
  esac

  # start = index of the first folder of the matched output location. It must
  # be at least 2, so the location sits inside a folder below the root.
  if [[ "$parent" == builds ]]; then
    start=$(( n - 1 ))
  elif [[ "$ext" == xcarchive && "$parent" == build ]]; then
    start=$(( n - 1 ))
  elif [[ "$ext" == ipa && "$grandparent/$parent" == build/export ]]; then
    start=$(( n - 2 ))
  elif [[ "$ext" == (apk|aab) ]]; then
    if [[ "$grandparent/$parent" == app/release ]]; then
      start=$(( n - 2 ))
    elif (( n >= 5 )) && [[ "${(j:/:)parts[n-4,n-2]}" == build/outputs/(apk|bundle) ]]; then
      start=$(( n - 4 ))
    elif (( n >= 6 )) && [[ "${(j:/:)parts[n-5,n-3]}" == build/outputs/(apk|bundle) ]]; then
      start=$(( n - 5 ))
    fi
  fi
  REPLY=$start
  (( start >= 2 ))
}

# git without inherited repository or pathspec overrides, or repo-configured
# fsmonitor commands.
_app_build_git() {
  local dir="$1"; shift
  /usr/bin/env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
    -u GIT_LITERAL_PATHSPECS -u GIT_GLOB_PATHSPECS \
    -u GIT_NOGLOB_PATHSPECS -u GIT_ICASE_PATHSPECS \
    git -C "$dir" -c core.fsmonitor=false "$@" </dev/null 2>/dev/null
}

# _app_build_untracked <build> — true only if git proves the build is untracked.
# No output from ls-files is not proof on its own: a wrong core.worktree, a
# bare repository or a case-only rename can all hide a tracked file.
_app_build_untracked() {
  local p="$1" real="${1:A}" inside="" top="" spec="" out=""
  inside="$(_app_build_git "${p:h}" rev-parse --is-inside-work-tree)" || return 1
  [[ "$inside" == true ]] || return 1
  top="$(_app_build_git "${p:h}" rev-parse --show-toplevel)" || return 1
  [[ -n "$top" ]] || return 1
  top="${top:A}"
  # The work tree git uses must really contain the build.
  [[ "$real" == "$top"/* ]] || return 1
  # Run from the top: icase does not apply to a subfolder prefix.
  spec=":(top,icase,literal)${real#$top/}"
  out="$(_app_build_git "$top" ls-files -- "$spec")" || return 1
  [[ -z "$out" ]] || return 1
  # Without exclude options, --others also lists ignored files.
  out="$(_app_build_git "$top" ls-files --others -- "$spec")" || return 1
  [[ -n "$out" ]]
}

# _app_build_safe <root> <build> — true only if every condition except age
# holds. Anything that cannot be confirmed counts as unsafe.
_app_build_safe() {
  local root="$1" p="$2" nested=""
  local rel="${p#$root/}"
  [[ "$p" == "$root/$rel" ]] || return 1
  [[ ! -L "$HOME/Documents" && ! -L "$root" ]] || return 1
  _app_build_location_ok "$rel" || return 1
  [[ ! -L "$p" ]] || return 1
  if [[ "${p:e:l}" == xcarchive ]]; then
    [[ -d "$p" ]] || return 1
    # An archive with its own git history is never deleted.
    nested="$(/usr/bin/find -P "$p" -iname .git -print 2>/dev/null)" || return 1
    [[ -z "$nested" ]] || return 1
  else
    [[ -f "$p" ]] || return 1
  fi
  # Fails if any folder between the root and the build is a symlink.
  [[ "${p:A}" == "${root:A}/$rel" ]] || return 1
  _app_build_untracked "$p"
}

# _app_build_mtime <build> — echo its modification time in epoch seconds.
# For an archive, the newest item in it counts, including the archive itself.
# Fails if any part of it cannot be read.
_app_build_mtime() {
  local newest=""
  newest="$(/usr/bin/find -P "$1" -exec /usr/bin/stat -f %m {} + 2>/dev/null \
    | /usr/bin/awk 'NR == 1 || $1 > max { max = $1 } END { if (NR) print max }')" || return 1
  [[ -n "$newest" ]] || return 1
  echo "$newest"
}

# _app_build_old <build> — true if it was last modified at least 7 days ago.
# An unreadable or future date counts as recent.
_app_build_old() {
  local mtime="" now=""
  mtime="$(_app_build_mtime "$1")" || return 1
  now="$(/bin/date +%s)" || return 1
  (( now - mtime >= 7 * 86400 ))
}

# _app_build_project <root> <build> [location check] — print the project name used for grouping,
# with control characters and quotes escaped so it is safe to show and log.
# Uses print -r because echo would turn the escapes back into raw characters.
_app_build_project() {
  local root="$1" p="$2" top="" name="" REPLY=""
  local root_real="${root:A}" rel="${p#$root/}"
  top="$(_app_build_git "${p:h}" rev-parse --show-toplevel)" || top=""
  if [[ -n "$top" && "$top" == "$root_real"/* ]]; then
    name="${(V)top#$root_real/}"
    print -r -- "${name//\"/\\\"}"
    return 0
  fi
  # The repository is the search root or above it: use up to two folders,
  # stopping before the output location.
  "${3:-_app_build_location_ok}" "$rel" || return 1
  local last=$(( REPLY - 1 ))
  (( last > 2 )) && last=2
  local -a parts=("${(@s:/:)rel}")
  name="${(V)${(j:/:)parts[1,last]}}"
  print -r -- "${name//\"/\\\"}"
}

# _app_builds_delete <root> <project> <kind> <build>...
# Checks each build again, deletes it and records the result.
_app_builds_delete() {
  local root="$1" project="$2" kind="$3"; shift 3
  local p one_rc rc=0 before=0 after=0 tried=0
  for p in "$@"; do
    if ! _app_build_safe "$root" "$p" || ! _app_build_old "$p"; then
      printf '  %skept, changed since it was listed:%s %s\n' \
        "$C_YELLOW" "$C_RESET" "${(V)p#$root/}"
      log SKIP "category=app_builds project=\"$project\" reason=changed"
      continue
    fi
    tried=1
    du_safe "$p"
    before=$(( before + REPLY ))
    one_rc=0
    if [[ "$kind" == archives ]]; then
      run_cmd "delete archive" /bin/rm -rf -- "$p" || one_rc=$?
    else
      run_cmd "delete build file" /bin/rm -f -- "$p" || one_rc=$?
    fi
    (( one_rc )) && rc=$one_rc
    du_safe "$p"
    after=$(( after + REPLY ))
  done
  (( tried )) || return 0
  finish_cleanup "app_builds project=\"$project\" kind=$kind" "$rc" "$before" "$after"
}

# _projects_find <root> <find expression>... — run find on every folder at the second
# level below the root. Walking the tree is what takes the time, so several find
# processes share it. The expression must end with what it prints, separated by NUL.
_projects_find() {
  local root="$1" dir fd name; shift
  local -a dirs=() slice=() fds=()
  local -i workers=8 w=0 i=0
  for dir in "$root"/*(/DN); do
    name="${dir:t:l}"
    [[ "$name" == *.xcarchive ]] || (( ${APP_BUILD_EXCLUDED[(Ie)$name]} )) || dirs+=("$dir"/*(/DN))
  done
  for (( w = 1; w <= workers && w <= ${#dirs}; w++ )); do
    slice=()
    for (( i = w; i <= ${#dirs}; i += workers )); do slice+=("${dirs[i]}"); done
    exec {fd}< <(/usr/bin/find -P "${slice[@]}" "$@" 2>/dev/null)
    fds+=("$fd")
  done
  for fd in "${fds[@]}"; do
    /bin/cat <&"$fd"
    exec {fd}<&-
  done
}

# find expression for the excluded folders: -iname a -o -iname b ...
typeset -a APP_BUILD_EXCLUDED_FIND=()
() {
  local name
  for name in "${APP_BUILD_EXCLUDED[@]}"; do APP_BUILD_EXCLUDED_FIND+=(-o -iname "$name"); done
  shift APP_BUILD_EXCLUDED_FIND   # drop the first -o
}

# _app_builds_find <root> — print possible builds. A build is at least three levels
# below the root (_app_build_location_ok), so starting from the second misses nothing.
_app_builds_find() {
  _projects_find "$1" \
    \( -type d \( "${APP_BUILD_EXCLUDED_FIND[@]}" \) -prune \) \
    -o \( -type d -iname '*.xcarchive' -prune -print0 \) \
    -o \( -type f \( -iname '*.apk' -o -iname '*.aab' -o -iname '*.ipa' \) -print0 \)
}

category_app_builds() {
  local root="$HOME/Documents/Projects"
  local p project size mtime day note confirm_text
  local i total=0 file_bytes archive_bytes cleaned=$CATEGORIES_CLEANED dry=$DRY_COUNT
  # Parallel arrays, one entry per build.
  local -a b_path=() b_project=() b_old=() b_size=() files=() archives=()
  local -aU projects=()

  if ! have git; then
    log SKIP "category=app_builds reason=tool_not_installed"
    return 0
  fi
  if [[ -L "$HOME/Documents" || -L "$root" ]]; then
    log SKIP "category=app_builds reason=symlinked_root"
    return 0
  fi

  if (( ! SCAN_ONLY )); then
    section "App builds"
    printf '  finished APK, AAB, IPA and xcarchive builds in ~/Documents/Projects\n'
    printf '  %ssearching (this can take a minute)...%s\n' "$C_DIM" "$C_RESET"
  fi

  while IFS= read -r -d '' p; do
    _app_build_safe "$root" "$p" || continue
    if _app_build_old "$p"; then
      b_old+=(1)
    elif (( SCAN_ONLY )); then
      continue
    else
      b_old+=(0)
    fi
    du_safe "$p"
    size=$REPLY
    (( b_old[-1] )) && total=$(( total + size ))
    b_path+=("$p")
    b_size+=("$size")
    if (( ! SCAN_ONLY )); then
      project="$(_app_build_project "$root" "$p")" || project="unknown"
      b_project+=("$project")
      projects+=("$project")
    fi
  done < <(_app_builds_find "$root")

  if (( SCAN_ONLY )); then
    scan_row "App builds" app_builds "$total"
    return 0
  fi

  if (( ${#b_path} == 0 )); then
    printf '  %snone found, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=app_builds reason=empty"
    return 0
  fi
  printf '  Size: %s%s%s can be deleted; builds from the last 7 days are kept\n' \
    "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  (( total > 0 )) || log SKIP "category=app_builds reason=empty"

  # Sorted by name, so the prompts come in the same order on every run.
  for project in "${(@o)projects}"; do
    files=(); archives=(); file_bytes=0; archive_bytes=0
    printf '\n  %s%s%s\n' "$C_BOLD" "$project" "$C_RESET"
    for (( i = 1; i <= ${#b_path}; i++ )); do
      [[ "${b_project[i]}" == "$project" ]] || continue
      p="${b_path[i]}"
      size="${b_size[i]}"
      day="unknown date"
      if mtime="$(_app_build_mtime "$p")"; then
        day="$(/bin/date -r "$mtime" +%Y-%m-%d)" || day="unknown date"
      fi
      note=""
      if (( ! b_old[i] )); then
        note="  (kept: recent)"
      elif [[ "${p:e:l}" == xcarchive ]]; then
        archives+=("$p")
        archive_bytes=$(( archive_bytes + size ))
      else
        files+=("$p")
        file_bytes=$(( file_bytes + size ))
      fi
      printf '    %s  %10s  %s%s\n' "$day" "$(human_size "$size")" "${(V)p#$root/}" "$note"
    done

    if (( ${#files} )); then
      # confirm_explicit: --yes must not delete builds.
      if confirm_explicit "Delete ${#files} build file(s), $(human_size "$file_bytes"), from $project?"; then
        _app_builds_delete "$root" "$project" files "${files[@]}"
      else
        log DECLINE "category=app_builds project=\"$project\" kind=files size_bytes=$file_bytes"
      fi
    fi

    if (( ${#archives} )); then
      printf '  %sWARNING: an xcarchive may hold the only symbols (dSYMs) for reading crash reports.%s\n' \
        "$C_RED" "$C_RESET"
      # Typed DELETE, required even under --yes.
      printf '  %sType DELETE (all caps) to delete %d archive(s), %s, from %s:%s ' \
        "$C_RED" "${#archives}" "$(human_size "$archive_bytes")" "$project" "$C_RESET"
      confirm_text=""
      read -r confirm_text || confirm_text=""
      if [[ "$confirm_text" == "DELETE" ]]; then
        _app_builds_delete "$root" "$project" archives "${archives[@]}"
      else
        printf '  kept (did not type DELETE)\n'
        log DECLINE "category=app_builds project=\"$project\" kind=archives size_bytes=$archive_bytes"
      fi
    fi
  done

  count_as_one_category "$cleaned" "$dry"
}

# ── build folders in project folders ─────────────────────
#
# Sixth exception to safety rule 1. Every condition is listed in
# specs/project-builds/spec.md § Safety rule exception. Only build folders that the
# project's own tools recreate, next to the file that proves what they are. Each one
# is checked again right before it is deleted. Git checks and the search are shared
# with app_builds.

# _project_build_location_ok <path relative to the search root>
# Pure path check: one of the four kinds, below no excluded folder. Sets REPLY to
# the index of the first folder of the location, as _app_build_location_ok does.
_project_build_location_ok() {
  local part start=0
  local -a parts=("${(@s:/:)1}")
  local n=${#parts}
  (( n >= 2 )) || return 1
  case "${parts[n]}" in
    .cxx|.build|Pods) start=$n ;;
    debug)         [[ "${parts[n-1]}" == target ]] && start=$(( n - 1 )) ;;
    intermediates) [[ "${parts[n-1]}" == build ]] && start=$(( n - 1 )) ;;
  esac
  # The folder must belong to a folder below the root.
  (( start >= 2 )) || return 1
  for part in "${parts[@][1,start-1]}"; do
    (( ! ${APP_BUILD_EXCLUDED[(Ie)${part:l}]} )) || return 1
  done
  REPLY=$start
}

# _project_build_marked <build folder> — true if the file that proves its kind is there
_project_build_marked() {
  local file dir="${1:h}"
  local -a markers=()
  case "${1:t}" in
    debug)         dir="${dir:h}"; markers=(Cargo.toml) ;;
    intermediates) dir="${dir:h}"; markers=(build.gradle build.gradle.kts) ;;
    .cxx)          markers=(build.gradle build.gradle.kts) ;;
    .build)        markers=(Package.swift) ;;
    Pods)          markers=(Podfile.lock) ;;
  esac
  for file in "${markers[@]}"; do
    [[ -f "$dir/$file" && ! -L "$dir/$file" ]] && return 0
  done
  return 1
}

# Swift keeps its own copies of packages, with their history, in these folders.
typeset -a SWIFT_PACKAGE_COPIES=(\( -path ./checkouts -o -path ./repositories
  -o -path ./index-build/checkouts -o -path ./index-build/repositories \) -prune -o)

# _project_build_no_repository <build folder> — true if no git repository is inside.
# A bare repository has no .git: it is a folder with HEAD, objects and refs.
_project_build_no_repository() {
  local nested=""
  local -a own=()
  if [[ "${1:t}" == .build ]]; then own=("${SWIFT_PACKAGE_COPIES[@]}"); fi
  nested="$(cd -q -- "$1" && /usr/bin/find -P . "${own[@]}" \( -iname .git \
    -o -type f -name HEAD -execdir /bin/test -d objects -a -d refs \; \) -print -quit 2>/dev/null)" || return 1
  [[ -z "$nested" ]]
}

# _project_build_unlisted <build folder> — true if no repository above the folder tracks
# a file in it. _app_build_untracked asks only the nearest one, and git ignores the case
# of ASCII letters only.
_project_build_unlisted() {
  local LC_ALL=en_US.UTF-8   # in the C locale (L) changes ASCII letters only
  local real="${1:A}" dir="${1:A:h}" prefix="" name=""
  while [[ "$dir" != / ]]; do
    if [[ -e "$dir/.git" ]]; then
      prefix="${(L)real#$dir/}/"
      # The end mark proves that git did not stop halfway. No path in git starts with /.
      while IFS= read -r -d '' name; do
        [[ "$name" == /end ]] && break
        [[ "${(L)name}" != "$prefix"* ]] || return 1
      done < <(_app_build_git "$dir" ls-files -z && printf '/end\0')
      [[ "$name" == /end ]] || return 1
    fi
    dir="${dir:h}"
  done
}

# _swift_debug_layout <folder> [part] — true if a folder holds only what Swift itself
# puts there for a debug build. Anything else, such as a release build, says no.
_swift_debug_layout() {
  local dir="$1" part="${2:-top}" name=""
  [[ -d "$dir" ]] || return 1
  for name in "$dir"/*(DN:t); do
    case "$part/$name" in
      top/index-build)                          _swift_debug_layout "$dir/$name" || return 1 ;;
      top/out)                                  _swift_debug_layout "$dir/$name" out || return 1 ;;
      out/Products)                             _swift_debug_layout "$dir/$name" products || return 1 ;;
      top/*-apple-*|top/*-linux-*)              _swift_debug_layout "$dir/$name" triple || return 1 ;;
      # Folders, not files with such a name: a release archive may be called like one.
      top/debug|triple/debug|products/Debug|products/Debug-*|\
      top/checkouts|top/repositories|top/artifacts|\
      out/PCH|out/SDKExplicitPrecompiledModules|out/v[0-9]|out/*.noindex) [[ -d "$dir/$name" ]] || return 1 ;;
      top/.lock|top/.buildSystem_debug|top/CACHEDIR.TAG|top/build.db|top/manifest.pif) ;;
      top/debug.yaml|top/plugin-tools.yaml|top/workspace-state.json) ;;
      */.DS_Store) ;;
      *) return 1 ;;
    esac
  done
}

# _project_build_holds_more <build folder> — true if a Swift folder holds more than a
# debug build, or if that cannot be checked. Swift keeps debug and release builds in one
# folder; Rust and Android do not.
_project_build_holds_more() {
  local found=""
  [[ "${1:t}" == .build ]] || return 1
  _swift_debug_layout "$1" || return 0
  # A script may have packed an app next to the debug build.
  found="$(cd -q -- "$1" && /usr/bin/find -P . "${SWIFT_PACKAGE_COPIES[@]}" \
    \( -iname '*.app' -o -iname '*.xcarchive' -o -iname '*.ipa' -o -iname '*.dmg' -o -iname '*.pkg' \) \
    -print -quit 2>/dev/null)" || return 0
  [[ -n "$found" ]]
}

# _project_build_safe <root> <build folder> — true only if every condition except "in
# use" holds. Anything that cannot be confirmed counts as unsafe.
_project_build_safe() {
  local root="$1" p="$2" REPLY=""
  local rel="${p#$root/}"
  [[ "$p" == "$root/$rel" ]] || return 1
  [[ ! -L "$HOME/Documents" && ! -L "$root" ]] || return 1
  _project_build_location_ok "$rel" || return 1
  [[ -d "$p" && ! -L "$p" ]] || return 1
  # Fails if any folder between the root and the build folder is a symlink.
  [[ "${p:A}" == "${root:A}/$rel" ]] || return 1
  _project_build_marked "$p" || return 1
  _app_build_untracked "$p" || return 1
  _project_build_unlisted "$p" || return 1
  _project_build_no_repository "$p"
}

# _project_builds_busy <build folder>... — set the array reply to one entry per folder:
# empty if it can go, or the reason to keep it: more than a debug build, or in use. Open files, working directories
# and running programs all come from one lsof call. Without a list that can be
# trusted, every folder counts as in use.
_project_builds_busy() {
  local -x LC_ALL=en_US.UTF-8   # lsof prints other letters as codes in the C locale
  local p="" recent=""
  local -i i=0
  local -a real=("${@:A}") holders=()
  # lsof reports errors of single files through its exit code, so that proves nothing.
  # The list is good if this shell is in it. awk looks up every folder above each path.
  holders=("${(@f)$(LC_ALL=C /usr/bin/awk -v me="p$$" '
    BEGIN { for (i = 1; i < ARGC; i++) folder[tolower(ARGV[i])] = i; n = ARGC - 1; ARGC = 1 }
    $0 == me { seen = 1 }
    /^c/ { name = substr($0, 2) }
    /^n\// {
      path = tolower(substr($0, 2))
      while (path != "") {
        if ((path in folder) && !(folder[path] in user)) user[folder[path]] = name
        sub(/\/[^\/]*$/, "", path)
      }
    }
    END {
      if (!seen) exit 1
      for (i = 1; i <= n; i++) print ((i in user) ? "in use by " user[i] : "free")
    }' "${real[@]}" < <(PATH="$PATH:/usr/sbin" lsof +c 0 -w -nP -Fpcn 2>/dev/null))}") || holders=()

  reply=()
  for (( i = 1; i <= $#; i++ )); do
    p="${real[i]}"
    # lsof prints backslashes and what the system library calls unprintable in its own
    # way: no match, no proof. =~ asks that library, but fails on bytes that are not text;
    # [:print:] of zsh catches those, but lets 128 characters through.
    if (( ${#holders} != $# )) || [[ "$p" == *[^[:print:]]* || "$p" =~ '[^[:print:]]' || "$p" == *\\* ]]; then
      reply+=("cannot check if it is in use")
    elif _project_build_holds_more "$p"; then
      reply+=("holds more than a debug build")
    elif [[ "${holders[i]}" == *com.apple.Virtualization* ]]; then
      reply+=("in use by Docker or another virtual machine")
    elif [[ "${holders[i]}" != free ]]; then
      reply+=("${holders[i]}")
    # Between two steps a build tool may have nothing open.
    elif ! recent="$(/usr/bin/find -P "$p" -mmin -5 -print -quit 2>/dev/null)" || [[ -n "$recent" ]]; then
      reply+=("changed in the last 5 minutes")
    else
      reply+=("")
    fi
  done
}

# _project_builds_delete <root> <project> <build folder>...
# Checks each folder again, deletes it and records the result.
_project_builds_delete() {
  local root="$1" project="$2"; shift 2
  local p one_rc size reason rc=0 before=0 after=0 tried=0
  local -a reply=()
  for p in "$@"; do
    du_safe "$p"
    size=$REPLY
    if ! _project_build_safe "$root" "$p"; then
      printf '  %skept, changed since it was listed:%s %s\n' "$C_YELLOW" "$C_RESET" "${(V)p#$root/}"
      log SKIP "category=project_builds project=\"$project\" reason=changed"
      continue
    fi
    # After the slow checks: a program may have started to use the folder meanwhile.
    _project_builds_busy "$p"
    if [[ -n "${reply[1]}" ]]; then
      printf '  %skept, %s:%s %s\n' "$C_YELLOW" "${(V)reply[1]}" "$C_RESET" "${(V)p#$root/}"
      [[ "${reply[1]}" == holds* ]] && reason=more_than_debug || reason=in_use
      log SKIP "category=project_builds project=\"$project\" reason=$reason"
      continue
    fi
    # Once more, because it takes no time: a symlink on the way would lead elsewhere.
    if [[ "${p:A}" != "${root:A}/${p#$root/}" ]]; then
      printf '  %skept, changed since it was listed:%s %s\n' "$C_YELLOW" "$C_RESET" "${(V)p#$root/}"
      log SKIP "category=project_builds project=\"$project\" reason=changed"
      continue
    fi
    tried=1
    before=$(( before + size ))
    one_rc=0
    run_cmd "delete build folder" /bin/rm -rf -- "$p" || one_rc=$?
    (( one_rc )) && rc=$one_rc
    du_safe "$p"
    after=$(( after + REPLY ))
  done
  (( tried )) || return 0
  finish_cleanup "project_builds project=\"$project\"" "$rc" "$before" "$after"
}

# _project_builds_find <root> — print possible build folders, separated by NUL
_project_builds_find() {
  _projects_find "$1" \
    \( -type d \( -name Pods -o -name .build -o -name .cxx -o -path '*/target/debug' \
      -o -path '*/build/intermediates' \) -prune -print0 \) \
    -o \( -type d \( "${APP_BUILD_EXCLUDED_FIND[@]}" \) -prune \)
}

category_project_builds() {
  local root="$HOME/Documents/Projects"
  local p project note bytes
  local i total=0 cleaned=$CATEGORIES_CLEANED dry=$DRY_COUNT
  # Parallel arrays, one entry per build folder. b_note: why it is kept, or empty.
  local -a b_path=() b_project=() b_size=() b_note=() chosen=() reply=()
  local -aU projects=()

  if ! have git; then
    log SKIP "category=project_builds reason=tool_not_installed"
    return 0
  fi
  if [[ -L "$HOME/Documents" || -L "$root" ]]; then
    log SKIP "category=project_builds reason=symlinked_root"
    return 0
  fi

  if (( ! SCAN_ONLY )); then
    section "Project build folders"
    printf '  Rust target/debug, Android intermediates and .cxx, Swift .build and Pods in ~/Documents/Projects\n'
    printf '  the next build of a cleaned project is slow; CocoaPods projects need "pod install" first\n'
    printf '  %ssearching (this can take a minute)...%s\n' "$C_DIM" "$C_RESET"
  fi

  while IFS= read -r -d '' p; do
    _project_build_safe "$root" "$p" && b_path+=("$p")
  done < <(_project_builds_find "$root")

  if (( ${#b_path} )); then
    _project_builds_busy "${b_path[@]}"
    b_note=("${reply[@]}")
  fi
  for (( i = 1; i <= ${#b_path}; i++ )); do
    du_safe "${b_path[i]}"
    b_size+=("$REPLY")
    [[ -n "${b_note[i]}" ]] || total=$(( total + REPLY ))
  done
  if (( SCAN_ONLY )); then
    scan_row "Project build folders" project_builds "$total"
    return 0
  fi

  if (( ${#b_path} == 0 )); then
    printf '  %snone found, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=project_builds reason=empty"
    return 0
  fi
  for p in "${b_path[@]}"; do
    project="$(_app_build_project "$root" "$p" _project_build_location_ok)" || project="unknown"
    b_project+=("$project")
    projects+=("$project")
  done
  printf '  Size: %s%s%s can be deleted; folders in use and release builds are kept\n' \
    "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  (( total > 0 )) || log SKIP "category=project_builds reason=empty"

  # Sorted by name, so the prompts come in the same order on every run.
  for project in "${(@o)projects}"; do
    chosen=(); bytes=0
    printf '\n  %s%s%s\n' "$C_BOLD" "$project" "$C_RESET"
    for (( i = 1; i <= ${#b_path}; i++ )); do
      [[ "${b_project[i]}" == "$project" ]] || continue
      note="${b_note[i]}"
      if [[ -z "$note" ]]; then
        chosen+=("${b_path[i]}")
        bytes=$(( bytes + b_size[i] ))
      fi
      printf '    %10s  %s%s\n' "$(human_size "${b_size[i]}")" "${(V)b_path[i]#$root/}" \
        "${note:+  (kept: ${(V)note})}"
    done
    (( ${#chosen} )) || continue
    # confirm_explicit: --yes must not delete build folders.
    if confirm_explicit "Delete ${#chosen} build folder(s), $(human_size "$bytes"), from $project?"; then
      _project_builds_delete "$root" "$project" "${chosen[@]}"
    else
      log DECLINE "category=project_builds project=\"$project\" size_bytes=$bytes"
    fi
  done

  count_as_one_category "$cleaned" "$dry"
}

# ── version audit ────────────────────────────────────────

# Semver compare — echo -1/0/1 for a<b/a==b/a>b. Strips leading 'v'.
semver_cmp() {
  local a="${1#v}" b="${2#v}"
  if [[ "$a" == "$b" ]]; then echo 0; return; fi
  local winner
  winner="$(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -1)"
  if [[ "$winner" == "$a" ]]; then echo 1; else echo -1; fi
}

npm_latest() {
  # echo latest version of an npm-registry package, empty on failure
  have npm || { echo ""; return; }
  npm view "$1" version 2>/dev/null || echo ""
}

check_tool_versions() {
  (( SCAN_ONLY )) && return 0
  section "Tool versions"
  local tool current latest cmp rc=0 up_rc
  for tool in npm yarn pnpm; do
    have "$tool" || { printf '  %-6s %s(not installed)%s\n' "$tool" "$C_DIM" "$C_RESET"; continue; }
    current="$("$tool" --version 2>/dev/null | head -1)"
    latest="$(npm_latest "$tool")"
    if [[ -z "$latest" ]]; then
      printf '  %-6s %s  (latest: unknown)\n' "$tool" "$current"
      continue
    fi
    cmp="$(semver_cmp "$current" "$latest")"
    if [[ "$cmp" == "-1" ]]; then
      printf '  %-6s %s%s%s → latest %s%s%s\n' "$tool" "$C_YELLOW" "$current" "$C_RESET" "$C_GREEN" "$latest" "$C_RESET"
      if confirm_explicit "Update $tool to $latest?"; then
        up_rc=0
        run_cmd "npm i -g $tool@latest" npm i -g "$tool@latest" || up_rc=$?
        if (( up_rc )); then
          log ERROR "tool=$tool stage=update rc=$up_rc"
          rc=$up_rc
        else
          log UPDATE "tool=$tool from=$current to=$latest"
        fi
      else
        log DECLINE "tool=$tool stage=update current=$current latest=$latest"
      fi
    else
      printf '  %-6s %s %s(up-to-date)%s\n' "$tool" "$current" "$C_DIM" "$C_RESET"
    fi
  done

  # Node: report-only
  if have node; then
    current="$(node --version)"
    printf '  %-6s %s %s(report-only; upgrade via nvm/brew/installer)%s\n' "node" "$current" "$C_DIM" "$C_RESET"
    log INFO "tool=node current=$current"
  fi
  return $rc
}

check_outdated_globals() {
  (( SCAN_ONLY )) && return 0
  have npm || { log SKIP "category=npm_globals reason=tool_not_installed"; return 0; }
  section "Outdated global npm packages"
  # --parseable output: path:pkg@wanted:pkg@current:pkg@latest
  local out
  out="$(npm outdated -g --parseable --depth=0 2>/dev/null || true)"
  if [[ -z "$out" ]]; then
    printf '  %snone%s\n' "$C_GREEN" "$C_RESET"
    return 0
  fi
  # --parseable format: path:pkg@wanted:pkg@current:pkg@latest:global
  local line pkg current latest f3 f4 rc=0 up_rc
  while IFS= read -r line; do
    f3="$(echo "$line" | awk -F: '{print $3}')"
    f4="$(echo "$line" | awk -F: '{print $4}')"
    pkg="${f3%@*}"
    current="${f3##*@}"
    latest="${f4##*@}"
    printf '  %-30s %s%s%s → %s%s%s\n' "$pkg" "$C_YELLOW" "$current" "$C_RESET" "$C_GREEN" "$latest" "$C_RESET"
    if confirm_explicit "Update $pkg to $latest?"; then
      up_rc=0
      run_cmd "npm i -g ${pkg}@latest" npm i -g "${pkg}@latest" || up_rc=$?
      if (( up_rc )); then
        log ERROR "pkg=$pkg stage=update rc=$up_rc"
        rc=$up_rc
      else
        log UPDATE "pkg=$pkg from=$current to=$latest"
      fi
    else
      log DECLINE "pkg=$pkg stage=update current=$current latest=$latest"
    fi
  done <<< "$out"
  return $rc
}

# ── 2026-05-30 additions: Tier-1 caches + opt-in user-data/maintenance ──
#
# All deletion targets below are either (a) hardcoded absolute paths, or
# (b) the action of a trusted tool (xcrun simctl, qlmanage, atsutil) — no new
# glob-exception shape is introduced. Two deliberate policy additions are
# documented in docs/superpowers/specs/2026-05-30-tier1-and-userdata-additions-design.md:
#   • category_ios_backups deletes USER DATA (device backups), so it carries
#     the Xcode-Archives-style typed-DELETE guard that --yes does NOT bypass.
#   • category_system_maintenance is the only sudo on this Mac; it reclaims no
#     disk and is therefore kept OUT of the freed-bytes accounting.

# Xcode per-OS-version debug symbol caches; re-copied from a device on next debug.
category_xcode_devicesupport() {
  run_paths_category "Xcode DeviceSupport" "xcode_devicesupport" \
    "Per-OS-version debug symbols; re-copied from device on next debug session" \
    "$HOME/Library/Developer/Xcode/iOS DeviceSupport" \
    "$HOME/Library/Developer/Xcode/watchOS DeviceSupport" \
    "$HOME/Library/Developer/Xcode/tvOS DeviceSupport" \
    "$HOME/Library/Developer/Xcode/visionOS DeviceSupport"
}

# Apps, logins and files inside simulators that are shut down. "simctl erase" resets a
# simulator and keeps its name and id; it refuses one that is running. This is data, not
# a cache, so each simulator has its own prompt, which --yes never answers.
category_sim_data() {
  local devices="$HOME/Library/Developer/CoreSimulator/Devices"
  local min=$(( 50 * 1048576 ))   # a simulator that was just reset holds about 18 MB
  local list line name udid size i rc total=0 cleaned=$CATEGORIES_CLEANED dry=$DRY_COUNT
  # Parallel arrays, one entry per simulator.
  local -a names=() udids=() sizes=()

  if ! have xcrun; then
    log SKIP "category=sim_data reason=tool_not_installed"
    return 0
  fi
  # Without Xcode there is an xcrun, but no simctl.
  if ! list="$(xcrun simctl list devices available 2>/dev/null)"; then
    if (( ! SCAN_ONLY )); then
      section "Idle simulator data"
      printf '  %sXcode did not list any simulators, skipping%s\n' "$C_DIM" "$C_RESET"
    fi
    log SKIP "category=sim_data reason=simctl_failed"
    return 0
  fi
  for line in "${(@f)list}"; do
    [[ "$line" =~ '^ +(.+) \(([0-9A-F-]{36})\) \(Shutdown\) *$' ]] || continue
    name="$match[1]" udid="$match[2]"
    du_safe "$devices/$udid/data"
    (( REPLY >= min )) || continue
    names+=("$name")
    udids+=("$udid")
    sizes+=("$REPLY")
    total=$(( total + REPLY ))
  done

  if (( SCAN_ONLY )); then
    scan_row "Idle simulator data" sim_data "$total"
    return 0
  fi
  section "Idle simulator data"
  printf '  apps, logins and files inside simulators that are shut down; the simulators stay\n'
  if (( ! ${#udids} )); then
    printf '  %snone found, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=sim_data reason=empty"
    return 0
  fi
  for (( i = 1; i <= ${#udids}; i++ )); do
    name="${(V)names[i]}" udid="$udids[i]" size="$sizes[i]" rc=0
    # confirm_explicit: --yes must not delete logins and test data.
    if ! confirm_explicit "Reset $name? This deletes $(human_size "$size") of its apps and data."; then
      log DECLINE "category=sim_data device=$udid size_bytes=$size"
      continue
    fi
    run_cmd "xcrun simctl erase $udid" xcrun simctl erase "$udid" || rc=$?
    du_safe "$devices/$udid/data"
    finish_cleanup "sim_data device=$udid" "$rc" "$size" "$REPLY"
  done
  count_as_one_category "$cleaned" "$dry"
}

# What CoreDevice (the Xcode service for real devices) caches to install app updates.
# It lives in a Caches folder, so macOS programs must cope with its absence.
category_coredevice_deltas() {
  run_paths_category "Xcode device install copies" "coredevice" \
    "Cached copies of apps that Xcode installed on your devices" \
    "$HOME/Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/Library/Caches/AppInstallationBinaryDeltas"
}

# Xcode documentation caches & downloaded docsets; re-downloaded on demand.
category_xcode_docs() {
  run_paths_category "Xcode documentation" "xcode_docs" \
    "Documentation caches & downloaded docsets; re-downloaded on demand" \
    "$HOME/Library/Developer/Xcode/DocumentationCache" \
    "$HOME/Library/Developer/Xcode/DocumentationIndex" \
    "$HOME/Library/Developer/Shared/Documentation/DocSets"
}

# SwiftUI preview simulator device set — can be tens of GB. Trusted tool deletes;
# size is read from the previews UserData dir for the freed measurement.
cleanup_xcode_previews() {
  run_cmd "xcrun simctl --set previews delete all" \
    xcrun simctl --set previews delete all
}
category_xcode_previews() {
  run_category "SwiftUI Preview simulators" \
    "Xcode preview simulator devices (can be tens of GB); recreated on next preview render" \
    "$HOME/Library/Developer/Xcode/UserData/Previews" cleanup_xcode_previews xcrun
}

# Instruments cache — denylisted by the generic ~/Library/Caches sweep
# (com.apple.*), so it needs its own hardcoded-path category.
cleanup_instruments_cache() {
  run_cmd "rm -rf ~/Library/Caches/com.apple.dt.Instruments" \
    zsh -fc 'rm -rf "$HOME/Library/Caches/com.apple.dt.Instruments"'
}
category_instruments_cache() {
  run_category "Instruments cache" \
    "Instruments app cache (skipped by the generic sweep); regenerated on next launch" \
    "$HOME/Library/Caches/com.apple.dt.Instruments" cleanup_instruments_cache
}

# Adobe media cache (Premiere / After Effects / Audition); conformed-audio &
# peak files, rebuilt automatically on next project open.
category_adobe_media_cache() {
  run_paths_category "Adobe media cache" "adobe_media_cache" \
    "Premiere/After Effects/Audition conformed-audio & peak files; rebuilt on project open" \
    "$HOME/Library/Application Support/Adobe/Common/Media Cache Files" \
    "$HOME/Library/Application Support/Adobe/Common/Media Cache"
}

# Desktop-app caches living OUTSIDE ~/Library/Caches (so the generic sweep
# misses them). Figma offline render cache (cloud is source of truth) and
# Steam store-metadata + GPU shader caches (recompiled on game launch).
category_desktop_app_caches() {
  run_paths_category "Desktop app caches (Figma, Steam)" "desktop_app_caches" \
    "Figma offline render cache & Steam metadata/shader caches; re-synced/recompiled" \
    "$HOME/Library/Application Support/Figma/Desktop" \
    "$HOME/Library/Application Support/Figma/DesktopProfile" \
    "$HOME/Library/Application Support/Steam/appcache" \
    "$HOME/Library/Application Support/Steam/steamapps/shadercache"
}

# App & crash logs; regenerated as new events occur. Folders in ~/Library/Logs that
# have their own category (with its own prompt and running-app check) are left to it.
# macOS protects ~/Library/Logs itself from deletion, so only its contents go.
cleanup_user_logs() {
  local rc=0
  run_cmd "rm -rf ~/Library/Logs/*" zsh -fc 'setopt extended_glob
    rm -rf "$HOME/Library/Logs/"^(CoreSimulator|DiagnosticReports|Google|JetBrains)(DN)' || rc=$?
  run_cmd "rm -rf ~/Library/Application Support/CrashReporter" \
    zsh -fc 'rm -rf "$HOME/Library/Application Support/CrashReporter"' || rc=$?
  return $rc
}
category_user_logs() {
  setopt local_options extended_glob
  _run_category "User & crash logs" user_logs "App and crash logs; regenerated as new events occur" \
    cleanup_user_logs "" "" \
    "$HOME/Library/Logs/"^(CoreSimulator|DiagnosticReports|Google|JetBrains)(DN) \
    "$HOME/Library/Application Support/CrashReporter"
}

# QuickLook thumbnail cache — Apple's own (com.apple.*), so denylisted by the
# generic sweep. Deleted via the trusted qlmanage tool, not rm. Size is read
# from the per-user Darwin cache dir for the freed measurement.
cleanup_quicklook_cache() {
  run_cmd "qlmanage -r cache" qlmanage -r cache
}
category_quicklook_cache() {
  local dir="" size_path="-"
  dir="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)" && size_path="${dir}com.apple.QuickLook.thumbnailcache"
  run_category "QuickLook thumbnails" \
    "Finder/Quick Look thumbnail cache; rebuilt on next preview" \
    "$size_path" cleanup_quicklook_cache qlmanage
}

# User font registration database; rebuilt by fontd. Trusted tool; no rm,
# no sudo. Usually small but legitimate.
cleanup_font_cache() {
  run_cmd "atsutil databases -removeUser" atsutil databases -removeUser
}
category_font_cache() {
  run_category "Font cache (user)" \
    "User font registration database; rebuilt by fontd (usually small)" \
    "-" cleanup_font_cache atsutil
}

# iOS/iPadOS device backups (Finder/iTunes). UNLIKE every other category these
# are IRREPLACEABLE USER DATA, not cache — for anyone not using iCloud Backup
# this is the only copy of their device. Guarded like Xcode Archives: a
# per-backup listing for informed consent, then a literal-DELETE confirm that
# --yes does NOT bypass. rm target is the hardcoded MobileSync parent + /*.
_backup_info() {
  # _backup_info <backup dir> <Info.plist key> — echo the value, or nothing
  [[ -f "$1/Info.plist" ]] || return 0
  # PlistBuddy splits its command on spaces, so they need a backslash.
  /usr/libexec/PlistBuddy -c "Print :${2// /\\ }" "$1/Info.plist" 2>/dev/null || true
}

category_ios_backups() {
  local base="$HOME/Library/Application Support/MobileSync/Backup"
  local -a backups=("$base"/*(N/))
  if (( ${#backups} == 0 )); then
    if (( ! SCAN_ONLY )); then
      section "iOS device backups"
      printf '  %sWARNING: these are full device backups, NOT a cache. Deletion is permanent%s\n' "$C_RED" "$C_RESET"
      printf '  %sand cannot be undone unless you also back up to iCloud.%s\n' "$C_RED" "$C_RESET"
      printf '  %snone present, skipping%s\n' "$C_DIM" "$C_RESET"
    fi
    log SKIP "category=ios_backups reason=empty"
    return 0
  fi
  local b before rc=0
  du_safe "${backups[@]}"
  before=$REPLY
  if (( SCAN_ONLY )); then
    scan_row "iOS device backups" ios_backups "$before"
    return 0
  fi

  section "iOS device backups"
  printf '  %sWARNING: these are full device backups, NOT a cache. Deletion is permanent%s\n' "$C_RED" "$C_RESET"
  printf '  %sand cannot be undone unless you also back up to iCloud.%s\n' "$C_RED" "$C_RESET"
  local name date
  for b in "${backups[@]}"; do
    name="$(_backup_info "$b" "Device Name")"
    date="$(_backup_info "$b" "Last Backup Date")"
    du_safe "$b"
    printf '  %s%s%s — %s — %s%s%s\n' "$C_BOLD" "${name:-${b:t}}" "$C_RESET" \
      "${date:-unknown date}" "$C_YELLOW" "$(human_size "$REPLY")" "$C_RESET"
  done
  printf '  Total: %s%s%s across %d backup(s)\n' \
    "$C_YELLOW" "$(human_size "$before")" "$C_RESET" "${#backups}"

  if ! confirm "Delete ALL these device backups?"; then
    log DECLINE "category=ios_backups size_bytes=$before"
    return 0
  fi
  # Second prompt: require the literal string DELETE even under --yes.
  printf '  %sType DELETE (all caps) to confirm permanent deletion:%s ' "$C_RED" "$C_RESET"
  local confirm_text=""
  read -r confirm_text || confirm_text=""
  if [[ "$confirm_text" != "DELETE" ]]; then
    printf '  aborted (did not type DELETE)\n'
    log DECLINE "category=ios_backups stage=double_prompt"
    return 0
  fi

  run_cmd "rm -rf ~/Library/Application Support/MobileSync/Backup/*" \
    zsh -fc 'rm -rf "$HOME/Library/Application Support/MobileSync/Backup/"*(DN)' || rc=$?
  du_safe "${backups[@]}"
  finish_cleanup ios_backups "$rc" "$before" "$REPLY"
}

# System maintenance — purge inactive RAM and rebuild the Spotlight index.
# Neither reclaims disk (mdutil temporarily uses MORE); kept OUT of the freed
# total. The only sudo that runs on this Mac (colima uses one inside its VM), so it
# is fully opt-in. Under --dry-run run_cmd only prints, so sudo is never invoked.
category_system_maintenance() {
  (( SCAN_ONLY )) && return 0
  section "System maintenance (no disk reclaimed)"
  printf '  %sThese do not free disk space.%s purge frees inactive RAM; mdutil rebuilds\n' "$C_DIM" "$C_RESET"
  printf '  the Spotlight index. Both need sudo (you may be prompted for your password).\n'
  if ! confirm_explicit "Run system maintenance (sudo)?"; then
    log DECLINE "category=system_maintenance"
    return 0
  fi
  local rc=0 step_rc
  if have purge; then
    step_rc=0
    run_cmd "sudo purge" sudo purge || step_rc=$?
    if (( step_rc )); then
      log ERROR "category=system_maintenance step=purge rc=$step_rc"
      rc=$step_rc
    else
      log INFO "category=system_maintenance step=purge"
    fi
  else
    log SKIP "category=system_maintenance step=purge reason=tool_not_installed"
  fi
  if have mdutil; then
    step_rc=0
    run_cmd "sudo mdutil -E /" sudo mdutil -E / || step_rc=$?
    if (( step_rc )); then
      log ERROR "category=system_maintenance step=mdutil rc=$step_rc"
      rc=$step_rc
    else
      log INFO "category=system_maintenance step=mdutil"
    fi
  else
    log SKIP "category=system_maintenance step=mdutil reason=tool_not_installed"
  fi
  (( rc == 0 )) || return $rc
  printf '  %s→ maintenance complete (no disk reclaimed)%s\n' "$C_GREEN" "$C_RESET"
}

# Sizes every category at the same time: each one runs in its own subshell, and the
# rows are printed in registry order. The subshell sends its totals as the last line.
run_scan() {
  local row line fd key mark=$'\x1e' finished
  local -a col fds=() keys=() sums
  for row in "${CATEGORIES[@]}"; do
    col=("${(@s:|:)row}")
    is_category_enabled "$col[1]" "$col[2]" || continue
    exec {fd}< <(
      trap - INT TERM HUP
      run_cat "${col[@]:0:3}"
      print -r -- "$mark$SCAN_TOTAL $SCAN_UPPER $SCAN_COUNT"
    )
    fds+=("$fd")
    keys+=("$col[1]")
  done
  for fd key in "${(@)fds:^keys}"; do
    finished=0
    while IFS= read -r line <&"$fd"; do
      if [[ "$line" == "$mark"* ]]; then
        sums=(${=line#$mark})
        SCAN_TOTAL=$(( SCAN_TOTAL + sums[1] ))
        SCAN_UPPER=$(( SCAN_UPPER + sums[2] ))
        SCAN_COUNT=$(( SCAN_COUNT + sums[3] ))
        finished=1
      else
        print -r -- "$line"
      fi
    done
    exec {fd}<&-
    if (( ! finished )); then
      printf '  %sERROR:%s category %s could not be scanned\n' "$C_RED" "$C_RESET" "$key"
      log ERROR "category=$key stage=scan"
    fi
  done
}

print_summary() {
  # print_summary <free disk space before the run>
  local before="$1" after delta sign="+"
  printf '\n%s── Summary ────────────────────%s\n' "$C_BOLD" "$C_RESET"
  if (( DRY_RUN )); then
    printf '  Dry run: nothing was deleted. Up to %s%s%s could be freed across %d categories\n' \
      "$C_GREEN" "$(human_size "$DRY_TOTAL")" "$C_RESET" "$DRY_COUNT"
    if (( DRY_UPPER > 0 )); then
      printf '  Also a part of %s, where the tool itself decides what goes\n' "$(human_size "$DRY_UPPER")"
    fi
    printf '  Log:  %s\n' "$LOG_FILE"
    log END "freed_total=0 categories_cleaned=0"
    return 0
  fi
  after="$(free_disk_bytes)"
  delta=$(( after - before ))
  (( delta < 0 )) && sign="-"
  printf '  Freed %s%s%s across %d categories (sum of file sizes)\n' \
    "$C_GREEN" "$(human_size "$TOTAL_FREED")" "$C_RESET" "$CATEGORIES_CLEANED"
  printf '  Free disk space: %s → %s (%s%s)\n' \
    "$(human_size "$before")" "$(human_size "$after")" "$sign" "$(human_size "${delta#-}")"
  if (( TOTAL_FREED - delta > TOTAL_FREED / 10 && TOTAL_FREED > 1073741824 )); then
    printf '  %sThe disk gained less than the files took: APFS clones and snapshots share space,\n' "$C_DIM"
    printf '  other programs write meanwhile, and macOS may need a few minutes to release it.%s\n' "$C_RESET"
  fi
  printf '  Log:  %s\n' "$LOG_FILE"
  log END "freed_total=$TOTAL_FREED categories_cleaned=$CATEGORIES_CLEANED disk_free_delta_bytes=$delta"
}

main() {
  log START "dry_run=$DRY_RUN yes=$ASSUME_YES prepare_pnpm=$PREPARE_PNPM scan=$SCAN_ONLY only=${ONLY_CATEGORIES:-none} skip=${SKIP_CATEGORIES:-none} include_volumes=$INCLUDE_VOLUMES"

  printf '%smac-cleaner%s — interactive macOS developer-cache cleaner   run %s\n' \
    "$C_BOLD" "$C_RESET" "$RUN_ID"
  printf '  %sHow it works:%s walks each cache, shows its size, asks y/N — %sy%s cleans, anything else skips.\n' \
    "$C_BOLD" "$C_RESET" "$C_GREEN" "$C_RESET"
  printf '  %sFlags:%s --scan | --only <cats> | --skip <cats> | --list | --dry-run | --yes | --prepare-for-pnpm | --help\n' \
    "$C_BOLD" "$C_RESET"
  printf '  %sLog:%s   %s\n' "$C_BOLD" "$C_RESET" "$LOG_FILE"
  printf '  %sAbort:%s Ctrl-C at any prompt. Xcode Archives & iOS backups have a second DELETE confirm.\n' \
    "$C_BOLD" "$C_RESET"
  if (( DRY_RUN )); then
    printf '  %s(dry-run: nothing will be deleted)%s\n' "$C_YELLOW" "$C_RESET"
  fi
  if (( ASSUME_YES )); then
    printf '  %s(--yes: prompts auto-accepted; Xcode Archives & iOS backups still double-prompt; app builds, project build folders, simulator data, sudo & npm upgrades still ask)%s\n' "$C_YELLOW" "$C_RESET"
  fi
  if (( PREPARE_PNPM )); then
    printf '  %s(--prepare-for-pnpm: only npm/yarn caches across all Node versions will be touched)%s\n' "$C_YELLOW" "$C_RESET"
  fi
  if [[ -n "$ONLY_CATEGORIES" ]]; then
    printf '  %s(--only: %s)%s\n' "$C_YELLOW" "$ONLY_CATEGORIES" "$C_RESET"
  fi
  if [[ -n "$SKIP_CATEGORIES" ]]; then
    printf '  %s(--skip: %s)%s\n' "$C_YELLOW" "$SKIP_CATEGORIES" "$C_RESET"
  fi

  if (( SCAN_ONLY )); then
    printf '  %s(scan mode: calculating reclaimable space, no changes will be made)%s\n\n' "$C_YELLOW" "$C_RESET"
    printf '  %-36s %10s\n' "CATEGORY" "RECLAIMABLE"
    printf '  %-36s %10s\n' "────────────────────────────────────" "───────────"
    run_scan
    printf '  %-36s %10s\n' "────────────────────────────────────" "───────────"
    printf '  %-36s %s%10s%s\n' "Total Reclaimable" "$C_GREEN$C_BOLD" "$(human_size "$SCAN_TOTAL")" "$C_RESET"
    if (( SCAN_UPPER > 0 )); then
      printf '  %-36s %10s\n' "≤ rows, not in the total" "$(human_size "$SCAN_UPPER")"
      printf '\n  ≤ marks an upper bound: the tool itself decides which part of it can go.\n'
    fi
    printf '\n  Found reclaimable space in %d categories.\n' "$SCAN_COUNT"
    printf '  Run without --scan to clean interactively, or use --only <key> / --skip <key>.\n'
    log SCAN_END "reclaimable_total=$SCAN_TOTAL categories_found=$SCAN_COUNT"
    return 0
  fi

  local row disk_before
  local -a col
  disk_before="$(free_disk_bytes)"
  for row in "${CATEGORIES[@]}"; do
    col=("${(@s:|:)row}")
    run_cat "${col[@]:0:3}"
  done
  print_summary "$disk_before"
}

main
