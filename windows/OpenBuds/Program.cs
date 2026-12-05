using System;
using System.Threading;
using System.Windows.Forms;

namespace OpenBuds;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        // One instance only — two would fight over the exclusive RFCOMM channel.
        using var single = new Mutex(true, "OpenBuds.SingleInstance", out bool isFirst);
        if (!isFirst)
        {
            MessageBox.Show("OpenBuds is already running — look in the system tray.",
                "OpenBuds", MessageBoxButtons.OK, MessageBoxIcon.Information);
            return;
        }

        ApplicationConfiguration.Initialize();
        using var app = new TrayApp();
        Application.Run();
    }
}
