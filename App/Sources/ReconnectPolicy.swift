import Foundation

/// Only a target that completed setup before may retry without user selection.
/// A known scooter keeps retrying (at most every 30 s): it may simply be switched off,
/// and giving up after a few failures left the rider deleting the pairing by hand.
enum ReconnectPolicy {
    static func delay(verified: Bool, userStopped: Bool, pairingLost: Bool,
                      attempts: Int, wasReady: Bool) -> TimeInterval? {
        guard verified, !userStopped, !pairingLost else { return nil }
        if wasReady { return 0 }
        return min(30, pow(2, Double(max(1, min(attempts, 10) + 1))))
    }
}
