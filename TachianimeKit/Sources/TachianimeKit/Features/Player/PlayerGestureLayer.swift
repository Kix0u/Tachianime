import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// Full screen transparent layer handling every player gesture.
struct PlayerGestureLayer: View {
    @ObservedObject var model: PlayerViewModel

    var body: some View {
        PlayerGestureRepresentable(model: model)
    }
}

private struct PlayerGestureRepresentable: UIViewRepresentable {
    @ObservedObject var model: PlayerViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    func makeUIView(context: Context) -> PlayerGestureUIView {
        let view = PlayerGestureUIView(frame: .zero)
        view.backgroundColor = .clear
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: PlayerGestureUIView, context: Context) {
        context.coordinator.model = model
        let active = model.gesturesActive
        uiView.isUserInteractionEnabled = active
        if !active {
            context.coordinator.cancelActiveGesture()
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var model: PlayerViewModel
        private weak var gestureView: PlayerGestureUIView?
        private let volumeControl = SystemVolumeControl()

        private var dragMode: DragMode = .none
        private var dragStartLocation: CGPoint = .zero
        private var dragStartTime: Double = 0
        private var dragPreviewTime: Double = 0
        private var dragStartBrightness: Float = 0.5
        private var dragStartVolume: Float = 0.5
        private var isBoostActive = false
        private var lastHUDDate: Date = .distantPast

        private enum DragMode {
            case none
            case seek
            case brightness
            case volume
        }

        init(model: PlayerViewModel) {
            self.model = model
            super.init()
        }

        func attach(to view: PlayerGestureUIView) {
            gestureView = view
            view.clipsToBounds = true

            let volumeView = volumeControl.volumeView
            volumeView.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
            volumeView.alpha = 0.01
            volumeView.isUserInteractionEnabled = false
            view.addSubview(volumeView)
            volumeView.setNeedsLayout()
            volumeView.layoutIfNeeded()

            view.onSingleTap = { [weak self] _ in
                self?.handleSingleTap()
            }
            view.onDoubleTap = { [weak self] location in
                self?.handleDoubleTap(at: location)
            }
            view.onLongPressBegan = { [weak self] in
                self?.beginBoost()
            }
            view.onLongPressEnded = { [weak self] in
                self?.endBoost()
            }
            view.onPanBegan = { [weak self] location in
                self?.beginDrag(at: location)
            }
            view.onPanChanged = { [weak self] translation in
                self?.updateDrag(translation: translation)
            }
            view.onPanEnded = { [weak self] in
                self?.endDrag()
            }
            view.onPanCancelled = { [weak self] in
                self?.cancelDrag()
            }
        }

        func cancelActiveGesture() {
            if isBoostActive {
                isBoostActive = false
                model.endTemporaryBoost()
            }
            if dragMode != .none {
                dragMode = .none
                model.dismissHUD(after: 0.3)
            }
        }

        // MARK: - Taps

        private func handleSingleTap() {
            guard model.gesturesActive, !isBoostActive else { return }
            model.toggleControls()
        }

        private func handleDoubleTap(at location: CGPoint) {
            guard model.gesturesActive else { return }
            let width = max(gestureView?.bounds.width ?? 1, 1)
            let seconds = model.doubleTapSeekSeconds
            let forward = location.x >= width / 2
            let delta = forward ? seconds : -seconds
            model.seek(by: delta)
            model.showTransientHUD(
                kind: .seek,
                systemImage: forward ? "goforward.10" : "gobackward.10",
                text: "\(forward ? "+" : "−")\(Int(seconds.rounded())) s",
                progress: nil,
                autoHide: 0.8
            )
        }

        // MARK: - Long press

        private func beginBoost() {
            guard model.gesturesActive, model.isPlaying, !isBoostActive else { return }
            isBoostActive = true
            dragMode = .none
            model.beginTemporaryBoost()
        }

        private func endBoost() {
            guard isBoostActive else { return }
            isBoostActive = false
            model.endTemporaryBoost()
        }

        // MARK: - Pan gestures

        private func beginDrag(at location: CGPoint) {
            guard model.gesturesActive else { return }
            dragStartLocation = location
            dragMode = .none
            dragStartTime = model.currentTime
            dragPreviewTime = model.currentTime
            if let screen = gestureView?.window?.windowScene?.screen {
                dragStartBrightness = Float(screen.brightness)
            } else {
                dragStartBrightness = 0.5
            }
            dragStartVolume = volumeControl.volume
        }

        private func updateDrag(translation: CGPoint) {
            guard model.gesturesActive, let view = gestureView else { return }
            let width = max(view.bounds.width, 1)
            let height = max(view.bounds.height, 1)
            let dx = translation.x
            let dy = translation.y

            if dragMode == .none {
                guard abs(dx) > 12 || abs(dy) > 12 else { return }
                if abs(dx) > abs(dy) * 1.15 {
                    guard model.duration > 0 else { return }
                    dragMode = .seek
                    dragPreviewTime = min(max(dragStartTime, 0), model.duration)
                    lastHUDDate = .distantPast
                } else if abs(dy) > abs(dx) * 1.15 {
                    dragMode = dragStartLocation.x < width / 2 ? .brightness : .volume
                    lastHUDDate = .distantPast
                } else {
                    return
                }
            }

            let now = Date()
            switch dragMode {
            case .none:
                break
            case .seek:
                let total = max(model.duration, 0.1)
                let secondsPerPoint = 0.25
                let deltaSeconds = Double(dx) * secondsPerPoint
                let target = min(max(dragStartTime + deltaSeconds, 0), total)
                dragPreviewTime = target
                if now.timeIntervalSince(lastHUDDate) >= 0.05 {
                    lastHUDDate = now
                    let deltaValue = Int(deltaSeconds.rounded())
                    let sign = deltaValue >= 0 ? "+" : "−"
                    model.showTransientHUD(
                        kind: .seek,
                        systemImage: "clock.arrow.circlepath",
                        text: "\(PlayerTimeFormatter.string(target)) · \(sign)\(abs(deltaValue)) s",
                        progress: total > 0 ? target / total : nil,
                        autoHide: nil
                    )
                }
            case .brightness:
                let delta = -Float(dy / height) * 1.1
                let value = min(max(dragStartBrightness + delta, 0), 1)
                view.window?.windowScene?.screen.brightness = CGFloat(value)
                if now.timeIntervalSince(lastHUDDate) >= 0.05 {
                    lastHUDDate = now
                    model.showTransientHUD(
                        kind: .brightness,
                        systemImage: value <= 0.02 ? "sun.min.fill" : "sun.max.fill",
                        text: "Luminosité \(Int((value * 100).rounded())) %",
                        progress: Double(value),
                        autoHide: nil
                    )
                }
            case .volume:
                let delta = -Float(dy / height)
                let value = min(max(dragStartVolume + delta, 0), 1)
                volumeControl.volume = value
                if now.timeIntervalSince(lastHUDDate) >= 0.05 {
                    lastHUDDate = now
                    model.showTransientHUD(
                        kind: .volume,
                        systemImage: value <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                        text: "Volume \(Int((value * 100).rounded())) %",
                        progress: Double(value),
                        autoHide: nil
                    )
                }
            }
        }

        private func endDrag() {
            let mode = dragMode
            dragMode = .none
            switch mode {
            case .seek:
                model.seek(to: dragPreviewTime)
                model.dismissHUD(after: 0.6)
            case .brightness, .volume:
                model.dismissHUD(after: 0.6)
            case .none:
                break
            }
        }

        private func cancelDrag() {
            if dragMode != .none {
                model.dismissHUD(after: 0.3)
            }
            dragMode = .none
        }
    }
}

// MARK: - UIKit gesture view

final class PlayerGestureUIView: UIView {
    var onSingleTap: ((CGPoint) -> Void)?
    var onDoubleTap: ((CGPoint) -> Void)?
    var onLongPressBegan: (() -> Void)?
    var onLongPressEnded: (() -> Void)?
    var onPanBegan: ((CGPoint) -> Void)?
    var onPanChanged: ((CGPoint) -> Void)?
    var onPanEnded: (() -> Void)?
    var onPanCancelled: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUpRecognizers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUpRecognizers()
    }

    private func setUpRecognizers() {
        let single = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        single.numberOfTapsRequired = 1
        let double = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.allowableMovement = 24

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false

        addGestureRecognizer(single)
        addGestureRecognizer(double)
        addGestureRecognizer(longPress)
        addGestureRecognizer(pan)
    }

    @objc private func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
        onSingleTap?(recognizer.location(in: self))
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        onDoubleTap?(recognizer.location(in: self))
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            onLongPressBegan?()
        case .ended, .cancelled, .failed:
            onLongPressEnded?()
        default:
            break
        }
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            onPanBegan?(recognizer.location(in: self))
        case .changed:
            onPanChanged?(recognizer.translation(in: self))
        case .ended:
            onPanEnded?()
        case .cancelled, .failed:
            onPanCancelled?()
        default:
            break
        }
    }
}

// MARK: - System volume

/// Drives the system volume through a hidden MPVolumeView slider.
@MainActor
final class SystemVolumeControl {
    let volumeView = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 24, height: 24))

    private var slider: UISlider? {
        if let direct = volumeView.subviews.compactMap({ $0 as? UISlider }).first {
            return direct
        }
        return SystemVolumeControl.findSlider(in: volumeView)
    }

    private static func findSlider(in view: UIView) -> UISlider? {
        for subview in view.subviews {
            if let slider = subview as? UISlider {
                return slider
            }
            if let nested = findSlider(in: subview) {
                return nested
            }
        }
        return nil
    }

    var volume: Float {
        get {
            slider?.value ?? AVAudioSession.sharedInstance().outputVolume
        }
        set {
            let clamped = min(max(newValue, 0), 1)
            if slider == nil {
                // Force the hidden MPVolumeView to build its slider, then retry once.
                volumeView.setNeedsLayout()
                volumeView.layoutIfNeeded()
            }
            guard let slider else { return }
            slider.value = clamped
            slider.sendActions(for: .touchUpInside)
        }
    }
}
