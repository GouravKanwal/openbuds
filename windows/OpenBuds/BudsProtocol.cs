using System;
using System.Collections.Generic;
using System.Linq;

namespace OpenBuds;

/// <summary>
/// Wire protocol for realme / OPPO / OnePlus earbuds over RFCOMM.
/// Port of the macOS implementation; byte layout verified against real hardware.
///
/// Frame:  aa | varint(len) | flags | 00 | &lt;sdk packet&gt;
/// Packet: cmdId(2, LE) | transferId(1) | dataLen(2, LE) | data
/// </summary>
public static class BudsProtocol
{
    public const byte Sof = 0xAA;

    public const ushort CmdGetBattery    = 0x0106;
    public const ushort CmdGetVersions   = 0x0105;
    public const ushort CmdGetSwitches   = 0x010D;
    public const ushort CmdGetBass       = 0x0124;
    public const ushort CmdGetPersonalNc = 0x011A;
    public const ushort CmdSetNoise      = 0x0404;
    public const ushort CmdSetSwitch     = 0x0403;
    public const ushort CmdSetBass       = 0x041B;
    public const ushort CmdNotify        = 0x0204;

    /// <summary>7-bit varint, high bit = continuation.</summary>
    public static byte[] Varint(int value)
    {
        if (value == 0) return new byte[] { 0 };
        int count = 0;
        for (int v = value; v != 0; v >>= 7) count++;
        var outBytes = new byte[count];
        int w = value;
        for (int i = 0; i < count; i++)
        {
            outBytes[i] = (byte)(i == count - 1 ? (w & 0x7F) : ((w & 0x7F) | 0x80));
            w >>= 7;
        }
        return outBytes;
    }

    public static bool TryDecodeVarint(IReadOnlyList<byte> bytes, int start, out int value, out int size)
    {
        value = 0; size = 0;
        int shift = 0, i = 0;
        while (start + i < bytes.Count)
        {
            byte c = bytes[start + i];
            value |= (c & 0x7F) << (shift * 7);
            i++; shift++;
            if ((c & 0x80) == 0) { size = i; return true; }
        }
        return false;
    }

    public static byte[] Frame(ushort cmdId, byte transferId, byte[]? data = null)
    {
        data ??= Array.Empty<byte>();
        var sdk = new List<byte>(5 + data.Length)
        {
            (byte)(cmdId & 0xFF), (byte)((cmdId >> 8) & 0xFF),
            transferId,
            (byte)(data.Length & 0xFF), (byte)((data.Length >> 8) & 0xFF),
        };
        sdk.AddRange(data);

        var frame = new List<byte> { Sof };
        frame.AddRange(Varint(sdk.Count + 2));   // + flags byte + zero byte
        frame.Add(0x00);
        frame.Add(0x00);
        frame.AddRange(sdk);
        return frame.ToArray();
    }

    public readonly record struct Packet(ushort CmdId, byte TransferId, int DeclaredLength, byte[] Data)
    {
        public bool IsResponse => (CmdId & 0x8000) != 0;
        public ushort BaseCmd => (ushort)(CmdId & 0x7FFF);
    }

    public static Packet? ParsePacket(byte[] sdk)
    {
        if (sdk.Length < 5) return null;
        ushort cmd = (ushort)(sdk[0] | (sdk[1] << 8));
        int len = sdk[3] | (sdk[4] << 8);
        var body = sdk.Skip(5).ToArray();
        // Honour the declared length; some responses carry trailing bytes.
        var data = len <= body.Length ? body.Take(len).ToArray() : body;
        return new Packet(cmd, sdk[2], len, data);
    }

    /// <summary>Pulls every complete frame out of the buffer, leaving a partial tail behind.</summary>
    public static List<Packet> DrainFrames(List<byte> buffer)
    {
        var packets = new List<Packet>();
        while (buffer.Count >= 4)
        {
            if (buffer[0] != Sof) { buffer.RemoveAt(0); continue; }
            if (!TryDecodeVarint(buffer, 1, out int lenField, out int lenSize)) break;

            int total = 1 + lenSize + lenField;
            if (buffer.Count < total) break;

            var frame = buffer.GetRange(0, total);
            buffer.RemoveRange(0, total);

            int sdkStart = 1 + lenSize + 2;
            if (total <= sdkStart) continue;

            var parsed = ParsePacket(frame.Skip(sdkStart).ToArray());
            if (parsed.HasValue) packets.Add(parsed.Value);
        }
        return packets;
    }
}

/// <summary>
/// Noise mode. Values confirmed by ear on realme Buds Air 6 Pro — the constants in
/// realme Link's ItemFactory describe the long-press cycle bitmask and do NOT match.
/// Re-verify on other models before trusting these.
/// </summary>
public enum NoiseMode : byte
{
    Off = 1,
    Transparency = 2,
    NoiseCancelling = 4,
}

public static class NoiseModeExtensions
{
    public static string Title(this NoiseMode m) => m switch
    {
        NoiseMode.Off => "Off",
        NoiseMode.Transparency => "Transparency",
        NoiseMode.NoiseCancelling => "Noise Cancelling",
        _ => m.ToString(),
    };

    /// <summary>0x0404 payload: [deviceAction = 1 (set current mode), type = 1, value]</summary>
    public static byte[] Payload(this NoiseMode m) => new byte[] { 0x01, 0x01, (byte)m };
}
