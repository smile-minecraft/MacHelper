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

