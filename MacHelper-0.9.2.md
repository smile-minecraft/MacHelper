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

