using System;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using Microsoft.Win32;

namespace OpenBuds;

/// <summary>
/// System-tray front end. Windows gets a native tray menu rather than a copy of the
/// macOS glass panel — a context menu is the idiomatic shape here and has far fewer
/// moving parts.
/// </summary>
public sealed class TrayApp : IDisposable
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunValue = "OpenBuds";

    private readonly NotifyIcon _icon;
    private readonly ContextMenuStrip _menu;
    private readonly BudsController _buds = new();
    private readonly System.Windows.Forms.Timer _poll;
    private readonly SynchronizationContextShim _ui = new();

    public TrayApp()
    {
        _menu = new ContextMenuStrip();
        _icon = new NotifyIcon
        {
            Icon = SystemIcons.Application,
            Visible = true,
            Text = "OpenBuds",
            ContextMenuStrip = _menu,
        };

        _menu.Opening += (_, _) => Rebuild();
        _buds.StateChanged += () => _ui.Post(UpdateTooltip);

        _poll = new System.Windows.Forms.Timer { Interval = 60_000 };
        _poll.Tick += (_, _) =>
        {
            if (_buds.IsConnected) _buds.Refresh();
            else _ = _buds.ConnectAsync();
        };
        _poll.Start();

        Rebuild();
        _ = _buds.ConnectAsync();
    }

    private void UpdateTooltip()
    {
        var b = _buds.Battery;
        string text = !_buds.IsConnected
            ? "OpenBuds — not connected"
            : b.Left is null && b.Right is null
                ? $"OpenBuds — {_buds.DeviceName}"
                : $"{_buds.DeviceName}  L {Pct(b.Left)}  R {Pct(b.Right)}";
        // NotifyIcon.Text throws above 63 characters.
        _icon.Text = text.Length > 63 ? text[..63] : text;
    }

    private static string Pct(int? v) => v is null ? "—" : $"{v}%";

    private void Rebuild()
    {
        _menu.Items.Clear();

        var header = new ToolStripMenuItem(_buds.IsConnected ? _buds.DeviceName : "Not connected")
        { Enabled = false };
        _menu.Items.Add(header);

        var b = _buds.Battery;
        string caseText = b.Case is null ? "—" : Pct(b.Case);
        _menu.Items.Add(new ToolStripMenuItem(
            $"Battery   L {Pct(b.Left)}{(b.LeftCharging ? "⚡" : "")}" +
            $"   R {Pct(b.Right)}{(b.RightCharging ? "⚡" : "")}   Case {caseText}")
        { Enabled = false });

        _menu.Items.Add(new ToolStripSeparator());

        // Noise control
        foreach (NoiseMode mode in Enum.GetValues<NoiseMode>())
        {
            var item = new ToolStripMenuItem(mode.Title())
            {
                Checked = _buds.Mode == mode,
                Enabled = _buds.IsConnected,
            };
            var captured = mode;
            item.Click += (_, _) => _buds.SetMode(captured);
            _menu.Items.Add(item);
        }

        _menu.Items.Add(new ToolStripSeparator());

        // Dynamic bass — only shown when the device reported a range.
        if (_buds.Bass is { } bass)
        {
            var bassMenu = new ToolStripMenuItem(
                $"Dynamic Bass  ({(bass.Current > 0 ? "+" : "")}{bass.Current})");
            for (int v = bass.Max; v >= bass.Min; v--)
            {
                var item = new ToolStripMenuItem($"{(v > 0 ? "+" : "")}{v}")
                { Checked = bass.Current == v };
                int captured = v;
                item.Click += (_, _) => _buds.SetBass(captured);
                bassMenu.DropDownItems.Add(item);
            }
            _menu.Items.Add(bassMenu);
        }

        // Feature toggles — only those the device actually reported.
        foreach (var feature in FeatureSwitchInfo.All)
        {
            if (!_buds.Switches.TryGetValue((byte)feature, out bool on)) continue;
            var item = new ToolStripMenuItem(feature.Title())
            {
                Checked = on,
                CheckOnClick = true,
                Enabled = _buds.IsConnected,
            };
            var captured = feature;
            item.Click += (_, _) => _buds.SetSwitch(captured, item.Checked);
            _menu.Items.Add(item);
        }

        _menu.Items.Add(new ToolStripSeparator());

        var refresh = new ToolStripMenuItem(_buds.IsConnected ? "Refresh" : "Connect");
        refresh.Click += (_, _) =>
        {
            if (_buds.IsConnected) _buds.Refresh();
            else _ = _buds.ConnectAsync();
        };
        _menu.Items.Add(refresh);

        var startup = new ToolStripMenuItem("Start with Windows")
        { Checked = IsStartupEnabled(), CheckOnClick = true };
        startup.Click += (_, _) => SetStartup(startup.Checked);
        _menu.Items.Add(startup);

        if (_buds.Firmware is { } fw)
            _menu.Items.Add(new ToolStripMenuItem($"Firmware {fw}") { Enabled = false });

        var exit = new ToolStripMenuItem("Exit");
        exit.Click += (_, _) => { Dispose(); Application.Exit(); };
        _menu.Items.Add(exit);
    }

    private static bool IsStartupEnabled()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey);
            return key?.GetValue(RunValue) != null;
        }
        catch { return false; }
    }

    private static void SetStartup(bool enabled)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey, writable: true);
            if (key == null) return;
            if (enabled)
            {
                string exe = Environment.ProcessPath ?? Application.ExecutablePath;
                key.SetValue(RunValue, $"\"{exe}\"");
            }
            else if (key.GetValue(RunValue) != null)
            {
                key.DeleteValue(RunValue);
            }
        }
        catch (Exception ex)
        {
            MessageBox.Show($"Could not change startup setting: {ex.Message}",
                "OpenBuds", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }

    public void Dispose()
    {
        _poll.Stop();
        _poll.Dispose();
        _buds.Dispose();
        _icon.Visible = false;
        _icon.Dispose();
        _menu.Dispose();
    }

    /// <summary>Marshals controller callbacks back onto the UI thread.</summary>
    private sealed class SynchronizationContextShim
    {
        private readonly System.Threading.SynchronizationContext? _ctx =
            System.Threading.SynchronizationContext.Current;

        public void Post(Action action)
        {
            if (_ctx != null) _ctx.Post(_ => action(), null);
            else action();
        }
    }
}
