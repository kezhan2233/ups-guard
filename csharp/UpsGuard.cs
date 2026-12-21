// UpsGuard v3.1.0 —— 单文件绿色版（.NET Framework 4.8 / WinForms）
// 构建：csharp\build.cmd（系统自带 csc，零依赖、零安装）
// 形态：双击=托盘窗口；--guard=无头守护（计划任务）；--install/--uninstall=计划任务；
//       --once/--status/--cancel/--drill/--power-apply/--power-restore=命令行工具
// 与 PS 版 v2.1.6 的 config.json / 日志 / flag 协议 / 单实例锁名完全兼容。
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

namespace UpsGuard
{
    internal static class Native
    {
        [StructLayout(LayoutKind.Sequential)]
        internal struct SYSTEM_POWER_STATUS
        {
            public byte ACLineStatus;
            public byte BatteryFlag;
            public byte BatteryLifePercent;
            public byte SystemStatusFlag;
            public uint BatteryLifeTime;
            public uint BatteryFullLifeTime;
        }
        [DllImport("kernel32.dll", SetLastError = true)]
        internal static extern bool GetSystemPowerStatus(out SYSTEM_POWER_STATUS status);
        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern uint SetThreadExecutionState(uint flags);
        [DllImport("user32.dll")]
        public static extern bool DestroyIcon(IntPtr hIcon);
        [DllImport("kernel32.dll")]
        public static extern bool AttachConsole(int dwProcessId);
        public const uint ES_CONTINUOUS = 0x80000000;
        public const uint ES_SYSTEM_REQUIRED = 0x1;
    }

    internal sealed class PowerInfo
    {
        public int AcLineStatus;
        public int Percent;
        public bool HasBattery, Charging, IsLow, IsCritical;
        public int LifeSeconds;
        public bool OnBattery { get { return AcLineStatus == 0; } }
        public string AcDescription
        {
            get { return AcLineStatus == 0 ? "电池供电" : (AcLineStatus == 1 ? "市电供电" : "未知"); }
        }
        public static PowerInfo Read()
        {
            Native.SYSTEM_POWER_STATUS s;
            if (!Native.GetSystemPowerStatus(out s)) throw new InvalidOperationException("GetSystemPowerStatus 调用失败");
            PowerInfo p = new PowerInfo();
            p.AcLineStatus = s.ACLineStatus;
            p.Percent = s.BatteryLifePercent == 255 ? -1 : (int)s.BatteryLifePercent;
            p.HasBattery = (s.BatteryFlag & 128) == 0 && s.BatteryFlag != 255;
            p.Charging = (s.BatteryFlag & 8) != 0;
            p.IsLow = (s.BatteryFlag & 2) != 0;
            p.IsCritical = (s.BatteryFlag & 4) != 0;
            p.LifeSeconds = s.BatteryLifeTime == 0xFFFFFFFFu ? -1 : (int)s.BatteryLifeTime;
            return p;
        }
    }

    internal static class Fmt
    {
        public static string Life(int seconds)
        {
            if (seconds < 0) return "未知";
            return string.Format("{0} 小时 {1} 分", (int)Math.Floor(seconds / 3600.0), (int)Math.Floor((seconds % 3600) / 60.0));
        }
        public static string Percent(int p) { return p < 0 ? "未知" : p + "%"; }
    }

    // ============================================================
    //  配置：原子写 + .bak 恢复链 + 钳制（与 PS 版 v2.1.6 同语义）
    // ============================================================
    internal static class Cfg
    {
        public static readonly string[] Keys = new string[] {
            "PollIntervalSeconds","DelayBeforeShutdownSeconds","ShutdownCountdownSeconds","BatteryThresholdPercent",
            "Action","ForceCloseApps","Notify","KeepAwakeWhileOnBattery","AutoStart","SilentStart","ManageSleepSettings","DisableHibernate",
            "PowerBackupStandbyAC","PowerBackupStandbyDC","PowerBackupHibIdleAC","PowerBackupHibIdleDC","PowerBackupHibEnabled",
            "DryRun","LogFile","LogMaxSizeKB"
        };
        public static Dictionary<string, object> Defaults()
        {
            return new Dictionary<string, object> {
                { "PollIntervalSeconds", 5 }, { "DelayBeforeShutdownSeconds", 120 }, { "ShutdownCountdownSeconds", 30 },
                { "BatteryThresholdPercent", 20 }, { "Action", "Shutdown" }, { "ForceCloseApps", true }, { "Notify", true },
                { "KeepAwakeWhileOnBattery", true }, { "AutoStart", false }, { "SilentStart", true }, { "ManageSleepSettings", false },
                { "DisableHibernate", false }, { "PowerBackupStandbyAC", -1 }, { "PowerBackupStandbyDC", -1 },
                { "PowerBackupHibIdleAC", -1 }, { "PowerBackupHibIdleDC", -1 }, { "PowerBackupHibEnabled", -1 },
                { "DryRun", false }, { "LogFile", "logs\\upsguard.log" }, { "LogMaxSizeKB", 2048 }
            };
        }
        public static int Int(Dictionary<string, object> d, string k)
        {
            object v; if (!d.TryGetValue(k, out v) || v == null) return 0;
            try { return Convert.ToInt32(v); } catch { return 0; }
        }
        public static bool Bool(Dictionary<string, object> d, string k)
        {
            object v; if (!d.TryGetValue(k, out v) || v == null) return false;
            if (v is bool) return (bool)v;
            if (v is string) return ((string)v) == "true";
            try { return Convert.ToBoolean(v); } catch { return false; }
        }
        public static string Str(Dictionary<string, object> d, string k)
        {
            object v; if (!d.TryGetValue(k, out v) || v == null) return "";
            return Convert.ToString(v);
        }
        public static void Set(Dictionary<string, object> d, string k, object v) { d[k] = v; }

        static Dictionary<string, int[]> Ranges()
        {
            return new Dictionary<string, int[]> {
                { "PollIntervalSeconds", new int[] { 1, 60 } },
                { "DelayBeforeShutdownSeconds", new int[] { 10, 3600 } },
                { "ShutdownCountdownSeconds", new int[] { 0, 300 } },
                { "BatteryThresholdPercent", new int[] { 1, 80 } },
                { "LogMaxSizeKB", new int[] { 64, 102400 } }
            };
        }

        public static Dictionary<string, object> Load(string path, string bootLog)
        {
            Dictionary<string, object> cfg = Defaults();
            bool loaded = false;
            string[] candidates = new string[] { path, path + ".bak" };
            JavaScriptSerializer js = new JavaScriptSerializer();
            foreach (string cand in candidates)
            {
                if (!File.Exists(cand)) continue;
                try
                {
                    Dictionary<string, object> user = js.Deserialize<Dictionary<string, object>>(File.ReadAllText(cand, Encoding.UTF8));
                    if (user != null)
                    {
                        foreach (KeyValuePair<string, object> kv in user) cfg[kv.Key] = kv.Value;
                        loaded = true;
                        if (cand != path) Log.Write(bootLog, "WARN", "主配置损坏，已从备份恢复：" + cand, 2048, false);
                        break;
                    }
                }
                catch (Exception ex)
                {
                    Log.Write(bootLog, "ERROR", "配置文件解析失败（" + cand + "）：" + ex.Message, 2048, false);
                }
            }
            if (!loaded)
            {
                if (File.Exists(path))
                {
                    cfg["DryRun"] = true; // 保守回退：拒绝按默认参数真关机
                    Log.Write(bootLog, "ERROR", "配置损坏且无可用备份：已回退默认值并强制演练模式（不会真正关机），请检查 config.json", 2048, false);
                }
                else
                {
                    try { Save(cfg, path); }
                    catch { } // 并发首建竞争：别人已建好则直接读
                    if (File.Exists(path)) return Load(path, bootLog);
                    Log.Write(bootLog, "WARN", "未找到配置文件，已生成默认配置：" + path, 2048, false);
                }
            }
            foreach (KeyValuePair<string, int[]> r in Ranges())
            {
                int v = Int(cfg, r.Key);
                object raw; cfg.TryGetValue(r.Key, out raw);
                bool numeric = raw is int || raw is long || raw is double || raw is decimal;
                if (!numeric)
                {
                    Log.Write(bootLog, "WARN", "配置字段 " + r.Key + " 不是整数，已回退默认值", 2048, false);
                    v = Convert.ToInt32(Defaults()[r.Key]);
                }
                int lo = r.Value[0], hi = r.Value[1];
                if (v < lo || v > hi)
                {
                    int clamped = Math.Max(lo, Math.Min(hi, v));
                    Log.Write(bootLog, "WARN", string.Format("配置字段 {0}={1} 越界（允许 {2}-{3}），已钳制为 {4}", r.Key, v, lo, hi, clamped), 2048, false);
                    v = clamped;
                }
                cfg[r.Key] = v;
            }
            string[] boolKeys = new string[] { "ForceCloseApps", "Notify", "KeepAwakeWhileOnBattery", "AutoStart", "SilentStart", "ManageSleepSettings", "DisableHibernate", "DryRun" };
            foreach (string k in boolKeys) cfg[k] = Bool(cfg, k);
            string action = Str(cfg, "Action");
            if (action != "Shutdown" && action != "Hibernate")
            {
                Log.Write(bootLog, "WARN", "Action 只能是 Shutdown 或 Hibernate，已回退为 Shutdown", 2048, false);
                cfg["Action"] = "Shutdown";
            }
            return cfg;
        }

        public static void Save(Dictionary<string, object> cfg, string path)
        {
            Dictionary<string, object> ordered = new Dictionary<string, object>();
            foreach (string k in Keys) ordered[k] = cfg.ContainsKey(k) ? cfg[k] : Defaults()[k];
            foreach (KeyValuePair<string, object> kv in cfg) if (!ordered.ContainsKey(kv.Key)) ordered[kv.Key] = kv.Value;
            string json = new JavaScriptSerializer().Serialize(ordered);
            string dir = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);
            // 唯一临时文件名：并发保存互不踩踏
            string tmp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            File.WriteAllText(tmp, json, new UTF8Encoding(false));
            if (File.Exists(path))
            {
                bool oldOk = false;
                try { new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(File.ReadAllText(path, Encoding.UTF8)); oldOk = true; }
                catch { }
                if (oldOk)
                {
                    try { File.Replace(tmp, path, path + ".bak"); return; }
                    catch { }
                }
                try { File.Delete(path); } catch { }
            }
            try { File.Move(tmp, path); }
            catch (IOException)
            {
                // 并发下别人已写好：丢弃自己的临时文件，保留磁盘上的
                try { File.Delete(tmp); } catch { }
                if (!File.Exists(path)) throw;
            }
        }
    }

    internal static class Log
    {
        public static void Write(string path, string level, string message, int maxKB, bool echo)
        {
            string line = string.Format("[{0}] [{1}] {2}", DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"), level, message);
            if (echo) Console.WriteLine(line);
            if (string.IsNullOrEmpty(path)) return;
            try
            {
                string dir = Path.GetDirectoryName(path);
                if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);
                if (File.Exists(path) && new FileInfo(path).Length > maxKB * 1024L)
                {
                    string bak = path + ".1";
                    if (File.Exists(bak)) File.Delete(bak);
                    File.Move(path, bak);
                }
                File.AppendAllText(path, line + "\r\n", new UTF8Encoding(false));
            }
            catch { }
        }
    }

    internal sealed class Ev
    {
        public string Type; public string Reason; public int Percent; public int Delay; public int Remaining;
    }

    internal sealed class UgRuntime
    {
        public DateTime? OnBatterySince;
        public bool ShutdownIssued; public DateTime? ShutdownIssuedAt; public bool HibernateIssued;
        public bool Suppressed; public bool ExecutionStateHeld;
        public DateTime LastHeartbeatLog = DateTime.Now;
        public PowerInfo LastSnapshot;
        public bool CancelRequested;
        public int? CountdownRemaining;
        public string LogPath; public int LogMaxKB = 2048; public bool Echo;
        public bool Simulate; public bool DryRun;
        public bool GuardActive = true; public bool ExternalGuard;
        public Mutex Mutex;
        public string HeartbeatPath; public DateTime? LastHbWrite;
    }

    internal sealed class ProcResult { public int ExitCode; public string Output; }

    internal static class Engine
    {
        public const string Version = "3.1.0";
        public const string MutexName = "Global\\UpsGuard_SingleInstance";
        public static string Root = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');

        public static ProcResult Run(string exe, string args)
        {
            ProcResult r = new ProcResult();
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = exe; psi.Arguments = args;
                psi.UseShellExecute = false; psi.RedirectStandardOutput = true; psi.RedirectStandardError = true;
                psi.CreateNoWindow = true;
                using (Process p = Process.Start(psi))
                {
                    r.Output = p.StandardOutput.ReadToEnd() + p.StandardError.ReadToEnd();
                    p.WaitForExit();
                    r.ExitCode = p.ExitCode;
                }
            }
            catch (Exception ex) { r.ExitCode = -1; r.Output = ex.Message; }
            return r;
        }

        public static string Resolve(string path)
        {
            if (string.IsNullOrEmpty(path)) return null;
            if (Path.IsPathRooted(path)) return path;
            return Path.Combine(Root, path);
        }

        public static bool IsAdmin()
        {
            WindowsIdentity id = WindowsIdentity.GetCurrent();
            WindowsPrincipal pr = new WindowsPrincipal(id);
            return pr.IsInRole(WindowsBuiltInRole.Administrator);
        }

        public static void Init(UgRuntime rt, Dictionary<string, object> cfg, bool echo, bool skipMutex)
        {
            rt.Echo = echo;
            rt.LogPath = Resolve(Cfg.Str(cfg, "LogFile"));
            rt.LogMaxKB = Cfg.Int(cfg, "LogMaxSizeKB");
            rt.HeartbeatPath = Path.Combine(Root, "logs", "guard.heartbeat");
            string hbDir = Path.GetDirectoryName(rt.HeartbeatPath);
            if (!Directory.Exists(hbDir)) Directory.CreateDirectory(hbDir);
            if (!skipMutex)
            {
                Mutex mutex = null;
                try { mutex = new Mutex(false, MutexName); }
                catch { }
                if (mutex != null)
                {
                    bool ok = false;
                    try { ok = mutex.WaitOne(0, false); }
                    catch (AbandonedMutexException) { ok = true; } // 上一任崩溃遗弃锁：实际已拿到锁，接管守护
                    catch { ok = false; }
                    if (ok) { rt.Mutex = mutex; rt.GuardActive = true; }
                    else { rt.GuardActive = false; rt.ExternalGuard = true; try { mutex.Dispose(); } catch { } }
                }
                else { rt.GuardActive = false; rt.ExternalGuard = true; }
            }
            if (rt.GuardActive)
            {
                Log.Write(rt.LogPath, "OK", "==== UpsGuard v" + Version + " 启动 ====", rt.LogMaxKB, rt.Echo);
                Log.Write(rt.LogPath, "INFO", string.Format("宽限期 {0}s | 关机倒计时 {1}s | 电量阈值 {2}% | 动作 {3} | 轮询 {4}s | 演练={5}",
                    Cfg.Int(cfg, "DelayBeforeShutdownSeconds"), Cfg.Int(cfg, "ShutdownCountdownSeconds"),
                    Cfg.Int(cfg, "BatteryThresholdPercent"), Cfg.Str(cfg, "Action"), Cfg.Int(cfg, "PollIntervalSeconds"),
                    Cfg.Bool(cfg, "DryRun") || rt.DryRun), rt.LogMaxKB, rt.Echo);
            }
            else
            {
                Log.Write(rt.LogPath, "WARN", "检测到另一个 UpsGuard 守护正在运行（很可能是 SYSTEM 计划任务）—— 本实例只做界面/配置，不重复守护", rt.LogMaxKB, rt.Echo);
            }
        }

        public static void Close(UgRuntime rt)
        {
            if (rt.ExecutionStateHeld) { try { Native.SetThreadExecutionState(Native.ES_CONTINUOUS); } catch { } }
            if (rt.Mutex != null)
            {
                try { rt.Mutex.ReleaseMutex(); } catch { }
                try { rt.Mutex.Dispose(); } catch { }
                rt.Mutex = null;
            }
        }

        static void ExecAction(Dictionary<string, object> cfg, UgRuntime rt, string reason)
        {
            string action = Cfg.Str(cfg, "Action");
            bool dry = Cfg.Bool(cfg, "DryRun") || rt.DryRun;
            int secs = Cfg.Int(cfg, "ShutdownCountdownSeconds");
            string force = Cfg.Bool(cfg, "ForceCloseApps") ? "/f " : "";
            string label = action == "Hibernate" ? "休眠" : "关机";
            if (dry)
            {
                Log.Write(rt.LogPath, "WARN", "[DryRun] 本应执行" + label + "（原因：" + reason + "），已跳过", rt.LogMaxKB, rt.Echo);
                rt.ShutdownIssued = true; rt.ShutdownIssuedAt = DateTime.Now;
                return;
            }
            try
            {
                Log.Write(rt.LogPath, "WARN", "执行" + label + "（原因：" + reason + "）", rt.LogMaxKB, rt.Echo);
                if (action == "Hibernate")
                {
                    ProcResult h = Run("shutdown.exe", "/h");
                    if (h.ExitCode == 0) rt.HibernateIssued = true;
                    else
                    {
                        Log.Write(rt.LogPath, "ERROR", "休眠失败（退出码 " + h.ExitCode + "，可能未启用休眠），回退为关机", rt.LogMaxKB, rt.Echo);
                        Run("shutdown.exe", "/s " + force + "/t " + secs);
                    }
                }
                else
                {
                    ProcResult s = Run("shutdown.exe", "/s " + force + "/t " + secs);
                    if (s.ExitCode != 0) Log.Write(rt.LogPath, "ERROR", "关机命令返回退出码 " + s.ExitCode, rt.LogMaxKB, rt.Echo);
                }
                rt.ShutdownIssued = true; rt.ShutdownIssuedAt = DateTime.Now;
            }
            catch (Exception ex)
            {
                Log.Write(rt.LogPath, "ERROR", "执行" + label + " 出错：" + ex.Message, rt.LogMaxKB, rt.Echo);
            }
        }

        public static List<Ev> Step(UgRuntime rt, Dictionary<string, object> cfg)
        {
            List<Ev> events = new List<Ev>();
            PowerInfo snap;
            try { snap = PowerInfo.Read(); }
            catch (Exception ex)
            {
                Log.Write(rt.LogPath, "ERROR", "轮询异常：" + ex.Message, rt.LogMaxKB, rt.Echo);
                return events;
            }
            if (rt.Simulate)
            {
                snap.AcLineStatus = 0;
                if (snap.Percent < 0) snap.Percent = 80;
            }
            rt.LastSnapshot = snap;

            if (rt.HeartbeatPath != null && (!rt.LastHbWrite.HasValue || (DateTime.Now - rt.LastHbWrite.Value).TotalSeconds >= 25))
            {
                try
                {
                    File.WriteAllText(rt.HeartbeatPath, DateTime.Now.ToString("s"), new UTF8Encoding(false));
                    rt.LastHbWrite = DateTime.Now;
                }
                catch { }
            }

            DateTime now = DateTime.Now;
            int delay = Cfg.Int(cfg, "DelayBeforeShutdownSeconds");
            int thresh = Cfg.Int(cfg, "BatteryThresholdPercent");
            bool dry = Cfg.Bool(cfg, "DryRun") || rt.DryRun;

            if (rt.CancelRequested)
            {
                rt.CancelRequested = false;
                if (!rt.Suppressed)
                {
                    rt.Suppressed = true;
                    if (rt.ShutdownIssued && !rt.HibernateIssued && !dry) Run("shutdown.exe", "/a");
                    rt.ShutdownIssued = false; rt.ShutdownIssuedAt = null; rt.HibernateIssued = false;
                    Log.Write(rt.LogPath, "WARN", "收到手动取消请求：本次断电不再自动关机（市电恢复后重新武装）", rt.LogMaxKB, rt.Echo);
                    events.Add(new Ev { Type = "Cancelled" });
                }
            }

            if (!snap.OnBattery)
            {
                if (rt.OnBatterySince.HasValue)
                {
                    int dur = (int)Math.Floor((now - rt.OnBatterySince.Value).TotalSeconds);
                    Log.Write(rt.LogPath, "OK", "市电已恢复（本次断电持续 " + dur + " 秒），取消关机计划", rt.LogMaxKB, rt.Echo);
                    events.Add(new Ev { Type = "AcRestored", Remaining = dur });
                    if (rt.ShutdownIssued && !rt.HibernateIssued && !dry)
                    {
                        ProcResult a = Run("shutdown.exe", "/a");
                        if (a.ExitCode == 0) Log.Write(rt.LogPath, "OK", "已撤销系统关机命令（shutdown /a 成功）", rt.LogMaxKB, rt.Echo);
                        else Log.Write(rt.LogPath, "WARN", "shutdown /a 返回 " + a.ExitCode + "（可能已无待执行关机）", rt.LogMaxKB, rt.Echo);
                    }
                    rt.OnBatterySince = null; rt.ShutdownIssued = false; rt.ShutdownIssuedAt = null; rt.HibernateIssued = false;
                }
                rt.Suppressed = false;
                rt.CountdownRemaining = null;
                if (rt.ExecutionStateHeld)
                {
                    Native.SetThreadExecutionState(Native.ES_CONTINUOUS);
                    rt.ExecutionStateHeld = false;
                    Log.Write(rt.LogPath, "INFO", "已解除“阻止自动睡眠”", rt.LogMaxKB, rt.Echo);
                }
                if ((now - rt.LastHeartbeatLog).TotalMinutes >= 30)
                {
                    Log.Write(rt.LogPath, "INFO", "心跳：市电正常，电量 " + Fmt.Percent(snap.Percent) + "，监控中", rt.LogMaxKB, rt.Echo);
                    rt.LastHeartbeatLog = now;
                }
                return events;
            }

            if (!rt.OnBatterySince.HasValue)
            {
                rt.OnBatterySince = now;
                Log.Write(rt.LogPath, "WARN", "检测到市电中断，已切换到电池供电（电量 " + Fmt.Percent(snap.Percent) + "）", rt.LogMaxKB, rt.Echo);
                events.Add(new Ev { Type = "AcLost", Percent = snap.Percent, Delay = delay });
                if (Cfg.Bool(cfg, "KeepAwakeWhileOnBattery") && !rt.ExecutionStateHeld)
                {
                    Native.SetThreadExecutionState(Native.ES_CONTINUOUS | Native.ES_SYSTEM_REQUIRED);
                    rt.ExecutionStateHeld = true;
                    Log.Write(rt.LogPath, "INFO", "已请求系统保持唤醒，避免断电后自动睡眠导致无法关机", rt.LogMaxKB, rt.Echo);
                }
            }

            int elapsed = (int)Math.Floor((now - rt.OnBatterySince.Value).TotalSeconds);

            if (rt.Suppressed)
            {
                rt.CountdownRemaining = null;
                if ((now - rt.LastHeartbeatLog).TotalMinutes >= 10)
                {
                    Log.Write(rt.LogPath, "WARN", string.Format("心跳：电池供电（已手动取消自动关机），电量 {0}，已 {1} 秒", Fmt.Percent(snap.Percent), elapsed), rt.LogMaxKB, rt.Echo);
                    rt.LastHeartbeatLog = now;
                }
                return events;
            }
            if (rt.ShutdownIssued)
            {
                rt.CountdownRemaining = 0;
                if ((now - rt.LastHeartbeatLog).TotalSeconds >= 30)
                {
                    Log.Write(rt.LogPath, "WARN", "心跳：关机命令已发出，等待系统关闭（电量 " + Fmt.Percent(snap.Percent) + "）", rt.LogMaxKB, rt.Echo);
                    rt.LastHeartbeatLog = now;
                }
                return events;
            }
            if (snap.Percent >= 0 && snap.Percent <= thresh)
            {
                rt.CountdownRemaining = 0;
                string reason = "电池电量低于 " + thresh + "%";
                events.Add(new Ev { Type = "Shutdown", Reason = reason, Percent = snap.Percent });
                ExecAction(cfg, rt, reason);
                return events;
            }
            if (elapsed >= delay)
            {
                rt.CountdownRemaining = 0;
                string reason = "断电超过 " + delay + " 秒";
                events.Add(new Ev { Type = "Shutdown", Reason = reason, Percent = snap.Percent });
                ExecAction(cfg, rt, reason);
                return events;
            }
            int remain = delay - elapsed;
            rt.CountdownRemaining = remain;
            events.Add(new Ev { Type = "Counting", Remaining = remain });
            if ((now - rt.LastHeartbeatLog).TotalSeconds >= 30)
            {
                Log.Write(rt.LogPath, "INFO", string.Format("宽限期倒计时：剩余 {0}s（电量 {1}），市电恢复即取消", remain, Fmt.Percent(snap.Percent)), rt.LogMaxKB, rt.Echo);
                rt.LastHeartbeatLog = now;
            }
            return events;
        }

        // ---------------- 电源策略 ----------------
        static int[] QueryIndex(string sub, string setting)
        {
            ProcResult r = Run("powercfg.exe", "/query SCHEME_CURRENT " + sub + " " + setting);
            if (r.ExitCode != 0 || string.IsNullOrEmpty(r.Output)) return null;
            List<string> hex = new List<string>();
            foreach (System.Text.RegularExpressions.Match m in System.Text.RegularExpressions.Regex.Matches(r.Output, "0x([0-9A-Fa-f]{8})"))
                hex.Add(m.Groups[1].Value);
            if (hex.Count < 2) return null;
            return new int[] {
                (int)Convert.ToUInt32(hex[hex.Count - 2], 16),
                (int)Convert.ToUInt32(hex[hex.Count - 1], 16)
            };
        }
        static bool SetIndex(string sub, string setting, int? ac, int? dc)
        {
            bool ok = true;
            if (ac.HasValue && ac.Value >= 0)
            {
                ProcResult r = Run("powercfg.exe", string.Format("/setacvalueindex SCHEME_CURRENT {0} {1} {2}", sub, setting, ac.Value));
                if (r.ExitCode != 0) ok = false;
            }
            if (dc.HasValue && dc.Value >= 0)
            {
                ProcResult r = Run("powercfg.exe", string.Format("/setdcvalueindex SCHEME_CURRENT {0} {1} {2}", sub, setting, dc.Value));
                if (r.ExitCode != 0) ok = false;
            }
            Run("powercfg.exe", "/setactive SCHEME_CURRENT");
            return ok;
        }
        public static bool HibernateEnabled()
        {
            try
            {
                using (RegistryKey k = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Power"))
                {
                    if (k != null)
                    {
                        object v = k.GetValue("HibernateEnabled");
                        if (v != null) return Convert.ToInt32(v) == 1;
                        object d = k.GetValue("HibernateEnabledDefault");
                        if (d != null) return Convert.ToInt32(d) == 1;
                    }
                }
            }
            catch { }
            return true;
        }
        public static bool PowerApply(Dictionary<string, object> cfg, string cfgPath, string logPath)
        {
            if (!IsAdmin())
            {
                Log.Write(logPath, "ERROR", "修改电源策略需要管理员权限，已取消", 2048, false);
                return false;
            }
            bool ok = true;
            if (Cfg.Bool(cfg, "ManageSleepSettings"))
            {
                int[] s = QueryIndex("SUB_SLEEP", "STANDBYIDLE");
                int[] h = QueryIndex("SUB_SLEEP", "HIBERNATEIDLE");
                if (s != null && Cfg.Int(cfg, "PowerBackupStandbyDC") < 0)
                {
                    cfg["PowerBackupStandbyAC"] = s[0]; cfg["PowerBackupStandbyDC"] = s[1];
                    Log.Write(logPath, "INFO", string.Format("已备份原待机超时：交流={0}s 直流={1}s", s[0], s[1]), 2048, false);
                }
                if (h != null && Cfg.Int(cfg, "PowerBackupHibIdleDC") < 0)
                {
                    cfg["PowerBackupHibIdleAC"] = h[0]; cfg["PowerBackupHibIdleDC"] = h[1];
                }
                if (SetIndex("SUB_SLEEP", "STANDBYIDLE", null, 0))
                    Log.Write(logPath, "OK", "已设置：电池供电时不进入待机（STANDBYIDLE 直流=0）", 2048, false);
                else { ok = false; Log.Write(logPath, "ERROR", "设置 STANDBYIDLE 失败", 2048, false); }
                if (SetIndex("SUB_SLEEP", "HIBERNATEIDLE", null, 0))
                    Log.Write(logPath, "OK", "已设置：电池供电时不自动休眠（HIBERNATEIDLE 直流=0）", 2048, false);
                else Log.Write(logPath, "ERROR", "设置 HIBERNATEIDLE 失败", 2048, false);
            }
            else if (Cfg.Int(cfg, "PowerBackupStandbyDC") >= 0)
            {
                SetIndex("SUB_SLEEP", "STANDBYIDLE", null, Cfg.Int(cfg, "PowerBackupStandbyDC"));
                if (Cfg.Int(cfg, "PowerBackupHibIdleDC") >= 0)
                    SetIndex("SUB_SLEEP", "HIBERNATEIDLE", null, Cfg.Int(cfg, "PowerBackupHibIdleDC"));
                Log.Write(logPath, "OK", "已恢复原待机超时：直流=" + Cfg.Int(cfg, "PowerBackupStandbyDC") + " 秒", 2048, false);
                cfg["PowerBackupStandbyAC"] = -1; cfg["PowerBackupStandbyDC"] = -1;
                cfg["PowerBackupHibIdleAC"] = -1; cfg["PowerBackupHibIdleDC"] = -1;
            }
            bool hibOn = HibernateEnabled();
            if (Cfg.Bool(cfg, "DisableHibernate"))
            {
                if (Cfg.Int(cfg, "PowerBackupHibEnabled") < 0) cfg["PowerBackupHibEnabled"] = hibOn ? 1 : 0;
                if (hibOn)
                {
                    ProcResult r = Run("powercfg.exe", "/h off");
                    if (r.ExitCode == 0) Log.Write(logPath, "OK", "已关闭系统休眠（powercfg /h off），hiberfil.sys 随之删除", 2048, false);
                    else { ok = false; Log.Write(logPath, "ERROR", "关闭休眠失败，退出码 " + r.ExitCode, 2048, false); }
                }
                else Log.Write(logPath, "INFO", "系统休眠本来就是关闭状态", 2048, false);
            }
            else if (Cfg.Int(cfg, "PowerBackupHibEnabled") == 1)
            {
                ProcResult r = Run("powercfg.exe", "/h on");
                if (r.ExitCode == 0) Log.Write(logPath, "OK", "已重新开启系统休眠（powercfg /h on）", 2048, false);
                cfg["PowerBackupHibEnabled"] = -1;
            }
            try { Cfg.Save(cfg, cfgPath); } catch { }
            return ok;
        }

        // ---------------- 守护状态自检 ----------------
        public static string GuardStatusText()
        {
            string hbPath = Path.Combine(Root, "logs", "guard.heartbeat");
            string logPath = Path.Combine(Root, "logs", "upsguard.log");
            double? hbAge = File.Exists(hbPath) ? (double?)(DateTime.Now - File.GetLastWriteTime(hbPath)).TotalSeconds : null;
            double? logAge = File.Exists(logPath) ? (double?)(DateTime.Now - File.GetLastWriteTime(logPath)).TotalSeconds : null;
            int sysProcs = 0;
            foreach (string name in new string[] { "powershell", "UpsGuard" })
                foreach (Process p in Process.GetProcessesByName(name))
                    if (p.SessionId == 0) sysProcs++;
            bool alive = false; string how = "";
            if (hbAge.HasValue && hbAge.Value <= 90) { alive = true; how = string.Format("心跳 {0} 秒前", (int)hbAge.Value); }
            else if (sysProcs > 0 && logAge.HasValue && logAge.Value <= 2100) { alive = true; how = string.Format("会话0 进程在跑，最近日志 {0} 分钟前", (int)(logAge.Value / 60)); }
            else if (!hbAge.HasValue && logAge.HasValue && logAge.Value <= 400) { alive = true; how = string.Format("最近日志 {0} 秒前（无心跳文件兜底）", (int)logAge.Value); }
            StringBuilder sb = new StringBuilder();
            sb.AppendLine("  UpsGuard v" + Version + " 守护状态");
            sb.AppendLine("  ----------------------------------------");
            sb.AppendLine(alive ? "  守护     : 运行中（" + how + "）" : "  守护     : 未在运行（没有心跳、最近也没有日志写入）");
            sb.AppendLine("  会话0进程: " + sysProcs + " 个（SYSTEM 计划任务通常在这里）");
            sb.AppendLine("  心跳     : " + (hbAge.HasValue ? ((int)hbAge.Value + " 秒前") : "还没有心跳文件"));
            sb.AppendLine("  日志     : " + (logAge.HasValue ? ((int)logAge.Value + " 秒前写入") : "尚未产生"));
            sb.AppendLine("  ----------------------------------------");
            if (File.Exists(logPath))
            {
                sb.AppendLine("  最近日志：");
                string[] lines = File.ReadAllLines(logPath, Encoding.UTF8);
                for (int i = Math.Max(0, lines.Length - 3); i < lines.Length; i++) sb.AppendLine("    " + lines[i]);
            }
            return sb.ToString();
        }

        public static void NotifyHeadless(string title, string message)
        {
            try { Run("msg.exe", "* /time:120 \"" + (title + " " + message).Replace("\"", "'") + "\""); } catch { }
        }
    }

    // ============================================================
    //  托盘图标
    // ============================================================
    internal sealed class TrayIconData { public Icon Icon; public Bitmap Bitmap; public IntPtr Handle; }
    internal static class TrayIconFactory
    {
        public static TrayIconData Create(int percent, bool onBattery)
        {
            Bitmap bmp = new Bitmap(32, 32);
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(Color.Transparent);
                Color body = Color.FromArgb(46, 160, 67);
                if (onBattery) body = Color.FromArgb(230, 150, 40);
                if (percent >= 0 && percent <= 20) body = Color.FromArgb(214, 69, 65);
                else if (percent >= 0 && percent <= 40) body = Color.FromArgb(230, 150, 40);
                using (Pen pen = new Pen(body, 2)) g.DrawRectangle(pen, 5, 9, 19, 14);
                using (SolidBrush brush = new SolidBrush(body))
                {
                    g.FillRectangle(brush, 24, 14, 3, 4);
                    int fill = percent < 0 ? 100 : percent;
                    int w = (int)(15 * (Math.Max(0, Math.Min(100, fill)) / 100.0));
                    if (w > 0) g.FillRectangle(brush, 8, 12, w, 8);
                }
            }
            IntPtr h = bmp.GetHicon();
            TrayIconData d = new TrayIconData();
            d.Handle = h;
            d.Icon = Icon.FromHandle(h);
            d.Bitmap = bmp;
            return d;
        }
        public static void Destroy(TrayIconData d)
        {
            if (d == null) return;
            try { Native.DestroyIcon(d.Handle); } catch { }
            try { d.Icon.Dispose(); } catch { }
            try { d.Bitmap.Dispose(); } catch { }
        }
    }

    // ============================================================
    //  主窗口
    // ============================================================
    internal sealed class MainForm : Form
    {
        public Dictionary<string, object> Config;
        public UgRuntime Rt;
        public string ConfigPath;
        public bool PreviewMode;

        Label lblAc, lblPct, lblLife, lblState, lblCountdown, lblVersion;
        Panel accent, banner;
        Button btnCancelNow, btnSave, btnDrill, btnOpenLog, btnHide, btnApplyPower;
        NumericUpDown numDelay, numCountdown, numThreshold, numPoll;
        ComboBox cboAction;
        CheckBox chkForce, chkAwake, chkNotify, chkSleepGuard, chkNoHibernate, chkAuto, chkSilent;
        RichTextBox txtLog;
        NotifyIcon tray;
        ContextMenuStrip menu;
        ToolStripMenuItem miShow, miDrill, miCancel, miAuto, miLog, miExit;
        System.Windows.Forms.Timer timer;
        TrayIconData trayData; string trayKey = "";
        DateTime lastStep = DateTime.MinValue, lastLogView = DateTime.MinValue;
        DateTime? drillUntil; Dictionary<string, object> drillCfg;
        bool exiting;
        bool startSilent;
        ToolTip tip = new ToolTip();

        static readonly Color Gray = Color.FromArgb(130, 138, 150);
        static readonly Color Dark = Color.FromArgb(28, 32, 38);
        static readonly Color Green = Color.FromArgb(46, 160, 67);
        static readonly Color Red = Color.FromArgb(214, 69, 65);
        static readonly Color Orange = Color.FromArgb(200, 120, 20);

        public MainForm(Dictionary<string, object> cfg, UgRuntime rt, string cfgPath, bool preview, bool silent = false)
        {
            Config = cfg; Rt = rt; ConfigPath = cfgPath; PreviewMode = preview; startSilent = silent;
            BuildUi();
            BuildTray();
            timer = new System.Windows.Forms.Timer();
            timer.Interval = 1000;
            timer.Tick += TimerTick;
        }

        Font F(float size, bool bold)
        {
            return new Font("Microsoft YaHei UI", size, bold ? FontStyle.Bold : FontStyle.Regular);
        }

        void BuildUi()
        {
            Text = "UpsGuard";
            ClientSize = new Size(620, 780);
            MinimumSize = new Size(636, 640);
            FormBorderStyle = FormBorderStyle.Sizable;
            MaximizeBox = true;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.White;
            Font = F(9f, false);
            // 关闭 WinForms 自动缩放：PerMonitorV2 下框架会按 (96/实际DPI) 反向缩放，
            // 125% 时把 620x780 压成 496x624 并裁掉右下内容。DPI 清晰度由 manifest 保证，
            // 布局本身用容器 + AutoSize，不需要框架改坐标。
            AutoScaleMode = AutoScaleMode.None;

            TableLayoutPanel root = new TableLayoutPanel();
            root.Dock = DockStyle.Fill;
            root.ColumnCount = 1;
            root.Padding = new Padding(18, 12, 18, 10);
            root.AutoScroll = true;
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100f));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            Controls.Add(root);

            // 标题行
            TableLayoutPanel head = new TableLayoutPanel();
            head.Dock = DockStyle.Top; head.AutoSize = true; head.ColumnCount = 2;
            head.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f));
            head.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            Label title = new Label();
            title.Text = "UpsGuard"; title.Font = F(16f, true); title.ForeColor = Dark;
            title.AutoSize = true; title.Margin = new Padding(0, 0, 0, 2);
            Label sub = new Label();
            sub.Text = "把笔记本电池当作 UPS · 市电断开后自动关机"; sub.Font = F(8.5f, false); sub.ForeColor = Gray;
            sub.AutoSize = true; sub.Margin = new Padding(2, 0, 0, 8);
            lblVersion = new Label();
            lblVersion.Text = "v" + Engine.Version; lblVersion.Font = F(8f, false); lblVersion.ForeColor = Color.FromArgb(160, 166, 176);
            lblVersion.AutoSize = true; lblVersion.Anchor = AnchorStyles.Right; lblVersion.Margin = new Padding(0, 6, 0, 0);
            head.Controls.Add(title, 0, 0);
            head.Controls.Add(lblVersion, 1, 0);
            head.Controls.Add(sub, 0, 1);
            head.SetColumnSpan(sub, 2);
            root.Controls.Add(head, 0, 0);

            // 状态卡片
            Panel card = new Panel();
            card.Height = 96; card.Dock = DockStyle.Top; card.BackColor = Color.FromArgb(247, 248, 250);
            card.Margin = new Padding(0, 0, 0, 8);
            accent = new Panel(); accent.Dock = DockStyle.Left; accent.Width = 4; accent.BackColor = Green;
            card.Controls.Add(accent);
            TableLayoutPanel grid = new TableLayoutPanel();
            grid.Dock = DockStyle.Fill; grid.ColumnCount = 2; grid.RowCount = 2;
            grid.Padding = new Padding(16, 8, 8, 6);
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50f));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50f));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 50f));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 50f));
            lblAc = CardCell(grid, 0, 0, "市电状态", "读取中…", true);
            lblPct = CardCell(grid, 1, 0, "电池电量", "--", true);
            lblLife = CardCell(grid, 0, 1, "预计续航", "未知", false);
            lblState = CardCell(grid, 1, 1, "守护状态", "启动中", false);
            card.Controls.Add(grid);
            root.Controls.Add(card, 0, 1);

            // 横幅
            banner = new Panel();
            banner.Height = 42; banner.Dock = DockStyle.Top; banner.BackColor = Color.FromArgb(243, 245, 248);
            banner.Margin = new Padding(0, 0, 0, 8);
            lblCountdown = new Label();
            lblCountdown.Text = "市电正常，正在监控"; lblCountdown.Font = F(9.5f, true);
            lblCountdown.ForeColor = Color.FromArgb(110, 118, 130);
            lblCountdown.AutoSize = true; lblCountdown.Location = new Point(14, 12);
            btnCancelNow = new Button();
            btnCancelNow.Text = "立即取消"; btnCancelNow.Size = new Size(92, 27);
            btnCancelNow.Anchor = AnchorStyles.Right; btnCancelNow.FlatStyle = FlatStyle.System;
            btnCancelNow.Enabled = false;
            btnCancelNow.Click += delegate { RequestCancel(); };
            banner.Controls.Add(lblCountdown);
            banner.Controls.Add(btnCancelNow);
            banner.Resize += delegate { btnCancelNow.Location = new Point(banner.Width - 106, 7); };
            root.Controls.Add(banner, 0, 2);

            // 策略设置
            GroupBox grp = new GroupBox();
            grp.Text = " 策略设置 "; grp.Dock = DockStyle.Top; grp.AutoSize = true; grp.Margin = new Padding(0, 0, 0, 8);
            TableLayoutPanel g = new TableLayoutPanel();
            g.Dock = DockStyle.Top; g.AutoSize = true; g.ColumnCount = 4; g.Padding = new Padding(12, 6, 12, 8);
            g.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            g.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 90f));
            g.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            g.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 90f));
            numDelay = NumRow(g, 0, "断电后宽限期(秒)", 10, 3600, Cfg.Int(Config, "DelayBeforeShutdownSeconds"), "轮询间隔(秒)", 1, 60, Cfg.Int(Config, "PollIntervalSeconds"), out numPoll);
            NumericUpDown dummy;
            numCountdown = NumRow(g, 1, "关机倒计时(秒)", 0, 300, Cfg.Int(Config, "ShutdownCountdownSeconds"), "", 0, 0, 0, out dummy);
            Label lblAction = new Label(); lblAction.Text = "断电动作"; lblAction.AutoSize = true; lblAction.Anchor = AnchorStyles.Left; lblAction.Margin = new Padding(0, 6, 8, 6);
            g.Controls.Add(lblAction, 2, 1);
            cboAction = new ComboBox();
            cboAction.DropDownStyle = ComboBoxStyle.DropDownList; cboAction.Width = 86; cboAction.Font = F(9f, false);
            cboAction.Items.Add("关机"); cboAction.Items.Add("休眠");
            cboAction.SelectedIndex = Cfg.Str(Config, "Action") == "Hibernate" ? 1 : 0;
            g.Controls.Add(cboAction, 3, 1);
            numThreshold = NumRow(g, 2, "低电量阈值(%)", 1, 80, Cfg.Int(Config, "BatteryThresholdPercent"), "", 0, 0, 0, out dummy);
            chkForce = Check(g, 3, "关机时强制结束阻塞程序（可能丢失未保存内容）", Cfg.Bool(Config, "ForceCloseApps"), 4);
            chkAwake = Check(g, 4, "断电期间保持系统唤醒，确保关机动作能执行", Cfg.Bool(Config, "KeepAwakeWhileOnBattery"), 4);
            chkNotify = Check(g, 5, "弹出桌面通知", Cfg.Bool(Config, "Notify"), 4);
            tip.SetToolTip(numDelay, "市电断开后等待多少秒才开始关机。这段时间来电会自动取消。");
            tip.SetToolTip(numCountdown, "调用 shutdown 时给系统的倒计时，期间可以跑 shutdown /a 撤销。");
            tip.SetToolTip(numThreshold, "电池电量低于该值时不等宽限期，立刻执行动作。");
            tip.SetToolTip(numPoll, "多久检测一次电源状态。5 秒足够，越小越灵敏但越费电。");
            grp.Controls.Add(g);
            root.Controls.Add(grp, 0, 3);

            // 系统与启动
            GroupBox grpSys = new GroupBox();
            grpSys.Text = " 系统与启动（改电源策略需管理员） "; grpSys.Dock = DockStyle.Top; grpSys.AutoSize = true; grpSys.Margin = new Padding(0, 0, 0, 8);
            TableLayoutPanel gs = new TableLayoutPanel();
            gs.Dock = DockStyle.Top; gs.AutoSize = true; gs.ColumnCount = 2; gs.Padding = new Padding(12, 6, 12, 8);
            gs.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f));
            gs.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            chkSleepGuard = Check(gs, 0, "勾选=电池供电时禁用睡眠/休眠（推荐，防无人值守睡死）", Cfg.Bool(Config, "ManageSleepSettings"), 1);
            chkNoHibernate = Check(gs, 1, "勾选=禁用系统休眠（省 hiberfil.sys，与“休眠”动作冲突）", Cfg.Bool(Config, "DisableHibernate"), 1);
            chkAuto = Check(gs, 2, "勾选=开机自动启动（登录后驻留托盘）", GetAutoStart(), 1);
            chkSilent = Check(gs, 3, "勾选=开机静默启动（只驻留托盘，不弹出本窗口）", Cfg.Bool(Config, "SilentStart"), 1);
            btnApplyPower = new Button();
            btnApplyPower.Text = "应用电源策略"; btnApplyPower.Size = new Size(110, 27); btnApplyPower.FlatStyle = FlatStyle.System;
            btnApplyPower.Anchor = AnchorStyles.Right;
            btnApplyPower.Click += delegate { PowerApplyClick(false); };
            gs.Controls.Add(btnApplyPower, 1, 2);
            tip.SetToolTip(chkSleepGuard, "勾选后把「电池供电时的待机/休眠超时」写成 0（从不）；取消勾选会还原首次修改前备份的原值。");
            tip.SetToolTip(chkNoHibernate, "勾选执行 powercfg /h off 并删除 C:\\hiberfil.sys；取消勾选会 powercfg /h on 还原。");
            tip.SetToolTip(chkAuto, "写 HKCU\\...\\Run，登录后自动拉起托盘程序，不需要管理员。移动目录后会自动修正路径。");
            tip.SetToolTip(chkSilent, "配合「开机自动启动」使用：开机时由登录自启拉起后只在右下角托盘区显示图标，不弹出主窗口；双击托盘图标才打开窗口。手动双击 UpsGuard.exe 不受影响，仍会正常开窗口。");
            tip.SetToolTip(btnApplyPower, "把上面的睡眠/休眠开关真正写进系统电源计划，会弹 UAC 要管理员权限。");
            grpSys.Controls.Add(gs);
            root.Controls.Add(grpSys, 0, 4);

            // 日志
            Panel logPanel = new Panel(); logPanel.Dock = DockStyle.Fill;
            Label logTitle = new Label();
            logTitle.Text = "最近日志"; logTitle.Font = F(8f, false); logTitle.ForeColor = Gray;
            logTitle.Dock = DockStyle.Top; logTitle.Height = 18;
            txtLog = new RichTextBox();
            txtLog.Dock = DockStyle.Fill; txtLog.ReadOnly = true; txtLog.BorderStyle = BorderStyle.FixedSingle;
            txtLog.BackColor = Color.FromArgb(250, 250, 252); txtLog.Font = new Font("Consolas", 8.5f);
            txtLog.ScrollBars = RichTextBoxScrollBars.Vertical;
            logPanel.Controls.Add(txtLog);
            logPanel.Controls.Add(logTitle);
            root.Controls.Add(logPanel, 0, 5);

            // 按钮
            FlowLayoutPanel buttons = new FlowLayoutPanel();
            buttons.Dock = DockStyle.Top; buttons.AutoSize = true; buttons.Margin = new Padding(0, 8, 0, 4);
            btnSave = Btn("保存并应用", true); btnSave.Click += delegate { SaveClick(); };
            btnDrill = Btn("演练 25 秒", false); btnDrill.Click += delegate { StartDrill(); };
            btnOpenLog = Btn("打开日志", false); btnOpenLog.Click += delegate { OpenLog(); };
            btnHide = Btn("最小化到托盘", false); btnHide.Click += delegate { Hide(); };
            buttons.Controls.Add(btnSave); buttons.Controls.Add(btnDrill); buttons.Controls.Add(btnOpenLog); buttons.Controls.Add(btnHide);
            root.Controls.Add(buttons, 0, 6);

            Label hint = new Label();
            hint.Text = "提示：关闭窗口 = 最小化到托盘；退出请用托盘右键菜单。";
            hint.Font = F(8f, false); hint.ForeColor = Color.FromArgb(160, 166, 176);
            hint.AutoSize = true; hint.Dock = DockStyle.Top;
            root.Controls.Add(hint, 0, 7);

            FormClosing += OnFormClosing;
        }

        Label CardCell(TableLayoutPanel grid, int col, int row, string caption, string value, bool big)
        {
            Panel cell = new Panel(); cell.Dock = DockStyle.Fill;
            Label c = new Label(); c.Text = caption; c.Font = F(8f, false); c.ForeColor = Gray; c.AutoSize = true; c.Location = new Point(0, 0);
            Label v = new Label(); v.Text = value; v.Font = big ? F(12f, true) : F(9f, false); v.ForeColor = Dark; v.AutoSize = true; v.Location = new Point(0, 16);
            cell.Controls.Add(c); cell.Controls.Add(v);
            grid.Controls.Add(cell, col, row);
            return v;
        }
        NumericUpDown NumRow(TableLayoutPanel g, int row, string label, int min, int max, int val,
            string label2, int min2, int max2, int val2, out NumericUpDown second)
        {
            Label l = new Label(); l.Text = label; l.AutoSize = true; l.Anchor = AnchorStyles.Left; l.Margin = new Padding(0, 6, 8, 6);
            NumericUpDown n = new NumericUpDown(); n.Minimum = min; n.Maximum = max; n.Value = Math.Max(min, Math.Min(max, val));
            n.Width = 80; n.TextAlign = HorizontalAlignment.Right; n.Font = F(9f, false); n.Margin = new Padding(0, 3, 16, 3);
            g.Controls.Add(l, 0, row); g.Controls.Add(n, 1, row);
            second = null;
            if (!string.IsNullOrEmpty(label2))
            {
                Label l2 = new Label(); l2.Text = label2; l2.AutoSize = true; l2.Anchor = AnchorStyles.Left; l2.Margin = new Padding(0, 6, 8, 6);
                NumericUpDown n2 = new NumericUpDown(); n2.Minimum = min2; n2.Maximum = max2; n2.Value = Math.Max(min2, Math.Min(max2, val2));
                n2.Width = 80; n2.TextAlign = HorizontalAlignment.Right; n2.Font = F(9f, false); n2.Margin = new Padding(0, 3, 0, 3);
                g.Controls.Add(l2, 2, row); g.Controls.Add(n2, 3, row);
                second = n2;
            }
            return n;
        }
        CheckBox Check(TableLayoutPanel g, int row, string text, bool checkedState, int span)
        {
            CheckBox c = new CheckBox(); c.Text = text; c.AutoSize = true; c.Checked = checkedState; c.Font = F(9f, false);
            c.Margin = new Padding(0, 3, 0, 3);
            g.Controls.Add(c, 0, row); g.SetColumnSpan(c, span);
            return c;
        }
        Button Btn(string text, bool primary)
        {
            Button b = new Button(); b.Text = text; b.Size = new Size(120, 34); b.Font = F(9f, false);
            b.Margin = new Padding(0, 0, 10, 0);
            if (primary)
            {
                b.BackColor = Green; b.ForeColor = Color.White; b.FlatStyle = FlatStyle.Flat; b.FlatAppearance.BorderSize = 0;
            }
            else b.FlatStyle = FlatStyle.System;
            return b;
        }

        void BuildTray()
        {
            tray = new NotifyIcon();
            SetTrayIcon(100, false);
            tray.Text = "UpsGuard";
            tray.Visible = false;
            menu = new ContextMenuStrip();
            miShow = (ToolStripMenuItem)menu.Items.Add("显示状态面板");
            menu.Items.Add("-");
            miDrill = (ToolStripMenuItem)menu.Items.Add("演练（模拟断电）");
            miCancel = (ToolStripMenuItem)menu.Items.Add("取消本次自动关机");
            menu.Items.Add("-");
            miAuto = (ToolStripMenuItem)menu.Items.Add("开机自动启动");
            miAuto.CheckOnClick = true; miAuto.Checked = GetAutoStart();
            miLog = (ToolStripMenuItem)menu.Items.Add("打开日志");
            menu.Items.Add("-");
            miExit = (ToolStripMenuItem)menu.Items.Add("退出");
            tray.ContextMenuStrip = menu;
            miShow.Click += delegate { ShowWindow(); };
            miDrill.Click += delegate { StartDrill(); };
            miCancel.Click += delegate { RequestCancel(); };
            miLog.Click += delegate { OpenLog(); };
            miAuto.Click += delegate { SetAutoStart(miAuto.Checked, chkSilent.Checked); chkAuto.Checked = miAuto.Checked; };
            miExit.Click += delegate { exiting = true; timer.Stop(); tray.Visible = false; Close(); };
            tray.DoubleClick += delegate { ShowWindow(); };
        }
        void ShowWindow() { Show(); WindowState = FormWindowState.Normal; Activate(); }

        void SetTrayIcon(int percent, bool onBattery)
        {
            int bucket = percent < 0 ? -1 : (percent <= 20 ? 0 : (percent <= 40 ? 1 : 2));
            string key = bucket + "|" + onBattery;
            if (key == trayKey) return;
            trayKey = key;
            TrayIconData old = trayData;
            trayData = TrayIconFactory.Create(percent, onBattery);
            tray.Icon = trayData.Icon;
            TrayIconFactory.Destroy(old);
        }

        // ---------------- 自启（绿色 relocation 自愈） ----------------
        const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        public static bool GetAutoStart()
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RunKey))
                {
                    return k != null && k.GetValue("UpsGuard") != null;
                }
            }
            catch { return false; }
        }
        public static void SetAutoStart(bool enable, bool silent)
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.CreateSubKey(RunKey))
                {
                    if (enable) k.SetValue("UpsGuard", AutoStartCommand(silent));
                    else k.DeleteValue("UpsGuard", false);
                }
            }
            catch { }
        }
        // 开机自启命令行：带 --silent 时登录拉起后只驻留托盘，不弹出主窗口
        public static string AutoStartCommand(bool silent)
        {
            return "\"" + Application.ExecutablePath + "\"" + (silent ? " --silent" : "");
        }
        public static void HealAutoStartPath(bool silent)
        {
            try
            {
                using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RunKey, true))
                {
                    if (k == null) return;
                    object v = k.GetValue("UpsGuard");
                    if (v == null) return;
                    string want = AutoStartCommand(silent);
                    if (Convert.ToString(v) != want) k.SetValue("UpsGuard", want);
                }
            }
            catch { }
        }

        // ---------------- 行为 ----------------
        void RequestCancel()
        {
            if (Rt.GuardActive) Rt.CancelRequested = true;
            else
            {
                try { File.WriteAllText(Path.Combine(Engine.Root, "cancel.flag"), DateTime.Now.ToString("s"), Encoding.ASCII); } catch { }
            }
        }
        void OpenLog()
        {
            if (File.Exists(Rt.LogPath)) Process.Start("notepad.exe", "\"" + Rt.LogPath + "\"");
            else MessageBox.Show(this, "还没有日志文件。", "UpsGuard");
        }
        void StartDrill()
        {
            if (!Rt.GuardActive) return;
            drillCfg = new Dictionary<string, object>(Config);
            drillCfg["DelayBeforeShutdownSeconds"] = 15;
            drillCfg["ShutdownCountdownSeconds"] = 10;
            drillCfg["BatteryThresholdPercent"] = 0;
            drillCfg["PollIntervalSeconds"] = 1;
            drillUntil = DateTime.Now.AddSeconds(25);
            Rt.Simulate = true; Rt.DryRun = true;
            Rt.OnBatterySince = null; Rt.ShutdownIssued = false; Rt.Suppressed = false;
            lastStep = DateTime.MinValue;
            Balloon("UpsGuard 演练", "模拟市电断开，15 秒后触发（演练不会真正关机）。", ToolTipIcon.Warning);
        }
        void Balloon(string title, string text, ToolTipIcon icon)
        {
            if (!Cfg.Bool(Config, "Notify")) return;
            try { tray.ShowBalloonTip(6000, title, text, icon); } catch { }
        }

        void SaveClick()
        {
            Config["DelayBeforeShutdownSeconds"] = (int)numDelay.Value;
            Config["ShutdownCountdownSeconds"] = (int)numCountdown.Value;
            Config["BatteryThresholdPercent"] = (int)numThreshold.Value;
            Config["PollIntervalSeconds"] = (int)numPoll.Value;
            Config["Action"] = cboAction.SelectedIndex == 1 ? "Hibernate" : "Shutdown";
            Config["ForceCloseApps"] = chkForce.Checked;
            Config["KeepAwakeWhileOnBattery"] = chkAwake.Checked;
            Config["Notify"] = chkNotify.Checked;
            if (chkNoHibernate.Checked && Convert.ToString(Config["Action"]) == "Hibernate")
            {
                MessageBox.Show(this, "你勾选了“彻底关闭系统休眠”，但断电动作还设成了“休眠”。已自动改为“关机”。", "UpsGuard");
                cboAction.SelectedIndex = 0; Config["Action"] = "Shutdown";
            }
            bool powerChanged = Cfg.Bool(Config, "ManageSleepSettings") != chkSleepGuard.Checked
                || Cfg.Bool(Config, "DisableHibernate") != chkNoHibernate.Checked;
            Config["ManageSleepSettings"] = chkSleepGuard.Checked;
            Config["DisableHibernate"] = chkNoHibernate.Checked;
            Config["SilentStart"] = chkSilent.Checked;
            // 合并磁盘 PowerBackup*，防止内存旧值覆盖提权子进程写入的备份
            try
            {
                Dictionary<string, object> disk = Cfg.Load(ConfigPath, Rt.LogPath);
                string[] bk = new string[] { "PowerBackupStandbyAC", "PowerBackupStandbyDC", "PowerBackupHibIdleAC", "PowerBackupHibIdleDC", "PowerBackupHibEnabled" };
                foreach (string k in bk) Config[k] = disk[k];
            }
            catch { }
            try
            {
                Cfg.Save(Config, ConfigPath);
                try { File.WriteAllText(Path.Combine(Engine.Root, "config.dirty"), DateTime.Now.ToString("s"), Encoding.ASCII); } catch { }
                SetAutoStart(chkAuto.Checked, chkSilent.Checked);
                miAuto.Checked = chkAuto.Checked;
                Log.Write(Rt.LogPath, "INFO", string.Format("配置已更新：宽限期 {0}s / 倒计时 {1}s / 阈值 {2}% / 动作 {3}",
                    Cfg.Int(Config, "DelayBeforeShutdownSeconds"), Cfg.Int(Config, "ShutdownCountdownSeconds"),
                    Cfg.Int(Config, "BatteryThresholdPercent"), Cfg.Str(Config, "Action")), Rt.LogMaxKB, false);
                Balloon("UpsGuard", "配置已保存并生效。", ToolTipIcon.Info);
                UpdateLogView();
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "保存失败：" + ex.Message, "UpsGuard");
                return;
            }
            if (powerChanged) PowerApplyClick(false);
        }

        void PowerApplyClick(bool restore)
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = Application.ExecutablePath;
                psi.Arguments = (restore ? "--power-restore" : "--power-apply") + " --config \"" + ConfigPath + "\"";
                psi.Verb = "runas"; psi.UseShellExecute = true;
                using (Process p = Process.Start(psi))
                {
                    p.WaitForExit();
                    if (p.ExitCode == 0)
                    {
                        try { Config = Cfg.Load(ConfigPath, Rt.LogPath); SyncFromConfig(); } catch { }
                        Balloon("UpsGuard", "系统电源策略已应用。", ToolTipIcon.Info);
                    }
                    else MessageBox.Show(this, "电源策略应用失败（退出码 " + p.ExitCode + "）。", "UpsGuard");
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "未能提权：" + ex.Message, "UpsGuard");
            }
            UpdateLogView();
        }

        void SyncFromConfig()
        {
            numDelay.Value = Math.Max(numDelay.Minimum, Math.Min(numDelay.Maximum, Cfg.Int(Config, "DelayBeforeShutdownSeconds")));
            numCountdown.Value = Math.Max(numCountdown.Minimum, Math.Min(numCountdown.Maximum, Cfg.Int(Config, "ShutdownCountdownSeconds")));
            numThreshold.Value = Math.Max(numThreshold.Minimum, Math.Min(numThreshold.Maximum, Cfg.Int(Config, "BatteryThresholdPercent")));
            numPoll.Value = Math.Max(numPoll.Minimum, Math.Min(numPoll.Maximum, Cfg.Int(Config, "PollIntervalSeconds")));
            cboAction.SelectedIndex = Cfg.Str(Config, "Action") == "Hibernate" ? 1 : 0;
            chkForce.Checked = Cfg.Bool(Config, "ForceCloseApps");
            chkAwake.Checked = Cfg.Bool(Config, "KeepAwakeWhileOnBattery");
            chkNotify.Checked = Cfg.Bool(Config, "Notify");
            chkSleepGuard.Checked = Cfg.Bool(Config, "ManageSleepSettings");
            chkNoHibernate.Checked = Cfg.Bool(Config, "DisableHibernate");
            chkSilent.Checked = Cfg.Bool(Config, "SilentStart");
        }

        void OnFormClosing(object sender, FormClosingEventArgs e)
        {
            bool systemClose = e.CloseReason == CloseReason.WindowsShutDown
                || e.CloseReason == CloseReason.TaskManagerClosing
                || e.CloseReason == CloseReason.ApplicationExitCall;
            bool hide = !exiting && !systemClose;
            try { Log.Write(Rt.LogPath, "INFO", "窗口关闭请求：原因=" + e.CloseReason + " exiting=" + exiting + " → " + (hide ? "最小化到托盘" : "退出"), Rt.LogMaxKB, false); } catch { }
            if (hide)
            {
                e.Cancel = true;
                Hide();
                Balloon("UpsGuard", "已最小化到托盘，守护仍在运行。", ToolTipIcon.Info);
            }
            else exiting = true;
        }

        // ---------------- 定时器 ----------------
        void TimerTick(object sender, EventArgs e)
        {
            DateTime now = DateTime.Now;
            string flagFile = Path.Combine(Engine.Root, "cancel.flag");
            if (Rt.GuardActive && File.Exists(flagFile))
            {
                try { File.Delete(flagFile); } catch { }
                Rt.CancelRequested = true;
            }
            string dirtyFile = Path.Combine(Engine.Root, "config.dirty");
            if (Rt.GuardActive && File.Exists(dirtyFile))
            {
                try { File.Delete(dirtyFile); } catch { }
                Config = Cfg.Load(ConfigPath, Rt.LogPath);
                SyncFromConfig();
            }
            if (drillUntil.HasValue && now > drillUntil.Value)
            {
                drillUntil = null; drillCfg = null;
                Rt.Simulate = false; Rt.DryRun = false;
                Rt.OnBatterySince = null; Rt.ShutdownIssued = false; Rt.CountdownRemaining = null;
                Balloon("UpsGuard 演练结束", "已恢复真实电源状态监控。", ToolTipIcon.Info);
            }
            Dictionary<string, object> cfg = drillCfg != null ? drillCfg : Config;
            if (!Rt.GuardActive)
            {
                try { Rt.LastSnapshot = PowerInfo.Read(); } catch { }
                UpdateUi();
                if ((now - lastLogView).TotalSeconds >= 5) { lastLogView = now; UpdateLogView(); }
                return;
            }
            int poll = Cfg.Int(cfg, "PollIntervalSeconds");
            if (poll < 1) poll = 1;
            if ((now - lastStep).TotalSeconds >= poll)
            {
                lastStep = now;
                List<Ev> events = Engine.Step(Rt, cfg);
                foreach (Ev ev in events)
                {
                    if (ev.Type == "AcLost") Balloon("UpsGuard：市电中断", "已切换到电池供电，" + ev.Delay + " 秒后自动关机。", ToolTipIcon.Warning);
                    else if (ev.Type == "AcRestored") Balloon("UpsGuard", "市电已恢复，已取消自动关机。", ToolTipIcon.Info);
                    else if (ev.Type == "Shutdown") Balloon("UpsGuard", "触发自动关机（" + ev.Reason + "）", ToolTipIcon.Error);
                    else if (ev.Type == "Cancelled") Balloon("UpsGuard", "已取消本次自动关机。", ToolTipIcon.Info);
                }
                if (drillCfg != null && Rt.OnBatterySince.HasValue)
                {
                    int elapsed = (int)Math.Floor((now - Rt.OnBatterySince.Value).TotalSeconds);
                    Rt.CountdownRemaining = Math.Max(0, Cfg.Int(drillCfg, "DelayBeforeShutdownSeconds") - elapsed);
                }
            }
            UpdateUi();
            if ((now - lastLogView).TotalSeconds >= 5) { lastLogView = now; UpdateLogView(); }
        }

        void UpdateUi()
        {
            PowerInfo snap = Rt.LastSnapshot;
            if (snap == null) return;
            lblAc.Text = snap.AcDescription;
            lblPct.Text = Fmt.Percent(snap.Percent);
            lblLife.Text = Fmt.Life(snap.LifeSeconds);
            lblAc.ForeColor = snap.OnBattery ? Red : Green;
            accent.BackColor = snap.OnBattery ? Red : Green;

            string stateText = "监控中"; Color stateColor = Green;
            if (!Rt.GuardActive) { stateText = "系统级守护在运行"; stateColor = Orange; }
            else if (Rt.Suppressed) { stateText = "本次已取消"; stateColor = Gray; }
            else if (Rt.ShutdownIssued) { stateText = "关闭中…"; stateColor = Red; }
            else if (snap.OnBattery) { stateText = "倒计时中"; stateColor = Orange; }
            lblState.Text = stateText; lblState.ForeColor = stateColor;

            banner.BackColor = Color.FromArgb(243, 245, 248);
            lblCountdown.ForeColor = Color.FromArgb(110, 118, 130);
            btnCancelNow.Enabled = false;
            string actionWord = Cfg.Str(Config, "Action") == "Hibernate" ? "休眠" : "关机";
            if (snap.OnBattery && Rt.ShutdownIssued)
            {
                banner.BackColor = Color.FromArgb(255, 235, 235);
                lblCountdown.ForeColor = Color.FromArgb(170, 50, 45);
                if (Rt.HibernateIssued) { lblCountdown.Text = "已发出休眠命令（立即执行，无法撤销）"; btnCancelNow.Enabled = false; }
                else { lblCountdown.Text = "已发出关机命令，恢复市电可自动撤销"; btnCancelNow.Enabled = true; }
            }
            else if (snap.OnBattery && Rt.Suppressed)
            {
                lblCountdown.Text = "本次断电已取消自动关机（市电恢复后重新武装）";
            }
            else if (snap.OnBattery && Rt.CountdownRemaining.HasValue)
            {
                banner.BackColor = Color.FromArgb(255, 244, 229);
                lblCountdown.ForeColor = Color.FromArgb(150, 90, 15);
                lblCountdown.Text = string.Format("市电已断开，还有 {0} 秒执行自动{1}", Rt.CountdownRemaining.Value, actionWord);
                btnCancelNow.Enabled = true;
            }
            else if (snap.OnBattery)
            {
                banner.BackColor = Color.FromArgb(255, 244, 229);
                lblCountdown.ForeColor = Color.FromArgb(150, 90, 15);
                lblCountdown.Text = Rt.GuardActive ? "市电已断开，正在切换电池供电…" : "市电已断开 · 由系统级守护处理（可点右侧取消）";
                if (!Rt.GuardActive) btnCancelNow.Enabled = true;
            }
            else if (!Rt.GuardActive)
            {
                lblCountdown.Text = "另一个守护（计划任务）正在后台运行 · 本窗口仅显示状态";
            }
            else
            {
                lblCountdown.Text = string.Format("市电正常，正在监控（宽限期 {0} 秒）", Cfg.Int(Config, "DelayBeforeShutdownSeconds"));
            }

            string trayText = "UpsGuard · " + snap.AcDescription + " · 电量 " + Fmt.Percent(snap.Percent);
            if (trayText.Length > 63) trayText = trayText.Substring(0, 63);
            tray.Text = trayText;
            SetTrayIcon(snap.Percent, snap.OnBattery);
            miCancel.Enabled = snap.OnBattery && !Rt.Suppressed;
        }

        void UpdateLogView()
        {
            try
            {
                if (!File.Exists(Rt.LogPath)) return;
                string[] lines = File.ReadAllLines(Rt.LogPath, Encoding.UTF8);
                int start = Math.Max(0, lines.Length - 60);
                txtLog.Clear();
                for (int i = start; i < lines.Length; i++)
                {
                    Color c = Color.FromArgb(90, 96, 106);
                    if (lines[i].Contains("[OK]")) c = Green;
                    else if (lines[i].Contains("[WARN]")) c = Color.FromArgb(200, 120, 20);
                    else if (lines[i].Contains("[ERROR]")) c = Red;
                    txtLog.SelectionColor = c;
                    txtLog.AppendText(lines[i] + "\n");
                }
                txtLog.SelectionStart = txtLog.TextLength;
                txtLog.ScrollToCaret();
            }
            catch { }
        }

        public void StartRuntime()
        {
            if (!Rt.GuardActive)
            {
                // 静默启动时不弹气泡提醒，避免每次开机都打扰；状态在托盘菜单/窗口里都能看到
                if (!startSilent) Balloon("UpsGuard", "检测到另一个实例已在守护，本窗口仅用于修改配置。", ToolTipIcon.Warning);
                btnDrill.Enabled = false; miDrill.Enabled = false;
                tip.SetToolTip(btnDrill, "当前由系统级守护负责，本窗口仅显示。如需演练请先卸载计划任务，或用 --drill。");
            }
            Rt.LastSnapshot = PowerInfo.Read();
            lastStep = DateTime.Now;
            UpdateUi(); UpdateLogView();
            tray.Visible = true;
            timer.Start();
        }

        public void RenderPreview(string path, bool alert)
        {
            Rt.GuardActive = true; Rt.ExternalGuard = false;
            Rt.LastSnapshot = PowerInfo.Read();
            if (alert)
            {
                Rt.LastSnapshot.AcLineStatus = 0;
                Rt.LastSnapshot.Percent = 78;
                Rt.CountdownRemaining = 81;
            }
            UpdateUi();
            UpdateLogView();
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            Location = new Point(-3000, -3000);
            Show();
            Application.DoEvents();
            Thread.Sleep(400);
            Application.DoEvents();
            // RichTextBox 不支持 DrawToBitmap：截图时临时换成等内容的 TextBox
            Control logParent = txtLog.Parent;
            TextBox shotLog = new TextBox();
            shotLog.Multiline = true; shotLog.ReadOnly = true; shotLog.Dock = DockStyle.Fill;
            shotLog.BorderStyle = BorderStyle.FixedSingle; shotLog.ScrollBars = ScrollBars.Vertical;
            shotLog.BackColor = Color.FromArgb(250, 250, 252); shotLog.Font = new Font("Consolas", 8.5f);
            shotLog.Text = txtLog.Text.Replace("\r\n", "\n").Replace("\n", "\r\n");
            logParent.Controls.Remove(txtLog);
            logParent.Controls.Add(shotLog);
            shotLog.BringToFront();
            Application.DoEvents();
            using (Bitmap bmp = new Bitmap(Width, Height))
            {
                DrawToBitmap(bmp, new Rectangle(0, 0, Width, Height));
                bmp.Save(path, System.Drawing.Imaging.ImageFormat.Png);
            }
            logParent.Controls.Remove(shotLog);
            logParent.Controls.Add(txtLog);
            shotLog.Dispose();
            exiting = true;
            Close();
        }

        public void RunBenchmark(int seconds, string outFile)
        {
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            Location = new Point(-3000, -3000);
            Show();
            timer.Start();
            Process proc = Process.GetCurrentProcess();
            TimeSpan cpu0 = proc.TotalProcessorTime;
            Stopwatch sw = Stopwatch.StartNew();
            long peak = 0;
            while (sw.Elapsed.TotalSeconds < seconds)
            {
                Application.DoEvents();
                Thread.Sleep(200);
                if (proc.WorkingSet64 > peak) peak = proc.WorkingSet64;
            }
            sw.Stop();
            TimeSpan cpu1 = proc.TotalProcessorTime;
            proc.Refresh();
            string[] lines = new string[] {
                "benchmark_seconds : " + seconds,
                "working_set_mb    : " + Math.Round(proc.WorkingSet64 / 1048576.0, 1),
                "peak_ws_mb        : " + Math.Round(peak / 1048576.0, 1),
                "private_mb        : " + Math.Round(proc.PrivateMemorySize64 / 1048576.0, 1),
                "cpu_seconds       : " + Math.Round((cpu1 - cpu0).TotalSeconds, 2),
                "threads           : " + proc.Threads.Count,
                "handles           : " + proc.HandleCount
            };
            File.WriteAllLines(outFile, lines, new UTF8Encoding(false));
            timer.Stop();
            exiting = true;
            Close();
        }

        protected override void OnFormClosed(FormClosedEventArgs e)
        {
            timer.Stop(); timer.Dispose();
            try { tray.Visible = false; tray.Dispose(); } catch { }
            TrayIconFactory.Destroy(trayData);
            Engine.Close(Rt);
            base.OnFormClosed(e);
        }
    }

    // ============================================================
    //  入口
    // ============================================================
    internal static class Program
    {
        static string ConfigPathArg(string[] args)
        {
            for (int i = 0; i < args.Length - 1; i++)
                if (args[i] == "--config") return args[i + 1];
            return Path.Combine(Engine.Root, "config.json");
        }

        static void AttachConsoleOut()
        {
            try
            {
                Native.AttachConsole(-1);
                Console.SetOut(new StreamWriter(Console.OpenStandardOutput()) { AutoFlush = true });
                Console.SetError(new StreamWriter(Console.OpenStandardError()) { AutoFlush = true });
            }
            catch { }
        }

        [STAThread]
        static int Main(string[] args)
        {
            string mode = args.Length > 0 ? args[0].ToLowerInvariant() : "--tray";
            // --silent：开机自启用的静默托盘模式（只驻留通知区域，不弹出主窗口）
            bool traySilent = (mode == "--silent");
            if (traySilent) mode = "--tray";
            if (mode != "--tray") AttachConsoleOut();
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            // DPI 由 UpsGuard.manifest 的 PerMonitorV2 声明负责（.NET Framework 无 SetHighDpiMode API）

            string cfgPath = ConfigPathArg(args);
            string bootLog = Path.Combine(Engine.Root, "logs", "upsguard.log");

            if (mode == "--once")
            {
                Dictionary<string, object> cfg = Cfg.Load(cfgPath, bootLog);
                PowerInfo p = PowerInfo.Read();
                Console.WriteLine();
                Console.WriteLine("  UpsGuard v" + Engine.Version + " 电源状态自检");
                Console.WriteLine("  --------------------------------------");
                Console.WriteLine("  电源状态 : " + p.AcDescription);
                Console.WriteLine("  电池电量 : " + Fmt.Percent(p.Percent));
                Console.WriteLine("  正在充电 : " + p.Charging);
                Console.WriteLine("  剩余续航 : " + Fmt.Life(p.LifeSeconds));
                Console.WriteLine("  有电池   : " + p.HasBattery);
                Console.WriteLine("  管理员   : " + Engine.IsAdmin());
                Console.WriteLine("  --------------------------------------");
                Console.WriteLine("  宽限期   : " + Cfg.Int(cfg, "DelayBeforeShutdownSeconds") + " 秒");
                Console.WriteLine("  关机阈值 : 电量 <= " + Cfg.Int(cfg, "BatteryThresholdPercent") + "%");
                Console.WriteLine("  关机动作 : " + Cfg.Str(cfg, "Action") + "（演练：" + Cfg.Bool(cfg, "DryRun") + "）");
                Console.WriteLine();
                return 0;
            }
            if (mode == "--status")
            {
                Console.WriteLine(Engine.GuardStatusText());
                return 0;
            }
            if (mode == "--cancel")
            {
                try
                {
                    File.WriteAllText(Path.Combine(Engine.Root, "cancel.flag"), DateTime.Now.ToString("s"), Encoding.ASCII);
                    Console.WriteLine("已提交取消请求：本次断电不会自动关机（市电恢复后自动重新武装）。");
                    return 0;
                }
                catch (Exception ex) { Console.WriteLine("写入取消标志失败：" + ex.Message); return 1; }
            }
            if (mode == "--power-apply" || mode == "--power-restore")
            {
                Dictionary<string, object> cfg = Cfg.Load(cfgPath, bootLog);
                if (mode == "--power-restore") { cfg["ManageSleepSettings"] = false; cfg["DisableHibernate"] = false; }
                string logPath = Engine.Resolve(Cfg.Str(cfg, "LogFile"));
                bool ok = Engine.PowerApply(cfg, cfgPath, logPath);
                Console.WriteLine(ok ? "电源策略已应用。" : "电源策略应用失败（多半是没有管理员权限）。");
                return ok ? 0 : 1;
            }
            if (mode == "--emit-task")
            {
                string outPath = args.Length > 1 ? args[1] : Path.Combine(Engine.Root, "logs", "upsguard-task.xml");
                string dir = Path.GetDirectoryName(outPath);
                if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);
                File.WriteAllText(outPath, Installer.TaskXml(Application.ExecutablePath), Encoding.Unicode);
                Console.WriteLine("task xml written: " + outPath);
                return 0;
            }
            if (mode == "--install" || mode == "--uninstall")
            {
                return Installer.Run(mode == "--uninstall", args);
            }
            if (mode == "--drill")
            {
                Dictionary<string, object> cfg = Cfg.Load(cfgPath, bootLog);
                cfg["DelayBeforeShutdownSeconds"] = 10; cfg["ShutdownCountdownSeconds"] = 5;
                cfg["BatteryThresholdPercent"] = 1; cfg["PollIntervalSeconds"] = 1;
                UgRuntime rt = new UgRuntime();
                rt.Simulate = true; rt.DryRun = true;
                Engine.Init(rt, cfg, true, true);
                rt.HeartbeatPath = null; // 演练不写心跳，避免污染 -Status 判定
                DateTime end = DateTime.Now.AddSeconds(20);
                while (DateTime.Now < end)
                {
                    List<Ev> evs = Engine.Step(rt, cfg);
                    foreach (Ev ev in evs) Console.WriteLine("  [event] " + ev.Type + " " + ev.Reason);
                    Thread.Sleep(1000);
                }
                Engine.Close(rt);
                Console.WriteLine("演练结束（全程 DryRun，未执行任何关机）。");
                return 0;
            }
            if (mode == "--guard")
            {
                Dictionary<string, object> cfg = Cfg.Load(cfgPath, bootLog);
                UgRuntime rt = new UgRuntime();
                Engine.Init(rt, cfg, true, false);
                if (!rt.GuardActive) { Console.WriteLine("已有一个 UpsGuard 实例在运行，本次退出。"); return 0; }
                string flagFile = Path.Combine(Engine.Root, "cancel.flag");
                string dirtyFile = Path.Combine(Engine.Root, "config.dirty");
                try
                {
                    while (true)
                    {
                        if (File.Exists(dirtyFile))
                        {
                            try { File.Delete(dirtyFile); } catch { }
                            cfg = Cfg.Load(cfgPath, bootLog);
                            rt.LogPath = Engine.Resolve(Cfg.Str(cfg, "LogFile"));
                            rt.LogMaxKB = Cfg.Int(cfg, "LogMaxSizeKB");
                            Log.Write(rt.LogPath, "OK", "配置已热加载", rt.LogMaxKB, true);
                        }
                        if (File.Exists(flagFile))
                        {
                            try { File.Delete(flagFile); } catch { }
                            rt.CancelRequested = true;
                        }
                        List<Ev> evs = Engine.Step(rt, cfg);
                        if (Cfg.Bool(cfg, "Notify"))
                        {
                            string label = Cfg.Str(cfg, "Action") == "Hibernate" ? "休眠" : "关机";
                            foreach (Ev ev in evs)
                            {
                                if (ev.Type == "AcLost") Engine.NotifyHeadless("UpsGuard：市电中断", "已切换到电池供电，" + ev.Delay + " 秒内未恢复将自动" + label + "。");
                                else if (ev.Type == "AcRestored") Engine.NotifyHeadless("UpsGuard", "市电已恢复，已取消自动" + label + "。");
                                else if (ev.Type == "Shutdown") Engine.NotifyHeadless("UpsGuard：即将" + label, "原因：" + ev.Reason + "。现在恢复市电会自动取消。");
                            }
                        }
                        int poll = Cfg.Int(cfg, "PollIntervalSeconds");
                        if (poll < 1) poll = 1; if (poll > 300) poll = 300;
                        Thread.Sleep(poll * 1000);
                    }
                }
                finally
                {
                    Log.Write(rt.LogPath, "WARN", "UpsGuard 退出", rt.LogMaxKB, true);
                    Engine.Close(rt);
                }
            }
            if (mode == "--preview" || mode == "--benchmark")
            {
                Dictionary<string, object> cfg = Cfg.Load(cfgPath, bootLog);
                UgRuntime rt = new UgRuntime();
                Engine.Init(rt, cfg, false, true);
                MainForm f = new MainForm(cfg, rt, cfgPath, true);
                if (mode == "--preview")
                {
                    string outPath = args.Length > 1 ? args[1] : Path.Combine(Engine.Root, "preview.png");
                    bool alert = Array.IndexOf(args, "--alert") >= 0;
                    f.RenderPreview(outPath, alert);
                    Console.WriteLine("preview saved: " + outPath);
                }
                else
                {
                    int secs = args.Length > 1 ? int.Parse(args[1]) : 10;
                    f.RunBenchmark(secs, Path.Combine(Engine.Root, "logs", "benchmark-exe.txt"));
                }
                return 0;
            }

            // 默认：托盘窗口（--silent 时只挂托盘，不显示主窗口）
            Dictionary<string, object> cfg2 = Cfg.Load(cfgPath, bootLog);
            MainForm.HealAutoStartPath(Cfg.Bool(cfg2, "SilentStart"));
            UgRuntime rt2 = new UgRuntime();
            Engine.Init(rt2, cfg2, false, false);
            MainForm form = new MainForm(cfg2, rt2, cfgPath, false, traySilent);
            form.StartRuntime();
            if (traySilent)
            {
                // ApplicationContext(form) / Application.Run(form) 都会把窗体显示出来；
                // 这里用不带主窗体的空上下文跑消息循环，托盘图标与定时器照常工作，
                // 双击托盘图标 ShowWindow() 才显示窗口。
                // 预创建窗口句柄（不显示）：否则从未打开过窗口时托盘"退出"调用 Close()
                // 不会触发 FormClosed，消息循环无法退出。
                IntPtr preHandle = form.Handle;
                ApplicationContext ctx = new ApplicationContext();
                form.FormClosed += delegate { ctx.ExitThread(); };
                Application.Run(ctx);
            }
            else Application.Run(form);
            return 0;
        }
    }

    // ============================================================
    //  计划任务安装 / 卸载（schtasks + XML，提权子进程写结果文件）
    // ============================================================
    internal static class Installer
    {
        public static string ArgValue(string[] args, string name, string fallback)
        {
            for (int i = 0; i < args.Length - 1; i++) if (args[i] == name) return args[i + 1];
            return fallback;
        }

        public static int Run(bool uninstall, string[] args)
        {
            string taskName = ArgValue(args, "--task", "UpsGuard");
            bool isChild = Array.IndexOf(args, "--child") >= 0;
            string resultPath = Path.Combine(Engine.Root, "logs", "install-result.json");
            if (!Engine.IsAdmin())
            {
                if (isChild) { Console.WriteLine("提权子进程仍非管理员，放弃。"); return 1; }
                try { File.Delete(resultPath); } catch { }
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = Application.ExecutablePath;
                psi.Arguments = (uninstall ? "--uninstall" : "--install") + " --child --task \"" + taskName + "\"";
                psi.Verb = "runas"; psi.UseShellExecute = true;
                int exit = 1;
                try
                {
                    using (Process p = Process.Start(psi)) { p.WaitForExit(); exit = p.ExitCode; }
                }
                catch { Console.WriteLine("已取消：没有获得管理员权限，未做任何更改。"); return 1; }
                if (File.Exists(resultPath))
                {
                    try
                    {
                        Dictionary<string, object> res = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(File.ReadAllText(resultPath, Encoding.UTF8));
                        Console.WriteLine(Convert.ToString(res["summary"]));
                        return Cfg.Bool(res, "ok") ? 0 : 1;
                    }
                    catch { }
                }
                Console.WriteLine("安装未完成（提权进程退出码 " + exit + "，且没有留下结果文件）。");
                return 1;
            }

            string log = Path.Combine(Engine.Root, "logs", "install.log");
            Dictionary<string, object> result = new Dictionary<string, object>();
            try
            {
                if (uninstall)
                {
                    Engine.Run("schtasks.exe", "/end /tn \"" + taskName + "\"");
                    Thread.Sleep(1500);
                    ProcResult del = Engine.Run("schtasks.exe", "/delete /tn \"" + taskName + "\" /f");
                    foreach (Process p in Process.GetProcessesByName("UpsGuard"))
                    {
                        if (p.SessionId == 0 && p.Id != Process.GetCurrentProcess().Id)
                        { try { p.Kill(); } catch { } }
                    }
                    Log.Write(log, "INFO", "uninstall(" + taskName + "): " + del.Output.Trim(), 2048, false);
                    result["ok"] = true;
                    result["summary"] = "已卸载。计划任务 " + taskName + " 已删除，守护进程已结束。";
                }
                else
                {
                    string exe = Application.ExecutablePath;
                    string xml = TaskXml(exe);
                    string xmlPath = Path.Combine(Engine.Root, "logs", "upsguard-task.xml");
                    File.WriteAllText(xmlPath, xml, Encoding.Unicode);
                    ProcResult cr = Engine.Run("schtasks.exe", "/create /tn \"" + taskName + "\" /xml \"" + xmlPath + "\" /f");
                    if (cr.ExitCode != 0) throw new InvalidOperationException("注册计划任务失败：" + cr.Output.Trim());
                    Log.Write(log, "INFO", "task registered: " + taskName, 2048, false);
                    Engine.Run("schtasks.exe", "/run /tn \"" + taskName + "\"");
                    Thread.Sleep(2000);
                    ProcResult q = Engine.Run("schtasks.exe", "/query /tn \"" + taskName + "\" /fo LIST");
                    result["ok"] = true;
                    result["summary"] = "安装完成。\n\n任务名   : " + taskName + "\n执行程序 : " + exe + "\n触发器   : 开机时启动（SYSTEM，未登录也生效）\n\n" + q.Output.Trim() + "\n\n查看状态：UpsGuard.exe --status\n卸载：UpsGuard.exe --uninstall";
                }
            }
            catch (Exception ex)
            {
                result["ok"] = false;
                result["summary"] = (uninstall ? "卸载" : "安装") + "失败：" + ex.Message;
                Log.Write(log, "ERROR", ex.Message, 2048, false);
            }
            try { File.WriteAllText(resultPath, new JavaScriptSerializer().Serialize(result), new UTF8Encoding(false)); } catch { }
            Console.WriteLine(Convert.ToString(result["summary"]));
            return Cfg.Bool(result, "ok") ? 0 : 1;
        }

        public static string TaskXml(string exe)
        {
            string cmd = "&quot;" + exe + "&quot; --guard";
            return "<?xml version=\"1.0\" encoding=\"UTF-16\"?>\r\n" +
"<Task version=\"1.2\" xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\">\r\n" +
"  <RegistrationInfo><Description>UpsGuard：市电断开后自动关机</Description></RegistrationInfo>\r\n" +
"  <Triggers><BootTrigger><Enabled>true</Enabled></BootTrigger></Triggers>\r\n" +
"  <Principals><Principal id=\"Author\"><UserId>S-1-5-18</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>\r\n" +
"  <Settings>\r\n" +
"    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>\r\n" +
"    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>\r\n" +
"    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>\r\n" +
"    <AllowHardTerminate>true</AllowHardTerminate>\r\n" +
"    <StartWhenAvailable>true</StartWhenAvailable>\r\n" +
"    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>\r\n" +
"    <IdleSettings><StopOnIdleEnd>false</StopOnIdleEnd><RestartOnIdle>false</RestartOnIdle></IdleSettings>\r\n" +
"    <AllowStartOnDemand>true</AllowStartOnDemand>\r\n" +
"    <Enabled>true</Enabled>\r\n" +
"    <Hidden>false</Hidden>\r\n" +
"    <RunOnlyIfIdle>false</RunOnlyIfIdle>\r\n" +
"    <WakeToRun>false</WakeToRun>\r\n" +
"    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>\r\n" +
"    <Priority>7</Priority>\r\n" +
"    <RestartOnFailure><Interval>PT1M</Interval><Count>3</Count></RestartOnFailure>\r\n" +
"  </Settings>\r\n" +
"  <Actions Context=\"Author\"><Exec><Command>" + exe + "</Command><Arguments>--guard</Arguments><WorkingDirectory>" + Engine.Root + "</WorkingDirectory></Exec></Actions>\r\n" +
"</Task>";
        }
    }
}