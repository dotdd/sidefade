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
        guard result == .success else { throw apiError("Read active displays", result.rawValue) }
        let screens = NSScreen.screens
        let names = displayNames.namesByDisplayID()
        return ids.prefix(Int(count)).compactMap { id in
            guard let uuid = uuid(for: id) else { return nil }
            let bounds = CGDisplayBounds(id)
            let screen = screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
            return Display(id: id, uuid: uuid, name: names[id] ?? screen?.localizedName ?? "External Display",
                           isMain: CGDisplayIsMain(id) != 0, isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                           isPortrait: bounds.height > bounds.width,
                           isMirrored: CGDisplayIsInMirrorSet(id) != 0,
                           x: Int32(bounds.minX), y: Int32(bounds.minY))
        }
    }

    private func allIDs() throws -> [UInt32] {
        guard let getDisplayList else { throw apiError("Load display enumeration API", -1) }
        var ids = [UInt32](repeating: 0, count: 128)
        var count: UInt32 = 0
        let result = getDisplayList(UInt32(ids.count), &ids, &count)
        guard result == 0 else { throw apiError("Read all displays", result) }
        return Array(ids.prefix(Int(count)))
    }

    public func disable(_ display: Display) async throws {
        // Recheck immediately before submitting, in case a cable was unplugged.
        let active = try activeDisplays()
        guard let current = active.first(where: { $0.uuid == display.uuid }) else {
            throw SidefadeError.message("The selected display disconnected before switching.")
        }
        try DisplayPolicy.validate(current, among: active)
        try setEnabled(current.id, false)
        try await waitForActive(uuid: display.uuid, enabled: false)
    }

    public func restore(_ record: RecoveryRecord) async throws {
        let active = try activeDisplays()
        if !active.contains(where: { $0.uuid == record.target.uuid }) {
            let ids = try allIDs()
            let matchingID = ids.first { uuid(for: $0) == record.target.uuid }
            // Disabled displays can lose their UUID. Their cached ID is only meaningful this boot.
            let cachedID = record.bootSession != "unknown" && record.bootSession == bootSession
                && ids.contains(record.target.id) && CGDisplayIsActive(record.target.id) == 0
                ? record.target.id : nil
            guard let id = matchingID ?? cachedID else {
                throw SidefadeError.message("The display is not available to reconnect. Check its cable, then try Restore Display again.")
            }
            try setEnabled(id, true)
            try await waitForActive(uuid: record.target.uuid, enabled: true)
        }
        try restoreLayout(record.layout)
    }

    private func setEnabled(_ id: UInt32, _ enabled: Bool) throws {
        guard let configureEnabled else { throw apiError("Load display switching API", -1) }
        var configuration: CGDisplayConfigRef?
        let begin = CGBeginDisplayConfiguration(&configuration)
        guard begin == .success, let configuration else { throw apiError("Begin display configuration", begin.rawValue) }
        let result = configureEnabled(configuration, id, enabled)
        guard result == 0 else {
            CGCancelDisplayConfiguration(configuration)
            throw apiError(enabled ? "Reconnect display" : "Disconnect display", result)
        }
        // Never write the permanent macOS display configuration.
        let complete = CGCompleteDisplayConfiguration(configuration, .forSession)
        guard complete == .success else { throw apiError("Apply display configuration", complete.rawValue) }
    }

    private func waitForActive(uuid: String, enabled: Bool) async throws {
        for _ in 0..<30 {
            let present = try activeDisplays().contains { $0.uuid == uuid }
            if present == enabled { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw SidefadeError.message("macOS did not confirm that the display \(enabled ? "reconnected" : "disconnected").")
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
        guard begin == .success, let configuration else { throw apiError("Begin layout restoration", begin.rawValue) }
        for (current, saved) in changes {
            let result = CGConfigureDisplayOrigin(configuration, current.id, saved.x, saved.y)
            guard result == .success else {
                CGCancelDisplayConfiguration(configuration)
                throw apiError("Restore display arrangement", result.rawValue)
            }
        }
        let result = CGCompleteDisplayConfiguration(configuration, .forSession)
        guard result == .success else { throw apiError("Apply display arrangement", result.rawValue) }
    }

    private func apiError(_ action: String, _ code: Int32) -> SidefadeError {
        .message("\(action) failed (macOS error \(code)).")
    }
}
