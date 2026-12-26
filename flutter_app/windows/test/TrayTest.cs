using System;
using System.Collections.Generic;
using System.IO;
using System.Windows.Forms;

partial class Tray {
    static void Check(bool ok) {
        if (!ok) throw new Exception("Tray contract failed for " + repo);
    }

    [STAThread] public static void TestTray() {
        var seen = new HashSet<string>();
        foreach (var name in new[] {"maprisma","ai-monitor","bluetooth-monitor","wlan-monitor",
                                     "llm-monitor","mail","chords","hue-lights","radio"}) {
            Check(Configure(name));
            Check(LaunchArgs("open") == "");
            Check(LaunchArgs("stop") == null && LaunchArgs("close") == null);
            if (name != "radio") Check(LaunchArgs("play") == null);
            foreach (var theme in new[] {0,1,2}) {
                using (var icon = Glyph(theme))
                using (var stream = new MemoryStream())
                using (var menu = Menu(theme)) {
                    icon.Save(stream);
                    Check(seen.Add(theme + Convert.ToBase64String(stream.ToArray())));
                    if (theme != 2) Check((menu.BackColor.GetBrightness() < 0.5) == (theme == 0));
                }
            }
        }
        Check(LaunchArgs("play-fav:ab-123") == "--control play-fav:ab-123");
        Check(LaunchArgs("play-fav:bad arg") == null);
        Check(LaunchArgs("play-fav:https://example.org") == null);
        Check(LaunchArgs("widget") == "--view widget");
        // Never change real startup entries in tests.
        var sandbox = @"Software\Maprisma-Tray-Test-" + Guid.NewGuid().ToString("N");
        try {
            using (var k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(sandbox)) {
                Check(!Startup(k,"start"));
                Check(Startup(k,"enable"));
                Configure("mail");
                Check(!Startup(k,"start"));
                Check(Startup(k,"enable"));
                Check(!Startup(k,"remove"));
                Configure("radio");
                Check(Startup(k,"start"));
                Check(!Startup(k,"disable"));
                k.SetValue(key, command.ToUpperInvariant());
                Check(Startup(k,"start"));
                Check(!Startup(k,"disable"));
                k.SetValue(key, "\"Old Folder\\MaprismaTray.exe\" radio run");
                Check(Startup(k,"start"));
                Check(!Startup(k,"disable"));
                Check(k.ValueCount == 0);
            }
        } finally {
            Microsoft.Win32.Registry.CurrentUser.DeleteSubKey(sandbox, false);
        }
        Check(!Configure("../unknown"));
    }
}

class TrayTest {
    [STAThread] static void Main() { Tray.TestTray(); }
}
