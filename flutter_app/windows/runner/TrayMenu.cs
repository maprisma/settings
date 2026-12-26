using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

partial class Tray {
    static int Theme(string setting) {
        if (SystemInformation.HighContrast) return 2;
        return Convert.ToInt32(Registry.GetValue(
            @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
            setting, 1) ?? 1) == 0 ? 0 : 1;
    }

    [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr handle);
    static Icon Glyph(int theme) {
        using (var b = new Bitmap(32,32))
        using (var g = Graphics.FromImage(b))
        using (var pen = new Pen(theme == 2 ? SystemColors.MenuText :
                theme == 0 ? Color.White : Color.FromArgb(25,31,43), 3)) {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            pen.LineJoin = LineJoin.Round;
            pen.StartCap = pen.EndCap = LineCap.Round;
            var accent = theme == 2 ? SystemBrushes.MenuText : theme == 0 ? Brushes.DeepSkyBlue : Brushes.RoyalBlue;
            switch (repo) {
                case "mail":
                    g.DrawRectangle(pen,3,6,26,20);
                    g.DrawLines(pen,new[]{new Point(4,8),new Point(16,18),new Point(28,8)});
                    g.FillEllipse(accent,21,2,10,10); break;
                case "chords":
                    g.DrawLines(pen,new[]{new Point(11,23),new Point(11,7),new Point(26,4),new Point(26,20)});
                    g.DrawLine(pen,11,12,26,9);
                    g.FillEllipse(pen.Brush,2,19,11,10); g.FillEllipse(accent,17,16,11,10); break;
                case "radio":
                    g.FillEllipse(accent,12,12,8,8);
                    foreach (int d in new[]{17,28}) {
                        g.DrawArc(pen,16-d/2,16-d/2,d,d,-46,92);
                        g.DrawArc(pen,16-d/2,16-d/2,d,d,134,92);
                    } break;
                case "wlan-monitor":
                    foreach (int d in new[]{18,30,42}) g.DrawArc(pen,16-d/2,27-d/2,d,d,229,82);
                    g.FillEllipse(accent,13,23,6,6); break;
                case "bluetooth-monitor":
                    g.DrawLines(pen,new[]{new Point(7,8),new Point(24,22),new Point(15,29),
                        new Point(15,3),new Point(24,10),new Point(7,24)}); break;
                case "llm-monitor":
                    g.DrawRectangle(pen,7,7,18,18);
                    foreach (int x in new[]{11,20}) {
                        g.DrawLine(pen,x,3,x,7); g.DrawLine(pen,x,25,x,29);
                        g.DrawLine(pen,3,x,7,x); g.DrawLine(pen,25,x,29,x);
                    }
                    g.FillRectangle(accent,12,12,8,8); break;
                case "ai-monitor":
                    g.DrawRectangle(pen,5,5,20,23);
                    g.DrawLine(pen,11,6,11,27);
                    g.CompositingMode = CompositingMode.SourceCopy;
                    g.FillRectangle(Brushes.Transparent,16,1,16,15);
                    g.CompositingMode = CompositingMode.SourceOver;
                    g.FillPolygon(accent,new[]{new Point(23,0),new Point(26,6),new Point(32,9),
                        new Point(26,12),new Point(23,18),new Point(20,12),new Point(14,9),new Point(20,6)}); break;
                case "hue-lights":
                    g.DrawEllipse(pen,8,4,16,16);
                    g.FillEllipse(accent,12,8,8,8);
                    g.DrawLine(pen,12,24,20,24);
                    g.DrawLine(pen,13,28,19,28); break;
                default:
                    g.DrawPolygon(pen,new[]{new Point(16,3),new Point(30,27),new Point(2,27)});
                    g.FillPolygon(accent,new[]{new Point(16,12),new Point(22,23),new Point(10,23)}); break;
            }
            var h = b.GetHicon();
            try { return (Icon)Icon.FromHandle(h).Clone(); } finally { DestroyIcon(h); }
        }
    }

    class Renderer : ToolStripProfessionalRenderer {
        public Renderer(ProfessionalColorTable palette) : base(palette) { RoundedEdges = false; }
        protected override void OnRenderArrow(ToolStripArrowRenderEventArgs e) {
            e.ArrowColor = e.Item.ForeColor;
            base.OnRenderArrow(e);
        }
    }

    class Palette : ProfessionalColorTable {
        public Color bg, hover, edge;
        public override Color ToolStripDropDownBackground { get { return bg; } }
        public override Color MenuItemSelected { get { return hover; } }
        public override Color MenuItemBorder { get { return hover; } }
        public override Color MenuBorder { get { return edge; } }
        public override Color SeparatorDark { get { return edge; } }
        public override Color SeparatorLight { get { return bg; } }
    }

    static string LaunchArgs(string action) {
        if (action == "open" || action == "settings") return "";
        if (repo != "radio") return null;
        if (action == "full" || action == "small" || action == "widget") return "--view " + action;
        if (action == "play" || Regex.IsMatch(action, @"\Aplay-fav:[A-Za-z0-9._:-]{1,247}\z"))
            return "--control " + action;
        return null;
    }

    static void Add(ToolStrip menu, string label, string action) {
        var item = menu.Items.Add(label.Replace("&","&&"), null, (s,e) => Act(action));
        item.ForeColor = menu.ForeColor;
        item.Padding = new Padding(6,5,8,5);
    }

    static string Field(Dictionary<string,object> row, string key) {
        object value;
        return row.TryGetValue(key, out value) ? value as string : null;
    }

    static void Favorites(ToolStrip menu) {
        menu.Items.Clear();
        var dir = Environment.GetEnvironmentVariable("XDG_CONFIG_HOME");
        if (String.IsNullOrEmpty(dir) || !Path.IsPathRooted(dir))
            dir = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        var file = new FileInfo(Path.Combine(dir, "maprisma-radio", "favorites.json"));
        try {
            if (file.Exists && file.Length <= 16777216) {
                var json = new JavaScriptSerializer { MaxJsonLength = 16777216 };
                object data = json.DeserializeObject(File.ReadAllText(file.FullName));
                var map = data as Dictionary<string,object>;
                if (map != null) map.TryGetValue("favorites", out data);
                var rows = data as object[] ?? new object[0];
                for (int i=0; i<Math.Min(rows.Length,2000); i++) {
                    var row = rows[i] as Dictionary<string,object>;
                    if (row == null) continue;
                    var id = Field(row,"uuid") ?? Field(row,"stationuuid");
                    var label = Field(row,"customName") ?? Field(row,"custom_name");
                    if (String.IsNullOrWhiteSpace(label)) label = Field(row,"name");
                    if (LaunchArgs("play-fav:" + id) == null || String.IsNullOrWhiteSpace(label)) continue;
                    label = Regex.Replace(label.Trim(), @"[\x00-\x1f]", " ");
                    Add(menu, label.Substring(0, Math.Min(label.Length,80)), "play-fav:" + id);
                }
            }
        } catch (Exception) { /* Unavailable or malformed favorites. */ }
        if (menu.Items.Count == 0) menu.Items.Add(T("No saved stations","Keine gespeicherten Sender")).Enabled = false;
    }

    static ContextMenuStrip Menu(int theme) {
        var menu = new ContextMenuStrip { ShowImageMargin = false };
        if (theme != 2) {
            var palette = new Palette {
                bg = theme == 0 ? Color.FromArgb(34,34,34) : Color.White,
                hover = theme == 0 ? Color.FromArgb(61,61,61) : Color.FromArgb(226,237,251),
                edge = theme == 0 ? Color.FromArgb(79,79,79) : Color.LightGray
            };
            menu.Renderer = new Renderer(palette);
            menu.ForeColor = theme == 0 ? Color.WhiteSmoke : Color.Black;
            menu.BackColor = palette.bg;
        } else menu.RenderMode = ToolStripRenderMode.System;
        Add(menu, T("Open ","Öffnen – ") + title,"open");
        if (repo == "radio") {
            Add(menu,T("Full app","Vollansicht"),"full");
            Add(menu,T("Small player","Kleiner Player"),"small");
            Add(menu,T("Widget player","Widget-Player"),"widget");
            menu.Items.Add(new ToolStripSeparator());
            var fav = new ToolStripMenuItem(T("Play favorite","Favorit abspielen"));
            fav.ForeColor = menu.ForeColor;
            fav.Padding = new Padding(6,5,8,5);
            fav.DropDown = new ContextMenuStrip { ShowImageMargin = false,
                Renderer = menu.Renderer, ForeColor = menu.ForeColor, BackColor = menu.BackColor };
            fav.DropDown.Items.Add("…");
            fav.DropDownOpening += (s,e) => Favorites(fav.DropDown);
            menu.Items.Add(fav);
            Add(menu,T("Play / Resume","Wiedergabe / Fortsetzen"),"play");
            Add(menu,"Pause","pause");
            Add(menu,T("Stop playback","Wiedergabe stoppen"),"stop");
        }
        Add(menu,T("Stop app","App beenden"),"close");
        menu.Items.Add(new ToolStripSeparator());
        Add(menu,T("Open Settings","Einstellungen öffnen"),"settings");
        Add(menu,T("Remove tray icon","Symbol entfernen"),"remove");
        return menu;
    }
}
