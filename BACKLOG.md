# Backlog

Open items kept for future consideration. Each entry records what is verified, what is not, and possible next steps.

## Guide button does not reach Chrome's Gamepad API

Status: open, not blocking. On xbox.com/play, Guide only opens the stream overlay.

Verified 2026-11-27, macOS 27.2.1, Chrome 158.0.8127.38, 2.4 GHz receiver, WolverineBridge, identity `045E:0B13`:

- The bridge sends Guide. An IOHIDManager listener on `045E:0B13` saw button page usage `0x0D` (button 13, report bit 12) go 1/0 on 3 of 3 taps. A (usage `0x01`) was the control.
- `web/gamepad.html` shows no button change for Guide. Mapping is `standard`; all other inputs work.
- System Settings → Gaming Controllers → Home Button → "Enable Home Button Actions" is off. With it off, the Games app no longer opens and nothing else happens on screen. Chrome still shows nothing.
- An earlier test app that fed the same virtual pad synthetic input (no hardware) had the same result.

Cause: unverified. The input is dropped after IOHID: either the GameController framework withholds `buttonHome`, or Chrome does not map it. The Gamepad id has no `Vendor:`/`Product:` suffix, which suggests Chrome reads the pad through the GameController framework.

Next steps to consider:

1. Split the cause. Write a small GameController app that prints `GCExtendedGamepad.buttonHome` for the virtual pad, with Home Button Actions on and off. Try `preferredSystemGestureState = .disabled` on the button.
2. If GameController reports it, Chrome drops it. Check Chromium's macOS GameController data fetcher for `buttonHome` handling. A bridge-side workaround would be to map Guide to another button, which breaks the standard layout. Do this only as an opt-in.
3. If GameController does not report it, macOS drops it. Test the other identity `045E:02FD` and other descriptor layouts (for example, Guide as Consumer page AC Home `0x0223`. Real Xbox BT firmware may report it this way; unverified).

## Narrower permission than System & App Protection Override

Status: open, needs an architecture change. On macOS 27.3, `HIDVirtualDevice` needs the PostEvent grant, which System Settings describes as "Control your entire Mac and all apps". The bridge only creates a virtual controller.

Verified 2026-12-19, macOS 27.3 (26C62):

- The TCC check does not depend on the HID descriptor. `IOHIDUserDeviceCreateWithProperties` opens the `IOHIDResource` service first and sends the descriptor later (Apple open source IOKitUser-100231.100.18.0.1, `hid.subproj/IOHIDUserDevice.c`: `IOServiceOpen` at line 542, the descriptor in the create call at line 392). The `IOServiceOpen:0x%x` line that the bridge logs when access is missing comes from there. Removing usages from `XboxBluetooth.descriptor` cannot avoid the prompt.
- The kernel user client checks only entitlements: `com.apple.hid.manager.user-access-device` (private to Apple) or `com.apple.developer.hid.virtual.device` (IOHIDFamily-2238.100.59, `IOHIDFamily/IOHIDResourceUserClient.cpp`, `initWithTask`). The PostEvent check is in closed source, location unverified.
- The SDK offers only `kIOHIDRequestTypePostEvent` and `kIOHIDRequestTypeListenEvent`. tccd on 27.3 knows `kTCCServicePostEventPerTarget`, used only by Apple's UniversalAccess apps. It grants control of one target app, has no public API, and does not fit a virtual device.
- Root does not help. A LaunchDaemon (uid 0, so no terminal grant applies) ran `WolverineBridge --cli` with a temporary flag that skipped the app's access check: `IOHIDCheckAccess` returned not granted and `HIDVirtualDevice(properties:)` returned nil. The build had the entitlement, and the kernel logged no `not entitled` error. The same build created the device from a terminal that has the grant. The unified log kept no `IOServiceOpen:0xe00002e2` line for the root run.
- Testing from a terminal proves nothing: TCC credits the terminal app's grant, so the CLI works after `tccutil reset All <bundle id>` if the terminal has its own grant.

Possible next step: move only the virtual device into a DriverKit extension and keep libusb and the handshake in the app.

- The dext subclasses `IOUserHIDDevice` (HIDDriverKit, in the DriverKit 27.3 SDK) and implements `newDeviceDescription` and `newReportDescriptor`. It matches `IOUserResources`, not the USB device, so the per-vendor `driverkit.transport.usb` entitlement that ruled out DriverKit is not needed.
- The user approves a driver extension under General → Login Items & Extensions instead of System & App Protection Override. Karabiner's virtual HID driver works this way.
- Costs: Apple approval for distribution entitlements (`com.apple.developer.driverkit`, `com.apple.developer.driverkit.family.hid.device`, and `com.apple.developer.driverkit.userclient-access` for the app), system extension activation from the app, and a user client for input reports and rumble output reports.
- Unverified: whether Chrome gives a dext device `mapping: "standard"`. It should, if the dext sets the same VID/PID, version and transport.

## Menu bar icon disappears after a disconnect or Release USB

Status: open, cause unverified. Reported 2026-12-21: after the pad was switched off and on, powered off by itself, or after Release USB Device, the icon sometimes disappeared and the pad did not reconnect while the app kept running.

- Nothing in the app removes the status item. Both triggers swapped its image, so the image is now fixed and only dimmed. Opening the app again recreates the icon. Neither change is tested on hardware yet.
- Reconnect gaps fixed separately in `GipReader.swift` (see Session supervision in app/README.md).

If it happens again, run `sample WolverineBridge 3` before quitting the app, and save the os_log lines. The `app reopened: ...` line records whether AppKit still considered the icon visible.
>>>>>>> dev
