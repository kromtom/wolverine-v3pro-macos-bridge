import AppKit
import SwiftUI

/// Explains the PostEvent permission that HIDVirtualDevice needs. The menu app shows it at launch
/// while access is missing and closes it once the grant arrives (StatusMenu.update). macOS 27.3
/// moved the grant to System & App Protection Override, which takes several confirmation screens,
/// so that version gets step-by-step instructions with screenshots (app/Resources/PermissionGuide,
/// personal data blurred).
struct PermissionGuideView: View {
    let openSettings: () -> Void
    let relaunch: () -> Void
    let close: () -> Void

    static let isProtectionOverride = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))

    /// Window content size; StatusMenu clamps the height to the screen.
    static let preferredSize = NSSize(width: 620, height: isProtectionOverride ? 1140 : 630)

    private var list: String { BridgeSession.accessListName }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label("WolverineBridge needs a permission", systemImage: "lock.shield")
                        .font(.title2.bold())
                    Text("""
                        WolverineBridge shows your controller to macOS as a virtual game controller. \
                        macOS lets an app create a virtual controller only if the app is allowed in \
                        System Settings > Privacy & Security > \(list). Until you allow it, the \
                        controller does not work.
                        """)
                    if Self.isProtectionOverride { protectionOverrideSteps } else { simpleSteps }
                    Text("""
                        If WolverineBridge is already in the list but the bridge does not start, \
                        select the entry, remove it with the minus button, and add it again. \
                        An entry from another build of the app looks switched on but does not apply.
                        """)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button("Relaunch WolverineBridge", action: relaunch)
                Spacer()
                Button("Close", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Open System Settings", action: openSettings)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(minWidth: 560, minHeight: 320)
    }

    /// Accessibility (before macOS 27) and Device Control and Data Access (27.0-27.2): one switch.
    private var simpleSteps: some View {
        VStack(alignment: .leading, spacing: 10) {
            step(1, "Click Open System Settings.")
            step(2, "In the \(list) list, turn on WolverineBridge. If it is not in the list, click the plus button and choose WolverineBridge.")
            step(3, "WolverineBridge starts the bridge by itself. If it does not, click Relaunch WolverineBridge.")
        }
    }

    /// macOS 27.3+: add the app, choose Override System Protections, confirm every item.
    private var protectionOverrideSteps: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("""
                macOS 27.3 moved this permission to the System & App Protection Override list. \
                macOS describes this list as "Control your entire Mac and all apps" and shows \
                strong warnings when you add an app. The warnings are generic: they list everything \
                the permission would allow. WolverineBridge uses it only to create the virtual \
                controller. Apple's virtual HID device API has no narrower permission. The source \
                code is public on GitHub.
                """)
            Text("Allowing it takes several screens:")
                .font(.headline)
            step(1, "Click Open System Settings. Under System & App Protection Override, click the plus button, then choose WolverineBridge under Recently Requested. If it is not there, click Choose App… and select WolverineBridge in Applications.")
            screenshot("step1")
            step(2, "In \"Choose Apps for WolverineBridge to Control\", click Override System Protections, not Choose Apps.")
            screenshot("step2")
            step(3, "macOS lists what the permission allows. Click OK next to every item. Scroll down to reach all items. An item you confirmed shows Undo instead of OK.")
            screenshot("step3")
            screenshot("step4")
            step(4, "When every item is confirmed, click Allow System & App Protection Override.")
            step(5, "WolverineBridge starts the bridge by itself and closes this window. If it does not, click Relaunch WolverineBridge.")
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n).").bold().monospacedDigit()
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func screenshot(_ name: String) -> some View {
        if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "PermissionGuide"),
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 440)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
                .frame(maxWidth: .infinity)
        }
    }
}
