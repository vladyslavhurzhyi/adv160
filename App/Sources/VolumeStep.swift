import Foundation

/// Pure arithmetic shared by the device controller and regression tests.
enum VolumeStep {
    static func isFresh(receivedAt: TimeInterval, now: TimeInterval) -> Bool {
        let age = now - receivedAt
        return age.isFinite && age >= 0 && age < 1
    }

    static func target(current: Float, delta: Float, minimum: Float = 0, maximum: Float = 1) -> Float? {
        guard current.isFinite, delta.isFinite, minimum.isFinite, maximum.isFinite,
              minimum < maximum else { return nil }
        return min(maximum, max(minimum, current + delta))
    }

    static func confirmed(actual: Float, requested: Float) -> Bool {
        actual.isFinite && requested.isFinite && abs(actual - requested) < 0.015
    }
}

/// Rider setting: which physical direction sends Previous (01) and which sends Next (02).
/// Default: physical up = Previous, down = Next (old builds made Next louder and the
/// rider heard "down = louder"). One switch fixes the direction without a rebuild.
enum ButtonDirection {
    static let swapKey = "swapUpDown"
    static var swapped: Bool {
        get { UserDefaults.standard.bool(forKey: swapKey) }
        set { UserDefaults.standard.set(newValue, forKey: swapKey) }
    }

    /// The function the rider's physical up/down press means, after the optional swap.
    static func physical(_ function: ButtonFunction, swapped: Bool) -> ButtonFunction {
        guard swapped else { return function }
        switch function {
        case .next: return .previous
        case .previous: return .next
        default: return function
        }
    }
}

/// The dashboard can report either track keys or explicit volume functions.
enum DashButtonRouting {
    static func mediaAction(_ function: ButtonFunction, volumePage: Bool, swapped: Bool = false) -> ButtonFunction? {
        switch ButtonDirection.physical(function, swapped: swapped) {
        case .next: return volumePage ? .volumeDown : .next
        case .previous: return volumePage ? .volumeUp : .previous
        case .select, .volumeUp, .volumeDown: return function
        default: return nil
        }
    }

    /// Volume bar for the dash: ten ASCII cells, the dash font has no block glyphs.
    static func volumeBar(_ percent: Int) -> String {
        let filled = max(0, min(10, Int((Double(percent) / 10).rounded())))
        return String(repeating: "#", count: filled) + String(repeating: "-", count: 10 - filled)
    }
}

/// Track/menu holds act once per quiet gap. Volume uses a fixed rate limit:
/// rejected notifications must not keep pushing its next allowed time forward.
struct ButtonRepeatGate {
    private var last: (function: ButtonFunction, at: TimeInterval)?

    mutating func accept(_ function: ButtonFunction, volumePage: Bool,
                         menuOpen: Bool, now: TimeInterval) -> Bool {
        guard now.isFinite else { return false }
        // Direction does not matter for the gate: both directions are volume keys.
        let action = menuOpen ? nil : DashButtonRouting.mediaAction(function, volumePage: volumePage)
        let volume = action == .volumeUp || action == .volumeDown
        if let previous = last, previous.function == function,
           now >= previous.at, now - previous.at < (volume ? 0.18 : 0.45) {
            if !volume { last = (function, now) }
            return false
        }
        last = (function, now)
        return true
    }
}
