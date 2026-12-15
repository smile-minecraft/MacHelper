MacHelper 新增 Finder 剪下標記、建立新資料夾與重新整理的 Tweaks 選項版面，並針對風扇安全、系統指標、磁碟掃描、清理引擎、特權輔助程式、SwiftUI 介面與指令列工具進行全面穩定性、安全性與效能優化。

### Tweaks 與 Finder
- **Finder 剪下標記與取消提示**：在 Finder 剪下檔案時會顯示剪刀標記與簡短的 `Esc` 取消提示，並在 App 啟動或切換應用程式時自動清除過期標記。
- **在 Finder 建立新資料夾**：可透過 Finder 右鍵選單或自訂快速鍵，直接在目前作用中的 Finder 視窗建立新資料夾。
- **Tweaks 選項版面調整**：將各項 Tweak 的細部選項獨立置於開關下方，支援條件式顯示、平滑展開動畫與單一作用中快速鍵錄製器。
- **通道與事件監聽加固**：過濾 Finder 標記通知通道中不合理的 revision 跳躍（如 `Int64.max`）與系統路徑；針對安全輸入觸發的 `tapDisabledByUserInput` 加入指數退避；`TweakStore` 改依修改時間與大小快取讀取；修正 `GlobalHotKey` 跨執行緒釋放安全。

### 硬體、指標與風扇安全
- **風扇控制 Fail-Closed 防護**：快取各風扇硬體轉速上下限，讀取失敗或限值異常時拒絕寫入，不再誤夾至 0 RPM；驗證 SMC 資料大小（`1...32`）、安全整數轉換與風扇數上限（`0...16`）。
- **可靠釋放與睡眠不阻塞**：`setAutomatic` 失敗時保留追蹤並退避重試，避免安全閥失效；模式重試等待移出鎖外；自動待機輪詢降頻至 10 秒；睡眠前非同步釋放風扇以即時回應 `IOAllowPowerChange`。
- **消除 Mach Port 洩漏與鎖爭用**：快取 `CPUSampler` 與 `MemorySampler` 的 `mach_host_self()` 避免每秒洩漏；`system_profiler` 改於專屬背景佇列執行並加 15 秒硬逾時，HID 屬性納入快取；`ProcessSampler` 與 `NetworkDetailsSampler` 系統讀取移出鎖外；優化 `Power`、`Disk`、`Temperatures` 與 `WiFi` 取樣熱路徑。

### 磁碟分析、儲存與清理
- **磁碟圖表競態修復與快取**：主執行緒先投影不可變快照再交由背景計算 Sunburst／Treemap，消除與刪除節點間的資料競態；還原已儲存掃描時顯示載入狀態；未篩選最大檔案列表加入快取並改用 top-k min-heap。
- **確定性掃描與空間回收**：改以確定性順序歸屬 hard link／APFS clone；熱迴圈改指標存取 `MHDirEntry`；非 APFS 長檔名改回報 `ENAMETOOLONG`；`tmutil` 併行讀取雙管道並加 15 秒逾時；`HistoryStore.clear()` 執行 `VACUUM` 讓清空後的資料庫檔案實際縮小。
- **清理與特權操作加固**：`OperationLog` 改用 `O_APPEND` + `flock` 原子追加、2 MB 輪轉與檔尾逆讀；使用者規則檔強制驗證並逐檔隔離錯誤；`CleanExecutor` 加入 `(dev, ino)` 驗證與批次行程快取；統一子行程硬逾時執行器；`SystemLeftovers` 改用排他 `renameatx_np(RENAME_EXCL)`；收緊 `VSCodeTheme` include 邊界並強制遙測端點僅限 HTTPS。

### 介面與 App 穩定性
- **降低重繪與主執行緒 I/O**：共用環形緩衝抽樣、隔離高頻指標卡片、快取健康分數，將歷史資料庫開啟與背景錄製 I/O 移出主執行緒；`ThemeStore` 存檔改 debounce 並快取外觀與 Dock 圖示。
- **狀態守衛與備份完整性**：為孤兒清理、收藏移至垃圾桶、優化、自動清理、啟動項目、風扇與線材補齊單飛與代次守衛；操作歷史與設定匯入移至背景並限制 4 MB 上限；設定備份寫入不再以 `try?` 吞掉編碼錯誤。

### 指令列與基礎設施
- **CLI 驗證與自動化測試**：修正負值或溢位數值參數崩潰，補齊剩餘 5 個子命令的 `--json` 與統一錯誤格式，複用共用 `ByteSize`，縮短單次 `status` 等待，為 `report` 加上截斷標記，合併設定寫回並新增 `CLITests` 測試套件。
- **CI、腳本與 Launchd**：最小化 CI 權限、修正 `l10n/check.py` 無 `.stringsdata` 時假綠燈、改善發布與安裝腳本清理邏輯，並調整 Helper 與 MonitorAgent 的 `KeepAlive` 策略。
