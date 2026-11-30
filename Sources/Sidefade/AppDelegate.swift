import AppKit
import SidefadeCore
import ServiceManagement
import Sparkle

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let controller: DisplaySwitchController
    private let brightnessSync: BrightnessSyncController
    private let displayPreferences = DisplayPreferences()
    private var statusItem: NSStatusItem!
    private var hotKeys: HotKeys!
    private var timer: Timer?
    private var brightnessTimer: Timer?
    private var brightnessStatusItem: NSMenuItem?
    private var sleeping = false
    private var brightnessError: String?
    private var observers: [NSObjectProtocol] = []
    private var performing = false
    private var lastError: String?
    private var loginItemBusy = false
    private var updaterController: SPUStandardUpdaterController?
    private let smokeTest: Bool
    private var brightnessEnabled: Bool {
        UserDefaults.standard.object(forKey: "brightnessSyncEnabled") as? Bool ?? true
    }

    init(controller: DisplaySwitchController, brightnessSync: BrightnessSyncController, smokeTest: Bool = false) {
        self.controller = controller
        self.brightnessSync = brightnessSync
        self.smokeTest = smokeTest
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if LaunchAtLogin.isAppBundle {
            updaterController = SPUStandardUpdaterController(
                startingUpdater: !smokeTest, updaterDelegate: nil, userDriverDelegate: nil
            )
        }
        hotKeys = HotKeys()
        hotKeys.onPress = { [weak self] id in
            if id == 1 { self?.toggle() } else { self?.restore() }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.brightnessSync.resetTracking()
                self?.checkSafety()
                self?.updateBrightness()
            }
        })
        for notification in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: notification, object: nil, queue: .main
            ) { [weak self] event in
                Task { @MainActor in
                    self?.sleeping = event.name == NSWorkspace.willSleepNotification
                    self?.restore(showErrors: false)
                    self?.updateBrightness()
                }
            })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkSafety() }
        }
        if !smokeTest {
            displayPreferences.migrateSharedTarget()
            let poll = Timer(timeInterval: BrightnessSyncController.pollingInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.updateBrightness() }
            }
            brightnessTimer = poll
            RunLoop.main.add(poll, forMode: .common)
            updateBrightness()
        }
        refreshMenu()
        // Reopening after an abnormal exit always tries to bring the display back.
        if controller.recovery != nil { restore() }
        if smokeTest {
            // Exercise AppKit startup and a main-actor callback without changing a display.
            Task { @MainActor in
                print("Menu bar ready")
                for item in statusItem.menu?.items ?? [] where !item.isSeparatorItem {
                    print("\(item.isEnabled ? "enabled" : "disabled"): \(item.title)")
                    if item.title == "Shortcut Display" || item.title == "Brightness Sync Displays" {
                        for choice in item.submenu?.items ?? [] where !choice.isSeparatorItem {
                            print("  \(choice.state == .on ? "selected" : "unselected"): \(choice.title)")
                        }
                    }
                }
                print("About dialog title: \(aboutTitle)")
                NSApp.terminate(nil)
            }
        }
    }

    func menuWillOpen(_ menu: NSMenu) { refreshMenu() }

    private func item(_ title: String, action: Selector? = nil, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func refreshMenu() {
        let isOff = controller.recovery != nil
        statusItem.button?.image = NSImage(systemSymbolName: isOff ? "display.trianglebadge.exclamationmark" : "display", accessibilityDescription: "Sidefade")
            ?? NSImage(systemSymbolName: "display", accessibilityDescription: "Sidefade")
        statusItem.button?.image?.isTemplate = true
        statusItem.button?.toolTip = isOff ? "Sidefade · Display off · ⌃⌘B to restore" : "Sidefade · ⌃⌘B to toggle the shortcut display"
        let menu = statusItem.menu ?? NSMenu()
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.delegate = self
        let heading = item("SIDEFADE")
        heading.isEnabled = false
        menu.addItem(heading)

        let displays: [Display]
        do { displays = try controller.driver.activeDisplays() }
        catch { displays = []; lastError = error.localizedDescription }
        let shortcutUUID = displayPreferences.shortcutDisplayUUID
        let target = DisplayPolicy.target(in: displays, preferredUUID: shortcutUUID)
        let description = controller.recovery.map { "\($0.target.name) · Off" }
            ?? target?.label ?? "Choose a shortcut display below"
        let subtitle = item(description)
        subtitle.isEnabled = false
        menu.addItem(subtitle)
        menu.addItem(.separator())

        let toggle = item(performing ? "Switching Display…" : (isOff ? "Turn Display On" : "Turn Display Off"), action: #selector(toggleAction), key: "b")
        toggle.keyEquivalentModifierMask = [.command, .control]
        let canTurnOff = target.map { (try? DisplayPolicy.validate($0, among: displays)) != nil } ?? false
        toggle.isEnabled = !performing && (isOff || (controller.driver.isSupported && canTurnOff))
        menu.addItem(toggle)
        let restore = item("Restore Display", action: #selector(restoreAction), key: "r")
        restore.keyEquivalentModifierMask = [.command, .control]
        restore.isEnabled = isOff && !performing
        menu.addItem(restore)

        let targets = item("Shortcut Display")
        let choices = NSMenu()
        choices.autoenablesItems = false
        let automatic = item("Automatic (One Non-Primary External Display)", action: #selector(selectAutomatic))
        automatic.state = shortcutUUID == nil ? .on : .off
        automatic.isEnabled = !isOff && !performing
        choices.addItem(automatic)
        choices.addItem(.separator())
        for display in displays {
            let choice = item(display.label, action: #selector(selectDisplay(_:)))
            choice.representedObject = display.uuid
            choice.state = shortcutUUID == display.uuid ? .on : .off
            choice.isEnabled = !display.isMain && !display.isBuiltIn && !isOff && !performing
            choices.addItem(choice)
        }
        targets.submenu = choices
        menu.addItem(targets)
        menu.addItem(.separator())

        let sync = item("Sync Brightness to Main Display", action: #selector(toggleBrightnessSync))
        sync.state = brightnessEnabled ? .on : .off
        sync.isEnabled = (brightnessSync.isSupported || brightnessEnabled) && !performing
        menu.addItem(sync)
        menu.addItem(brightnessDisplaysItem(displays: displays))
        let syncStatus = item(brightnessError ?? brightnessSync.status)
        syncStatus.isEnabled = false
        syncStatus.toolTip = brightnessSync.status
        brightnessStatusItem = syncStatus
        menu.addItem(syncStatus)
        if brightnessEnabled && NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "MonitorControl" }) {
            let competingApp = item("Disable MonitorControl brightness sync to avoid conflicts")
            competingApp.isEnabled = false
            menu.addItem(competingApp)
        }
        menu.addItem(.separator())

        if !controller.driver.isSupported {
            let unsupported = item("Display switching is unavailable on this Mac")
            unsupported.isEnabled = false
            menu.addItem(unsupported)
        }
        if let warning = lastError ?? hotKeys.warning {
            let warningItem = item(String(warning.prefix(110)))
            warningItem.isEnabled = false
            warningItem.toolTip = warning
            menu.addItem(warningItem)
            menu.addItem(.separator())
        }
        let login = item(loginItemBusy ? "Updating Launch at Login…" : "Launch at Login", action: #selector(toggleLaunchAtLogin))
        login.state = LaunchAtLogin.status == .enabled ? .on : (LaunchAtLogin.status == .requiresApproval ? .mixed : .off)
        login.isEnabled = LaunchAtLogin.isAppBundle && !loginItemBusy && !performing
        login.toolTip = LaunchAtLogin.description
        menu.addItem(login)
        if LaunchAtLogin.status == .requiresApproval {
            menu.addItem(item("Approve Launch at Login in System Settings…", action: #selector(openLoginSettings)))
        }
        menu.addItem(.separator())
        menu.addItem(item("About Sidefade", action: #selector(about)))
        let checkForUpdates = item("Check for Updates…", action: #selector(checkForUpdates))
        checkForUpdates.isEnabled = !performing && (updaterController?.updater.canCheckForUpdates ?? false)
        menu.addItem(checkForUpdates)
        let automaticUpdates = item("Automatically Install Updates", action: #selector(toggleAutomaticUpdates))
        automaticUpdates.isEnabled = updaterController != nil
        automaticUpdates.state = automaticallyInstallsUpdates ? .on : .off
        automaticUpdates.toolTip = "Check for updates in the background and install them when you quit Sidefade."
        menu.addItem(automaticUpdates)
        menu.addItem(item("Quit Sidefade", action: #selector(quit), key: "q"))
        if statusItem.menu == nil { statusItem.menu = menu }
    }

    private func toggle() {
        if controller.recovery != nil { restore(); return }
        perform {
            try await self.controller.turnOff(preferredUUID: self.displayPreferences.shortcutDisplayUUID)
        }
    }

    private func restore(showErrors: Bool = true) {
        guard controller.recovery != nil else { return }
        perform(showErrors: showErrors) { try await self.controller.restore() }
    }

    private func perform(showErrors: Bool = true, operation: @escaping @MainActor () async throws -> Void) {
        guard !performing else { return }
        performing = true
        brightnessSync.resetTracking()
        lastError = nil
        refreshMenu()
        Task { @MainActor in
            do { try await operation() }
            catch {
                lastError = error.localizedDescription
                if showErrors { showError(error) }
            }
            performing = false
            updateBrightness()
            refreshMenu()
        }
    }

    private func updateBrightness() {
        guard !smokeTest else { return }
        brightnessError = nil
        do {
            let offUUID = controller.recovery?.target.uuid
            let displays = try controller.driver.activeDisplays().filter { $0.uuid != offUUID }
            try brightnessSync.update(enabled: brightnessEnabled, displays: displays,
                                      followerUUIDs: brightnessSelection(in: displays),
                                      paused: sleeping || performing)
        } catch {
            // Background failures remain visible in the menu, without repeated alerts.
            brightnessError = "Brightness sync: \(error.localizedDescription)"
        }
        let text = brightnessError ?? brightnessSync.status
        brightnessStatusItem?.title = String(text.prefix(110))
        brightnessStatusItem?.toolTip = text
    }

    @objc private func toggleBrightnessSync() {
        UserDefaults.standard.set(!brightnessEnabled, forKey: "brightnessSyncEnabled")
        updateBrightness()
        refreshMenu()
    }

    private func brightnessDisplaysItem(displays: [Display]) -> NSMenuItem {
        let settings = item("Brightness Sync Displays")
        let menu = NSMenu()
        menu.autoenablesItems = false
        let selected = brightnessSelection(in: displays)
        let nonPrimaryExternalDisplays = displays.filter { !$0.isMain && !$0.isBuiltIn }
        for display in nonPrimaryExternalDisplays {
            let choice = item(display.label, action: #selector(toggleBrightnessDisplay(_:)))
            choice.representedObject = display.uuid
            choice.state = selected.contains(display.uuid) ? .on : .off
            choice.isEnabled = !performing && display.uuid != controller.recovery?.target.uuid
                && (try? DisplayPolicy.validate(display, among: displays)) != nil
            menu.addItem(choice)
        }
        if nonPrimaryExternalDisplays.isEmpty {
            let empty = item("No non-primary external displays connected")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        settings.submenu = menu
        return settings
    }

    @objc private func toggleBrightnessDisplay(_ sender: NSMenuItem) {
        guard let uuid = sender.representedObject as? String,
              let displays = try? controller.driver.activeDisplays() else { return }
        var selected = brightnessSelection(in: displays)
        if selected.remove(uuid) == nil { selected.insert(uuid) }
        displayPreferences.setBrightnessDisplays(selected)
        updateBrightness()
        refreshMenu()
    }

    private func brightnessSelection(in displays: [Display]) -> Set<String> {
        displayPreferences.brightnessDisplays(in: controller.recovery?.layout ?? displays,
                                              rememberDefault: !smokeTest && !sleeping && !performing)
    }

    private func checkSafety() {
        guard !performing, let record = controller.recovery,
              let active = try? controller.driver.activeDisplays() else { return }
        let survivors = Set(record.layout.filter { $0.uuid != record.target.uuid }.map(\.uuid))
        // Restore when no other display from the saved layout is active, or the target comes back.
        if active.contains(where: { $0.uuid == record.target.uuid })
            || !active.contains(where: { survivors.contains($0.uuid) }) {
            restore(showErrors: false)
        }
    }

    @objc private func toggleAction() { toggle() }
    @objc private func restoreAction() { restore() }
    @objc private func selectAutomatic() {
        displayPreferences.shortcutDisplayUUID = nil
        refreshMenu()
    }
    @objc private func selectDisplay(_ sender: NSMenuItem) {
        if let uuid = sender.representedObject as? String {
            displayPreferences.shortcutDisplayUUID = uuid
        }
        refreshMenu()
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openLoginSettings() { LaunchAtLogin.openSettings() }
    @objc private func toggleLaunchAtLogin() {
        guard !loginItemBusy else { return }
        let enabled = !LaunchAtLogin.isRegistered
        loginItemBusy = true
        refreshMenu()
        Task { @MainActor in
            do {
                try await LaunchAtLogin.setEnabled(enabled)
                if enabled && LaunchAtLogin.status == .requiresApproval { LaunchAtLogin.openSettings() }
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t update Launch at Login"
                alert.informativeText = error.localizedDescription
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
            loginItemBusy = false
            refreshMenu()
        }
    }
    private var aboutTitle: String {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              !version.isEmpty else { return "Sidefade" }
        return "Sidefade \(version)"
    }

    private var automaticallyInstallsUpdates: Bool {
        guard let updater = updaterController?.updater else { return false }
        return updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates
    }

    @objc private func checkForUpdates(_ sender: NSMenuItem) {
        updaterController?.checkForUpdates(sender)
    }

    @objc private func toggleAutomaticUpdates() {
        guard let updater = updaterController?.updater else { return }
        let enable = !automaticallyInstallsUpdates
        updater.automaticallyDownloadsUpdates = enable
        updater.automaticallyChecksForUpdates = enable
        refreshMenu()
    }

    @objc private func about() {
        let alert = NSAlert()
        alert.messageText = aboutTitle
        alert.informativeText = "⌃⌘B — Toggle the shortcut display\n⌃⌘R — Restore the display\n\nUse Shortcut Display to choose one non-primary external display to toggle. Use Brightness Sync Displays to select any combination of non-primary external displays to follow the main display’s brightness.\n\nSidefade restores the shortcut display and each selected display’s original automatic brightness setting when you quit."
        alert.addButton(withTitle: "Done")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Sidefade couldn’t switch the display"
        alert.informativeText = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !performing && !loginItemBusy else { NSSound.beep(); return .terminateCancel }
        guard controller.recovery != nil else {
            do {
                if !smokeTest { try brightnessSync.stop(displays: controller.driver.activeDisplays()) }
                hotKeys.invalidate()
                return .terminateNow
            } catch {
                showError(error)
                return .terminateCancel
            }
        }
        performing = true
        Task { @MainActor in
            do {
                try await controller.restore()
                if !smokeTest { try brightnessSync.stop(displays: controller.driver.activeDisplays()) }
                hotKeys.invalidate()
                NSApp.reply(toApplicationShouldTerminate: true)
            } catch {
                performing = false
                showError(error)
                refreshMenu()
                NSApp.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }
}
