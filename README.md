# mac-cleaner

Interactive macOS developer-cache cleaner. One zsh script that walks every common dev cache on your Mac, shows you its size, and asks `y/N` before deleting anything.

No daemons, no config, no dependencies beyond the tools whose caches it cleans.

## What it cleans

| Category | Path / command |
|---|---|
| npm cache | `~/.npm/_cacache` (also swept across **every nvm-installed Node**, catching per-version `.npmrc` overrides) |
| yarn cache | `~/Library/Caches/Yarn` (handles both classic v1 and modern Yarn) |
| pnpm store | `~/Library/pnpm/store` or `~/.pnpm-store` (also offers to remove the orphaned `~/Library/pnpm/store/v3` legacy store left by pnpm 5–8 if pnpm has migrated) |
| Bun cache | `~/.bun/install/cache` (`bun pm cache rm`) |
| Deno cache | `~/Library/Caches/deno` (`deno clean`) |
| uv cache | `~/.cache/uv` (`uv cache clean`) |
| Homebrew | `brew cleanup -s --prune=all` + `brew autoremove` — downloads of installed packages go too |
| Xcode DerivedData | `~/Library/Developer/Xcode/DerivedData` |
| Xcode Archives | `~/Library/Developer/Xcode/Archives` *(double-prompted: requires typing `DELETE`)* |
| iOS Simulators | `xcrun simctl delete unavailable` |
| Idle simulator data | `xcrun simctl erase <id>` for each simulator that is shut down and holds at least 50 MB *(deletes the apps, logins and files inside; the simulator keeps its name and id; asks once per simulator, also with `--yes`)* |
| Xcode device install copies | `~/Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/Library/Caches/AppInstallationBinaryDeltas` — cached copies of apps that Xcode installed on your devices |
| CocoaPods | `~/Library/Caches/CocoaPods` |
| Gradle | `~/.gradle/caches` *(stops the Gradle/Kotlin daemons first to avoid lock-induced partial deletes)* |
| Android build cache | `~/.android/build-cache` |
| App builds | Finished `.apk`, `.aab`, `.ipa` and `.xcarchive` builds in known output folders inside `~/Documents/Projects` *(asks once per project; xcarchives require typing `DELETE`; `--yes` skips neither; builds from the last 7 days are kept)* |
| Project build folders | Rust `target/debug`, Android `build/intermediates` and `.cxx`, Swift `.build` and `Pods` inside `~/Documents/Projects`, each only next to its project file *(asks once per project; `--yes` does not skip that; folders in use and Swift folders with more than a debug build are kept)* |
| Expo / Metro | `~/.expo/cache`, `/tmp/metro-*`, `/tmp/haste-map-*`, `/tmp/react-*` |
| pip cache | `pip3 cache purge` (or `pip cache purge`) |
| Python toolchain extras | `~/.cache/pre-commit`, `~/Library/Caches/pypoetry`, `~/.cache/pypoetry` (and `~/Library/Caches/pip` when pip itself is gone) |
| Node toolchain extras | `~/Library/Caches/node-gyp`, `~/.npm/_logs`, `~/Library/Caches/pnpm` *(the last one stays while a tool started by `pnpm dlx` runs from it)* |
| Trash | `~/.Trash` |
| App caches | `~/Library/Caches/*` immediate children, denylist-filtered (Apple system, sync state, login-bearing apps preserved) |
| Temp dirs | `/tmp` and `$TMPDIR` — your entries older than 7 days; an entry stays if anything in it is newer, locked, read-only, a socket or a pipe; Metro caches in `/tmp` belong to the Expo / Metro row |
| Dev dotcaches | hardcoded `~/.cache/uv`, `~/.bun/install/cache`, `~/.m2/repository`, `~/.nuget/packages`, `~/.ivy2/cache`, `~/.sbt/boot`, `~/.gradle/{wrapper/dists,daemon}`, `~/.terraform.d/plugin-cache`, `~/.cache/zig`, etc. |
| JetBrains IDE caches | `~/Library/Caches/JetBrains` — IntelliJ, WebStorm, PyCharm, GoLand, RubyMine, etc.; re-indexed on next IDE launch |

### System Data categories

Targets the buckets macOS reports as **"System Data"** (System Settings → General → Storage).

| Category | Path / command |
|---|---|
| CoreSimulator caches | `~/Library/Developer/CoreSimulator/Caches` *(skip if Simulator running)* |
| CoreSimulator logs | `~/Library/Logs/CoreSimulator` *(runtime and crash logs; skip if Simulator running)* |
| Xcode test/playground devices | `~/Library/Developer/{XCTestDevices,XCPGDevices}` *(skip if Xcode running)* |
| Xcode app cache | `~/Library/Caches/com.apple.dt.Xcode` *(skip if Xcode running)* |
| Xcode iOS device logs | `~/Library/Developer/Xcode/DeviceLogs` |
| SwiftPM cache | `swift package purge-cache` (fallback `~/Library/Caches/org.swift.swiftpm`) |
| clangd index | `~/.cache/clangd` |
| ccache | `ccache --clear` |
| sccache | `sccache --stop-server` then `~/Library/Caches/Mozilla.sccache` |
| Cargo registry | `~/.cargo/registry/{cache,src}` |
| Go caches | `go clean -modcache && go clean -cache` |
| Composer cache | `composer clear-cache` |
| Bazel cache | `bazel shutdown` then `/private/var/tmp/_bazel_$USER` and `~/Library/Caches/bazel` |
| Container VMs | per-tool prune for Docker / OrbStack / Colima / Lima / Podman + Colima download cache `~/.colima/_cache` *(volumes preserved unless `--include-volumes`)* |
| Browser & Electron-app caches | Safari, Chrome, Arc, Edge, Brave, Firefox, Slack, **VS Code, VS Code Insiders, Cursor, Windsurf, Discord, Microsoft Teams, Notion** — cache subdirs only (Chromium top-level shader caches + Firefox `startupCache` included); cookies/history/logins/IndexedDB preserved *(skip if browser/app running)* |
| Claude Code CLI cache | `~/.claude/{cache,paste-cache,shell-snapshots,debug}` — temporary snapshots and prompt caches |
| Apple Music stream cache | `~/Library/Caches/com.apple.Music` *(skip if Music running; does NOT contain downloaded songs)* |
| Mail Downloads | `~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads` *(skip if Mail running)* |
| Apple Maps tile cache | `~/Library/Containers/com.apple.Maps/Data/Library/Caches/com.apple.Maps/MapTiles` — refetched on next view |
| Diagnostic reports | `.ips`, `.diag` and retired reports in `~/Library/Logs/DiagnosticReports` + `/Library/Logs/DiagnosticReports`; other files there are kept |
| macOS Software Update cache (per-user) | `~/Library/Caches/com.apple.SoftwareUpdate` — leftover update download bundles |
| Time Machine local snapshots | `tmutil thinlocalsnapshots / 999999999999 4` *(removes local 24h restore window; network/external TM unaffected)* |
| **AI / LLM model caches** | Ollama (`~/.ollama/models`), Hugging Face (`~/.cache/huggingface/{hub,datasets,transformers}`), PyTorch (`~/.cache/torch/{hub,kernels}`), Whisper, LM Studio, GPT4All, Pinokio cache — model files only, GPT4All chats are kept; can be the single biggest reclaim category on AI-experimenting machines |
| Stale macOS installers | `/Applications/Install macOS *.app` *(per-installer prompt; 12-15 GB each)* |
| Apple Intelligence platform cache | `~/Library/IntelligencePlatform/` — knowledge graph + per-locale inference artifacts; daemon rebuilds within hours; new in Tahoe 26.x |
| Wallpaper aerials | `~/Library/Application Support/com.apple.wallpaper/aerials/{videos,thumbnails}` — aerial wallpaper videos and thumbnails; re-downloads on next screensaver activation; manifest preserved |
| Android Studio + JetBrains IDE logs | `~/Library/Logs/{Google,JetBrains}` — multi-version log accumulation; each IDE recreates its log dir on next launch |
| SwiftUI Preview simulators | `xcrun simctl --set previews delete all` — preview device set (can be tens of GB); recreated on next preview render |
| Xcode DeviceSupport | `~/Library/Developer/Xcode/{iOS,watchOS,tvOS,visionOS} DeviceSupport` — per-OS-version debug symbols; re-copied from device on next debug session |
| Xcode documentation | `~/Library/Developer/Xcode/{DocumentationCache,DocumentationIndex}` + `~/Library/Developer/Shared/Documentation/DocSets` — re-downloaded on demand |
| Instruments cache | `~/Library/Caches/com.apple.dt.Instruments` — Apple `com.apple.*` cache the generic sweep skips; regenerated on launch |
| Adobe media cache | `~/Library/Application Support/Adobe/Common/Media Cache{, Files}` — Premiere/After Effects/Audition conformed-audio & peak files; rebuilt on project open |
| Desktop app caches | `~/Library/Application Support/Figma/{Desktop,DesktopProfile}` + `Steam/{appcache,steamapps/shadercache}` — cloud-backed render cache & recompilable shaders |
| User & crash logs | contents of `~/Library/Logs` + `~/Library/Application Support/CrashReporter` — regenerated as new events occur; log folders with their own category (CoreSimulator, DiagnosticReports, Google, JetBrains) are left to it |
| QuickLook thumbnails | `qlmanage -r cache` — Finder/Quick Look thumbnail cache; rebuilt on next preview |
| Font cache (user) | `atsutil databases -removeUser` — user font registration DB; rebuilt by fontd |
| **iOS device backups** | `~/Library/Application Support/MobileSync/Backup` — **irreplaceable user data, not a cache**; lists each backup (device, date, size) then requires typing `DELETE`; `--yes` does NOT bypass |

A final **System maintenance** step (opt-in, the only `sudo` in the script) offers `sudo purge` (free inactive RAM) and `sudo mdutil -E /` (rebuild Spotlight index). Neither reclaims disk, so it is kept out of the freed-bytes total.

After cleanup it also runs a **version audit** — checks `npm` / `yarn` / `pnpm` against the registry and lists outdated global npm packages, prompting before any update.

### Manual-only buckets (intentionally NOT scripted)

These are real System Data contributors but the safety/value tradeoff doesn't fit a cleanup script. The supported alternative is listed for each:

- **iCloud Drive cache / "Optimize Mac Storage"** → System Settings → Apple Account → iCloud → Drive → Optimize Mac Storage. Risk of permanent loss of unsynced documents prevents scripting.
- **Photos library derivatives / thumbnails** → quit Photos, then hold ⌥⌘ while opening Photos → Repair Library / Rebuild Thumbnails. Apple's supported rebuild path.
- **Messages attachments / `chat.db`** → Messages → Settings → General → Keep Messages: 30 Days. Risk of irreversible loss if iCloud Messages is off.

## Usage

```bash
./mac-cleaner.sh                   # interactive run
./mac-cleaner.sh --scan            # non-destructive fast scan of all reclaimable caches
./mac-cleaner.sh --list            # list all available categories, keys, and groups
./mac-cleaner.sh --only <cats>     # clean only specified categories/groups (e.g. --only node,uv)
./mac-cleaner.sh --skip <cats>     # skip specified categories/groups (e.g. --skip xcode,trash)
./mac-cleaner.sh --dry-run         # preview only — prints every command, deletes nothing
./mac-cleaner.sh --yes             # auto-accept prompts (Archives & iOS backups still double-prompt; app builds, project build folders and simulator data always ask)
./mac-cleaner.sh --include-volumes # also prune Docker/Podman named volumes (DESTROYS DATA)
./mac-cleaner.sh --help
```

### Filtering categories

You can target specific categories or entire groups using `--only` or `--skip` with comma-separated keys:

- **By key:** `./mac-cleaner.sh --only npm,yarn,pnpm,bun,deno`
- **By group:** `./mac-cleaner.sh --only node,python,ai`
- **Scan specific group:** `./mac-cleaner.sh --scan --only browsers`
- **Skip heavy or sensitive categories:** `./mac-cleaner.sh --skip archives,ios_backups,timemachine`

Run `./mac-cleaner.sh --list` to inspect all keys and group mappings. An unknown or empty value (`--only ""`) is an error, so a script with an unset variable never cleans everything.

### Reading the numbers

- `--scan` sizes all categories at the same time. A row marked `≤` is an upper bound: pnpm and the container tools decide themselves what goes, so these rows have their own sum and are not in the total. The Homebrew row is Homebrew's own estimate. The cache of a running app is shown with a note and is not in the total either: a real run skips it until you close the app.
- `--dry-run` ends with what could be freed. Files that two steps would clean count once.
- After a real run the summary shows the sum of deleted file sizes and the measured change in free disk space. The second number can be smaller: APFS clones and snapshots share disk space.

Категорія `browsers` також охоплює кеші **Devin і Devin - Next** та
`CachedExtensionVSIXs` у **VS Code, VS Code Insiders, Cursor, Windsurf,
Devin і Devin - Next**. Це завантажені архіви розширень; встановлені
розширення залишаються на місці. Архіви за потреби завантажаться повторно.
Перед очищенням закрийте відповідний редактор: запущені програми пропускаються.
Для Devin зберігаються `User`, розмови, `Service Worker`, локальне сховище,
IndexedDB та облікові дані; видаляються лише явно перелічені кеші.
Переглянути обсяг можна командою `./mac-cleaner.sh --scan --only browsers`,
а команди очищення — `./mac-cleaner.sh --dry-run --yes --only browsers`.

For each category during an interactive run:

1. Reports the cache size (skips silently if already empty / tool not installed).
2. Asks `y/N`. Anything other than `y` skips.
3. Deletes, then reports the bytes actually freed.
4. Logs the event to `~/.mac-cleaner.log` (one line per action, with a per-run id).

At the end you get a summary: total bytes freed, number of categories cleaned, and free disk space before and after.

## Safety

- **Nothing is deleted without an explicit prompt.** `--yes` skips the y/N, but the Xcode Archives **and iOS device backups** prompts always require typing the literal string `DELETE`. `--yes` never answers the app builds, project build folders and simulator data prompts.
- **iOS device backups are the only category with irreplaceable user data.** They are guarded with a per-backup listing plus the typed-`DELETE` confirm. Simulator data (apps, logins and files inside idle simulators) and app builds have their own prompts; every other category deletes only regenerable caches.
- **App builds may not be reproducible exactly.** Only files in an allowlist of output folders are offered, such as `builds/`, `build/outputs/` and `app/release/`. Anything tracked by git, outside a git repository, reached through a symlink or inside an `rnd` folder is left alone. Each build is checked again right before it is deleted. An xcarchive may hold the only symbols for reading crash reports, so deleting one requires typing `DELETE`. Full rules: [`specs/app-builds/spec.md`](specs/app-builds/spec.md). Preview: `./mac-cleaner.sh --dry-run --only app_builds`.
- **Project build folders are rebuilt by the project's own tools,** but the next build is slow, and CocoaPods projects need `pod install` first. Release builds, finished apps and mappings are not touched; a Swift `.build` that holds anything besides a debug build stays as a whole. Android intermediates of release builds do go, but not the finished files in `build/outputs`. A folder is left alone if anything in it is tracked by git, if it holds a git repository of its own, or if a running program has it open or changed it in the last 5 minutes. While Docker runs, that includes folders it has open. Programs of other users, such as ones started with `sudo`, cannot be seen. Each folder is checked again right before it is deleted. Full rules: [`specs/project-builds/spec.md`](specs/project-builds/spec.md). Preview: `./mac-cleaner.sh --dry-run --only project_builds`.
- **`sudo` is used in exactly one place** — the opt-in System maintenance step (`purge` / `mdutil`), which reclaims no disk and is excluded from the freed total. Everything else runs as your user.
- `--dry-run` prints every command it *would* run, deletes nothing (including the `sudo` maintenance commands).
- **Graceful abort:** `Ctrl-C`, a closed terminal and `kill` are all caught: the script prints what was freed so far and leaves an `ABORT` line in the log.
- **EOF & pipe safe:** All confirmation prompts safely handle EOF (`ans=""`), preventing unexpected aborts under `set -e` in non-interactive pipelines.
- **In-memory size caching:** Repeated directory size calculations are cached per path within each run to prevent redundant multi-gigabyte disk walks.
- Gradle: the script stops `gradle --stop` (or kills `GradleDaemon` / `KotlinCompileDaemon`) before deleting, because a half-deleted Gradle cache produces broken Android builds. If a delete partially fails, the script tells you loudly and gives you the recovery command.
- Categories never abort the run — a per-category failure logs `ERROR` and the script continues to the next one.
- All actions are logged to `~/.mac-cleaner.log` with a 4-byte run id so you can correlate runs.

## Requirements

- macOS, zsh (default since Catalina).
- The cleaner only touches caches for tools you have installed; missing tools are skipped silently.

## What mac-cleaner cannot reclaim

Some buckets show up in macOS Storage Settings as "System Data" but cannot be safely freed by an unprivileged tool. mac-cleaner deliberately does not touch them.

**APFS purgeable space (~10–80 GB on heavy iCloud/Photos machines).** macOS marks iCloud-synced local copies and Photos derivatives as "purgeable." These appear in `diskutil info` `CapacityInUse` but not in `df` "used". macOS reclaims them automatically under storage pressure; no user CLI can force this without sudo.

**System volume (~12–15 GB), Preboot (~9 GB), Recovery (~1–2 GB).** The sealed read-only OS partition and firmware support volumes. SIP-protected.

**VM/swap (varies).** Root-owned swap files in `/System/Volumes/VM`. Only a reboot reduces them.

**FileVault.** Adds no storage overhead — encryption is in-place at the block level.

**APFS local snapshots.** Covered by the "Time Machine snapshots" category if you have TM configured. If not, no snapshots accumulate.

**Apple Intelligence cryptex weights (~8–13 GB).** Live in SIP-sealed system cryptex volumes (`/System/Library/AssetsV2/com_apple_MobileAsset_UAF_FM_*`). Reclaim requires disabling Apple Intelligence in System Settings; mac-cleaner does not modify this.

**Chrome's Gemini Nano AI weights (~4 GB).** Chrome silently downloads to `~/Library/Application Support/Google/Chrome/OptGuideOnDeviceModel/`. mac-cleaner does not touch this because deletion forces immediate re-download unless the Chrome setting is changed. To remove permanently: open Chrome → Settings → System → On-device AI → Off, then delete the directory once.

## Files

- `mac-cleaner.sh` — the script.
- `~/.mac-cleaner.log` — append-only log of every run.
- `docs/superpowers/` — design spec and implementation plan.
