import Foundation

public struct BrightnessSelection: Equatable {
    public var sourceUUID: String?
    public var followerUUIDs: Set<String>

    public init(sourceUUID: String? = nil, followerUUIDs: Set<String>) {
        self.sourceUUID = sourceUUID
        self.followerUUIDs = followerUUIDs
    }

    public mutating func selectSource(_ uuid: String?, in displays: [Display]) {
        guard uuid != sourceUUID else { return }
        if let previous = sourceUUID ?? DisplayPolicy.brightnessSource(in: displays, preferredUUID: nil)?.uuid {
            followerUUIDs.insert(previous)
        }
        sourceUUID = uuid
        if let next = uuid ?? DisplayPolicy.brightnessSource(in: displays, preferredUUID: nil)?.uuid {
            followerUUIDs.remove(next)
        }
    }
}

public struct DisplayPreferences {
    private let defaults: UserDefaults
    private static let brightnessKey = "brightnessSyncSelection"
    private static let legacyBrightnessKey = "brightnessDisplayUUIDs"
    private static let shortcutKey = "shortcutDisplaySelection"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var shortcutSelection: ShortcutDisplaySelection {
        get {
            if let saved = defaults.stringArray(forKey: Self.shortcutKey) { return .selected(Set(saved)) }
            switch defaults.string(forKey: Self.shortcutKey) {
            case "all": return .all
            case "automatic": return .automatic
            default:
                if let previous = defaults.string(forKey: "shortcutDisplayUUID") ?? defaults.string(forKey: "targetDisplayUUID") {
                    return .selected([previous])
                }
                return .automatic
            }
        }
        nonmutating set {
            switch newValue {
            case .automatic: defaults.set("automatic", forKey: Self.shortcutKey)
            case .all: defaults.set("all", forKey: Self.shortcutKey)
            case .selected(let uuids): defaults.set(uuids.sorted(), forKey: Self.shortcutKey)
            }
        }
    }

    public func migrateDisplaySelections() {
        let previous = defaults.string(forKey: "targetDisplayUUID")
        if defaults.object(forKey: Self.shortcutKey) == nil {
            let previousSelection = shortcutSelection
            shortcutSelection = previousSelection
        }
        if let previous, defaults.object(forKey: Self.brightnessKey) == nil,
           defaults.object(forKey: Self.legacyBrightnessKey) == nil {
            setBrightnessSelection(BrightnessSelection(followerUUIDs: [previous]))
        }
        defaults.removeObject(forKey: "shortcutDisplayUUID")
        defaults.removeObject(forKey: "targetDisplayUUID")
    }

    public func brightnessSelection(in displays: [Display], rememberDefault: Bool = true) -> BrightnessSelection {
        if let saved = defaults.dictionary(forKey: Self.brightnessKey),
           let followers = saved["followers"] as? [String] {
            return BrightnessSelection(sourceUUID: saved["source"] as? String, followerUUIDs: Set(followers))
        }
        if let saved = defaults.stringArray(forKey: Self.legacyBrightnessKey) {
            return BrightnessSelection(followerUUIDs: Set(saved))
        }
        // Keep the two-display setup working on first launch. Save the choice so a later
        // disconnect or change to the shortcut does not silently change brightness targets.
        guard let display = DisplayPolicy.shortcutTargets(in: displays, selection: .automatic).first,
              (try? DisplayPolicy.validate(display, among: displays)) != nil else { return BrightnessSelection(followerUUIDs: []) }
        let selection = BrightnessSelection(followerUUIDs: [display.uuid])
        if rememberDefault { setBrightnessSelection(selection) }
        return selection
    }

    public func setBrightnessSelection(_ selection: BrightnessSelection) {
        var saved: [String: Any] = ["followers": selection.followerUUIDs.sorted()]
        if let sourceUUID = selection.sourceUUID { saved["source"] = sourceUUID }
        defaults.set(saved, forKey: Self.brightnessKey)
    }
}
