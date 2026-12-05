# realme Buds Air 6 Pro — control protocol

Reverse-engineered from `realme Link 5.5.514.802` (`realmeHeadset.apk` split),
cross-validated against live bytes captured from the buds on a Mac mini M4.

Device under test: realme Buds Air 6 Pro (MAC redacted).

## Transport

Bluetooth Classic RFCOMM, **channel 15**, SDP service `oppointeraction`,
UUID `0000079A-D102-11E1-9B23-00025B00A5A5`. Negotiated MTU 669.

Reachable from macOS via `IOBluetoothRFCOMMChannel` — no driver, no kext.
Requires a real `.app` bundle with `NSBluetoothAlwaysUsageDescription`;
a bare CLI is killed by TCC (`__TCC_CRASHING_DUE_TO_PRIVACY_VIOLATION__`).

Other exposed channels: **12 = `TOTA`** (BES/Airoha firmware-update channel —
DO NOT WRITE, brick risk), **17 = `RFCOMM COM`**.

## Framing (`OPPOv1Wrapper`)

```
aa │ len │ flags │ 00 │ <SDK packet>
```

- `aa` — SOF
- `len` — 7-bit varint, MSB = continuation (`o()` encode / `n()` decode).
  Counts everything after the length field. Equals `payload + 2` (+1 if fragmented).
- `flags` — bit0-1 fragmentation: `0` single, `1` first, `2` middle, `3` last.
  bit2 (`0x04`) and bit3 (`0x08`) are request options.
- fragmented frames insert a 1-byte FSN after the `00`.

## SDK packet (`Packet`)

```
cmdId(2, LE) │ transferId(1) │ dataLen(2, LE) │ data
```

- **little-endian** — confirmed via `ProtocolUtil.c/e` with `z=true` (LSB first).
- `transferId` is a per-device sequence counter, 0-255, wraps (`PacketFactory.f()`).
- **response = request cmdId | 0x8000**. e.g. `0x8401` replies to `0x0401`.

### Command families

| Range | Purpose |
|---|---|
| `0x01xx` | poll / get (protocol version, capability, MTU, battery, EQ, product ID) |
| `0x02xx` | notification registration + unsolicited push |
| `0x04xx` | set |
| `0x05xx`, `0x0Fxx` | upgrade / debug |

## Verified live capture

```
aa 0f 00 00   04 02  0d  08 00   01 03 01 64 02 64 03 00
└ frame ──┘   cmd    tid  len=8  └──── payload ────┘
              0x0204
```

`0x0204` = unsolicited notification push. Payload is
`eventType, count, (id, value) × count`.

`eventType 1` = **battery** (`NotificationCommandManager case 1`):
id 1 = left, id 2 = right, id 3 = case. Value = percent.
Above decodes as L 100%, R 100%, case not reporting. Confirmed correct.

`eventType 3` = noise-mode change notification.

## Feature → command map

### `0x0404` (1028) — noise control — `SetCommandManager.a()` — **VERIFIED ON HARDWARE**

Payload `[deviceAction, type, value]`, field names from `NoiseReductionInfo.toString()`.
`deviceAction = 1` sets the current mode (`= 2` configures the long-press cycle).

**Mode enum — confirmed by listening, 2026-08-09:**

| value | mode |
|---|---|
| `1` | normal / off |
| `2` | transparency |
| `4` | noise cancellation |

Powers of two — a bit flag. Writing `3` (`1｜2`) is not a valid single mode and the
device coerces it to `01`.

Set ANC:          `0x0404` data `01 01 04`
Set transparency: `0x0404` data `01 01 02`
Set off:          `0x0404` data `01 01 01`

Every write returns `0x8404` with `[00]` = accepted, then the device pushes an
unsolicited `0x0204` notification `03 01 01 <mode>` (eventType 3 = noise change)
carrying the new mode. That notification is the reliable way to read current mode.

> **Do not trust `ItemFactory` for these values.** Its `ITEM_NOISE_*` block
> (`ITEM_NOISE_REDUCTION=1`, `ITEM_NOISE_CLOSE=2`, `ITEM_NOISE_TRANSPARENT=4`)
> builds `TYPE_ITEM_NOISE_CONTROL_CYCLE` — the bitmask of modes the long-press
> gesture rotates through — and its meanings do NOT match the set-command enum
> above. Reading it as the mode map gives ANC and off swapped.

> `0x0107` returns `00 01 01 03` and does **not** track the current mode —
> `03` is the cycle configuration (`1｜2`), unchanged by mode writes.

### `0x0403` (1027) — generic feature switch — `SetCommandManager.y()`

Payload `[featureType, enabled ? 1 : 0]`. Matching struct: `FeatureSwitchInfo {type, status}`.

| featureType | Feature | Confidence |
|---|---|---|
| **6** | **Game mode** | **VERIFIED** — toggled in realme Link, only type 6 flipped |
| **24** | **Hi-def / high-quality sound** | **VERIFIED** — confirmed working from the Mac app |
| **27** | **3D sound effect** | **VERIFIED** — confirmed working from the Mac app |
| **26** | **Wind noise reduction** | high — `setControlWindNoise`, uniquely named |
| **17** | **Dual connection / multipoint** | high — `setDoubleConnect` |
| **5** | **Power saving mode** | high — `setPowerSavingMode` |
| 29 | Dynamic low sound — best guess for "volume enhancer" | medium — `setDynamicLowSound` |
| 9, 12 | Enhance voice (two IDs share the label) | medium |
| 7 | Party mode — **not supported on this unit** | n/a, omitted from 0x810D |
| 4, 8, 11, 19, 38, 54 | unidentified | unknown |

Recovered by scanning every `SetCommandManager.y(mac, N, …)` call site in
`TLHeadsetConnectionImp` and taking the nearest log string as the label. Types 4 and 8
both carry a copy-pasted `"set Gamemode"` string and are therefore unlabelled, not game
mode — 6 is game mode, proven by diffing.

> **Note on 4/6/8:** the log strings in `TLHeadsetConnectionImp` are copy-pasted —
> three different IDs all print `"set Gamemode"`. Type 6 is the real one, confirmed
> by diffing switch state before/after toggling in realme Link. Use that same
> technique for the remaining unknowns; do not trust the log strings.

### Reading switch state — `0x010D` get

**Requires a payload**: `[count, type...]`. Sent with no payload it returns count 0,
which looks like "no features" and is misleading.

Response `0x810D`: `status, count, (type, status) * count`. Types the device does not
support are omitted and the tail is zero-padded — on this unit 7, 54 and 38 come back
absent, so party mode is genuinely unsupported.

Observed baseline: `4=ON 5=off 6=off 8=off 9=off 11=ON 12=off 17=ON 24=off 26=off 27=ON 29=ON`

### `0x041E` (1054) — spatial audio type — `SetCommandManager.x()`

Payload `[type]`, single byte. Distinct from switch 27.

### `0x040E` (1038) — hearing detection / personalised ANC

`SetCommandManager.A()`, payload `[3, 1, <HearingEnhancementInfo>]`.
Related: `PersonalizedNoiseReductionResult`, `PersonalizedNoiseReductionResultExist`,
response `33810`. Backed by the HearID flow in `activity/goldenhearid`.

### Dynamic bass — `0x0124` get / `0x041B` set

Not a switch: a signed value with a device-reported range (`BassEngineInfo`).

Get `0x0124` → `0x8124` body `status, min, max, current [, type]`, signed bytes.
Observed on this unit: `00 fb 05 03` → **min −5, max +5, current +3**.

Set `0x041B` payload `[min, max, current]` (4th byte `type` only when type > 0),
response `0x841B` (`SetCommandManager.l()`, `Protocol.H1`).

Range is read from the device rather than hard-coded, so the slider adapts if a
firmware update changes the bounds.

### Other known set IDs

`0x0400` find mode · `0x0401` key function (gestures) · `0x0402` free music ·
responses `33792`+ (`0x8400`+), incl. `33798` EQ, `33799` high volume,
`33802` auto-power-off, `33810` personalised noise.

## Open questions

1. Does a handshake gate writes? `PollCommandManager` negotiates protocol version,
   capability bitmap, and MTU. `ProtocolManager.b(mac, cmdId)` gates every send on a
   per-device capability check — we likely must poll capability before any set works.
2. ANC mode enum values.
3. Bass engine command ID.
4. featureType 4/6/8/5/11/38 disambiguation.

## Cross-model portability — measured, not assumed

Tested against **OnePlus Nord Buds 2r** as well as the realme buds.
The protocol is family-wide (realme / OPPO / OnePlus). Same framing, same command IDs.

| | realme Buds Air 6 Pro | OnePlus Nord Buds 2r |
|---|---|---|
| control channel | RFCOMM **15** | RFCOMM **12** |
| service UUID | `0000079A-…-A5A5` | **different** (name still `oppointeraction`) |
| battery slots | 3 (L/R/case) | **2** (no case) |
| unsupported switches | **omitted** from reply | returned with value 0 |
| dynamic bass `0x0124` | supported | **no response at all** |

Consequences for any client:

1. **Never hardcode the RFCOMM channel.** Read it from the device's SDP record.
   Channel 12 is the control service on the Nord Buds and **TOTA (firmware flashing)**
   on the realme buds. Same number, wildly different meaning.
2. **Match the service by UUID *or* name.** OnePlus reuses the name under a different
   128-bit UUID, so a UUID-only match silently finds nothing.
3. **Read the count field** in battery replies rather than assuming three pairs.
4. **Tolerate silence.** Unsupported commands may simply never answer — no error frame.
5. Re-verify the **ANC mode enum per model**. 1/2/4 is confirmed on the realme buds only.

## Status

Verified working from the Mac app: battery (incl. charging bit), ANC / transparency /
off, dynamic bass, game mode, hi-def sound, 3D sound effect. Wind noise, dual
connection and power saving are wired from uniquely-named call sites but not yet
confirmed by ear. Volume enhancer (type 29) is the weakest label.

Personalised NC is read-only: `0x011A` reports whether a profile exists. The setter
`0x0412` takes a one-byte action whose enum is unknown — writing blind risks starting
the HearID tone sequence, so it is deliberately unused.
