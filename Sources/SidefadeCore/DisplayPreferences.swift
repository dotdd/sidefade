import Foundation

public struct DisplayPreferences {
    private let defaults: UserDefaults
    private static let brightnessKey = "brightnessDisplayUUIDs"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var shortcutDisplayUUID: String? {
        get { defaults.string(forKey: "shortcutDisplayUUID") }
        nonmutating set { defaults.set(newValue, forKey: "shortcutDisplayUUID") }
    }

    public func migrateSharedTarget() {
        guard let previous = defaults.string(forKey: "targetDisplayUUID") else { return }
        if shortcutDisplayUUID == nil { shortcutDisplayUUID = previous }
        if defaults.object(forKey: Self.brightnessKey) == nil {
            setBrightnessDisplays([previous])
        }
        defaults.removeObject(forKey: "targetDisplayUUID")
    }

    public func brightnessDisplays(in displays: [Display], rememberDefault: Bool = true) -> Set<String> {
        if let saved = defaults.stringArray(forKey: Self.brightnessKey) { return Set(saved) }
        // Keep the two-display setup working on first launch. Save the choice so a later
        // disconnect or change to the shortcut does not silently change brightness targets.
        guard let onlySecondary = DisplayPolicy.target(in: displays, preferredUUID: nil),
              (try? DisplayPolicy.validate(onlySecondary, among: displays)) != nil else { return [] }
        let selection: Set<String> = [onlySecondary.uuid]
        if rememberDefault { setBrightnessDisplays(selection) }
        return selection
    }

    public func setBrightnessDisplays(_ uuids: Set<String>) {
        defaults.set(uuids.sorted(), forKey: Self.brightnessKey)
    }
}
