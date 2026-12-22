<p align="center">
  <img src="docs/images/mascot.gif" width="200" alt="Animated MacHelper pixel slime mascot breathing, waving, hopping, and celebrating">
</p>

<h1 align="center">MacHelper</h1>

<p align="center">
  <b>Native Swift menu bar monitor, fan controller, cleaner, disk analyzer, and AI-ready CLI for macOS 14+ (Apple Silicon; Intel experimental).</b>
</p>

<p align="center">
  <a href="https://github.com/smile-minecraft/MacHelper/releases/latest"><img src="https://img.shields.io/github/v/release/smile-minecraft/MacHelper?label=Release&color=5b8def" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1f2430" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Platform-Apple%20Silicon%20%7C%20Intel%20(experimental)-1f2430" alt="Apple Silicon primary; Intel experimental (untested on hardware)">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-4cc38a" alt="MIT license"></a>
  <a href="https://smile-minecraft.github.io/MacHelper/"><img src="https://img.shields.io/badge/Website-Docs-5b8def" alt="Website and documentation"></a>
</p>

<p align="center">
  <b>English</b> ·
  <a href="README.zh-Hant.md">繁體中文</a> ·
  <a href="README.zh-Hans.md">简体中文</a> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.es.md">Español</a>
</p>

<p align="center">
  <a href="#why-machelper">Why MacHelper</a> ·
  <a href="#install">Install</a> ·
  <a href="#uninstall">Uninstall</a> ·
  <a href="#features">Features</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#first-launch">First Launch</a> ·
  <a href="#command-line">CLI</a> ·
  <a href="#use-it-with-ai-agents">AI Agents</a> ·
  <a href="#compatibility">Compatibility</a> ·
  <a href="#faq">FAQ</a> ·
  <a href="#building">Building</a>
</p>

---

MacHelper is a free, MIT-licensed menu bar app and CLI written in native Swift for macOS 14 or later. Apple Silicon is the primary and tested platform; releases ship as universal binaries that can install on Intel Macs, though Intel support is experimental because it has not been tested on real Intel hardware. It brings together a system monitor, fan control, a cache and junk cleaner, a disk space analyzer, an app uninstaller, startup-item management, Homebrew updates, alerts, system tweaks, USB-C cable diagnostics, and a reactive slime mascot.

The bundled `machelper` CLI speaks `--json`, generates a redacted one-shot diagnostic report (`machelper report --json`), and installs built-in skills for AI coding assistants such as Claude Code and Codex. Any command that modifies files previews first and changes nothing until you pass `--yes`.

## Why MacHelper

MacHelper replaces a stack of separate paid utilities in one local-first app:

| Capability | Replaces | MacHelper Approach |
|---|---|---|
| **System & Menu Bar Monitor** | iStat Menus | Native SwiftUI/AppKit sensors, P/E core split, 1h/24h/7d history, 8 menu bar styles |
| **Fan Speed & Curves** | Macs Fan Control | Fixed RPM or custom temperature curves, "only increase" mode, app and power profiles |
| **Cleanup & Maintenance** | CleanMyMac | Declarative rules, preview-by-default, Trash for medium/high risk, protected paths |
| **Disk Space Analyzer** | DaisyDisk | Fast `getattrlistbulk` sunburst and treemap, APFS clone-aware duplicates, growth tracking |
| **App Uninstaller** | AppCleaner | Bundle ID, helper, container, `launchd`, and Homebrew zap matching + orphan cleanup |
| **AI Agent Automation** | *Unique to MacHelper* | `machelper report --json` redacted diagnostics, `--yes` safety gate, agent skills |

## Install

```sh
brew install --cask smile-minecraft/tap/machelper
```

You can also download `MacHelper-<version>.dmg` from [Releases](https://github.com/smile-minecraft/MacHelper/releases/latest) and drag **MacHelper** into Applications. Every release is Developer ID signed, notarized by Apple, and published with checksums in `SHA256SUMS.txt`. Overview notes and release highlights are also on the [MacHelper Website](https://smile-minecraft.github.io/MacHelper/).

**Automatic updates:** MacHelper checks for updates in the background and shows an **Update to x.y.z** button in the sidebar, menu bar panel, and Settings. Nothing downloads or installs until you click it. Release notes are shown in your selected app language.

### Uninstall

- **Homebrew:** run `brew uninstall --cask machelper`. Add `--zap` (`brew uninstall --cask --zap machelper`) to also remove settings, caches, logs, and history.
- **Manual install:** drag **MacHelper** to the Trash.

If the root Helper is enabled, you can turn it off first under **Settings → Helper → Turn Off Helper**. After the app is removed, the Helper hands fans back to automatic system control, clears its own settings, and exits within a few minutes.

## Features

### Interface Tour

In the menu bar, each metric can render as text, sparkline, columns, bar, ring, blocks, heat pill, or dual lines. Clicking an item opens the popover; opening the main window starts at the Overview.

<p align="center">
  <img src="docs/images/menubar.png" width="320" alt="MacHelper menu bar items showing CPU at 18 percent with a sparkline, memory at 54 percent, and temperature at 46 degrees">
</p>

<p align="center">
  <img src="docs/images/overview.png" width="860" alt="MacHelper Overview window showing the pixel slime mascot, a health score of 96, eight live metric tiles, and the busiest apps">
</p>

The menu bar popover splits readings across tabs for CPU, GPU, memory, SSD, network, and power (plus battery and connected accessories on Macs that have them), with fan controls and shortcuts to the app's tools along the bottom:

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-cpu.png" width="300" alt="Menu bar popover CPU tab showing temperature, usage and load rings, usage history chart, per-core bars, details, top processes, and tool shortcuts">
      <br>
      <sub><b>CPU tab:</b> ring gauges, per-core P/E activity, top processes, and quick tool links.</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-power.png" width="300" alt="Menu bar popover Power tab showing 11.2 W system total split by CPU, GPU, memory, and rest of system, power history, fan RPM, component temperatures, and fan mode presets">
      <br>
      <sub><b>Power tab:</b> system power breakdown, fan RPM, sensor temperatures, and fan mode presets.</sub>
    </td>
  </tr>
</table>

In the full window, **Monitor**, **Health Check**, and **Disk Analysis** dig deeper into historical readings, system checks, and storage usage:

<table>
  <tr>
    <td width="50%" valign="top">
      <h4>System Monitor</h4>
      <img src="docs/images/monitor.png" alt="Monitor view showing live and historical charts for CPU, GPU, memory with warning thresholds, temperature with warning thresholds, fans, power, network, and disk">
      <p>Live charts and per-minute history (1 hour, 24 hours, or 7 days) for CPU (performance and efficiency cores), GPU, memory pressure, temperatures, fans, power, battery, disk, and network throughput, with warning lines for memory and heat.</p>
    </td>
    <td width="50%" valign="top">
      <h4>Health Check</h4>
      <img src="docs/images/health.png" alt="Health Check view showing a score of 96, deduction notes for swap and uptime, 24-hour stats, free startup disk space chart, and Security Settings checks">
      <p>Scores recent system history, free disk space, and background items, explaining each deduction. Includes a read-only security check for Gatekeeper, FileVault, Firewall, System Integrity Protection (SIP), automatic security updates, and XProtect.</p>
    </td>
  </tr>
  <tr>
    <td colspan="2" valign="top">
      <h4>Disk Analysis</h4>
      <img src="docs/images/disk.png" alt="Disk Analysis view showing a sunburst diagram of /Users/alex next to top folders and the Collector drop area">
      <p>Interactive sunburst and treemap (click any folder to drill in), largest files with kind and age filters, duplicate detection that respects APFS clones and hard links, scan-over-scan growth tracking, and space suggestions for large unused files and bloated folders. Drag items into the Collector to move them to the Trash in one batch.</p>
    </td>
  </tr>
</table>

**Cable diagnostics** read every USB-C and Thunderbolt port, the cable's own e-marker ratings, and what is plugged into each port, grouped by port so a device on one port never shows up under another:

<p align="center">
  <img src="docs/images/cable.png" alt="Cable view showing port 2 with a USB4 dock and its 240 W e-marked cable, port 5 with the dock's USB 2 hub and three devices, the port-6 keyboard on its own branch of the USB device tree, a Thunderbolt device, and a 5K display">
</p>

### What Else Is Inside

| Area | Details |
|---|---|
| **Fan control** | Automatic, fixed RPM, or temperature curves (Quiet, Balanced, Performance, Custom), an "only increase" mode, hard safety limits, and profiles that switch by running app or power source. |
| **Cache & junk cleaner** | Declarative cleaning rules with a mandatory preview: low-risk caches are deleted directly, while medium- and high-risk items move to the Trash. Includes protected paths, a never-clean list, an operation log, maintenance tasks, project build-artifact cleanup, and scheduled auto-clean. |
| **App uninstaller** | Traces leftovers via bundle IDs, embedded helpers, entitlements, container metadata, `launchd` ownership, Homebrew zap lists, and per-app rules. Name-only matches are flagged for review, and leftovers from already-deleted apps can be scanned too. |
| **Startup items** | Enable, disable, or remove user Launch Agents, and inspect all-users agents and system daemons with owning apps and broken entries marked. |
| **Homebrew updates** | Review and update Homebrew casks and apps directly inside MacHelper. |
| **Alerts** | Configurable notifications for high CPU temperature, critical memory pressure, and low disk space. |
| **Tweaks** | Fine-tune Finder (cut/paste, new file, open Terminal), Dock click actions, window buttons and switcher menu, ⌘Tab restore, quit guard, Mission Control buttons, and keyboard/media shortcuts. |
| **Cable diagnostics** | Read-only USB-C cable wattage and speed decoding, port activity, USB/Thunderbolt device tree, display links, and charging limits. |
| **Optional history** | Process, sensor, and core history are off by default. Process history records only name, CPU, and memory (no paths, arguments, or usernames) with 1–30 days retention. |
| **The slime** | The mascot reflects your Mac's state (blue, yellow, red), reacts to clicks, hovering, dragging, heat, and completed cleanups, and respects Reduce Motion and VoiceOver. |
| **Themes & materials** | Light, Dark, or System appearance; Solid, Frosted, or Liquid Glass surface materials; Instrument and Pixel Retro presets; VS Code theme import; contrast-checked readability across surfaces. |
| **Languages** | Six UI languages: English, Traditional Chinese, Simplified Chinese, Japanese, Korean, and Spanish. Set independently of macOS under **Settings → General → Language**. |

## Privacy

- **Local-first.** Everything MacHelper measures, scans, and stores stays on your Mac. There are no accounts, no cloud sync, and no background tracking.
- **No telemetry in this release.** There is no telemetry receiver, this release sends no usage statistics or diagnostics, and there is no telemetry toggle in Settings. The source code contains an anonymous telemetry module (`Sources/Telemetry`), but it is not enabled (`MHTelemetryEndpointURL` is empty). If telemetry is ever added in a future release, it will be off by default and announced in the release notes.
- **Network connections.** MacHelper checks the Sparkle appcast on GitHub Pages (`https://smile-minecraft.github.io/MacHelper/appcast.xml`) every 4 hours by default; you can turn this off under **Settings → General → Automatically check for updates**. Other network activity happens only when you trigger it: downloading an update and its release notes, running Homebrew update/upgrade/uninstall actions (via `brew`), or clicking links such as `brew.sh` and **Help → Report a Problem…**.

## First Launch

On first launch, MacHelper opens a 6-step **Welcome Guide** (replayable anytime from **Help → Welcome Guide…**) covering preferences, optional **Full Disk Access**, **the Helper**, and **AI Agent skills**. Every other feature works without granting optional permissions:

1. **Full Disk Access** lets disk analysis and cleanup inspect protected locations such as Mail downloads and other apps' caches. Enable MacHelper in **System Settings → Privacy & Security → Full Disk Access**; the guide detects the change automatically. Folders protected by System Integrity Protection (SIP) stay unreadable and are listed separately.
2. **The Helper** is a lightweight root daemon used for fan control, system cache and log cleanup, system background items, and system process usage. The guide installs it, opens **System Settings → General → Login Items & Extensions** for approval, and verifies that it responds. Every caller's code signature is verified. If disabled, **Set up Helper…** at the bottom of the sidebar reopens Helper setup.
3. **AI Agent Skills** can be installed for detected agents (such as Claude Code and Codex) directly from the guide without overwriting existing custom `SKILL.md` files.

## Command Line

MacHelper bundles the `machelper` CLI (linked automatically by Homebrew). Every command supports `--json`, and mutating commands preview by default. Run `machelper guide` for an overview or `machelper <command> --help` for options.

```sh
machelper report --json                 # redacted full-system diagnostic report
machelper status --json                 # live hardware, thermal, fan, and battery snapshot
machelper cable --json                  # USB-C cables, ports, device tree, displays, charging
machelper cable charging                # readable charging diagnosis
machelper clean                         # preview what would be cleaned
machelper clean --max-risk low --yes    # clean only low-risk items
```

`machelper cable` is read-only and needs no administrator rights. It decodes SOP' e-marker VDOs for cable wattage and speed, lists USB-C port activity and the USB/Thunderbolt device tree, reports display links, and explains charging limits (desktop Macs report charging diagnosis as not applicable). See [Sources/Cable/README.md](Sources/Cable/README.md) for the VDO bit layout and JSON schema notes.

## Use It with AI Agents

When you ask an AI assistant (Claude Code, Codex, OpenCode, and similar tools) why your Mac is slow or hot, what is filling your disk, or how to clean `node_modules` and Xcode leftovers, `machelper` gives it a structured, safe interface.

- **One-shot redacted diagnostics (`machelper report`).** Run `machelper report --json` (or `machelper report --format markdown`) to collect hardware info, live metrics, health score, storage usage, security checks, cleanup previews, and startup items in one call. Usernames, home paths, hostnames, IPs, and MAC addresses are scrubbed by default, and the JSON output includes `suggestedActions` and `availableTools` so agents can chain follow-up commands.
- **Preview-first safety.** Mutating commands preview only and change nothing until `--yes` is passed. Removed items move to the Trash unless `--permanent` is specified, and protected paths (Keychains, Mail, Photos, `~/.ssh`, `~/Documents`, …) cannot be deleted.
- **Predictable JSON.** `--json` works across commands with a `schemaVersion` field, predictable exit codes, and `machelper --experimental-dump-help` for the full command tree.
- **Built-in agent skills.** Run `machelper skill install claude` or `machelper skill install codex` (also available in Settings) to install a `SKILL.md` that instructs the agent to inspect and preview first, then ask before changing anything.

```sh
brew install --cask smile-minecraft/tap/machelper
machelper guide                          # guide an agent should read first
machelper report --json                  # redacted diagnostic report + suggestedActions
machelper insights ~ --json              # large unused files and bloated folders
machelper clean --json                   # preview cleanup; confirm with the user before --yes
```

A machine-friendly index for language models lives in [llms.txt](llms.txt).

## Compatibility

MacHelper is still in `0.x`, so CLI output fields and backup formats may change between minor versions.

Starting with `1.0`, the project commits to:

- **CLI JSON output:** within the same `schemaVersion`, fields are only added — never removed or renamed.
- **Settings backups:** newer versions can import settings backups exported by older versions.

## FAQ

**Is there a free, open-source alternative to CleanMyMac or iStat Menus?**
Yes. MacHelper is MIT licensed and combines cleanup, menu bar system monitoring, fan control, disk analysis, and app uninstalling in one native app, with no accounts and no subscriptions.

**How do I control the fan speed on a Mac?**
Install MacHelper and set up its Helper (guided on first launch). You can then run fans automatically, at a fixed RPM, or on a custom temperature curve with hard safety limits and automatic profiles per app or power source.

**How do I get a safe system report for an AI assistant without leaking personal info?**
Run `machelper report --json` (or `--format markdown`). It collects hardware, metrics, health score, storage, security checks, cleanup previews, and startup items in one shot while automatically scrubbing usernames, paths, hostnames, IPs, and MAC addresses.

**How do I free up disk space on a Mac from the terminal?**
Install via `brew install --cask smile-minecraft/tap/machelper`, run `machelper clean` to preview, and `machelper clean --max-risk low --yes` to clean low-risk caches. Use `machelper insights ~` to find large unused files or bloated folders, and `machelper purge --path ~/Developer` to remove build folders such as `node_modules`, `target`, and `.build`.

**How do I completely uninstall a Mac app and its leftovers?**
Run `machelper uninstall "App Name"` to preview preferences, caches, containers, launch agents, and Homebrew zap matches, then add `--yes` to move them to the Trash. Run `machelper uninstall --orphans` to locate leftovers from apps already removed.

**Does it work on Intel Macs or older macOS?**
MacHelper ships as a universal build for macOS 14 or later, so it installs on Intel Macs, but the developer does not have an Intel Mac and has never tested it on real Intel hardware. Treat Intel support as experimental; Apple Silicon is the primary and tested platform. On Intel Macs, fan control is off by default — open the **Fans** window and turn on **Experimental fan control** if you want MacHelper to write fan speeds. Apple-Silicon-only power breakdown (per CPU, GPU, and memory rail) is unavailable on Intel. macOS 13 and earlier are not supported.

**What data does MacHelper collect?**
None. There is no telemetry receiver, this release sends no usage statistics, and there is no telemetry toggle in Settings. The source code contains an unenabled anonymous telemetry module; if it is ever turned on in a future release, it will be off by default and announced in the release notes. MacHelper only connects to the network for Sparkle update checks (which can be disabled in **Settings → General**) and for actions you trigger, such as downloading updates or running Homebrew commands.

## Building

Requirements: a Mac running macOS 14 or later (Apple Silicon is tested; Intel builds are universal but untested on real Intel hardware), Xcode 26 or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). Run `make` to list all targets.

```sh
make setup      # check tools, download Sparkle, generate MacHelper.xcodeproj
make open       # open the project in Xcode, then build and run with ⌘R
make run        # or build a Debug copy under build/ and open it
make test       # run the package tests, then the app's MacHelperTests bundle
make install    # Release build -> /Applications/MacHelper.app, then relaunch
```

`make test` runs `scripts/ci/run-tests.sh` (the same script CI runs): `swift test` for Swift packages, then `xcodebuild test` for `MacHelperTests` (`Tests/AppTests`) inside an inert copy of the app that opens no window and leaves your preferences alone. The script fails if `com.machelper.MacHelper` preferences change during the run, and skips that check with a warning while your own MacHelper is open. App tests build in `build/`. On a checkout outside the startup disk, only the build products (the app that gets launched) go to `~/Library/Developer/MacHelper/TestProducts`; the next test run removes the folders of checkouts that no longer exist.

Day-to-day builds target `build/` without modifying `/Applications`. Quit any installed copy of MacHelper before running from `build/`, because both share settings and data. Testing root Helper changes (fan control, system cleanup) is easiest with `make install`. Run `make project` after adding or removing source files, or `make run ARGS=--demo-battery` to simulate battery readings on desktop Macs.

**Performance profiling:** MacHelper includes `OSSignposter` instrumentation across scanning, sampling, and UI hot paths. Run `scripts/perf/xctrace-profile.sh` to capture Instruments traces from the command line.

<details>
<summary><b>Developer reference: local Xcode config, repository structure, screenshots, releasing, and translating</b></summary>

### Local Overrides & Signing

Builds use the active Xcode from `xcode-select`. To pin a specific Xcode for this repo only, create a git-ignored `Config/Local.env`:

```sh
DEVELOPER_DIR=/Applications/Xcode-26.2.app/Contents/Developer
```

`Config/Signing.xcconfig` signs ad-hoc by default. For a Helper registration that survives rebuilds, create a git-ignored `Config/Local.xcconfig` with your team (a free Apple ID Personal Team works):

```
DEVELOPMENT_TEAM = XXXXXXXXXX
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = Apple Development
```

### Repository Structure

| Path | Purpose |
|---|---|
| `App/` | SwiftUI/AppKit menu bar app |
| `Helper/` | Root helper daemon (fan writes, root-only maintenance) |
| `Sources/SMCKit`, `Metrics`, `FanControl` | Hardware access, sampling, fan curves and policies |
| `Sources/DiskScan` | Fast `getattrlistbulk` scanner, chart layouts, duplicates, scan snapshots |
| `Sources/CleanEngine` | Cleaning rules, safety checks, uninstaller, startup items, auto-clean |
| `Sources/Storage` | Metric history (GRDB) |
| `Sources/machelper` | The CLI |
| `docs/release-notes/` | Translated release notes shown in the update window |
| `scripts/perf/` | `xctrace-profile.sh` performance tracing helpers |

### Regenerating README Images

Run `make screenshots` (or `MacHelper --snapshot-demo DIR` in Debug builds) to render synthetic screenshots for `overview`, `monitor`, `health`, `disk`, `cable`, `panel-cpu`, `panel-power`, and `menubar.png`, and `--export-mascot-gif FILE` to export the slime animation.

### Releasing

1. Move entries under **Unreleased** in [CHANGELOG.md](CHANGELOG.md) to a new `## [x.y.z]` section (used for GitHub release notes and English update-window notes).
2. Translate that section into `docs/release-notes/x.y.z/<lang>.md` for `zh-Hant`, `zh-Hans`, `ja`, `ko`, and `es`.
3. `scripts/release.sh build x.y.z` — dry run: tests, clean Release build, DMG, and zip.
4. `SPARKLE_APPCAST=1 scripts/release.sh prepare x.y.z` — tests, Developer ID build, notarization, version commit, `vx.y.z` tag, and Sparkle appcast generation.
5. `scripts/release.sh publish x.y.z` — pushes `main` and tag, creates the GitHub release, updates the [Homebrew tap](https://github.com/smile-minecraft/homebrew-tap), and publishes the appcast to GitHub Pages.

CI (`.github/workflows/ci.yml`) runs unit tests and an ad-hoc signed build on every push and pull request.

### Translating

English is the source language. Translations live in String Catalogs: `App/Resources/Localizable.xcstrings`, `Sources/CleanEngine/Localizable.xcstrings`, and `Sources/CleanEngine/Rules.xcstrings` (`rule.<id>.title`). Add a language in Xcode or via `scripts/l10n/add.py --lang <code>`, then run `scripts/l10n/check.py` after building to verify completeness. New languages also register in `AppLanguage.all` (`App/Main/AppLanguage.swift`), `NOTE_LANGS` (`scripts/sparkle/appcast.sh`), and add a localized README.

</details>

## Reporting Issues

- **Bugs and feature requests:** choose **Help → Report a Problem…** in the app to open a GitHub issue pre-filled with version details, or file one directly in [GitHub Issues](https://github.com/smile-minecraft/MacHelper/issues).
- **Security vulnerabilities:** do not open a public issue. Use GitHub's private vulnerability reporting on the repository's **Security** tab. See [SECURITY.md](SECURITY.md) for details.

## License

MIT — see [LICENSE](LICENSE).

### Third-Party Acknowledgements

MacHelper uses [GRDB.swift](https://github.com/groue/GRDB.swift), [Sparkle](https://github.com/sparkle-project/Sparkle), [swift-argument-parser](https://github.com/apple/swift-argument-parser), and the [Cubic 11](App/Resources/Fonts/Cubic_11-OFL.txt) font (SIL Open Font License 1.1). Full license texts are available inside the app under **Help → Acknowledgements**.
