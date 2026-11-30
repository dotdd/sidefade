import Foundation

/// Animates verified regular brightness writes. The private native smooth setter is
/// deliberately avoided: it returned success but set a Studio Display XDR to 100%.
@MainActor public final class SmoothedBrightnessDriver: BrightnessDriving {
    private struct Transition {
        var display: Display
        var current: Float
        var goal: Float
        var lastTime: TimeInterval
    }
    private let driver: BrightnessDriving
    private let clock: () -> TimeInterval
    private let automaticallySchedule: Bool
    private var transitions: [String: Transition] = [:]
    private var failures: [String: Error] = [:]
    private var timer: Timer?
    public var isSupported: Bool { driver.isSupported }

    public init(driver: BrightnessDriving, automaticallySchedule: Bool = true,
                clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.driver = driver
        self.automaticallySchedule = automaticallySchedule
        self.clock = clock
    }

    public func brightness(of display: Display) throws -> Float {
        if let error = failures[display.uuid] { throw error }
        return try driver.brightness(of: display)
    }

    public func supportsAutomaticBrightness(of display: Display) throws -> Bool {
        try driver.supportsAutomaticBrightness(of: display)
    }
    public func automaticBrightness(of display: Display) throws -> Bool? {
        try driver.automaticBrightness(of: display)
    }
    public func setAutomaticBrightness(_ enabled: Bool, on display: Display) throws {
        try driver.setAutomaticBrightness(enabled, on: display)
    }
    public func setBrightness(_ value: Float, on display: Display) throws {
        try enqueue(value, on: display)
    }
    public func forwardManualBrightness(_ value: Float, to source: Display) throws {
        // Forward manual input immediately so the source can acknowledge it.
        try driver.forwardManualBrightness(value, to: source)
    }

    public func cancelBrightnessTransitions() {
        timer?.invalidate()
        timer = nil
        transitions.removeAll()
        failures.removeAll()
        driver.cancelBrightnessTransitions()
    }

    private func enqueue(_ value: Float, on display: Display) throws {
        guard value.isFinite, (0...1).contains(value) else {
            throw SidefadeError.message(L10n.text("Cannot animate an invalid brightness value."))
        }
        if let error = failures[display.uuid] { throw error }
        if var transition = transitions[display.uuid] {
            // Retarget the existing curve; don't restart from an old value or queue animations.
            transition.goal = value
            transition.display = display
            transitions[display.uuid] = transition
        } else {
            let current = try driver.brightness(of: display)
            guard current.isFinite, (0...1).contains(current) else {
                throw SidefadeError.message(L10n.text("Cannot animate from an invalid brightness reading."))
            }
            guard abs(current - value) > 0.0001 else { return }
            transitions[display.uuid] = Transition(display: display, current: current, goal: value,
                                                   lastTime: clock())
        }
        if automaticallySchedule, timer == nil {
            let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.advanceTransitions() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    // Internal so checks can advance a deterministic clock without sleeping.
    func advanceTransitions() {
        let now = clock()
        for uuid in Array(transitions.keys) {
            guard var transition = transitions[uuid] else { continue }
            let elapsed = min(max(now - transition.lastTime, 0), 0.1)
            guard elapsed > 0 else { continue }
            // A 70ms time constant follows moving goals continuously and eases to rest.
            let fraction = Float(1 - exp(-elapsed / 0.07))
            var next = transition.current + (transition.goal - transition.current) * fraction
            if abs(next - transition.goal) <= 0.0005 { next = transition.goal }
            do {
                try driver.setBrightness(next, on: transition.display)
                if next == transition.goal {
                    transitions.removeValue(forKey: uuid)
                } else {
                    transition.current = next
                    transition.lastTime = now
                    transitions[uuid] = transition
                }
            } catch {
                failures[uuid] = error
                transitions.removeValue(forKey: uuid)
            }
        }
        if transitions.isEmpty { timer?.invalidate(); timer = nil }
    }
}
