MacHelper 加快磁盘扫描、重复文件查找、实时指标、历史查询与 CLI 命令的执行速度，将主窗口、菜单栏弹窗及所有功能页的动画统一至共享的 **Motion** 标记，扩充清理规则并加入运行中应用归属保护，通过 `brew` 移除 Homebrew 安装的应用，并为各核心模块建立显式状态机与属性测试。

### 性能优化
- **磁盘分析（`DiskScanner`、`ScanCache`）**：从 `getattrlistbulk` 枚举移除 `ATTR_CMNEXT_PRIVATESIZE`，仅对 `cloneRefCount > 1` 的共享文件补查 clone 大小；以扁平前序数组结构的 `ScanCache` v2 替代嵌套 JSON（加载时校验 `parentIndex` 完整性）。
- **重复文件查找（`DuplicateFinder`）**：采用分阶段过滤（文件大小分组 → inode 去重 → 4 KB 前缀 → 首尾 64 KB → 完整 SHA-256），配合并行 `open`/`pread` 与线程复用缓冲区及云端文件隔离检查。
- **系统指标采样（`Metrics`）**：新增以 pid 和内核启动时间为键的 `ProcessIdentity` 缓存（10 秒过期以应对 `exec()`），CPU 与磁盘采样器改用精简的 `RUSAGE_INFO_V1`/`RUSAGE_INFO_V2`，复用采样表与 sysctl 缓冲区，并缓存应用显示名称、HID/GPU 名称及 IOReport 通道信息。
- **历史数据库（`MetricsHistory`）**：为 `series_sample` 添加 `(series, time)` 索引（migration v9），将 `processUsage` 每分钟聚合下沉至 SQL、改为多行批量写入，并将 `HistoryStore.settings()` 合并为单次读取事务。
- **清理扫描与启动流程（`CleanScanner`、`ProjectArtifacts`、`AppDelegate`）**：使用 `ClaimedPaths` 索引替代线性路径匹配，每个 Git 仓库仅批量调用一次 `git ls-files`，在 `machelper status` 与 `machelper report` 速率采样等待间隙重叠执行 SMC 键发现与可清除空间查询，并在非会话启动参数下跳过 `UpdaterController` 与 `FinderMenuChannel`。

### 清理与卸载
- **Homebrew Cask 卸载**：**卸载** 页面与 `machelper uninstall` 现可识别 `Caskroom` 下的 Homebrew `.app`，通过 `brew uninstall --cask`（不带 `--zap`）移除应用本体与登记信息，勾选的残留项仍交由 MacHelper 移至废纸篓，并保留 `--no-homebrew` 作为回退。
- **扩充规则与深度清理**：新增多项 Apple 系统服务、常见浏览器（Zen、Vivaldi、Opera、Opera GX、Chromium、DuckDuckGo、Yandex、Firefox Developer Edition 与 Nightly）、通信/办公/效率应用与开发者工具（Antigravity、Cursor、Windsurf、Docker Desktop、JetBrains 全系列含 EAP/RustRover/Toolbox、rustup）缓存规则，扩充 npm 规则纳入 `_prebuilds`，并新增两项诊断轮替日志与归档电源日志的深度清理目标。
- **数据库、离线媒体与运行中应用保护**：保护使用中的系统 SQLite 数据库（含 `-wal`/`-shm`）及 `.timesync` 标记；`app.spotify-caches` 与 `user.caches` 一并排除 Spotify 离线下载目录（`Data` 与 `Storage`），并将 Spotify 规则设为中风险且默认不勾选。广域规则在扫描与执行阶段均跳过运行中应用所属目录，并过滤 `desktop`、`helper`、`agent` 等通用 bundle ID 后缀。

### 界面与动画
- 修复主窗口与菜单栏弹窗切换时的空白帧闪烁：页面入场 `Motion.pageIn` 保持不透明并裁剪转场容器，在开启“减弱动态效果”时干净关闭跨页动画；`FinderHUD` 在减弱动态效果或淡出完成后均会正确 `orderOut`。
- 将 **线材**、**磁盘分析**、**健康检查**、**风扇控制**、**设置**、**欢迎引导**、**权限**、**启动项**、**Tweaks**、**警报**、**设置备份** 与 `HelperRecoveryBanner` 统一为共享 `Motion` 标记，把转场置于常驻容器内的条件视图上、移除重复动画、`TreemapChart` 辅助功能标签改为显示当前聚焦目录名称，并加入 `DiskChartLayoutTicket` 丢弃过时的后台布局结果。

### 线材与命令行
- **线材** 按物理 USB-C 接口分组展示 USB 设备树，改用全宽并排接口卡片，仅在高速或高瓦数链路下提示“无 e-marker”，并使已连接设备计数与树状图一致。
- `machelper updates` 默认不再在后台自动执行 `brew update`，改为直接读取本地已有目录并在文本输出附上 `--refresh` 提示，需要最新数据时可显式传入 `--refresh`；`machelper report` 也不再等待此前两秒后即中断的后台更新。

### 稳定性与测试
- 为监控、警报、线材、健康、设置迁移、清理执行、风扇控制、特权操作、权限流程、Tweaks 与 Helper XPC 连接建立显式值类型状态机与固定种子属性测试；以调用端 `poll` 截止时间与 pid 作用域看门狗重写 `SecurityAudit.tool()` 超时逻辑；修复 `FinderMenuRequest` 卷别名大小写与 symlink 校验；并在 `CGEvent` 复制失败时安全放行 `⌘Q`/`⌘W`。
