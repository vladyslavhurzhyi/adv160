import Foundation

/// Google 11.4 GMSNavigationManeuver values → RoadSync content icons.
/// Sources and on-bike verification requirements: docs/DISPLAY-NAVIGATION.md.
struct DashManeuver: Equatable {
    let icon: UInt8
    let label: String

    static func fromGoogle(rawValue: Int, exit: Int = 0) -> DashManeuver {
        switch rawValue {
        case 1: return .init(icon: 41, label: "DEPART")
        case 2: return .init(icon: 40, label: "ARRIVE")
        case 3: return .init(icon: 61, label: "ARRIVE LEFT")
        case 4: return .init(icon: 52, label: "ARRIVE RIGHT")
        case 5, 65: return .init(icon: 39, label: "STRAIGHT")
        case 6, 33: return .init(icon: 53, label: "LEFT")
        case 7, 34: return .init(icon: 44, label: "RIGHT")
        case 8, 19, 24, 35: return .init(icon: 57, label: "KEEP LEFT")
        case 9, 20, 25, 36: return .init(icon: 48, label: "KEEP RIGHT")
        case 10, 26, 37: return .init(icon: 55, label: "SLIGHT LEFT")
        case 11, 27, 38: return .init(icon: 46, label: "SLIGHT RIGHT")
        case 12, 28, 39: return .init(icon: 54, label: "SHARP LEFT")
        case 13, 29, 40: return .init(icon: 45, label: "SHARP RIGHT")
        case 14, 30, 41: return .init(icon: 47, label: "U-TURN")
        case 15, 31, 42: return .init(icon: 56, label: "U-TURN LEFT")
        case 16...18: return .init(icon: 42, label: "MERGE")
        case 22: return .init(icon: 59, label: "RAMP LEFT")
        case 23: return .init(icon: 50, label: "RAMP RIGHT")
        case 43...60:
            // Clockwise / counterclockwise variants alternate in Google's enum.
            let clockwise = rawValue % 2 == 1
            let icon: UInt8 = (1...8).contains(exit)
                ? UInt8((clockwise ? 61 : 69) + exit) : (clockwise ? 49 : 58)
            return .init(icon: icon, label: exit > 0 ? "EXIT \(exit)" : "ROUNDABOUT")
        case 61: return .init(icon: 51, label: "EXIT ROUNDABOUT")
        case 62: return .init(icon: 60, label: "EXIT ROUNDABOUT")
        case 63, 64: return .init(icon: 78, label: "FERRY")
        default: return .init(icon: 92, label: "FOLLOW ROUTE") // Never invent a turn.
        }
    }

    static func distance(_ meters: Double) -> String {
        guard meters.isFinite, meters >= 0 else { return "--" }
        return meters < 1000 ? "\(Int(meters.rounded())) m" : String(format: "%.1f km", meters / 1000)
    }
}
