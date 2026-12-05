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

