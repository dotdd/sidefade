import Foundation

@MainActor public final class DisplaySwitchController {
    public private(set) var recovery: RecoveryRecord?
    public private(set) var isBusy = false
    public let driver: DisplayDriving
    private let store: RecoveryStoring

    public init(driver: DisplayDriving, store: RecoveryStoring) throws {
        self.driver = driver
        self.store = store
        self.recovery = try store.load()
    }

    public func turnOff(selection: ShortcutDisplaySelection) async throws {
        guard !isBusy else { return }
        guard recovery == nil else {
            throw SidefadeError.message(L10n.text("Restore the previous display group before turning displays off again."))
        }
        guard driver.isSupported else {
            throw SidefadeError.message(L10n.text("The display switching API is unavailable on this Mac."))
        }
        let displays = try driver.activeDisplays()
        let targets = DisplayPolicy.shortcutTargets(in: displays, selection: selection)
        guard !targets.isEmpty else {
            throw SidefadeError.message(L10n.text("Choose connected non-primary external displays in Shortcut Displays."))
        }
        for display in targets { try DisplayPolicy.validate(display, among: displays) }
        let record = RecoveryRecord(targets: targets, layout: displays, bootSession: driver.bootSession)
        // Persist BEFORE touching the hardware so a failed call or crash remains recoverable.
        try store.save(record)
        recovery = record
        isBusy = true
        defer { isBusy = false }
        do {
            try await driver.disable(targets)
        } catch {
            let originalError = error
            // A failed API result can still have partially changed the configuration.
            do {
                try await driver.restore(record)
                try store.clear()
                recovery = nil
            } catch {
                throw SidefadeError.message(L10n.text("Display switching failed. Use %1$@ to try again. %2$@",
                                                     L10n.text("Restore Displays"), error.localizedDescription))
            }
            throw originalError
        }
    }

    public func restore() async throws {
        guard !isBusy, let record = recovery else { return }
        isBusy = true
        defer { isBusy = false }
        try await driver.restore(record)
        try store.clear()
        recovery = nil
    }
}
