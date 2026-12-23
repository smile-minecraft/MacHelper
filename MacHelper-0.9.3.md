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

