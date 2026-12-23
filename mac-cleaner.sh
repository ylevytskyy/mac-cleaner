#!/usr/bin/env zsh
# mac-cleaner — interactive macOS developer-cache cleaner
# Usage: ./mac-cleaner.sh [--dry-run] [--yes|-y] [--help|-h]

set -euo pipefail
setopt nullglob

# ── globals ──────────────────────────────────────────────
DRY_RUN=0
ASSUME_YES=0
PREPARE_PNPM=0
INCLUDE_VOLUMES=0
SCAN_ONLY=0
SCAN_TOTAL=0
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
CLEANUP_SKIPPED=0

# ── colors ───────────────────────────────────────────────
if [[ -t 1 ]]; then
  C_RESET=$'\e[0m'; C_BOLD=$'\e[1m'; C_DIM=$'\e[2m'
  C_RED=$'\e[31m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_BLUE=$'\e[34m'
else
  C_RESET=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""
fi

handle_sigint() {
  trap - INT
  printf '\n\n%sCleanup interrupted by user (Ctrl-C).%s\n' "$C_YELLOW" "$C_RESET"
  if (( CATEGORIES_CLEANED > 0 )); then
    printf '  Freed %s%s%s across %d categories before interrupt\n' \
      "$C_GREEN" "$(human_size "$TOTAL_FREED")" "$C_RESET" "$CATEGORIES_CLEANED"
  fi
  log ABORT "freed_total=$TOTAL_FREED categories_cleaned=$CATEGORIES_CLEANED"
  exit 130
}
trap handle_sigint INT

usage() {
  cat <<EOF
mac-cleaner — interactive macOS developer-cache cleaner

Usage:
  ${SCRIPT_NAME} [options]

Flags:
  --scan              Fast read-only scan: show reclaimable space without cleaning.
  --only <cats>       Clean only specified categories or groups (comma-separated).
  --skip <cats>       Skip specified categories or groups (comma-separated).
  --list              List all available category keys and groups, then exit.
  --dry-run           Show what would be deleted without deleting. Still prompts.
  --yes, -y           Skip y/N prompts (Xcode Archives & iOS backups still double-prompt;
                      app builds, sudo maintenance and npm global upgrades always ask).
  --prepare-for-pnpm  Clean only npm/yarn caches across nvm + brew Node versions; skip everything else.
  --include-volumes   Also prune Docker/Podman named volumes (DESTROYS DATA). Off by default.
  --help, -h          This message.

Log: ${LOG_FILE}
EOF
}

list_categories() {
  cat <<EOF
mac-cleaner — Available Categories and Groups

Usage with --only / --skip:
  ./mac-cleaner.sh --only <key|group,...>
  ./mac-cleaner.sh --skip <key|group,...>

Key                   Group        Description
────────────────────  ───────────  ───────────────────────────────────────────────────
npm_nvm               node         npm/yarn caches across all nvm Node versions
npm_brew              node         npm/yarn caches across all brew Node formulas
npm                   node         npm package download & tarball cache (~/.npm)
yarn                  node         yarn classic & modern cache (~/Library/Caches/Yarn)
pnpm                  node         pnpm content-addressable store
bun                   node         Bun package manager cache (~/.bun/install/cache)
deno                  node         Deno module, npm & compiler cache (~/Library/Caches/deno)
uv                    python       uv Python package, wheel & venv cache (~/.cache/uv)
pip                   python       pip package cache
python_extras         python       pre-commit, poetry, pip cache extras
node_extras           node         node-gyp, npm logs
brew                  system       Homebrew downloads, old versions, autoremove
deriveddata           xcode        Xcode DerivedData
archives              xcode        Xcode Archives (double-prompted)
ios_sim               xcode        iOS Simulator unavailable runtimes
coresimulator         xcode        iOS Simulator dyld caches
coresimulator_logs    xcode        iOS Simulator runtime and crash logs
xctest                xcode        Xcode test and playground devices
xcode_dt              xcode        Xcode app cache
xcode_logs            xcode        Xcode iOS device logs
xcode_previews        xcode        SwiftUI preview simulator device sets
xcode_devicesupport   xcode        Xcode per-OS-version debug symbols
xcode_docs            xcode        Xcode documentation caches and docsets
instruments           xcode        Xcode Instruments cache
cocoapods             mobile       CocoaPods cache
gradle                mobile       Gradle caches (stops daemons first)
android_build         mobile       Android build cache
android_studio_logs   mobile       Android Studio & JetBrains IDE logs
expo_metro            mobile       Expo and Metro bundler caches
app_builds            mobile       App builds in ~/Documents/Projects (always asks)
swiftpm               dev          Swift Package Manager cache
clangd                dev          clangd index
ccache                dev          ccache compiler cache
sccache               dev          sccache shared compiler cache
cargo                 dev          Cargo package & git cache
go                    dev          Go module & build cache
composer              dev          PHP Composer cache
bazel                 dev          Bazel cache
containers            containers   Docker, OrbStack, Colima, Lima, Podman VMs
browsers              browsers     Safari, Chrome, Arc, Edge, Brave, Firefox, Slack, Electron
adobe                 media        Adobe Premiere/After Effects media cache
desktop_apps          apps         Figma, Steam shader & app caches
claude                ai           Claude Code CLI temporary caches & snapshots
llm                   ai           Ollama, Hugging Face, PyTorch, Whisper, LM Studio
app_caches            system       macOS ~/Library/Caches immediate children (filtered)
temp                  system       User-owned temp files older than 7 days
dev_dotcaches         system       Dev dotfolder caches (~/.cache, ~/.m2, etc.)
user_logs             system       User and crash logs (~/Library/Logs)
jetbrains             dev          JetBrains IDE caches
quicklook             system       QuickLook thumbnail cache
fonts                 system       User font cache
music                 system       Apple Music stream cache
mail_downloads        system       Mail Downloads
maps_tiles            system       Apple Maps tile cache
diagnostic_reports    system       macOS diagnostic & crash reports
intelligence_platform system       Apple Intelligence platform cache
wallpaper             system       Wallpaper aerial videos and thumbnails
software_update       system       macOS Software Update cache
timemachine           system       Time Machine local snapshots
macos_installers      system       Stale macOS installers (/Applications)
ios_backups           userdata     iOS device backups (double-prompted)
trash                 system       macOS Trash (~/.Trash)
tool_versions         audit        Audit npm, yarn, pnpm tool versions
npm_globals           audit        Audit outdated global npm packages
system_maintenance    system       Free inactive RAM (purge) & rebuild Spotlight (sudo)

Groups:
  node        All Node/JS package manager caches (npm, yarn, pnpm, bun, deno)
  python      Python package and toolchain caches (pip, uv, poetry, pre-commit)
  xcode       All Xcode, iOS Simulator, and developer caches
  mobile      Android, Gradle, CocoaPods, and Expo caches
  dev         Language & build tools (Rust, Go, Swift, C++, Bazel, JetBrains)
  containers  Docker, OrbStack, Colima, Lima, Podman VM disks & caches
  browsers    Browser & Electron desktop app caches
  ai          Ollama, Hugging Face, PyTorch, Claude Code caches
  apps        Desktop application caches (Figma, Steam, Adobe)
  system      macOS app caches, temp, logs, updates, snapshots, trash
  userdata    User personal data (iOS backups)
  audit       Tool version checks and outdated global packages
EOF
}

while (( $# > 0 )); do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --yes|-y)  ASSUME_YES=1 ;;
    --prepare-for-pnpm) PREPARE_PNPM=1 ;;
    --include-volumes) INCLUDE_VOLUMES=1 ;;
    --scan)    SCAN_ONLY=1 ;;
    --list)    LIST_CATEGORIES=1 ;;
    --only)
      shift
      [[ $# -gt 0 ]] || { echo "Error: --only requires a category list" >&2; exit 2; }
      ONLY_CATEGORIES="$1"
      ;;
    --only=*)
      ONLY_CATEGORIES="${1#*=}"
      ;;
    --skip)
      shift
      [[ $# -gt 0 ]] || { echo "Error: --skip requires a category list" >&2; exit 2; }
      SKIP_CATEGORIES="$1"
      ;;
    --skip=*)
      SKIP_CATEGORIES="${1#*=}"
      ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown flag: $1" >&2; usage; exit 2 ;;
  esac
  shift
done

if (( LIST_CATEGORIES )); then
  list_categories
  exit 0
fi

# Keys and groups accepted by --only / --skip (must match list_categories + run_cat calls in main).
VALID_CATEGORY_KEYS="npm_nvm npm_brew npm yarn pnpm bun deno uv pip python_extras node_extras brew \
deriveddata archives ios_sim coresimulator coresimulator_logs xctest xcode_dt xcode_logs xcode_previews \
xcode_devicesupport xcode_docs instruments cocoapods gradle android_build android_studio_logs expo_metro app_builds \
swiftpm clangd ccache sccache cargo go composer bazel containers browsers adobe desktop_apps claude llm \
app_caches temp dev_dotcaches user_logs jetbrains quicklook fonts music mail_downloads maps_tiles \
diagnostic_reports intelligence_platform wallpaper software_update timemachine macos_installers \
ios_backups trash tool_versions npm_globals system_maintenance \
node python xcode mobile dev containers browsers media apps ai system userdata audit"

validate_category_list() {
  local item
  for item in "${(@s:,:)1}"; do
    [[ -z "$item" ]] && continue
    if [[ " $VALID_CATEGORY_KEYS " != *" $item "* ]]; then
      echo "Unknown category: $item (see --list)" >&2
      exit 2
    fi
  done
}
if [[ -n "$ONLY_CATEGORIES" ]]; then validate_category_list "$ONLY_CATEGORIES"; fi
if [[ -n "$SKIP_CATEGORIES" ]]; then validate_category_list "$SKIP_CATEGORIES"; fi

# ── helpers ──────────────────────────────────────────────

log() {
  # log <EVENT> <key=value>...
  local event="$1"; shift
  local ts
  ts="$(date "+%Y-%m-%dT%H:%M:%S%z")"
  printf '%s  %-7s run=%s %s\n' "$ts" "$event" "$RUN_ID" "$*" >> "$LOG_FILE"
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

du_safe() {
  # echo size-in-bytes of path, 0 if missing (cached within run)
  local path="$1"
  if [[ ! -e "$path" ]]; then echo 0; return; fi
  if [[ -n "${DU_CACHE[$path]:-}" ]]; then
    echo "${DU_CACHE[$path]}"
    return
  fi
  # du -sk gives KB; multiply by 1024. Use BSD du (macOS default).
  local kb=""
  kb="$( (/usr/bin/du -sk "$path" 2>/dev/null || true) | /usr/bin/awk '{print $1}' )"
  local bytes="$(( ${kb:-0} * 1024 ))"
  DU_CACHE[$path]="$bytes"
  echo "$bytes"
}

# is_file_locked <path> — returns 0 if another process currently holds an flock
# on <path>, 1 if unlocked, missing, or uncheckable.
is_file_locked() {
  setopt local_options no_err_exit
  local path="$1"
  [[ -f "$path" ]] || return 1
  if [[ -x /usr/bin/perl ]]; then
    /usr/bin/perl -MFcntl=:flock -e '
      open my $fh, "<", $ARGV[0] or exit 1;
      exit(flock($fh, LOCK_EX | LOCK_NB) ? 1 : 0);
    ' "$path" 2>/dev/null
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
' "$path" 2>/dev/null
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
  # local_options restores the caller's errexit state on return. A bare
  # `set -e` here would re-arm errexit inside run_cat's `set +e` region, and
  # the next failing call would then abort the whole run.
  setopt local_options no_err_exit
  local desc="$1"; shift
  if (( DRY_RUN )); then
    printf '  %s[dry-run]%s %s\n' "$C_DIM" "$C_RESET" "$*"
    return 0
  fi
  "$@"
  local rc=$?
  # Real deletion commands may invalidate cached sizes
  DU_CACHE=()
  return $rc
}

section() {
  printf '\n%s── %s %s%s\n' "$C_BOLD" "$1" "$(printf -- '─%.0s' {1..30})" "$C_RESET"
}

is_category_enabled() {
  local key="$1"
  local -a groups=("${(@s:,:)2}")
  local item="" g="" matched=0

  # If --prepare-for-pnpm is active, only allow node/npm/yarn categories
  if (( PREPARE_PNPM )); then
    case "$key" in
      npm_nvm|npm_brew|npm|yarn) return 0 ;;
      *) return 1 ;;
    esac
  fi

  # Check ONLY_CATEGORIES filter
  if [[ -n "$ONLY_CATEGORIES" ]]; then
    matched=0
    local -a only_items=("${(@s:,:)ONLY_CATEGORIES}")
    for item in "${only_items[@]}"; do
      [[ -z "$item" ]] && continue
      if [[ "$key" == "$item" ]]; then matched=1; break; fi
      for g in "${groups[@]}"; do
        if [[ "$g" == "$item" ]]; then matched=1; break 2; fi
      done
    done
    (( matched )) || return 1
  fi

  # Check SKIP_CATEGORIES filter
  if [[ -n "$SKIP_CATEGORIES" ]]; then
    local -a skip_items=("${(@s:,:)SKIP_CATEGORIES}")
    for item in "${skip_items[@]}"; do
      [[ -z "$item" ]] && continue
      if [[ "$key" == "$item" ]]; then return 1; fi
      for g in "${groups[@]}"; do
        if [[ "$g" == "$item" ]]; then return 1; fi
      done
    done
  fi

  return 0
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

# Failed cleanup: log ERROR, never CLEAN. Bytes that were actually freed before
# the failure still count toward TOTAL_FREED (not CATEGORIES_CLEANED), so one
# locked child does not erase a mostly-successful category from the summary.
# Usage: report_failed_cleanup <log_cat> <rc> <freed_bytes>
report_failed_cleanup() {
  local logcat="$1" rc="$2" freed="$3"
  (( freed < 0 )) && freed=0
  if (( freed > 0 )); then
    TOTAL_FREED=$(( TOTAL_FREED + freed ))
    printf '  %sERROR%s cleanup returned rc=%d, partially freed %s (continuing)\n' \
      "$C_RED" "$C_RESET" "$rc" "$(human_size "$freed")"
    log ERROR "category=$logcat rc=$rc partial=true freed_bytes=$freed"
  else
    printf '  %sERROR%s cleanup returned rc=%d (continuing)\n' "$C_RED" "$C_RESET" "$rc"
    log ERROR "category=$logcat rc=$rc"
  fi
}

# category runner: handles the size-show / prompt / delete-and-measure loop.
# Usage: run_category <name> <description> <path-for-sizing-or-"-"> <cleanup-fn>
run_category() {
  local name="$1" desc="$2" size_path="$3" cleanup_fn="$4"

  if ! typeset -f "$cleanup_fn" >/dev/null; then
    echo "  internal error: cleanup fn '$cleanup_fn' not defined" >&2
    return 1
  fi

  local before=0
  if [[ "$size_path" != "-" ]]; then
    before="$(du_safe "$size_path")"
  fi

  if (( SCAN_ONLY )); then
    if (( before > 0 )); then
      printf '  %-36s %s%10s%s\n' "$name" "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + before ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
    fi
    return 0
  fi

  section "$name"
  printf '  %s\n' "$desc"

  if [[ "$size_path" != "-" ]]; then
    printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
    if (( before == 0 )); then
      printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
      log SKIP "category=$name reason=empty"
      return 0
    fi
  fi

  if ! confirm "Clean this?"; then
    log DECLINE "category=$name size_bytes=$before"
    return 0
  fi

  CLEANUP_SKIPPED=0
  local rc=0
  "$cleanup_fn" || rc=$?

  if (( CLEANUP_SKIPPED )); then
    return 0
  fi

  local after=0
  if [[ "$size_path" != "-" ]]; then
    after="$(du_safe "$size_path")"
  fi

  if (( rc != 0 )); then
    # size_path "-" means nothing was measured: report no freed bytes.
    report_failed_cleanup "$name" "$rc" $(( before - after ))
    return 0
  fi

  local freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=$name freed_bytes=$freed"
}

# multi-path variant of run_category: sum size across several HARDCODED paths,
# prompt once, rm each, measure. Same size/prompt/measure contract as
# run_category; mirrors the existing dev_dotcaches/python_extras bodies.
# Every path must be a literal/hardcoded absolute path (safety rule 1).
# Usage: run_paths_category <name> <log_cat> <desc> <path>...
run_paths_category() {
  local name="$1" logcat="$2" desc="$3"; shift 3
  local -a paths=("$@")
  local total=0 p rel
  for p in "${paths[@]}"; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done

  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "$name" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
    fi
    return 0
  fi

  section "$name"
  printf '  %s\n' "$desc"
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=$logcat reason=empty"
    return 0
  fi
  if ! confirm "Clean this?"; then
    log DECLINE "category=$logcat size_bytes=$total"
    return 0
  fi
  local rc=0
  for p in "${paths[@]}"; do
    [[ -e "$p" ]] || continue
    rel="${p/#$HOME/~}"
    run_cmd "rm -rf $rel" zsh -c "rm -rf ${(q)p}" || rc=$?
  done
  local after=0
  for p in "${paths[@]}"; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done
  local freed=$(( total - after ))
  # A failed rm is ERROR (with any partial bytes), never CLEAN.
  if (( rc != 0 )); then
    report_failed_cleanup "$logcat" "$rc" "$freed"
    return 0
  fi
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=$logcat freed_bytes=$freed"
}

# ── cleanup functions: package managers ──────────────────

cleanup_npm_cache() {
  have npm || { log SKIP "category=npm_cache reason=tool_not_installed"; return 0; }
  run_cmd "npm cache clean --force" npm cache clean --force
}

cleanup_yarn_cache() {
  have yarn || { log SKIP "category=yarn_cache reason=tool_not_installed"; return 0; }
  local v major
  v="$(yarn --version 2>/dev/null || echo 0)"
  major="${v%%.*}"
  if [[ "$major" == "1" ]]; then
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
      local v3_size; v3_size=$(du_safe "$v3")
      if (( v3_size > 0 )); then
        printf '  %spnpm legacy v3 store found (orphaned by pnpm 9+):%s %s\n' \
          "$C_YELLOW" "$C_RESET" "$(human_size "$v3_size")"
        if confirm "  Remove orphaned pnpm v3 store?"; then
          local v3_rc=0
          run_cmd "rm -rf ~/Library/pnpm/store/v3" zsh -c "rm -rf ${(q)v3}" || v3_rc=$?
          if (( v3_rc )); then
            log ERROR "category=pnpm_store action=remove_v3_orphan rc=$v3_rc"
            rc=$v3_rc
          else
            # Re-measure: under --dry-run nothing was removed, so freed is 0.
            local v3_after=0 v3_freed
            [[ -e "$v3" ]] && v3_after=$(du_safe "$v3")
            v3_freed=$(( v3_size - v3_after ))
            (( v3_freed < 0 )) && v3_freed=0
            log CLEAN "category=pnpm_store action=remove_v3_orphan freed_bytes=$v3_freed"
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
    run_cmd "rm -rf ~/.bun/install/cache" zsh -c 'rm -rf "$HOME/.bun/install/cache"'
  fi
}

cleanup_deno_cache() {
  if have deno; then
    run_cmd "deno clean" deno clean
  elif [[ -d "$HOME/Library/Caches/deno" ]]; then
    run_cmd "rm -rf ~/Library/Caches/deno" zsh -c 'rm -rf "$HOME/Library/Caches/deno"'
  fi
}

cleanup_brew() {
  local rc=0
  have brew || { log SKIP "category=brew reason=tool_not_installed"; return 0; }
  run_cmd "brew cleanup -s"   brew cleanup -s || rc=$?
  run_cmd "brew autoremove"   brew autoremove || rc=$?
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
  run_category "npm cache" "npm package download & tarball cache" \
    "$HOME/.npm" cleanup_npm_cache
}

category_yarn_cache() {
  local p="$HOME/Library/Caches/Yarn"
  run_category "yarn cache" "yarn (classic) global cache" "$p" cleanup_yarn_cache
}

category_pnpm_store() {
  local p="$HOME/Library/pnpm/store"
  [[ -d "$p" ]] || p="$HOME/.pnpm-store"
  run_category "pnpm store" "pnpm content-addressable store" "$p" cleanup_pnpm_store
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
  local p
  if have brew; then p="$(brew --cache 2>/dev/null || echo /tmp/does-not-exist)"; else p="-"; fi
  run_category "Homebrew" "old versions, downloads, autoremove unused" "$p" cleanup_brew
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

  # Shared default cache paths — sized to report freed bytes. Per-version
  # custom caches still get `cache clean`'d but are not summed here.
  local npm_path="$HOME/.npm" yarn_path="$HOME/Library/Caches/Yarn"
  local before=0
  [[ -d "$npm_path" ]]  && before=$(( before + $(du_safe "$npm_path") ))
  [[ -d "$yarn_path" ]] && before=$(( before + $(du_safe "$yarn_path") ))
  printf '  Size (shared caches): %s%s%s\n' "$C_YELLOW" "$(human_size "$before")" "$C_RESET"

  if ! confirm "Clean across all $count nvm version(s)?"; then
    log DECLINE "category=npm_yarn_all_nvm size_bytes=$before"
    return 0
  fi
  cleanup_npm_yarn_all_nvm || { log ERROR "category=npm_yarn_all_nvm rc=$?"; return 0; }

  local after=0
  [[ -d "$npm_path" ]]  && after=$(( after + $(du_safe "$npm_path") ))
  [[ -d "$yarn_path" ]] && after=$(( after + $(du_safe "$yarn_path") ))
  local freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ swept %d version(s), freed %s%s\n' "$C_GREEN" "$count" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=npm_yarn_all_nvm freed_bytes=$freed versions=$count"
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

  # Shared default cache paths — sized to report freed bytes. Per-formula
  # custom caches still get `cache clean`'d but are not summed here.
  local npm_path="$HOME/.npm" yarn_path="$HOME/Library/Caches/Yarn"
  local before=0
  [[ -d "$npm_path" ]]  && before=$(( before + $(du_safe "$npm_path") ))
  [[ -d "$yarn_path" ]] && before=$(( before + $(du_safe "$yarn_path") ))
  printf '  Size (shared caches): %s%s%s\n' "$C_YELLOW" "$(human_size "$before")" "$C_RESET"

  if ! confirm "Clean across all $count brew Node formula(s)?"; then
    log DECLINE "category=npm_yarn_all_brew size_bytes=$before"
    return 0
  fi
  cleanup_npm_yarn_all_brew || { log ERROR "category=npm_yarn_all_brew rc=$?"; return 0; }

  local after=0
  [[ -d "$npm_path" ]]  && after=$(( after + $(du_safe "$npm_path") ))
  [[ -d "$yarn_path" ]] && after=$(( after + $(du_safe "$yarn_path") ))
  local freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ swept %d formula(s), freed %s%s\n' "$C_GREEN" "$count" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=npm_yarn_all_brew freed_bytes=$freed formulas=$count"
}

# ── cleanup functions: Xcode & iOS ───────────────────────

cleanup_xcode_derived() {
  run_cmd "rm -rf ~/Library/Developer/Xcode/DerivedData/*" \
    zsh -c 'rm -rf "$HOME/Library/Developer/Xcode/DerivedData/"*(DN)'
}

cleanup_xcode_archives() {
  run_cmd "rm -rf ~/Library/Developer/Xcode/Archives/*" \
    zsh -c 'rm -rf "$HOME/Library/Developer/Xcode/Archives/"*(DN)'
}

cleanup_ios_sim() {
  have xcrun || { log SKIP "category=ios_sim reason=tool_not_installed"; return 0; }
  run_cmd "xcrun simctl delete unavailable" xcrun simctl delete unavailable
}

cleanup_cocoapods() {
  run_cmd "rm -rf ~/Library/Caches/CocoaPods" \
    zsh -c 'rm -rf "$HOME/Library/Caches/CocoaPods"'
}

category_xcode_derived() {
  run_category "Xcode DerivedData" "build intermediates, regenerated on next build" \
    "$HOME/Library/Developer/Xcode/DerivedData" cleanup_xcode_derived
}

# Archives needs a bespoke wrapper (double-prompt), not run_category.
category_xcode_archives() {
  local name="Xcode Archives"
  local p="$HOME/Library/Developer/Xcode/Archives"
  local before
  before="$(du_safe "$p")"
  if (( SCAN_ONLY )); then
    if (( before > 0 )); then
      printf '  %-36s %s%10s%s\n' "$name" "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + before ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=xcode_archives bytes=$before"
    fi
    return 0
  fi

  section "$name"
  printf '  %sWARNING: archives are your App Store submission records.%s\n' "$C_RED" "$C_RESET"
  printf '  Location: %s\n' "$p"
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
  if (( before == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=xcode_archives reason=empty"
    return 0
  fi

  if ! confirm "Delete Xcode Archives?"; then
    log DECLINE "category=xcode_archives size_bytes=$before"
    return 0
  fi

  # Second prompt: require the literal string DELETE even under --yes.
  printf '  %sType DELETE (all caps) to confirm:%s ' "$C_RED" "$C_RESET"
  local confirm_text=""
  read -r confirm_text || confirm_text=""
  if [[ "$confirm_text" != "DELETE" ]]; then
    printf '  aborted (did not type DELETE)\n'
    log DECLINE "category=xcode_archives stage=double_prompt"
    return 0
  fi

  cleanup_xcode_archives || {
    log ERROR "category=xcode_archives rc=$?"
    return 0
  }

  local after freed
  after="$(du_safe "$p")"
  freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=xcode_archives freed_bytes=$freed"
}

category_ios_sim() {
  # No meaningful size metric here — xcrun decides what to delete.
  run_category "iOS Simulators" "unavailable simulator devices (runtimes you uninstalled)" \
    "-" cleanup_ios_sim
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
      zsh -c 'pkill -f "GradleDaemon|KotlinCompileDaemon" 2>/dev/null; true'
  fi

  local rc=0
  run_cmd "rm -rf ~/.gradle/caches" \
    zsh -c 'rm -rf "$HOME/.gradle/caches"' || rc=$?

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
    zsh -c 'rm -rf "$HOME/.android/build-cache"'
}

cleanup_expo_metro() {
  # ~/.expo is user-level state; some of it is caches, some is auth.
  # Safer: wipe the cache subdir only, not the whole ~/.expo.
  local rc=0
  run_cmd "rm -rf ~/.expo/cache" \
    zsh -c 'rm -rf "$HOME/.expo/cache"' || rc=$?
  run_cmd "rm -rf /tmp/metro-*"      zsh -c 'rm -rf /tmp/metro-*(N)' || rc=$?
  run_cmd "rm -rf /tmp/haste-map-*"  zsh -c 'rm -rf /tmp/haste-map-*(N)' || rc=$?
  run_cmd "rm -rf /tmp/react-*"      zsh -c 'rm -rf /tmp/react-*(N)' || rc=$?
  return $rc
}

cleanup_pip_cache() {
  have pip3 || have pip || { log SKIP "category=pip_cache reason=tool_not_installed"; return 0; }
  if have pip3; then
    run_cmd "pip3 cache purge" pip3 cache purge
  else
    run_cmd "pip cache purge"  pip cache purge
  fi
}

cleanup_trash() {
  run_cmd "rm -rf ~/.Trash/*" \
    zsh -c 'rm -rf "$HOME/.Trash/"*(DN)'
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
  local total=0 p
  for p in "$HOME/.expo/cache" /tmp/metro-* /tmp/haste-map-* /tmp/react-*; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done
  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Expo / Metro" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=expo_metro bytes=$total"
    fi
    return 0
  fi
  section "Expo / Metro"
  printf '  ~/.expo/cache, /tmp/metro-*, /tmp/haste-map-*, /tmp/react-*\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=expo_metro reason=empty"
    return 0
  fi
  if ! confirm "Clean this?"; then
    log DECLINE "category=expo_metro size_bytes=$total"
    return 0
  fi
  cleanup_expo_metro || { log ERROR "category=expo_metro rc=$?"; return 0; }
  local after=0
  for p in "$HOME/.expo/cache" /tmp/metro-* /tmp/haste-map-* /tmp/react-*; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done
  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=expo_metro freed_bytes=$freed"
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
    run_cmd "rm -rf ~/.cache/uv" zsh -c 'rm -rf "$HOME/.cache/uv"'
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
  local p=""
  if have pip3; then p="$(pip3 cache dir 2>/dev/null || true)"
  elif have pip; then p="$(pip cache dir 2>/dev/null || true)"
  fi
  [[ -z "$p" ]] && p="-"
  run_category "pip cache" "$(have pip3 && echo pip3 || echo pip) cache" "$p" cleanup_pip_cache
}

category_trash() {
  run_category "Trash" "~/.Trash" "$HOME/.Trash" cleanup_trash
}

# ── cleanup functions: app caches, temp, dev dotcaches ───

# category_app_caches — iterates ~/Library/Caches immediate children,
# applies literal-name denylist + prefix-pattern denylist, and special-cases
# Google/ with an Android Studio running-process check.
# This is the single allowed exception to the "no dynamic rm -rf" rule:
#   - Parent is hardcoded ($HOME/Library/Caches)
#   - Iteration is over immediate children only (no ** recursion)
#   - Every candidate is checked against a hardcoded denylist first
#   - The deletion target is the matched child's resolved absolute path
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

  # Returns 0 (denied) if the child name matches a literal deny entry or a
  # prefix pattern; returns 1 (allowed) otherwise.
  # Special sentinel "Google" is NOT in this list — handled separately below.
  _app_caches_is_denied() {
    local name="$1"
    # Literal match
    local d
    for d in "${DENY_NAMES[@]}"; do
      [[ "$name" == "$d" ]] && return 0
    done
    # Prefix patterns: com.apple.* and *.ShipIt
    [[ "$name" == com.apple.* ]] && return 0
    [[ "$name" == *.ShipIt    ]] && return 0
    return 1
  }

  # ── size: sum du_safe across allowed children (post-denylist) ──────────
  # Glob qualifier (N/) restricts matches to directories only. Top-level files
  # in ~/Library/Caches (profile pictures, INSTALLATION marker, etc.) are user
  # content / app state, not caches — caches are always directories by Apple
  # convention.
  local total=0
  local child name
  for child in "$CACHES_DIR"/*(N/); do
    name="${child:t}"
    # Google/ is special-cased: always count its safe subfolders toward size
    if [[ "$name" == "Google" ]]; then
      local gsub
      for gsub in "$child"/AndroidStudio*(N) "$child/Chrome"; do
        [[ -e "$gsub" ]] && total=$(( total + $(du_safe "$gsub") ))
      done
      continue
    fi
    _app_caches_is_denied "$name" && continue
    total=$(( total + $(du_safe "$child") ))
  done

  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "macOS app caches" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=app_caches bytes=$total"
    fi
    return 0
  fi

  section "macOS app caches"
  printf '  ~/Library/Caches — immediate children (denylist-filtered)\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=app_caches reason=empty"
    return 0
  fi

  if ! confirm "Clean this?"; then
    log DECLINE "category=app_caches size_bytes=$total"
    return 0
  fi

  # ── cleanup ────────────────────────────────────────────────────────────
  local before="$total" rc=0
  for child in "$CACHES_DIR"/*(N/); do
    name="${child:t}"

    # Special case: Google/ — sub-iterate with Android Studio check
    if [[ "$name" == "Google" ]]; then
      # Check if Android Studio is running
      if pgrep -f '^/Applications/Android Studio.app/Contents/MacOS/' >/dev/null 2>&1; then
        printf '  %sWARNING:%s Android Studio is running. Close it before clearing its caches; skipping Google/AndroidStudio*/\n' \
          "$C_YELLOW" "$C_RESET"
        log SKIP "category=app_caches reason=android_studio_running entry=Google/AndroidStudio*"
      else
        # Delete each AndroidStudio* child
        local as_sub
        for as_sub in "$child"/AndroidStudio*(N); do
          [[ -e "$as_sub" ]] || continue
          local as_name="${as_sub:t}"
          run_cmd "rm -rf ~/Library/Caches/Google/$as_name" \
            zsh -c "rm -rf ${(q)as_sub}" || rc=$?
        done
      fi
      # Always attempt Google/Chrome (browser HTTP cache, no IDE-lock concern)
      if [[ -e "$child/Chrome" ]]; then
        run_cmd "rm -rf ~/Library/Caches/Google/Chrome" \
          zsh -c "rm -rf ${(q)child}/Chrome" || rc=$?
      fi
      # Any other Google/ child defaults to DENY — do nothing
      continue
    fi

    if _app_caches_is_denied "$name"; then
      log SKIP "category=app_caches reason=denylist entry=$name"
      continue
    fi

    run_cmd "rm -rf ~/Library/Caches/$name" \
      zsh -c "rm -rf ${(q)child}" || rc=$?
  done

  # ── measure freed ─────────────────────────────────────────────────────
  local after=0
  for child in "$CACHES_DIR"/*(N/); do
    name="${child:t}"
    if [[ "$name" == "Google" ]]; then
      local gsub2
      for gsub2 in "$child"/AndroidStudio*(N) "$child/Chrome"; do
        [[ -e "$gsub2" ]] && after=$(( after + $(du_safe "$gsub2") ))
      done
      continue
    fi
    _app_caches_is_denied "$name" && continue
    after=$(( after + $(du_safe "$child") ))
  done

  local freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  if (( rc != 0 )); then
    report_failed_cleanup app_caches "$rc" "$freed"
    return 0
  fi
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=app_caches freed_bytes=$freed"
}

cleanup_temp_parent() {
  # cleanup_temp_parent <parent-dir>
  # Deletes user-owned entries older than 7 days via find; never removes parent.
  local parent="$1"
  local me
  me="$(id -un)"
  run_cmd "find $parent -mindepth 1 -maxdepth 1 -user $me -mtime +7 -exec rm -rf {} +" \
    zsh -c "find ${(q)parent} -mindepth 1 -maxdepth 1 -user ${(q)me} -mtime +7 -exec rm -rf {} +"
}

_temp_size_parent() {
  # echo bytes of user-owned entries older than 7 days in parent dir
  local parent="$1"
  [[ -d "$parent" ]] || { echo 0; return; }
  local me
  me="$(id -un)"
  local kb=""
  kb="$( (find "$parent" -mindepth 1 -maxdepth 1 -user "$me" -mtime +7 -print0 2>/dev/null \
        | xargs -0 /usr/bin/du -sk 2>/dev/null || true) \
        | /usr/bin/awk '{s+=$1} END{print s+0}')"
  echo "$(( ${kb:-0} * 1024 ))"
}

category_temp() {
  local tmp_dir="/tmp"
  local user_tmp="${TMPDIR:-}"
  user_tmp="${user_tmp%/}"
  # Resolve /tmp -> /private/tmp on macOS for consistent comparison.
  # readlink returns a relative path ("private/tmp") on macOS, so prepend / if needed.
  if [[ -L "$tmp_dir" ]]; then
    local resolved
    resolved="$(readlink "$tmp_dir")"
    [[ "$resolved" != /* ]] && resolved="/$resolved"
    tmp_dir="$resolved"
  fi

  # Size: sum >7-day user-owned entries across both parents
  local total=0 sz
  sz="$(_temp_size_parent "$tmp_dir")"
  total=$(( total + sz ))
  if [[ -n "$user_tmp" && "$user_tmp" != "$tmp_dir" ]]; then
    sz="$(_temp_size_parent "$user_tmp")"
    total=$(( total + sz ))
  fi

  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Temp directories" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=temp bytes=$total"
    fi
    return 0
  fi

  section "Temp directories"
  printf '  /tmp and $TMPDIR — user-owned entries older than 7 days\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=temp reason=empty"
    return 0
  fi

  if ! confirm "Clean this?"; then
    log DECLINE "category=temp size_bytes=$total"
    return 0
  fi

  local rc=0
  cleanup_temp_parent "$tmp_dir" || rc=$?
  if [[ -n "$user_tmp" && "$user_tmp" != "$tmp_dir" ]]; then
    cleanup_temp_parent "$user_tmp" || rc=$?
  fi

  if (( rc != 0 )); then
    printf '  %sERROR%s cleanup returned rc=%d (continuing)\n' "$C_RED" "$C_RESET" "$rc"
    log ERROR "category=temp rc=$rc"
    return 0
  fi

  local after=0
  sz="$(_temp_size_parent "$tmp_dir")"
  after=$(( after + sz ))
  if [[ -n "$user_tmp" && "$user_tmp" != "$tmp_dir" ]]; then
    sz="$(_temp_size_parent "$user_tmp")"
    after=$(( after + sz ))
  fi

  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=temp freed_bytes=$freed"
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

  # Size: sum du_safe across all extant entries
  local total=0 p
  for p in "${DEV_DOTCACHE_PATHS[@]}"; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done

  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Dev dotfolder caches" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=dev_dotcaches bytes=$total"
    fi
    return 0
  fi

  section "Dev dotfolder caches"
  printf '  Hardcoded cache subpaths under ~/ (m2, pub, nuget, sbt, terraform, zig, etc.)\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=dev_dotcaches reason=empty"
    return 0
  fi

  if ! confirm "Clean this?"; then
    log DECLINE "category=dev_dotcaches size_bytes=$total"
    return 0
  fi

  local before="$total" rc=0
  for p in "${DEV_DOTCACHE_PATHS[@]}"; do
    if [[ ! -e "$p" ]]; then
      # Strip $HOME prefix for a readable relative path in the log
      local rel="${p#$HOME/}"
      log SKIP "category=dev_dotcaches reason=missing entry=~/$rel"
      continue
    fi
    local rel="${p#$HOME/}"
    run_cmd "rm -rf ~/$rel" zsh -c "rm -rf ${(q)p}" || rc=$?
  done

  local after=0
  for p in "${DEV_DOTCACHE_PATHS[@]}"; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done

  local freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  if (( rc != 0 )); then
    report_failed_cleanup dev_dotcaches "$rc" "$freed"
    return 0
  fi
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=dev_dotcaches freed_bytes=$freed"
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
  have xcrun && run_cmd "xcrun simctl shutdown all (best-effort)" \
    xcrun simctl shutdown all || true
  run_cmd "rm -rf ~/Library/Developer/CoreSimulator/Caches/*" \
    zsh -c 'rm -rf "$HOME/Library/Developer/CoreSimulator/Caches/"*(DN)'
}
category_coresimulator_caches() {
  if (( ! SCAN_ONLY )) && pgrep -x Simulator >/dev/null 2>&1; then
    section "CoreSimulator caches"
    printf '  %sSimulator.app is running. Close it and re-run.%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=coresimulator_caches reason=app_running app=Simulator"
    return 0
  fi
  run_category "CoreSimulator caches" \
    "iOS Simulator dyld closures, regenerated on next sim boot" \
    "$HOME/Library/Developer/CoreSimulator/Caches" cleanup_coresimulator_caches
}

cleanup_coresimulator_logs() {
  run_cmd "rm -rf ~/Library/Logs/CoreSimulator/*" \
    zsh -c 'rm -rf "$HOME/Library/Logs/CoreSimulator/"*(DN)'
}
category_coresimulator_logs() {
  if (( ! SCAN_ONLY )) && pgrep -x Simulator >/dev/null 2>&1; then
    section "CoreSimulator logs"
    printf '  %sSimulator.app is running. Close it and re-run.%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=coresimulator_logs reason=app_running app=Simulator"
    return 0
  fi
  run_category "CoreSimulator logs" \
    "iOS Simulator runtime and crash logs (~/Library/Logs/CoreSimulator)" \
    "$HOME/Library/Logs/CoreSimulator" cleanup_coresimulator_logs
}

cleanup_xctest_xcpg_devices() {
  local rc=0
  run_cmd "rm -rf ~/Library/Developer/XCTestDevices/*" \
    zsh -c 'rm -rf "$HOME/Library/Developer/XCTestDevices/"*(DN)' || rc=$?
  run_cmd "rm -rf ~/Library/Developer/XCPGDevices/*" \
    zsh -c 'rm -rf "$HOME/Library/Developer/XCPGDevices/"*(DN)' || rc=$?
  return $rc
}
category_xctest_xcpg_devices() {
  local total=0 p
  for p in "$HOME/Library/Developer/XCTestDevices" "$HOME/Library/Developer/XCPGDevices"; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done
  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Xcode test/playground devices" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=xctest_xcpg_devices bytes=$total"
    fi
    return 0
  fi
  if pgrep -x Xcode >/dev/null 2>&1; then
    section "Xcode test/playground devices"
    printf '  %sXcode is running. Close it and re-run.%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=xctest_xcpg_devices reason=app_running app=Xcode"
    return 0
  fi
  section "Xcode test/playground devices"
  printf '  ~/Library/Developer/{XCTestDevices,XCPGDevices} — recreated on next test/preview run\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=xctest_xcpg_devices reason=empty"
    return 0
  fi
  if ! confirm "Clean this?"; then
    log DECLINE "category=xctest_xcpg_devices size_bytes=$total"
    return 0
  fi
  cleanup_xctest_xcpg_devices || { log ERROR "category=xctest_xcpg_devices rc=$?"; return 0; }
  local after=0
  for p in "$HOME/Library/Developer/XCTestDevices" "$HOME/Library/Developer/XCPGDevices"; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done
  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=xctest_xcpg_devices freed_bytes=$freed"
}

cleanup_xcode_dt_cache() {
  run_cmd "rm -rf ~/Library/Caches/com.apple.dt.Xcode/*" \
    zsh -c 'rm -rf "$HOME/Library/Caches/com.apple.dt.Xcode/"*(DN)'
}
category_xcode_dt_cache() {
  if (( ! SCAN_ONLY )) && pgrep -x Xcode >/dev/null 2>&1; then
    section "Xcode app cache"
    printf '  %sXcode is running. Close it and re-run.%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=xcode_dt_cache reason=app_running app=Xcode"
    return 0
  fi
  run_category "Xcode app cache" \
    "~/Library/Caches/com.apple.dt.Xcode (separate from DerivedData)" \
    "$HOME/Library/Caches/com.apple.dt.Xcode" cleanup_xcode_dt_cache
}

cleanup_xcode_device_logs() {
  run_cmd "rm -rf ~/Library/Developer/Xcode/DeviceLogs/*" \
    zsh -c 'rm -rf "$HOME/Library/Developer/Xcode/DeviceLogs/"*(DN)'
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
      zsh -c 'rm -rf "$HOME/Library/Caches/org.swift.swiftpm"'
  fi
}
category_swiftpm() {
  run_category "SwiftPM cache" "~/Library/Caches/org.swift.swiftpm" \
    "$HOME/Library/Caches/org.swift.swiftpm" cleanup_swiftpm
}

cleanup_clangd_index() {
  run_cmd "rm -rf ~/.cache/clangd" \
    zsh -c 'rm -rf "$HOME/.cache/clangd"'
}
category_clangd_index() {
  run_category "clangd index" "~/.cache/clangd, re-indexed on next open" \
    "$HOME/.cache/clangd" cleanup_clangd_index
}

cleanup_ccache() {
  have ccache || { log SKIP "category=ccache reason=tool_not_installed"; return 0; }
  run_cmd "ccache --clear" ccache --clear
}
category_ccache() {
  run_category "ccache" "compiler cache, refilled on miss" \
    "$HOME/Library/Caches/ccache" cleanup_ccache
}

cleanup_cargo_registry() {
  local rc=0
  run_cmd "rm -rf ~/.cargo/registry/cache" \
    zsh -c 'rm -rf "$HOME/.cargo/registry/cache"' || rc=$?
  run_cmd "rm -rf ~/.cargo/registry/src" \
    zsh -c 'rm -rf "$HOME/.cargo/registry/src"' || rc=$?
  return $rc
}
category_cargo_registry() {
  local total=0 p
  for p in "$HOME/.cargo/registry/cache" "$HOME/.cargo/registry/src"; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done
  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Cargo registry" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=cargo_registry bytes=$total"
    fi
    return 0
  fi
  section "Cargo registry"
  printf '  ~/.cargo/registry/{cache,src} — re-downloaded on next build\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=cargo_registry reason=empty"
    return 0
  fi
  if ! confirm "Clean this?"; then
    log DECLINE "category=cargo_registry size_bytes=$total"
    return 0
  fi
  cleanup_cargo_registry || { log ERROR "category=cargo_registry rc=$?"; return 0; }
  local after=0
  for p in "$HOME/.cargo/registry/cache" "$HOME/.cargo/registry/src"; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done
  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=cargo_registry freed_bytes=$freed"
}

cleanup_go_caches() {
  local rc=0
  have go || { log SKIP "category=go_caches reason=tool_not_installed"; return 0; }
  run_cmd "go clean -modcache" go clean -modcache || rc=$?
  run_cmd "go clean -cache"    go clean -cache || rc=$?
  return $rc
}
category_go_caches() {
  if ! have go; then
    if (( ! SCAN_ONLY )); then
      section "Go caches"
      printf '  %sgo not installed, skipping%s\n' "$C_DIM" "$C_RESET"
    fi
    log SKIP "category=go_caches reason=tool_not_installed"
    return 0
  fi
  local mod_path build_path total=0 p
  mod_path="$(go env GOMODCACHE 2>/dev/null || true)"
  build_path="$(go env GOCACHE 2>/dev/null || true)"
  if [[ -z "$mod_path" ]]; then
    if (( ! SCAN_ONLY )); then
      section "Go caches"
      printf '  %sgo env GOMODCACHE returned empty, skipping%s\n' "$C_YELLOW" "$C_RESET"
    fi
    log SKIP "category=go_caches reason=tool_error key=GOMODCACHE"
    return 0
  fi
  if [[ -z "$build_path" ]]; then
    if (( ! SCAN_ONLY )); then
      section "Go caches"
      printf '  %sgo env GOCACHE returned empty, skipping%s\n' "$C_YELLOW" "$C_RESET"
    fi
    log SKIP "category=go_caches reason=tool_error key=GOCACHE"
    return 0
  fi
  for p in "$mod_path" "$build_path"; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done
  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Go caches" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=go_caches bytes=$total"
    fi
    return 0
  fi
  section "Go caches"
  printf '  GOMODCACHE=%s\n' "$mod_path"
  printf '  GOCACHE=%s\n' "$build_path"
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=go_caches reason=empty"
    return 0
  fi
  if ! confirm "Clean this?"; then
    log DECLINE "category=go_caches size_bytes=$total"
    return 0
  fi
  cleanup_go_caches || { log ERROR "category=go_caches rc=$?"; return 0; }
  local after=0
  for p in "$mod_path" "$build_path"; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done
  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=go_caches freed_bytes=$freed"
}

cleanup_composer() {
  have composer || { log SKIP "category=composer reason=tool_not_installed"; return 0; }
  run_cmd "composer clear-cache" composer clear-cache
}
category_composer() {
  run_category "Composer cache" "PHP Composer package cache" \
    "$HOME/Library/Caches/composer" cleanup_composer
}

cleanup_sccache() {
  have sccache || { log SKIP "category=sccache reason=tool_not_installed"; return 0; }
  run_cmd "sccache --stop-server (best-effort)" sccache --stop-server || true
  run_cmd "rm -rf ~/Library/Caches/Mozilla.sccache" \
    zsh -c 'rm -rf "$HOME/Library/Caches/Mozilla.sccache"'
}
category_sccache() {
  run_category "sccache" "Mozilla sccache disk cache (server stopped first)" \
    "$HOME/Library/Caches/Mozilla.sccache" cleanup_sccache
}

cleanup_bazel() {
  if have bazel; then
    run_cmd "bazel shutdown (best-effort)" bazel shutdown || true
  fi
  local rc=0 p partial=0
  for p in "/private/var/tmp/_bazel_${USER:-$(id -un)}" "$HOME/Library/Caches/bazel"; do
    [[ -d "$p" ]] || continue
    local rel
    case "$p" in
      "$HOME"/*) rel="~/${p#$HOME/}" ;;
      *) rel="$p" ;;
    esac
    run_cmd "rm -rf $rel" zsh -c "rm -rf ${(q)p}" || { rc=$?; partial=1; }
  done
  if (( partial )); then
    printf '  %sWARNING:%s Bazel cache partially deleted — daemon or IDE held file locks.\n' "$C_RED" "$C_RESET"
    printf '           Close your IDE, then re-run: %sbazel shutdown && rm -rf /private/var/tmp/_bazel_%s%s\n' \
      "$C_BOLD" "${USER:-$(id -un)}" "$C_RESET"
    log WARN "category=bazel partial_delete=true"
  fi
  return $rc
}
category_bazel() {
  if ! have bazel; then
    if (( ! SCAN_ONLY )); then
      section "Bazel cache"
      printf '  %sbazel not installed, skipping%s\n' "$C_DIM" "$C_RESET"
    fi
    log SKIP "category=bazel reason=tool_not_installed"
    return 0
  fi
  local total=0 p
  for p in "/private/var/tmp/_bazel_${USER:-$(id -un)}" "$HOME/Library/Caches/bazel"; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done
  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Bazel cache" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=bazel bytes=$total"
    fi
    return 0
  fi
  section "Bazel cache"
  printf '  /private/var/tmp/_bazel_%s and ~/Library/Caches/bazel\n' "$USER"
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=bazel reason=empty"
    return 0
  fi
  if ! confirm "Clean this?"; then
    log DECLINE "category=bazel size_bytes=$total"
    return 0
  fi
  cleanup_bazel || { log ERROR "category=bazel rc=$?"; return 0; }
  local after=0
  for p in "/private/var/tmp/_bazel_${USER:-$(id -un)}" "$HOME/Library/Caches/bazel"; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done
  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=bazel freed_bytes=$freed"
}

# ── Container VMs (Tier 2 umbrella) ──
#
# NEVER rm a VM disk image file — corrupts the VM. Always use the tool's CLI.
# --include-volumes flag (off by default) gates Docker/Podman volume pruning.

_VM_PRUNED=0  # set by _vm_cleanup_one: 1 only when the prune was confirmed and succeeded
_vm_cleanup_one() {
  # _vm_cleanup_one <tool-name> <disk-image-path> <prune-cmd...>
  local tool="$1" disk="$2"; shift 2
  local before=0 after=0
  _VM_PRUNED=0
  [[ -e "$disk" ]] && before=$(du_safe "$disk")
  if (( SCAN_ONLY )); then
    if (( before > 0 )); then
      printf '  %-36s %s%10s%s\n' "Container VM: $tool" "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + before ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
    fi
    return 0
  fi
  printf '  %s%s%s — disk: %s, image size: %s%s%s\n' \
    "$C_BOLD" "$tool" "$C_RESET" "$disk" "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
  if ! confirm "Prune $tool?"; then
    log DECLINE "category=container_vms tool=$tool size_bytes=$before"
    return 0
  fi
  local rc=0
  run_cmd "$tool prune: $*" "$@" || rc=$?
  [[ -e "$disk" ]] && after=$(du_safe "$disk")
  if (( rc != 0 )); then
    printf '  %sERROR%s %s prune returned rc=%d\n' "$C_RED" "$C_RESET" "$tool" "$rc"
    log ERROR "category=container_vms tool=$tool rc=$rc"
    return 0
  fi
  _VM_PRUNED=1
  local freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  printf '  %s→ %s pruned, freed %s%s\n' "$C_GREEN" "$tool" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=container_vms tool=$tool freed_bytes=$freed"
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
  local any=0 rc=0

  if have docker && docker info >/dev/null 2>&1; then
    any=1
    if (( INCLUDE_VOLUMES )); then
      _vm_cleanup_one docker \
        "$HOME/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw" \
        docker system prune -a -f --volumes
    else
      _vm_cleanup_one docker \
        "$HOME/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw" \
        docker system prune -a -f
    fi
    # Reclaim helper container actually shrinks Docker.raw on host.
    # Only after a confirmed, successful prune — never in --scan or on decline.
    if (( ! SCAN_ONLY && _VM_PRUNED )); then
      run_cmd "docker reclaim-space helper" \
        docker run --rm --privileged --pid=host docker/desktop-reclaim-space || true
    fi
  else
    log SKIP "category=container_vms tool=docker reason=tool_not_installed"
  fi

  if have orb; then
    any=1
    _vm_cleanup_one orbstack "$HOME/.orbstack/data/data.img" \
      docker builder prune -a -f
  else
    log SKIP "category=container_vms tool=orbstack reason=tool_not_installed"
  fi

  if have colima; then
    any=1
    _vm_cleanup_one colima "$HOME/.colima/_lima/colima/diffdisk" \
      colima prune
    # Colima downloaded rootfs/ISO image cache
    if [[ -d "$HOME/.colima/_cache" ]]; then
      local col_sz=$(du_safe "$HOME/.colima/_cache")
      if (( col_sz > 0 )); then
        if (( SCAN_ONLY )); then
          printf '  %-36s %s%10s%s\n' "Colima download cache" "$C_YELLOW" "$(human_size "$col_sz")" "$C_RESET"
          SCAN_TOTAL=$(( SCAN_TOTAL + col_sz ))
          SCAN_COUNT=$(( SCAN_COUNT + 1 ))
        elif confirm "Clean Colima download cache (~/.colima/_cache)?"; then
          local col_rc=0
          run_cmd "rm -rf ~/.colima/_cache/*" zsh -c 'rm -rf "$HOME/.colima/_cache/"*(DN)' || col_rc=$?
          if (( col_rc )); then
            log ERROR "category=container_vms tool=colima_cache rc=$col_rc"
            rc=$col_rc
          else
            local col_after=$(du_safe "$HOME/.colima/_cache")
            local col_freed=$(( col_sz - col_after ))
            (( col_freed < 0 )) && col_freed=0
            TOTAL_FREED=$(( TOTAL_FREED + col_freed ))
            printf '  %s→ Colima cache cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$col_freed")" "$C_RESET"
            log CLEAN "category=container_vms tool=colima_cache freed_bytes=$col_freed"
          fi
        fi
      fi
    fi
    # fstrim inside the VM releases blocks; restart needed for full reclaim.
    if (( ! SCAN_ONLY )); then
      run_cmd "colima ssh fstrim" colima ssh -- sudo fstrim -a || true
      printf '  %s(restart Colima with `colima stop && colima start` for full reclaim)%s\n' \
        "$C_DIM" "$C_RESET"
    fi
  else
    log SKIP "category=container_vms tool=colima reason=tool_not_installed"
  fi

  if have limactl; then
    any=1
    _vm_cleanup_one lima "$HOME/.lima/_cache" limactl prune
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
      _vm_cleanup_one podman "$podman_disk" podman system prune -a -f --volumes
    else
      _vm_cleanup_one podman "$podman_disk" podman system prune -a -f
    fi
  else
    log SKIP "category=container_vms tool=podman reason=tool_not_installed"
  fi

  if (( ! SCAN_ONLY && any == 0 )); then
    printf '  %sno container tools installed, skipping%s\n' "$C_DIM" "$C_RESET"
  fi
  return $rc
}

# ── Browser caches (Tier 2) ──
#
# Per-browser hardcoded top-level + literal-allowlist profile glob + hardcoded
# leaf cache subpaths. Cookies, history, login data, and other site storage
# are explicitly NOT touched. Skip-if-running per browser to avoid disk_cache
# index corruption.

_browser_clean_chromium() {
  # _browser_clean_chromium <browser-key> <pgrep-path-pattern> <user-data-dir>
  local key="$1" pgpat="$2" udir="$3"
  if [[ ! -d "$udir" ]]; then
    log SKIP "category=browser_caches browser=$key reason=tool_not_installed"
    return 0
  fi
  if (( ! SCAN_ONLY )) && pgrep -f "$pgpat" >/dev/null 2>&1; then
    printf '  %s%s is running, skipping its caches.%s\n' "$C_YELLOW" "$key" "$C_RESET"
    log SKIP "category=browser_caches browser=$key reason=app_running"
    return 0
  fi
  local -a leaves=(
    "Cache/Cache_Data"
    "Code Cache"
    "GPUCache"
    "Service Worker/CacheStorage"
    "Service Worker/ScriptCache"
    "DawnGraphiteCache"
    "DawnWebGPUCache"
  )
  # Top-level (not per-profile) shader caches — Chromium gpu/graphite/skia.
  local -a top_leaves=(
    "GrShaderCache"
    "GraphiteDawnCache"
    "ShaderCache"
  )
  local before=0 after=0 prof leaf target
  # Compute size across (Default + Profile *) × per-profile leaves
  for prof in "$udir"/Default(N/) "$udir"/Profile\ *(N/); do
    for leaf in "${leaves[@]}"; do
      target="$prof/$leaf"
      [[ -e "$target" ]] && before=$(( before + $(du_safe "$target") ))
    done
  done
  # Add top-level shader cache sizes
  for leaf in "${top_leaves[@]}"; do
    target="$udir/$leaf"
    [[ -e "$target" ]] && before=$(( before + $(du_safe "$target") ))
  done
  if (( before == 0 )); then
    log SKIP "category=browser_caches browser=$key reason=empty"
    return 0
  fi
  if (( SCAN_ONLY )); then
    printf '  %-36s %s%10s%s\n' "Browser: $key" "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
    SCAN_TOTAL=$(( SCAN_TOTAL + before ))
    SCAN_COUNT=$(( SCAN_COUNT + 1 ))
    return 0
  fi
  printf '  %s%s%s — size: %s%s%s\n' "$C_BOLD" "$key" "$C_RESET" \
    "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
  if ! confirm "Clean $key caches?"; then
    log DECLINE "category=browser_caches browser=$key size_bytes=$before"
    return 0
  fi
  local rc=0
  for prof in "$udir"/Default(N/) "$udir"/Profile\ *(N/); do
    for leaf in "${leaves[@]}"; do
      target="$prof/$leaf"
      [[ -e "$target" ]] || continue
      run_cmd "rm -rf <profile>/$leaf" zsh -c "rm -rf ${(q)target}" || rc=$?
    done
  done
  for leaf in "${top_leaves[@]}"; do
    target="$udir/$leaf"
    [[ -e "$target" ]] || continue
    run_cmd "rm -rf <browser>/$leaf" zsh -c "rm -rf ${(q)target}" || rc=$?
  done
  (( rc == 0 )) || { log ERROR "category=browser_caches browser=$key rc=$rc"; return $rc; }
  for prof in "$udir"/Default(N/) "$udir"/Profile\ *(N/); do
    for leaf in "${leaves[@]}"; do
      target="$prof/$leaf"
      [[ -e "$target" ]] && after=$(( after + $(du_safe "$target") ))
    done
  done
  for leaf in "${top_leaves[@]}"; do
    target="$udir/$leaf"
    [[ -e "$target" ]] && after=$(( after + $(du_safe "$target") ))
  done
  local freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  printf '  %s→ %s freed %s%s\n' "$C_GREEN" "$key" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=browser_caches browser=$key freed_bytes=$freed"
}

_browser_clean_safari() {
  local cdir="$HOME/Library/Containers/com.apple.Safari/Data/Library/Caches/com.apple.Safari"
  if [[ ! -d "$cdir" ]]; then
    log SKIP "category=browser_caches browser=safari reason=tool_not_installed"
    return 0
  fi
  if (( ! SCAN_ONLY )) && pgrep -x Safari >/dev/null 2>&1; then
    printf '  %sSafari is running, skipping its caches.%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=browser_caches browser=safari reason=app_running"
    return 0
  fi
  local before; before=$(du_safe "$cdir")
  if (( before == 0 )); then
    log SKIP "category=browser_caches browser=safari reason=empty"
    return 0
  fi
  if (( SCAN_ONLY )); then
    printf '  %-36s %s%10s%s\n' "Browser: Safari" "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
    SCAN_TOTAL=$(( SCAN_TOTAL + before ))
    SCAN_COUNT=$(( SCAN_COUNT + 1 ))
    return 0
  fi
  printf '  %sSafari%s — size: %s%s%s\n' "$C_BOLD" "$C_RESET" \
    "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
  if ! confirm "Clean Safari caches?"; then
    log DECLINE "category=browser_caches browser=safari size_bytes=$before"
    return 0
  fi
  local rc=0
  run_cmd "rm -rf <safari cache>/*" zsh -c "rm -rf ${(q)cdir}/*(DN)" || rc=$?
  (( rc == 0 )) || { log ERROR "category=browser_caches browser=safari rc=$rc"; return $rc; }
  local after; after=$(du_safe "$cdir")
  local freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  printf '  %s→ Safari freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=browser_caches browser=safari freed_bytes=$freed"
}

_browser_clean_firefox() {
  local root="$HOME/Library/Caches/Firefox/Profiles"
  if [[ ! -d "$root" ]]; then
    log SKIP "category=browser_caches browser=firefox reason=tool_not_installed"
    return 0
  fi
  if (( ! SCAN_ONLY )) && { pgrep -x firefox >/dev/null 2>&1 || pgrep -f '^/Applications/Firefox.app/Contents/MacOS/' >/dev/null 2>&1; }; then
    printf '  %sFirefox is running, skipping its caches.%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=browser_caches browser=firefox reason=app_running"
    return 0
  fi
  local -a ff_leaves=("cache2" "startupCache")
  local before=0 after=0 prof leaf target
  for prof in "$root"/*.default-release(N/) "$root"/*.default(N/) "$root"/*.dev-edition-default(N/); do
    for leaf in "${ff_leaves[@]}"; do
      target="$prof/$leaf"
      [[ -e "$target" ]] && before=$(( before + $(du_safe "$target") ))
    done
  done
  if (( before == 0 )); then
    log SKIP "category=browser_caches browser=firefox reason=empty"
    return 0
  fi
  if (( SCAN_ONLY )); then
    printf '  %-36s %s%10s%s\n' "Browser: Firefox" "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
    SCAN_TOTAL=$(( SCAN_TOTAL + before ))
    SCAN_COUNT=$(( SCAN_COUNT + 1 ))
    return 0
  fi
  printf '  %sFirefox%s — size: %s%s%s\n' "$C_BOLD" "$C_RESET" \
    "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
  if ! confirm "Clean Firefox caches?"; then
    log DECLINE "category=browser_caches browser=firefox size_bytes=$before"
    return 0
  fi
  local rc=0
  for prof in "$root"/*.default-release(N/) "$root"/*.default(N/) "$root"/*.dev-edition-default(N/); do
    for leaf in "${ff_leaves[@]}"; do
      target="$prof/$leaf"
      [[ -e "$target" ]] || continue
      run_cmd "rm -rf <profile>/$leaf" zsh -c "rm -rf ${(q)target}" || rc=$?
    done
  done
  (( rc == 0 )) || { log ERROR "category=browser_caches browser=firefox rc=$rc"; return $rc; }
  for prof in "$root"/*.default-release(N/) "$root"/*.default(N/) "$root"/*.dev-edition-default(N/); do
    for leaf in "${ff_leaves[@]}"; do
      target="$prof/$leaf"
      [[ -e "$target" ]] && after=$(( after + $(du_safe "$target") ))
    done
  done
  local freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  printf '  %s→ Firefox freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=browser_caches browser=firefox freed_bytes=$freed"
}

# Generic Chromium-class desktop-app cache cleaner.
# Used by VS Code, Cursor, Discord, etc. — apps that bundle Electron and use
# the same Chromium cache leaf names under a single per-app base directory.
# Same exception shape as the Slack handler: hardcoded base × hardcoded leaves.
_browser_clean_electron() {
  local slug="$1" display="$2" pgrep_pat="$3" base="$4"
  if [[ ! -d "$base" ]]; then
    log SKIP "category=browser_caches browser=$slug reason=tool_not_installed"
    return 0
  fi
  if (( ! SCAN_ONLY )) && pgrep -f "$pgrep_pat" >/dev/null 2>&1; then
    printf '  %s%s is running, skipping its caches.%s\n' "$C_YELLOW" "$display" "$C_RESET"
    log SKIP "category=browser_caches browser=$slug reason=app_running"
    return 0
  fi
  local -a leaves=(
    "Cache"
    "Code Cache"
    "GPUCache"
    "Service Worker"
    "DawnGraphiteCache"
    "DawnWebGPUCache"
    "CachedData"
  )
  case "$slug" in
    vscode|vscode_insiders|cursor|windsurf|devin|devin_next)
      # Завантажені архіви розширень; встановлені розширення зберігаються окремо.
      leaves+=("CachedExtensionVSIXs")
      ;;
  esac
  case "$slug" in
    devin|devin_next)
      # Зберігаємо стан вебзастосунків і розмов нових редакторів.
      leaves=("${(@)leaves:#Service Worker}")
      ;;
  esac
  local before=0 after=0 leaf target
  for leaf in "${leaves[@]}"; do
    target="$base/$leaf"
    [[ -e "$target" ]] && before=$(( before + $(du_safe "$target") ))
  done
  if (( before == 0 )); then
    log SKIP "category=browser_caches browser=$slug reason=empty"
    return 0
  fi
  if (( SCAN_ONLY )); then
    printf '  %-36s %s%10s%s\n' "App cache: $display" "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
    SCAN_TOTAL=$(( SCAN_TOTAL + before ))
    SCAN_COUNT=$(( SCAN_COUNT + 1 ))
    return 0
  fi
  printf '  %s%s%s — size: %s%s%s\n' "$C_BOLD" "$display" "$C_RESET" \
    "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
  if ! confirm "Clean $display caches?"; then
    log DECLINE "category=browser_caches browser=$slug size_bytes=$before"
    return 0
  fi
  local rc=0
  for leaf in "${leaves[@]}"; do
    target="$base/$leaf"
    [[ -e "$target" ]] || continue
    run_cmd "rm -rf <$slug>/$leaf" zsh -c "rm -rf ${(q)target}" || rc=$?
  done
  (( rc == 0 )) || { log ERROR "category=browser_caches browser=$slug rc=$rc"; return $rc; }
  for leaf in "${leaves[@]}"; do
    target="$base/$leaf"
    [[ -e "$target" ]] && after=$(( after + $(du_safe "$target") ))
  done
  local freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  printf '  %s→ %s freed %s%s\n' "$C_GREEN" "$display" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=browser_caches browser=$slug freed_bytes=$freed"
}

# Slack 5.x stores Chromium-style caches under its sandbox container.
# Same Chromium leaf list as the other browsers (single profile, no iteration).
_browser_clean_slack() {
  local base="$HOME/Library/Containers/com.tinyspeck.slackmacgap/Data/Library/Application Support/Slack"
  if [[ ! -d "$base" ]]; then
    log SKIP "category=browser_caches browser=slack reason=tool_not_installed"
    return 0
  fi
  if (( ! SCAN_ONLY )) && pgrep -f '^/Applications/Slack.app/Contents/MacOS/' >/dev/null 2>&1; then
    printf '  %sSlack is running, skipping its caches.%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=browser_caches browser=slack reason=app_running"
    return 0
  fi
  local -a leaves=(
    "Cache"
    "Code Cache"
    "GPUCache"
    "Service Worker"
    "DawnGraphiteCache"
    "DawnWebGPUCache"
  )
  local before=0 after=0 leaf target
  for leaf in "${leaves[@]}"; do
    target="$base/$leaf"
    [[ -e "$target" ]] && before=$(( before + $(du_safe "$target") ))
  done
  if (( before == 0 )); then
    log SKIP "category=browser_caches browser=slack reason=empty"
    return 0
  fi
  if (( SCAN_ONLY )); then
    printf '  %-36s %s%10s%s\n' "App cache: Slack" "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
    SCAN_TOTAL=$(( SCAN_TOTAL + before ))
    SCAN_COUNT=$(( SCAN_COUNT + 1 ))
    return 0
  fi
  printf '  %sSlack%s — size: %s%s%s\n' "$C_BOLD" "$C_RESET" \
    "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
  if ! confirm "Clean Slack caches?"; then
    log DECLINE "category=browser_caches browser=slack size_bytes=$before"
    return 0
  fi
  local rc=0
  for leaf in "${leaves[@]}"; do
    target="$base/$leaf"
    [[ -e "$target" ]] || continue
    run_cmd "rm -rf <slack>/$leaf" zsh -c "rm -rf ${(q)target}" || rc=$?
  done
  (( rc == 0 )) || { log ERROR "category=browser_caches browser=slack rc=$rc"; return $rc; }
  for leaf in "${leaves[@]}"; do
    target="$base/$leaf"
    [[ -e "$target" ]] && after=$(( after + $(du_safe "$target") ))
  done
  local freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  printf '  %s→ Slack freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=browser_caches browser=slack freed_bytes=$freed"
}

category_browser_caches() {
  if (( ! SCAN_ONLY )); then
    section "Browser & Electron-app caches"
    printf '  Safari, Chrome, Arc, Edge, Brave, Firefox, Slack,\n'
    printf '  VS Code, VS Code Insiders, Cursor, Windsurf, Devin, Devin - Next, Discord, Teams, Notion — лише кеші.\n'
    printf '  Cookies, history, logins, IndexedDB, and user data are NOT touched.\n'
  fi
  local before_cleaned=$CATEGORIES_CLEANED
  local before_freed=$TOTAL_FREED
  local rc=0
  _browser_clean_safari || rc=$?
  _browser_clean_chromium chrome '^/Applications/Google Chrome.app/Contents/MacOS/' \
    "$HOME/Library/Application Support/Google/Chrome" || rc=$?
  _browser_clean_chromium arc '^/Applications/Arc.app/Contents/MacOS/' \
    "$HOME/Library/Application Support/Arc/User Data" || rc=$?
  _browser_clean_chromium edge '^/Applications/Microsoft Edge.app/Contents/MacOS/' \
    "$HOME/Library/Application Support/Microsoft Edge" || rc=$?
  _browser_clean_chromium brave '^/Applications/Brave Browser.app/Contents/MacOS/' \
    "$HOME/Library/Application Support/BraveSoftware/Brave-Browser" || rc=$?
  _browser_clean_firefox || rc=$?
  _browser_clean_slack || rc=$?
  _browser_clean_electron vscode "VS Code" \
    '^/Applications/Visual Studio Code.app/Contents/MacOS/' \
    "$HOME/Library/Application Support/Code" || rc=$?
  _browser_clean_electron vscode_insiders "VS Code Insiders" \
    '^/Applications/Visual Studio Code - Insiders.app/Contents/MacOS/' \
    "$HOME/Library/Application Support/Code - Insiders" || rc=$?
  _browser_clean_electron cursor "Cursor" \
    '^/Applications/Cursor.app/Contents/MacOS/' \
    "$HOME/Library/Application Support/Cursor" || rc=$?
  _browser_clean_electron windsurf "Windsurf" \
    '^/Applications/Windsurf.app/Contents/MacOS/' \
    "$HOME/Library/Application Support/Windsurf" || rc=$?
  _browser_clean_electron devin "Devin" \
    '^(/Applications|/Users/[^/]+/Applications)/Devin\.app/Contents/' \
    "$HOME/Library/Application Support/Devin" || rc=$?
  _browser_clean_electron devin_next "Devin - Next" \
    '^(/Applications|/Users/[^/]+/Applications)/Devin - Next\.app/Contents/' \
    "$HOME/Library/Application Support/Devin - Next" || rc=$?
  _browser_clean_electron discord "Discord" \
    '^/Applications/Discord.app/Contents/MacOS/' \
    "$HOME/Library/Application Support/discord" || rc=$?
  _browser_clean_electron teams "Microsoft Teams" \
    '^/Applications/Microsoft Teams.app/Contents/MacOS/' \
    "$HOME/Library/Application Support/Microsoft/Teams" || rc=$?
  _browser_clean_electron notion "Notion" \
    '^/Applications/Notion.app/Contents/MacOS/' \
    "$HOME/Library/Application Support/Notion" || rc=$?
  # Count this category as cleaned if any sub-browser produced freed bytes.
  if (( TOTAL_FREED > before_freed )); then
    CATEGORIES_CLEANED=$(( before_cleaned + 1 ))
  fi
  return $rc
}

# ── User-app additions ──

cleanup_apple_music_stream_cache() {
  run_cmd "rm -rf ~/Library/Caches/com.apple.Music/*" \
    zsh -c 'rm -rf "$HOME/Library/Caches/com.apple.Music/"*(DN)'
}
category_apple_music_stream_cache() {
  if (( ! SCAN_ONLY )) && pgrep -x Music >/dev/null 2>&1; then
    section "Apple Music stream cache"
    printf '  %sMusic.app is running. Close it and re-run.%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=apple_music_stream_cache reason=app_running app=Music"
    return 0
  fi
  run_category "Apple Music stream cache" \
    "~/Library/Caches/com.apple.Music — does NOT contain downloaded songs" \
    "$HOME/Library/Caches/com.apple.Music" cleanup_apple_music_stream_cache
}

cleanup_mail_downloads() {
  run_cmd "rm -rf <Mail Downloads>/*" \
    zsh -c 'rm -rf "$HOME/Library/Containers/com.apple.mail/Data/Library/Mail Downloads/"*(DN)'
}
category_mail_downloads() {
  if (( ! SCAN_ONLY )) && pgrep -x Mail >/dev/null 2>&1; then
    section "Mail Downloads"
    printf '  %sMail.app is running. Close it and re-run.%s\n' "$C_YELLOW" "$C_RESET"
    log SKIP "category=mail_downloads reason=app_running app=Mail"
    return 0
  fi
  run_category "Mail Downloads" \
    "extracted attachment copies; originals stay in mailbox .emlx files" \
    "$HOME/Library/Containers/com.apple.mail/Data/Library/Mail Downloads" cleanup_mail_downloads
}

cleanup_diagnostic_reports() {
  local rc=0
  run_cmd "rm -rf ~/Library/Logs/DiagnosticReports/Retired" \
    zsh -c 'rm -rf "$HOME/Library/Logs/DiagnosticReports/Retired"' || rc=$?
  run_cmd "rm -f ~/Library/Logs/DiagnosticReports/*.ips ~/Library/Logs/DiagnosticReports/*.diag" \
    zsh -c 'rm -f "$HOME/Library/Logs/DiagnosticReports/"*.ips(N) "$HOME/Library/Logs/DiagnosticReports/"*.diag(N)' || rc=$?
  if id -Gn | tr ' ' '\n' | grep -qx _analyticsusers; then
    run_cmd "rm -rf /Library/Logs/DiagnosticReports/Retired" \
      zsh -c 'rm -rf /Library/Logs/DiagnosticReports/Retired' || rc=$?
    run_cmd "rm -f /Library/Logs/DiagnosticReports/*.ips /Library/Logs/DiagnosticReports/*.diag" \
      zsh -c 'rm -f /Library/Logs/DiagnosticReports/*.ips(N) /Library/Logs/DiagnosticReports/*.diag(N)' || rc=$?
  else
    log SKIP "category=diagnostic_reports reason=insufficient_perms group=_analyticsusers path=/Library/Logs/DiagnosticReports"
  fi
  return $rc
}
category_diagnostic_reports() {
  local total=0 p
  for p in "$HOME/Library/Logs/DiagnosticReports" "/Library/Logs/DiagnosticReports"; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done
  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Diagnostic reports" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=diagnostic_reports bytes=$total"
    fi
    return 0
  fi
  section "Diagnostic reports"
  printf '  ~/Library/Logs/DiagnosticReports + /Library/Logs/DiagnosticReports (.ips/.diag files)\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=diagnostic_reports reason=empty"
    return 0
  fi
  if ! confirm "Clean this?"; then
    log DECLINE "category=diagnostic_reports size_bytes=$total"
    return 0
  fi
  cleanup_diagnostic_reports || { log ERROR "category=diagnostic_reports rc=$?"; return 0; }
  local after=0
  for p in "$HOME/Library/Logs/DiagnosticReports" "/Library/Logs/DiagnosticReports"; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done
  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=diagnostic_reports freed_bytes=$freed"
}

# ── IDE log accumulation (G3, spec 2026-05-10-gaps) ──
#
# Android Studio creates a per-version log dir under ~/Library/Logs/Google/
# at every minor version and never prunes old ones. JetBrains companion
# path is included for completeness (auto-cleanup-180-day policy can
# fail when products are uninstalled before next-version upgrade).

cleanup_android_studio_logs() {
  local rc=0
  run_cmd "rm -rf ~/Library/Logs/Google" \
    zsh -c 'rm -rf "$HOME/Library/Logs/Google"' || rc=$?
  run_cmd "rm -rf ~/Library/Logs/JetBrains" \
    zsh -c 'rm -rf "$HOME/Library/Logs/JetBrains"' || rc=$?
  return $rc
}

category_android_studio_logs() {
  local total=0 p
  for p in "$HOME/Library/Logs/Google" "$HOME/Library/Logs/JetBrains"; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done
  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Android Studio/IDE logs" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=android_studio_logs bytes=$total"
    fi
    return 0
  fi
  if pgrep -f '^/Applications/Android Studio.app/Contents/MacOS/' >/dev/null 2>&1; then
    section "Android Studio + JetBrains IDE logs"
    printf '  %sAndroid Studio is running. Close it and re-run.%s\n' \
      "$C_YELLOW" "$C_RESET"
    log SKIP "category=android_studio_logs reason=app_running app=AndroidStudio"
    return 0
  fi
  section "Android Studio + JetBrains IDE logs"
  printf '  ~/Library/Logs/Google + ~/Library/Logs/JetBrains (all IDE versions)\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=android_studio_logs reason=empty"
    return 0
  fi
  printf '  Each IDE recreates its log dir on next launch.\n'
  if ! confirm "Clean this?"; then
    log DECLINE "category=android_studio_logs size_bytes=$total"
    return 0
  fi
  cleanup_android_studio_logs || { log ERROR "category=android_studio_logs rc=$?"; return 0; }
  local after=0
  for p in "$HOME/Library/Logs/Google" "$HOME/Library/Logs/JetBrains"; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done
  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=android_studio_logs freed_bytes=$freed"
}

# ── Apple Intelligence + on-device ML (G1, spec 2026-05-10-gaps) ──

cleanup_intelligence_platform() {
  run_cmd "pkill -x intelligenceplatformd (best-effort)" \
    zsh -c 'pkill -x intelligenceplatformd 2>/dev/null; true'
  run_cmd "rm -rf ~/Library/IntelligencePlatform/*" \
    zsh -c 'rm -rf "$HOME/Library/IntelligencePlatform/"*(DN)'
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
  local videos="$HOME/Library/Application Support/com.apple.wallpaper/aerials/videos"
  local thumbs="$HOME/Library/Application Support/com.apple.wallpaper/aerials/thumbnails"
  local total=0
  [[ -e "$videos" ]] && total=$(( total + $(du_safe "$videos") ))
  [[ -e "$thumbs" ]] && total=$(( total + $(du_safe "$thumbs") ))

  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Wallpaper aerials" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=wallpaper_aerials bytes=$total"
    fi
    return 0
  fi

  if pgrep -x ScreenSaverEngine >/dev/null 2>&1; then
    section "Wallpaper aerials (videos + thumbnails)"
    printf '  %sScreensaver is running, skipping (file handles in use).%s\n' \
      "$C_YELLOW" "$C_RESET"
    log SKIP "category=wallpaper_aerials reason=screensaver_running"
    return 0
  fi
  section "Wallpaper aerials (videos + thumbnails)"
  printf '  ~/Library/Application Support/com.apple.wallpaper/aerials/{videos,thumbnails}\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=wallpaper_aerials reason=empty"
    return 0
  fi
  printf '  Re-downloads automatically on next screensaver activation (requires internet).\n'
  printf '  Manifest index is preserved; only video and thumbnail files are removed.\n'
  if ! confirm "Clean wallpaper aerials?"; then
    log DECLINE "category=wallpaper_aerials size_bytes=$total"
    return 0
  fi
  local rc=0
  run_cmd "rm -rf <aerials>/videos" zsh -c "rm -rf ${(q)videos}" || rc=$?
  run_cmd "rm -rf <aerials>/thumbnails" zsh -c "rm -rf ${(q)thumbs}" || rc=$?
  local after=0
  [[ -e "$videos" ]] && after=$(( after + $(du_safe "$videos") ))
  [[ -e "$thumbs" ]] && after=$(( after + $(du_safe "$thumbs") ))
  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  if (( rc != 0 )); then
    report_failed_cleanup wallpaper_aerials "$rc" "$freed"
    return 0
  fi
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=wallpaper_aerials freed_bytes=$freed"
}

# ── System-state additions (Tier 2) ──

category_tm_local_snapshots() {
  if (( SCAN_ONLY )); then
    if have tmutil; then
      local count
      count="$(tmutil listlocalsnapshots / 2>/dev/null \
               | grep -c '^com.apple.TimeMachine' || true)"
      if (( count > 0 )); then
        printf '  %-36s %s%10s%s\n' "Time Machine ($count snapshots)" "$C_YELLOW" "APFS delta" "$C_RESET"
        SCAN_COUNT=$(( SCAN_COUNT + 1 ))
        log SCAN "category=tm_local_snapshots count=$count"
      fi
    fi
    return 0
  fi
  section "Time Machine local snapshots"
  if ! have tmutil; then
    printf '  %stmutil not found, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=tm_local_snapshots reason=tool_not_installed"
    return 0
  fi
  local count
  count="$(tmutil listlocalsnapshots / 2>/dev/null \
           | grep -c '^com.apple.TimeMachine' || true)"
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
  local before after freed
  before="$(df -k / 2>/dev/null | awk 'NR==2{print $4}')"
  before=${before:-0}
  run_cmd "tmutil thinlocalsnapshots / 999999999999 4" \
    tmutil thinlocalsnapshots / 999999999999 4 \
    || { log ERROR "category=tm_local_snapshots rc=$?"; return 0; }
  after="$(df -k / 2>/dev/null | awk 'NR==2{print $4}')"
  after=${after:-0}
  freed=$(( (after - before) * 1024 ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ thinned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=tm_local_snapshots freed_bytes=$freed"
}

# ── LLM and additional app caches (spec 2026-05-13) ──

cleanup_jetbrains_caches() {
  run_cmd "rm -rf ~/Library/Caches/JetBrains" \
    zsh -c 'rm -rf "$HOME/Library/Caches/JetBrains"'
}

category_jetbrains_caches() {
  run_category "JetBrains IDE caches" \
    "~/Library/Caches/JetBrains — IntelliJ, WebStorm, PyCharm, GoLand, RubyMine, etc. (re-indexed on next IDE launch)" \
    "$HOME/Library/Caches/JetBrains" cleanup_jetbrains_caches
}

cleanup_macos_software_update() {
  run_cmd "rm -rf ~/Library/Caches/com.apple.SoftwareUpdate/*" \
    zsh -c 'rm -rf "$HOME/Library/Caches/com.apple.SoftwareUpdate/"*(DN)'
}

category_macos_software_update() {
  run_category "macOS Software Update cache (per-user)" \
    "~/Library/Caches/com.apple.SoftwareUpdate — leftover update download bundles" \
    "$HOME/Library/Caches/com.apple.SoftwareUpdate" cleanup_macos_software_update
}

cleanup_apple_maps_tiles() {
  local p="$HOME/Library/Containers/com.apple.Maps/Data/Library/Caches/com.apple.Maps/MapTiles"
  run_cmd "rm -rf <Maps>/MapTiles/*" zsh -c "rm -rf ${(q)p}/*(DN)"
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
    "$HOME/Library/Caches/pip"
  )
  local total=0 p sz rel
  for p in "${PATHS[@]}"; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done
  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Python toolchain extras" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=python_extras bytes=$total"
    fi
    return 0
  fi
  section "Python toolchain extras"
  printf '  pre-commit hook venvs, Poetry, pip (XDG path)\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=python_extras reason=empty"
    return 0
  fi
  if ! confirm "Clean this?"; then
    log DECLINE "category=python_extras size_bytes=$total"
    return 0
  fi
  local rc=0
  for p in "${PATHS[@]}"; do
    [[ -e "$p" ]] || continue
    rel="${p/#$HOME/~}"
    run_cmd "rm -rf $rel" zsh -c "rm -rf ${(q)p}" || rc=$?
  done
  local after=0
  for p in "${PATHS[@]}"; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done
  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  if (( rc != 0 )); then
    report_failed_cleanup python_extras "$rc" "$freed"
    return 0
  fi
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=python_extras freed_bytes=$freed"
}

category_node_extras() {
  local -a PATHS=(
    "$HOME/Library/Caches/node-gyp"
    "$HOME/.npm/_logs"
  )
  local total=0 p rel
  for p in "${PATHS[@]}"; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done
  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "Node toolchain extras" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=node_extras bytes=$total"
    fi
    return 0
  fi
  section "Node toolchain extras"
  printf '  ~/Library/Caches/node-gyp, ~/.npm/_logs\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=node_extras reason=empty"
    return 0
  fi
  if ! confirm "Clean this?"; then
    log DECLINE "category=node_extras size_bytes=$total"
    return 0
  fi
  local rc=0
  for p in "${PATHS[@]}"; do
    [[ -e "$p" ]] || continue
    rel="${p/#$HOME/~}"
    run_cmd "rm -rf $rel" zsh -c "rm -rf ${(q)p}" || rc=$?
  done
  local after=0
  for p in "${PATHS[@]}"; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done
  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  if (( rc != 0 )); then
    report_failed_cleanup node_extras "$rc" "$freed"
    return 0
  fi
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=node_extras freed_bytes=$freed"
}

category_claude_cache() {
  local -a paths=(
    "$HOME/.claude/cache"
    "$HOME/.claude/paste-cache"
    "$HOME/.claude/debug"
  )
  # Live Claude Code sessions source ~/.claude/shell-snapshots on every Bash call.
  # The native install runs via ~/.local/bin/claude -> versions/<x.y.z>, so the
  # process name is the version; match "claude" as a path component in argv
  # too, plus the npm build (node .../claude-code/cli.js).
  if pgrep -x claude >/dev/null 2>&1 ||
     pgrep -f '(^|/)claude( |$)|claude-code/cli[.]js' >/dev/null 2>&1; then
    if (( ! SCAN_ONLY )); then
      printf '  %sWARNING:%s Claude Code is running; keeping ~/.claude/shell-snapshots (live sessions depend on it).\n' \
        "$C_YELLOW" "$C_RESET"
    fi
    log SKIP "category=claude_cache reason=app_running entry=shell-snapshots"
  else
    paths+=("$HOME/.claude/shell-snapshots")
  fi
  run_paths_category "Claude Code caches" "claude_cache" \
    "Claude Code CLI temporary caches, paste cache, and shell snapshots (~/.claude)" \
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
    "$HOME/Library/Application Support/nomic.ai/GPT4All"
    "$HOME/pinokio/cache"
  )
  local total=0 p sz rel
  for p in "${LLM_PATHS[@]}"; do
    [[ -e "$p" ]] && total=$(( total + $(du_safe "$p") ))
  done

  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "AI / LLM model caches" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=llm_caches bytes=$total"
    fi
    return 0
  fi

  section "AI / LLM model caches"
  printf '  Ollama, Hugging Face, PyTorch hub, Whisper, LM Studio, GPT4All, Pinokio cache\n'
  printf '  Size: %s%s%s\n' "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
  if (( total == 0 )); then
    printf '  %salready empty, skipping%s\n' "$C_DIM" "$C_RESET"
    log SKIP "category=llm_caches reason=empty"
    return 0
  fi

  # Per-leaf size breakdown — these can be huge; users want to see which.
  for p in "${LLM_PATHS[@]}"; do
    [[ -e "$p" ]] || continue
    sz=$(du_safe "$p")
    (( sz == 0 )) && continue
    rel="${p/#$HOME/~}"
    printf '    %s%-58s%s %s%s%s\n' "$C_DIM" "$rel" "$C_RESET" \
      "$C_DIM" "$(human_size "$sz")" "$C_RESET"
  done

  # Ollama daemon hint — informational, no auto-stop (GUI-app posture).
  if [[ -e "$HOME/.ollama/models" ]] && pgrep -x ollama >/dev/null 2>&1; then
    printf '  %sNote:%s Ollama daemon is running. Quit Ollama.app or run %slaunchctl stop com.ollama.Ollama%s for a clean delete.\n' \
      "$C_YELLOW" "$C_RESET" "$C_BOLD" "$C_RESET"
  fi

  if ! confirm "Clean these LLM caches?"; then
    log DECLINE "category=llm_caches size_bytes=$total"
    return 0
  fi

  local rc=0
  for p in "${LLM_PATHS[@]}"; do
    [[ -e "$p" ]] || continue
    rel="${p/#$HOME/~}"
    run_cmd "rm -rf $rel" zsh -c "rm -rf ${(q)p}" || rc=$?
  done

  local after=0
  for p in "${LLM_PATHS[@]}"; do
    [[ -e "$p" ]] && after=$(( after + $(du_safe "$p") ))
  done
  local freed=$(( total - after ))
  (( freed < 0 )) && freed=0
  if (( rc != 0 )); then
    report_failed_cleanup llm_caches "$rc" "$freed"
    return 0
  fi
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=llm_caches freed_bytes=$freed"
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
    local total_inst=0 inst
    for inst in "${installers[@]}"; do
      [[ "$inst" == /Applications/Install\ macOS\ *.app ]] || continue
      total_inst=$(( total_inst + $(du_safe "$inst") ))
    done
    if (( total_inst > 0 )); then
      printf '  %-36s %s%10s%s\n' "macOS installers" "$C_YELLOW" "$(human_size "$total_inst")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total_inst ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=macos_installers bytes=$total_inst"
    fi
    return 0
  fi
  section "Stale macOS installers"
  printf '  /Applications/Install macOS *.app — 12-15 GB stub installers\n'
  local app name size before=0 after_total=0 cat_freed=0 any=0 rc=0 one_rc
  for app in "${installers[@]}"; do
    # Paranoid re-check that the path matches the literal pattern
    [[ "$app" == /Applications/Install\ macOS\ *.app ]] || continue
    name="${app:t}"
    size="$(du_safe "$app")"
    before=$(( before + size ))
    printf '  %s%s%s — %s%s%s\n' "$C_BOLD" "$name" "$C_RESET" \
      "$C_YELLOW" "$(human_size "$size")" "$C_RESET"
    if confirm "Delete \"$name\"?"; then
      one_rc=0
      run_cmd "rm -rf /Applications/$name" zsh -c "rm -rf ${(q)app}" || one_rc=$?
      if (( one_rc )); then
        log ERROR "category=macos_installers app=\"$name\" rc=$one_rc"
        rc=$one_rc
        continue
      fi
      local after_one=0
      [[ -e "$app" ]] && after_one=$(du_safe "$app")
      local one_freed=$(( size - after_one ))
      (( one_freed < 0 )) && one_freed=0
      cat_freed=$(( cat_freed + one_freed ))
      any=1
      log CLEAN "category=macos_installers app=\"$name\" freed_bytes=$one_freed"
    else
      log DECLINE "category=macos_installers app=\"$name\" size_bytes=$size"
    fi
  done
  if (( any )); then
    TOTAL_FREED=$(( TOTAL_FREED + cat_freed ))
    CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
    printf '  %s→ removed installers, freed %s%s\n' "$C_GREEN" "$(human_size "$cat_freed")" "$C_RESET"
  fi
  return $rc
}

# ── app builds in project folders ────────────────────────
#
# Fourth and last exception to safety rule 1. Every condition is listed in
# specs/app-builds/spec.md § Safety rule exception. The search root is
# hardcoded, output locations are an allowlist, and each path is checked again
# right before it is deleted.

# _app_build_location_ok <path relative to the search root>
# Pure path check: allowed output location and no excluded folder.
# Sets REPLY to the index of the first folder of the output location.
_app_build_location_ok() {
  local rel="$1" part start=0
  local -a parts=("${(@s:/:)rel}")
  local n=${#parts}
  (( n >= 3 )) || return 1
  for part in "${parts[@]}"; do
    case "${part:l}" in
      rnd|node_modules|pods|vendor|deriveddata|intermediates|.git|.claude|.build|.cxx) return 1 ;;
    esac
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

# _app_build_size <build> — echo its size in bytes. du_safe is not used here:
# it cannot handle a newline in a file name.
_app_build_size() {
  local kb=""
  kb="$( (/usr/bin/du -sk "$1" 2>/dev/null || true) | /usr/bin/awk 'NR==1 {print $1}' )"
  echo "$(( ${kb:-0} * 1024 ))"
}

# _app_build_project <root> <build> — print the project name used for grouping,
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
  _app_build_location_ok "$rel" || return 1
  local last=$(( REPLY - 1 ))
  (( last > 2 )) && last=2
  local -a parts=("${(@s:/:)rel}")
  name="${(V)${(j:/:)parts[1,last]}}"
  print -r -- "${name//\"/\\\"}"
}

# _app_builds_delete <root> <project> <kind> <build>...
# Checks each build again, deletes it and records the result. Sets the
# caller's `any` to 1 when a build was deleted without errors.
_app_builds_delete() {
  local root="$1" project="$2" kind="$3"; shift 3
  local p size after one_rc rc=0 freed=0 deleted=0
  for p in "$@"; do
    if ! _app_build_safe "$root" "$p" || ! _app_build_old "$p"; then
      printf '  %skept, changed since it was listed:%s %s\n' \
        "$C_YELLOW" "$C_RESET" "${(V)p#$root/}"
      log SKIP "category=app_builds project=\"$project\" reason=changed"
      continue
    fi
    size="$(_app_build_size "$p")"
    one_rc=0
    if [[ "$kind" == archives ]]; then
      run_cmd "delete archive" /bin/rm -rf -- "$p" || one_rc=$?
    else
      run_cmd "delete build file" /bin/rm -f -- "$p" || one_rc=$?
    fi
    after=0
    [[ -e "$p" ]] && after="$(_app_build_size "$p")"
    (( size > after )) && freed=$(( freed + size - after ))
    if (( one_rc )); then
      rc=$one_rc
    else
      deleted=$(( deleted + 1 ))
    fi
  done

  if (( rc )); then
    report_failed_cleanup "app_builds" "$rc" "$freed"
  elif (( deleted )); then
    TOTAL_FREED=$(( TOTAL_FREED + freed ))
    any=1
    printf '  %s→ cleaned, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
    log CLEAN "category=app_builds project=\"$project\" kind=$kind freed_bytes=$freed"
  fi
  return 0
}

category_app_builds() {
  local root="$HOME/Documents/Projects"
  local p project size mtime day note confirm_text
  local i total=0 file_bytes archive_bytes any=0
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
      size="$(_app_build_size "$p")"
      total=$(( total + size ))
      b_old+=(1)
    elif (( SCAN_ONLY )); then
      continue
    else
      size="$(_app_build_size "$p")"
      b_old+=(0)
    fi
    b_path+=("$p")
    b_size+=("$size")
    if (( ! SCAN_ONLY )); then
      project="$(_app_build_project "$root" "$p")" || project="unknown"
      b_project+=("$project")
      projects+=("$project")
    fi
  done < <(/usr/bin/find -P "$root" \
    \( -type d \( -iname rnd -o -iname node_modules -o -iname Pods -o -iname vendor \
       -o -iname DerivedData -o -iname intermediates -o -iname .git -o -iname .claude \
       -o -iname .build -o -iname .cxx \) -prune \) \
    -o \( -type d -iname '*.xcarchive' -prune -print0 \) \
    -o \( -type f \( -iname '*.apk' -o -iname '*.aab' -o -iname '*.ipa' \) -print0 \) \
    2>/dev/null)

  if (( SCAN_ONLY )); then
    if (( total > 0 )); then
      printf '  %-36s %s%10s%s\n' "App builds" "$C_YELLOW" "$(human_size "$total")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + total ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=app_builds bytes=$total"
    fi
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

  if (( any )); then
    CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  fi
  return 0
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
#   • category_system_maintenance is the only sudo code path; it reclaims no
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
  have xcrun || { log SKIP "category=xcode_previews reason=tool_not_installed"; return 0; }
  run_cmd "xcrun simctl --set previews delete all" \
    xcrun simctl --set previews delete all
}
category_xcode_previews() {
  run_category "SwiftUI Preview simulators" \
    "Xcode preview simulator devices (can be tens of GB); recreated on next preview render" \
    "$HOME/Library/Developer/Xcode/UserData/Previews" cleanup_xcode_previews
}

# Instruments cache — denylisted by the generic ~/Library/Caches sweep
# (com.apple.*), so it needs its own hardcoded-path category.
cleanup_instruments_cache() {
  run_cmd "rm -rf ~/Library/Caches/com.apple.dt.Instruments" \
    zsh -c 'rm -rf "$HOME/Library/Caches/com.apple.dt.Instruments"'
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

# Application & crash logs; regenerated as new events occur.
category_user_logs() {
  run_paths_category "User & crash logs" "user_logs" \
    "App and crash logs; regenerated as new events occur" \
    "$HOME/Library/Logs" \
    "$HOME/Library/Application Support/CrashReporter"
}

# QuickLook thumbnail cache — Apple's own (com.apple.*), so denylisted by the
# generic sweep. Deleted via the trusted qlmanage tool, not rm. Size is read
# from the per-user Darwin cache dir for the freed measurement.
cleanup_quicklook_cache() {
  have qlmanage || { log SKIP "category=quicklook_cache reason=tool_not_installed"; return 0; }
  run_cmd "qlmanage -r cache" qlmanage -r cache
}
category_quicklook_cache() {
  local ql="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null)com.apple.QuickLook.thumbnailcache"
  run_category "QuickLook thumbnails" \
    "Finder/Quick Look thumbnail cache; rebuilt on next preview" \
    "$ql" cleanup_quicklook_cache
}

# User font registration database; rebuilt by fontd. Trusted tool; no rm,
# no sudo. Usually small but legitimate.
cleanup_font_cache() {
  have atsutil || { log SKIP "category=font_cache reason=tool_not_installed"; return 0; }
  run_cmd "atsutil databases -removeUser" atsutil databases -removeUser
}
category_font_cache() {
  run_category "Font cache (user)" \
    "User font registration database; rebuilt by fontd (usually small)" \
    "-" cleanup_font_cache
}

# iOS/iPadOS device backups (Finder/iTunes). UNLIKE every other category these
# are IRREPLACEABLE USER DATA, not cache — for anyone not using iCloud Backup
# this is the only copy of their device. Guarded like Xcode Archives: a
# per-backup listing for informed consent, then a literal-DELETE confirm that
# --yes does NOT bypass. rm target is the hardcoded MobileSync parent + /*.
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
  local b size before=0
  for b in "${backups[@]}"; do
    size="$(du_safe "$b")"
    before=$(( before + size ))
  done

  if (( SCAN_ONLY )); then
    if (( before > 0 )); then
      printf '  %-36s %s%10s%s\n' "iOS device backups" "$C_YELLOW" "$(human_size "$before")" "$C_RESET"
      SCAN_TOTAL=$(( SCAN_TOTAL + before ))
      SCAN_COUNT=$(( SCAN_COUNT + 1 ))
      log SCAN "category=ios_backups bytes=$before"
    fi
    return 0
  fi

  section "iOS device backups"
  printf '  %sWARNING: these are full device backups, NOT a cache. Deletion is permanent%s\n' "$C_RED" "$C_RESET"
  printf '  %sand cannot be undone unless you also back up to iCloud.%s\n' "$C_RED" "$C_RESET"
  local name date
  for b in "${backups[@]}"; do
    size="$(du_safe "$b")"
    name="$(/usr/libexec/PlistBuddy -c "Print :Device Name" "$b/Info.plist" 2>/dev/null)" || true
    [[ -z "$name" ]] && name="${b:t}"
    date="$(/usr/libexec/PlistBuddy -c "Print :Last Backup Date" "$b/Info.plist" 2>/dev/null)" || true
    [[ -z "$date" ]] && date="unknown date"
    printf '  %s%s%s — %s — %s%s%s\n' "$C_BOLD" "$name" "$C_RESET" \
      "$date" "$C_YELLOW" "$(human_size "$size")" "$C_RESET"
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
    zsh -c 'rm -rf "$HOME/Library/Application Support/MobileSync/Backup/"*(DN)' || {
      log ERROR "category=ios_backups rc=$?"
      return 0
    }

  local after=0 freed
  after="$(du_safe "$base")"
  freed=$(( before - after ))
  (( freed < 0 )) && freed=0
  TOTAL_FREED=$(( TOTAL_FREED + freed ))
  CATEGORIES_CLEANED=$(( CATEGORIES_CLEANED + 1 ))
  printf '  %s→ deleted backups, freed %s%s\n' "$C_GREEN" "$(human_size "$freed")" "$C_RESET"
  log CLEAN "category=ios_backups freed_bytes=$freed"
}

# System maintenance — purge inactive RAM and rebuild the Spotlight index.
# Neither reclaims disk (mdutil temporarily uses MORE); kept OUT of the freed
# total. The only sudo code path in the script, so it is fully opt-in. Under
# --dry-run run_cmd prints but never executes, so sudo is never invoked.
category_system_maintenance() {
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

main() {
  log START "dry_run=$DRY_RUN yes=$ASSUME_YES prepare_pnpm=$PREPARE_PNPM scan=$SCAN_ONLY only=${ONLY_CATEGORIES:-none} skip=${SKIP_CATEGORIES:-none}"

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
    printf '  %s(--yes: prompts auto-accepted; Xcode Archives & iOS backups still double-prompt; app builds, sudo & npm upgrades still ask)%s\n' "$C_YELLOW" "$C_RESET"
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
  fi

  # Order: smaller/safer first → bigger dev-tool wins → version audit last.
  # Node / JavaScript
  run_cat "npm_nvm" "node" category_npm_yarn_all_nvm
  run_cat "npm_brew" "node" category_npm_yarn_all_brew
  run_cat "npm" "node" category_npm_cache
  run_cat "yarn" "node" category_yarn_cache
  run_cat "pnpm" "node" category_pnpm_store
  run_cat "bun" "node" category_bun_cache
  run_cat "deno" "node" category_deno_cache
  run_cat "node_extras" "node" category_node_extras

  # Python
  run_cat "uv" "python" category_uv_cache
  run_cat "pip" "python" category_pip_cache
  run_cat "python_extras" "python" category_python_extras

  # Homebrew
  run_cat "brew" "system" category_brew

  # Xcode & iOS
  run_cat "deriveddata" "xcode" category_xcode_derived
  run_cat "archives" "xcode" category_xcode_archives
  run_cat "ios_sim" "xcode" category_ios_sim
  run_cat "coresimulator" "xcode" category_coresimulator_caches
  run_cat "coresimulator_logs" "xcode" category_coresimulator_logs
  run_cat "xctest" "xcode" category_xctest_xcpg_devices
  run_cat "xcode_dt" "xcode" category_xcode_dt_cache
  run_cat "xcode_logs" "xcode" category_xcode_device_logs
  run_cat "xcode_previews" "xcode" category_xcode_previews
  run_cat "xcode_devicesupport" "xcode" category_xcode_devicesupport
  run_cat "xcode_docs" "xcode" category_xcode_docs
  run_cat "instruments" "xcode" category_instruments_cache

  # Mobile Dev
  run_cat "cocoapods" "mobile" category_cocoapods
  run_cat "gradle" "mobile" category_gradle
  run_cat "android_build" "mobile" category_android_build
  run_cat "android_studio_logs" "mobile" category_android_studio_logs
  run_cat "expo_metro" "mobile" category_expo_metro
  run_cat "app_builds" "mobile" category_app_builds

  # Languages & Dev Tools
  run_cat "swiftpm" "dev" category_swiftpm
  run_cat "clangd" "dev" category_clangd_index
  run_cat "ccache" "dev" category_ccache
  run_cat "sccache" "dev" category_sccache
  run_cat "cargo" "dev" category_cargo_registry
  run_cat "go" "dev" category_go_caches
  run_cat "composer" "dev" category_composer
  run_cat "bazel" "dev" category_bazel
  run_cat "jetbrains" "dev" category_jetbrains_caches

  # Containers & VMs
  run_cat "containers" "containers" category_container_vms

  # Browsers & Web Apps
  run_cat "browsers" "browsers" category_browser_caches

  # AI & LLM caches
  run_cat "claude" "ai" category_claude_cache
  run_cat "llm" "ai" category_llm_caches

  # Desktop Apps & Media
  run_cat "adobe" "media,apps" category_adobe_media_cache
  run_cat "desktop_apps" "apps" category_desktop_app_caches

  # Generic Caches, Logs, System Data & User Data
  run_cat "app_caches" "system" category_app_caches
  run_cat "temp" "system" category_temp
  run_cat "dev_dotcaches" "system" category_dev_dotcaches
  run_cat "user_logs" "system" category_user_logs
  run_cat "quicklook" "system" category_quicklook_cache
  run_cat "fonts" "system" category_font_cache
  run_cat "music" "system" category_apple_music_stream_cache
  run_cat "mail_downloads" "system" category_mail_downloads
  run_cat "maps_tiles" "system" category_apple_maps_tiles
  run_cat "diagnostic_reports" "system" category_diagnostic_reports
  run_cat "intelligence_platform" "system" category_intelligence_platform
  run_cat "wallpaper" "system" category_wallpaper_aerials
  run_cat "software_update" "system" category_macos_software_update
  run_cat "timemachine" "system" category_tm_local_snapshots
  run_cat "macos_installers" "system" category_macos_installers
  run_cat "ios_backups" "userdata" category_ios_backups
  run_cat "trash" "system" category_trash

  # Audit checks & system maintenance (skipped in scan-only mode)
  if (( ! SCAN_ONLY )); then
    run_cat "tool_versions" "audit" check_tool_versions
    run_cat "npm_globals" "audit" check_outdated_globals
    run_cat "system_maintenance" "system" category_system_maintenance
  fi

  if (( SCAN_ONLY )); then
    printf '  %-36s %10s\n' "────────────────────────────────────" "───────────"
    printf '  %-36s %s%10s%s\n' "Total Reclaimable" "$C_GREEN$C_BOLD" "$(human_size "$SCAN_TOTAL")" "$C_RESET"
    printf '\n  Found reclaimable space in %d categories.\n' "$SCAN_COUNT"
    printf '  Run without --scan to clean interactively, or use --only <key> / --skip <key>.\n'
    log SCAN_END "reclaimable_total=$SCAN_TOTAL categories_found=$SCAN_COUNT"
    return 0
  fi

  printf '\n%s── Summary ────────────────────%s\n' "$C_BOLD" "$C_RESET"
  printf '  Freed %s%s%s across %d categories\n' \
    "$C_GREEN" "$(human_size "$TOTAL_FREED")" "$C_RESET" "$CATEGORIES_CLEANED"
  printf '  Log:  %s\n' "$LOG_FILE"
  log END "freed_total=$TOTAL_FREED categories_cleaned=$CATEGORIES_CLEANED"
}

main
