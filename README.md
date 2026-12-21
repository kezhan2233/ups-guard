# UpsGuard

> 把笔记本的电池当作 UPS：市电一断就开始倒计时，倒计时没被"来电"打断，就自动安全关机。

![platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-0078D6)
![powershell](https://img.shields.io/badge/PowerShell-5.1%2B%20%7C%207.x-5391FE)
![deps](https://img.shields.io/badge/dependencies-zero-brightgreen)
![license](https://img.shields.io/badge/license-MIT-blue)

![界面截图](docs/screenshot-v3.png)

## 下载即用

| 入口 | 说明 |
|---|---|
| **绿色 exe（推荐）** | 到 [Releases](../../releases/latest) 下载 `UpsGuard-Portable-3.1.0.zip`（约 49 KB），解压双击 `UpsGuard.exe` 即可。单文件 84 KB，免安装、免 .NET SDK，目标机只需要系统自带的 .NET Framework 4.8（Win10 1903+ / Win11 内置） |
| **源码运行（PowerShell 版）** | 克隆仓库后双击 `Start-UpsGuard.cmd`。零依赖，系统自带 PowerShell 就能跑 |

两个形态**协议完全兼容**：同一份 `config.json`、同一套日志、同一个单实例锁，可以混用，谁先拿到锁谁当守护。

> 📖 **完整操作手册（所有按钮、开关、参数、排错）**：[docs/OPERATIONS.md](docs/OPERATIONS.md)
> 📦 **绿色版形态表、迁移流程、DPI 取舍**：[docs/GREEN-EXE.md](docs/GREEN-EXE.md)

---

## 为什么需要它

台式机断电，数据就没了，所以大家买 UPS。笔记本本来就有电池，但它默认只是个"续航工具"：市电断掉后你可能还在敲代码、开着十几个窗口，直到电池耗尽、系统硬关机 —— 该丢的还是丢了。

**笔记本电池 = 一块免费的内置 UPS**，缺的只是"市电断了要主动关机"这层逻辑。UpsGuard 补的就是这一层：

- 适配器一拔 → 立刻知道，并开始倒计时；
- 倒计时内插回去 → 自动取消，什么都不发生；
- 倒计时走完 → 调用系统 `shutdown`，优雅关机；
- 电量见底 → 不等倒计时，立刻关机。

整个过程零依赖：Windows 自带 PowerShell + `kernel32!GetSystemPowerStatus`，不装运行时、不装服务、不联网。

---

## 特性

| | |
|---|---|
| **两级保险** | 断电宽限期（默认 120 秒）+ 低电量阈值（默认 20%），任一触发即关机 |
| **来电自动取消** | 宽限期内恢复市电会撤销全部计划；已发出关机命令时用 `shutdown /a` 撤销 |
| **一键演练** | 托盘菜单 / `-ForceDryRun` 模拟断电跑完整流程，**绝不会真的关机** |
| **防睡觉** | 断电期间调用 `SetThreadExecutionState` 阻止系统自动睡眠，保证关机动作能执行 |
| **睡眠/休眠开关** | 可选「电池供电时禁止睡眠」和「彻底关闭系统休眠」，一键写进系统电源计划，也能原样还原 |
| **开机自启** | 托盘版勾选即写 `HKCU\...\Run`（无需管理员），可配合「开机静默启动」只驻留托盘、不弹窗；命令行版用计划任务，SYSTEM 身份、未登录也生效 |
| **可换动作** | `Shutdown`（关机）或 `Hibernate`（休眠，保留现场，来电后可续） |
| **单实例保护** | 命名互斥体，托盘程序和计划任务同时存在也不会互相打架 |
| **托盘常驻** | WinForms 界面：实时状态、倒计时横幅、设置项、日志预览、开机自启开关、开机静默启动开关 |
| **中文日志** | `logs\upsguard.log`，带时间戳，超过 2 MB 自动滚动 |
| **单文件绿色版** | v3.0.0 起提供 C# WinForms 版：一个 84 KB 的 exe 集成窗口/无头守护/安装卸载/演练全形态，内存约 41 MB（PS 托盘版 135 MB） |

---

## 三种用法

### 方式 A：绿色 exe（推荐，免安装）

解压 `UpsGuard-Portable-3.1.0.zip` 后：

- 双击 `UpsGuard.exe` → 托盘窗口，实时显示市电/电量/续航，断电弹倒计时横幅，可点"立即取消"；
- 想开机自动驻留托盘：窗口「系统与启动」勾上「勾选=开机自动启动」+「勾选=开机静默启动（只驻留托盘，不弹出本窗口）」→ 保存并应用。之后开机只在右下角托盘区出现电池图标（可能在 ^ 溢出面板里），不弹窗口；双击托盘图标才打开窗口，点 X 回到托盘；
- 双击 `安装开机守护.cmd` → 注册成 SYSTEM 计划任务（开机即启动，未登录也生效，UAC 一次）；
- 双击 `查看守护状态.cmd` / `卸载开机守护.cmd` → 查状态 / 卸干净。

命令行等价（一个 exe 全覆盖，详见 [docs/GREEN-EXE.md](docs/GREEN-EXE.md)）：

```powershell
UpsGuard.exe --once            # 只读自检，绝不关机
UpsGuard.exe --status          # 守护是否在跑（心跳 / 日志 / 会话0进程）
UpsGuard.exe --drill           # 20 秒断电演练，全程 DryRun
UpsGuard.exe --cancel          # 取消本次自动关机
UpsGuard.exe --silent          # 静默启动：只驻留托盘，不弹主窗口（开机自启用）
UpsGuard.exe --install         # 注册 SYSTEM 计划任务（自动提权）
UpsGuard.exe --uninstall       # 卸载
```

### 方式 B：PowerShell 托盘软件

双击 **`Start-UpsGuard.cmd`**，右下角出现托盘图标，主界面如下：

- 顶部卡片：市电状态 / 电池电量 / 预计续航 / 守护状态
- 中间横幅：市电正常时是灰色；断电变橙色并显示倒计时，右侧"立即取消"
- 下方设置：改完点"保存并应用"立即生效，同时写入 `config.json`
- **系统与启动**：电池供电时禁止睡眠/休眠、彻底关闭系统休眠、开机自动启动（后两项改动系统设置，需点"应用电源策略"并确认 UAC）
- 关闭窗口 = 最小化到托盘；真正退出请用托盘右键菜单

想开机自启，勾选界面里的"开机自动启动"，或托盘右键里勾选（写 `HKCU\...\Run`，无需管理员）。

> 不需要管理员权限 —— 关机由当前用户调用 `shutdown` 即可。

### 方式 C：命令行 / 计划任务（无人值守，PowerShell 版）

适合"开机就守护、锁屏也守护、根本不想要窗口"的场景。**双击 `Install-UpsGuard.cmd` 即可**：

0. 双击后那个黑色控制台窗口会**立刻消失**（它只是启动器，用隐藏窗口拉起安装脚本），不会一直挂在桌面上；
1. 接着弹一个说明窗口（透明置顶，不会被别的窗口挡住），讲清要做什么、为什么需要管理员、点「是」之后会发生什么、以及不想给权限时的替代方案；
2. 点「是」→ Windows 弹 UAC → 选「是」；
3. 提权子进程完成注册并启动守护，把它读到的**真实任务状态**写进 `logs\install-result.json`，父进程据此弹结果窗（任务状态 / 触发器 / 运行身份 / 上次运行与结果）；
4. 两步都记录在 `logs\install.log`。

> ⚠️ **以 SYSTEM 身份注册的计划任务，普通用户在任务计划程序或 `Get-ScheduledTask` 里看不到** —— 这是权限过滤，不代表没装上。判断有没有在跑请用下面的状态查询。

### 怎么确认它真的在跑

```powershell
# 双击也行
powershell -ExecutionPolicy Bypass -File .\src\UpsGuard.Cli.ps1 -Status
```

```
  UpsGuard v2.1.6 守护状态
  ----------------------------------------
  守护     : 运行中（心跳 12 秒前）
  计划任务 : 不可见（若以 SYSTEM 注册属正常）
  会话0进程: 1 个（SYSTEM 计划任务通常在这里）
  心跳     : 12 秒前
  日志     : 3 秒前写入
  ----------------------------------------
```

判断依据是**心跳文件** `logs\guard.heartbeat`（每 25 秒刷新一次），跨会话、跨权限都能读，不受"看不见任务"影响。老版本没有心跳时会退回看日志写入时间与会话 0 进程。

> 计划任务版**故意没有托盘图标**：它以 SYSTEM 跑在会话 0，托盘图标在用户会话里根本看不见。想要图标请用托盘版，并在两者之间**二选一**。

在「说明窗」里点「否」= 什么都没改。UAC 里点「否」同理，会得到一个明确的"已取消，未做任何更改"提示。

想先看清楚会注册成什么样，可以只看不装（不需要管理员）：

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-UpsGuard.ps1 -DryRun
```

输出示例：

```
任务名     : UpsGuard
触发器     : 开机时启动（AtStartup）
运行身份   : SYSTEM（ServiceAccount，最高权限）
参数       : -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "...\src\UpsGuard.Cli.ps1"
设置       : 允许用电池启动=True / 切电池后停止=False / 不限时长=True / 失败重启 3 次
```

默认 `-Mode System`：开机启动、SYSTEM 身份、无任何窗口、未登录也生效。
想收得到桌面通知就用 `-Mode User`（登录时启动，**不需要管理员**，代价是登录瞬间闪一下窗口）。

卸载：双击 `Uninstall-UpsGuard.cmd`，或

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-UpsGuard.ps1 -Uninstall
```

> 两种方式**可以共存**（v2.1.4 起）：计划任务负责守护，托盘窗口会自动认出"已有系统级守护"，进入「只显示」模式（守护状态显示 `系统级守护在运行`），**不会重复守护**。窗口里改完点"保存并应用"会写一个 `config.dirty`，后台守护下一轮自动热加载，不用重启任务。
>
> 想让托盘自己当守护（不装计划任务）：双击 **`Switch-To-TrayMode.cmd`** —— 它会弹一次 UAC 卸掉任务，然后打开窗口并顺手勾好开机自启。

---

## 先验证，再真拔电源

```powershell
# 1) 只读一次电源状态，不关机
powershell -ExecutionPolicy Bypass -File .\src\UpsGuard.Cli.ps1 -Once

# 2) 完整演练：模拟断电 + 10 秒宽限期，只打日志不关机（也可以双击 Test-UpsGuard.cmd）
powershell -ExecutionPolicy Bypass -File .\src\UpsGuard.Cli.ps1 -SimulateBattery -ForceDryRun -ConfigPath .\config.demo.json

# 3) 真机测试：拔掉适配器，看 logs\upsguard.log；
#    宽限期内插回去，应看到“市电已恢复（本次断电持续 N 秒），取消关机计划”
```

---

## 界面

断电倒计时状态（横幅变橙、守护状态变红、`立即取消` 由灰变可点）：

![断电倒计时](docs/screenshot-v3-alert.png)

PowerShell 版的界面长得一样，截图见 [docs/OPERATIONS.md](docs/OPERATIONS.md)。

---

## 配置（`config.json`）

| 键 | 默认 | 说明 |
|---|---|---|
| `PollIntervalSeconds` | `5` | 轮询间隔，越小越灵敏，但更费电；5 秒足够 |
| `DelayBeforeShutdownSeconds` | `120` | **断电宽限期**：这段时间内来电就取消。建议 60~180 |
| `ShutdownCountdownSeconds` | `30` | 最终关机倒计时，期间可 `shutdown /a` 撤销；0 = 立即 |
| `BatteryThresholdPercent` | `20` | 电量低于此值不等宽限期，立刻执行动作 |
| `Action` | `"Shutdown"` | `Shutdown` 或 `Hibernate`（休眠需先 `powercfg /h on`） |
| `ForceCloseApps` | `true` | 关机时 `/f` 强杀阻塞关机的程序（可能丢未保存内容） |
| `Notify` | `true` | 是否弹通知（Toast；SYSTEM 模式下可能不显示） |
| `KeepAwakeWhileOnBattery` | `true` | 断电期间阻止系统自动睡眠（运行时生效，不改系统设置） |
| `ManageSleepSettings` | `false` | 电池供电时禁止睡眠/休眠（写系统电源计划，需管理员） |
| `DisableHibernate` | `false` | 彻底关闭系统休眠 `powercfg /h off`（需管理员） |
| `PowerBackup*` | `-1` | 改电源设置前备份的原值，用于"还原" |
| `DryRun` | `false` | `true` = 只演练不关机 |
| `LogFile` | `"logs\\upsguard.log"` | 日志路径，相对项目根目录 |
| `LogMaxSizeKB` | `2048` | 日志滚动阈值 |

改完配置需要**重启守护**：托盘程序点"保存并应用"即可；计划任务执行 `Restart-ScheduledTask -TaskName UpsGuard`。

---

## 系统电源策略（两个开关，可选）

默认电源计划里，**电池供电下闲置 4 分钟就会进入 S0 低电量待机** —— 待机会节流定时器，守护的关机动作可能拖后甚至不触发。所以界面上给了两个开关，勾选后点"应用电源策略"写进系统：

1. **电池供电时禁止睡眠/休眠**（推荐）：把直流侧的 `STANDBYIDLE`、`HIBERNATEIDLE` 置为 0（从不），并先备份原值；取消勾选会**原样还原**。
2. **彻底关闭系统休眠**：`powercfg /h off`，删掉 `C:\hiberfil.sys`（约等于内存大小的磁盘空间）。与"断电动作 = 休眠"互斥，勾选时程序会自动把动作改回关机。

两者都要管理员权限，所以点按钮时会弹一次 UAC；也可以右键「以管理员身份运行」`Apply-PowerPolicy.cmd`。

命令行等价操作：

```powershell
powershell -ExecutionPolicy Bypass -File .\src\UpsGuard.Cli.ps1 -PowerApply     # 按 config 应用
powershell -ExecutionPolicy Bypass -File .\src\UpsGuard.Cli.ps1 -PowerRestore   # 还原成改之前
```

⚠️ 改的是**当前电源计划**，重启后依然有效。不想要了请先取消勾选并重新应用（或 `-PowerRestore`），别只是卸载程序。

---

## 资源占用（本机实测）

Win10 1909 / 16 GB 内存，用内置 `-Benchmark` 采样 20~30 秒：

| 形态 | 工作集 | 私有内存 | CPU（单核占比） | 线程 / 句柄 |
|---|---|---|---|---|
| **绿色 exe：托盘窗口（v3.1.0）** | **41 MB** | 32 MB | ≈ 0%（8 秒 0.05 s） | 15 / 370 |
| 命令行守护（5 秒轮询） | 67 MB | 62 MB | ≈ 0%（30 秒内 < 10 ms） | 12 / 569 |
| PowerShell 托盘程序（GUI 常驻） | 135 MB | 113 MB | ≈ 0.5%（20 秒 0.09 s） | 29 / 727 |
| 对照：裸 PowerShell 5.1 | 64 MB | 60 MB | — | 23 |

结论：**C# 版的常驻开销只有 PowerShell 托盘版的三分之一**，界面和日志区一样不少。

```powershell
# 自己复核
.\dist\UpsGuard.exe --benchmark 8                                              # 结果写 dist\logs\benchmark-exe.txt
powershell -ExecutionPolicy Bypass -File .\src\UpsGuard.Gui.ps1 -Benchmark 20   # 结果写 logs\benchmark-gui.txt
```

---

## 兼容性

| 系统 | 结论 |
|---|---|
| Windows 10（1809+，含 LTSC） | ✅ 本机实测（Win10 1909 专业工作站版） |
| Windows 11（21H2+） | ✅ 可用，无 API 差异（`GetSystemPowerStatus` + WinForms 都还在） |
| Windows 7 / 8.1 | ⚠️ 理论可用（PowerShell 3+），未测试 |
| Windows Home 版 | ✅ 可用；只是没有 `msg.exe`，通知降级为 Toast 或仅日志 |
| Modern Standby（S0ix）机型 | ✅ 可用，本机就是 S0 机型（无 S1/S2/S3） |

运行前提：

- **绿色 exe**：Windows 10 1903+ / 11，系统自带 .NET Framework 4.8（Release ≥ 528040）。不需要 PowerShell、不需要安装运行时。
- **PowerShell 版**：PowerShell 5.1（Win10/11 自带）或 7.x + .NET Framework 4.x（WinForms 依赖，系统自带）。

两条路都不需要 Python / Node / 常驻管理员权限。

---

## 工作原理

```mermaid
stateDiagram-v2
    [*] --> 市电供电
    市电供电 --> 宽限期: 检测到 ACLineStatus=0
    宽限期 --> 市电供电: 市电恢复 / shutdown /a 撤销
    宽限期 --> 宽限期: 倒计时（每秒刷新）
    宽限期 --> 关机: 超时 或 电量 ≤ 阈值
    关机 --> [*]
```

核心只有一条判断链（`src/UpsGuard.Core.ps1` 的 `Step-UgGuard`）：

```
读电源状态 → 在电池上吗？
  ├─ 不在 → 若之前断过电：撤销计划、shutdown /a、解除防睡眠、心跳日志
  └─ 在   → 首次进入：记时间、弹通知、请求保持唤醒
              ├─ 已手动取消 → 只记日志
              ├─ 已发关机命令 → 等系统关闭（来电则撤销）
              ├─ 电量 ≤ 阈值 → 立即执行动作
              ├─ 断电时长 ≥ 宽限期 → 执行动作
              └─ 否则 → 更新倒计时
```

几个实现细节：

- **电源状态**：`GetSystemPowerStatus`。`ACLineStatus` 0=电池 1=市电 255=未知，**未知按市电处理**，宁可漏关也不误关。
- **关机不用自己等**：把倒计时交给 `shutdown.exe /t N`，这样系统层面也能 `shutdown /a` 撤销，用户随时能反悔。
- **架构拆分**：`Core`（无 UI 的状态机单步函数）→ `Cli`（`while` + `Start-Sleep`）→ `Gui`（`Timer` 每秒 tick）。同一套逻辑被两条路径复用，也方便无头测试。

---

## 与同类方案对比

| 方案 | 形态 | 依赖 | 相对本项目 |
|---|---|---|---|
| **UpsGuard**（本项目） | PowerShell + 托盘 GUI | 无 | 笔记本内置电池即 UPS、中文界面、可演练 |
| [chribonn/UPSM](https://github.com/chribonn/UPSM)（Watch-Win32_UPS） | PowerShell 脚本 | PowerShell 7 | 偏运维：邮件告警 + 动作脚本，无 GUI、无宽限期概念 |
| [StNekroman/WinACNotifications](https://github.com/StNekroman/WinACNotifications) | C++ 小工具 | 无 | 只在 AC 状态变化时跑自定义命令，没有倒计时/阈值/防睡眠 |
| [NUT](https://networkupstools.org/) / apcupsd | 守护进程 | 需要真 UPS 硬件 | 专业但门槛高，笔记本用不上 |
| USB 继电器 + 智能插座（DIY） | 硬件方案 | 继电器 | 能实现"断电即断插座"，但需要动硬件 |

如果你要监控的是**外部 UPS 或群晖**，别用本项目，直接用 NUT / apcupsd。

---

## 局限性（务必先读）

1. **睡眠状态下无能为力。** 断电那一刻如果机器在睡眠/休眠，没有任何用户态程序能计时。请把电源计划里的"睡眠"设为"从不"，并合盖动作设为"不采取任何操作"；同时建议配 Windows 自带的临界电池兜底：

   ```powershell
   powercfg /setdcvalueindex SCHEME_CURRENT SUB_BATTERY BATACTIONCRIT 2   # 2=休眠
   powercfg /setdcvalueindex SCHEME_CURRENT SUB_BATTERY BATLEVELCRIT 10
   powercfg /setdcvalueindex SCHEME_CURRENT SUB_BATTERY BATLEVELLOW 15
   powercfg /setactive SCHEME_CURRENT
   ```

2. **`ForceCloseApps: true` 会强杀阻塞关机的程序。** 更在意数据完整性就改成 `false`（但个别程序可能把关机卡住）。
3. **`-Mode System` 下 Toast 可能不显示**（session 0 隔离），日志一定写。要稳定的可视化提醒用托盘程序。
4. **台式机无效** —— 没有电池就没有缓冲，断电直接黑屏。
5. **不处理瞬时掉电、蓝屏、死机** —— 瞬时掉电本来就被电池直接顶住了，不需要关机。
6. **移动/重命名项目目录后**，计划任务里的路径会失效，需重跑 `Install-UpsGuard.ps1`。

---

## Roadmap

- [x] 打包为免 PowerShell 的单文件 `.exe`（v3.0.0 完成，v3.0.1 修好高 DPI 裁切；GitHub Actions 自动构建、打 tag 自动发 Release）
- [x] 开机静默启动：开机自启只驻留托盘、不弹主窗口（v3.1.0）
- [ ] 改用事件驱动 `SystemEvents.PowerModeChanged`，去掉轮询、响应更快更省电
- [ ] 关机前钩子：自动保存/关闭指定程序（如虚拟机、数据库）
- [ ] 断电事件 Webhook / 邮件 / 企业微信通知
- [ ] 断电历史统计与月报
- [ ] 多语言（English / 繁體）

---

## 目录结构

```
ups-guard/
├─ Start-UpsGuard.cmd        双击启动 PowerShell 托盘程序（无控制台窗口）
├─ Test-UpsGuard.cmd         双击演练（绝不真关机）
├─ Cancel-UpsGuard.cmd       双击取消本次自动关机
├─ Apply-PowerPolicy.cmd     以管理员应用睡眠/休眠策略
├─ Install-UpsGuard.cmd      双击安装开机计划任务（PS 版，先弹说明再提权）
├─ Uninstall-UpsGuard.cmd    双击卸载
├─ Status-UpsGuard.cmd       双击查看守护是否在跑（心跳 / 日志 / 会话0进程）
├─ Switch-To-TrayMode.cmd    一键从计划任务切到托盘模式（提权卸载 → 开窗口 → 自启）
├─ 上传到GitHub.cmd          一键把仓库推到远端（自动带本地代理）
├─ Install-UpsGuard.ps1      安装/卸载脚本本体（支持 -DryRun / -NoPrompt）
├─ config.json               正式配置
├─ config.demo.json          演练配置（10 秒宽限期）
├─ src/                      PowerShell 版
│  ├─ UpsGuard.Core.ps1      核心：电源检测 / 状态机 / 配置 / 日志 / 通知
│  ├─ UpsGuard.Cli.ps1       命令行守护（计划任务入口）
│  └─ UpsGuard.Gui.ps1       WinForms 托盘程序
├─ csharp/                   C# 绿色版（v3.x）
│  ├─ UpsGuard.cs            单文件源码：Native / Engine / MainForm / Installer
│  ├─ AssemblyInfo.cs        版本与产品信息
│  ├─ UpsGuard.manifest      DPI 声明与执行级别
│  ├─ UpsGuard.ico           6~7 档尺寸图标（make-icon.ps1 生成）
│  ├─ build.cmd              调系统自带 csc 编译到 dist\UpsGuard.exe
│  ├─ make-icon.ps1          程序化绘制图标
│  ├─ pack-portable.ps1      打绿色包（目录 + zip）
│  └─ packaging/             绿色包模板（默认配置 / 使用说明 / 三个启动器）
├─ tests/                    回归测试与截图工具
│  ├─ Test-UpsGuard.ps1      24 条可失败断言，TEMP 沙箱运行
│  ├─ Restart-UpsGuardTask.ps1  提权重启在役任务（schtasks）
│  └─ capture-live.ps1       PrintWindow 实机抓图
├─ .github/workflows/build.yml  CI：编译 + 打包 + tag 自动发 Release
├─ docs/                     截图 + 操作手册 + 绿色版手册
└─ logs/                     运行日志（自动创建，不入库）
```

## 开发与测试

构建绿色 exe（不需要 .NET SDK，用系统自带 csc）：

```cmd
csharp\build.cmd            :: -> dist\UpsGuard.exe
csharp\pack-portable.ps1    :: -> dist\UpsGuard-Portable\ + dist\UpsGuard-Portable-<版本>.zip
```

无头自检（不开界面、不关机）：

```powershell
# 命令行版
powershell -ExecutionPolicy Bypass -File .\src\UpsGuard.Cli.ps1 -Once

# 图形版：把状态写入 logs\gui-selftest.txt 后退出
powershell -ExecutionPolicy Bypass -File .\src\UpsGuard.Gui.ps1 -SelfTest

# 界面离屏渲染成 PNG（用于截图/改版后检查布局）
powershell -ExecutionPolicy Bypass -File .\src\UpsGuard.Gui.ps1 -RenderPreview .\docs\screenshot.png
.\dist\UpsGuard.exe --preview .\docs\screenshot-v3.png            # 正常态
.\dist\UpsGuard.exe --preview .\docs\screenshot-v3-alert.png --alert  # 断电态
```

回归测试（24 条断言，在 TEMP 沙箱里跑，不碰在役配置）：

```powershell
powershell -ExecutionPolicy Bypass -File .\tests\Test-UpsGuard.ps1
```

写脚本时注意：**PowerShell 5.1 读取无 BOM 的 UTF-8 `.ps1` 会把中文变成乱码**，所有 `.ps1` 请保存为 *UTF-8 with BOM*（`.cmd` 反而要保持纯 ASCII）。

## FAQ

**会不会误关机？**
不会 —— 单次插排松动只会在宽限期内倒计时，来电即撤销。真想继续用电池，点"立即取消"或双击 `Cancel-UpsGuard.cmd`，本次断电就不再关机（来电后自动重新武装）。

**一直插着电，这个程序费电吗？**
默认 5 秒读一次电源状态，是内核调用，开销可以忽略。

**杀软 / Defender 会拦吗？**
全是纯文本脚本，不编译、不联网、不写系统目录。如果被拦，把项目目录加入白名单；执行策略用 `-ExecutionPolicy Bypass` 只为本次运行放行。

**会不会把我系统电源设置改乱？**
只有「系统与启动」里那两个勾选框会动系统设置，而且改动前会把原值写进 `config.json` 的 `PowerBackup*`，取消勾选再点"应用电源策略"就原样还原；命令行 `-PowerRestore` 效果相同。默认两个都是不勾的，程序不会偷偷改。

**电脑重启后守护还在吗？**
在。托盘版勾选"开机自动启动"会写 `HKCU\...\Run`（登录后拉起，不需要管理员）；命令行版用计划任务 `-Mode System`，开机即启动，连登录都不用。两者选一个即可。

**能不能只在特定时间段生效？**
目前没有内置。可以用计划任务的触发器限定，或改 `Step-UgGuard` 加一个时间窗判断（欢迎 PR）。

## License

[MIT](LICENSE) © 2026

## 致谢

- 电源状态接口参考 Windows `GetSystemPowerStatus` 官方文档
- 同类思路参考 [chribonn/UPSM](https://github.com/chribonn/UPSM)、[StNekroman/WinACNotifications](https://github.com/StNekroman/WinACNotifications)
