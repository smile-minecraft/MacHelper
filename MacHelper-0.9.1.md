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

