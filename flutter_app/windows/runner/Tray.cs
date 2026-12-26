using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

partial class Tray {
    const string Run = @"Software\Microsoft\Windows\CurrentVersion\Run";
    static string repo, title, exe, flag, key, command;
    static readonly string root = Path.Combine(Environment.GetFolderPath(
        Environment.SpecialFolder.LocalApplicationData), "Maprisma", "Settings", "Apps");
    static bool monitor;
    static readonly bool de = System.Globalization.CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "de";
    static string T(string en, string german) { return de ? german : en; }

    static bool Configure(string name) {
        repo = name;
        monitor = false;
        string file;
        switch (repo) {
            case "maprisma": title = "Maprisma"; file = "maprisma"; break;
            case "ai-monitor": title = "AI Journal"; file = "maprisma_ai_monitor"; break;
            case "radio": title = "Audio Atlas"; file = "maprisma_radio"; break;
            case "mail": title = "Mail"; file = "maprisma_mail"; break;
            case "chords": title = "Chords"; file = "maprisma_chords"; break;
            case "bluetooth-monitor": title = "Bluetooth Monitor"; file = "Maprisma-Bluetooth-Monitor"; monitor = true; break;
            case "hue-lights": title = "Lights"; file = "Maprisma-Lights"; break;
            case "llm-monitor": title = "LLM Monitor"; file = "Maprisma-LLM-Monitor"; monitor = true; break;
            case "wlan-monitor": title = "WLAN Monitor"; file = "Maprisma-WLAN-Monitor"; monitor = true; break;
            default: return false;
        }
        exe = Path.Combine(root, repo, file + ".exe");
        flag = Path.Combine(root, ".tray-" + repo);
        key = "Maprisma Tray " + repo;
        command = "\"" + Application.ExecutablePath + "\" " + repo + " run";
        return true;
    }

    static bool Startup(string mode) {
        using (var k = Registry.CurrentUser.CreateSubKey(Run)) {
            return Startup(k, mode);
        }
    }

    static bool Startup(RegistryKey k, string mode) {
        var old = k.GetValue(key) as string;
        var suffix = "\\MaprismaTray.exe\" " + repo + " run";
        bool owned = old != null && old.StartsWith("\"") &&
            old.EndsWith(suffix, StringComparison.OrdinalIgnoreCase);
        bool current = String.Equals(old, command, StringComparison.OrdinalIgnoreCase);
        if (mode == "enable" || (mode == "start" && owned && !current))
            k.SetValue(key, command);
        if ((mode == "disable" || mode == "remove") && (owned || current))
            k.DeleteValue(key, false);
        return String.Equals(k.GetValue(key) as string, command, StringComparison.OrdinalIgnoreCase);
    }

    static bool Installed() {
        return File.Exists(flag) && File.Exists(exe) &&
            File.Exists(Path.Combine(root, repo, ".maprisma-settings.json"));
    }

    // Only the short-lived controller talks to Settings. Workers outlive it.
    [STAThread] static int Main(string[] args) {
        try {
            if (args.Length != 2 || !Configure(args[0])) return 2;
            var mode = args[1];
            if (mode == "remove") {
                Startup(mode);
                File.Delete(flag);
                return 0;
            }
            if (!Installed()) return 2;
            if (mode == "run") {
                bool owner;
                using (var mutex = new Mutex(true, @"Local\Maprisma.Tray." + repo, out owner)) {
                    if (owner) RunIcon();
                }
                return 0;
            }
            if (mode == "start") {
                using (var child = Process.Start(Application.ExecutablePath, repo + " run")) {
                    if (child.WaitForExit(300) && child.ExitCode != 0) return 2;
                }
            }
            return Startup(mode) ? 1 : 0;
        } catch (Exception) { return 2; }
    }

    delegate bool WindowVisitor(IntPtr hwnd, IntPtr context);
    [DllImport("user32.dll")] static extern bool EnumWindows(WindowVisitor visitor, IntPtr context);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr hwnd);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr hwnd, uint flag);

    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder buffer, int size);

    static bool AppWindow(IntPtr hwnd) {
        var name = new System.Text.StringBuilder(256);
        GetClassName(hwnd, name, name.Capacity);
        // Managed apps use Flutter or eframe/winit. Ignore IME, tool and
        // framework message windows when restoring a hidden application.
        return name.ToString() == "FLUTTER_RUNNER_WIN32_WINDOW" ||
               name.ToString().StartsWith("Window Class", StringComparison.Ordinal) ||
               name.ToString().StartsWith("winit", StringComparison.OrdinalIgnoreCase);
    }

    // Process.MainWindowHandle excludes windows hidden in the tray.
    static IntPtr Find(string path) {
        foreach (var proc in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(path))) {
            using (proc) {
                try {
                    if (!String.Equals(proc.MainModule.FileName, path, StringComparison.OrdinalIgnoreCase))
                        continue;
                    var target = proc.MainWindowHandle;
                    if (target == IntPtr.Zero) {
                        EnumWindows((hwnd, context) => {
                            uint pid;
                            GetWindowThreadProcessId(hwnd, out pid);
                            if (pid != proc.Id || GetWindow(hwnd, 4) != IntPtr.Zero ||
                                GetWindowTextLength(hwnd) == 0 || !AppWindow(hwnd)) return true;
                            target = hwnd;
                            return false;
                        }, IntPtr.Zero);
                    }
                    if (target != IntPtr.Zero) return target;
                } catch (InvalidOperationException) {}
                  catch (System.ComponentModel.Win32Exception) {}
            }
        }
        return IntPtr.Zero;
    }

    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr hwnd, int show);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern uint RegisterWindowMessage(string name);
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Ansi)]
    struct Payload { public IntPtr tag; public int size; public string data; }
    [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint msg,
        IntPtr sender, ref Payload data, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", EntryPoint="SendMessageTimeoutW")] static extern IntPtr SendMessageTimeoutEmpty(IntPtr hwnd, uint msg,
        IntPtr sender, IntPtr lparam, uint flags, uint timeout, out IntPtr result);

    static void Act(string action) {
        try {
            if (action == "remove") {
                Startup("remove");
                File.Delete(flag);
                Application.ExitThread();
                return;
            }
            var path = action == "settings" ? Path.Combine(Application.StartupPath, "maprisma_settings.exe") : exe;
            var h = Find(path);
            if (h == IntPtr.Zero) {
                var args = LaunchArgs(action);
                if (args != null && Installed())
                    Process.Start(new ProcessStartInfo(path, args) {
                        WorkingDirectory = Path.GetDirectoryName(path), UseShellExecute = false
                    }).Dispose();
                return;
            }
            if (action == "close") {
                uint quitMsg = RegisterWindowMessage("Maprisma.Tray.Quit." + repo);
                IntPtr quitReply;
                if (quitMsg != 0 &&
                    SendMessageTimeoutEmpty(h, quitMsg, IntPtr.Zero, IntPtr.Zero, 3, 1200, out quitReply) != IntPtr.Zero &&
                    quitReply == new IntPtr(1)) return;
                PostMessage(h, 16, IntPtr.Zero, IntPtr.Zero);
                return;
            }
            if (action != "open" && action != "settings") {
                var data = new Payload { tag = new IntPtr(0x4D525431), size = action.Length, data = action };
                IntPtr reply;
                if (SendMessageTimeout(h, 74, IntPtr.Zero, ref data, 3, 1200, out reply) != IntPtr.Zero &&
                    reply == new IntPtr(1)) return;
            }
            ShowWindowAsync(h, 9);
            SetForegroundWindow(h);
        } catch (Exception e) { MessageBox.Show(e.Message, title); }
    }

    static void RunIcon() {
        Application.EnableVisualStyles();
        using (var icon = new NotifyIcon { Text = title })
        using (var timer = new System.Windows.Forms.Timer { Interval = 1200 }) {
            icon.MouseClick += (s,e) => { if (e.Button == MouseButtons.Left) Act("open"); };
            int theme = -1, taskbar = -1;
            Action refresh = () => {
                if (!File.Exists(flag)) { Application.ExitThread(); return; }
                int next = Theme("AppsUseLightTheme");
                int nextTaskbar = Theme("SystemUsesLightTheme");
                if (taskbar != nextTaskbar) {
                    var previous = icon.Icon;
                    icon.Icon = Glyph(nextTaskbar);
                    if (previous != null) previous.Dispose();
                    taskbar = nextTaskbar;
                }
                if (theme != next) {
                    var menu = icon.ContextMenuStrip;
                    icon.ContextMenuStrip = Menu(next);
                    if (menu != null) menu.Dispose();
                    theme = next;
                }
                icon.Visible = !monitor || Find(exe) == IntPtr.Zero;
            };
            timer.Tick += (s,e) => refresh();
            refresh();
            timer.Start();
            Application.Run();
            icon.Visible = false;
            icon.ContextMenuStrip.Dispose();
            icon.Icon.Dispose();
        }
    }
}
