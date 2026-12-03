import Foundation

/// The dashboard reports repeats, not key-up. Infer release after a quiet gap.
/// This is heuristic: rapid separate taps can look like a hold.
final class TrackPressGesture {
    private var function: ButtonFunction?
    private var started: TimeInterval = 0
    private var last: TimeInterval = 0
    private var held = false
    private var release: DispatchWorkItem?
    private var emit: ((ButtonFunction) -> Void)?

    func cancel() {
        release?.cancel()
        release = nil
        function = nil
        emit = nil
        held = false
    }

    func receive(_ incoming: ButtonFunction, emit: @escaping (ButtonFunction) -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        if function != incoming || now - last >= 0.5 { finish() }
        if function == nil {
            function = incoming
            started = now
            held = false
        }
        last = now
        self.emit = emit
        release?.cancel()
        // One volume step per hold, never a track action as well.
        if !held && now - started >= 0.6 {
            held = true
            emit(incoming == .next ? .volumeDown : .volumeUp)
        }
        let work = DispatchWorkItem { [weak self] in self?.finish() }
        release = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func finish() {
        let pending = function
        let callback = emit
        let wasHeld = held
        cancel()
        if let pending, !wasHeld { callback?(pending) }
    }
}
