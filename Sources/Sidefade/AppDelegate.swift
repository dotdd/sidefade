import AppKit
import SidefadeCore
import ServiceManagement
import Sparkle

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let repositoryURL = "https://github.com/dotdd/sidefade"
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
    private var lastSafetyRestoreDisplays: Set<String>?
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
            displayPreferences.migrateDisplaySelections()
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
                func printMenu(_ menu: NSMenu?, indent: String = "") {
                    for item in menu?.items ?? [] where !item.isSeparatorItem {
                        let selected = item.state == .on ? " · selected" : ""
                        print("\(indent)\(item.isEnabled ? "enabled" : "disabled"): \(item.title)\(selected)")
                        if let submenu = item.submenu {
                            printMenu(submenu, indent: indent + "  ")
                        }
                    }
                }
                printMenu(statusItem.menu)
                let alert = makeAboutAlert()
                alert.layout()
                print("About dialog title: \(alert.messageText)")
                print("About dialog buttons: \(alert.buttons.map(\.title).joined(separator: ", "))")
                let showsReleaseNotes = (alert.accessoryView?.frame.height ?? 0) > 0
                print("About release notes: \(showsReleaseNotes ? "available" : "unavailable")")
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
        let recovery = controller.recovery
        let needsRestore = recovery != nil
        statusItem.button?.image = NSImage(systemSymbolName: needsRestore ? "display.trianglebadge.exclamationmark" : "display", accessibilityDescription: "Sidefade")
            ?? NSImage(systemSymbolName: "display", accessibilityDescription: "Sidefade")
        statusItem.button?.image?.isTemplate = true
        let shortcutAction = needsRestore ? L10n.text("Restore Displays") : L10n.text("Turn Off Shortcut Displays")
        statusItem.button?.toolTip = "Sidefade · ⌃⌘B · \(shortcutAction)"
        let menu = statusItem.menu ?? NSMenu()
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.delegate = self
        let displays: [Display]
        do { displays = try controller.driver.activeDisplays() }
        catch { displays = []; lastError = error.localizedDescription }
        let selection = displayPreferences.shortcutSelection
        let targets = DisplayPolicy.shortcutTargets(in: displays, selection: selection)
        let activeUUIDs = Set(displays.map(\.uuid))
        let offDisplays = recovery?.targets.filter { !activeUUIDs.contains($0.uuid) } ?? []
        let description: String
        if needsRestore {
            if lastError != nil || offDisplays.isEmpty {
                description = L10n.text("Display restoration pending")
            } else if offDisplays.count == 1 {
                description = L10n.text("%@ · Off", offDisplays[0].name)
            } else {
                description = L10n.text("Shortcut displays off · %@", offDisplays.count.formatted())
            }
        } else if displays.contains(where: \.isMirrored) {
            description = L10n.text("Turn off display mirroring to use the shortcut")
        } else if targets.count > 1 {
            description = L10n.text("Selected shortcut displays · %@", targets.count.formatted())
        } else {
            description = targets.first?.label ?? L10n.text("Choose Shortcut Displays below")
        }
        let subtitle = item(description)
        subtitle.isEnabled = false
        menu.addItem(subtitle)
        menu.addItem(.separator())

        let toggleTitle: String
        if performing {
            toggleTitle = L10n.text("Switching Displays…")
        } else if needsRestore {
            toggleTitle = L10n.text("Restore Displays")
        } else {
            toggleTitle = targets.count == 1 ? L10n.text("Turn Off Display") : L10n.text("Turn Off Shortcut Displays")
        }
        let toggle = item(toggleTitle, action: #selector(toggleAction), key: "b")
        toggle.keyEquivalentModifierMask = [.command, .control]
        let canTurnOff = !targets.isEmpty && targets.allSatisfy { (try? DisplayPolicy.validate($0, among: displays)) != nil }
        toggle.isEnabled = !performing && (needsRestore || (controller.driver.isSupported && canTurnOff))
        menu.addItem(toggle)
        menu.addItem(shortcutDisplaysItem(displays: recovery?.layout ?? displays, selection: selection,
                                          canEdit: !needsRestore && !performing))
        menu.addItem(.separator())

        menu.addItem(brightnessSyncItem(displays: displays))
        menu.addItem(.separator())

        if !controller.driver.isSupported {
            let unsupported = item(L10n.text("Display switching is unavailable on this Mac"))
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
        let login = item(loginItemBusy ? L10n.text("Updating Launch at Login…") : L10n.text("Launch at Login"),
                         action: #selector(toggleLaunchAtLogin))
        login.state = LaunchAtLogin.status == .enabled ? .on : (LaunchAtLogin.status == .requiresApproval ? .mixed : .off)
        login.isEnabled = LaunchAtLogin.isAppBundle && !loginItemBusy && !performing
        login.toolTip = LaunchAtLogin.description
        menu.addItem(login)
        if LaunchAtLogin.status == .requiresApproval {
            menu.addItem(item(L10n.text("Approve Launch at Login in System Settings…"), action: #selector(openLoginSettings)))
        }
        menu.addItem(.separator())
        menu.addItem(item(L10n.text("About Sidefade"), action: #selector(about)))
        let checkForUpdates = item(L10n.text("Check for Updates…"), action: #selector(checkForUpdates))
        checkForUpdates.isEnabled = !performing && (updaterController?.updater.canCheckForUpdates ?? false)
        menu.addItem(checkForUpdates)
        let automaticUpdates = item(L10n.text("Automatically Install Updates"), action: #selector(toggleAutomaticUpdates))
        automaticUpdates.isEnabled = updaterController != nil
        automaticUpdates.state = automaticallyInstallsUpdates ? .on : .off
        automaticUpdates.toolTip = L10n.text("Check for updates in the background and install them when you quit Sidefade.")
        menu.addItem(automaticUpdates)
        menu.addItem(item(L10n.text("Quit Sidefade"), action: #selector(quit), key: "q"))
        if statusItem.menu == nil { statusItem.menu = menu }
    }

    private func toggle() {
        if controller.recovery != nil { restore(); return }
        lastSafetyRestoreDisplays = nil
        perform {
            try await self.controller.turnOff(selection: self.displayPreferences.shortcutSelection)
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
            let displays = try controller.driver.activeDisplays()
            let selection = brightnessSelection(in: displays)
            try brightnessSync.update(enabled: brightnessEnabled, displays: displays,
                                      followerUUIDs: selection.followerUUIDs, sourceUUID: selection.sourceUUID,
                                      paused: sleeping || performing)
        } catch {
            // Background failures remain visible in the menu, without repeated alerts.
            brightnessError = "\(L10n.text("Brightness Sync")) · \(error.localizedDescription)"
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

    private func shortcutDisplaysItem(displays: [Display], selection: ShortcutDisplaySelection, canEdit: Bool) -> NSMenuItem {
        let settings = item(L10n.text("Shortcut Displays"))
        settings.toolTip = "⌃⌘B — \(L10n.text("Turn shortcut displays off or back on"))"
        let menu = NSMenu()
        menu.autoenablesItems = false
        let all = item(L10n.text("All Non-Primary External Displays"), action: #selector(selectAllShortcutDisplays))
        all.state = selection == .all ? .on : .off
        all.isEnabled = canEdit
        menu.addItem(all)
        menu.addItem(.separator())
        let eligible = DisplayPolicy.nonPrimaryExternalDisplays(in: displays)
        let checked = Set(DisplayPolicy.shortcutTargets(in: displays, selection: selection).map(\.uuid))
        for display in eligible {
            let choice = item(display.label, action: #selector(toggleShortcutDisplay(_:)))
            choice.representedObject = display.uuid
            choice.state = checked.contains(display.uuid) ? .on : .off
            choice.isEnabled = canEdit
            menu.addItem(choice)
        }
        if eligible.isEmpty {
            let empty = item(L10n.text("No non-primary external displays connected"))
            empty.isEnabled = false
            menu.addItem(empty)
        }
        settings.submenu = menu
        return settings
    }

    private func brightnessSyncItem(displays: [Display]) -> NSMenuItem {
        let settings = item(L10n.text("Brightness Sync"))
        let menu = NSMenu()
        menu.autoenablesItems = false
        let sync = item(L10n.text("Sync Brightness"), action: #selector(toggleBrightnessSync))
        sync.state = brightnessEnabled ? .on : .off
        sync.isEnabled = (brightnessSync.isSupported || brightnessEnabled) && !performing
        menu.addItem(sync)

        let selection = brightnessSelection(in: displays)
        let source = DisplayPolicy.brightnessSource(in: displays, preferredUUID: selection.sourceUUID)
        menu.addItem(brightnessSourceItem(selection: selection, source: source, displays: displays))
        menu.addItem(.separator())

        let followers = displays.filter { $0.uuid != source?.uuid }
        for display in followers {
            let choice = item(display.label, action: #selector(toggleBrightnessDisplay(_:)))
            choice.representedObject = display.uuid
            choice.state = selection.followerUUIDs.contains(display.uuid) ? .on : .off
            choice.isEnabled = !performing && brightnessSync.isSupported
            menu.addItem(choice)
        }
        if followers.isEmpty {
            let empty = item(L10n.text("No other displays connected"))
            empty.isEnabled = false
            menu.addItem(empty)
        }
        menu.addItem(.separator())
        let status = brightnessError ?? brightnessSync.status
        let syncStatus = item(String(status.prefix(110)))
        syncStatus.isEnabled = false
        syncStatus.toolTip = status
        brightnessStatusItem = syncStatus
        menu.addItem(syncStatus)
        if brightnessEnabled && NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "MonitorControl" }) {
            let competingApp = item(L10n.text("Disable MonitorControl brightness sync to avoid conflicts"))
            competingApp.isEnabled = false
            menu.addItem(competingApp)
        }
        settings.submenu = menu
        return settings
    }

    private func brightnessSourceItem(selection: BrightnessSelection, source: Display?, displays: [Display]) -> NSMenuItem {
        let automaticTitle = L10n.text("Main Display (Automatic)")
        let sourceName = selection.sourceUUID == nil ? automaticTitle : (source?.name ?? L10n.text("Unavailable"))
        let settings = item(L10n.text("Brightness Source · %@", sourceName))
        let menu = NSMenu()
        menu.autoenablesItems = false
        let eligible = brightnessSync.sourceDisplays(in: displays)
        let automatic = item(automaticTitle, action: #selector(selectBrightnessSource(_:)))
        automatic.state = selection.sourceUUID == nil ? .on : .off
        automatic.isEnabled = !performing && eligible.contains(where: \.isMain)
        menu.addItem(automatic)
        for display in eligible {
            let choice = item(display.label, action: #selector(selectBrightnessSource(_:)))
            choice.representedObject = display.uuid
            choice.state = selection.sourceUUID == display.uuid ? .on : .off
            choice.isEnabled = !performing
            menu.addItem(choice)
        }
        if eligible.isEmpty {
            let empty = item(L10n.text("No displays report ambient light sensor support"))
            empty.isEnabled = false
            menu.addItem(empty)
        }
        settings.submenu = menu
        return settings
    }

    @objc private func selectBrightnessSource(_ sender: NSMenuItem) {
        guard !performing, let displays = try? controller.driver.activeDisplays() else { return }
        let uuid = sender.representedObject as? String
        guard let source = DisplayPolicy.brightnessSource(in: brightnessSync.sourceDisplays(in: displays), preferredUUID: uuid) else { return }
        var selection = brightnessSelection(in: displays)
        selection.selectSource(uuid == nil ? nil : source.uuid, in: displays)
        displayPreferences.setBrightnessSelection(selection)
        updateBrightness()
        refreshMenu()
    }

    @objc private func toggleBrightnessDisplay(_ sender: NSMenuItem) {
        guard !performing, let uuid = sender.representedObject as? String,
              let displays = try? controller.driver.activeDisplays() else { return }
        var selected = brightnessSelection(in: displays)
        guard displays.contains(where: { $0.uuid == uuid }),
              DisplayPolicy.brightnessSource(in: displays, preferredUUID: selected.sourceUUID)?.uuid != uuid else { return }
        if selected.followerUUIDs.remove(uuid) == nil { selected.followerUUIDs.insert(uuid) }
        displayPreferences.setBrightnessSelection(selected)
        updateBrightness()
        refreshMenu()
    }

    private func brightnessSelection(in displays: [Display]) -> BrightnessSelection {
        displayPreferences.brightnessSelection(in: controller.recovery?.layout ?? displays,
                                               rememberDefault: !smokeTest && !sleeping && !performing)
    }

    private func checkSafety() {
        guard !performing, let record = controller.recovery,
              let active = try? controller.driver.activeDisplays() else { return }
        let activeUUIDs = Set(active.map(\.uuid))
        let mainStillActive = record.layout.contains { $0.isMain && activeUUIDs.contains($0.uuid) }
        let targetReturned = record.targets.contains { activeUUIDs.contains($0.uuid) }
        guard (!mainStillActive || targetReturned), activeUUIDs != lastSafetyRestoreDisplays else { return }
        lastSafetyRestoreDisplays = activeUUIDs
        restore(showErrors: false)
    }

    @objc private func toggleAction() { toggle() }
    @objc private func selectAllShortcutDisplays() {
        displayPreferences.shortcutSelection = .all
        refreshMenu()
    }
    @objc private func toggleShortcutDisplay(_ sender: NSMenuItem) {
        guard let uuid = sender.representedObject as? String,
              let displays = try? controller.driver.activeDisplays(),
              DisplayPolicy.nonPrimaryExternalDisplays(in: displays).contains(where: { $0.uuid == uuid }) else { return }
        let selection = displayPreferences.shortcutSelection
        var checked: Set<String>
        if case .selected(let saved) = selection {
            checked = saved
        } else {
            checked = Set(DisplayPolicy.shortcutTargets(in: displays, selection: selection).map(\.uuid))
        }
        if checked.remove(uuid) == nil { checked.insert(uuid) }
        displayPreferences.shortcutSelection = .selected(checked)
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
                alert.messageText = L10n.text("Couldn’t update Launch at Login")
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

    private func makeAboutAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = aboutTitle
        alert.informativeText = [
            "⌃⌘B — \(L10n.text("Turn shortcut displays off or back on"))\n⌃⌘R — \(L10n.text("Restore Displays"))",
            L10n.text("In %@, choose all non-primary external displays or check the ones you want. Sidefade keeps the main and built-in displays on.",
                      L10n.text("Shortcut Displays")),
            L10n.text("In %@, choose a brightness source and check the displays that should follow it.", L10n.text("Brightness Sync")),
            L10n.text("Sidefade restores displays and their original automatic brightness settings when you quit.")
        ].joined(separator: "\n\n")
        alert.accessoryView = makeReleaseNotesView()
        alert.addButton(withTitle: L10n.text("Done"))
        alert.addButton(withTitle: "GitHub")
        alert.addButton(withTitle: L10n.text("Buy me a coffee"))
        return alert
    }

    private func makeReleaseNotesView() -> NSView? {
        guard let url = Bundle.main.url(forResource: "ReleaseNotes", withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        // The alert already shows the installed version, so omit the release heading.
        let lines = markdown.split(separator: "\n", maxSplits: 1)
        let body = lines.first?.hasPrefix("# ") == true ? lines.dropFirst().joined() : markdown
        let notes = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !notes.isEmpty else { return nil }

        let heading = NSTextField(labelWithString: L10n.text("What’s New"))
        heading.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)

        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return nil }
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true
        textView.isEditable = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 0, height: 4)
        let rendered = try? AttributedString(markdown: notes, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let text = rendered.map { NSAttributedString($0) } ?? NSAttributedString(string: notes)
        textView.textStorage?.setAttributedString(text)
        textView.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        textView.textColor = .labelColor

        let latest = NSButton(title: L10n.text("Latest Release"), target: self, action: #selector(openLatestRelease))
        latest.bezelStyle = .rounded
        let section = NSStackView(views: [heading, scrollView, latest])
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 6
        scrollView.widthAnchor.constraint(equalToConstant: 360).isActive = true
        scrollView.heightAnchor.constraint(equalToConstant: 112).isActive = true
        section.setFrameSize(section.fittingSize)
        return section
    }

    @objc private func about() {
        let alert = makeAboutAlert()
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            openLink(Self.repositoryURL)
        case .alertThirdButtonReturn:
            openLink("https://www.paypal.com/paypalme/didierma/5USD")
        default:
            break
        }
    }

    @objc private func openLatestRelease() { openLink("\(Self.repositoryURL)/releases/latest") }

    private func openLink(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    private func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = L10n.text("Sidefade couldn’t finish switching displays")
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
