import Foundation

/// What each handlebar button does.
enum ButtonActions {
    @MainActor
    static func handle(_ function: ButtonFunction, log: @escaping (String) -> Void) {
        switch function {
        case .select:
            log(MediaControl.send(.togglePlayPause))
        case .next:
            log(MediaControl.send(.next))
        case .previous:
            log(MediaControl.send(.previous))
        case .volumeUp:
            VolumeControl.step(0.05, completion: log)
        case .volumeDown:
            VolumeControl.step(-0.05, completion: log)
        default:
            break
        }
    }
}
