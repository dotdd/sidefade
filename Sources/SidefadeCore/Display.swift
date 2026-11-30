import Foundation

public struct Display: Codable, Equatable {
    public let id: UInt32
    public let uuid: String
    public let name: String
    public let isMain: Bool
    public let isBuiltIn: Bool
    public let isPortrait: Bool
    public let isMirrored: Bool
    public let x: Int32
    public let y: Int32

    public init(id: UInt32, uuid: String, name: String, isMain: Bool,
                isBuiltIn: Bool, isPortrait: Bool, isMirrored: Bool,
                x: Int32 = 0, y: Int32 = 0) {
        self.id = id
        self.uuid = uuid
        self.name = name
        self.isMain = isMain
        self.isBuiltIn = isBuiltIn
        self.isPortrait = isPortrait
        self.isMirrored = isMirrored
        self.x = x
        self.y = y
    }

    public var label: String {
        let orientation = isPortrait ? L10n.text("Portrait") : L10n.text("Landscape")
        return isMain ? L10n.text("%1$@ · %2$@ · Main", name, orientation) : "\(name) · \(orientation)"
    }
}

public enum SidefadeError: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

public enum ShortcutDisplaySelection: Equatable {
    case automatic
    case all
    case selected(Set<String>)
}

public enum DisplayPolicy {
    public static func brightnessSource(in displays: [Display], preferredUUID: String?) -> Display? {
        if let preferredUUID { return displays.first { $0.uuid == preferredUUID } }
        return displays.first(where: \.isMain)
    }

    public static func nonPrimaryExternalDisplays(in displays: [Display]) -> [Display] {
        displays.filter { !$0.isMain && !$0.isBuiltIn }
    }

    public static func shortcutTargets(in displays: [Display], selection: ShortcutDisplaySelection) -> [Display] {
        let eligible = nonPrimaryExternalDisplays(in: displays)
        switch selection {
        case .automatic: return eligible.count == 1 ? eligible : []
        case .all: return eligible
        case .selected(let uuids): return eligible.filter { uuids.contains($0.uuid) }
        }
    }

    public static func validate(_ target: Display, among displays: [Display]) throws {
        guard displays.contains(where: { $0.uuid == target.uuid }) else {
            throw SidefadeError.message(L10n.text("The selected display is no longer connected."))
        }
        guard displays.count > 1 else {
            throw SidefadeError.message(L10n.text("Sidefade keeps at least one display on."))
        }
        guard displays.contains(where: \.isMain) else {
            throw SidefadeError.message(L10n.text("Sidefade could not identify the main display. Try again once your displays are connected."))
        }
        guard !target.isMain, !target.isBuiltIn else {
            throw SidefadeError.message(L10n.text("Choose an external display other than your main display."))
        }
        guard !displays.contains(where: \.isMirrored) else {
            throw SidefadeError.message(L10n.text("Turn off display mirroring in System Settings before using Sidefade."))
        }
    }
}

public struct RecoveryRecord: Codable, Equatable {
    public let targets: [Display]
    public let layout: [Display]
    public let bootSession: String

    public init(targets: [Display], layout: [Display], bootSession: String) {
        self.targets = targets
        self.layout = layout
        self.bootSession = bootSession
    }

    private enum CodingKeys: String, CodingKey { case targets, layout, bootSession }
    private enum LegacyKey: String, CodingKey { case target }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if values.contains(.targets) {
            targets = try values.decode([Display].self, forKey: .targets)
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKey.self)
            targets = [try legacy.decode(Display.self, forKey: .target)]
        }
        guard !targets.isEmpty, Set(targets.map(\.uuid)).count == targets.count else {
            throw DecodingError.dataCorruptedError(forKey: .targets, in: values,
                                                    debugDescription: "Expected distinct displays to restore.")
        }
        layout = try values.decode([Display].self, forKey: .layout)
        bootSession = try values.decode(String.self, forKey: .bootSession)
    }
}

@MainActor public protocol DisplayDriving: AnyObject {
    var isSupported: Bool { get }
    var bootSession: String { get }
    func activeDisplays() throws -> [Display]
    func disable(_ displays: [Display]) async throws
    func restore(_ record: RecoveryRecord) async throws
}

public protocol RecoveryStoring: AnyObject {
    func load() throws -> RecoveryRecord?
    func save(_ record: RecoveryRecord) throws
    func clear() throws
}

public final class FileRecoveryStore: RecoveryStoring {
    private let url: URL

    public init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sidefade/recovery.json")
    }

    public func load() throws -> RecoveryRecord? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(RecoveryRecord.self, from: Data(contentsOf: url))
    }

    public func save(_ record: RecoveryRecord) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: url, options: .atomic)
    }

    public func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
