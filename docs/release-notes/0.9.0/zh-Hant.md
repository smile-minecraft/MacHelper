MacHelper 加快磁碟掃描、重複檔案搜尋、即時指標、歷史紀錄查詢與 CLI 指令的執行速度，將主視窗、選單列彈窗與所有功能頁的動畫統一至共享的 **Motion** 標記，擴充清理規則並加入執行中 App 擁有者保護，透過 `brew` 移除 Homebrew 安裝的 App，並為各核心模組建立顯式狀態機與屬性測試。

### 效能優化
- **磁碟分析（`DiskScanner`、`ScanCache`）**：從 `getattrlistbulk` 列舉移除 `ATTR_CMNEXT_PRIVATESIZE`，僅在 `cloneRefCount > 1` 的共享檔案補查 clone 大小；以扁平前序陣列結構的 `ScanCache` v2 取代巢狀 JSON（載入時驗證 `parentIndex` 完整性）。
- **重複檔案搜尋（`DuplicateFinder`）**：改採分階段過濾（檔案大小分組 → inode 去重 → 4 KB 前綴 → 前後 64 KB → 完整 SHA-256），搭配平行 `open`/`pread` 與執行緒複用緩衝區及雲端檔案隔離檢查。
- **系統指標取樣（`Metrics`）**：新增以 pid 與核心啟動時間為鍵的 `ProcessIdentity` 快取（10 秒逾時以應對 `exec()`），CPU 與磁碟取樣器改讀精簡的 `RUSAGE_INFO_V1`/`RUSAGE_INFO_V2`，複用取樣表與 sysctl 緩衝區，並快取 App 顯示名稱、HID/GPU 名稱與 IOReport 通道資訊。
- **歷史資料庫（`MetricsHistory`）**：為 `series_sample` 加上 `(series, time)` 索引（migration v9），將 `processUsage` 每分鐘彙整移入 SQL、改為多列批次寫入，並將 `HistoryStore.settings()` 合併為單一讀取交易。
- **清理掃描與啟動流程（`CleanScanner`、`ProjectArtifacts`、`AppDelegate`）**：以 `ClaimedPaths` 索引取代線性路徑比對，每個 Git 專案批次呼叫一次 `git ls-files`，在 `machelper status` 與 `machelper report` 的速率取樣等待空檔重疊執行 SMC 金鑰探索與可清除空間查詢，並在非工作階段啟動旗標（`--measure-pages`、`--launch-timing`、`--snapshot*`、`--export-*`、`--selftest`、`--tweaks-only`）略過 `UpdaterController` 與 `FinderMenuChannel`。

### 清理與解除安裝
- **Homebrew Cask 卸載**：**解除安裝** 頁面與 `machelper uninstall` 現在會偵測位於 `Caskroom` 的 Homebrew `.app`，透過 `brew uninstall --cask`（不帶 `--zap`）移除本體與登錄資訊，勾選的殘留項目仍交由 MacHelper 移至垃圾桶處理，亦保留 `--no-homebrew` 作為後備選項。
- **擴充清理規則與深度清理**：新增多項 Apple 系統服務、常見瀏覽器（Zen、Vivaldi、Opera、Opera GX、Chromium、DuckDuckGo、Yandex、Firefox Developer Edition 與 Nightly）、通訊／辦公／生產力 App（Excel、PowerPoint、Outlook、OneNote、Slack、Discord、Teams、Zoom、Spotify、Notion、Figma、Obsidian、Telegram、WhatsApp、Signal、Postman）與開發者工具（Antigravity、Cursor、Windsurf、Docker Desktop、JetBrains 各款 IDE 含 EAP／RustRover／Toolbox、rustup）快取規則，並擴充 npm 規則納入 `_prebuilds`，另新增兩項系統診斷輪替紀錄與封存電源日誌的深度清理目標。
- **資料庫、離線媒體與執行中 App 保護**：保護使用中的系統 SQLite 資料庫（連同 `-wal`/`-shm`）與 `.timesync` 標記；`app.spotify-caches` 與 `user.caches` 一併排除 Spotify 離線下載資料夾（`Data` 與 `Storage`），並將 Spotify 規則設為中風險且預設不勾選。廣域規則（`app-support.caches`、`user.caches`、`user.logs`）於掃描與執行階段皆會略過執行中 App 所屬資料夾，並過濾 `desktop`、`helper`、`agent` 等泛用 bundle ID 尾段。

### 介面與動畫
- 修正主視窗與選單列彈窗切換時的空白幀閃爍：頁面進場 `Motion.pageIn` 保持不透明，為轉場容器補上裁切，並在開啟「減少動態效果」時正確停用跨頁動畫；`FinderHUD` 在開啟「減少動態效果」或淡出完成時皆會正確 `orderOut`。
- 將 **線材**、**磁碟分析**、**健康檢查**、**風扇控制**、**設定**、**歡迎引導**、**權限**、**啟動項目**、**Tweaks**、**警示**、**設定備份** 與 `HelperRecoveryBanner` 等所有功能頁統一為共享 `Motion` tokens，把轉場移至常駐容器內的條件元件上、移除重複動畫、讓 `TreemapChart` 無障礙標籤顯示目前聚焦資料夾名稱，並加入 `DiskChartLayoutTicket` 丟棄過時的背景排版結果。

### 線材與指令列
- **線材** 依實體 USB-C 接口分組顯示 USB 裝置樹，將已連接接口卡片改為全寬並排佈局，僅在高速或高瓦數連線時顯示「無 e-marker」警示，並使已連接裝置計數與樹狀圖一致。
- `machelper updates` 預設不再於背景自動執行 `brew update`，改為直接讀取本機快取目錄並於文字輸出附上 `--refresh` 提示，需要最新資料時可明確加上 `--refresh`；`machelper report` 亦不再等待過去逾兩秒即中斷的背景更新。

### 穩定性與測試
- 為監控、警示、線材、健康、設定移轉、清理執行、風扇控制、特權操作、權限流程、Tweaks 與 Helper XPC 連線建立顯式值型別狀態機與固定種子屬性測試；以呼叫端 `poll` 截止時間與 pid 作用域看門狗重寫 `SecurityAudit.tool()` 逾時邏輯；修正 `FinderMenuRequest` 磁碟區別名大小寫與 symlink 檢查；並在 `CGEvent` 複製失敗時安全放行 `⌘Q`/`⌘W`。
