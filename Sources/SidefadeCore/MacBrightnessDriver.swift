import AppKit
import CoreGraphics
import Darwin
import Foundation

@MainActor public final class MacBrightnessDriver: BrightnessDriving {
    private typealias ReadBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias WriteBrightness = @convention(c) (UInt32, Float) -> Int32
    private typealias ReadAutomatic = @convention(c) (UInt32, UnsafeMutablePointer<Bool>) -> Int32
    private typealias WriteAutomatic = @convention(c) (UInt32, Bool) -> Int32
    private typealias HasAutomatic = @convention(c) (UInt32) -> Bool
    private let framework: UnsafeMutableRawPointer?
    private let readBrightness: ReadBrightness?
    private let writeBrightness: WriteBrightness?
    private let readAutomatic: ReadAutomatic?
    private let writeAutomatic: WriteAutomatic?
    private let hasAutomatic: HasAutomatic?

    public var isSupported: Bool {
        readBrightness != nil && writeBrightness != nil && readAutomatic != nil
            && writeAutomatic != nil && hasAutomatic != nil
    }

    public init() {
        let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        framework = handle
        func resolve<T>(_ name: String, as type: T.Type) -> T? {
            guard let handle, let address = dlsym(handle, name) else { return nil }
            return unsafeBitCast(address, to: type)
        }
        readBrightness = resolve("DisplayServicesGetBrightness", as: ReadBrightness.self)
        writeBrightness = resolve("DisplayServicesSetBrightness", as: WriteBrightness.self)
        readAutomatic = resolve("DisplayServicesAmbientLightCompensationEnabled", as: ReadAutomatic.self)
        writeAutomatic = resolve("DisplayServicesEnableAmbientLightCompensation", as: WriteAutomatic.self)
        hasAutomatic = resolve("DisplayServicesHasAmbientLightCompensation", as: HasAutomatic.self)
    }

    private func validate(_ display: Display) throws {
        guard isSupported, CGDisplayIsActive(display.id) != 0,
              let uuid = CGDisplayCreateUUIDFromDisplayID(display.id)?.takeRetainedValue(),
              CFUUIDCreateString(nil, uuid) as String == display.uuid else {
            throw SidefadeError.message(L10n.text("Native brightness control cannot access %@.", display.name))
        }
    }

    public func brightness(of display: Display) throws -> Float {
        try validate(display)
        var value: Float = .nan
        let result = readBrightness!(display.id, &value)
        guard result == 0, value.isFinite, (0...1).contains(value) else {
            throw SidefadeError.message(L10n.text("Cannot read brightness on %1$@ (macOS error %2$@).", display.name, String(result)))
        }
        return value
    }

    public func setBrightness(_ value: Float, on display: Display) throws {
        try validate(display)
        guard (CGDisplayIsMain(display.id) != 0) == display.isMain, value.isFinite, (0...1).contains(value) else {
            throw SidefadeError.message(L10n.text("Could not apply the brightness change to %@.", display.name))
        }
        try write(value, on: display)
    }

    public func forwardManualBrightness(_ value: Float, to source: Display) throws {
        try setBrightness(value, on: source)
    }

    private func write(_ value: Float, on display: Display) throws {
        let result = writeBrightness!(display.id, value)
        guard result == 0 else {
            throw SidefadeError.message(L10n.text("Cannot set brightness on %1$@ (macOS error %2$@).", display.name, String(result)))
        }
    }

    public func supportsAutomaticBrightness(of display: Display) throws -> Bool {
        try validate(display)
        return hasAutomatic!(display.id)
    }

    public func automaticBrightness(of display: Display) throws -> Bool? {
        guard try supportsAutomaticBrightness(of: display) else { return nil }
        var enabled = false
        let result = readAutomatic!(display.id, &enabled)
        guard result == 0 else {
            throw SidefadeError.message(L10n.text("Cannot read automatic brightness on %1$@ (macOS error %2$@).", display.name, String(result)))
        }
        return enabled
    }

    public func setAutomaticBrightness(_ enabled: Bool, on display: Display) throws {
        try validate(display)
        // A display identified as main can be a follower of an explicitly chosen source.
        guard enabled || display.isMain || CGDisplayIsMain(display.id) == 0 else {
            throw SidefadeError.message(L10n.text("%@ became the main display before its sensor could be disabled.", display.name))
        }
        let result = writeAutomatic!(display.id, enabled)
        guard result == 0, try automaticBrightness(of: display) == enabled else {
            throw SidefadeError.message(L10n.text("Cannot change automatic brightness on %1$@ (macOS error %2$@).", display.name, String(result)))
        }
    }
}
