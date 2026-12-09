# Observation probe (ACI 0xFCA2)

An experimental kernel build that answers one question: **does the watch's
BlueNRG coprocessor accept the GAP observation procedure (ACI 0xFCA2), and do
its advertising reports reach the host?**

This is not a feature and not a release. It exists to settle the question with
one flash, then be thrown away.

## Why the question matters

The kernel's scan sessions run GAP *general discovery* (ACI 0xFC97). Per ST
UM1865 the controller only reports advertisers whose Flags AD marks them
general or limited discoverable.

An AirTag does not do that. Its advertisement is a single 31-byte 0xFF
manufacturer-data structure with **no Flags AD at all**, so general discovery can
never report one, whatever the app's filters say. The observation procedure
(0xFCA2) is specified to report every advertiser, which would.

The vendor library already contains the function, but exports it as LOCAL, so
the firmware cannot call it:

```
$ arm-none-eabi-nm libuna_vendor.a | grep observation
00000000 t aci_gap_start_observation_proc
```

## The prototype: six parameters, 16/16/8/8/8/8

Determined from the binary, not from a header. Extracting `st_ble.o` from
`Software/ThirdParty/VendorLib/lib/libuna_vendor.a` and disassembling the
96-byte function inside the CubeIDE toolchain:

```
   0:  push {r4, r5, r6, lr}
   2:  sub  sp, #288
   4:  strb.w r3, [sp, #33]      ; byte arg 4 (r3)
   8:  ldrb.w r3, [sp, #304]     ; byte arg 5 = first stack slot
   c:  strb.w r2, [sp, #32]      ; byte arg 3 (r2)
  10:  strb.w r3, [sp, #34]
  14:  ldrb.w r3, [sp, #308]     ; byte arg 6 = second stack slot
  18:  ...
  1a:  strb.w r3, [sp, #35]
  34:  strh.w r0, [sp, #28]      ; 16-bit arg 1 (r0)
  40:  strh.w r6, [sp, #30]      ; 16-bit arg 2 (r1, moved into r6)
  5c:  .word 0x00a2003f          ; OGF 0x3F | OCF 0x00A2 => opcode 0xFCA2
```

After `push` (16 bytes) + `sub sp,#288`, SP is entry-SP − 304, so `[sp,#304]` and
`[sp,#308]` are stack arguments 1 and 2. The command payload it builds is 8
bytes: two 16-bit values followed by four bytes, each stored one byte wide.

The 4-parameter general discovery in the same object is the control: it writes
only r0/r1 (16-bit) and r2/r3 (byte), reads no stack arguments, builds a 6-byte
payload, and its opcode word is `0x0097003f` (0xFC97). So the extra two byte
parameters in observation are real, not padding.

That makes it the STM32WB form, matching AN5270's
`ACI_GAP_START_OBSERVATION_PROC` input table:

```c
uint8_t aci_gap_start_observation_proc(uint16_t LE_Scan_Interval,
        uint16_t LE_Scan_Window, uint8_t LE_Scan_Type,
        uint8_t Own_Address_Type, uint8_t Filter_Duplicates,
        uint8_t Scanning_Filter_Policy);
```

**Documented disagreement, and why it is the experiment.** UM1865 (BlueNRG-MS)
Table 115 lists the same opcode with **five** parameters in a different order
(`Scan_Type, Scan_Interval, Scan_Window, Own_Address_Type, filterDuplicates`,
7-byte payload). The vendor object does not implement that layout. So the probe
sends exactly what ST's host library on this tree sends; whether this watch's
BlueNRG-2 firmware accepts that encoding is precisely what the flash finds out.

## How it is built in

* `BLE_OBSERVATION_PROBE` (`Software/Libs/Header/Components/External/BLE/ObservationProbe.hpp`)
  defaults to **0**. With it off, every probe declaration and call site compiles
  out and the image behaves exactly as before.
* The call site is `AccessoryCentral::beginScan()`, on the **app scan-session**
  branch (`mBeacon`), i.e. when an app asks for a scan session. It is not at
  boot: a hard fault there kills the session, the watch still boots and can be
  recovered normally.
* Reports are not routed anywhere new. The observation reports arrive as
  ordinary `hci_le_advertising_report_event`s, so they flow through
  `AccessoryCentral::onAdvReport()` -> `AccessoryScanner` -> the existing beacon
  sink, and the app (`una-blescan`) receives them as normal sightings.
* Termination and the GAP procedure-complete event use procedure code `0x80`
  (UM1865's `OBSERVATION_PROC`). The probe logs every procedure-complete code
  and status verbatim, so the log - not the constant - is the authority.
* Acquisition (HR strap) and the settings discovery scan keep using general
  discovery; the probe only changes app scan sessions.

## Building

Normal build, flag off (unchanged firmware), from the repository root:

```bash
docker run --rm -v "$PWD:/workspace" xanderhendriks/stm32cubeide:16.0 bash -c \
    'apt-get update && apt-get install -y git && \
     git config --global --add safe.directory /workspace && \
     . /workspace/SDK/Utilities/Scripts/build-cube/find-cube.sh && \
     . /workspace/SDK/Utilities/Scripts/build-cube/una-version.sh \
       /workspace/Software/App/UnaWatch-CubeIDE/ && \
     /workspace/SDK/Utilities/Scripts/build-cube/build-cube.sh \
       /workspace/Software/App/UnaWatch-CubeIDE/'
```

Probe build, flag on (does everything above, plus the patched library):

```bash
scripts/build-probe-observation.sh
```

It:

1. runs `scripts/patch-vendor-observation.sh`, which copies `libuna_vendor.a` to
   `build-probe/vendor/`, extracts `st_ble.o`, globalizes **only**
   `aci_gap_start_observation_proc`, re-archives, prints the before/after binding
   and refuses to continue if the symbol is missing or anything else changed;
2. adds `-DBLE_OBSERVATION_PROBE=1` and points the vendor library search path
   at `build-probe/vendor/`, for the duration of the build only;
3. does a clean rebuild (so no object built without the flag is reused);
4. copies the artifacts to `build-probe/artifacts/` and restores `.cproject`,
   `.project` and `.settings` on the way out, even if the build fails.

The patched archive lives under `build-probe/`, which is gitignored. **Never
commit it**: the vendor library is ST code under SLA0055 and the patched copy is
local-only, for your own watch. Do not redistribute an image built this way
either.

## Flashing

Same as any kernel update (README, "Installing on the watch"):

1. charge the watch;
2. power off, then hold the power button for 4 seconds as it turns on until the
   bootloader menu appears;
3. connect USB: a drive appears;
4. copy `build-probe/artifacts/probe-*.ota` to the root of that drive (leave the
   existing `.gld` alone unless you also want the probe kept for factory reset);
5. eject, unplug, choose **Continue**.

## What to look for

Run `una-blescan` (or any app that sends `RequestScanStart`) and start a scan
with an AirTag nearby that is **separated from its owner** - a paired AirTag
stops advertising while it is with its owner - or any advertiser that omits the
Flags AD.

In the kernel log (`BLE.ScanOps` / `BLE.Accessory` modules, as you read kernel
logs today: UART mirror, Type-C debug-accessory log, or the system-log session
files), in order:

1. `observation start status 0xNN` - what the coprocessor answered to 0xFCA2.
2. `gap proc complete code 0xNN status 0xNN len N` - the procedure completing,
   with the controller's own code for it.
3. `obs sighting AA:BB:CC:DD:EE:FF type N rssi -NN adv 31 bytes` - each
   observation report reaching the host. `adv 31 bytes` with no Flags AD is the
   AirTag case.
4. In the app, sightings in its scan list, AirTag included.

### Reading the outcome

| Log | Meaning |
| --- | --- |
| `observation start status 0x00` then `obs sighting` lines, AirTag appears | **Supported and working.** Observation is a usable path. |
| `observation start status 0x00`, procedure complete, but no sightings while ordinary advertisers are visible | Command accepted but reports are not delivered. Check the coprocessor version (DeviceInfo > Bluetooth, also logged at BLE init): older than ST 3.4.0 passes no HCI data at all. |
| `status 0x12` (invalid parameter) | The command exists but this firmware parses a different parameter layout - most likely the UM1865 five-parameter order. Would need a second probe with that encoding. |
| `status 0x01` (unknown command) or `0x0C` (command disallowed) | Not supported by this coprocessor/firmware, or not allowed in the current state. Observation is a dead end here. |
| `status 0xFF`, or the log stops and the watch restarts | The call faulted in the vendor library. See Risks. |
| Session ends after retries (`EventScanEnded` reason 3, FAILED) | The controller rejected every attempt; the app is told the session failed rather than left waiting. |

## Risks

* **A hard fault is possible.** The prototype was derived from the binary, but
  calling a vendor function with a wrong prototype can fault. That is why the
  call is on the app scan-session path and not at boot: a fault takes down the
  scan session and resets the watch, and the next boot does not repeat the call.
  If the watch appears dead, wait for it to restart; it boots the last installed
  image.
* **Recovery** is the bootloader: power off, hold power 4 s to reach its menu,
  connect USB, and copy an official `UnaWatch-Kernel_<version>.ota` (the normal
  build of this branch, or a release) to the drive, then **Continue**. The
  bootloader accepts any version, including an older one.
* **Do not redistribute.** The patched `libuna_vendor.a` is ST code modified
  locally under SLA0055. Neither it nor an image built from it may be
  redistributed. The repository carries only the script that produces it, and
  `build-probe/` is gitignored so it cannot be committed by accident.
* Everything this branch adds is default-off. A normal build from this branch
  behaves exactly as before the probe; the observation code is not in the
  image at all (no such symbol in the ELF).
