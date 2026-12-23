# WolverineBridge app

`WolverineBridge` reads the Razer Wolverine V3 Pro (`1532:0a3f`, wired or 2.4 GHz receiver), or another GIP controller from the list in [Settings](#settings), through `src/core` (`libgipcore.a`, `import CGipCore`). It publishes the controller as a virtual Xbox Wireless Controller through CoreHID's `HIDVirtualDevice`. Host rumble (output report 3) goes back to the pad as GIP 0x09 through `gip_rumble()`.

By default it starts as a menu bar app. `--cli` runs it in the terminal instead.

## Build

The build needs a provisioning profile at `app/profiles/development.provisionprofile` that grants `com.apple.developer.hid.virtual.device`. Without it, `HIDVirtualDevice(properties:)` returns nil. See [Create the provisioning profile](../README.md#create-the-provisioning-profile) for how to create it.

```bash
make bridge                                         # builds build/libgipcore.a first
PROFILE=/path/to/x.provisionprofile make bridge     # profile in another location
BUNDLE_ID=com.<you>.wolverinebridge make bridge     # only needed for a wildcard App ID
make install-bridge                                 # make bridge, then copy to ~/Applications
```

`scripts/build-app.sh` reads the bundle ID from the profile's App ID, unless `BUNDLE_ID` is set. It checks the profile's entitlement, expiry, and device list. It picks the keychain identity that matches a certificate in the profile, assembles `build/WolverineBridge.app`, writes the bundle ID into its `Info.plist`, and signs it. App Sandbox is off. If sandboxing is ever turned on, add `com.apple.security.device.usb`.

## Run

```bash
open ~/Applications/WolverineBridge.app             # installed copy; Start at Login works here
open build/WolverineBridge.app                      # development copy; Start at Login stays disabled
build/WolverineBridge.app/Contents/MacOS/WolverineBridge --cli    # terminal mode; Ctrl-C quits
build/WolverineBridge.app/Contents/MacOS/WolverineBridge --help   # --identity, --version, --transport, --usb-pid, --no-rumble, --seconds, --verbose
```

Run the binary from inside the signed bundle, or the entitlement does not apply. The first launch right after signing once returned nil; a second launch worked. The cause is unknown.

Creating the virtual device needs the PostEvent privacy permission, listed in **System Settings → Privacy & Security → System & App Protection Override** on macOS 27.3+ (**Accessibility** before macOS 27, **Device Control and Data Access** in 27.0–27.2). macOS 27.3 renamed the list for apps without Apple's assistive-technology entitlement and describes it as "Control your entire Mac and all apps". The grant and the TCC service (`kTCCServiceAccessibility`) are unchanged. No narrower permission, entitlement or Info.plist key covers PostEvent or `HIDVirtualDevice` (checked 2026-12-18), and running as root does not avoid it (verified 2026-12-19; details and the DriverKit alternative in [BACKLOG.md](../BACKLOG.md#narrower-permission-than-system--app-protection-override)). The app names the list by OS version (`BridgeSession.accessListName`). On 27.3 the settings link must use the pane ID `com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility`; the legacy `com.apple.preference.security` ID ignores the anchor (verified 2026-12-18). Without it, `HIDVirtualDevice(properties:)` returns nil and the log shows `IOServiceOpen:0xe00002e2` (`kIOReturnNotPermitted`). The bridge calls `IOHIDRequestAccess(kIOHIDRequestTypePostEvent)` at launch, which shows the system prompt once. The menu app then polls `AXIsProcessTrusted()` and starts the bridge once access is granted; if the device still cannot be created, it relaunches itself. It does not poll `IOHIDCheckAccess`, because the TCC framework keeps the denied answer cached in the running process (verified 2026-11-28: polls never reached tccd). While access is missing, the menu app opens a permission window at launch (`PermissionGuide.swift`, also from **Permission Setup…**) and closes it once access is granted. On macOS 27.3+ the window walks through the System & App Protection Override screens with screenshots from `app/Resources/PermissionGuide` (personal data blurred): add the app with +, choose **Override System Protections**, click OK on every item, then **Allow System & App Protection Override**. The CLI exits with a hint. macOS ties the grant to the signing certificate, so a grant made for a development build does not cover a Developer ID build, and macOS does not prompt again. In that case, run `tccutil reset All <your bundle id>`, then launch again. `tccutil reset PostEvent` is not enough: macOS decides PostEvent from the Accessibility entry (tccd logs `Evaluated composed authorization from kTCCServicePostEvent to parent service kTCCServiceAccessibility`). The settings list shows only the app name, so a stale entry looks switched on. Do not keep a development copy (`~/Applications`) and a release copy installed together: each launch ties the entry to its own certificate. Found 2026-11-28 with the first notarized RC.

Only one reader can claim the pad. Stop `giptool` and any other USB reader first. A second copy of the bridge shows an alert and exits.

## Verify

1. `hidutil list | grep -i 0x45e` should list the virtual device, transport `Virtual`.
2. Open `web/gamepad.html` in Chrome and press a button to wake the Gamepad API. Expected: id `Xbox Wireless Controller (STANDARD GAMEPAD)`, mapping `standard`.
3. Open xbox.com/play and check menu navigation with the D-pad and A/B.

An empty mapping means Chrome does not map this VID/PID. Try `--identity ones` (`045E:02FD`), then other `--version` values.

## Menu bar app

Without `--cli`, `WolverineBridge` is a menu bar app (`LSUIElement`, AppKit `NSStatusItem` menu whose items update in place, so an open menu stays live). It starts bridging at launch with the default options (`045E:0B13`, rumble on).

- **Permission Setup…** and **Relaunch WolverineBridge**: shown only while the PostEvent permission is missing (status `Allow WolverineBridge in System & App Protection Override settings`, or `… in Accessibility settings` before macOS 27). Relaunch is the manual fallback if the bridge does not start by itself after the grant.
- Icon: a controller, dimmed until the handshake completes and while the device is released. The tooltip shows the status. If the icon disappears while the app runs, open the app again: it puts the icon back.
- Status: waiting for a controller, connected with the handshake state, or released. While connected, **Controller:** shows the list entry that opened. Handshake state and retry count, pad updates and reports, rumble sent/dropped/failed.
- **Release USB Device**: closes the USB device so `giptool` or another reader can claim it. The virtual pad stays and sends neutral reports, so Chrome keeps its gamepad. Untick to claim the pad again. Every launch starts claimed.
- **Rumble**: forwards host rumble when on (runtime `--no-rumble`).
- **Start at Login**: `SMAppService.mainApp`, off until ticked. Enabled only when the app runs from `/Applications` or `~/Applications`, because `make bridge` deletes and rebuilds `build/WolverineBridge.app`.
- **Settings…** (⌘,): the controller list. See [Settings](#settings).
- **Show Log…**: a window with the last 20 status lines (newest first; repeats are counted, not repeated) and Copy Log. The same lines go to os_log, with the app's bundle ID as subsystem. The `auth: ...` lines from `gipauth.c` go to stderr only, so they are not shown.
- **Quit**: stops the reader (neutral report, USB released) and quits after at most 3 s.

## Settings

**Settings…** opens a window with the ordered list of USB IDs (vendor ID, product ID, optional description) that the bridge tries to open. On each open attempt the reader tries the IDs from top to bottom and uses the first controller that opens. Drag entries to change the order.

- The built-in entries have a lock: `1532:0a3f` (Razer Wolverine V3 Pro, Xbox mode, verified) and `1532:0a72` (Razer Wolverine V4 Pro, GIP mode, from one user report, untested). They can be moved but not edited or removed. If one is missing from the stored list, the app puts it back at the top.
- **+** adds an entry: hex vendor ID (prefilled `1532`), hex product ID, and an optional description. Duplicate IDs are rejected.
- **−** removes the selected user entries. **Edit** (pencil), double-click, or the context menu edits one.
- Changes apply on the next open attempt. A connected controller stays connected; use **Release USB Device** twice to reconnect with the new order. Each change is logged as `controller list: ...`.
- Only GIP controllers (USB interface `FF/47/D0`) work. Another device with a listed ID fails with `no GIP interface (FF/47/D0) with 2 interrupt endpoints`, and the reader goes on to the next ID.
- The list is stored in the app's UserDefaults (key `controllerIDs`). The CLI uses the same list; `--usb-pid 0xNNNN` replaces it with that single Razer (`1532`) ID.

Not verified with hardware: ordering between two connected controllers, and IDs other than `1532:0a3f` (including the built-in `1532:0a72`).

View the os_log lines with:

```bash
/usr/bin/log show --last 2m --info --predicate 'subsystem == "<your bundle id>"' --style compact
```

## How the bridge works

- One reader thread (`GipReader.swift`) makes every `gip_*` call.
- Translation: GIP s16 sticks become 0..65535 with Y flipped for HID. Triggers 0..1023 pass through. The 0x07 Guide state sets button bit 12.
- The bridge sends a report on every pad update, and repeats the last one every 100 ms.
- Rumble bytes pass through unchanged: mask, LT, RT, strong, weak, duration, delay, loop. A newer request replaces one that has not been sent. Requests that arrive before the handshake completes are dropped.
- Poll timeout is 100 ms, as in `giptool`. With 8 ms, the handshake did not complete (0/2 runs; 1/1 at 100 ms). The cause is unverified. While the pad is idle, rumble can wait up to 100 ms.
- The CLI status line shows `pad` (handshake complete), `hs.` (open, handshake not complete), or `---`, then pad updates (`in`), reports sent (`rep`), and rumble commands sent (`rmb`).

Session supervision (`GipReader.swift`, reader thread):

- Device lost: reopen every 0.5 s, then send a neutral report, so no control stays held.
- Handshake `failed` (for example `auth: handshake failed: 0x05`): close and reopen at once.
- Handshake not complete within the timeout after open: close and reopen. The timeout starts at 10 s and grows to 20, 40, then 60 s while no handshake completes. A completed handshake, a lost device, a new Hello, or Resume resets it to 10 s. With the receiver plugged in and the pad off, the receiver is therefore reopened at those intervals. The reopen gives a pad switched on later its handshake, because the core acts only on the first Hello of a session.
- Hello more than 2 s after open while the handshake is not complete: close and reopen without waiting for the timeout, once per stall.
- Hello after the handshake completed (`gip_stats_t.n_hello` grew): close and reopen. This is meant for a pad that power-cycles while the receiver stays plugged in. Unverified: it is not known whether the receiver forwards that Hello.
- Silent pad after the handshake completed (`SilenceWatch.swift`): the reader sends a ping (`gip_ping()`, the LED command with the acknowledge flag) 1 s after the handshake and then after every 5 s without a packet. If the pad answered at least once in this session and then misses 3 pings (about 20 s), close and reopen. If it never answers, the check stays off for the session and the log says so. Unverified on hardware: whether the pad answers, whether the receiver answers for a pad that is off, and whether pings delay the pad's automatic power-off.
- Each close makes macOS re-enumerate the pad (~2 s); the reader logs `waiting for 1532:0a3f, ...` (every listed ID) until it is back.

## Report format

`Sources/XboxHID/XboxBluetoothReport.swift` holds the HID descriptor and encoder. It uses the Xbox Bluetooth firmware 5.x layout: input report 1 has 16-bit sticks, 10-bit triggers, a hat switch, 15 buttons, and Share; output report 3 carries rumble.

## Verified results

2026-11-27, macOS 27.2.1, Chrome 158.0.8127.38, 2.4 GHz receiver, identity `045E:0B13` version `0x0513`:

| Check | Result |
| --- | --- |
| Virtual device | `hidutil list` shows `0x45e 0xb13`, transport `Virtual` (requested `bluetooth` is not kept) |
| Chrome Gamepad API | id `Xbox Wireless Controller (STANDARD GAMEPAD)`, mapping `standard`; sticks, triggers, buttons, and D-pad working |
| Handshake via the bridge | Completed |
| Rumble | Chrome sent `0f 00 00 64 64 0a 00 00` (100 ms pieces); 14 commands sent for the 0.5 s test; the pad vibrated |
| xbox.com/play Remote Play window | Working |
| Guide | The virtual pad sends HID button 13 (IOHIDManager, 3/3 taps); Chrome shows no change, also with Home Button Actions off. Cause unverified; see [BACKLOG.md](../BACKLOG.md) |
| Wired mode | Not checked |

Not verified with hardware: handshake retry, Hello restart, silent-pad check, icon recreation on reopen, Release/Resume with `giptool`, Start at Login.
