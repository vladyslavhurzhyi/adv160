import Foundation

/// Only a target that completed setup before may retry without user selection.
enum ReconnectPolicy {
    static func delay(verified: Bool, userStopped: Bool, pairingLost: Bool,
                      attempts: Int, wasReady: Bool) -> TimeInterval? {
        guard verified, !userStopped, !pairingLost, attempts < 6 else { return nil }
        if wasReady { return 0 }
        return min(30, pow(2, Double(max(1, attempts + 1))))
    }
}
