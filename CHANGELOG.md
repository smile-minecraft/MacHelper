# Changelog

Each release's notes on GitHub come from its section here (`scripts/release.sh`). Add changes under
**Unreleased** as they land, then rename it to the version before releasing.

## [0.9.3]

MacHelper now cleans up its helper and returns fans to automatic control after the app is removed,
hides the unused telemetry switch while adding Report a Problem… and Acknowledgements to the Help
menu, keeps concurrent automatic cleanup triggers to a single run, adds local-only memory
diagnostics for an ongoing investigation, and keeps `system_profiler` timeouts reliable under load.

### Helper & Fans
- **Helper Cleans Up After App Removal**: When the app is removed, the helper now hands fans back to automatic system control, clears its own fan settings, and exits. It acts only after at least 5 consecutive checks (once a minute) fail to find the app and at least 5 minutes have passed. If the app lives on an unmounted external disk, its settings are kept. If the helper cannot confirm that fans were handed back, it keeps its settings and retries on the next check. Previously, dragging the app to the Trash could leave the helper controlling the fans until the next restart.
- **Complete Homebrew Zap**: `brew uninstall --zap` now also removes `/Library/Application Support/MacHelper`.

### Privacy & Help
- **Telemetry Switch Hidden Without an Endpoint**: This release has no server to receive telemetry, so turning on the telemetry switch in Settings previously did not send anything either. When no telemetry endpoint is configured, the switch is now hidden and no events are queued. The onboarding wording has been updated to match.
- **Report a Problem…**: Added to the Help menu. It opens the GitHub issue page prefilled with the app version, build number, macOS version, and chip family, with no other data included.
- **Acknowledgements**: Added to the Help menu so you can read the full license texts for GRDB, Sparkle, swift-argument-parser, and the Cubic 11 font inside the app.
- **Security Policy & Issue Templates**: Added `SECURITY.md` and GitHub issue templates.

### Cleaning
- **Single Concurrent Automatic Cleanup**: When automatic cleanup is triggered at the same time from multiple processes (the background schedule, the CLI, and Run Now in the app), it now runs at most once.
- **External Tool Memory Released**: A small object previously left in memory after each external tool run is now released.
- **Project-Maintained Protected Folder List**: The list of `~/Library` system folders skipped by the uninstaller's leftover scan is now maintained in this project and supplemented with directories present on current macOS. All previously protected Apple folders remain protected.

### Memory Diagnostics
- **Local Memory Growth Reports**: When the app's memory usage grows abnormally (steadily rising by at least 200 MB within 45 minutes, or crossing 1.5 GB and each doubling after that), MacHelper writes a `memory-<UTC>.json` diagnostic file to `~/Library/Logs/MacHelper/`, keeping at most 10 files. Reports stay strictly local and exclude paths, usernames, hostnames, window titles, and process lists. These diagnostics are meant to investigate a memory spike observed earlier; the root cause has not been found yet, and this release does not fix it.

### Monitoring
- **Reliable `system_profiler` Timeouts**: The `system_profiler` timeout is no longer affected by a saturated system background thread pool, so accessory information reads no longer run past their time limit.

### Quality
- **CI & Release Checks**: CI now runs package tests on macOS 15 (Apple Silicon and Intel) and a translation completeness check; CI, the full test suite, and translations are checked before every release.

## [0.9.2]

MacHelper fixes three problems from 0.9.1: large disk scans that seemed to stall on their final
count, GPU temperatures that stayed unavailable until the app was reopened, and wired Logitech
mice listed six times. The menu bar panel also gets one consistent set of margins.

### Disk Analysis
- **Faster Shared-File Attribution (`DiskScanner`)**: Hard-link and APFS clone attribution now computes each file's sort key once instead of rebuilding two full paths on every comparison. Results are unchanged; 200,000 shared files settle in 0.35 s instead of 5 s, and a 3.5-million-file external disk scans in about half the time with a fraction of the CPU.
- **Results No Longer Look Stuck**: After the scanner finishes, the page says it is organizing the results and keeps the final counts while it compares with the previous scan, finds suggestions and saves the scan. The volume capacity and local snapshot summary (`tmutil`, up to 15 s) no longer hold the results back: the page appears first and the capacity fills in when it arrives. Stop still works during this step.

### Monitoring & Accessories
- **GPU Temperature Recovers on Its Own**: A first SMC temperature-key discovery that failed or found no GPU sensors used to be kept until the app was reopened. The app and the background recorder now share one key provider that retries with backoff (30 s, doubling, up to 5 attempts), skips a single unreadable SMC key instead of discarding the whole table, and logs failures under `com.machelper.MacHelper` / `temperature`.
- **Wired Logitech Mice Listed Once**: Devices connected directly over USB (such as G502 X LIGHTSPEED) answer HID++ on every device index, so they appeared six times. MacHelper now probes the HID++ protocol version first and reports a direct-wired device once; Unifying and Bolt receivers still list each paired device.

### Menu Bar Panel
- **Consistent Margins**: Every panel card uses the same 16 pt padding, 12 pt spacing and title style, and the header, tabs, cards and footer share one left edge. Ring gauges (CPU, GPU, SSD, memory) reserve room for their stroke, so they no longer touch the card border; their size is unchanged.

### Localization
- **Five Missing Messages Translated**: Errors for unreadable alert or fan settings, a missing Trash rule, cleaning rules that could not be loaded, and an oversized settings file are now translated into Spanish, Japanese, Korean, Simplified Chinese and Traditional Chinese.

## [0.9.1]

MacHelper adds Finder cut badges, new-folder creation, and a reorganized Tweaks options layout,
while delivering a comprehensive reliability, security, and performance pass across fan control,
system metrics, disk scanning, cleanup, privileged helpers, the SwiftUI interface, and the CLI.

### Tweaks & Finder
- **Finder Cut Badge & Cancel Hint**: Cut files now display a scissor badge in Finder alongside a brief `Esc`-to-cancel hint; stale badges clear on app launch and app switches.
- **New Folder in Finder**: Create a new folder directly in the active Finder window from the Finder context menu or a custom keyboard shortcut.
- **Tweaks Options Layout**: Separated per-tweak options below each toggle with conditional visibility, animated expansion, and a single-active shortcut recorder.
- **Hardened Channels & Event Tap**: Rejected implausible revision jumps (such as `Int64.max`) and system-area paths on the Finder badge notification channel, added exponential backoff on `tapDisabledByUserInput` (secure input), cached `TweakStore` loads by modification time and size, and made `GlobalHotKey` teardown thread-safe.

### Hardware, Metrics & Fan Safety
- **Fail-Closed Fan Control (`SMCKit`, `FanControlEngine`)**: Cached per-fan hardware RPM limits and refused manual writes when limits are unreadable or invalid instead of clamping to 0 RPM; validated SMC key sizes (`1...32`), safe integer conversions, and `fanCount` bounds (`0...16`).
- **Reliable Safety Release & Sleep**: Kept failed `setAutomatic` releases tracked in `commanded` with backoff retries, moved mode-write retry sleeps outside the fan lock, throttled idle automatic polling to 10 s, and made `willSleep` release asynchronous so `IOAllowPowerChange` is never delayed.
- **Mach Port & Lock Contention Fixes (`Metrics`)**: Cached the `mach_host_self()` send right in `CPUSampler` and `MemorySampler` instead of leaking one right per sample; moved `system_profiler` onto a dedicated background queue with a 15 s hard deadline and cached HID properties; moved `ProcessSampler` and `NetworkDetailsSampler` system reads outside locks; optimized `Power`, `Disk`, `Temperatures`, and `WiFi` samplers.

### Disk Analysis, Storage & Cleanup
- **Disk Charts & Saved Scans**: Projected `DiskNode` subtrees into immutable snapshots on the main actor before off-thread Sunburst/Treemap layout, eliminating data races with `detachFromTree()`; showed a loading state while saved scans restore; cached unfiltered `largestFiles` and switched `DiskNode.largestFiles` to a bounded top-k min-heap.
- **Deterministic Scans & Space Reclamation**: Resolved hard-link/clone attribution deterministically after worker completion, read `MHDirEntry` through pointers in the hot loop, reported `ENAMETOOLONG` instead of truncating non-APFS long names, drained `tmutil` pipes concurrently with a 15 s deadline, and ran `VACUUM` + checkpoint in `HistoryStore.clear()` so cleared databases actually shrink on disk.
- **Cleanup Hardening (`CleanEngine`, `PrivilegedOps`)**: Switched `OperationLog` to atomic `O_APPEND` + `flock` writes with 2 MB rotation and tail-first reads (removing the truncating fallback); validated user rules and isolated broken user rule files from built-in rules; added `(dev, ino)` identity checks and large-batch process memos in `CleanExecutor`; unified subprocess hard timeouts; switched `SystemLeftovers` Trash moves to exclusive `renameatx_np(RENAME_EXCL)`; tightened `VSCodeTheme` include boundaries and enforced HTTPS-only `TelemetryPreferences` endpoints.

### Interface & App Stability
- **Lower Redraw & Main-Thread I/O Overhead**: Shared ring-buffer thinning across `OverviewView`, `MonitorView`, and `MonitorPanel`, isolated high-frequency metric cards, cached `HealthModel` scores, moved `MonitorStore` history open and `BackgroundRecording` I/O off `MainActor`, debounced `ThemeStore` saves while caching appearance and Dock icon rendering, and deferred `CodeSigning.currentProcess()` in `HelperDiagnosticsView`.
- **State Guards & Backup Integrity**: Added single-flight and generation guards to orphan removal, collector trashing, `OptimizeModel`, `AutoCleanModel`, `StartupModel`, `FanControlModel`, `FanAutoSwitcher`, and `CableModel`; moved `OperationHistoryModel` and `SettingsBackupView` reads off the main thread with a 4 MB archive limit; stopped `SettingsBackupSections` from swallowing encoding errors with `try?`.

### Command Line & Infrastructure
- **CLI Validation & Tests**: Prevented crashes on negative or overflowing numeric flags (`--top`, `--limit`, `--min-size`, `--depth`, `--bucket`), added `--json` to the remaining 5 subcommands, unified `docker --json` error output, reused `ByteSize.formatted`, shortened single-sample `status` waits, added `truncated` reporting to `report`, merged concurrent `autoclean`/`tweaks` config writes, and added the `CLITests` suite.
- **CI, Scripts & Launchd**: Scoped CI workflow permissions to `contents: read` with `persist-credentials: false`, deduplicated XcodeGen path lookup, made `scripts/l10n/check.py` fail when `.stringsdata` files are missing, improved `release.sh` temp cleanup and `install.sh` quit polling, and configured `KeepAlive` (`SuccessfulExit: false`) for Helper and MonitorAgent launchd plists.

## [0.9.0]

MacHelper speeds up disk scanning, duplicate search, live metrics, history queries, and CLI
commands, unifies animations onto shared **Motion** tokens across the main window, menu bar panel,
and every feature page, expands cleaning rules with running-app owner protection, removes
Homebrew-managed apps through `brew`, and hardens core state machines with seeded property tests.

### Performance
- **Disk Analysis (`DiskScanner`, `ScanCache`)**: Dropped `ATTR_CMNEXT_PRIVATESIZE` from `getattrlistbulk` enumeration and read clone sizes via `getattrlistat` only for files with `cloneRefCount > 1`; replaced nested `CachedNode` JSON with `ScanCache` v2 flat pre-order arrays (`parentIndex` validated on load).
- **Duplicate Search (`DuplicateFinder`)**: Compares files in widening stages (size bucket → inode collapse → 4 KB prefix → first/last 64 KB → full SHA-256) using parallel `open`/`pread` reads with reusable thread-local buffers, and skips cloud-only files.
- **System Metrics (`Metrics`)**: Cached process paths, names, and enclosing apps by pid and kernel start time (`ProcessIdentity`, with 10 s expiry for `exec()` safety), switched CPU and disk samplers to `RUSAGE_INFO_V1`/`RUSAGE_INFO_V2`, reused sampler tables and sysctl buffers, and memoized app display names, HID/GPU names, and IOReport channel metadata.
- **History Storage (`MetricsHistory`)**: Added the `(series, time)` index on `series_sample` (migration v9), moved `processUsage` per-minute aggregation into SQL, batched multi-row inserts, and consolidated `HistoryStore.settings()` into one read transaction.
- **Cleaning Scan & Launch (`CleanScanner`, `ProjectArtifacts`, `AppDelegate`)**: Indexed claimed paths via `ClaimedPaths`, batched `git ls-files` once per repository for project artifact scans, overlapped SMC key discovery and purgeable-space lookups with the rate gap in `machelper status` and `machelper report`, and skipped session services (`UpdaterController`, `FinderMenuChannel`) under non-session launch flags (`--measure-pages`, `--launch-timing`, `--snapshot*`, `--export-*`, `--selftest`, `--tweaks-only`).

### Cleaning & Uninstaller
- **Homebrew Cask Uninstall**: **Uninstall** and `machelper uninstall` now detect Homebrew-managed `.app` artifacts under `Caskroom` and remove the cask via `brew uninstall --cask` (never `--zap`), while leaving user-selected leftovers in MacHelper's Trash flow (`--no-homebrew` stays available as a fallback).
- **Expanded Rules & Deep Clean**: Added rules for Apple services (`apple.siri-suggestions`, `apple.wallpaper-caches`, `apple.media-analysis`, `apple.geod-temp`, `apple.help-cache`, `apple.media-services`, `apple.parsecd`, `apple.python`), common browsers (`browser.zen`, `browser.vivaldi`, `browser.opera`, `browser.opera-gx`, `browser.chromium`, `browser.duckduckgo`, `browser.yandex`, `browser.firefox-developer-edition`, `browser.firefox-nightly`), communication/productivity/office apps (`office.excel-caches`, `office.powerpoint-caches`, `office.outlook-caches`, `office.onenote-caches`, `app.slack-caches`, `app.discord-caches`, `app.teams-caches`, `app.teams-classic-caches`, `app.zoom-caches`, `app.spotify-caches`, `app.notion-caches`, `app.figma-caches`, `app.obsidian-caches`, `app.telegram-caches`, `app.whatsapp-caches`, `app.signal-caches`, `app.postman-caches`), and developer tools (`dev.antigravity`, `dev.cursor`, `dev.windsurf`, `dev.docker-caches`, `dev.jetbrains-caches`, `dev.rustup-downloads`, `app-support.caches`) and a wider `dev.npm` rule that now also covers `_prebuilds`, plus two deep-clean targets for rotated diagnostic records and archived power logs.
- **Database, Offline Media & Running-Owner Protection**: Protected live system SQLite databases (`-wal`/`-shm`), `.timesync` markers, and Spotify offline playlists (`Data` and `Storage`, excluded in both `app.spotify-caches` and `user.caches`, with `app.spotify-caches` marked medium risk and unselected by default). Wildcard rules (`app-support.caches`, `user.caches`, `user.logs`) now skip folders owned by running apps (`RunningOwners`) during both scanning and execution while ignoring generic bundle identifier suffixes.

### Interface & Animations
- Kept incoming main-window and menu bar panel pages opaque during `Motion.pageIn` transitions, clipped transition containers, and honored **Reduce Motion** (`Motion.pageSwitch` drops cross-page animation cleanly, and `FinderHUD` orders out immediately without fading).
- Unified every feature page (**Cable**, **Disk Analysis**, **Health**, **Fan Control**, **Settings**, **Onboarding**, **Permissions**, **Startup**, **Tweaks**, **Alerts**, **Settings Backup**, and `HelperRecoveryBanner`) onto shared `Motion` tokens, placed transitions on conditional views inside persistent containers, removed duplicate animations, updated `TreemapChart` accessibility labels to name the focused folder, and added `DiskChartLayoutTicket` so stale off-thread chart layouts are discarded.

### Cable
- Split the **USB device tree** by physical port. A device plugged into one USB-C port was drawn
  inside its neighbour's branch, because macOS nests every device under the Mac's own root hub: a
  keyboard on port 6 showed up underneath the port-5 dock. Each port now owns a group with its
  device, its hub chain and its rail, and internal root hubs that carry nothing drop out of the
  tree.
- Reworked the connected-port cards into full-width rows: link, power, partner and the devices
  behind the port sit side by side instead of stretching three sparse cards, and the decoded
  e-marker line no longer truncates its labels at the window's width.
- The **No e-marker** notice only warns when the link actually needs an e-marked cable (USB 3/USB4,
  DisplayPort, PCIe, more than 3 A or 60 W). A USB 2 hub or keyboard without one is normal and now
  reads as a quiet note.
- Connected device counts follow the tree as drawn instead of counting the Mac's internal hubs.

### Docs
- Rebuilt the README screenshots on the light **Pixel Day** theme instead of the neutral dark
  graphite look, so the interface tour shows the app's color coding at GitHub's width. The menu bar
  panel pages are drawn through an opaque window: their translucent backdrop used to be saved as a
  16-bit premultiplied bitmap, which read as a black smear once GitHub composited it.
- Added the Cable page to the interface tour in all six READMEs.

### Command Line
- `machelper updates` no longer refreshes Homebrew's catalog on its own. A plain run lists the
  outdated casks from the catalog already on disk in about a second instead of sometimes waiting
  tens of seconds for a background update, and prints a `--refresh` hint in text output when run
  without `--refresh`; pass `--refresh` when you want it to run `brew update` first.
  `machelper report` also stops waiting on an update it used to interrupt after two seconds.
- `machelper uninstall` reports detected Homebrew casks and routes removals through
  `brew uninstall --cask` unless `--no-homebrew` is passed.

### Reliability & Testing
- Extracted explicit value-type state machines with seeded property tests across Monitor, Alerts,
  Cable, Health, Settings Portability, Clean, Fan Control, PrivilegedOps, Permissions, Tweaks,
  and Helper XPC connections.
- Rewrote `SecurityAudit.tool()` timeout enforcement around caller-thread `poll` deadlines and
  pid-scoped watchdogs, resolved `FinderMenuRequest` volume aliases case-insensitively with symlink
  checks, passed `⌘Q`/`⌘W` through in `QuitGuard` if event copying fails, and preserved the last
  Accessibility probe result while re-probing.

## [0.8.2]

MacHelper unifies the **Disk** activity and capacity charts, turns live **Power** history into a
stacked breakdown, smooths menu bar popover opening and tab switches, speeds up per-app **Network**
and **Disk** throughput startup, and removes layout flicker in **Optimize** and **Uninstall**.

### Monitor & Menu Bar
- Replaced the mirrored **Disk** throughput graph with the shared trend chart (`PanelTrendChart`)
  featuring monotone curves, axes, gridlines, range switching (`5 min`, `1 hour`, `24 hours`), and
  hover readouts, and aligned the **Disk capacity history** chart's typography, axis placement, and
  monotone area styling.
- Updated live **Power history** to render as a stacked area chart (`CPU`, `GPU`, and
  `Rest of system`) with per-band values and a combined total (`System` or `Measured`) on hover.
- Smoothed menu bar popover opening by measuring its fitting size before display so it no longer
  resizes mid-animation, switched tab changes to non-overlapping transitions, kept **Disk** and
  **Network** tab models alive across switches to avoid skeleton flashes, snapped chart hover
  readouts to samples, and disabled popover animations when **Reduce motion** is enabled.
- Sped up per-app **Network** and **Disk** activity startup by skipping reverse DNS lookups in
  `nettop` (`-n`), skipping name resolution for idle processes, and taking the initial rate sample
  after a short ~400–450 ms warmup instead of a full polling interval.
- Updated Simplified and Traditional Chinese **Cable** port labels from `端口`/`埠` to `接口`
  (for example, `1 號接口` and `1 号接口`).

### Optimize & Uninstall
- Replaced `ScrollingCenter`'s viewport-height `GeometryReader` + `ScrollView` wrapper with
  `ViewThatFits`, preventing scrollbars from toggling across frames during page-in transitions on
  **Optimize**, and scoped the toolbar search field to the ready state so the start screen no
  longer flashes an unused search box.
- Replaced `UninstallView`'s `HSplitView` with a fixed-hairline split layout matching
  **Optimize** and **Startup Items** to eliminate multi-pass width jumps, anchored the app detail
  header to full width, moved spinner/plan and **Leftovers of Removed Apps** state swaps into
  opacity-faded stacks, and entered the loading state synchronously when selecting a new app.

### Reliability & Testing
- Added automated unit test suites for **Motion** contracts, **SlimeMascot** animation frames,
  offscreen view transitions, and **PanelTrendChart** stacking, included the hosted `MacHelperTests`
  app tests in `make test` and CI, and isolated live-hardware checks behind `MACHELPER_LIVE_TESTS`.

## [0.8.1]

MacHelper fixes the **Finder automation** permission prompt under Hardened Runtime so clicking
**Continue** reliably asks macOS or opens System Settings, repairs broken **Tweaks** actions across
Finder, Mission Control, window buttons, and app lists, removes page-switch and **Optimize**
transition jitter, and fixes scanning size readouts.

### Permissions & Tweaks
- Added the `com.apple.security.automation.apple-events` entitlement to the app and preserved it
  when release builds re-sign after Sparkle, fixing clicking **Continue** on the **Finder
  automation** explanation sheet doing nothing and unblocking the **New file in Finder** shortcut.
- Updated the Finder automation request flow to launch Finder in the background if it is not
  running, open **Privacy & Security → Automation** when previously denied or when macOS declines to
  prompt, and respect choosing **Don't Allow**.
- Fixed right-clicking a file in Finder and choosing **New File** so the new file is created in the
  window's current folder instead of failing on the selected file path.
- Registered the Finder menu URL handler during launch and queued incoming requests until the tweak
  engine starts, so a Finder menu click that launches MacHelper is no longer dropped.
- Fixed **Mission Control** overlay window buttons ignoring the first click while MacHelper is
  inactive, and widened the traffic light button hit strip from `30 pt` to `56 pt` for taller
  toolbar windows.
- Fixed excluded app-list fields in **Tweaks** eating commas on every keystroke by saving when
  editing ends, sharing parsing rules with the CLI.
- Added direct **Allow Finder Control** and **Turn On Finder Extension** actions next to tweaks that
  require them, and refreshed Finder automation status whenever MacHelper becomes active.

### Interface & Scanning
- Switched full-page state transitions in **Optimize**, **Disk Analysis**, and **Uninstall** to
  remove the previous state immediately without fractional scaling, eliminating the stutter and text
  shimmer when returning to the **Optimize** start screen or switching states.
- Computed page content width during the layout pass instead of one update later, eliminating the
  wide-to-narrow reflow jump during sidebar page switches, and removed a duplicate animation on
  restored **Disk Analysis** scans.
- Replaced `"Zero KB"` and inconsistent size formatting with a unified byte-size formatter showing
  `"0 bytes"`, clamping negative or oversized values, following the system locale's decimal
  separator, and handling non-finite rates safely.
- Fixed **Disk Analysis** rescans keeping the previous scan's totals or jumping backwards from
  overlapping progress polls by owning a single poll per scan and clamping counters monotonically.
- Fixed **Uninstall** briefly showing the previous app's leftovers and selected size when switching
  apps, and prevented stale background plan loads from leaving the spinner stuck.

## [0.8.0]

MacHelper adds a **Permissions** tab in Settings with pre-prompt explanations and a floating System
Settings guide, lets you hide the menu bar icon and navigate from a Dock menu, adds an **Actions**
menu and a customizable window toolbar with `⌘F` search, shrinks the main window down to half a
screen (`720 × 520`), and supports `Delete` and drag-and-drop `.app` selection in **Uninstall**
and **Startup Items**.

### Permissions
- Added **Settings → Permissions**, grouping permissions by whether your current setup needs them,
  optional, or not needed right now, with each item's live status, what it is **Used by**, what
  stops working **Without it**, what is **Never accessed**, and a one-click action button.
- Added pre-prompt explanation sheets before macOS asks for Helper installation, **Accessibility**,
  **Finder automation**, or **Notifications**, showing what macOS will display next before
  continuing.
- Added a non-activating floating guide beside System Settings when a manual switch or approval is
  needed (including a draggable MacHelper icon for **Full Disk Access**), closing automatically once
  the grant is detected or when you return to MacHelper.
- Unified permission entry points across the **Welcome Guide** (starting with the Helper step), the
  Helper warning banner, sidebar Helper status, **Optimize**, **Disk Analysis**, **Tweaks**,
  **Alerts**, **Background recording**, **Auto Clean**, and **Settings → Helper**; background tasks
  whose feature is on without an active agent offer **Set Up Again**, and denied notifications offer
  **Open Notification Settings**.
- Updated the **Full Disk Access** privacy note to clarify that file contents are read locally on
  this Mac only when searching for duplicates or previewing a file, and included five-language
  translations (`es`, `ja`, `ko`, `zh-Hans`, `zh-Hant`) for all permission descriptions and guides.

### Dock & Menu Bar
- Added a Dock icon menu with quick access to visible main pages (**Overview**, **Monitor**,
  **Optimize**, **Disk Analysis**, **Uninstall**) and **Settings…**.
- Added **Show MacHelper in the menu bar** at the top of **Settings → Menu Bar**. Switching it off
  hides the menu bar item and closes any open panel while keeping the Dock icon visible (disabling
  the **Dock icon** options that hide it in **Settings → General**) so the app stays reachable;
  settings backups preserve this preference.
- Fixed clicking the menu bar icon while another app is in full-screen mode so the panel opens on
  that Space instead of an off-screen Space.

### Menus, Toolbar & Window
- Added the **Actions** menu between **View** and **Window** for the current page's primary action
  and refresh command (`⌘R`), keeping fixed menu slots across pages.
- Made the window toolbar customizable (**View → Customize Toolbar…**), added **Show Toolbar** and
  **Show Sidebar** to **View**, moved page refresh and **Optimize** actions into the toolbar, and
  moved search fields in **Optimize**, **Disk Analysis** (**Largest Files**), **Uninstall**
  (**Apps**), and **Startup Items** into the toolbar with **Edit → Find…** (`⌘F`) focus.
- Removed the duplicate **Make Interface Bigger** item from **View**; `⌘=` remains in the menu
  while `⌘+` also works with Caps Lock on or from the numeric keypad.
- Reduced the main window minimum size from `980 × 640` to `720 × 520` (half of a 13-inch MacBook
  Air screen) and added narrow layouts across **Overview**, **Monitor**, **Health Check**,
  **Cable**, **Optimize**, **Disk Analysis**, **Uninstall**, and **Startup Items**, with scrolling
  empty states so buttons stay accessible.
- Fixed **Disk Analysis** overflowing a half-screen window when showing a saved scan, and floated
  the Helper warning banner over the detail area so it no longer pushes layouts off-screen while
  VoiceOver continues reading it first.

### Uninstall & Startup Items
- Pressing **Delete** on a selected app or checked leftover item in **Uninstall**, or on a removable
  user agent or switchable system daemon in **Startup Items**, opens the same confirmation dialog as
  its button under the same conditions.
- Dragging a `.app` bundle from Finder onto **Uninstall** switches to **Apps** and selects the
  matching installed app (even when dragging a copy from another location such as a DMG or
  Downloads); apps not installed in an Applications folder are rejected with an inline explanation.

## [0.7.0]

MacHelper adds Universal support for Intel (`x86_64`) Macs alongside Apple Silicon, refines the
**Soft** (neumorphic) theme and **Optimize** navigation with smoother loading, fixes swapped M1 Pro
and M1 Max adapter wattages in **Cable**, and detects Accessibility grants made while the app is
running.

### Universal Mac Support
- MacHelper now builds as a Universal app running natively on Intel (`x86_64`) Macs as well as
  Apple Silicon on macOS 14 or later, and the Homebrew cask no longer requires `arm64`.
- On Intel Macs, temperature readings and fan control use SMC, total system power is read from SMC
  (the Apple-Silicon-only power breakdown is unavailable), `machelper status` and `machelper report`
  include SMC temperatures, dual-GPU Macs report the busiest active GPU, fan control uses tighter
  safety limits (95 °C / 88 °C), and **Cable** includes recommended adapter wattages for Intel
  MacBook Pro and MacBook Air models.
- Intel support has not yet been tested on a physical Intel Mac; if you run into hardware-specific
  issues on Intel, please report them.

### Interface & Optimize
- In the **Soft** (neumorphic) theme, added top padding inside the menu bar panel so the first
  card's top-left highlight is no longer clipped under the tab bar, toned down dark-mode highlights
  and shadows, and widened gaps between narrow fan and power cards.
- On the **Optimize** start screen, **Start Scan** and **Deep Optimize…** now sit side by side at
  equal height; a new **Back to Menu** button in the **Optimize** toolbar and preview/results action
  bars lets you switch between standard and deep optimization without rescanning first.
- Scans start faster and the scanning animation stays smooth during progress updates by moving
  pre-scan checks off the main thread and running the system cleanup preview alongside the rule
  scan.

### Cable
- Fixed swapped recommended adapter wattages for 14-inch and 16-inch M1 Pro and M1 Max MacBook Pro
  models (16-inch is now 140 W and 14-inch is 67 W), so stock 67 W adapters no longer trigger false
  underpowered warnings.

### Tweaks
- Granting Accessibility permission while MacHelper is running is now detected by checking after the
  system notification, when MacHelper becomes active, and every 10 seconds. When macOS needs a
  relaunch to apply the grant, **Tweaks** shows **Restart required** with a **Restart MacHelper**
  button, and `machelper tweaks status` reports `accessibilityRestartRequired`.
- On macOS 27 and later, the grant button and CLI messages name System Settings' renamed **Device
  Control and Data Access** list instead of **Accessibility**.
- Relaunches after changing **Language** or **Import Settings** now wait for MacHelper to quit
  before reopening.

## [0.6.0]

MacHelper adds the read-only **Cable** page for USB-C port specs, charging diagnostics, and
connected devices, introduces the **Tweaks** page for Finder, Dock, window, shortcut, and Mission
Control controls alongside matching CLI commands, and updates **Deep Optimize** so administrator
authentication runs before anything is deleted.

### Cable
- Added **Cable** (`⌘U`) under **This Mac** as a read-only view that needs no Helper; can be
  switched off in **Settings → Features**.
- Shows decoded e-marker ratings for every USB-C and Thunderbolt port: data rate, max current,
  negotiable voltage, **EPR** support, **Active cable** or **Passive cable** type, and latency.
- Diagnoses slow charging and link bottlenecks: underpowered adapters, 3 A or missing-e-marker
  cables capping charging at 60 W, macOS `NotChargingReason` pauses, power shared through a hub or
  display, battery overheating, and USB 3 devices running at USB 2.0 speed.
- Lists Thunderbolt/USB4 devices, the **USB Device Tree** (with hubs and negotiated link speeds),
  and **Displays** (with resolution, refresh rate, and link rate).
- Added `machelper cable` (`status`, `ports`, `devices`, `displays`, and `charging`, each supporting
  `--json`).

### Tweaks
- Added **Tweaks** (`⌘T`) with toggles and options saved to `tweaks.json` (on by default in
  **Settings → Features**), plus `machelper tweaks list|status|enable|disable|set|reset` (with
  `--json`). Most tweaks require Accessibility permission.
- **Finder**: **Cut and paste files in Finder** moves files with `⌘X` / `⌘V` while leaving text
  fields untouched and only arming when items are selected. **New file in Finder** (`⌃⌥N` by
  default, customizable; requires Finder automation) creates files from **Plain text**,
  **Markdown**, **Rich text**, or **Custom extension** templates, adds a sequence number on name
  conflicts, and enters rename immediately. **Finder context menu items** (requires enabling
  MacHelper's Finder extension in System Settings) adds **New File** (with template choices),
  **Copy Path**, **Open in Terminal**, and **Cut** to Finder's right-click menu. **Fit Finder
  column widths** appears as unavailable because Finder does not let Accessibility set column
  widths.
- **Dock & Media**: **Dock icon click action** lets a click on the foreground app's Dock icon
  **Hide app**, **Minimize windows**, or **Cycle windows**. **Block Music auto-launch** closes
  Music as soon as it starts, with an optional replacement app bundle ID.
- **Windows & Shortcuts**: **Traffic light buttons** customizes the close (**Quit app on the last
  window**), minimize (**Hide app**), and zoom (**Fill the screen** without entering full screen,
  or **System zoom**) buttons; holding `⌥` keeps standard macOS behavior, and excluded apps can be
  listed by bundle ID. **Restore minimized windows on ⌘Tab** brings back the last minimized window
  when switching to an app with no visible windows. **Quit shortcut guard** requires holding or
  double-pressing `⌘Q` (and optionally `⌘W`) before closing, with per-app exclusions.
- **Window Management**: **Window list in the menu bar** groups open and minimized windows by app
  with per-window **Show**, **Minimize** / **Restore**, and **Close** actions, per-app **Hide** /
  **Quit** actions, and an optional global shortcut. **Window buttons in Mission Control** adds
  close and minimize buttons to Mission Control thumbnails.
- Added `machelper windows list|focus|minimize|restore|close` (supporting `--json`).

### Deep Optimize
- Clicking **Authorize and Clean…** in **Optimize** now prompts for an administrator password or
  Touch ID before deleting anything; cancelling stops the entire run so no regular items are
  removed either.
- Added **Deep Clean Only…** in the preview action bar when both deep targets and regular items
  are selected, letting you run only the administrator cleanup.

## [0.5.0]

MacHelper adds password-protected **Deep Optimize** for system folders, lets you turn individual
tool modules on or off under **Settings → Features**, introduces the **Neumorphic** (`Soft`) look
and **Soft Clay** theme, and smooths out settings transitions while keeping menu bar CPU usage low.

### Deep Optimize
- Added **Deep Optimize…** below **Start Scan** in **Optimize** to scan and clean system-level
  caches, rotated and compressed logs, diagnostic reports, simulator caches, and week-old temporary
  files that require root privileges.
- All target paths and matching rules are fixed inside the Helper (the app sends only target IDs).
  Scanning and previewing never ask for a password, while deleting prompts for an administrator
  password or Touch ID every time; medium-risk items start unchecked by default.
- Skips symbolic links, hard-linked files, Apple-owned system caches, and items with protected,
  immutable, append-only, data-vault, or SIP flags; never touches APFS or Time Machine snapshots,
  SIP-protected files, or the unified log.
- Requires the updated Helper (protocol v7); when the Helper is missing or outdated, **Deep
  Optimize…** stays disabled and links to **Set Up or Repair the Helper…**.

### Feature Modules
- Added **Settings → Features** with individual switches for all eight tools (**Monitor**, **Health
  Check**, **Fans**, **Optimize**, **Disk Analysis**, **Uninstall**, **Homebrew Updates**, and
  **Startup Items**); **Overview** always remains visible, and every module defaults to on so
  upgrading changes nothing by default.
- Turning a tool off removes it from the sidebar, `⌘1`–`⌘9` menu shortcuts (remaining items keep
  their numbers), the menu bar quick bar, and **Overview** shortcuts; an open hidden page falls
  back to **Overview**.
- Pauses background work for disabled tools while keeping saved settings intact: **Monitor**
  unregisters its background recording agent, **Optimize** pauses scheduled cleanup, **Fans** stops
  polling and returns fans to automatic system control, and **Homebrew Updates** stops update
  checks. Re-enabling **Monitor** or **Optimize** restores saved schedules; **Fans** stays on
  automatic control until switched back.
- Turning off **Fans** (when a manual policy or rules are active) or **Optimize** (when scheduled
  cleanup is on) asks for confirmation first. Simple mode continues to work alongside module
  switches, settings backups include the switches while older backups still import, and **Shortcuts**
  actions for **Optimize** and **Health Check** report when a feature is turned off.

### Neumorphic Theme
- Added the **Soft** shape option, the built-in **Soft Clay** (`builtin.soft`) light and dark
  theme, and the **Neumorphic** preset under **Settings → Appearance**.
- Cards and controls appear raised from the canvas, tracks and wells sit recessed, and buttons
  press from raised to recessed with subtle top-left lighting; in **Soft** shape, **Material** is
  fixed to **Solid** so highlights and shadows stay crisp.

### Motion & Animations
- Fixed option captions and conditional rows in **Settings** cutting in a single frame by keeping
  stable view identity with cross-fade and shared state transitions; with **Reduce Motion** enabled,
  movement drops to a plain fade.
- Audited all animation call sites across the app for **Reduce Motion** compliance and removed
  per-second numeric rolling transitions from menu bar panel readings to avoid extra CPU work.

## [0.4.1]

MacHelper refines surfaces and legibility across Light Mode and Liquid Glass, replaces the separate
first-launch sheets with a single Welcome Guide, and hardens the Helper across Sparkle and manual
DMG updates. AI agents gain a one-shot redacted diagnostic report (`machelper report`), and
opt-in anonymous diagnostics and developer profiling arrive with privacy built in.

### Themes & Surface Materials
- Unified **Appearance** (`System` / `Light` / `Dark`) and **Material** (`Solid` / `Frosted`, now
  the default / `Liquid Glass`) under **Settings → Appearance**, with automatic accessibility
  fallbacks (Reduce Transparency uses Solid; Liquid Glass falls back to Frosted on older macOS
  versions, in Pixel style, or with Increase Contrast).
- Fixed Light Mode Liquid Glass readability in the menu bar panel: selected tab pills, the Quit
  button, cards, chips, icon buttons, chart axes, faint labels (4.5:1 contrast), and untinted text
  now stay legible over both light and dark wallpapers instead of washing out or mixing text inks.
- Added semantic contrast tokens across surfaces and a contrast safety net for custom and imported
  VS Code themes, leaving built-in themes unchanged.
- Redesigned **Settings → Appearance** with Light/Dark/System and Material pickers, fallback notes,
  and theme cards displaying light/dark previews, polarity, and contrast audit status.

### Welcome Guide
- Replaced the three separate first-launch sheets (Full Disk Access, Helper, and agent skill) with
  a unified 6-step interactive **Welcome Guide** covering preferences, a menu bar tour, optional
  permissions, and AI agent skills.
- Replayable anytime from **Help → Welcome Guide…**; existing users who completed any prior
  onboarding sheet are not prompted again on upgrade.

### Helper Reliability & Recovery
- Added seamless Sparkle update handoff and manual DMG update detection so Helper state survives
  app replacement.
- Replaced registration-only checks with verified live XPC liveness monitoring and automatic,
  non-destructive recovery for safe failures.
- Added a clear in-app warning banner with one-click **Repair Helper** and **Open Login Items**
  actions, accurate sidebar status indicators, and deduplicated local notifications when the
  Helper needs attention.

### AI Agent CLI
- Added `machelper report` (`--json` / `--format markdown`) to generate a redacted whole-Mac
  diagnostic report in one call, automatically scrubbing usernames, home paths, hostnames, IP and
  MAC addresses, and external volume names.
- Added structured `suggestedActions` and `availableTools` to JSON reports, `machelper guide
  --json`, and upgraded the built-in Agent Skill to v3.

### Privacy & Performance
- Added optional anonymous usage counts and coarse performance diagnostics, **off by default** under
  **Settings → General → Privacy & Diagnostics**, with zero PII or file paths, a live JSON sample
  payload preview, and immediate erasure of the anonymous ID and pending queue when turned off.
- Added native `OSSignposter` instrumentation on hot paths and `scripts/perf/xctrace-profile.sh`
  for developer performance profiling.

### Documentation & Website
- Revamped the READMEs in all six languages, replaced README screenshots with synthetic demo data
  via `make screenshots`, and redesigned the GitHub Pages site.

## [0.4.0]

MacHelper now moves smoothly: pages and their states fade in instead of cutting over, and on
macOS 26 the controls that float above content use Liquid Glass. Each section of the menu bar
panel sits on its own glass card, the Battery page is redesigned, and with the CPU page open the
panel uses about a fifth of the CPU it did before. Settings explain the Helper in plain words, and
building from source starts with `make setup`.

### Interface
- Switching pages, and moving between a page's states (start, scanning, results), now fades the
  new content in instead of cutting to it. Tab and filter highlights slide to the new choice, and
  the menu bar panel fades in and out. With Reduce Motion, nothing moves; only fades remain.
- On macOS 26 and later, the smooth style uses Liquid Glass for controls that float above content:
  the action bars under lists, tab highlights, header buttons and the main action button. In the
  menu bar panel, each section (gauges, history, cores, details, processes) sits on its own glass
  card. The pixel style and older systems keep their look.
- The menu bar Battery page is redesigned: a drawn battery with the charge in large type and the
  power state, tiles for health, cycle count, temperature and power, the charge history, and
  accessory rows with their own icons and earbud and case levels.

### Performance
- The menu bar panel no longer animates gauges between readings that arrive every second. With
  the CPU or GPU page open, MacHelper used about 40 % of a CPU core and now uses about 8 %; the
  Memory page dropped from about 23 % to 8 % (Release build, 30-second average).
- The Helper's status is asked of macOS at most once a second instead of on every redraw.

### Settings
- The Helper tab says what the Helper is for, shows its status in plain words and offers the one
  next step (set it up, open Login Items or turn it off). The developer tools moved under
  Diagnostics.
- Alerts put each switch on its own row with its threshold below.
- General keeps Check for Updates next to the version, and the background recording and data
  management explanations are shorter.
- The Fans page shows the Helper's status in the interface language.

### Building
- `make setup`, `make open`, `make run` and `make test` cover day-to-day development without
  touching the installed app; `make install` replaces it. Building needs Xcode 26 or later.
- `make run ARGS=--demo-battery` previews the Battery page with simulated readings on a Mac
  without a battery (Debug builds only; nothing is written to the history).

## [0.3.6]

The menu bar Battery page now shows the charge of connected accessories alongside the internal
battery, and the panel's pages can be reordered and switched off. Disk analysis combines filters
in its largest-files list, explains how its scan total relates to the volume's used space and
lists local snapshots. The SSD page shows which apps are reading and writing the disk. Clean gains
rules for Claude Code, Codex and OpenCode, and Auto Clean can run every 30 minutes and clean
expired temporary files.

### Battery
- Connected accessories appear below the internal battery: Bluetooth devices such as a Magic
  Keyboard, Mouse, Trackpad or AirPods, devices that report their charge over USB, and Logitech
  devices behind their wireless receiver. Each row shows the charge with a bar and a charging
  mark, AirPods add the left bud, right bud and charging case, and the accessory with the least
  charge comes first.
- Wired and receiver devices are queried in the background through the battery protocols they
  already speak; nothing is paired or installed, and no input is intercepted.

### Menu bar
- Settings → Menu Bar now lists every panel page with a toggle and up/down buttons, so you choose
  which pages appear and in what order. The last visible page can't be switched off, and a page
  whose hardware this Mac doesn't have stays hidden on its own.

### Disk analysis
- The largest-files list combines filters: a search over the file's name or its full path, a
  minimum size, a kind (video, image, audio, archive, disk image, application, document,
  developer, other) and an age such as unchanged for 90 days. Every set condition must hold; Clear
  Filters returns the full list.
- A full-volume scan now breaks down its total: how much of the space the volume reports as
  used the scan measured, and that the rest is system data or space shared with other APFS
  volumes, not space you can clean. When the scan counted more than the volume reports, the note
  says files changed while it ran; a scan of one folder says its total can't be compared with the
  whole volume's usage.
- Local APFS and Time Machine snapshots are listed with their dates. They share space with the
  volume and macOS manages them, so the list is read-only: no size is invented and nothing is
  offered for deletion.

### SSD
- A new "Disk I/O by app" section ranks apps by the reading and writing the kernel attributes to
  their processes, with each app's rates and its share; the busiest six rows are listed and the
  rest are summed into one. The figures are process counters, not physical disk throughput, and
  the section says so. Processes this user may not inspect are left out and counted in a footnote
  instead of shown as zero, and sampling runs only while the SSD page is open.

### Clean
- New rules cover Claude Code, Codex and OpenCode. Their low-risk files (caches, logs older than
  a week and temporary files) are cleaned by default. Session history from each agent (Claude
  Code transcripts, Codex sessions and OpenCode tool output) is only offered, never preselected,
  and moves to the Trash after a month. The rules do not touch any agent's own program, installed
  plugins, settings or credentials. Every agent rule pauses while the agent itself is running,
  checked freshly before each removal, and a file that changed after the preview, for example from
  a resumed session, is left in place. The rule text is translated into all six languages.

### Auto Clean
- New frequencies: every 30 minutes, hourly and every 3 hours, alongside daily and weekly. The
  background agent now checks every 30 minutes and runs only when your frequency is due. Existing
  schedules migrate to it automatically; a migration that is interrupted or fails is retried on
  the next refresh, and a failure is reported with a Retry button.
- "Clean expired temporary files" is off by default. With it on, entries in your temporary folder
  that are at least seven days old, unchanged and not in use are removed after each scheduled
  clean, either to the Trash or deleted outright depending on your "Move to the Trash instead of
  deleting" setting. Entries the system manages itself, and anything in use or still being written,
  are skipped.

### Documentation
- Every README now opens with a plain definition and adds a section for AI agents and an FAQ; the
  repository adds llms.txt and CITATION.cff.

### Languages
- New text is translated into all six languages.

## [0.3.5]

The menu bar Network page is rebuilt around the numbers that matter, and a new Power page shows
where the power goes, with the fans on the same page.

### Network
- A connection card at the top shows Wi‑Fi or Ethernet, the signal strength with a rating, the
  link rate and the IP address.
- Download and upload each get a large card with the current rate, the five-minute peak and a
  small trend line.
- The traffic chart switches between 5 minutes, 1 hour and 24 hours, and shows the time and both
  rates under the pointer.
- “Traffic by app” lists which apps use the network, with download and upload rates and their
  share, sortable by now, download, upload or total. Helper processes count toward their app.
  The figures come from `nettop` snapshots taken only while the page is open.

### Power
- A new Power tab shows the total power with one bar split by part and a row per part: CPU, GPU,
  Neural Engine and memory where this Mac reports them. Whatever the chip rails do not cover is
  shown as one “Rest of system” share instead of invented per-part numbers.
- The power trend shows the total, CPU and GPU over 5 minutes, and the stored total over 1 hour
  and 24 hours.

### Fans
- The fans moved onto the Power page: a thermometer with the hottest sensor, the fan speed, CPU,
  GPU and SSD temperatures, and fan speed against CPU temperature on one chart with two axes.
- Auto, Quiet, Balanced and Performance can be picked right from the menu bar; the active mode is
  highlighted, and Custom… opens Fan Control.

### Menu bar
- Tabs show their icon above the label when there are more than five, so every tab fits.
- The explanatory footnotes under the SSD and network interface sections are gone.

### Languages
- New text is translated into all six languages.

## [0.3.4]

The menu bar SSD page switches between local disks, the Network page keeps to the system’s primary
interfaces and active tunnels, and Homebrew Updates shows its first result while the index
refreshes.

### SSD
- The SSD tab has a disk menu for the startup disk, its data volume and every other local volume
  mounted under `/Volumes`. Each disk keeps its own capacity figures and its own seven-day
  free-space chart; a disk that is unplugged or cannot be identified is reported instead of
  silently replaced.
- Every disk with a stable identity gets one free-space point an hour. Missing hours stay gaps:
  the chart does not fill in zeroes or join two runs across them. A disk that shares free space
  with other APFS volumes in the same container says so, and the read and write rates below the
  chart are labelled as covering every disk in the Mac.
- Recording follows “Keep recording after MacHelper quits”: with it on, the hourly points continue
  while MacHelper is closed; with it off, they stop when it quits.
- Clearing monitoring history now names the per-disk free-space history, and the SSD page drops
  its stale chart as soon as the clear succeeds.

### Network
- Live download and upload rates work again. The reader behind them stopped at the address
  records macOS writes between interface records; it now steps over those records and reads every
  interface, which also gives the new interface cards their link speed.
- The menu bar Network page is compact: it lists the system primary interfaces and the tunnels
  that are up and running. Each card shows the name, state, one IPv4 address and the link speed;
  IPv6 addresses and MTU stay off the cards.
- A note under the cards says that a primary interface does not prove internet access; when a
  tunnel is listed, a second note says it is not necessarily a VPN. The rates at the top are
  labelled “All interfaces · bytes per second”, separate from each interface’s link speed.

### Monitor
- Switching from 7 days back to Live no longer freezes the window; with a week of minute data it
  could block for about 35 seconds. Live main charts draw from memory at once, and a history range
  keeps the previous chart until its own query finishes, so a late reply cannot replace a newer
  range.
- 24 hours and 7 days average into 5- and 30-minute buckets, so a week of one sensor draws about
  320 points instead of 9,500. A gap still leaves a gap, and a range that holds a single bucket
  shows a visible point instead of an empty chart.

### Homebrew Updates
- The page shows the list from Homebrew’s existing index first and reads app details in the
  background. When the index is older than Homebrew’s own 24-hour window, it refreshes the index
  after that first result and replaces the list when the refresh finishes.
- “Check Again” runs `brew update` first and keeps the previous list on screen while it works.
  Rows are marked as unconfirmed and cannot be updated from the app until their details have been
  read again.
- The time the index was updated and the list’s own age are reported separately: a list read from
  an old index is not presented as current, and “all up to date” is only claimed after this check
  refreshed the index successfully without a warning.

### Optimize
- The Optimize start screen has an Auto Clean card with its on/off state and what the schedule
  does. It opens the existing schedule settings; it never turns the schedule on or starts a clean
  itself.

### Languages
- New and changed text is translated into all six languages.

## [0.3.3]

Pages open with the last result already on screen, the fan presets are step curves, and Homebrew
Updates no longer offers MacHelper itself.

### Speed
- Health Check shows its previous report immediately and refreshes in the background. The first load drops from about 718 ms to 60 ms; switching between 1 hour, 24 hours and 7 days takes 1–2 ms after the first time.
- Disk Analysis restores a location you already opened in about 0.2 ms instead of 818 ms; Uninstall reopens with its app list in 114 ms instead of 683 ms, and Startup Items takes 27 ms instead of 199 ms.
- Caches are bounded: health reports (3 periods, 60 s), security (5 min), disk trees (2, one after leaving the page), volume figures (8, 60 s), app lists (2 min), startup items (1 min), sensor and process history (6 and 4 selections, 1 min).
- Memory stays at the same level after launch and after visiting six pages; the disk page uses about 245 MB at the same point where it used 654 MB before.

### Fans
- Quiet, Balanced and Performance are step curves now: the fans hold a speed for a few degrees, then climb. Quiet stays below Balanced, which stays below Performance at every temperature.
- Existing custom curves are untouched; an old preset is shown as Custom until you choose a preset again.
- Automatic switching retries after a temporary Helper failure or when the Helper becomes available again.

### Homebrew Updates
- MacHelper no longer appears in its own Homebrew update list, even with “Include apps that update themselves”. The check recognizes the cask that installed the running app, so a stale cask version can’t offer a downgrade.
- Reopening the page shows the previous list at once and refreshes it in the background.

### UI and fixes
- The Optimize filter bar becomes two rows in a narrow window; the Never Clean sheet grows with its content; totals are right-aligned; an empty selection no longer says “0 maintenance tasks”.
- Fan speed values are no longer clipped at large text sizes; full error messages are available on hover or by selecting the text; unsupported fans no longer show an internal strategy string.
- Checkboxes and icon buttons have VoiceOver labels; the health page’s CPU note stays under the CPU list and its columns no longer truncate at large text sizes.
- New text is translated into Traditional Chinese.

## [0.3.2]

MacHelper now tells you about updates instead of installing them silently, shows the update notes in
your language, and the menu bar item finally keeps its full width.

### Updates
- When a background check finds a new version, an **Update to x.y.z** button appears in the sidebar, the menu bar panel and Settings. Clicking it shows what's new and installs the update; nothing is installed without asking.
- MacHelper checks every four hours instead of once a day.
- The update window shows the release notes in the language MacHelper runs in (English, Traditional Chinese, Simplified Chinese, Japanese, Korean or Spanish).
- 0.3.0 and 0.3.1 turned on silent installs at every launch; this version turns that off once.

### Fixes
- The menu bar item no longer gets stuck at its launch width with the readings clipped on both sides. Its width is now measured whenever the items, styles, labels or font change.
- Disk analysis: the side panel's tabs (Contents, Largest, Duplicates, Changes, Suggestions) were cut off in English and other longer languages. The panel is a little wider, and when the names still don't fit, the tabs become a menu with the full names.

### Documentation
- A new README with the slime animation and screenshots of the app, in all six languages.

## [0.3.1]

A guided Helper setup, smoother slime animation, clearer chart warning lines, and a sunburst that
opens the folder you click.

### Helper
- A setup guide walks through installing the Helper, allowing it in System Settings → General → Login Items & Extensions, and confirms it answers. It appears once on first launch (after Full Disk Access) and from “Set up Helper…” in the sidebar whenever the Helper is off.

### Mascot
- Taps, double-clicks, cleanup and health celebrations are real hops now: crouch, rise, hang, fall and land.
- Hands rise and lower over a couple of frames, and hovering gives a short wave.
- Frames no longer stutter: the animation timer samples the middle of each frame instead of its edge.

### Charts
- Warning-line labels sit at the right end of their line on a small tag; the higher line’s label goes above it and the lower one’s below, so close lines no longer overlap and labels stay clear of the title.
- The memory chart’s scale stops at 100 %, and other charts leave room above the highest warning line.

### Disk analysis
- Clicking a folder in the sunburst opens that folder directly instead of the next level down; clicking a file opens its folder.

### Fixes
- The menu bar item re-applies its full width when something else leaves it narrower, so its contents aren’t clipped on both sides.

## [0.3.0]

MacHelper now updates itself with Sparkle, keeps the Dock icon only while a window is open, lets the
slime react to what is happening, and adds focused chart options. The overview and menu bar use less
CPU, and background recording is stopped and restored around updates.

### Updates
- MacHelper checks for a new version in the background and asks before installing it. “Check for Updates” is in Settings → General. Every release is a normal release; there is no pre-release channel.
- The appcast is served from GitHub Pages; updates are signed with EdDSA and the Developer ID signature.
- Background recording is paused before the update replaces the app and restored afterwards, unless it was off or the Login Items permission was revoked.
- The Homebrew page is now “Homebrew Updates” and only updates apps installed with Homebrew; MacHelper itself uses the button in Settings.

### Dock
- The Dock icon can follow the app’s windows: it disappears when the last window closes and returns when a window is opened from the menu bar. Existing “Show in Dock” settings migrate automatically.
- Always, While a window is open (the new default), and Never modes.

### Mascot
- The slime reacts to taps, double-clicks, hovering, dragging and long presses, and to system events such as high CPU, memory pressure, low disk space, heat, battery, health changes, cleanup and the Helper connection.
- Quiet, Normal and Lively control how often it reacts; Reduce Motion only changes the expression, and VoiceOver describes every reaction.

### Charts
- Menu bar: Heat (a value pill that uses the status color only for warnings) and Dual (network download and upload on one scale).
- Monitor: warning lines for temperature (80/95 °C) and memory (80/95 %), and a “Fill under line” switch for the single-series charts.
- Live charts keep their existing downsampling; hidden windows stop updating their UI.

### Performance
- The overview and monitor pages no longer do UI-only work while the main window is closed or minimized.
- The menu bar only re-renders when its formatted contents change.
- Live series use a fixed-size ring buffer instead of copying the whole history every sample.
- Process sampling resolves each executable path once, and history explicitly uses WAL.

### Fixes
- The main window appears on launch in “While a window is open” mode; “Never” starts without a Dock icon.
- The slime no longer keeps a sustained reaction after its condition ends, and interaction reactions respect the frequency cooldown.
- Localization updated for all six languages.

## [0.2.0]

The first public release. MacHelper is signed with a Developer ID and notarized by Apple, so it opens
like any other app, without a Gatekeeper warning or an "Open Anyway" step. Requires macOS 14 or later.

### Languages
- Simplified Chinese, Japanese, Korean and Spanish, alongside English and Traditional Chinese.
- One language list for the language picker and settings backups.
- The localization check covers every shipped language, including health check findings and rule text.

### Health
- A health score on Overview, Health Check and the menu bar, from current disk and memory readings and
  the latest health check (which covers the last 24 hours; security settings excluded); refreshed every
  5 minutes.
- Health check findings translated into all six languages.
- Free-space levels use absolute values: 25 GB or more is fine, under 10 GB is critical; Overview, the
  menu bar, the attention list and Health Check share the same thresholds.

### Disk
- Folders macOS protects (System Integrity Protection, data vaults, other user accounts) no longer count
  as unreadable; they are listed separately as protected, and disk analysis no longer looks incomplete
  because of them.

### Interface
- Removed reassurance captions ("only reads", "nothing is removed without your confirmation") and
  free-space forecasts ("full in about N days"); free space does not change linearly, so those numbers
  were misleading.
- Page switches and disk chart changes animate more smoothly, and the monitor charts and mascot use less
  CPU; Reduce Motion is respected.

### Internal
- The macOS CI job is skipped while the repository is private; private-repository runner minutes are
  billed at 10x, and the job runs once the repository is public.

## [0.1.0]

An internal trial build; it was never published. The first public release is 0.2.0.

### Monitor
- Menu bar readings for CPU (performance and efficiency cores), GPU, memory pressure, disk and network
  speed, temperatures, fans, power and battery, each shown as text, a line, a bar or a ring.
- Per-minute history kept for 1 to 30 days, with optional process, sensor and core history.
- Alerts for high CPU temperature, critical memory pressure and low disk space.
- A health check with a free-space trend, and a read-only check of macOS security settings
  (Gatekeeper, FileVault, firewall, System Integrity Protection, automatic security updates, XProtect).

### Fans
- Automatic, fixed speed or temperature curves, an "only increase" mode, hard safety limits, and
  profiles that switch by running app or power source, through a root helper that checks the
  caller's code signature.

### Clean up
- Rule-based cleanup with a preview: low-risk caches and logs are deleted, everything else goes to the
  Trash. Search, filters, sorting and a list of paths never to clean.
- Developer junk (Xcode, simulators, npm, Docker and more), AI tool logs and caches (oMLX, Ollama,
  LM Studio), Trash folders on other drives, and project build folders.
- Scheduled cleanup of low-risk items, maintenance tasks and an operation history.
- Updates for apps installed with Homebrew.

### Disk
- Sunburst and treemap, largest files, duplicates and what changed since the last scan.
- Suggestions: big files not used for six months, and folders that grew, have oversized caches or
  logs, or hold too many files, marked in the charts.

### Apps and startup
- An uninstaller that finds an app's leftovers, including those of apps already removed.
- Startup items: your launch agents, all-users agents and system daemons, with broken items flagged.

### Command line and agents
- The `machelper` command: previews by default, `--json` everywhere, JSON errors.
- A skill for Claude Code and Codex that teaches them to use it safely, offered on first launch.

### Appearance
- Themes (Instrument, Pixel Night, Pixel Day, Classic), custom colours, VS Code theme import, fonts,
  text size, simple and advanced modes, replaceable icons and an optional pixel logo.
- English and Traditional Chinese.

[Unreleased]: https://github.com/smile-minecraft/MacHelper/compare/v0.9.0...HEAD
[0.9.0]: https://github.com/smile-minecraft/MacHelper/compare/v0.8.2...v0.9.0
[0.8.2]: https://github.com/smile-minecraft/MacHelper/compare/v0.8.1...v0.8.2
[0.8.1]: https://github.com/smile-minecraft/MacHelper/compare/v0.8.0...v0.8.1
[0.8.0]: https://github.com/smile-minecraft/MacHelper/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/smile-minecraft/MacHelper/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/smile-minecraft/MacHelper/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/smile-minecraft/MacHelper/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/smile-minecraft/MacHelper/compare/v0.4.0...v0.4.1
[0.4.0]: https://github.com/smile-minecraft/MacHelper/compare/v0.3.6...v0.4.0
[0.3.6]: https://github.com/smile-minecraft/MacHelper/compare/v0.3.5...v0.3.6
[0.2.0]: https://github.com/smile-minecraft/MacHelper/releases/tag/v0.2.0
