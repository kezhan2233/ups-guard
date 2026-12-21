# UpsGuard 绿色单文件版（v3.1.0）

> 产物：`dist\UpsGuard.exe`（86016 字节，约 84 KB）＋ 免安装包 `dist\UpsGuard-Portable-3.1.0.zip`（约 49 KB）｜ 目标：.NET Framework 4.8（Win10 1903+ / Win11 自带）
> 构建：`csharp\build.cmd`（调用系统自带 `csc.exe`，**不需要安装任何 SDK、不需要联网**）
> 与 PS 版 v2.1.6 的 `config.json` 字段、日志格式、`cancel.flag` / `config.dirty` 协议、单实例锁名完全兼容。

---

## 1. 为什么是"真绿色"

- 单个 exe，无安装、无注册表依赖（自启勾选才写 HKCU Run，且**移动目录后自动修正路径**）；
- 配置与日志都在 exe 同目录（`config.json`、`logs\`），整个文件夹拷走即完成迁移；
- 运行时只用系统自带的 .NET Framework 4.8，目标机零依赖；
- 内存实测约 **41 MB**（PS 托盘版约 135 MB），8 秒基准 CPU 约 0.05 秒。

## 2. 一个 exe 的全部形态

| 命令 | 作用 | 需要管理员 |
|---|---|---|
| 双击 / `UpsGuard.exe` | 托盘窗口（守护或只显示，取决于单实例锁） | 否 |
| `UpsGuard.exe --silent` | 静默托盘：只驻留通知区域、不弹主窗口（开机自启写进 `HKCU\...\Run`）；双击托盘图标才显示窗口 | 否 |
| `UpsGuard.exe --guard` | 无头守护循环（计划任务跑的就是它） | 否 |
| `UpsGuard.exe --once` | 电源状态自检，绝不关机 | 否 |
| `UpsGuard.exe --status` | 心跳/日志/会话0 判定守护是否在跑 | 否 |
| `UpsGuard.exe --drill` | 20 秒模拟断电演练，全程 DryRun | 否 |
| `UpsGuard.exe --cancel` | 写 `cancel.flag` 取消本次自动关机 | 否 |
| `UpsGuard.exe --power-apply` / `--power-restore` | 写入/还原系统电源策略 | **是** |
| `UpsGuard.exe --install` / `--uninstall` | 注册/卸载开机 SYSTEM 计划任务（自动提权） | **是** |
| `UpsGuard.exe --preview <png> [--alert]` | 离屏渲染界面截图 | 否 |
| `UpsGuard.exe --benchmark <秒>` | 内存/CPU 基准，写 `logs\benchmark-exe.txt` | 否 |
| `--config <path>` | 追加在任意命令后指定配置文件 | 否 |

注意：配置/日志/flag 都相对 **exe 所在目录**解析。想让它接管现有 PS 版的守护，把 exe 放到项目根目录再 `--install`（见 §4）。

## 3. 相对 PS 版的改进

- 全部 v2.1.6 修复内置（取消链路、备份值防覆盖、放行系统关机、坏配置保守回退、Floor 取整、遗弃锁接管、钳制、热加载、原子写+`.bak`）；
- 保存竞态进一步加固：唯一临时文件名 + 并发首建容错（PS 版 v2.1.6 同步修复）；
- UI 重写：TableLayoutPanel 容器布局，窗体可缩放、日志区随窗口变高；未声明 DPI 感知（见 §7），125%/150% 缩放下按设计像素渲染，内容不截断；
- 日志区升级为 RichTextBox：60 行尾部、按级别着色（OK 绿 / WARN 橙 / ERROR 红）；
- 托盘图标随电量/市电实时重绘，`DestroyIcon` 配对释放；
- 计划任务改用原生 `schtasks.exe` + XML 定义（不依赖 ScheduledTasks 模块，规避提权子进程 PSModulePath 缺系统路径的坑）；
- 自启注册表路径自愈：exe 被移动后下次启动自动改写 Run 值；
- **开机静默启动（v3.1.0）**：界面「系统与启动」新增「勾选=开机静默启动（只驻留托盘，不弹出本窗口）」（配置项 `SilentStart`，默认 `true`）。开机自启命令写作 `"…\UpsGuard.exe" --silent`，登录后只挂托盘不弹窗；手动双击 exe 仍正常开窗口；窗口点 X 仍是最小化到托盘，托盘右键「退出」才真正结束进程。自愈逻辑同时维护 `--silent` 参数，旧版写入的 Run 值下次启动自动补全。

## 4. 从 PS 版迁移（建议流程）

1. 把 `dist\UpsGuard.exe` 复制到项目根目录（与 `config.json` 同级）；
2. 先验证：`UpsGuard.exe --once`、`UpsGuard.exe --drill`；
3. 切换守护：`UpsGuard.exe --install`（UAC 一次；会覆盖同名计划任务 UpsGuard，指向 exe `--guard`）；
4. 复查：`UpsGuard.exe --status` 看心跳；日志出现 `==== UpsGuard v3.1.0 启动 ====`；
5. 回退：`UpsGuard.exe --uninstall` 后双击原 `Install-UpsGuard.cmd` 即回到 PS 版（旧版完整保留在 `backup\v2.1.5\` 与 `src\`）。

迁移前 PS 版与 exe 版可共存：单实例锁同名，谁先拿锁谁守护，后者自动"只显示"。

## 5. 重新构建

```cmd
csharp\build.cmd
```

产物在 `dist\UpsGuard.exe`。源码单文件 `csharp\UpsGuard.cs`（C# 5 语法，适配系统自带 csc），DPI 声明在 `csharp\UpsGuard.manifest`。

## 6. 已验证记录（v3.1.0）

- `--preview` 离屏渲染（`tests\preview-310.png`，636×819）：新增复选框显示完整、无裁切；
- `--silent` 启动（Win10 1909，2560×1600，125% 缩放）：进程存活约 33 MB、`MainWindowHandle=0`、可见顶层窗口数 0；托盘溢出区 UIA 识别到 `UpsGuard · 市电供电 · 电量 100%`；
- 双击托盘图标 → 窗口弹出（可见窗口数 1）；真实点击窗口 X → `CloseReason=UserClosing` → 取消关闭并隐藏，进程存活、可见窗口 0；再次双击托盘图标可重新打开；
- 托盘右键菜单 6 项正常，点「退出」→ `exiting=True` → 进程真正退出；
- 自启注册表值：启动 `--silent` 后自动修正为 `"…\dist\UpsGuard.exe" --silent`；
- 绿色包：`csharp\pack-portable.ps1` 产出 `dist\UpsGuard-Portable-3.1.0.zip`（50121 字节，exe 86016 字节，版本 3.1.0.0）。
- 排错备注：`PostMessage(WM_CLOSE)` 会被 WinForms 识别为 `CloseReason.TaskManagerClosing`（按设计放行退出），不等价于点 X；点 X 走 `CloseReason.UserClosing`，会最小化到托盘。

## 6.1 已验证记录（v3.0.1）

- `--once`：市电/电量/续航/管理员判定正确；
- `--drill`：AcLost → Counting×10 → Shutdown（DryRun 跳过）→ 正常退出，未执行任何关机；
- `--preview` 正常态/断电态离屏截图核对：布局无截断、横幅与取消按钮状态正确；
- `--benchmark 8`：工作集 40.9 MB / 私有 31.5 MB / CPU 0.05 s / 线程 15 / 句柄 370；
- 并发保存竞态：唯一临时名修复后，多进程同时首建配置不再丢失主文件。
- 绿色包实测：`UpsGuard-Portable-3.0.1.zip` 解压到全新临时目录后 `--once` / `--status` 均正常，无需任何安装；
- 计划任务定义：`--emit-task` 生成的 XML 断言通过（BootTrigger、S-1-5-18、HighestAvailable、禁电池限制、ExecutionTimeLimit=PT0S、Command 指向包内 exe）。

## 7. 关于 DPI：为什么声明"不感知"

本机为 125% 缩放（AppliedDPI=120）。WinForms 4.8 在 PerMonitorV2 下会做「保持物理尺寸」的反向换算，
把 620×780 的设计尺寸改写成 496×624，导致固定像素布局的右下内容（日志区、底部按钮）被裁掉——这是 v3.0.0 的实测缺陷。

试过的三条路：

1. 把 `AutoScaleDimensions` 在运行时改成 `DeviceDpi`：无效，框架仍算出 0.8 反比因子；
2. 关闭 `AutoScaleMode`（改 None）：无效，缩放发生在 DPI 感知路径上，与 AutoScale 无关；
3. **manifest 声明 `dpiAware=false` / `dpiAwareness=none`（当前采用）**：窗口按设计像素渲染，由系统统一放大，任何缩放比例下都不截断。

代价是 125% 缩放下界面略有轻微模糊（系统位图放大），换来的是布局绝对可靠；运维工具优先取"绝不裁切"。
如果后续要"既清晰又不裁切"，正解是引入 .NET 6+ 或用 WPF 重画，属于另一条技术栈，不在本版范围。