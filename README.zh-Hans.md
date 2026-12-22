<p align="center">
  <img src="docs/images/mascot.gif" width="200" alt="动态 MacHelper 像素史莱姆吉祥物：呼吸、挥手、跳跃与庆祝">
</p>

<h1 align="center">MacHelper</h1>

<p align="center">
  <b>原生 Swift 打造的菜单栏系统监控、风扇控制、清理、磁盘分析与 AI 就绪 CLI 工具，支持 macOS 14+（主要支持 Apple Silicon，Intel 为实验性）。</b>
</p>

<p align="center">
  <a href="https://github.com/smile-minecraft/MacHelper/releases/latest"><img src="https://img.shields.io/github/v/release/smile-minecraft/MacHelper?label=Release&color=5b8def" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1f2430" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Platform-Apple%20Silicon%20%7C%20Intel%20(experimental)-1f2430" alt="主要支持 Apple Silicon，Intel 为实验性（未经真机测试）">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-4cc38a" alt="MIT license"></a>
  <a href="https://smile-minecraft.github.io/MacHelper/"><img src="https://img.shields.io/badge/Website-Docs-5b8def" alt="官方网站与文档"></a>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.zh-Hant.md">繁體中文</a> ·
  <b>简体中文</b> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.ko.md">한국어</a> ·
  <a href="README.es.md">Español</a>
</p>

<p align="center">
  <a href="#为什么选择-machelper">为什么选择 MacHelper</a> ·
  <a href="#安装">安装</a> ·
  <a href="#卸载">卸载</a> ·
  <a href="#功能">功能</a> ·
  <a href="#隐私">隐私</a> ·
  <a href="#首次打开">首次打开</a> ·
  <a href="#命令行">CLI</a> ·
  <a href="#搭配-ai-agent-使用">AI Agent</a> ·
  <a href="#兼容性">兼容性</a> ·
  <a href="#常见问题">常见问题</a> ·
  <a href="#从源代码构建">构建开发</a>
</p>

---

MacHelper 是免费、以 MIT 许可证开源的菜单栏 App 与 CLI 工具，使用原生 Swift 编写，适用于运行 macOS 14 或更高版本的 Mac。主要支持和测试对象为 Apple Silicon；发布版本提供 Universal 二进制文件，可安装在 Intel Mac 上，但由于开发者没有 Intel Mac，未经真机测试，Intel 支持属于实验性。它整合了系统监控、风扇控制、缓存与垃圾清理、磁盘空间分析、App 卸载、启动项管理、Homebrew 更新、告警通知、系统调整、USB-C 线材诊断以及会实时互动的史莱姆吉祥物。

随附的 `machelper` CLI 支持 `--json` 输出、可一键生成脱敏诊断报告（`machelper report --json`），并能为 Claude Code、Codex 等 AI 编程助手安装内置技能。所有修改文件的命令默认仅预览，在传入 `--yes` 之前不会更改任何内容。

## 为什么选择 MacHelper

MacHelper 用一个默认本地优先的 App 取代一整套分散的付费工具：

| 核心能力 | 可替代工具 | MacHelper 的做法 |
|---|---|---|
| **系统与菜单栏监控** | iStat Menus | 原生 SwiftUI/AppKit 传感器读数、性能/能效核心拆分、1 小时/24 小时/7 天历史、8 种菜单栏样式 |
| **风扇转速与曲线** | Macs Fan Control | 固定转速或自定义温度曲线、「只升不降」模式、按运行中 App 与电源切换配置 |
| **系统清理与维护** | CleanMyMac | 声明式清理规则、默认仅预览不删除、中高风险移入废纸篓、严格受保护路径 |
| **磁盘空间分析** | DaisyDisk | 高速 `getattrlistbulk` 旭日图与矩形树状图、识别 APFS 克隆的重复检测、空间增长追踪 |
| **App 彻底卸载** | AppCleaner | 追踪 Bundle ID、内置 Helper、容器、`launchd` 与 Homebrew zap 规则，外加孤儿残留清理 |
| **AI Agent 自动化** | *MacHelper 独有* | `machelper report --json` 脱敏诊断报告、`--yes` 安全确认门控、内置 Agent 技能 |

## 安装

```sh
brew install --cask smile-minecraft/tap/machelper
```

也可以从 [Releases](https://github.com/smile-minecraft/MacHelper/releases/latest) 下载 `MacHelper-<版本>.dmg`，并将 **MacHelper** 拖入「应用程序」。每个正式版本均使用 Developer ID 签名并通过 Apple 公证，校验值公布在各发布页的 `SHA256SUMS.txt` 中。你也可以访问 [MacHelper 官方网站](https://smile-minecraft.github.io/MacHelper/) 查看功能概览与版本亮点。

**自动更新：** MacHelper 会在后台检查新版本，并在侧边栏、菜单栏面板和设置中显示 **更新到 x.y.z** 按钮。在你点击前不会下载或安装任何更新。更新内容会以你选定的 App 语言显示。

### 卸载

- **Homebrew：** 运行 `brew uninstall --cask machelper`。加上 `--zap`（`brew uninstall --cask --zap machelper`）可一并删除设置、缓存、日志和历史记录。
- **手动安装：** 将 **MacHelper** 拖入废纸篓。

如果已启用 root Helper，可以先在 **设置 → Helper → 关闭 Helper** 中将其关闭。App 移除后，Helper 会在几分钟内将风扇交还系统自动控制、清除自身设置并自行退出。

## 功能

### 界面导览

在菜单栏中，每个指标都可以显示为文本、折线、柱状、条形、圆环、方块、热度胶囊或双线样式。点按条目会打开弹出面板；打开主窗口则会直接进入「概览」。

<p align="center">
  <img src="docs/images/menubar.png" width="320" alt="MacHelper 菜单栏条目：CPU 18% 搭配折线图、内存 54% 与温度 46°">
</p>

<p align="center">
  <img src="docs/images/overview.png" width="860" alt="MacHelper 概览窗口：显示像素史莱姆吉祥物、健康分数 96、八个实时指标磁贴与最耗资源的 App">
</p>

菜单栏弹出面板将监控读数拆分为 CPU、GPU、内存、SSD、网络和功耗标签页（在支持的 Mac 上还会显示电池与已连接配件），底部提供风扇控制和常用工具的快捷入口：

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-cpu.png" width="300" alt="菜单栏弹出面板 CPU 标签页：显示温度、占用率与负载圆环、使用历史图表、各核心柱状图、详细信息、最耗资源的进程与工具快捷方式">
      <br>
      <sub><b>CPU 标签页：</b>圆环仪表、性能／能效各核心活动、最耗资源的进程与快捷工具链接。</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/panel-power.png" width="300" alt="菜单栏弹出面板功耗标签页：显示 11.2 W 系统总功耗拆分为 CPU、GPU、内存与系统其他部分、功耗趋势、风扇转速、各部件温度与风扇模式预设">
      <br>
      <sub><b>功耗标签页：</b>系统功耗明细、风扇转速、传感器温度与风扇模式预设。</sub>
    </td>
  </tr>
</table>

在完整窗口中，**监控**、**健康检查**与**磁盘分析**可进一步深入查看历史读数、系统检查与存储空间占用情况：

<table>
  <tr>
    <td width="50%" valign="top">
      <h4>系统监控</h4>
      <img src="docs/images/monitor.png" alt="监控视图：显示 CPU、GPU、带警戒线的内存、带警戒线的温度、风扇、功耗、网络与磁盘实时及历史图表">
      <p>提供 CPU（性能核心与能效核心）、GPU、内存压力、温度、风扇、功耗、电池、磁盘与网络吞吐量的实时图表与每分钟历史（1 小时、24 小时或 7 天），并在内存和温度图表中标注警戒线。</p>
    </td>
    <td width="50%" valign="top">
      <h4>健康检查</h4>
      <img src="docs/images/health.png" alt="健康检查视图：显示分数 96、交换内存与运行时间扣分说明、24 小时统计、启动磁盘可用空间图表与安全设置检查">
      <p>依据最近系统历史、可用磁盘空间与后台项目计算健康分数，说明每项扣分原因。同时只读检查 Gatekeeper、FileVault、防火墙、系统完整性保护（SIP）、自动安全更新与 XProtect 状态。</p>
    </td>
  </tr>
  <tr>
    <td colspan="2" valign="top">
      <h4>磁盘分析</h4>
      <img src="docs/images/disk.png" alt="磁盘分析视图：显示 /Users/alex 的旭日图，旁边列出最大文件夹与收集篮拖放区">
      <p>交互式旭日图与矩形树状图（点按任意文件夹即可深入查看）、支持类型与时间筛选的最大文件列表、重复文件检测（准确识别 APFS 克隆与硬链接）、跨次扫描容量增长追踪，以及针对长期未用大文件和异常膨胀文件夹的空间建议。将项目拖入收集篮，即可一次移入废纸篓。</p>
    </td>
  </tr>
</table>

**线材诊断**读取每个 USB-C 与 Thunderbolt 接口、线材本身的 e-marker 规格，以及每个接口实际插着什么；设备按接口分组，某个接口的设备不会出现在另一个接口底下：

<p align="center">
  <img src="docs/images/cable.png" alt="线材页面：2 号接口接上 USB4 扩展底座与其 240 W e-marker 线材、5 号接口是底座的 USB 2 集线器与三个设备、6 号接口的键盘独立显示在 USB 设备树的另一个分支，另有 Thunderbolt 设备与一台 5K 显示器">
</p>

### 其他内置功能

| 功能领域 | 详情说明 |
|---|---|
| **风扇控制** | 支持自动、固定转速或温度曲线（安静、平衡、性能、自定义）、「只升不降」模式、硬性安全上限，并可根据当前运行的 App 或电源自动切换配置。 |
| **缓存与垃圾清理** | 声明式清理规则搭配强制预览：低风险缓存直接删除，中高风险项目移入废纸篓。内置受保护路径、永不清理列表、操作记录、维护任务、项目构建产物清理与定时自动清理。 |
| **App 卸载** | 通过 Bundle ID、内置 Helper、权限、容器信息、`launchd` 所有者、Homebrew zap 列表及各 App 规则定位残留文件。仅靠名称匹配的项目会标出供复核，也可扫描已删除 App 的遗留文件。 |
| **启动项** | 启用、停用或移除用户 Launch Agent，并查看所有用户 Agent 与系统 Daemon，清晰标记所属 App 与失效项目。 |
| **Homebrew 更新** | 直接在 MacHelper 内查看并更新 Homebrew Cask 与 App。 |
| **告警通知** | 支持针对 CPU 温度过高、内存压力危急和磁盘空间不足配置通知提醒。 |
| **系统调整** | 微调 Finder（剪切／粘贴、新建文件、打开终端）、Dock 图标点击动作、窗口按钮与切换器菜单、⌘Tab 还原窗口、退出快捷键保护、Mission Control 按钮以及键盘／媒体快捷键。 |
| **线材诊断** | 只读解析 USB-C 线材功率与传输速率、接口活动状态、USB／Thunderbolt 设备树、显示器连接与充电限制。 |
| **可选的历史记录** | 进程、传感器与核心历史默认关闭。进程历史仅记录名称、CPU 与内存（不记录路径、参数或用户名），保留时长可设为 1–30 天。 |
| **史莱姆吉祥物** | 跟随 Mac 状态变换颜色（蓝、黄、红），响应点按、悬停、拖动、发热与清理完成事件，并尊重「减弱动态效果」与 VoiceOver。 |
| **主题与材质** | 支持浅色、深色或跟随系统外观；纯色（Solid）、磨砂（Frosted）或液态玻璃（Liquid Glass）表面材质；Instrument 与像素复古（Pixel Retro）预设；支持导入 VS Code 主题；各表面均经对比度校验确保可读性。 |
| **多语言** | 支持六种界面语言：英文、繁体中文、简体中文、日文、韩文与西班牙文，可在 **设置 → 通用 → 语言** 中独立于 macOS 指定。 |

## 隐私

- **本地优先。** MacHelper 测量、扫描和保存的数据都留在你的 Mac 上。没有账号、没有云端同步，也没有后台追踪。
- **此版本不包含遥测。** 目前没有任何遥测接收端，此版本不会发送任何使用统计或诊断数据，设置中也没有遥测开关。源代码中包含匿名遥测模块（`Sources/Telemetry`），但未启用（`MHTelemetryEndpointURL` 为空）。如果未来版本启用遥测，将默认关闭并在版本说明中公告。
- **网络连接。** MacHelper 默认每 4 小时通过 Sparkle 读取 GitHub Pages 上的 appcast（`https://smile-minecraft.github.io/MacHelper/appcast.xml`）来检查更新，可在 **设置 → 通用 → 自动检查更新** 中关闭。其他网络连接仅在你主动触发时发生：下载更新和更新说明、执行 Homebrew 更新／升级／卸载操作（通过 `brew`），或点击外部链接（例如 `brew.sh` 和 **帮助 → Report a Problem…**）。

## 首次打开

首次打开时，MacHelper 会打开包含 6 个步骤的 **欢迎指南**（之后可随时通过 **帮助 → 欢迎指南…** 重新播放），涵盖偏好设置、可选的 **完全磁盘访问权限**、**Helper** 以及 **AI Agent 技能**。不授予可选权限也能正常使用其他所有功能：

1. **完全磁盘访问权限**让磁盘分析与清理能读取受保护的位置，例如「邮件」下载项和其他 App 的缓存。请在 **系统设置 → 隐私与安全性 → 完全磁盘访问权限** 中开启 MacHelper，指南会自动检测变化。受系统完整性保护（SIP）的文件夹依然无法读取，并会单独列出。
2. **Helper** 是一个轻量的 root 后台守护进程，用于风扇控制、系统缓存与日志清理、系统后台项以及系统进程用量。指南会帮你安装、打开 **系统设置 → 通用 → 登录项与扩展** 供你批准，并验证其响应状态。它会校验每个调用方的代码签名。未启用时，点按侧边栏底部的 **设置 Helper…** 可重新打开 Helper 设置。
3. **AI Agent 技能** 可直接从指南中为检测到的代理（如 Claude Code 与 Codex）安装技能，不会覆盖已有的自定义 `SKILL.md` 文件。

## 命令行

MacHelper 内置 `machelper` CLI（通过 Homebrew 安装时会自动链接）。所有命令均支持 `--json`，修改类命令默认仅预览。运行 `machelper guide` 查看总览，运行 `machelper <命令> --help` 查看选项。

```sh
machelper report --json                 # 脱敏的完整系统诊断报告
machelper status --json                 # 实时硬件、温度、风扇与电池快照
machelper cable --json                  # USB-C 线材、接口、设备树、显示器与充电信息
machelper cable charging                # 可读的充电诊断
machelper clean                         # 预览将会清理的项目
machelper clean --max-risk low --yes    # 仅清理低风险项目
```

`machelper cable` 为只读命令，无需管理员权限。它可解码 SOP' e-marker VDO 以获取线材功率和速率、列出 USB-C 接口活动与 USB／Thunderbolt 设备树、报告显示器连接并说明充电限制（桌面 Mac 会将充电诊断报告为不适用）。VDO 位布局与 JSON 结构说明见 [Sources/Cable/README.md](Sources/Cable/README.md)。

## 搭配 AI Agent 使用

当你请 AI 助手（Claude Code、Codex、OpenCode 及类似工具）排查 Mac 变慢或发热原因、是什么占满磁盘空间，或如何清理 `node_modules` 与 Xcode 残留时，`machelper` 为其提供了结构化、安全的操作接口。

- **单次输出脱敏诊断报告（`machelper report`）。** 运行 `machelper report --json`（或 `machelper report --format markdown`）即可在一次调用中收集硬件信息、实时指标、健康评分、存储占用、安全检查、清理预览和启动项。默认会自动抹除用户名、主目录路径、主机名、IP 与 MAC 地址，且 JSON 输出包含 `suggestedActions` 与 `availableTools`，方便 Agent 衔接后续命令。
- **预览优先的安全机制。** 修改类命令仅预览而不改动任何内容，直到传入 `--yes`。移除项目默认进入废纸篓（除非指定 `--permanent`），且受保护路径（钥匙串、邮件、照片、`~/.ssh`、`~/Documents` 等）无法删除。
- **可预测的 JSON。** `--json` 适用于各个命令，附带 `schemaVersion` 字段与可预测的退出码，还可通过 `machelper --experimental-dump-help` 获取完整命令树。
- **内置 Agent 技能。** 运行 `machelper skill install claude` 或 `machelper skill install codex`（也可在设置中安装）即可安装 `SKILL.md`，要求 Agent 先检查与预览，再在更改前询问用户。

```sh
brew install --cask smile-minecraft/tap/machelper
machelper guide                          # Agent 应首先阅读的指南
machelper report --json                  # 脱敏诊断报告 + suggestedActions
machelper insights ~ --json              # 长期未用的大文件与膨胀文件夹
machelper clean --json                   # 预览清理；加上 --yes 前先与用户确认
```

面向语言模型的友好索引位于 [llms.txt](llms.txt)。

## 兼容性

MacHelper 目前仍处于 `0.x` 阶段，CLI 输出字段与备份格式可能会随版本调整。

从 `1.0` 起，项目承诺：

- **CLI JSON 输出：** 在同一个 `schemaVersion` 内，字段只会增加，不会移除或改名。
- **设置备份：** 较新版本可以导入较旧版本导出的设置备份。

## 常见问题

**有没有免费开源、可替代 CleanMyMac 或 iStat Menus 的工具？**
有的。MacHelper 采用 MIT 许可证，在一个原生 App 中集成了系统清理、菜单栏系统监控、风扇控制、磁盘分析和 App 卸载，无需账号，也没有订阅。

**如何控制 Mac 的风扇转速？**
安装 MacHelper 并配置 Helper（首次启动会有引导）。之后可以让风扇自动运行、保持固定转速，或按自定义温度曲线运行，具备硬性安全上限，还能根据运行中 App 或电源自动切换配置。

**如何为 AI 助手生成不泄露个人信息的系统报告？**
运行 `machelper report --json`（或 `--format markdown`）。它能一次性收集硬件、指标、健康评分、存储、安全检查、清理预览和启动项，并自动抹除用户名、路径、主机名、IP 与 MAC 地址。

**如何在终端释放 Mac 的磁盘空间？**
通过 `brew install --cask smile-minecraft/tap/machelper` 安装后，运行 `machelper clean` 预览，并用 `machelper clean --max-risk low --yes` 清理低风险缓存。用 `machelper insights ~` 查找长期未用的大文件或膨胀文件夹，并用 `machelper purge --path ~/Developer` 移除 `node_modules`、`target`、`.build` 等构建目录。

**如何把 Mac App 连同残留文件一起彻底卸载？**
运行 `machelper uninstall "App 名称"` 预览偏好设置、缓存、容器、启动项和 Homebrew zap 匹配项，然后加上 `--yes` 移入废纸篓。运行 `machelper uninstall --orphans` 可查找已移除 App 的遗留文件。

**支持 Intel Mac 或更早的 macOS 吗？**
MacHelper 提供适用于 macOS 14 或更高版本的 Universal 二进制文件，可以安装在 Intel Mac 上；但开发者没有 Intel Mac，从未经过真机测试，因此 Intel 支持属于实验性，主要支持和测试对象是 Apple Silicon。在 Intel Mac 上，风扇控制默认关闭，需先在 **风扇** 窗口中打开 **Experimental fan control** 才会写入风扇转速。仅限 Apple Silicon 的功耗明细（按 CPU、GPU 与内存供电轨拆分）在 Intel 上不可用。不支持 macOS 13 及更早版本。

**MacHelper 会收集什么数据？**
不收集任何数据。目前没有遥测接收端，此版本不发送任何使用统计，设置里也没有遥测开关。源代码中虽有匿名遥测模块但未启用；若未来加入，将默认关闭并在版本说明中公告。MacHelper 仅在 Sparkle 检查更新（可在 **设置 → 通用** 中关闭）以及你主动触发操作（例如下载更新或运行 Homebrew 命令）时联网。

## 从源代码构建

环境要求：运行 macOS 14 或更高版本的 Mac（Apple Silicon 经过真机测试；Intel 提供 Universal 构建但未经真机测试）、Xcode 26 或更高版本，以及 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。运行 `make` 可列出所有目标。

```sh
make setup      # 检查工具、下载 Sparkle、生成 MacHelper.xcodeproj
make open       # 在 Xcode 中打开项目，然后按 ⌘R 构建并运行
make run        # 或在 build/ 下构建 Debug 版本并打开
make test       # 先运行包测试，再运行 App 的 MacHelperTests
make install    # Release 构建 -> /Applications/MacHelper.app 并重启
```

`make test` 会运行与 CI 相同的 `scripts/ci/run-tests.sh`：先为 Swift 包运行 `swift test`，再在不会打开窗口且不改动偏好设置的静默 App 副本中运行 `MacHelperTests`（`Tests/AppTests`）的 `xcodebuild test`。如果运行期间 `com.machelper.MacHelper` 偏好设置发生变化，脚本会失败；当你自己的 MacHelper 正在打开时则会发出警告并跳过该检查。App 测试构建在 `build/` 下。若检出目录位于启动磁盘之外，只有构建产物（实际启动的 App）会放到 `~/Library/Developer/MacHelper/TestProducts`；检出目录已不存在的文件夹，会在下次运行测试时移除。

日常构建输出在 `build/` 下，不会修改 `/Applications`。从 `build/` 运行前请先退出已安装的 MacHelper，因为两者共用设置与数据。调试 root Helper 改动（风扇控制、系统清理）使用 `make install` 最方便。增删源文件后请运行 `make project`，或通过 `make run ARGS=--demo-battery` 在桌面 Mac 上模拟电池读数。

**性能剖析：** MacHelper 在扫描、采样与 UI 热点路径均包含 `OSSignposter` 插桩。运行 `scripts/perf/xctrace-profile.sh` 可从命令行采集 Instruments 跟踪数据。

<details>
<summary><b>开发者参考：本地 Xcode 配置、仓库结构、截图、发布与翻译</b></summary>

### 本地覆盖配置与签名

构建使用 `xcode-select` 当前指定的 Xcode。若要仅为此仓库固定特定 Xcode，请创建已加入 git-ignore 的 `Config/Local.env`：

```sh
DEVELOPER_DIR=/Applications/Xcode-26.2.app/Contents/Developer
```

`Config/Signing.xcconfig` 默认采用 ad-hoc 签名。若希望 Helper 注册在重新构建后继续保留，请创建已加入 git-ignore 的 `Config/Local.xcconfig` 并填写你的团队（免费的 Apple ID Personal Team 即可）：

```
DEVELOPMENT_TEAM = XXXXXXXXXX
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = Apple Development
```

### 仓库结构

| 路径 | 用途 |
|---|---|
| `App/` | SwiftUI/AppKit 菜单栏 App |
| `Helper/` | Root Helper 守护进程（风扇写入、仅限 root 的维护操作） |
| `Sources/SMCKit`, `Metrics`, `FanControl` | 硬件访问、采样、风扇曲线与策略 |
| `Sources/DiskScan` | 高速 `getattrlistbulk` 扫描器、图表布局、重复文件与扫描快照 |
| `Sources/CleanEngine` | 清理规则、安全检查、卸载器、启动项与自动清理 |
| `Sources/Storage` | 指标历史记录（GRDB） |
| `Sources/machelper` | 命令行工具（CLI） |
| `docs/release-notes/` | 显示在更新窗口中的多语言发布说明 |
| `scripts/perf/` | `xctrace-profile.sh` 性能追踪辅助工具 |

### 重新生成 README 图像

运行 `make screenshots`（或在 Debug 构建中运行 `MacHelper --snapshot-demo DIR`）可为 `overview`、`monitor`、`health`、`disk`、`cable`、`panel-cpu`、`panel-power` 和 `menubar.png` 渲染合成截图；运行 `--export-mascot-gif FILE` 则可导出史莱姆动画。

### 发布流程

1. 将 [CHANGELOG.md](CHANGELOG.md) 中 **Unreleased** 下的条目移至新的 `## [x.y.z]` 章节（用作 GitHub 发布说明与英文更新窗口内容）。
2. 将该章节翻译至 `docs/release-notes/x.y.z/<lang>.md`，涵盖 `zh-Hant`、`zh-Hans`、`ja`、`ko` 和 `es`。
3. `scripts/release.sh build x.y.z` — 演练构建：测试、纯净 Release 构建、DMG 与 zip。
4. `SPARKLE_APPCAST=1 scripts/release.sh prepare x.y.z` — 测试、Developer ID 构建、Apple 公证、版本提交、`vx.y.z` 标签与生成 Sparkle appcast。
5. `scripts/release.sh publish x.y.z` — 推送 `main` 与标签、创建 GitHub Release、更新 [Homebrew tap](https://github.com/smile-minecraft/homebrew-tap)，并将 appcast 发布到 GitHub Pages。

CI（`.github/workflows/ci.yml`）会在每次 push 和 pull request 时运行单元测试与 ad-hoc 签名构建。

### 翻译指南

英文是源语言。翻译保存在 String Catalog 中：`App/Resources/Localizable.xcstrings`、`Sources/CleanEngine/Localizable.xcstrings` 和 `Sources/CleanEngine/Rules.xcstrings`（`rule.<id>.title`）。请在 Xcode 中添加语言或通过 `scripts/l10n/add.py --lang <code>` 添加，构建后运行 `scripts/l10n/check.py` 验证完整性。新增语言还需在 `AppLanguage.all`（`App/Main/AppLanguage.swift`）、`NOTE_LANGS`（`scripts/sparkle/appcast.sh`）中注册，并添加对应语言的 README。

</details>

## 报告问题

- **缺陷报告与功能建议：** 在 App 内选择 **帮助 → Report a Problem…**，即可打开已预填版本信息的 GitHub issue；也可直接前往 [GitHub Issues](https://github.com/smile-minecraft/MacHelper/issues) 提交。
- **安全漏洞：** 请勿提交公开 issue。请通过 GitHub 仓库 **Security** 标签页的 private vulnerability reporting 报告，详情请参阅 [SECURITY.md](SECURITY.md)。

## 许可证

MIT — 详见 [LICENSE](LICENSE)。

### 第三方许可证与致谢

MacHelper 使用了 [GRDB.swift](https://github.com/groue/GRDB.swift)、[Sparkle](https://github.com/sparkle-project/Sparkle)、[swift-argument-parser](https://github.com/apple/swift-argument-parser) 以及 [Cubic 11](App/Resources/Fonts/Cubic_11-OFL.txt) 字体（SIL Open Font License 1.1）。完整许可证全文可在 App 的 **帮助 → Acknowledgements** 中查看。
