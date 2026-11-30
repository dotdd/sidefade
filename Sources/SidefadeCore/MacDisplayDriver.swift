import AppKit
import CoreGraphics
import Darwin

@MainActor public final class MacDisplayDriver: DisplayDriving {
    private typealias ConfigureEnabled = @convention(c) (CGDisplayConfigRef, UInt32, Bool) -> Int32
    private typealias GetDisplayList = @convention(c) (UInt32, UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?) -> Int32
    // Keep the framework loaded for the lifetime of the function pointers.
    private let framework: UnsafeMutableRawPointer?
    private let configureEnabled: ConfigureEnabled?
    private let getDisplayList: GetDisplayList?
    private let displayNames = MacDisplayNames()

    public var isSupported: Bool { configureEnabled != nil && getDisplayList != nil }

    public var bootSession: String {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return "unknown" }
        return "\(boot.tv_sec).\(boot.tv_usec)"
    }

    public init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        framework = handle
        func resolve<T>(_ names: [String], as type: T.Type) -> T? {
            guard let handle else { return nil }
            for name in names {
                if let address = dlsym(handle, name) { return unsafeBitCast(address, to: type) }
            }
            return nil
        }
        configureEnabled = resolve(["SLSConfigureDisplayEnabled", "CGSConfigureDisplayEnabled"], as: ConfigureEnabled.self)
        getDisplayList = resolve(["SLSGetDisplayList", "CGSGetDisplayList"], as: GetDisplayList.self)
    }

    private func uuid(for id: UInt32) -> String? {
        guard let value = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, value) as String
    }

    public func activeDisplays() throws -> [Display] {
        var ids = [UInt32](repeating: 0, count: 128)
        var count: UInt32 = 0
        let result = CGGetActiveDisplayList(UInt32(ids.count), &ids, &count)
        guard result == .success else { throw apiError(L10n.text("Read active displays"), result.rawValue) }
        let screens = NSScreen.screens
        let names = displayNames.namesByDisplayID()
        return ids.prefix(Int(count)).compactMap { id in
            guard let uuid = uuid(for: id) else { return nil }
            let bounds = CGDisplayBounds(id)
            let screen = screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
            return Display(id: id, uuid: uuid, name: names[id] ?? screen?.localizedName ?? L10n.text("External Display"),
                           isMain: CGDisplayIsMain(id) != 0, isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                           isPortrait: bounds.height > bounds.width,
                           isMirrored: CGDisplayIsInMirrorSet(id) != 0,
                           x: Int32(bounds.minX), y: Int32(bounds.minY))
        }
    }

    private func allIDs() throws -> [UInt32] {
        guard let getDisplayList else { throw apiError(L10n.text("Read all displays"), -1) }
        var ids = [UInt32](repeating: 0, count: 128)
        var count: UInt32 = 0
        let result = getDisplayList(UInt32(ids.count), &ids, &count)
        guard result == 0 else { throw apiError(L10n.text("Read all displays"), result) }
        return Array(ids.prefix(Int(count)))
    }

    public func disable(_ displays: [Display]) async throws {
        // Resolve the whole group again before submitting the configuration.
        let active = try activeDisplays()
        let savedIDs = Dictionary(uniqueKeysWithValues: displays.map { ($0.uuid, $0.id) })
        let targets = active.filter { savedIDs[$0.uuid] == $0.id }
        guard !targets.isEmpty, targets.count == displays.count else {
            throw SidefadeError.message(L10n.text("The selected displays changed before switching. Try again with your current setup."))
        }
        for target in targets { try DisplayPolicy.validate(target, among: active) }
        try setEnabled(targets.map(\.id), false)
        try await waitForActive(uuids: Set(savedIDs.keys), enabled: false)
    }

    public func restore(_ record: RecoveryRecord) async throws {
        var failures: [String] = []
        for target in record.targets {
            do {
                try await reconnect(target, from: record)
            } catch {
                // Keep restoring the rest of the group even if a display has been unplugged.
                failures.append("\(target.name) (\(error.localizedDescription))")
            }
        }
        guard failures.isEmpty else {
            throw SidefadeError.message(L10n.text("Couldn’t reconnect %1$@. Check the display cables and try %2$@ again.",
                                                 failures.formatted(.list(type: .and)), L10n.text("Restore Displays")))
        }
        try restoreLayout(record.layout)
    }

    private func reconnect(_ target: Display, from record: RecoveryRecord) async throws {
        if try activeDisplays().contains(where: { $0.uuid == target.uuid }) { return }
        let ids = try allIDs()
        let matchingID = ids.first { uuid(for: $0) == target.uuid }
        // Disabled displays can lose their UUID. Their cached ID is only meaningful this boot.
        let knownUUIDs = Set(record.layout.map(\.uuid))
        let cachedUUID = ids.contains(target.id) ? uuid(for: target.id) : nil
        let cachedID = record.bootSession != "unknown" && record.bootSession == bootSession
            && ids.contains(target.id) && CGDisplayIsActive(target.id) == 0
            && (cachedUUID.map { !knownUUIDs.contains($0) } ?? true) ? target.id : nil
        guard let id = matchingID ?? cachedID else {
            throw SidefadeError.message(L10n.text("Display unavailable"))
        }
        try setEnabled([id], true)
        try await waitForActive(uuids: [target.uuid], enabled: true)
    }

    private func setEnabled(_ ids: [UInt32], _ enabled: Bool) throws {
        guard let configureEnabled else { throw apiError(L10n.text("Load display switching API"), -1) }
        var configuration: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&configuration)
        guard begin == .success, let configuration else { throw apiError(L10n.text("Begin display configuration"), begin.rawValue) }
        for id in ids {
            guard enabled || (CGDisplayIsMain(id) == 0 && CGDisplayIsBuiltin(id) == 0) else {
                CGCancelDisplayConfiguration(configuration)
                throw SidefadeError.message(L10n.text("The main or built-in display changed before switching. Try again with your current setup."))
            }
            let result = configureEnabled(configuration, id, enabled)
            guard result == 0 else {
                CGCancelDisplayConfiguration(configuration)
                throw apiError(enabled ? L10n.text("Reconnect display") : L10n.text("Disconnect display"), result)
            }
        }
        // Never write the permanent macOS display configuration.
        let complete = CGCompleteDisplayConfiguration(configuration, .forSession)
        guard complete == .success else { throw apiError(L10n.text("Apply display configuration"), complete.rawValue) }
    }

    private func waitForActive(uuids: Set<String>, enabled: Bool) async throws {
        for _ in 0..<30 {
            let active = Set(try activeDisplays().map(\.uuid))
            if enabled ? uuids.isSubset(of: active) : uuids.isDisjoint(with: active) { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw SidefadeError.message(enabled ? L10n.text("macOS did not confirm that the selected displays reconnected.")
                                            : L10n.text("macOS did not confirm that the selected displays disconnected."))
    }

    private func restoreLayout(_ layout: [Display]) throws {
        let active = try activeDisplays()
        // Don't apply an old arrangement to a changed desk setup or a mirroring configuration.
        guard Set(active.map(\.uuid)) == Set(layout.map(\.uuid)),
              !active.contains(where: \.isMirrored) else { return }
        let changes = layout.compactMap { saved -> (Display, Display)? in
            guard let current = active.first(where: { $0.uuid == saved.uuid }),
                  current.x != saved.x || current.y != saved.y else { return nil }
            return (current, saved)
        }
        guard !changes.isEmpty else { return }
        var configuration: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&configuration)
        guard begin == .success, let configuration else { throw apiError(L10n.text("Begin layout restoration"), begin.rawValue) }
        for (current, saved) in changes {
            let result = CGConfigureDisplayOrigin(configuration, current.id, saved.x, saved.y)
            guard result == .success else {
                CGCancelDisplayConfiguration(configuration)
                throw apiError(L10n.text("Restore display arrangement"), result.rawValue)
            }
        }
        let result = CGCompleteDisplayConfiguration(configuration, .forSession)
        guard result == .success else { throw apiError(L10n.text("Apply display arrangement"), result.rawValue) }
    }

    private func apiError(_ action: String, _ code: Int32) -> SidefadeError {
        .message(L10n.text("%1$@ failed (macOS error %2$@).", action, String(code)))
    }
}
