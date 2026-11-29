import AVFoundation
import PalmpadKit
import MediaPlayer
import SwiftUI
import UIKit

/// Makes the iPhone's volume buttons step the Mac's volume while the card is open
/// (design doc 5.7). The phone's own volume is put back to the middle after every press so
/// the buttons never run out of range; the hidden `MPVolumeView` both does that and stops
/// iOS from showing its volume HUD. The Lock Screen side is `NowPlayingActivity`.
@MainActor
final class MacMediaBridge {
    private let session: Session
    private var volumeObservation: NSKeyValueObservation?
    private var resetting = false
    private(set) var isActive = false

    /// Kept in the view hierarchy (see `HiddenVolumeView`); its slider sets the phone volume.
    let volumeView = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))

    init(session: Session) {
        self.session = session
    }

    func activate() {
        guard !isActive else { return }
        isActive = true
        // Ambient and mixable: never takes over Now Playing or pulls AirPods from the Mac.
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            NSLog("Audio session: \(error)")
        }
        centreVolume()
        volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.old, .new]) { [weak self] _, change in
            guard let self, let old = change.oldValue, let new = change.newValue else { return }
            DispatchQueue.main.async { self.volumeChanged(from: old, to: new) }
        }
    }

    func deactivate() {
        guard isActive else { return }
        isActive = false
        volumeObservation = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func volumeChanged(from old: Float, to new: Float) {
        if resetting {
            resetting = false
            return
        }
        guard new != old else { return }
        session.sendAudio(.stepVolume(up: new > old))
        centreVolume()
    }

    private func centreVolume() {
        guard let slider = volumeView.subviews.compactMap({ $0 as? UISlider }).first else { return }
        guard abs(AVAudioSession.sharedInstance().outputVolume - 0.5) > 0.01 else { return }
        resetting = true
        // Slightly later, or iOS ignores a change made inside its own volume callback.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { slider.value = 0.5 }
    }
}

/// Hosts the bridge's `MPVolumeView`, nearly invisible: it has to be on screen to work and
/// to keep the system volume HUD away.
struct HiddenVolumeView: UIViewRepresentable {
    var view: MPVolumeView

    func makeUIView(context: Context) -> MPVolumeView {
        view.alpha = 0.0001
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {}
}
