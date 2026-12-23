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

/// The dashboard can report either track keys or explicit volume functions.
enum DashButtonRouting {
    static func mediaAction(_ function: ButtonFunction, volumePage: Bool) -> ButtonFunction? {
        switch function {
        case .next: return volumePage ? .volumeDown : .next
        case .previous: return volumePage ? .volumeUp : .previous
        case .select, .volumeUp, .volumeDown: return function
        default: return nil
        }
    }
}

/// Track/menu holds act once per quiet gap. Volume uses a fixed rate limit:
/// rejected notifications must not keep pushing its next allowed time forward.
struct ButtonRepeatGate {
    private var last: (function: ButtonFunction, at: TimeInterval)?

    mutating func accept(_ function: ButtonFunction, volumePage: Bool,
                         menuOpen: Bool, now: TimeInterval) -> Bool {
        guard now.isFinite else { return false }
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
