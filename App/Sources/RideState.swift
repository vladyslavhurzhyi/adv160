import Combine
import AVFoundation
import Foundation

enum DashPage: String, CaseIterable {
    case music = "Music"
    case volume = "Volume"
    case navigation = "Navigation"

    // Navigation stays implemented but is hidden until it is ready for riding.
    static let availablePages: [DashPage] = [.music, .volume]
}

final class RideState: ObservableObject {
    @Published private(set) var isAudioPlaying = false
    @Published private(set) var volumePercent = 0
    var track: TrackInfo?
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
        if page == .volume {
            // "45%" and a ten-cell bar; the dash font is plain ASCII.
            return LiveScreen(header: "Volume", line1: "\(volumePercent)%",
                line2: DashButtonRouting.volumeBar(volumePercent),
                leftAction: nil, rightAction: nil, colors: colors)
        }
        if page == .navigation {
            if navigationScreen != nil && Date().timeIntervalSince(navigationUpdatedAt) > 20 {
                return LiveScreen(header: "Navigation", line1: "Waiting for fresh guidance",
                    line2: "Check GPS on iPhone", leftAction: nil, rightAction: nil, colors: colors)
            }
            var screen = navigationScreen ?? LiveScreen(header: "Navigation", line1: "No active route",
                line2: "Start route on iPhone", leftAction: nil, rightAction: nil,
                colors: colors)
            if Date() < feedbackUntil { screen.header += " Vol \(volumePercent)%" }
            return screen
        }
        // Song on the first line, artist in grey below. The dash cuts long text with "..."
        // itself, so send the full (30-character) text instead of splitting it.
        let title = LiveScreen.trimmed(track?.title)
        let artist = LiveScreen.trimmed(track?.artist)
        let showFeedback = Date() < feedbackUntil
        return LiveScreen(header: "Music",
                   line1: title ?? artist ?? (isAudioPlaying ? "Playing" : "Paused"),
                   line2: showFeedback ? feedback : (title != nil ? artist : nil),
                   leftAction: nil,
                   rightAction: nil,
                   colors: colors,
                   line2Color: showFeedback ? DashColor.white : DashColor.grey)
    }
}
