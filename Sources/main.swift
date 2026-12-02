import AppKit
import IOKit.ps
import ServiceManagement

// MARK: - Power control (pmset disablesleep)

enum Power {
    static let sudoersPath = "/etc/sudoers.d/preventsleep"

    /// Reads current SleepDisabled state from `pmset -g`.
    static func isSleepDisabled() -> Bool {
        let out = run("/usr/bin/pmset", ["-g"]).output
        for line in out.split(separator: "\n") where line.contains("SleepDisabled") {
            return line.trimmingCharacters(in: .whitespaces).hasSuffix("1")
        }
        return false
    }

    /// Sets disablesleep via passwordless sudo (rule installed once by `installHelper`).
    @discardableResult
    static func setSleepDisabled(_ on: Bool) -> Bool {
        let r = run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"])
        return r.status == 0
    }

    static var helperInstalled: Bool { FileManager.default.fileExists(atPath: sudoersPath) }

    /// One-time admin prompt: installs a sudoers rule allowing only `pmset -a disablesleep 0|1`.
    static func installHelper() -> Bool {
        let user = NSUserName()
        let rule = "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n"
        let tmp = "/tmp/preventsleep.sudoers.\(getpid())"
        do { try rule.write(toFile: tmp, atomically: true, encoding: .utf8) } catch { return false }
        let shell = "/usr/sbin/visudo -cf \(tmp) && /usr/sbin/chown root:wheel \(tmp) && /bin/chmod 0440 \(tmp) && /bin/mv \(tmp) \(sudoersPath)"
        let script = "do shell script \"\(shell)\" with prompt \"Prevent Sleep needs one-time permission to control lid-close sleep.\" with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        try? FileManager.default.removeItem(atPath: tmp)
        return err == nil && helperInstalled
    }

    static func batteryInfo() -> (percent: Int, onBattery: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  let cap = d[kIOPSCurrentCapacityKey] as? Int,
                  let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let state = d[kIOPSPowerSourceStateKey] as? String
            return (cap * 100 / max, state == kIOPSBatteryPowerValue)
        }
        return nil
    }

    private static func run(_ path: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var active = false
    private var expiry: Date?
    private var tick: Timer?
    private let defaults = UserDefaults.standard

    private var lowBatteryCutoff: Int {
        get { defaults.object(forKey: "lowBatteryCutoff") as? Int ?? 20 }
        set { defaults.set(newValue, forKey: "lowBatteryCutoff") }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        active = Power.isSleepDisabled()
        updateIcon()
        tick = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.periodicCheck() }
    }

    func applicationWillTerminate(_ note: Notification) {
        if active { Power.setSleepDisabled(false) }   // never leave the Mac unable to sleep
    }

    // Left click toggles, right/option click opens menu.
    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        let ev = NSApp.currentEvent
        if ev?.type == .rightMouseUp || ev?.modifierFlags.contains(.option) == true || ev?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            toggle()
        }
    }

    private func showMenu() {
        let menu = buildMenu()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func buildMenu() -> NSMenu {
        let m = NSMenu()
        let status = NSMenuItem(title: active ? statusText() : "Sleep is normal", action: nil, keyEquivalent: "")
        status.isEnabled = false
        m.addItem(status)
        m.addItem(.separator())

        let t = NSMenuItem(title: active ? "Allow Sleep" : "Prevent Sleep (lid closed)", action: #selector(toggle), keyEquivalent: "")
        t.target = self
        m.addItem(t)

        let dur = NSMenuItem(title: "Prevent Sleep For…", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (label, mins) in [("15 minutes", 15), ("30 minutes", 30), ("1 hour", 60), ("2 hours", 120), ("4 hours", 240), ("8 hours", 480)] {
            let i = NSMenuItem(title: label, action: #selector(startTimed(_:)), keyEquivalent: "")
            i.target = self
            i.tag = mins
            sub.addItem(i)
        }
        dur.submenu = sub
        m.addItem(dur)
        m.addItem(.separator())

        let batt = NSMenuItem(title: "Auto-off at Low Battery", action: nil, keyEquivalent: "")
        let bsub = NSMenu()
        for pct in [0, 10, 20, 30, 50] {
            let i = NSMenuItem(title: pct == 0 ? "Never" : "\(pct)%", action: #selector(setCutoff(_:)), keyEquivalent: "")
            i.target = self
            i.tag = pct
            i.state = pct == lowBatteryCutoff ? .on : .off
            bsub.addItem(i)
        }
        batt.submenu = bsub
        m.addItem(batt)

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(login)

        m.addItem(.separator())
        let tip = NSMenuItem(title: "Tip: left-click the icon to toggle", action: nil, keyEquivalent: "")
        tip.isEnabled = false
        m.addItem(tip)
        let q = NSMenuItem(title: "Quit (restores normal sleep)", action: #selector(quit), keyEquivalent: "q")
        q.target = self
        m.addItem(q)
        return m
    }

    private func statusText() -> String {
        guard let e = expiry else { return "Awake with lid closed — until turned off" }
        let f = DateFormatter(); f.timeStyle = .short
        return "Awake with lid closed — until \(f.string(from: e))"
    }

    @objc private func toggle() { setActive(!active, until: nil) }

    @objc private func startTimed(_ sender: NSMenuItem) {
        setActive(true, until: Date().addingTimeInterval(TimeInterval(sender.tag * 60)))
    }

    @objc private func setCutoff(_ sender: NSMenuItem) { lowBatteryCutoff = sender.tag }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { alert("Couldn't change login item", error.localizedDescription) }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func setActive(_ on: Bool, until: Date?) {
        if on && !Power.helperInstalled {
            guard Power.installHelper() else { alert("Permission not granted", "Prevent Sleep needs administrator permission once to change lid-close sleep."); return }
        }
        if !Power.setSleepDisabled(on) {
            // Rule may be stale (e.g. username changed) — try reinstalling once.
            guard Power.installHelper(), Power.setSleepDisabled(on) else {
                alert("Couldn't change sleep setting", "pmset failed. Try quitting and reopening the app.")
                active = Power.isSleepDisabled(); updateIcon(); return
            }
        }
        active = Power.isSleepDisabled()
        expiry = active ? until : nil
        updateIcon()
    }

    private func periodicCheck() {
        if active, let e = expiry, Date() >= e { setActive(false, until: nil); return }
        if active, lowBatteryCutoff > 0, let b = Power.batteryInfo(), b.onBattery, b.percent <= lowBatteryCutoff {
            setActive(false, until: nil)
            notify("Battery at \(b.percent)% — normal sleep restored.")
            return
        }
        let real = Power.isSleepDisabled()   // stay in sync if changed from Terminal
        if real != active { active = real; if !real { expiry = nil }; updateIcon() }
    }

    private func updateIcon() {
        let name = active ? "cup.and.heat.waves.fill" : "moon.zzz"
        let img = NSImage(systemSymbolName: name, accessibilityDescription: active ? "Preventing sleep" : "Sleep normal")
        img?.isTemplate = true
        statusItem.button?.image = img
        statusItem.button?.toolTip = active ? statusText() : "Sleep is normal — click to keep awake with lid closed"
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.runModal()
    }

    private func notify(_ text: String) {
        statusItem.button?.toolTip = text
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
