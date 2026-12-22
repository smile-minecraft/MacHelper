<p align="center">
  <img src="docs/images/mascot.gif" width="200" alt="動態 MacHelper 像素史萊姆吉祥物：呼吸、揮手、跳躍與慶祝">
</p>

<h1 align="center">MacHelper</h1>

<p align="center">
  <b>原生 Swift 打造的選單列系統監控、風扇控制、清理、磁碟分析與 AI 就緒 CLI 工具，支援 macOS 14+（主要支援 Apple Silicon，Intel 為實驗性）。</b>
</p>

<p align="center">
  <a href="https://github.com/smile-minecraft/MacHelper/releases/latest"><img src="https://img.shields.io/github/v/release/smile-minecraft/MacHelper?label=Release&color=5b8def" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1f2430" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Platform-Apple%20Silicon%20%7C%20Intel%20(experimental)-1f2430" alt="主要支援 Apple Silicon，Intel 為實驗性（未經實機測試）">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-4cc38a" alt="MIT license"></a>
  <a href="https://smile-minecraft.github.io/MacHelper/"><img src="https://img.shields.io/badge/Website-Docs-5b8def" alt="官方網站與說明文件"></a>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <b>繁體中文</b> ·
  <a href="README.zh-Hans.md">简体中文</a> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.es.md">Español</a>
</p>

<p align="center">
  <a href="#為什麼選擇-machelper">為什麼選擇 MacHelper</a> ·
  <a href="#安裝">安裝</a> ·
  <a href="#移除">移除</a> ·
  <a href="#功能">功能</a> ·
  <a href="#隱私">隱私</a> ·
  <a href="#第一次打開">第一次打開</a> ·
  <a href="#命令列">CLI</a> ·
  <a href="#搭配-ai-agent-使用">AI Agent</a> ·
  <a href="#相容性">相容性</a> ·
  <a href="#常見問題">常見問題</a> ·
  <a href="#從原始碼建置">建置開發</a>
</p>

---

MacHelper 是免費、以 MIT 授權開源的選單列 App 與 CLI 工具，使用原生 Swift 撰寫，適用於搭載 macOS 14 或以上版本的 Mac。主要支援與測試對象為 Apple Silicon；發布版本提供 Universal 執行檔，可安裝在 Intel Mac 上，但由於開發者沒有 Intel Mac，未經實機測試，Intel 支援屬於實驗性。它整合了系統監控、風扇控制、快取與垃圾清理、磁碟空間分析、App 解除安裝、啟動項目管理、Homebrew 更新、警示通知、系統調整、USB-C 線材診斷，以及會即時互動的史萊姆吉祥物。

隨附的 `machelper` CLI 支援 `--json` 輸出、可一鍵產生去識別化診斷報告（`machelper report --json`），並能為 Claude Code、Codex 等 AI 程式助理安裝內建技能。所有會異動檔案的指令預設只做預覽，除非明確加上 `--yes`，否則不會改變任何內容。

## 為什麼選擇 MacHelper

MacHelper 用一個預設本機優先的 App 取代一整套分散的付費工具：

| 核心能力 | 可取代工具 | MacHelper 的做法 |
|---|---|---|
| **系統與選單列監控** | iStat Menus | 原生 SwiftUI/AppKit 感測器讀數、效能/節能核心分流、1 小時/24 小時/7 天歷史、8 種選單列樣式 |
| **風扇轉速與曲線** | Macs Fan Control | 固定轉速或自訂溫度曲線、「只升不降」模式、依執行中 App 與電源來源切換設定檔 |
| **系統清理與維護** | CleanMyMac | 宣告式清理規則、預設只預覽不刪除、中高風險移至垃圾桶、嚴格受保護路徑 |
| **磁碟空間分析** | DaisyDisk | 高速 `getattrlistbulk` 旭日圖與矩形樹狀圖、懂 APFS 複製檔的重複偵測、空間成長追蹤 |
| **App 完整解除安裝** | AppCleaner | 追蹤 Bundle ID、內嵌 Helper、容器、`launchd` 與 Homebrew zap 規則，外加孤兒殘留清理 |
| **AI Agent 自動化** | *MacHelper 獨有* | `machelper report --json` 去識別化診斷報告、`--yes` 安全確認閘道、內建 Agent 技能 |

## 安裝

```sh
brew install --cask smile-minecraft/tap/machelper
```

也可以從 [Releases](https://github.com/smile-minecraft/MacHelper/releases/latest) 下載 `MacHelper-<版本>.dmg`，並將 **MacHelper** 拖進「應用程式」。每個正式版本都使用 Developer ID 簽署並通過 Apple 公證，校驗碼公布於各發布頁的 `SHA256SUMS.txt`。你也可以前往 [MacHelper 官方網站](https://smile-minecraft.github.io/MacHelper/) 瀏覽功能介紹與版本亮點。

**自動更新：** MacHelper 會在背景檢查新版本，並在側邊欄、選單列面板與設定中顯示 **更新到 x.y.z** 按鈕。在你主動點擊前不會下載或安裝任何更新。更新內容會依照你選定的 App 語言顯示。

### 移除

- **Homebrew：** 執行 `brew uninstall --cask machelper`。若要連同設定、快取、記錄檔與歷史記錄一併清除，請加上 `--zap`（`brew uninstall --cask --zap machelper`）。
- **手動安裝：** 將 **MacHelper** 拖進垃圾桶。

若已啟用 root Helper，可以先在 **設定 → Helper → 關閉 Helper** 將它關閉。App 移除後，Helper 會在幾分鐘內將風扇交還系統自動控制、清除自己的設定並自行結束。

## 功能

### 介面導覽

在選單列中，每個指標都可以顯示為文字、折線、直條、長條、圓環、方塊、熱度膠囊或雙線樣式。點擊項目會打開彈出面板；開啟主視窗則會直接進入「概覽」。

<p align="center">
  <img src="docs/images/menubar.png" width="320" alt="MacHelper 選單列項目：CPU 18% 搭配折線圖、記憶體 54% 與溫度 46°">
</p>

<p align="center">
  <img src="docs/images/overview.png" width="860" alt="MacHelper 概覽視窗：顯示像素史萊姆吉祥物、健康分數 96、八個即時指標磚與高佔用 App">
</p>

選單列彈出面板將監控讀數分成 CPU、GPU、記憶體、SSD、網路與功耗分頁（在支援的 Mac 上還會顯示電池與已連線的配件），底部則提供風扇控制與常用工具的快速捷徑：

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-cpu.png" width="300" alt="選單列彈出面板 CPU 分頁：顯示溫度、用量與負載圓環、使用歷程圖表、各核心長條圖、詳細數據、高佔用程序與工具捷徑">
      <br>
      <sub><b>CPU 分頁：</b>圓環儀表、效能／節能各核心活動、高佔用程序與快速工具連結。</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-power.png" width="300" alt="選單列彈出面板功耗分頁：顯示 11.2 W 系統總功耗拆分為 CPU、GPU、記憶體與系統其他項目、功耗趨勢、風扇轉速、各元件溫度與風扇模式預設">
      <br>
      <sub><b>功耗分頁：</b>系統功耗細項、風扇轉速、感測器溫度與風扇模式預設。</sub>
    </td>
  </tr>
</table>

在完整視窗中，**監控**、**健康檢查**與**磁碟分析**能更深入檢視歷史讀數、系統狀態檢查與儲存空間使用情況：

<table>
  <tr>
    <td width="50%" valign="top">
      <h4>系統監控</h4>
      <img src="docs/images/monitor.png" alt="監控檢視：顯示 CPU、GPU、附警戒線的記憶體、附警戒線的溫度、風扇、功耗、網路與磁碟即時及歷史圖表">
      <p>提供 CPU（效能核心與節能核心）、GPU、記憶體壓力、溫度、風扇、功耗、電池、磁碟與網路吞吐量的即時圖表與每分鐘歷史（1 小時、24 小時或 7 天），並在記憶體與溫度圖表加上警戒線。</p>
    </td>
    <td width="50%" valign="top">
      <h4>健康檢查</h4>
      <img src="docs/images/health.png" alt="健康檢查檢視：顯示分數 96、交換記憶體與開機天數扣分說明、24 小時統計、開機磁碟可用空間圖表與安全性設定檢查">
      <p>根據最近系統歷史、可用磁碟空間與背景項目計算健康分數，說明每一項扣分原因。同時唯讀檢查 Gatekeeper、FileVault、防火牆、系統完整性保護（SIP）、自動安全性更新與 XProtect 狀態。</p>
    </td>
  </tr>
  <tr>
    <td colspan="2" valign="top">
      <h4>磁碟分析</h4>
      <img src="docs/images/disk.png" alt="磁碟分析檢視：顯示 /Users/alex 的旭日圖，旁邊列出最大資料夾與收集籃拖放區">
      <p>互動式旭日圖與矩形樹狀圖（點擊任何資料夾即可深入檢視）、支援種類與時間篩選的最大檔案清單、重複檔案偵測（正確辨識 APFS 複製檔與硬連結）、跨次掃描容量成長追蹤，以及針對久未使用大檔案與異常膨脹資料夾的空間建議。將項目拖進收集籃，即可一次移到垃圾桶。</p>
    </td>
  </tr>
</table>

**線材診斷**讀取每個 USB-C 與 Thunderbolt 接口、線材本身的 e-marker 規格，以及每個接口實際插著什麼；裝置依接口分組，某個接口的裝置不會出現在另一個接口底下：

<p align="center">
  <img src="docs/images/cable.png" alt="線材頁面：2 號接口接上 USB4 擴充底座與其 240 W e-marker 線材、5 號接口是底座的 USB 2 集線器與三個裝置、6 號接口的鍵盤獨立顯示在 USB 裝置樹的另一個分支，另有 Thunderbolt 裝置與一台 5K 螢幕">
</p>

### 其他內建功能

| 功能領域 | 特色說明 |
|---|---|
| **風扇控制** | 支援自動、固定轉速或溫度曲線（安靜、平衡、效能、自訂）、「只升不降」模式、硬性安全上限，並可依目前執行的 App 或電源來源自動切換設定檔。 |
| **快取與垃圾清理** | 宣告式清理規則搭配強制預覽：低風險快取直接刪除，中高風險項目移至垃圾桶。內建受保護路徑、永不清理清單、操作記錄、系統維護作業、專案建置產物清理與排程自動清理。 |
| **App 解除安裝** | 透過 Bundle ID、內嵌 Helper、權限、容器資訊、`launchd` 擁有者、Homebrew zap 清單與各 App 規則找出殘留項目。僅憑名稱比對到的項目會標示提醒確認，也能掃描已刪除 App 的遺留檔案。 |
| **啟動項目** | 啟用、停用或移除使用者 Launch Agent，並檢視所有使用者 Agent 與系統 Daemon，清楚標出所屬 App 與失效項目。 |
| **Homebrew 更新** | 直接在 MacHelper 內檢視並更新 Homebrew Cask 與 App。 |
| **警示通知** | 可自訂 CPU 溫度過高、記憶體壓力危急與磁碟空間不足時的通知提醒。 |
| **系統調整** | 微調 Finder（剪下／貼上、新增檔案、打開終端機）、Dock 點擊動作、視窗按鈕與切換器選單、⌘Tab 還原視窗、結束快捷鍵防誤觸、Mission Control 按鈕以及鍵盤／媒體快捷鍵。 |
| **線材診斷** | 唯讀解析 USB-C 線材瓦數與傳輸速度、接口活動狀態、USB／Thunderbolt 裝置樹、顯示器連線與充電限制。 |
| **可選的歷史記錄** | 程序、感測器與核心歷史預設關閉。程序歷史僅記錄名稱、CPU 與記憶體（不記錄路徑、參數或使用者名稱），保留期限可設為 1–30 天。 |
| **史萊姆吉祥物** | 會跟著 Mac 狀態變色（藍、黃、紅），對點擊、游標停留、拖曳、發熱與清理完成做出反應，並尊重「減少動態效果」與 VoiceOver。 |
| **主題與材質** | 支援淺色、深色或跟隨系統外觀；純色（Solid）、霧面（Frosted）或液態玻璃（Liquid Glass）表面材質；Instrument 與像素復古（Pixel Retro）預設主題；支援匯入 VS Code 主題；各介面皆經對比度檢查確保清晰可讀。 |
| **多國語言** | 支援六種介面語言：英文、繁體中文、簡體中文、日文、韓文與西班牙文，可在 **設定 → 一般 → 語言** 獨立於 macOS 指定。 |

## 隱私

- **本機優先。** MacHelper 所量測、掃描與儲存的資料都留在你的 Mac 上。沒有帳號、沒有雲端同步，也沒有背景追蹤。
- **這個版本不含遙測。** 目前沒有任何遙測接收端，這個版本不會送出任何使用統計或診斷資料，設定中也沒有遙測開關。原始碼中保留了匿名遙測模組（`Sources/Telemetry`），但並未啟用（`MHTelemetryEndpointURL` 為空值）。若未來版本啟用遙測，會預設關閉並在版本說明中公告。
- **網路連線。** MacHelper 預設每 4 小時會透過 Sparkle 讀取 GitHub Pages 上的 appcast（`https://smile-minecraft.github.io/MacHelper/appcast.xml`）來檢查更新，可在 **設定 → 一般 → 自動檢查更新** 關閉。其餘網路連線皆由使用者主動觸發：下載更新檔與更新說明、執行 Homebrew 更新／升級／解除安裝（透過 `brew`），或點擊外部連結（例如 `brew.sh` 與 **輔助說明 → Report a Problem…**）。

## 第一次打開

第一次打開時，MacHelper 會開啟 6 步驟的 **歡迎指南**（之後可隨時從 **輔助說明 → 歡迎指南…** 重新播放），涵蓋偏好設定、選用的 **完全取用磁碟**、**Helper** 與 **AI Agent 技能**。不授予選用權限也能正常使用其他所有功能：

1. **完全取用磁碟**讓磁碟分析與清理能夠讀取受保護的位置，例如「郵件」下載項目與其他 App 的快取。請前往 **系統設定 → 隱私權與安全性 → 完全取用磁碟** 打開 MacHelper，指南會自動偵測變更。受系統完整性保護（SIP）的資料夾仍無法讀取，並會另外列出。
2. **Helper** 是一個輕量的 root 背景常駐程式，用於風扇控制、系統快取與記錄檔清理、系統背景項目與系統程序用量。指南會協助安裝、打開 **系統設定 → 一般 → 登入項目與延伸功能** 讓你核准，並確認其正常回應。它會驗證每個呼叫者的程式碼簽章。若未啟用，可點擊側邊欄底部的 **設定 Helper…** 重新開啟 Helper 設定。
3. **AI Agent 技能** 可直接從指南中為偵測到的代理（如 Claude Code 與 Codex）安裝技能，不會覆寫既有的自訂 `SKILL.md` 檔案。

## 命令列

MacHelper 隨附 `machelper` CLI（Homebrew 會自動建立連結）。所有指令皆支援 `--json`，會變更系統的指令預設只做預覽。執行 `machelper guide` 可查看總覽，執行 `machelper <指令> --help` 可查看選項。

```sh
machelper report --json                 # 去識別化的完整系統診斷報告
machelper status --json                 # 即時硬體、溫度、風扇與電池狀態快照
machelper cable --json                  # USB-C 線材、接口、裝置樹、顯示器與充電資訊
machelper cable charging                # 可讀的充電診斷報告
machelper clean                         # 預覽將被清理的項目
machelper clean --max-risk low --yes    # 僅清理低風險項目
```

`machelper cable` 為唯讀指令且不需系統管理員權限。它會解析 SOP' e-marker VDO 以取得線材瓦數與速度、列出 USB-C 接口活動與 USB／Thunderbolt 裝置樹、回報顯示器連線，並說明充電限制（桌上型 Mac 會將充電診斷回報為不適用）。VDO 位元配置與 JSON 結構說明請參閱 [Sources/Cable/README.md](Sources/Cable/README.md)。

## 搭配 AI Agent 使用

當你請 AI 助理（Claude Code、Codex、OpenCode 與類似工具）幫忙找出 Mac 為何變慢或發燙、是什麼佔滿磁碟空間，或如何清理 `node_modules` 與 Xcode 殘留檔時，`machelper` 提供了結構化且安全的操作介面。

- **一鍵取得去識別化診斷報告（`machelper report`）。** 執行 `machelper report --json`（或 `machelper report --format markdown`），即可在單一呼叫中收集硬體資訊、即時指標、健康分數、儲存空間用量、安全性檢查、清理預覽與啟動項目。預設會自動移除使用者名稱、家目錄路徑、主機名稱、IP 與 MAC 位址，且 JSON 輸出包含 `suggestedActions` 與 `availableTools`，讓 Agent 能串接後續指令。
- **預覽優先的安全機制。** 會異動系統的指令預設只做預覽，直到傳入 `--yes` 才會改變任何內容。移除的項目預設移至垃圾桶（除非指定 `--permanent`），且受保護路徑（鑰匙圈、郵件、照片、`~/.ssh`、`~/Documents` 等）無法刪除。
- **可預期的 JSON 輸出。** 各指令皆支援 `--json` 並附帶 `schemaVersion` 欄位與可預期的結束代碼，亦可透過 `machelper --experimental-dump-help` 取得完整指令樹。
- **內建 Agent 技能。** 執行 `machelper skill install claude` 或 `machelper skill install codex`（亦可於設定中安裝），即可安裝 `SKILL.md` 指示 Agent 先檢查並預覽，詢問使用者後再進行變更。

```sh
brew install --cask smile-minecraft/tap/machelper
machelper guide                          # Agent 應優先閱讀的操作指南
machelper report --json                  # 去識別化診斷報告 + suggestedActions
machelper insights ~ --json              # 久未使用的大型檔案與膨脹資料夾
machelper clean --json                   # 預覽清理；加上 --yes 前先向使用者確認
```

給語言模型閱讀的友善索引位於 [llms.txt](llms.txt)。

## 相容性

MacHelper 目前仍處於 `0.x` 階段，CLI 輸出欄位與備份格式仍可能隨版本調整。

自 `1.0` 起，專案承諾：

- **CLI JSON 輸出：** 在同一個 `schemaVersion` 內，欄位只會增加，不會移除或改名。
- **設定備份：** 較新版本可以匯入較舊版本匯出的設定備份。

## 常見問題

**有沒有免費開源、可以取代 CleanMyMac 或 iStat Menus 的工具？**
有的。MacHelper 採用 MIT 授權，把系統清理、選單列系統監控、風扇控制、磁碟分析與 App 解除安裝整合在一個原生 App 中，無須帳號，也不用訂閱。

**如何控制 Mac 的風扇轉速？**
安裝 MacHelper 並設定 Helper（第一次啟動會有引導）。之後便能讓風扇自動運轉、固定轉速，或依自訂溫度曲線運作，並支援硬性安全上限與依 App 或電源來源自動切換設定檔。

**如何取得給 AI 助理分析的系統報告而不外洩個人資訊？**
執行 `machelper report --json`（或 `--format markdown`）。它會一次收集硬體、指標、健康分數、儲存空間、安全性檢查、清理預覽與啟動項目，同時自動移除使用者名稱、路徑、主機名稱、IP 與 MAC 位址。

**如何從終端機釋放 Mac 的磁碟空間？**
透過 `brew install --cask smile-minecraft/tap/machelper` 安裝，執行 `machelper clean` 預覽，再以 `machelper clean --max-risk low --yes` 清理低風險快取。使用 `machelper insights ~` 找出久未使用的大檔案或膨脹資料夾，並用 `machelper purge --path ~/Developer` 移除 `node_modules`、`target`、`.build` 等建置資料夾。

**如何把 Mac App 連同殘留檔一起完整解除安裝？**
執行 `machelper uninstall "App 名稱"` 預覽偏好設定、快取、容器、啟動項目與 Homebrew zap 項目，接著加上 `--yes` 移至垃圾桶。執行 `machelper uninstall --orphans` 可找出已移除 App 的遺留檔案。

**支援 Intel Mac 或較舊的 macOS 嗎？**
MacHelper 提供支援 macOS 14 或以上版本的 Universal 執行檔，可以安裝在 Intel Mac 上；但開發者沒有 Intel Mac，從未實機測試，因此 Intel 支援屬於實驗性，主要支援與測試對象是 Apple Silicon。在 Intel Mac 上，風扇控制預設關閉，需先在 **風扇** 視窗自行開啟 **Experimental fan control** 才會寫入風扇轉速。僅限 Apple Silicon 的功耗細項（依 CPU、GPU 與記憶體電源軌拆分）在 Intel 上無法使用。不支援 macOS 13 及更早版本。

**MacHelper 會收集什麼資料？**
不會收集任何資料。目前沒有遙測接收端，這個版本不送出任何使用統計，設定裡也沒有遙測開關。原始碼中雖有匿名遙測模組但未啟用；若未來加入，會預設關閉並在版本說明公告。MacHelper 只會為了 Sparkle 更新檢查（可在 **設定 → 一般** 關閉）與你主動觸發的操作（例如下載更新或執行 Homebrew 指令）而連線網路。

## 從原始碼建置

需求：搭載 macOS 14 或以上版本的 Mac（Apple Silicon 經實機測試；Intel 提供 Universal 建置但未經實機測試）、Xcode 26 或以上版本，以及 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。執行 `make` 可列出所有目標。

```sh
make setup      # 檢查工具、下載 Sparkle、產生 MacHelper.xcodeproj
make open       # 在 Xcode 中打開專案，然後按 ⌘R 建置並執行
make run        # 或在 build/ 下建置 Debug 版本並開啟
make test       # 先跑套件測試，再跑 App 的 MacHelperTests
make install    # Release 建置 -> /Applications/MacHelper.app 並重新啟動
```

`make test` 會執行與 CI 相同的 `scripts/ci/run-tests.sh`：先針對 Swift 套件執行 `swift test`，再於不開啟視窗且不動到偏好設定的隔離 App 複本中執行 `MacHelperTests`（`Tests/AppTests`）的 `xcodebuild test`。若執行期間 `com.machelper.MacHelper` 偏好設定發生變動，指令稿會失敗；當你自己的 MacHelper 正在開啟時則會發出警告並略過該檢查。App 測試建置於 `build/`。若檢出目錄位於開機磁碟之外，只有建置產物（實際啟動的 App）會放到 `~/Library/Developer/MacHelper/TestProducts`；檢出目錄已不存在的資料夾，會在下次執行測試時移除。

日常建置會輸出至 `build/` 而不修改 `/Applications`。從 `build/` 執行前請先結束任何已安裝的 MacHelper，因為兩者共用設定與資料。測試 root Helper 變更（風扇控制、系統清理）以 `make install` 最為方便。增減原始碼檔案後請執行 `make project`，或使用 `make run ARGS=--demo-battery` 在桌上型 Mac 上模擬電池讀數。

**效能分析：** MacHelper 在掃描、取樣與 UI 熱點路徑皆包含 `OSSignposter` 標記。執行 `scripts/perf/xctrace-profile.sh` 可從命令列擷取 Instruments 追蹤檔。

<details>
<summary><b>開發者參考：本機 Xcode 設定、儲存庫結構、截圖、發布與翻譯</b></summary>

### 本機覆寫與簽章

建置會使用 `xcode-select` 目前啟用的 Xcode。若要只為此儲存庫固定特定 Xcode，請建立已加入 git-ignore 的 `Config/Local.env`：

```sh
DEVELOPER_DIR=/Applications/Xcode-26.2.app/Contents/Developer
```

`Config/Signing.xcconfig` 預設使用 ad-hoc 簽章。若希望 Helper 註冊能在重新建置後繼續保留，請建立已加入 git-ignore 的 `Config/Local.xcconfig` 並填入你的團隊（免費的 Apple ID Personal Team 即可）：

```
DEVELOPMENT_TEAM = XXXXXXXXXX
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = Apple Development
```

### 儲存庫結構

| 路徑 | 用途 |
|---|---|
| `App/` | SwiftUI/AppKit 選單列 App |
| `Helper/` | Root Helper 常駐程式（風扇寫入、僅限 root 的維護作業） |
| `Sources/SMCKit`, `Metrics`, `FanControl` | 硬體存取、取樣、風扇曲線與策略 |
| `Sources/DiskScan` | 高速 `getattrlistbulk` 掃描器、圖表版面配置、重複檔案與掃描快照 |
| `Sources/CleanEngine` | 清理規則、安全檢查、解除安裝程式、啟動項目與自動清理 |
| `Sources/Storage` | 指標歷史記錄（GRDB） |
| `Sources/machelper` | 命令列工具（CLI） |
| `docs/release-notes/` | 顯示於更新視窗的各語言發布說明 |
| `scripts/perf/` | `xctrace-profile.sh` 效能追蹤輔助工具 |

### 重新產生 README 圖片

執行 `make screenshots`（或在 Debug 建置中執行 `MacHelper --snapshot-demo DIR`）可為 `overview`、`monitor`、`health`、`disk`、`cable`、`panel-cpu`、`panel-power` 與 `menubar.png` 繪製合成截圖；執行 `--export-mascot-gif FILE` 則可匯出史萊姆動畫。

### 發布流程

1. 將 [CHANGELOG.md](CHANGELOG.md) 中 **Unreleased** 底下的項目移至新的 `## [x.y.z]` 區段（作為 GitHub 發布說明與英文更新視窗內容）。
2. 將該區段翻譯至 `docs/release-notes/x.y.z/<lang>.md`，包含 `zh-Hant`、`zh-Hans`、`ja`、`ko` 與 `es`。
3. `scripts/release.sh build x.y.z` — 演練建置：測試、乾淨的 Release 建置、DMG 與 zip。
4. `SPARKLE_APPCAST=1 scripts/release.sh prepare x.y.z` — 測試、Developer ID 建置、Apple 公證、版本提交、`vx.y.z` 標籤與產生 Sparkle appcast。
5. `scripts/release.sh publish x.y.z` — 推送 `main` 與標籤、建立 GitHub Release、更新 [Homebrew tap](https://github.com/smile-minecraft/homebrew-tap)，並將 appcast 發布至 GitHub Pages。

CI（`.github/workflows/ci.yml`）會在每次 push 與 pull request 時執行單元測試與 ad-hoc 簽章建置。

### 翻譯指南

英文為來源語言。翻譯存放於 String Catalog：`App/Resources/Localizable.xcstrings`、`Sources/CleanEngine/Localizable.xcstrings` 與 `Sources/CleanEngine/Rules.xcstrings`（`rule.<id>.title`）。請在 Xcode 中新增語言或透過 `scripts/l10n/add.py --lang <code>` 加入，建置後執行 `scripts/l10n/check.py` 檢查完整度。新增語言也須同步登錄於 `AppLanguage.all`（`App/Main/AppLanguage.swift`）、`NOTE_LANGS`（`scripts/sparkle/appcast.sh`），並新增對應語言的 README。

</details>

## 回報問題

- **錯誤回報與功能建議：** 在 App 內選擇 **輔助說明 → Report a Problem…**，即可開啟已填好版本資訊的 GitHub issue；也可以直接前往 [GitHub Issues](https://github.com/smile-minecraft/MacHelper/issues) 回報。
- **安全漏洞：** 請勿開啟公開 issue。請使用 GitHub 儲存庫 **Security** 分頁的 private vulnerability reporting 通報，詳情請見 [SECURITY.md](SECURITY.md)。

## 授權

MIT — 詳見 [LICENSE](LICENSE)。

### 第三方授權與致謝

MacHelper 使用了 [GRDB.swift](https://github.com/groue/GRDB.swift)、[Sparkle](https://github.com/sparkle-project/Sparkle)、[swift-argument-parser](https://github.com/apple/swift-argument-parser) 與 [Cubic 11](App/Resources/Fonts/Cubic_11-OFL.txt) 字型（SIL Open Font License 1.1）。完整授權全文可於 App 的 **輔助說明 → Acknowledgements** 查看。
