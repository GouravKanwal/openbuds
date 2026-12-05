# OpenBuds

Control realme / OPPO / OnePlus earbuds from your desktop — ANC, EQ-ish bass, game
mode and battery — without the phone app.

These earbuds hide everything except audio behind a proprietary Bluetooth channel that
only realme Link speaks. OpenBuds speaks it too. The protocol was recovered by
decompiling realme Link and verified byte-by-byte against real hardware; it is
documented in full in [PROTOCOL.md](PROTOCOL.md).

## Status

| | macOS | Windows |
|---|---|---|
| Implementation | Swift + SwiftUI menu bar app | C# + WinForms tray app |
| Bluetooth | `IOBluetooth` (RFCOMM) | [32feet.NET](https://github.com/inthehand/32feet) |
| **Tested on hardware** | **yes** | **no — see below** |

> **The Windows build has never been run against earbuds.** It is a direct port of a
> protocol that *is* verified, and it compiles on a Windows runner in CI, but nobody
> has yet confirmed it connects. Treat it as a solid starting point, not a finished
> product. Bug reports with logs are the fastest way to finish it.

## Supported earbuds

Anything in the realme / OPPO / OnePlus family that exposes the `oppointeraction`
RFCOMM service. Confirmed:

- **realme Buds Air 6 Pro** — fully tested, all features below
- **OnePlus Nord Buds 2r** — battery, firmware and feature switches confirmed working

Device discovery is dynamic: nothing is hardcoded. The app scans paired devices for the
control service and takes the RFCOMM channel from the device's own SDP record, because
**channel numbers differ by model** — 15 on the realme buds, 12 on the Nord Buds, where
12 is the firmware-flashing channel on realme hardware.

## Features

| Feature | macOS | Notes |
|---|---|---|
| Battery (L / R / case) | ✅ verified | charging state, low-battery notification |
| ANC / Transparency / Off | ✅ verified | mode values confirmed by ear |
| Dynamic bass | ✅ verified | range read from the device, not assumed |
| Game mode | ✅ verified | identified by measurement, not guesswork |
| Hi-def sound | ✅ verified | |
| 3D sound effect | ✅ verified | |
| Wind noise reduction | ⚠️ wired | from a uniquely-named call site |
| Dual connection, power saving | ⚠️ wired | |
| Volume enhancer | ⚠️ unsure | weakest label — see PROTOCOL.md |
| Personalised NC | 🔍 read-only | profile status only; the write action enum is unknown |

Unsupported features are hidden rather than shown broken — the app only offers switches
the device actually reported.

## Install

### macOS (Apple Silicon, macOS 13+)

Build it (no prebuilt download: a packaged app would embed realme's icon, which this
repo deliberately does not redistribute):

```bash
./build.sh && open build/RealmeBuds.app
```

Building needs **Xcode** (not just Command Line Tools) — SwiftUI's `@State` is a macro
and its compiler plugin ships only with Xcode. Liquid Glass styling needs macOS 26+;
older versions fall back to standard materials automatically.

The app is ad-hoc signed, not notarized. On a Mac that didn't build it, Gatekeeper will
block the first launch — right-click the app and choose **Open**, or run
`xattr -cr /Applications/RealmeBuds.app`.

### Windows 10 (1809+) and Windows 11

Download `OpenBuds.exe` from [Releases](../../releases) — self-contained, no .NET
install needed (which is why it's large, ~154 MB). Or build it:

```powershell
dotnet publish windows/OpenBuds/OpenBuds.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -o publish
```

Pair your earbuds in Windows Bluetooth settings first, then run `OpenBuds.exe`. It lives
in the system tray — right-click for battery, noise modes and toggles. **Start with
Windows** is in the same menu.

## Usage

Both versions behave the same way: they claim the control channel exclusively while
running, read state on connect, and follow changes made elsewhere (long-pressing a bud
to cycle ANC updates the UI, because the buds broadcast the change).

One device limitation worth knowing: **the buds expose no getter for the current noise
mode.** The apps show the last mode they set, remembered across launches, and correct
themselves as soon as any change notification arrives. A mode set from your phone before
the app started will not be reflected until something changes.

## Contributing

Several feature-switch types are still unidentified (`4, 8, 11, 19, 38, 54`). The
reliable way to name one, which beats reading the decompiled source:

1. Read the switch states (`0x010D`).
2. Toggle one setting in realme Link on your phone.
3. Read again and diff — whichever type flipped is that feature.

**Do not trust realme Link's log strings.** Several are copy-pasted and wrong: three
different IDs all log `"set Gamemode"`, and `ItemFactory`'s noise constants have ANC and
Off swapped relative to the actual set-command enum. Two mappings in this project were
wrong until checked against hardware.

## Legal

Independent interoperability work. Not affiliated with, endorsed by, or supported by
realme, OPPO or OnePlus. No realme code or artwork is redistributed here — the
decompiled app and its icons are gitignored, and `tools/mkicon.swift` regenerates the
branded icon locally from your own copy of the APK if you want it.

Licensed under the [MIT License](LICENSE). It talks to your earbuds over a documented-
by-observation protocol; it writes only to the vendor control channel and never to the
firmware-update channel. Use at your own risk.
