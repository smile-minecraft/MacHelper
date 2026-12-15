MacHelper 新增 Finder 剪切标记、新建文件夹与重新整理的 Tweaks 选项布局，并对风扇安全、系统指标、磁盘扫描、清理引擎、特权辅助程序、SwiftUI 界面及命令行工具进行了全面稳定性、安全性与性能优化。

### Tweaks 与 Finder
- **Finder 剪切标记与取消提示**：在 Finder 中剪切文件时会显示剪刀标记和简短的 `Esc` 取消提示，并在应用启动或切换应用时自动清除过期标记。
- **在 Finder 新建文件夹**：可通过 Finder 右键菜单或自定义快捷键，直接在当前活动的 Finder 窗口中新建文件夹。
- **Tweaks 选项布局调整**：将各项 Tweak 的详细选项独立置于开关下方，支持条件显示、平滑展开动画及单一活动快捷键录制器。
- **通道与事件监听加固**：拒绝 Finder 标记通知通道中不合理的 revision 跳跃（如 `Int64.max`）及系统路径；对安全输入触发的 `tapDisabledByUserInput` 增加指数退避；`TweakStore` 按修改时间和大小缓存读取；修复 `GlobalHotKey` 跨线程释放安全。

### 硬件、指标与风扇安全
- **风扇控制 Fail-Closed 防护**：缓存各风扇硬件转速上下限，读取失败或限值无效时拒绝写入，不再误夹至 0 RPM；校验 SMC 数据大小（`1...32`）、安全整数转换与风扇数上限（`0...16`）。
- **可靠释放与睡眠不阻塞**：`setAutomatic` 失败时保留追踪并退避重试；模式重试等待移出锁外；自动模式空闲轮询降频至 10 秒；睡眠前异步释放风扇，避免阻塞 `IOAllowPowerChange`。
- **消除 Mach Port 泄漏与锁争用**：缓存 `CPUSampler` 与 `MemorySampler` 的 `mach_host_self()` 避免每秒泄漏；`system_profiler` 移至专用后台队列并加 15 秒硬超时，HID 属性纳入缓存；`ProcessSampler` 与 `NetworkDetailsSampler` 系统读取移出锁外；优化 `Power`、`Disk`、`Temperatures` 与 `WiFi` 采样。

### 磁盘分析、存储与清理
- **磁盘图表竞态修复与缓存**：主线程先投影不可变快照再交由后台计算 Sunburst／Treemap，消除与节点删除的数据竞态；恢复已保存扫描时显示加载状态；未筛选最大文件列表加入缓存并改用 top-k min-heap。
- **确定性扫描与空间回收**：以确定性顺序归属 hard link／APFS clone；热循环改指针读取 `MHDirEntry`；非 APFS 长文件名返回 `ENAMETOOLONG`；`tmutil` 并行读取双管道并加 15 秒超时；`HistoryStore.clear()` 执行 `VACUUM` 使清空后的数据库文件真正缩小。
- **清理与特权操作加固**：`OperationLog` 改用 `O_APPEND` + `flock` 原子追加、2 MB 轮转与尾部逆读；用户规则强制校验并逐文件隔离错误；`CleanExecutor` 增加 `(dev, ino)` 校验与批次进程缓存；统一子进程硬超时执行器；`SystemLeftovers` 改用排他 `renameatx_np(RENAME_EXCL)`；收紧 `VSCodeTheme` include 边界并强制遥测端点仅限 HTTPS。

### 界面与应用稳定性
- **降低重绘与主线程 I/O**：共享环形缓冲抽样、隔离高频指标卡片、缓存健康分数，将历史数据库打开与后台录制 I/O 移出主线程；`ThemeStore` 保存改为防抖并缓存外观与 Dock 图标。
- **状态守卫与备份完整性**：为孤儿清理、收藏移至废纸篓、优化、自动清理、启动项、风扇与线缆补齐单飞与代次守卫；操作历史与设置导入移至后台并限制 4 MB 上限；设置备份写入不再以 `try?` 吞掉编码错误。

### 命令行与基础设施
- **CLI 校验与自动化测试**：修复负值或溢出数值参数崩溃，补齐剩余 5 个子命令的 `--json` 与统一错误格式，复用共享 `ByteSize`，缩短单次 `status` 等待，为 `report` 添加截断标记，合并并发配置写回并新增 `CLITests` 测试套件。
- **CI、脚本与 Launchd**：最小化 CI 权限、修复 `l10n/check.py` 缺少 `.stringsdata` 时的假通过、改进发布与安装脚本清理逻辑，并优化 Helper 与 MonitorAgent 的 `KeepAlive` 策略。
