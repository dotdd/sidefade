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
        "\(name) · \(isPortrait ? "Portrait" : "Landscape")\(isMain ? " · Main" : "")"
    }
}

public enum SidefadeError: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

public enum DisplayPolicy {
    public static func target(in displays: [Display], preferredUUID: String?) -> Display? {
        // A disconnected saved target must never silently switch to a different monitor.
        if let preferredUUID {
            return displays.first { $0.uuid == preferredUUID }
        }
        let secondaryDisplays = displays.filter { !$0.isMain && !$0.isBuiltIn }
        return secondaryDisplays.count == 1 ? secondaryDisplays[0] : nil
    }

    public static func validate(_ target: Display, among displays: [Display]) throws {
        guard displays.contains(where: { $0.uuid == target.uuid }) else {
            throw SidefadeError.message("The selected display is no longer connected.")
        }
        guard displays.count > 1 else {
            throw SidefadeError.message("Sidefade keeps at least one display on.")
        }
        guard !target.isMain, !target.isBuiltIn else {
            throw SidefadeError.message("Choose an external display other than your main display.")
        }
        guard !displays.contains(where: \.isMirrored) else {
            throw SidefadeError.message("Turn off display mirroring in System Settings before using Sidefade.")
        }
    }
}

public struct RecoveryRecord: Codable, Equatable {
    public let target: Display
    public let layout: [Display]
    public let bootSession: String

    public init(target: Display, layout: [Display], bootSession: String) {
        self.target = target
        self.layout = layout
        self.bootSession = bootSession
    }
}

@MainActor public protocol DisplayDriving: AnyObject {
    var isSupported: Bool { get }
    var bootSession: String { get }
    func activeDisplays() throws -> [Display]
    func disable(_ display: Display) async throws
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
