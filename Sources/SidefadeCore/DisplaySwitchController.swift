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

    public func turnOff(preferredUUID: String?) async throws {
        guard !isBusy else { return }
        guard recovery == nil else {
            throw SidefadeError.message("Restore the previous display before turning off another one.")
        }
        guard driver.isSupported else {
            throw SidefadeError.message("The display switching API is unavailable on this Mac.")
        }
        let displays = try driver.activeDisplays()
        guard let target = DisplayPolicy.target(in: displays, preferredUUID: preferredUUID) else {
            throw SidefadeError.message("Connect a secondary external display or choose one from the Shortcut Display menu.")
        }
        try DisplayPolicy.validate(target, among: displays)
        let record = RecoveryRecord(target: target, layout: displays, bootSession: driver.bootSession)
        // Persist BEFORE touching the hardware so a failed call or crash remains recoverable.
        try store.save(record)
        recovery = record
        isBusy = true
        defer { isBusy = false }
        do {
            try await driver.disable(target)
        } catch {
            let originalError = error
            // A failed API result can still have partially changed the configuration.
            do {
                try await driver.restore(record)
                try store.clear()
                recovery = nil
            } catch {
                throw SidefadeError.message("Display switching failed and restoration needs another attempt. Use Restore Display. \(error.localizedDescription)")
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
