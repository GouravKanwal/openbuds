using System;
using System.Collections.Generic;
using System.Linq;

namespace OpenBuds;

/// <summary>
/// On/off features carried by 0x0403 (set) and 0x010D (get) as {featureType, status} pairs.
/// Labels recovered from realme Link's call sites; see PROTOCOL.md for confidence levels.
/// </summary>
public enum FeatureSwitch : byte
{
    PowerSaving    = 5,   // setPowerSavingMode
    GameMode       = 6,   // VERIFIED by toggle-and-diff
    DualConnection = 17,  // setDoubleConnect
    HiDefSound     = 24,  // setHighQualitySound
    WindNoise      = 26,  // setControlWindNoise
    SpatialAudio   = 27,  // set3DSoundEffect
    VolumeEnhancer = 29,  // setDynamicLowSound — weakest label
}

public static class FeatureSwitchInfo
{
    public static readonly FeatureSwitch[] All =
    {
        FeatureSwitch.GameMode, FeatureSwitch.HiDefSound, FeatureSwitch.SpatialAudio,
        FeatureSwitch.WindNoise, FeatureSwitch.VolumeEnhancer,
        FeatureSwitch.DualConnection, FeatureSwitch.PowerSaving,
    };

    /// <summary>Every feature type realme Link polls, used for the bulk status query.</summary>
    public static readonly byte[] AllQueried =
        { 7, 6, 4, 5, 11, 8, 17, 19, 24, 9, 26, 12, 29, 27, 54, 38 };

    /// <summary>0x010D payload: [count, type...]. Sent empty it returns count 0, which misleads.</summary>
    public static byte[] QueryPayload()
    {
        var p = new byte[AllQueried.Length + 1];
        p[0] = (byte)AllQueried.Length;
        Array.Copy(AllQueried, 0, p, 1, AllQueried.Length);
        return p;
    }

    public static string Title(this FeatureSwitch f) => f switch
    {
        FeatureSwitch.GameMode       => "Game Mode",
        FeatureSwitch.HiDefSound     => "Hi-Def Sound",
        FeatureSwitch.SpatialAudio   => "3D Sound Effect",
        FeatureSwitch.WindNoise      => "Wind Noise Reduction",
        FeatureSwitch.VolumeEnhancer => "Volume Enhancer",
        FeatureSwitch.DualConnection => "Dual Connection",
        FeatureSwitch.PowerSaving    => "Power Saving",
        _ => f.ToString(),
    };

    /// <summary>0x810D body: status, count, then (type, status) pairs.</summary>
    public static Dictionary<byte, bool>? ParseStates(byte[] data)
    {
        if (data.Length < 2 || data[0] != 0) return null;
        var states = new Dictionary<byte, bool>();
        int count = data[1];
        for (int i = 0; i < count; i++)
        {
            int o = 2 + i * 2;
            if (o + 1 >= data.Length) break;
            byte type = data[o];
            // Some models omit unsupported types; others return them zero-padded.
            if (type != 0) states[type] = data[o + 1] != 0;
        }
        return states;
    }
}

public readonly record struct BatteryLevels(
    int? Left, int? Right, int? Case,
    bool LeftCharging, bool RightCharging, bool CaseCharging)
{
    /// <summary>
    /// Battery TLV: eventType/status, count, then (slot, value) pairs.
    /// slot 1 = left, 2 = right, 3 = case.
    ///
    /// The value byte packs two fields: low 7 bits are the percentage, bit 7 is a
    /// charging flag. Masking matters — a charging bud at 40% arrives as 0xA8.
    /// A level of 0 means "no reading": the case only reports while the buds are in it.
    /// The count field must be read, not assumed — some models send 2 slots, not 3.
    /// </summary>
    public static BatteryLevels? Parse(byte[] body)
    {
        if (body.Length < 2) return null;
        int count = body[1];
        int? left = null, right = null, caseLevel = null;
        bool lc = false, rc = false, cc = false;

        for (int i = 0; i < count; i++)
        {
            int o = 2 + i * 2;
            if (o + 1 >= body.Length) break;
            byte raw = body[o + 1];
            int percent = raw & 0x7F;
            bool charging = (raw & 0x80) != 0;
            int? level = percent > 0 ? percent : null;

            switch (body[o])
            {
                case 1: left = level; lc = charging; break;
                case 2: right = level; rc = charging; break;
                case 3: caseLevel = level; cc = charging; break;
            }
        }
        return new BatteryLevels(left, right, caseLevel, lc, rc, cc);
    }
}

/// <summary>Dynamic bass. The device reports its own range, so bounds are never hard-coded.</summary>
public readonly record struct BassSetting(int Min, int Max, int Current)
{
    /// <summary>0x8124 body: status, min, max, current [, type] — signed bytes.</summary>
    public static BassSetting? Parse(byte[] data)
    {
        if (data.Length < 4 || data[0] != 0) return null;
        return new BassSetting((sbyte)data[1], (sbyte)data[2], (sbyte)data[3]);
    }

    /// <summary>0x041B payload: [min, max, current]</summary>
    public byte[] Payload(int value) =>
        new[] { (byte)(sbyte)Min, (byte)(sbyte)Max, (byte)(sbyte)value };
}
