import SwiftUI
import MediaPlayer
import AVFoundation

/// MPVolumeView is the supported user-operated volume control. Sending actions to
/// its slider is best-effort, not a public system-volume setter. Never report a
/// successful change until the audio session reports the requested volume.
@MainActor
enum VolumeControl {
    static weak var view: MPVolumeView?
    /// Presses that arrived while a change was still being applied. They are summed,
    /// not queued: five quick "up" presses become one +25% request, none is dropped.
    private static var pendingDelta: Float = 0
    private static var pendingCompletions: [(String) -> Void] = []
    private static var lastPressAt: TimeInterval = 0
    private static var working = false

    static func step(_ delta: Float, completion: @escaping (String) -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        // Never replay presses kept from before iOS suspended the app.
        if now - lastPressAt > 1 && !working { pendingDelta = 0 }
        lastPressAt = now
        pendingDelta += delta
        pendingCompletions.append(completion)
        guard !working else { return }
        working = true
        Task { @MainActor in
            // A BLE event can wake the app while locked. Request only enough
            // background time to finish these presses; iOS still controls slider access.
            let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Handlebar volume", expirationHandler: nil)
            defer {
                working = false
                if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask) }
            }
            while abs(pendingDelta) > 0.001 {
                let batch = pendingDelta
                let callbacks = pendingCompletions
                pendingDelta = 0
                pendingCompletions = []
                guard VolumeStep.isFresh(receivedAt: lastPressAt, now: ProcessInfo.processInfo.systemUptime) else {
                    callbacks.forEach { $0("Volume unconfirmed: stale press; press again") }
                    continue
                }
                let result = await apply(batch)
                let presses = callbacks.count > 1 ? " [\(callbacks.count) presses]" : ""
                callbacks.forEach { $0(result + presses) }
            }
            // Opposite presses can cancel out; still answer every caller.
            let leftover = pendingCompletions
            pendingCompletions = []
            leftover.forEach { $0("Volume unchanged: presses cancelled out") }
        }
    }

    private static func slider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider { return slider }
        return view.subviews.lazy.compactMap { slider(in: $0) }.first
    }

    private static func apply(_ delta: Float) async -> String {
        let session = AVAudioSession.sharedInstance()
        let state = UIApplication.shared.applicationState == .active ? "foreground" : "background/inactive"
        guard let view, view.window != nil else {
            return "Volume unavailable: system slider is not attached (\(state)); open the app"
        }
        view.layoutIfNeeded()
        guard let slider = slider(in: view), slider.isEnabled else {
            return "Volume unavailable: route has no enabled system slider (\(state))"
        }
        let initialState = UIApplication.shared.applicationState
        let initialRoutes = session.currentRoute.outputs.map { $0.uid }
        let current = session.outputVolume
        guard let requested = VolumeStep.target(current: current, delta: delta,
                                                minimum: slider.minimumValue, maximum: slider.maximumValue) else {
            return "Volume unavailable: invalid slider range"
        }
        let percent = Int((requested * 100).rounded())
        if abs(current - requested) < 0.001 {
            return "Volume already at limit: \(percent)%"
        }
        slider.setValue(requested, animated: false)
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchUpInside)
        // UIKit updates the route asynchronously. Read the system value, never the
        // slider we just changed ourselves. Do not activate an audio session or
        // play silent audio: either could interfere with the rider's music app.
        for _ in 0..<4 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard view.window != nil,
                  UIApplication.shared.applicationState == initialState,
                  session.currentRoute.outputs.map({ $0.uid }) == initialRoutes else {
                return "Volume unconfirmed: app state, slider attachment or audio route changed; retry after it settles"
            }
            if VolumeStep.confirmed(actual: session.outputVolume, requested: requested) {
                return "Volume confirmed: \(percent)% (\(state))"
            }
        }
        let actual = Int((session.outputVolume * 100).rounded())
        let routes = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
        return "Volume unconfirmed: requested \(percent)%, observed \(actual)% (\(state), route=\(routes)); use the system slider or headset volume"
    }
}

struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        VolumeControl.view = view
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        VolumeControl.view = uiView
    }

    static func dismantleUIView(_ uiView: MPVolumeView, coordinator: ()) {
        if VolumeControl.view === uiView { VolumeControl.view = nil }
    }
}
