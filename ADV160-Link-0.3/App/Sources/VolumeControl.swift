import SwiftUI
import MediaPlayer

/// Experimental slider-driven adjustment. iOS exposes no public programmatic
/// system-volume setter; foreground/background behavior needs device testing.
enum VolumeControl {
    static weak var view: MPVolumeView?

    static func step(_ delta: Float) -> String {
        guard let view, view.window != nil,
              let slider = view.subviews.compactMap({ $0 as? UISlider }).first,
              slider.isEnabled else {
            return "Volume control unavailable; open the app on iPhone"
        }
        let requested = min(slider.maximumValue, max(slider.minimumValue, slider.value + delta))
        slider.setValue(requested, animated: false)
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchUpInside)
        return "Volume requested: \(Int(requested * 100))% (verify on iPhone)"
    }
}

struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        VolumeControl.view = view
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
