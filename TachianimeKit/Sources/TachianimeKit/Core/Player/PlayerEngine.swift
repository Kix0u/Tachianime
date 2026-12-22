import AVFoundation
import UIKit

// MARK: - Shared player value types

enum PlayerAspectMode: String, CaseIterable, Identifiable, Sendable {
    case fit
    case fill
    case zoom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fit: return "Ajuster"
        case .fill: return "Remplir"
        case .zoom: return "Zoom"
        }
    }

    var systemImage: String {
        switch self {
        case .fit: return "rectangle.arrowtriangle.2.inward"
        case .fill: return "rectangle.arrowtriangle.2.outward"
        case .zoom: return "plus.magnifyingglass"
        }
    }
}

struct PlaybackTrack: Identifiable, Hashable, Sendable {
    var id: Int
    var title: String
    var language: String?
    var isSelected: Bool
    var isExternal: Bool
    var codec: String?
}

enum PlayerPlaybackState: Equatable, Sendable {
    case idle
    case loading
    case ready
    case playing
    case paused
    case buffering
    case ended
    case failed(String)
}

// MARK: - Engine protocol

/// A rendering backend. Every method and callback runs on the main actor.
@MainActor
protocol PlayerEngine: AnyObject {
    var view: UIView { get }
    var engineName: String { get }
    var supportsPictureInPicture: Bool { get }

    var onTimeUpdate: ((Double, Double) -> Void)? { get set }
    var onStateChange: ((PlayerPlaybackState) -> Void)? { get set }
    var onTracksChanged: (([PlaybackTrack], [PlaybackTrack]) -> Void)? { get set }
    var onPipStateChange: ((Bool) -> Void)? { get set }

    func load(
        url: URL,
        headers: [String: String],
        subtitles: [VideoSubtitle],
        startPosition: Double,
        autoplay: Bool,
        aspectMode: PlayerAspectMode,
        rate: Float
    )
    func play()
    func pause()
    func seek(to time: Double)
    func setRate(_ rate: Float)
    func setAspectMode(_ mode: PlayerAspectMode)
    func selectAudioTrack(id: Int)
    func selectSubtitleTrack(id: Int)
    func setPictureInPicture(_ enabled: Bool)
    func teardown()
}
