import Combine
import AVFoundation
import Foundation

enum DashPage: String, CaseIterable {
    case music = "Music"
    case navigation = "Navigation"
}

final class RideState: ObservableObject {
    @Published private(set) var isAudioPlaying = false
    @Published private(set) var volumePercent = 0
    var feedback: String?
    var feedbackUntil = Date.distantPast
    var navigationScreen: LiveScreen?
    var navigationUpdatedAt = Date.distantPast

    func refresh() {
        #if os(iOS)
        isAudioPlaying = AVAudioSession.sharedInstance().isOtherAudioPlaying
        volumePercent = Int((AVAudioSession.sharedInstance().outputVolume * 100).rounded())
        #endif // macOS runner tests the projection model without an iOS audio session.
    }

    func showFeedback(_ text: String) {
        feedback = text
        feedbackUntil = Date().addingTimeInterval(3)
    }

    func rideScreen(colors: ScreenColors, page: DashPage = .music) -> LiveScreen {
        if page == .navigation {
            if navigationScreen != nil && Date().timeIntervalSince(navigationUpdatedAt) > 20 {
                return LiveScreen(header: "Navigation", line1: "Waiting for fresh guidance",
                    line2: "Check GPS on iPhone", leftAction: nil, rightAction: nil, colors: colors)
            }
            var screen = navigationScreen ?? LiveScreen(header: "Navigation", line1: "No active route",
                line2: "Start route on iPhone", leftAction: nil, rightAction: nil,
                colors: colors, contentIcon: 92)
            if Date() < feedbackUntil { screen.header += " Vol \(volumePercent)%" }
            return screen
        }
        return LiveScreen(header: "Music",
                   line1: "Volume \(volumePercent)%",
                   line2: Date() < feedbackUntil ? feedback : "UP/DOWN: tracks; hold: volume",
                   leftAction: isAudioPlaying ? DashIcon.pause : DashIcon.play,
                   rightAction: DashIcon.next,
                   colors: colors, contentIcon: 111)
    }
}
