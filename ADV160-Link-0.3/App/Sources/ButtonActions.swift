import Foundation

/// What each handlebar button does.
enum ButtonActions {
    static func handle(_ function: ButtonFunction, log: @escaping (String) -> Void) {
        switch function {
        case .select:
            log(MediaControl.send(.togglePlayPause))
        case .next:
            log(MediaControl.send(.next))
        case .previous:
            log(MediaControl.send(.previous))
        case .volumeUp:
            log(VolumeControl.step(0.05))
        case .volumeDown:
            log(VolumeControl.step(-0.05))
        default:
            break
        }
    }
}
