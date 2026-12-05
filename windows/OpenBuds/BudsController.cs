using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using InTheHand.Net;
using InTheHand.Net.Bluetooth;
using InTheHand.Net.Sockets;

namespace OpenBuds;

/// <summary>Owns the RFCOMM link to the earbuds and exposes their state.</summary>
public sealed class BudsController : IDisposable
{
    /// <summary>
    /// The OPPO/realme proprietary control service, shared across the family.
    /// OnePlus reuses the service *name* under a different UUID, so connection also
    /// falls back to the generic Serial Port class and then to known channels.
    /// </summary>
    public static readonly Guid ControlServiceUuid =
        new("0000079A-D102-11E1-9B23-00025B00A5A5");

    /// <summary>
    /// Channels seen in the wild: 15 on realme Buds Air 6 Pro, 12 on OnePlus Nord Buds 2r.
    /// Note 12 is the TOTA firmware channel on realme hardware, so these are only ever
    /// tried after the UUID-based lookups fail, and never written to blindly.
    /// </summary>
    private static readonly int[] FallbackChannels = { 15, 12 };

    private BluetoothClient? _client;
    private Stream? _stream;
    private CancellationTokenSource? _cts;
    private readonly List<byte> _rx = new();
    private byte _transferId;
    private readonly object _writeLock = new();

    public string DeviceName { get; private set; } = "Earbuds";
    public bool IsConnected => _stream != null && _client?.Connected == true;
    public BatteryLevels Battery { get; private set; }
    public BassSetting? Bass { get; private set; }
    public NoiseMode? Mode { get; private set; }
    public string? Firmware { get; private set; }
    public Dictionary<byte, bool> Switches { get; } = new();

    public event Action? StateChanged;
    public event Action<string>? Log;

    private void Changed() => StateChanged?.Invoke();

    // ---------------------------------------------------------------- connect

    public async Task<bool> ConnectAsync()
    {
        Disconnect();

        foreach (var device in FindCandidates())
        {
            foreach (var endpoint in EndpointsFor(device.DeviceAddress))
            {
                try
                {
                    var client = new BluetoothClient();
                    client.Connect(endpoint);
                    if (!client.Connected) { client.Dispose(); continue; }

                    _client = client;
                    _stream = client.GetStream();
                    DeviceName = string.IsNullOrWhiteSpace(device.DeviceName)
                        ? "Earbuds" : device.DeviceName;

                    _cts = new CancellationTokenSource();
                    _ = Task.Run(() => ReadLoopAsync(_cts.Token));

                    Log?.Invoke($"connected to {DeviceName}");
                    Refresh();
                    Changed();
                    return true;
                }
                catch (Exception ex)
                {
                    Log?.Invoke($"connect attempt failed: {ex.Message}");
                }
            }
        }

        Log?.Invoke("no supported earbuds found");
        Changed();
        await Task.CompletedTask;
        return false;
    }

    private IEnumerable<BluetoothDeviceInfo> FindCandidates()
    {
        List<BluetoothDeviceInfo> paired;
        try
        {
            using var probe = new BluetoothClient();
            paired = probe.PairedDevices.ToList();
        }
        catch (Exception ex)
        {
            Log?.Invoke($"cannot enumerate paired devices: {ex.Message}");
            yield break;
        }

        // Connected devices first — an unconnected one cannot be opened anyway.
        foreach (var d in paired.OrderByDescending(d => d.Connected))
            yield return d;
    }

    private static IEnumerable<BluetoothEndPoint> EndpointsFor(BluetoothAddress address)
    {
        // Preferred: let the stack resolve the channel from SDP for the vendor service.
        yield return new BluetoothEndPoint(address, ControlServiceUuid);
        // Then the generic serial-port class, which some models publish it under.
        yield return new BluetoothEndPoint(address, BluetoothService.SerialPort);
        // Last resort: channels observed on real hardware.
        foreach (var ch in FallbackChannels)
            yield return new BluetoothEndPoint(address, BluetoothService.SerialPort, ch);
    }

    public void Disconnect()
    {
        try { _cts?.Cancel(); } catch { /* shutting down */ }
        _cts = null;
        try { _stream?.Dispose(); } catch { /* already gone */ }
        _stream = null;
        try { _client?.Dispose(); } catch { /* already gone */ }
        _client = null;
        _rx.Clear();
    }

    public void Dispose() => Disconnect();

    // ------------------------------------------------------------------- i/o

    private void Send(ushort cmdId, byte[]? data = null)
    {
        var stream = _stream;
        if (stream == null) return;
        try
        {
            lock (_writeLock)
            {
                var frame = BudsProtocol.Frame(cmdId, _transferId, data);
                _transferId = _transferId == 255 ? (byte)0 : (byte)(_transferId + 1);
                stream.Write(frame, 0, frame.Length);
                stream.Flush();
            }
        }
        catch (Exception ex)
        {
            Log?.Invoke($"write failed: {ex.Message}");
            Disconnect();
            Changed();
        }
    }

    private async Task ReadLoopAsync(CancellationToken token)
    {
        var buf = new byte[1024];
        var stream = _stream;
        if (stream == null) return;

        try
        {
            while (!token.IsCancellationRequested)
            {
                int n = await stream.ReadAsync(buf.AsMemory(0, buf.Length), token);
                if (n <= 0) break;

                lock (_rx)
                {
                    _rx.AddRange(buf.Take(n));
                    foreach (var packet in BudsProtocol.DrainFrames(_rx))
                        Handle(packet);
                }
                Changed();
            }
        }
        catch (OperationCanceledException) { /* normal shutdown */ }
        catch (Exception ex) { Log?.Invoke($"read loop ended: {ex.Message}"); }

        Disconnect();
        Changed();
    }

    private void Handle(BudsProtocol.Packet p)
    {
        switch (p.BaseCmd)
        {
            case BudsProtocol.CmdGetBattery when p.IsResponse:
                // 0x8106 is `status, count, pairs…` — the same shape as the 0x0204 push.
                // Do NOT strip the leading byte: that shifts count and every pair by one.
                if (p.Data.Length > 0 && p.Data[0] == 0 && BatteryLevels.Parse(p.Data) is { } b)
                    Battery = b;
                break;

            case BudsProtocol.CmdNotify:
                if (p.Data.Length == 0) break;
                if (p.Data[0] == 1 && BatteryLevels.Parse(p.Data) is { } push)
                    Battery = push;
                else if (p.Data[0] == 3 && p.Data.Length >= 4 &&
                         Enum.IsDefined(typeof(NoiseMode), p.Data[3]))
                    Mode = (NoiseMode)p.Data[3];
                break;

            case BudsProtocol.CmdGetSwitches when p.IsResponse:
                if (FeatureSwitchInfo.ParseStates(p.Data) is { } states)
                    foreach (var kv in states) Switches[kv.Key] = kv.Value;
                break;

            case BudsProtocol.CmdGetBass when p.IsResponse:
                if (BassSetting.Parse(p.Data) is { } bass) Bass = bass;
                break;

            case BudsProtocol.CmdGetVersions when p.IsResponse:
                var text = System.Text.Encoding.ASCII.GetString(p.Data.Skip(2).ToArray());
                Firmware = text.Split(',').Select(s => s.Trim()).FirstOrDefault(s => s.Contains('.'));
                break;
        }
    }

    // -------------------------------------------------------------- commands

    public void Refresh()
    {
        Send(BudsProtocol.CmdGetBattery);
        Send(BudsProtocol.CmdGetSwitches, FeatureSwitchInfo.QueryPayload());
        if (Bass == null) Send(BudsProtocol.CmdGetBass);
        if (Firmware == null) Send(BudsProtocol.CmdGetVersions);
    }

    public void SetMode(NoiseMode mode)
    {
        Mode = mode;
        Send(BudsProtocol.CmdSetNoise, mode.Payload());
        Changed();
    }

    public void SetSwitch(FeatureSwitch feature, bool on)
    {
        Switches[(byte)feature] = on;
        Send(BudsProtocol.CmdSetSwitch, new[] { (byte)feature, (byte)(on ? 1 : 0) });
        Changed();
        // Read back so the UI reflects what the buds actually did.
        Task.Delay(600).ContinueWith(_ =>
            Send(BudsProtocol.CmdGetSwitches, FeatureSwitchInfo.QueryPayload()));
    }

    public void SetBass(int value)
    {
        if (Bass is not { } setting) return;
        int clamped = Math.Clamp(value, setting.Min, setting.Max);
        Send(BudsProtocol.CmdSetBass, setting.Payload(clamped));
        Bass = setting with { Current = clamped };
        Changed();
    }
}
