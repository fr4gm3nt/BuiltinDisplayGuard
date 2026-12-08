import AppKit
import CoreGraphics
import Darwin
import Foundation
import os

private let appVersion = "1.1.0"

private let osLogger = Logger(subsystem: "io.displayguard.BuiltinDisplayGuard", category: "display")

// MARK: - Timing (seconds)

private enum Timing {
    /// Delay after system / screen wake before touching display configuration.
    static let afterWake: TimeInterval = 4.0
    /// Debounce after a display reconfiguration callback.
    static let afterReconfig: TimeInterval = 2.5
    /// Re-check interval while the display list is still changing.
    static let stabilityRecheck: TimeInterval = 1.5
    /// Max number of stability re-checks before giving up for this event.
    static let maxStabilityAttempts = 6
    /// Minimum gap between two configuration changes made by this app.
    static let changeCooldown: TimeInterval = 5.0
}

enum ReconcileResult {
    case done
    case deferred(TimeInterval)
}

// MARK: - Localization (EN / PL)

private enum L10n {
    static let isPolish: Bool = {
        if let env = ProcessInfo.processInfo.environment["DISPLAY_GUARD_LANG"]?.lowercased() {
            if env.hasPrefix("pl") { return true }
            if env.hasPrefix("en") { return false }
        }
        return Locale.preferredLanguages.first?.lowercased().hasPrefix("pl") == true
    }()

    static var modeAuto: String {
        isPolish ? "Tryb automatyczny (wyłącz przy ≥1 zewn.)" : "Automatic mode (disable when ≥1 external)"
    }

    static var modeForceOn: String {
        isPolish ? "Wymuś: Włącz ekran wbudowany" : "Force: Built-in display ON"
    }

    static var modeForceOff: String {
        isPolish ? "Wymuś: Wyłącz ekran wbudowany" : "Force: Built-in display OFF"
    }

    static var builtinNotDetected: String {
        isPolish ? "Ekran wbudowany: Nie wykryto" : "Built-in display: Not detected"
    }

    static func builtinStatus(online: Bool) -> String {
        if isPolish {
            return online ? "Ekran wbudowany: Włączony" : "Ekran wbudowany: Wyłączony"
        }
        return online ? "Built-in display: Enabled" : "Built-in display: Disabled"
    }

    static func externalCount(_ count: Int, names: [String]) -> String {
        if names.isEmpty {
            return isPolish ? "Monitory zewnętrzne: 0" : "External displays: 0"
        }
        let joined = names.joined(separator: ", ")
        return isPolish ? "Monitory zewnętrzne: \(count) (\(joined))" : "External displays: \(count) (\(joined))"
    }

    static var restoreAndQuit: String {
        isPolish ? "Przywróć ekran wbudowany i zakończ" : "Restore built-in display and quit"
    }

    static var quit: String {
        isPolish ? "Zakończ" : "Quit"
    }

    static func cliBuiltinLine(id: CGDirectDisplayID?, online: Bool) -> String {
        guard let id = id else {
            return isPolish ? "Ekran wbudowany: nie wykryto" : "Built-in display: not detected"
        }
        if isPolish {
            return "Ekran wbudowany: ID=\(id), online=\(online ? 1 : 0) (\(online ? "WŁĄCZONY" : "WYŁĄCZONY"))"
        }
        return "Built-in display: ID=\(id), online=\(online ? 1 : 0) (\(online ? "ON" : "OFF"))"
    }

    static func cliModeLine(_ mode: OperatingMode) -> String {
        isPolish
            ? "Tryb pracy: \(mode.rawValue) — \(mode.localizedTitle)"
            : "Mode: \(mode.rawValue) — \(mode.localizedTitle)"
    }

    static func cliExternalHeader(_ count: Int) -> String {
        isPolish ? "Monitory zewnętrzne online: \(count)" : "Online external displays: \(count)"
    }

    static func displayFallbackName(_ id: CGDirectDisplayID) -> String {
        isPolish ? "Monitor #\(id)" : "Display #\(id)"
    }

    static var helpText: String {
        if isPolish {
            return """
            Użycie: BuiltinDisplayGuard [opcja]
              (brak opcji)     Uruchamia aplikację paska menu + monitorowanie w tle
              --status         Pokazuje stan ekranu wbudowanego i monitorów zewnętrznych
              --on             Włącza ekran wbudowany (tryb forceOn)
              --off            Wyłącza ekran wbudowany (tryb forceOff, jeśli ≥1 zewn.)
              --auto           Ustawia tryb automatyczny i stosuje go natychmiast
              --version, -v    Wyświetla wersję programu
            """
        }
        return """
        Usage: BuiltinDisplayGuard [option]
          (no option)      Starts the menu bar app and background display monitor
          --status         Prints built-in and external display status
          --on             Enables the built-in display (forceOn mode)
          --off            Disables the built-in display (forceOff mode, if ≥1 external)
          --auto           Switches to automatic mode and applies immediately
          --version, -v    Prints version information
        """
    }

    static func unknownOption(_ arg: String) -> String {
        isPolish ? "Nieznana opcja: \(arg)\n" : "Unknown option: \(arg)\n"
    }
}

// MARK: - Private SkyLight & CoreDisplay Bindings

private typealias SLSGetDisplayListFunc = @convention(c) (
    UInt32,
    UnsafeMutablePointer<CGDirectDisplayID>?,
    UnsafeMutablePointer<UInt32>?
) -> CGError

private typealias SLSConfigureDisplayEnabledFunc = @convention(c) (
    CGDisplayConfigRef?,
    CGDirectDisplayID,
    Bool
) -> CGError

private typealias CoreDisplayCreateInfoDictFunc = @convention(c) (
    CGDirectDisplayID
) -> Unmanaged<CFDictionary>?

private final class PrivateDisplayAPIs {
    static let shared = PrivateDisplayAPIs()

    let slsGetDisplayList: SLSGetDisplayListFunc?
    let slsConfigureDisplayEnabled: SLSConfigureDisplayEnabledFunc?
    let coreDisplayCreateInfoDictionary: CoreDisplayCreateInfoDictFunc?

    private init() {
        let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        if let handle = skyLight {
            if let sym = dlsym(handle, "SLSGetDisplayList") {
                slsGetDisplayList = unsafeBitCast(sym, to: SLSGetDisplayListFunc.self)
            } else {
                slsGetDisplayList = nil
            }

            if let sym = dlsym(handle, "SLSConfigureDisplayEnabled") ?? dlsym(handle, "CGSConfigureDisplayEnabled") {
                slsConfigureDisplayEnabled = unsafeBitCast(sym, to: SLSConfigureDisplayEnabledFunc.self)
            } else {
                slsConfigureDisplayEnabled = nil
            }
        } else {
            slsGetDisplayList = nil
            slsConfigureDisplayEnabled = nil
        }

        let coreDisplay = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY)
        if let handle = coreDisplay, let sym = dlsym(handle, "CoreDisplay_DisplayCreateInfoDictionary") {
            coreDisplayCreateInfoDictionary = unsafeBitCast(sym, to: CoreDisplayCreateInfoDictFunc.self)
        } else {
            coreDisplayCreateInfoDictionary = nil
        }
    }
}

// MARK: - Operating Mode

enum OperatingMode: String {
    case auto
    case forceOn
    case forceOff

    private static let defaultsKey = "operatingMode"
    static let bundleDomain = "io.displayguard.BuiltinDisplayGuard"
    static let modeChangedNotification = Notification.Name("io.displayguard.BuiltinDisplayGuard.modeChanged")

    static func load() -> OperatingMode {
        CFPreferencesAppSynchronize(bundleDomain as CFString)
        if let raw = CFPreferencesCopyAppValue(defaultsKey as CFString, bundleDomain as CFString) as? String,
           let mode = OperatingMode(rawValue: raw) {
            return mode
        }
        return .auto
    }

    func save() {
        CFPreferencesSetAppValue(Self.defaultsKey as CFString, rawValue as CFString, Self.bundleDomain as CFString)
        CFPreferencesAppSynchronize(Self.bundleDomain as CFString)
    }

    var localizedTitle: String {
        switch self {
        case .auto: return L10n.modeAuto
        case .forceOn: return L10n.modeForceOn
        case .forceOff: return L10n.modeForceOff
        }
    }
}

// MARK: - Display Controller

final class DisplayController {
    static let shared = DisplayController()

    private let apis = PrivateDisplayAPIs.shared
    private let lastBuiltinKey = "lastKnownBuiltinDisplayID"
    private var isReconciling = false
    private var lastConfigurationChange: Date?
    private var cachedBuiltinID: CGDirectDisplayID?

    /// Set by the app delegate between screensDidSleep and screensDidWake.
    var screensAsleep = false

    private init() {}

    func log(_ message: String) {
        osLogger.notice("\(message, privacy: .public)")
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let ts = formatter.string(from: Date())
        let line = "[\(ts)] \(message)\n"
        if let data = line.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }

    func allDisplayIDs() -> [CGDirectDisplayID] {
        let maxDisplays: UInt32 = 32
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(maxDisplays))
        var count: UInt32 = 0

        if let fn = apis.slsGetDisplayList {
            let err = fn(maxDisplays, &ids, &count)
            if err == .success, count > 0 {
                return deduplicated(Array(ids.prefix(Int(count))))
            }
        }

        let err = CGGetOnlineDisplayList(maxDisplays, &ids, &count)
        if err == .success, count > 0 {
            return deduplicated(Array(ids.prefix(Int(count))))
        }
        return []
    }

    private func deduplicated(_ list: [CGDirectDisplayID]) -> [CGDirectDisplayID] {
        var seen = Set<CGDirectDisplayID>()
        var result: [CGDirectDisplayID] = []
        for item in list where item != 0 && !seen.contains(item) {
            seen.insert(item)
            result.append(item)
        }
        return result
    }

    func infoDictionary(for id: CGDirectDisplayID) -> [String: Any]? {
        guard let fn = apis.coreDisplayCreateInfoDictionary,
              let unmanaged = fn(id) else {
            return nil
        }
        return unmanaged.takeRetainedValue() as? [String: Any]
    }

    func isBuiltin(_ id: CGDirectDisplayID) -> Bool {
        if CGDisplayIsBuiltin(id) != 0 {
            return true
        }
        if CGDisplayVendorNumber(id) == 0x0610 {
            return true
        }
        if let dict = infoDictionary(for: id) {
            if let transport = dict["kDisplayTransportType"] as? Int, transport == 0 {
                return true
            }
            if let location = dict["IODisplayLocation"] as? String, location.contains("/disp0@") {
                return true
            }
        }
        return false
    }

    func findBuiltinDisplayID() -> CGDirectDisplayID? {
        let ids = allDisplayIDs()
        for id in ids where isBuiltin(id) {
            if cachedBuiltinID != id {
                cachedBuiltinID = id
                CFPreferencesSetAppValue(lastBuiltinKey as CFString, NSNumber(value: id), OperatingMode.bundleDomain as CFString)
                CFPreferencesAppSynchronize(OperatingMode.bundleDomain as CFString)
            }
            return id
        }

        CFPreferencesAppSynchronize(OperatingMode.bundleDomain as CFString)
        if let saved = CFPreferencesCopyAppValue(lastBuiltinKey as CFString, OperatingMode.bundleDomain as CFString) as? NSNumber {
            let savedID = CGDirectDisplayID(saved.uint32Value)
            if savedID > 0 && ids.contains(savedID) {
                return savedID
            }
        }
        return nil
    }

    func isBuiltinOnline() -> Bool {
        guard let builtinID = findBuiltinDisplayID() else {
            return false
        }
        return CGDisplayIsOnline(builtinID) != 0
    }

    func onlineExternalDisplays() -> [CGDirectDisplayID] {
        let builtinID = findBuiltinDisplayID()
        return allDisplayIDs().filter { id in
            if let b = builtinID, id == b { return false }
            if isBuiltin(id) { return false }
            guard CGDisplayIsOnline(id) != 0 else { return false }
            guard CGDisplayIsAsleep(id) == 0 else { return false }
            guard CGDisplayVendorNumber(id) != 0 else { return false }
            guard CGDisplayPixelsWide(id) > 1 && CGDisplayPixelsHigh(id) > 1 else { return false }
            return true
        }
    }

    /// Stable fingerprint of the current display topology (IDs + online/asleep state).
    func topologySnapshot() -> String {
        allDisplayIDs().sorted().map { id in
            "\(id):\(CGDisplayIsOnline(id)):\(CGDisplayIsAsleep(id)):\(CGDisplayPixelsWide(id))x\(CGDisplayPixelsHigh(id))"
        }.joined(separator: ",")
    }

    /// True while the display system is in a transitional state where changing
    /// the configuration risks racing with WindowServer (sleep, wake, reprobing).
    func displaySystemIsTransitioning() -> Bool {
        if screensAsleep { return true }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return true }
        let ids = allDisplayIDs()
        let builtin = findBuiltinDisplayID()
        for id in ids where id != builtin && CGDisplayIsOnline(id) != 0 {
            if CGDisplayIsAsleep(id) != 0 { return true }
        }
        return false
    }

    func displayName(for id: CGDirectDisplayID) -> String {
        if let dict = infoDictionary(for: id),
           let names = dict["DisplayProductName"] as? [String: String] {
            if L10n.isPolish, let pl = names["pl_PL"], !pl.isEmpty { return pl }
            if let en = names["en_US"], !en.isEmpty { return en }
            if let first = names.values.first(where: { !$0.isEmpty }) { return first }
        }
        return L10n.displayFallbackName(id)
    }

    /// Seconds left until another configuration change is allowed (0 = allowed now).
    func remainingCooldown() -> TimeInterval {
        guard let last = lastConfigurationChange else { return 0 }
        return max(0, Timing.changeCooldown - Date().timeIntervalSince(last))
    }

    @discardableResult
    func setBuiltinEnabled(_ enabled: Bool) -> Bool {
        guard let builtinID = findBuiltinDisplayID() else {
            log("Could not locate built-in display ID.")
            return false
        }
        guard let configureFn = apis.slsConfigureDisplayEnabled else {
            log("SLSConfigureDisplayEnabled symbol unavailable.")
            return false
        }

        if !enabled && onlineExternalDisplays().isEmpty {
            log("Refusing to disable built-in display: no active external displays.")
            return false
        }

        var config: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&config)
        guard beginErr == .success, let cfg = config else {
            log("CGBeginDisplayConfiguration failed: \(beginErr.rawValue)")
            return false
        }

        let cfgErr = configureFn(cfg, builtinID, enabled)
        guard cfgErr == .success else {
            log("SLSConfigureDisplayEnabled(\(builtinID), \(enabled)) failed: \(cfgErr.rawValue)")
            CGCancelDisplayConfiguration(cfg)
            return false
        }

        let completeErr = CGCompleteDisplayConfiguration(cfg, .forSession)
        lastConfigurationChange = Date()
        if completeErr != .success {
            log("CGCompleteDisplayConfiguration failed: \(completeErr.rawValue)")
            return false
        }

        log("Built-in display \(builtinID) set enabled=\(enabled) (forSession).")
        return true
    }

    /// Applies the current mode. Automatic triggers (wake, reconfiguration) pass
    /// `userInitiated: false` and are deferred while the display system is
    /// transitioning or a previous change is still settling.
    @discardableResult
    func reconcileDisplays(reason: String, userInitiated: Bool = true) -> ReconcileResult {
        guard !isReconciling else { return .done }
        isReconciling = true
        defer { isReconciling = false }

        if !userInitiated {
            if displaySystemIsTransitioning() {
                log("[\(reason)] Display system is asleep/transitioning; deferring.")
                return .deferred(Timing.stabilityRecheck)
            }
        }

        guard findBuiltinDisplayID() != nil else {
            log("[\(reason)] Built-in display ID not found; skipping reconcile.")
            return .done
        }

        let mode = OperatingMode.load()
        let externalCount = onlineExternalDisplays().count
        let currentlyOnline = isBuiltinOnline()

        let desiredEnabled: Bool
        switch mode {
        case .auto:
            desiredEnabled = (externalCount == 0)
        case .forceOn:
            desiredEnabled = true
        case .forceOff:
            if externalCount == 0 {
                log("[\(reason)] Safety override: 0 external displays in forceOff mode -> enabling built-in display.")
                desiredEnabled = true
            } else {
                desiredEnabled = false
            }
        }

        guard desiredEnabled != currentlyOnline else { return .done }

        if !userInitiated {
            let cooldown = remainingCooldown()
            if cooldown > 0 {
                log("[\(reason)] Previous change still settling; deferring \(String(format: "%.1f", cooldown))s.")
                return .deferred(cooldown + 0.5)
            }
        }

        log("[\(reason)] mode=\(mode.rawValue), external=\(externalCount), builtinOnline=\(currentlyOnline) -> setting enabled=\(desiredEnabled)")
        _ = setBuiltinEnabled(desiredEnabled)
        return .done
    }

    func printStatus() {
        let mode = OperatingMode.load()
        let builtinID = findBuiltinDisplayID()
        let builtinOnline = isBuiltinOnline()
        let externals = onlineExternalDisplays()

        print(L10n.cliBuiltinLine(id: builtinID, online: builtinOnline))
        print(L10n.cliModeLine(mode))
        print(L10n.cliExternalHeader(externals.count))
        for id in externals {
            let w = CGDisplayPixelsWide(id)
            let h = CGDisplayPixelsHigh(id)
            print("  - ID=\(id): \(displayName(for: id)) (\(w)x\(h))")
        }
    }
}

// MARK: - Menu Bar Application Delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var pendingReconcileWorkItem: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        statusItem.menu = menu

        registerDisplayCallback()
        registerWorkspaceObservers()
        registerDistributedModeObserver()

        DisplayController.shared.log("BuiltinDisplayGuard \(appVersion) started (mode=\(OperatingMode.load().rawValue)).")
        rebuildMenu()
        scheduleReconcile(delay: 1.0, reason: "launch")
    }

    func applicationWillTerminate(_ notification: Notification) {
        CGDisplayRemoveReconfigurationCallback(displayReconfigurationCallback, Unmanaged.passUnretained(self).toOpaque())
    }

    private func registerDisplayCallback() {
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback(displayReconfigurationCallback, ptr)
    }

    private func registerWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(handleSleep(_:)), name: NSWorkspace.willSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleSleep(_:)), name: NSWorkspace.screensDidSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleWake(_:)), name: NSWorkspace.screensDidWakeNotification, object: nil)
    }

    private func registerDistributedModeObserver() {
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleExternalModeChange(_:)),
            name: OperatingMode.modeChangedNotification,
            object: nil
        )
    }

    @objc private func handleExternalModeChange(_ notification: Notification) {
        // The CLI already applied the change itself; only refresh the menu here.
        rebuildMenu()
    }

    @objc private func handleSleep(_ notification: Notification) {
        DisplayController.shared.screensAsleep = true
        pendingReconcileWorkItem?.cancel()
        pendingReconcileWorkItem = nil
        DisplayController.shared.log("[\(notification.name.rawValue)] Screens going to sleep; reconciliation paused.")
    }

    @objc private func handleWake(_ notification: Notification) {
        DisplayController.shared.screensAsleep = false
        scheduleReconcile(delay: Timing.afterWake, reason: "wake")
    }

    fileprivate func handleDisplayReconfiguration(flags: CGDisplayChangeSummaryFlags) {
        if flags.contains(.beginConfigurationFlag) {
            return
        }
        // Never react while screens are asleep; the wake handler will reconcile.
        if DisplayController.shared.screensAsleep {
            return
        }
        scheduleReconcile(delay: Timing.afterReconfig, reason: "display-reconfig")
    }

    /// Debounced, automatic reconciliation. Waits until the display topology is
    /// unchanged between two checks before touching the configuration.
    private func scheduleReconcile(delay: TimeInterval, reason: String, attempt: Int = 0, previousSnapshot: String? = nil) {
        pendingReconcileWorkItem?.cancel()
        let snapshotAtSchedule = previousSnapshot ?? DisplayController.shared.topologySnapshot()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let controller = DisplayController.shared
            let current = controller.topologySnapshot()

            if current != snapshotAtSchedule {
                if attempt < Timing.maxStabilityAttempts {
                    self.scheduleReconcile(delay: Timing.stabilityRecheck, reason: reason, attempt: attempt + 1, previousSnapshot: current)
                } else {
                    controller.log("[\(reason)] Display topology did not stabilize; skipping this event.")
                }
                return
            }

            switch controller.reconcileDisplays(reason: reason, userInitiated: false) {
            case .done:
                self.rebuildMenu()
            case .deferred(let wait):
                if attempt < Timing.maxStabilityAttempts {
                    self.scheduleReconcile(delay: wait, reason: reason, attempt: attempt + 1)
                } else {
                    controller.log("[\(reason)] Gave up after \(attempt + 1) attempts.")
                }
            }
        }
        pendingReconcileWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func updateStatusIcon(builtinOnline: Bool) {
        guard let button = statusItem.button else { return }
        let symbolName = builtinOnline ? "laptopcomputer" : "laptopcomputer.slash"
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "BuiltinDisplayGuard")
            ?? NSImage(systemSymbolName: "display", accessibilityDescription: "BuiltinDisplayGuard") {
            image.isTemplate = true
            button.image = image
            button.title = ""
        } else {
            button.image = nil
            button.title = "🖥"
        }
    }

    func rebuildMenu() {
        let controller = DisplayController.shared
        let builtinID = controller.findBuiltinDisplayID()
        let builtinOnline = controller.isBuiltinOnline()
        let externals = controller.onlineExternalDisplays()
        let mode = OperatingMode.load()

        updateStatusIcon(builtinOnline: builtinOnline)
        menu.removeAllItems()

        let builtinStatusText = (builtinID == nil) ? L10n.builtinNotDetected : L10n.builtinStatus(online: builtinOnline)
        let header1 = NSMenuItem(title: builtinStatusText, action: nil, keyEquivalent: "")
        header1.isEnabled = false
        menu.addItem(header1)

        let extNames = externals.map { controller.displayName(for: $0) }
        let header2 = NSMenuItem(title: L10n.externalCount(externals.count, names: extNames), action: nil, keyEquivalent: "")
        header2.isEnabled = false
        menu.addItem(header2)

        menu.addItem(.separator())

        let autoItem = NSMenuItem(
            title: OperatingMode.auto.localizedTitle,
            action: #selector(selectAutoMode),
            keyEquivalent: ""
        )
        autoItem.target = self
        autoItem.state = (mode == .auto) ? .on : .off
        menu.addItem(autoItem)

        let forceOnItem = NSMenuItem(
            title: OperatingMode.forceOn.localizedTitle,
            action: #selector(selectForceOnMode),
            keyEquivalent: ""
        )
        forceOnItem.target = self
        forceOnItem.state = (mode == .forceOn) ? .on : .off
        menu.addItem(forceOnItem)

        let forceOffItem = NSMenuItem(
            title: OperatingMode.forceOff.localizedTitle,
            action: #selector(selectForceOffMode),
            keyEquivalent: ""
        )
        forceOffItem.target = self
        forceOffItem.state = (mode == .forceOff) ? .on : .off
        forceOffItem.isEnabled = !externals.isEmpty
        menu.addItem(forceOffItem)

        menu.addItem(.separator())

        let restoreQuitItem = NSMenuItem(
            title: L10n.restoreAndQuit,
            action: #selector(restoreAndQuit),
            keyEquivalent: ""
        )
        restoreQuitItem.target = self
        menu.addItem(restoreQuitItem)

        let quitItem = NSMenuItem(
            title: L10n.quit,
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func selectAutoMode() {
        OperatingMode.auto.save()
        DisplayController.shared.reconcileDisplays(reason: "menu-auto")
        rebuildMenu()
    }

    @objc private func selectForceOnMode() {
        OperatingMode.forceOn.save()
        DisplayController.shared.reconcileDisplays(reason: "menu-forceOn")
        rebuildMenu()
    }

    @objc private func selectForceOffMode() {
        OperatingMode.forceOff.save()
        DisplayController.shared.reconcileDisplays(reason: "menu-forceOff")
        rebuildMenu()
    }

    @objc private func restoreAndQuit() {
        OperatingMode.forceOn.save()
        _ = DisplayController.shared.setBuiltinEnabled(true)
        NSApplication.shared.terminate(nil)
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

private func displayReconfigurationCallback(
    display: CGDirectDisplayID,
    flags: CGDisplayChangeSummaryFlags,
    userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo = userInfo else { return }
    let delegate = Unmanaged<AppDelegate>.fromOpaque(userInfo).takeUnretainedValue()
    delegate.handleDisplayReconfiguration(flags: flags)
}

// MARK: - CLI Entry Point

private func handleCLI(arguments: [String]) -> Int32? {
    guard arguments.count > 1 else { return nil }
    let controller = DisplayController.shared
    let arg = arguments[1]

    switch arg {
    case "--status":
        controller.printStatus()
        return 0
    case "--on":
        OperatingMode.forceOn.save()
        let ok = controller.setBuiltinEnabled(true)
        DistributedNotificationCenter.default().post(name: OperatingMode.modeChangedNotification, object: nil)
        controller.printStatus()
        return ok ? 0 : 1
    case "--off":
        OperatingMode.forceOff.save()
        let ok = controller.setBuiltinEnabled(false)
        DistributedNotificationCenter.default().post(name: OperatingMode.modeChangedNotification, object: nil)
        controller.printStatus()
        return ok ? 0 : 1
    case "--auto", "--apply-auto":
        OperatingMode.auto.save()
        controller.reconcileDisplays(reason: "cli-auto")
        DistributedNotificationCenter.default().post(name: OperatingMode.modeChangedNotification, object: nil)
        controller.printStatus()
        return 0
    case "--version", "-v":
        print("BuiltinDisplayGuard \(appVersion)")
        return 0
    case "--help", "-h":
        print(L10n.helpText)
        return 0
    default:
        FileHandle.standardError.write(L10n.unknownOption(arg).data(using: .utf8)!)
        return 2
    }
}

if let exitCode = handleCLI(arguments: CommandLine.arguments) {
    exit(exitCode)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
