import AppKit
import Darwin
import ObjectiveC

/// MonitorPanel supplies the names shown in Displays settings. AppKit assigns
/// duplicate-model suffixes differently, so NSScreen.localizedName is a fallback.
@MainActor final class MacDisplayNames {
    private typealias GetManager = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    private typealias GetDisplayID = @convention(c) (AnyObject, Selector) -> UInt32
    // Keep the framework loaded while its objects and implementations are in use.
    private let framework: UnsafeMutableRawPointer?
    private let manager: NSObject?
    private let displaysSelector = NSSelectorFromString("displays")
    private let idSelector = NSSelectorFromString("displayID")
    private let nameSelector = NSSelectorFromString("displayName")

    init() {
        let framework = dlopen("/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel", RTLD_LAZY)
        self.framework = framework
        let selector = NSSelectorFromString("sharedMgr")
        if framework != nil, let type = NSClassFromString("MPDisplayMgr"),
           let method = class_getClassMethod(type, selector) {
            let getManager = unsafeBitCast(method_getImplementation(method), to: GetManager.self)
            manager = getManager(type as AnyObject, selector)?.takeUnretainedValue() as? NSObject
        } else {
            manager = nil
        }
    }

    func namesByDisplayID() -> [UInt32: String] {
        guard let manager, manager.responds(to: displaysSelector),
              let displays = manager.perform(displaysSelector)?.takeUnretainedValue() as? NSArray else { return [:] }
        var names: [UInt32: String] = [:]
        for case let display as NSObject in displays {
            guard display.responds(to: idSelector), display.responds(to: nameSelector),
                  let implementation = display.method(for: idSelector),
                  let name = display.perform(nameSelector)?.takeUnretainedValue() as? String,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let getID = unsafeBitCast(implementation, to: GetDisplayID.self)
            names[getID(display, idSelector)] = name
        }
        return names
    }
}
