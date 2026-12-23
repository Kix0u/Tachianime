import AVFoundation
import AVKit
import CoreMedia
import UIKit

/// AVPlayerLayer backed view used by the native engine.
final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        guard let avLayer = self.layer as? AVPlayerLayer else { return AVPlayerLayer() }
        return avLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.backgroundColor = UIColor.black.cgColor
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .black
    }
}

/// Native AVPlayer based engine. Handles HLS and progressive MP4/MOV files, PiP and AirPlay.
@MainActor
final class AVPlayerEngine: NSObject, PlayerEngine, AVPictureInPictureControllerDelegate {
    let view: UIView
    var engineName: String { "AVPlayer" }
    var supportsPictureInPicture: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    var onTimeUpdate: ((Double, Double) -> Void)?
    var onStateChange: ((PlayerPlaybackState) -> Void)?
    var onTracksChanged: (([PlaybackTrack], [PlaybackTrack]) -> Void)?
    var onPipStateChange: ((Bool) -> Void)?

    private let surface: PlayerLayerView
    private let player = AVPlayer()
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var notificationObservers: [NSObjectProtocol] = []
    private var loadTask: Task<Void, Never>?
    private var pipController: AVPictureInPictureController?

    private var subtitleTempDir: URL?
    private var isReady = false
    private var isPreparing = false
    private var didReachEnd = false
    private var isHLSSource = false
    private var pendingStart: Double = 0
    private var pendingAutoplay = false
    private var desiredRate: Float = 1.0

    private var audibleGroup: AVMediaSelectionGroup?
    private var legibleGroup: AVMediaSelectionGroup?
    private var audioOptions: [AVMediaSelectionOption] = []
    private var subtitleOptions: [AVMediaSelectionOption] = []

    override init() {
        let layerView = PlayerLayerView(frame: .zero)
        self.surface = layerView
        self.view = layerView
        super.init()

        surface.playerLayer.player = player
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = true

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isReady else { return }
                self.emitCurrentTime()
            }
        }

        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor [weak self] in
                self?.handleTimeControlStatus(status)
            }
        }

        setupPictureInPicture()
    }

    // MARK: - PlayerEngine

    func load(
        url: URL,
        headers: [String: String],
        subtitles: [VideoSubtitle],
        startPosition: Double,
        autoplay: Bool,
        aspectMode: PlayerAspectMode,
        rate: Float
    ) {
        loadTask?.cancel()
        loadTask = nil
        cleanupItem()
        removeSubtitleTempDirectory()
        player.pause()
        player.replaceCurrentItem(with: nil)

        pendingStart = max(0, startPosition.isFinite ? startPosition : 0)
        pendingAutoplay = autoplay
        desiredRate = min(max(rate, 0.25), 3.0)
        isHLSSource = url.absoluteString.lowercased().contains(".m3u8")
        didReachEnd = false
        onStateChange?(.loading)
        setAspectMode(aspectMode)

        let directory = AVPlayerEngine.makeSubtitleDirectory()
        subtitleTempDir = directory

        loadTask = Task { [weak self] in
            guard let self else { return }
            let files = await AVPlayerEngine.prepareSubtitleFiles(subtitles, headers: headers, directory: directory)
            guard !Task.isCancelled else { return }
            let shouldCompose = !files.isEmpty && !self.isHLSSource
            let asset = await AVPlayerEngine.makeAsset(url: url, headers: headers, subtitleFiles: files, composeSubtitles: shouldCompose)
            guard !Task.isCancelled else { return }
            self.attachItem(AVPlayerItem(asset: asset))
        }
    }

    func play() {
        guard let item = player.currentItem else { return }
        if didReachEnd {
            didReachEnd = false
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if item.status == .readyToPlay && isReady {
            player.play()
            if desiredRate != 1.0 {
                player.rate = desiredRate
            }
        } else {
            pendingAutoplay = true
        }
    }

    func pause() {
        pendingAutoplay = false
        player.pause()
    }

    func seek(to time: Double) {
        let clamped = max(0, time.isFinite ? time : 0)
        didReachEnd = false
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        emitCurrentTime()
    }

    func setRate(_ rate: Float) {
        desiredRate = min(max(rate, 0.25), 3.0)
        if player.timeControlStatus == .playing || player.rate != 0 {
            player.rate = desiredRate
        }
    }

    func setAspectMode(_ mode: PlayerAspectMode) {
        switch mode {
        case .fit:
            surface.playerLayer.videoGravity = .resizeAspect
            surface.transform = .identity
        case .fill:
            surface.playerLayer.videoGravity = .resizeAspectFill
            surface.transform = .identity
        case .zoom:
            surface.playerLayer.videoGravity = .resizeAspectFill
            surface.transform = CGAffineTransform(scaleX: 1.18, y: 1.18)
        case .stretch:
            surface.playerLayer.videoGravity = .resize
            surface.transform = .identity
        case .original:
            surface.playerLayer.videoGravity = .resizeAspect
            surface.transform = .identity
        }
    }

    func selectAudioTrack(id: Int) {
        guard let item = player.currentItem,
              let group = audibleGroup,
              id >= 0, id < audioOptions.count else { return }
        item.select(audioOptions[id], in: group)
        publishTracks()
    }

    func selectSubtitleTrack(id: Int) {
        guard let item = player.currentItem, let group = legibleGroup else { return }
        if id >= 0, id < subtitleOptions.count {
            item.select(subtitleOptions[id], in: group)
        } else {
            item.select(nil, in: group)
        }
        publishTracks()
    }

    func setPictureInPicture(_ enabled: Bool) {
        guard let pipController else {
            onPipStateChange?(false)
            return
        }
        if enabled {
            if !pipController.isPictureInPictureActive {
                pipController.startPictureInPicture()
            }
        } else if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        }
    }

    func teardown() {
        loadTask?.cancel()
        loadTask = nil
        cleanupItem()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        if let pipController {
            pipController.delegate = nil
            if pipController.isPictureInPictureActive {
                pipController.stopPictureInPicture()
            }
            self.pipController = nil
        }
        surface.playerLayer.player = nil
        removeSubtitleTempDirectory()
        onTimeUpdate = nil
        onStateChange = nil
        onTracksChanged = nil
        onPipStateChange = nil
    }

    // MARK: - Item lifecycle

    private func cleanupItem() {
        statusObservation?.invalidate()
        statusObservation = nil
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        notificationObservers.removeAll()
        audibleGroup = nil
        legibleGroup = nil
        audioOptions = []
        subtitleOptions = []
        isReady = false
        isPreparing = false
        didReachEnd = false
    }

    private func attachItem(_ item: AVPlayerItem) {
        cleanupItem()
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let message = item.error?.localizedDescription
            Task { @MainActor [weak self] in
                self?.handleItemStatus(status, errorDescription: message)
            }
        }
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleDidReachEnd()
                }
            }
        )
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
                let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
                    ?? "La lecture a été interrompue."
                Task { @MainActor [weak self] in
                    self?.onStateChange?(.failed(message))
                }
            }
        )
        notificationObservers.append(
            NotificationCenter.default.addObserver(forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isReady else { return }
                    self.onStateChange?(.buffering)
                }
            }
        )
        player.replaceCurrentItem(with: item)
    }

    private func handleItemStatus(_ status: AVPlayerItem.Status, errorDescription: String?) {
        switch status {
        case .readyToPlay:
            guard !isReady, !isPreparing, let item = player.currentItem else { return }
            isPreparing = true
            Task { [weak self] in
                guard let self else { return }
                await self.loadSelectionGroups(for: item)
                guard !Task.isCancelled, self.player.currentItem === item, item.status == .readyToPlay else { return }
                self.beginPlayback(item: item)
            }
        case .failed:
            isReady = false
            isPreparing = false
            let message = errorDescription ?? "La vidéo n'a pas pu être chargée."
            onStateChange?(.failed(message))
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func loadSelectionGroups(for item: AVPlayerItem) async {
        let asset = item.asset
        let audible = try? await asset.loadMediaSelectionGroup(for: .audible)
        // A rapid episode switch may have replaced the item while groups were loading.
        guard !Task.isCancelled, player.currentItem === item else { return }
        if let group = audible {
            audibleGroup = group
            audioOptions = group.options
        } else {
            audibleGroup = nil
            audioOptions = []
        }
        let legible = try? await asset.loadMediaSelectionGroup(for: .legible)
        guard !Task.isCancelled, player.currentItem === item else { return }
        if let group = legible {
            legibleGroup = group
            subtitleOptions = group.options
        } else {
            legibleGroup = nil
            subtitleOptions = []
        }
    }

    private func beginPlayback(item: AVPlayerItem) {
        isPreparing = false
        isReady = true
        publishTracks()
        let start = max(0, pendingStart)
        let complete: @MainActor () -> Void = { [weak self] in
            guard let self, self.player.currentItem === item else { return }
            self.emitCurrentTime()
            self.onStateChange?(.ready)
            if self.pendingAutoplay {
                self.player.play()
                if self.desiredRate != 1.0 {
                    self.player.rate = self.desiredRate
                }
            } else {
                self.onStateChange?(.paused)
            }
            self.publishTracks()
        }
        if start > 0.2 {
            player.seek(
                to: CMTime(seconds: start, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            ) { _ in
                Task { @MainActor in
                    complete()
                }
            }
        } else {
            complete()
        }
    }

    private func handleTimeControlStatus(_ status: AVPlayer.TimeControlStatus) {
        guard isReady else { return }
        switch status {
        case .playing:
            onStateChange?(.playing)
        case .waitingToPlayAtSpecifiedRate:
            onStateChange?(.buffering)
        case .paused:
            if didReachEnd || player.currentItem?.status == .failed { return }
            onStateChange?(.paused)
        @unknown default:
            break
        }
    }

    private func handleDidReachEnd() {
        guard isReady, !didReachEnd else { return }
        didReachEnd = true
        onStateChange?(.ended)
    }

    private func emitCurrentTime() {
        guard let item = player.currentItem else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds >= 0 else { return }
        var total = 0.0
        let itemDuration = item.duration
        if itemDuration.isValid, itemDuration.seconds.isFinite, itemDuration.seconds > 0 {
            total = itemDuration.seconds
        }
        onTimeUpdate?(seconds, total)
    }

    // MARK: - Tracks

    private func publishTracks() {
        var audio: [PlaybackTrack] = []
        var subtitles: [PlaybackTrack] = []
        let selection = player.currentItem?.currentMediaSelection

        if let group = audibleGroup {
            let selected = selection?.selectedMediaOption(in: group)
            for (index, option) in audioOptions.enumerated() {
                let isSelected = AVPlayerEngine.isSameOption(selected, option) || (selected == nil && index == 0)
                audio.append(PlaybackTrack(
                    id: index,
                    title: AVPlayerEngine.trackTitle(index: index, prefix: "Audio", option: option),
                    language: option.extendedLanguageTag ?? option.locale?.identifier,
                    isSelected: isSelected,
                    isExternal: false,
                    codec: nil
                ))
            }
        }
        if let group = legibleGroup {
            let selected = selection?.selectedMediaOption(in: group)
            for (index, option) in subtitleOptions.enumerated() {
                let isSelected = AVPlayerEngine.isSameOption(selected, option)
                subtitles.append(PlaybackTrack(
                    id: index,
                    title: AVPlayerEngine.trackTitle(index: index, prefix: "Sous-titres", option: option),
                    language: option.extendedLanguageTag ?? option.locale?.identifier,
                    isSelected: isSelected,
                    isExternal: false,
                    codec: nil
                ))
            }
        }
        onTracksChanged?(audio, subtitles)
    }

    private static func isSameOption(_ lhs: AVMediaSelectionOption?, _ rhs: AVMediaSelectionOption) -> Bool {
        guard let lhs else { return false }
        if lhs === rhs { return true }
        return lhs.displayName == rhs.displayName && lhs.locale?.identifier == rhs.locale?.identifier
    }

    private static func trackTitle(index: Int, prefix: String, option: AVMediaSelectionOption) -> String {
        let name = option.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = option.locale?.identifier ?? option.extendedLanguageTag ?? ""
        let languageName: String? = {
            guard !identifier.isEmpty else { return nil }
            let locale = Locale(identifier: Locale.preferredLanguages.first ?? "fr_FR")
            return locale.localizedString(forIdentifier: identifier) ?? option.locale?.localizedString(forIdentifier: identifier)
        }()
        if !name.isEmpty {
            if let languageName, !languageName.isEmpty, !name.localizedCaseInsensitiveContains(languageName), name.lowercased() != "und" {
                return "\(name) · \(languageName)"
            }
            return name
        }
        if let languageName, !languageName.isEmpty {
            return "\(prefix) \(index + 1) · \(languageName)"
        }
        return "\(prefix) \(index + 1)"
    }

    // MARK: - Picture in Picture

    private func setupPictureInPicture() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            pipController = nil
            return
        }
        guard let controller = AVPictureInPictureController(playerLayer: surface.playerLayer) else {
            pipController = nil
            return
        }
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        pipController = controller
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            self?.onPipStateChange?(true)
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor [weak self] in
            self?.onPipStateChange?(false)
        }
    }

    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.onPipStateChange?(false)
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }

    // MARK: - Subtitles preparation

    private func removeSubtitleTempDirectory() {
        guard let subtitleTempDir else { return }
        try? FileManager.default.removeItem(at: subtitleTempDir)
        self.subtitleTempDir = nil
    }

    private nonisolated static func makeSubtitleDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tachianime-subs-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private nonisolated static func prepareSubtitleFiles(
        _ subtitles: [VideoSubtitle],
        headers: [String: String],
        directory: URL
    ) async -> [(url: URL, language: String)] {
        guard !subtitles.isEmpty else { return [] }
        var results: [(url: URL, language: String)] = []
        for (index, subtitle) in subtitles.enumerated() {
            let format = PlayerViewModel.subtitleFormat(subtitle)
            guard ["srt", "vtt", "webvtt"].contains(format) else { continue }
            let rawURL = subtitle.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawURL.isEmpty else { continue }

            var data: Data?
            if let url = URL(string: rawURL), url.isFileURL {
                data = try? Data(contentsOf: url)
            } else if let url = URL(string: rawURL) {
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                request.setValue("Tachianime/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
                for (key, value) in headers {
                    request.setValue(value, forHTTPHeaderField: key)
                }
                data = (try? await URLSession.shared.data(for: request))?.0
            }
            guard let data, !data.isEmpty, let text = decodeText(data) else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let content: String
            if trimmed.hasPrefix("WEBVTT") {
                content = text
            } else {
                content = convertSRTToVTT(text)
            }
            let fileURL = directory.appendingPathComponent("subtitle-\(index).vtt")
            do {
                try content.write(to: fileURL, atomically: true, encoding: .utf8)
                results.append((url: fileURL, language: subtitle.lang))
            } catch {
                continue
            }
        }
        return results
    }

    private nonisolated static func decodeText(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .utf16) { return text }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        return String(data: data, encoding: .isoLatin1)
    }

    private nonisolated static func convertSRTToVTT(_ srt: String) -> String {
        var text = srt
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("WEBVTT") {
            return text
        }
        let converted = text.components(separatedBy: "\n").map { line -> String in
            line.contains("-->") ? line.replacingOccurrences(of: ",", with: ".") : line
        }
        return "WEBVTT\n\n" + converted.joined(separator: "\n")
    }

    private nonisolated static func normalizedLanguage(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.count >= 2 && trimmed.count <= 3 && trimmed.allSatisfy({ $0.isLetter }) {
            return trimmed
        }
        if trimmed.contains("-") || trimmed.contains("_") {
            return trimmed.replacingOccurrences(of: "_", with: "-")
        }
        return "und"
    }

    // MARK: - Asset composition

    private nonisolated static func makeAsset(
        url: URL,
        headers: [String: String],
        subtitleFiles: [(url: URL, language: String)],
        composeSubtitles: Bool
    ) async -> AVAsset {
        var options: [String: Any] = [:]
        if !headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let baseAsset = AVURLAsset(url: url, options: options.isEmpty ? nil : options)
        guard composeSubtitles, !subtitleFiles.isEmpty else { return baseAsset }
        if let composition = await makeComposition(baseAsset: baseAsset, subtitleFiles: subtitleFiles) {
            return composition
        }
        return baseAsset
    }

    private nonisolated static func makeComposition(
        baseAsset: AVAsset,
        subtitleFiles: [(url: URL, language: String)]
    ) async -> AVMutableComposition? {
        do {
            let duration = try await baseAsset.load(.duration)
            guard duration.isValid, duration.seconds.isFinite, duration.seconds > 0 else { return nil }
            let videoTracks = try await baseAsset.loadTracks(withMediaType: .video)
            let audioTracks = try await baseAsset.loadTracks(withMediaType: .audio)
            guard !videoTracks.isEmpty else { return nil }

            let composition = AVMutableComposition()
            let fullRange = CMTimeRange(start: .zero, duration: duration)

            for track in videoTracks {
                guard let compositionTrack = composition.addMutableTrack(
                    withMediaType: .video,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                ) else { continue }
                try compositionTrack.insertTimeRange(fullRange, of: track, at: .zero)
                let transform = try await track.load(.preferredTransform)
                compositionTrack.preferredTransform = transform
            }
            for track in audioTracks {
                guard let compositionTrack = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                ) else { continue }
                try compositionTrack.insertTimeRange(fullRange, of: track, at: .zero)
            }

            var insertedSubtitle = false
            for file in subtitleFiles {
                let subtitleAsset = AVURLAsset(url: file.url)
                let textTracks = (try? await subtitleAsset.loadTracks(withMediaType: .text)) ?? []
                for textTrack in textTracks {
                    guard let compositionTrack = composition.addMutableTrack(
                        withMediaType: .text,
                        preferredTrackID: kCMPersistentTrackID_Invalid
                    ) else { continue }
                    let timeRange = (try? await textTrack.load(.timeRange)) ?? CMTimeRange(start: .zero, duration: duration)
                    var subtitleDuration = timeRange.duration
                    if !subtitleDuration.isValid || !subtitleDuration.seconds.isFinite || subtitleDuration.seconds <= 0 {
                        subtitleDuration = duration
                    }
                    let insertDuration = CMTimeMinimum(subtitleDuration, duration)
                    guard insertDuration.isValid, insertDuration.seconds > 0 else { continue }
                    try compositionTrack.insertTimeRange(
                        CMTimeRange(start: .zero, duration: insertDuration),
                        of: textTrack,
                        at: .zero
                    )
                    let language = normalizedLanguage(file.language)
                    compositionTrack.languageCode = language
                    compositionTrack.extendedLanguageTag = language
                    compositionTrack.isEnabled = true
                    insertedSubtitle = true
                }
            }
            guard insertedSubtitle else { return nil }
            return composition
        } catch {
            return nil
        }
    }
}
