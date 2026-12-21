# Changelog

版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

## [3.1.0] - 2026-12-21

### 新增
- **开机静默启动**：勾上「开机静默启动」后，开机自启的注册表命令写成 `"…\UpsGuard.exe" --silent`，登录后只在通知区域（托盘）驻留图标，**不弹出主窗口**；双击托盘图标才打开窗口，点窗口 X 仍是"最小化到托盘"、进程继续守护。手动双击 exe 不受影响（仍正常开窗口）。
- 界面「系统与启动」新增复选框 **「勾选=开机静默启动（只驻留托盘，不弹出本窗口）」**，带悬停说明；配置项 `SilentStart`（默认 `true`，兼容旧版 config.json）。
- 托盘右键菜单里的「开机自动启动」开关同样按当前静默设置写入注册表。

### 变更
- 自启路径自愈 `HealAutoStartPath` 同时维护 `--silent` 参数：老版本写入的 `"…\UpsGuard.exe"` 下次启动/保存时自动补成 `"…\UpsGuard.exe" --silent`。
- 窗口关闭请求写入 INFO 日志（关闭原因 + 最小化到托盘 / 退出），便于排查"点 X 后进程还在/不在了"。
- PS 版 `src/UpsGuard.Core.ps1` 的默认配置与布尔键列表同步新增 `SilentStart`，避免 PS 版保存配置时丢弃该键（PS 版 GUI 本身未实现静默启动逻辑）。
- 版本号升至 3.1.0.0（exe 属性、清单、UI、`build.cmd` 注释同步）。

### 验证
- 实机 Windows 10（2560×1600，125% 缩放）用 `--silent` 启动：进程存活约 33 MB、`MainWindowHandle=0`、可见顶层窗口数 0，托盘溢出区 UIA 可识别 `UpsGuard · 市电供电 · 电量 100%` 图标；
- 鼠标双击托盘图标 → 窗口弹出（可见窗口数 1）；真实点击窗口 X → `CloseReason=UserClosing` → 取消关闭并 `Hide()`，进程存活、可见窗口数 0；再次双击托盘图标可重新打开；
- 托盘右键菜单 6 项正常（显示状态面板 / 演练 / 取消本次自动关机 / 开机自动启动 / 打开日志 / 退出），点「退出」→ `exiting=True` → 进程真正结束；
- `--preview` 离屏渲染（`tests\preview-310.png`，636×819）：新复选框显示完整、无裁切；
- 实测说明：`PostMessage(WM_CLOSE)` 会被 WinForms 识别为 `TaskManagerClosing`（按设计放行退出），不等价于点 X；点 X 走的是 `UserClosing`。

## [3.0.1] - 2026-12-14

### 修复
- **125% 缩放下窗口被压小、右下内容被裁**（v3.0.0 实机缺陷）：WinForms 4.8 在 PerMonitorV2 下按「保持物理尺寸」把 620×780 反向换算成 496×624，日志区与底部按钮落到窗口外。
  改为 manifest 声明 `dpiAware=false` / `dpiAwareness=none`，布局按设计像素渲染、由系统统一放大，任何缩放比例都不截断。
  试过但无效的两条路（`AutoScaleDimensions = DeviceDpi`、`AutoScaleMode.None`）已记录在 `docs/GREEN-EXE.md` §7。
- **预览图日志不换行**：`--preview` 渲染时把日志推进 TextBox 前统一成 CRLF，多行不再挤成一段。

### 变更
- 窗口改为可缩放（Sizable + `MinimumSize` 636×640），日志区随窗口拉高；根面板开 `AutoScroll` 兜底。
- 版本号升至 3.0.1.0（exe 属性、清单、UI 标题栏右侧、控制台横幅同步）。
- 新增免安装包 `dist\UpsGuard-Portable-3.0.1.zip`（exe + config.json + 使用说明.txt + 三个启动 cmd）。

### 验证
- 实机窗口 636×819（client 620×780），四行日志区、四个底部按钮、「应用电源策略」完整可见，经 PrintWindow 截图确认；
- zip 解压到全新临时目录：`--once` / `--status` 正常，不写注册表、不需要安装；
- `--emit-task` 生成的 XML：BootTrigger / S-1-5-18 / HighestAvailable / 禁电池限制 / ExecutionTimeLimit=PT0S / Command 指向包内 exe，全部断言通过。

## [3.0.0] - 2026-12-14

### 新增
- **绿色单文件版 `dist\UpsGuard.exe`**（约 56 KB，.NET Framework 4.8，系统自带 csc 构建，零依赖零安装）：
  托盘窗口 / `--guard` 无头守护 / `--install` / `--uninstall` / `--once` / `--status` / `--drill` / `--cancel` /
  `--power-apply` / `--power-restore` / `--preview` / `--benchmark` 全形态集成于一个 exe；
- UI 重写：TableLayoutPanel 容器布局 + manifest PerMonitorV2 DPI 感知；日志区 RichTextBox 60 行按级别着色；
- 计划任务改用原生 `schtasks.exe` + XML 定义（不依赖 ScheduledTasks 模块）；
- 自启注册表路径自愈：exe 移动后下次启动自动修正 HKCU Run 值；
- 文档 `docs/GREEN-EXE.md`：形态表、迁移流程、回退路径、验证记录。

### 修复
- 配置保存竞态加固：唯一临时文件名 + 并发首建容错（PS 版 v2.1.6 同步修复），多进程同时保存不再丢失主配置。

### 兼容性
- 与 PS 版 v2.1.6 的 config.json 字段、日志格式、cancel.flag / config.dirty 协议、单实例锁名完全兼容；可共存，谁持锁谁守护。

### 验证
- `--drill` 完整状态机（AcLost → Counting → Shutdown DryRun 跳过）；`--once` / `--preview` / `--benchmark` 全过；
- 内存实测 40.9 MB（PS 托盘版约 135 MB），8 秒 CPU 0.05 秒。

## [2.1.6] - 2026-12-14

### 修复
- **取消链路**：托盘版守护现在也消费 `cancel.flag`，`Cancel-UpsGuard.cmd` 对托盘模式生效；"只显示"模式的"立即取消"/托盘取消改为写 flag 文件，可取消 SYSTEM 守护的倒计时。
- **电源策略备份值被覆盖**：保存前合并磁盘上的 `PowerBackup*`，提权应用成功后回读同步配置，杜绝内存旧值在下次保存时抹掉备份值（此前会导致取消勾选后无法还原系统原值）。
- **FormClosing 拦截系统关机**：放行 WindowsShutDown / TaskManagerClosing / ApplicationExitCall，窗口不再成为"阻止关机的应用"。
- **坏配置保守回退**：配置原子写（临时文件 + NTFS Replace）并保留上一份好配置为 `.bak`；解析失败先回退 `.bak`；主备全坏时回退默认值并强制 DryRun，拒绝按默认参数真关机。
- **续航取整**：`[int]` 银行家舍入改 `[Math]::Floor`，修复"1 小时 60 分"类显示。
- **遗弃互斥锁接管**：守护崩溃遗弃锁后，`AbandonedMutexException` 视为已拿锁，新实例接管守护而非陷入"只显示"的保护真空。
- **配置校验**：数值字段类型纠正 + 范围钳制（手改越界不再导致 GUI 启动崩溃）；字符串 `"false"` 不再被误判为 true。
- **热加载**：守护中的托盘窗口也消费 `config.dirty` 并同步控件；CLI 热加载同步 LogPath。
- **-Status 误报**：日志年龄兜底仅在心跳文件不存在时使用，避免只显示窗口的写日志污染判定。
- **卸载判定**：任务不存在视为"已卸载"成功，不再报失败。

### 变更
- DPI 感知（SetProcessDPIAware + AutoScaleMode.Dpi），布局随系统缩放比例放大。
- 托盘图标随电量/市电状态实时重绘，DestroyIcon 配对释放句柄。
- 休眠命令发出后横幅改为"立即执行，无法撤销"并禁用取消；休眠成功后不再发无意义的 `shutdown /a`。
- 只显示模式禁用演练按钮并附说明（状态机不在本进程）。
- 日志区刷新由"墙钟秒 % 5"改为 5 秒节流。

### 验证
- 新增 `tests/Test-UpsGuard.ps1`：24 条可失败断言（取整 / 原子写与 .bak / 钳制 / 坏配置恢复链 / 遗弃锁接管 / 状态机演练 / 心跳），TEMP 沙箱运行全过，不触碰在役配置。
- 四个脚本 ParseFile 0 错误；`-Once` 自检正常；离屏渲染截图核对无布局回归。

## [2.1.5] - 2026-12-14

### 变更
- **三个勾选框统一为「勾选=…」句式**，直接写明勾上之后的效果，消除"勾上是关闭还是开启"的歧义：
  - `勾选=电池供电时禁用睡眠/休眠`
  - `勾选=禁用系统休眠`
  - `勾选=开机自动启动`
- 每个勾选框补悬停提示，说明取消勾选会还原首次修改前备份的原值。

### 新增
- **`docs/OPERATIONS.md` 操作手册**：一页速查、三种运行形态对比与切换、界面逐项说明、`config.json` 全字段、命令行全参数、状态机、运行时文件、标准流程、排错表、验证记录、已知限制、Roadmap。

## [2.1.4] - 2026-12-14

### 新增
- **托盘窗口「只显示」模式**：全局单实例锁被 SYSTEM 守护持有时自动识别，不再重复守护；守护状态显示「系统级守护在运行」，横幅提示「另一个守护（计划任务）正在后台运行 · 本窗口仅显示状态」，电量/市电状态仍然实时刷新。
- **配置热加载**：GUI 保存后写 `config.dirty`，命令行守护下一轮重读配置并记日志，无需 `Restart-ScheduledTask`。
- **`Switch-To-TrayMode.cmd`**：一次双击完成「提权卸载计划任务 → 打开托盘窗口 → 勾好开机自启」；GUI 新增 `-AutoStart`。
- 截图专用参数 `-PreviewActive`（渲染"自己是守护"的状态，避免文档图里出现只读模式）。

### 修复
- 单实例锁被拒时不再退回 `Local\` 起第二个守护，改为"只显示"语义（此前会造成双守护）。
- 合并 `Initialize-UgRuntime` 里重复的两条 WARN 日志。

## [2.1.3] - 2026-12-14

### 新增
- **`-Status` / `Status-UpsGuard.cmd`**：查守护是否真在跑。依据心跳文件 `logs\guard.heartbeat`（每 25 秒刷新），跨会话跨权限可读；无心跳时退回「会话 0 进程 + 日志写入时间」。
- 守护循环写心跳文件（节流 25 秒）。

### 修复
- **安装结果误报「安装未完成」**：父进程用 `Get-ScheduledTask` 判断，而 SYSTEM 主体注册的任务对标准用户不可见 → 明明装上了却报失败。改为提权子进程写 `logs\install-result.json`，父进程读该文件判定。
- 卸载先 `Stop-ScheduledTask` 再删除，避免 SYSTEM 守护变孤儿进程。
- 结果窗明确提示「SYSTEM 任务对普通用户不可见，属正常」。

## [2.1.2] - 2026-12-14

### 变更
- `Install-UpsGuard.cmd` / `Uninstall-UpsGuard.cmd` 改为**隐藏窗口拉起** PowerShell 并立刻 `exit`：双击后黑色控制台不再停留，只剩对话框与 UAC。

### 修复
- **单实例锁导致崩溃**：计划任务以 SYSTEM 身份持有 `Global\UpsGuard_SingleInstance` 时，普通用户的托盘/命令行实例连"打开"该互斥体都会被拒（DACL 不含当前用户），`New-Object Mutex` 直接抛异常 → 进程起不来。改为 **Global → Local → 无锁** 三级回退，任何情况下都不再阻塞启动，并在日志里说明。
- 说明窗曾用无 owner 的 `MessageBox`，可能弹在别的窗口后面导致用户看不到（表现为"双击后什么都没发生"）。改为**透明置顶的 owner 窗体**再弹框。
- 提权结果不再只听子进程退出码，改为**回读计划任务真实状态**判定，并区分「已取消 / 未装上 / 安装完成」三种结局弹不同结果窗。
- 安装过程写入 `logs\install.log`，便于排查提权后仍失败的情况。

## [2.1.1] - 2026-12-14

### 新增
- `Install-UpsGuard.cmd` / `Uninstall-UpsGuard.cmd` 双击入口。
- 安装前先弹说明窗口：讲清为什么需要管理员、点「是」后会发生什么（UAC）、不想提权时的两种替代方案，再请求 UAC。用 `-NoPrompt` 可跳过。
- `-DryRun` 只打印任务定义（触发器 / 身份 / 参数 / 关键设置 / 是否已存在），不做任何更改、不需要管理员。

### 修复
- `-DryRun` 里「不限时长」误判为 False（`TimeSpan` 与字符串 `PT0S` 直接比较恒为假）。

## [2.1.0] - 2026-12-14

### 新增
- **系统电源策略开关**（界面「系统与启动」组）：
  - 「电池供电时禁止睡眠/休眠」——改写直流侧 `STANDBYIDLE` / `HIBERNATEIDLE`，改前备份原值，取消勾选可原样还原。
  - 「彻底关闭系统休眠」——`powercfg /h off`，与 `Action: Hibernate` 互斥，勾选时自动把动作改回关机。
  - 新增 `Apply-PowerPolicy.cmd` 与 CLI 参数 `-PowerApply` / `-PowerRestore`（需管理员）。
- **开机自启**统一进「系统与启动」组，并与托盘菜单的勾选状态双向同步。
- **资源占用基准** `-Benchmark <秒>`：离屏跑指定秒数后自报工作集/私有内存/CPU/线程/句柄，写 `logs\benchmark-gui.txt`。
- `-Once` 自检新增「电池待机超时 / 系统休眠状态 / 是否管理员」。
- README 新增：系统电源策略、资源占用实测表、兼容性表、两条 FAQ。

### 修复
- `Get-UgHibernateEnabled` 在 `HibernateEnabled` 值不存在的机器上会误报"已关闭"，改为三级回退（`HibernateEnabled` → `HibernateEnabledDefault` → 默认 true）。
- 界面文案与「应用电源策略」按钮重叠，缩短复选框文案并右移按钮。

## [2.0.0] - 2026-12-14

### 新增
- **托盘桌面版** `src/UpsGuard.Gui.ps1`：状态卡片、倒计时横幅、设置面板、日志预览、托盘右键菜单、开机自启开关。
- **核心引擎拆分** `src/UpsGuard.Core.ps1`：状态机改为单步函数 `Step-UgGuard`，可被 CLI 循环或 GUI 定时器驱动，便于无头测试。
- 无头验证开关：`-SelfTest`（写状态文件）、`-RenderPreview`（离屏渲染 PNG）。
- `-Once` 自检增加续航、充电、电量低/临界等字段。
- 文档：README 重写、界面截图、与同类项目对比、Roadmap、FAQ、LICENSE(MIT)。

### 变更
- 入口从根目录 `UpsGuard.ps1` 迁移到 `src/UpsGuard.Cli.ps1`；计划任务与 `.cmd` 启动器同步更新。
- 通知改为事件驱动：`Step-UgGuard` 返回事件列表，CLI 用 Toast/msg.exe，GUI 用托盘气泡。
- `.cmd` 启动器改为纯 ASCII，避免 cmd.exe 在 GBK 代码页下显示乱码。

### 修复
- `[uint32]0x80000000` 在 PowerShell 5.1 下被解析为 int32 导致 `SetThreadExecutionState` 抛错，改用 `2147483648`。
- PowerShell 5.1 读取无 BOM 的 UTF-8 脚本中文乱码 —— 所有 `.ps1` 统一保存为 UTF-8 with BOM。

## [1.0.0] - 2026-12-14

### 新增
- 首个可用版本：`GetSystemPowerStatus` 轮询、断电宽限期、电量阈值、`shutdown` 撤销、防睡眠、单实例互斥体、日志滚动、计划任务安装/卸载。
