import AppKit
import ApplicationServices
import Foundation
import os
import ServiceManagement
import SwiftUI
import Synchronization

@main
enum Main {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--cli") || args.contains("--help") || args.contains("-h") {
            let options = CLI.parse(args)
            Task { await CLI.run(options) }
            dispatchMain()
        }
        BridgeApp.main()
    }
}

/// Menu bar app (LSUIElement): bridges on launch, shows status, and offers Release USB, Rumble,
/// Start at login, a settings window (controller list), and a log window. The status item and its menu are AppKit (StatusMenu); the
/// SwiftUI App remains for its lifecycle and main menu (Edit commands such as Copy in the log window).
struct BridgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menu: StatusMenu?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu = StatusMenu(model: BridgeModel())
    }

    /// Opening the app again while it runs puts a lost menu bar icon back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        menu?.recreateStatusItem()
        return false
    }
}

/// Last log lines for the log window, plus os_log (Console.app, subsystem = the app's bundle ID).
/// A line equal to the previous one (such as the core's claim failure every 0.5 s while another
/// reader holds the pad) updates that entry's time and repeat count instead of adding a line.
final class LogBuffer: Sendable {
    static let capacity = 20
    private struct Entry { var time: Date, message: String, count: Int }
    private let entries = Mutex<[Entry]>([])
    private let logger = Logger(subsystem: appBundleID, category: "bridge")

    func append(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        entries.withLock { e in
            if let last = e.indices.last, e[last].message == message {
                e[last].time = .now
                e[last].count += 1
                return
            }
            e.append(Entry(time: .now, message: message, count: 1))
            if e.count > Self.capacity { e.removeFirst(e.count - Self.capacity) }
        }
    }

    var snapshot: [String] {
        entries.withLock { e in
            e.map { "\($0.time.formatted(date: .omitted, time: .standard))  \($0.message)\($0.count > 1 ? " (\($0.count)x)" : "")" }
        }
    }
}

@MainActor @Observable
final class BridgeModel {
    private(set) var stats = GipReader.Stats()
    private(set) var logLines: [String] = []
    private(set) var deviceError: String?
    private(set) var needsAccess = false // PostEvent access missing (BridgeSession.accessListName); see BridgeSession
    private(set) var loginStatus = SMAppService.mainApp.status
    private(set) var released = false
    private(set) var rumble = true

    /// Controller list edited in the settings window; changes reach the reader at once and
    /// apply from its next open attempt.
    let devices = DeviceListStore()

    private let log = LogBuffer()
    private var session: BridgeSession?
    private var stopped = false // set when the session's report pump has ended

    /// Start at login only from an installed copy: `make bridge` deletes and rebuilds build/.
    let installed: Bool = {
        let path = Bundle.main.bundleURL.deletingLastPathComponent().path
        return path == "/Applications" || path == NSHomeDirectory() + "/Applications"
    }()

    init() {
        if Self.anotherInstanceRunning() {
            let alert = NSAlert()
            alert.messageText = "WolverineBridge is already running"
            alert.informativeText = "Only one bridge can claim the controller. Use the running copy's menu bar icon."
            alert.runModal()
            exit(0)
        }
        devices.onChange = { [weak self] list in
            guard let self else { return }
            session?.reader.setDevices(list)
            log.append("controller list: \(list.map(\.id).joined(separator: ", ")) (applies on the next connect)")
        }
        if BridgeSession.hasPostEventAccess || BridgeSession.requestPostEventAccess() {
            startSession()
        } else {
            needsAccess = true
            deviceError = "Allow WolverineBridge in \(BridgeSession.accessListName) settings"
            log.append(BridgeSession.accessError.replacingOccurrences(of: "\n", with: " "))
        }
        Task { [weak self] in
            while let self {
                self.refresh()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Returns false when the virtual device could not be created.
    @discardableResult
    private func startSession() -> Bool {
        let log = log
        guard let session = BridgeSession(options: BridgeOptions(devices: devices.devices), log: { log.append($0) }) else {
            deviceError = "Virtual device unavailable (signature or entitlement)"
            log.append(BridgeSession.deviceError.replacingOccurrences(of: "\n", with: " "))
            logLines = log.snapshot
            return false
        }
        self.session = session
        Task { [weak self] in
            await session.start()
            await session.run()
            self?.stopped = true
        }
        return true
    }

    /// Starts a new copy of the app once this process has exited, then quits. Used when access
    /// was granted while this process runs: the TCC framework caches the denied PostEvent answer
    /// per process, so only a new process sees the grant for certain.
    func relaunch() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                       Bundle.main.bundlePath]
        do {
            try p.run()
        } catch {
            log.append("relaunch failed: \(error.localizedDescription); quit and open the app again")
            return
        }
        NSApplication.shared.terminate(nil)
    }

    private static func anotherInstanceRunning() -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .contains { $0.processIdentifier != me && !$0.isTerminated }
    }

    /// Assigns only changed values: @Observable notifies on every assignment, and each notice
    /// updates the menu and the log window.
    func refresh() {
        // Start the bridge once the user grants PostEvent access. IOHIDCheckAccess keeps
        // returning the cached denial in this process (verified 2026-11-28), so poll
        // AXIsProcessTrusted, which reads the same Accessibility (kTCCServiceAccessibility) entry. If the device still
        // cannot be created, relaunch: a new process gets a fresh answer.
        if needsAccess, AXIsProcessTrusted() {
            needsAccess = false
            deviceError = nil
            log.append("\(BridgeSession.accessListName) access granted")
            if !startSession() {
                log.append("relaunching to apply the \(BridgeSession.accessListName) grant")
                relaunch()
            }
        }
        if let session {
            let s = session.reader.snapshot
            if s != stats { stats = s }
        }
        let lines = log.snapshot
        if lines != logLines { logLines = lines }
        let status = SMAppService.mainApp.status
        if status != loginStatus { loginStatus = status }
    }

    /// The menu bar icon is dimmed while this is false.
    var bridging: Bool { deviceError == nil && !stats.released && stats.ready }

    func note(_ message: String) { log.append(message) }

    var statusText: String {
        if let deviceError { return deviceError }
        if stats.released { return "Released: giptool or another reader can claim the pad" }
        if !stats.connected { return "Waiting for a controller" }
        return stats.ready ? "Connected: handshake complete" : "Connected: handshake \(stats.handshake ?? "starting")"
    }

    func setReleased(_ on: Bool) {
        released = on
        session?.reader.setReleased(on)
    }

    func setRumble(_ on: Bool) {
        rumble = on
        session?.reader.rumbleEnabled = on
        log.append("rumble \(on ? "on" : "off")")
    }

    func setStartAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            log.append("start at login \(on ? "registered" : "unregistered") (\(Bundle.main.bundlePath))")
        } catch {
            log.append("start at login: \(error.localizedDescription)")
        }
        refresh()
    }

    func copyLog() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(log.snapshot.joined(separator: "\n"), forType: .string)
    }

    /// Stops the reader (neutral report, USB released) before quitting; gives up after 3 s.
    func quit() {
        guard let session else { NSApplication.shared.terminate(nil); return }
        session.reader.stop()
        Task {
            for _ in 0..<30 where !stopped { try? await Task.sleep(for: .milliseconds(100)) }
            NSApplication.shared.terminate(nil)
        }
    }
}

/// The status item and its menu. Items are created once and update() changes their titles and
/// states in place. SwiftUI's MenuBarExtra replaced every item on each model change, which blanked
/// labels in an open menu; with in-place updates the open menu stays drawn and live.
@MainActor
final class StatusMenu: NSObject {
    private let model: BridgeModel
    private var statusItem = StatusMenu.makeStatusItem()
    private let menu = NSMenu()
    private let status = NSMenuItem.info()
    private let controller = NSMenuItem.info()
    private let handshake = NSMenuItem.info()
    private let input = NSMenuItem.info()
    private let rumbleStats = NSMenuItem.info()
    private let loginNote = NSMenuItem.info("Start at Login needs the app in Applications")
    private lazy var release = item("Release USB Device", #selector(toggleRelease))
    private lazy var rumble = item("Rumble", #selector(toggleRumble))
    private lazy var login = item("Start at Login", #selector(toggleLogin))
    private lazy var approve = item("Approve in Login Items Settings…", #selector(approveLogin))
    private lazy var access = item("Permission Setup…", #selector(showPermissionGuide))
    private lazy var relaunch = item("Relaunch WolverineBridge", #selector(relaunchApp))
    private var logWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var guideWindow: NSWindow?

    init(model: BridgeModel) {
        self.model = model
        super.init()
        menu.autoenablesItems = false
        for i in [status, controller, access, relaunch, handshake, input, rumbleStats, .separator(), release, rumble, login, loginNote, approve,
                  item("Settings…", #selector(showSettings), key: ","),
                  item("Show Log…", #selector(showLog)), .separator(),
                  item("About WolverineBridge…", #selector(about)),
                  item("Quit WolverineBridge", #selector(quit), key: "q")] {
            menu.addItem(i)
        }
        statusItem.menu = menu
        observe()
        if model.needsAccess {
            showPermissionGuide()
            // Raise it again after the system PostEvent prompt, which can appear on top at launch.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, model.needsAccess, guideWindow?.isVisible == true else { return }
                showPermissionGuide()
            }
        }
    }

    /// The image never changes; update() only dims it and sets the tooltip. The icon was reported to
    /// vanish on disconnect and release, when earlier versions swapped the image (link unverified).
    private static func makeStatusItem() -> NSStatusItem {
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        i.button?.image = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: "WolverineBridge")
        return i
    }

    /// Replaces the status item with a new one that has the same menu.
    func recreateStatusItem() {
        let old = statusItem
        model.note("app reopened: recreating the menu bar icon (visible \(old.isVisible), window \(old.button?.window != nil))")
        old.menu = nil
        NSStatusBar.system.removeStatusItem(old)
        statusItem = Self.makeStatusItem()
        statusItem.menu = menu
        updateIcon()
    }

    private func updateIcon() {
        guard let button = statusItem.button else { return }
        let dimmed = !model.bridging
        if button.appearsDisabled != dimmed { button.appearsDisabled = dimmed }
        let tip = "WolverineBridge: \(model.statusText)"
        if button.toolTip != tip { button.toolTip = tip }
    }

    /// Runs update() now and again after each change of a model property it read.
    private func observe() {
        withObservationTracking { update() } onChange: { [weak self] in
            Task { @MainActor in self?.observe() } // onChange runs before the new value is stored
        }
    }

    private func update() {
        let s = model.stats
        updateIcon()
        status.setTitle(model.statusText)
        controller.setTitle("Controller: \(s.device?.label ?? "-")")
        if controller.isHidden == (s.device != nil) { controller.isHidden = s.device == nil }
        if access.isHidden == model.needsAccess { access.isHidden = !model.needsAccess }
        if relaunch.isHidden == model.needsAccess { relaunch.isHidden = !model.needsAccess }
        if !model.needsAccess, guideWindow?.isVisible == true { guideWindow?.close() }
        handshake.setTitle("Handshake: \(s.handshake ?? "-"), \(s.handshakeRetries) retries")
        input.setTitle("Input: \(s.inputs) pad updates, \(s.reports) reports")
        rumbleStats.setTitle("Rumble: \(s.rumbleSent) sent, \(s.rumbleDropped) dropped, \(s.rumbleFailed) failed")
        let deviceOK = model.deviceError == nil
        release.setState(model.released, enabled: deviceOK)
        rumble.setState(model.rumble, enabled: deviceOK)
        login.setState(model.loginStatus == .enabled || model.loginStatus == .requiresApproval, enabled: model.installed)
        loginNote.isHidden = model.installed
        approve.isHidden = !(model.installed && model.loginStatus == .requiresApproval)
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func toggleRelease() { model.setReleased(!model.released) }
    @objc private func toggleRumble() { model.setRumble(!model.rumble) }
    @objc private func toggleLogin() { model.setStartAtLogin(login.state != .on) }
    @objc private func approveLogin() { SMAppService.openSystemSettingsLoginItems() }
    @objc private func relaunchApp() { model.relaunch() }
    @objc private func about() {
        NSWorkspace.shared.open(URL(string: "https://github.com/kromtom/wolverine-v3pro-macos-bridge")!)
    }
    @objc private func quit() { model.quit() }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(store: model.devices)))
            w.title = "WolverineBridge Settings"
            w.styleMask = [.titled, .closable, .resizable]
            w.setContentSize(NSSize(width: 560, height: 380))
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate() // LSUIElement app: bring the window to the front
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Explains the PostEvent permission; shown at launch while access is missing and closed
    /// by update() once it is granted.
    @objc private func showPermissionGuide() {
        if guideWindow == nil {
            let view = PermissionGuideView(
                openSettings: { NSWorkspace.shared.open(BridgeSession.accessSettingsURL) },
                relaunch: { [weak self] in self?.model.relaunch() },
                close: { [weak self] in self?.guideWindow?.close() })
            let host = NSHostingController(rootView: view)
            host.sizingOptions = [.minSize] // keep the size set below instead of SwiftUI's ideal size
            let w = NSWindow(contentViewController: host)
            w.title = "WolverineBridge Permission"
            w.styleMask = [.titled, .closable, .resizable]
            w.isReleasedWhenClosed = false
            var size = PermissionGuideView.preferredSize
            if let screen = NSScreen.main { size.height = min(size.height, screen.visibleFrame.height - 60) }
            size.height = max(320, size.height / 2) // half of the screen-limited height; 320 = minHeight
            w.setContentSize(size)
            w.center()
            guideWindow = w
        }
        // LSUIElement app launched in the background (and the system PostEvent prompt may take
        // focus at launch): cooperative NSApp.activate() does not bring the window forward.
        NSApp.activate(ignoringOtherApps: true)
        guideWindow?.makeKeyAndOrderFront(nil)
        guideWindow?.orderFrontRegardless()
    }

    @objc private func showLog() {
        if logWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: LogView(model: model)))
            w.title = "WolverineBridge Log"
            w.setContentSize(NSSize(width: 640, height: 360))
            w.isReleasedWhenClosed = false
            w.center()
            logWindow = w
        }
        NSApp.activate() // LSUIElement app: bring the window to the front
        logWindow?.makeKeyAndOrderFront(nil)
    }
}

private extension NSMenuItem {
    /// A disabled (grey) item that shows text, like a SwiftUI Text in a menu.
    static func info(_ title: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    /// Sets the title only when it changed, so an open menu redraws only what changed.
    func setTitle(_ t: String) { if title != t { title = t } }

    func setState(_ on: Bool, enabled: Bool) {
        let st: NSControl.StateValue = on ? .on : .off
        if state != st { state = st }
        if isEnabled != enabled { isEnabled = enabled }
    }
}

/// Live log, newest first. A window instead of a submenu: a submenu closes on each menu rebuild.
struct LogView: View {
    let model: BridgeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                Text(model.logLines.reversed().joined(separator: "\n"))
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            HStack {
                Spacer()
                Button("Copy Log") { model.copyLog() }
            }
        }
        .padding()
        .frame(minWidth: 400, minHeight: 200)
    }
}
