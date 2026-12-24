#if canImport(MPVKit)
import Foundation
import Libmpv

struct MPVCoreError: LocalizedError {
    let message: String

    var errorDescription: String? { message }
}

/// Thread-safe wrapper around a libmpv handle. Every libmpv call is serialized on a private queue,
/// and events are delivered on the main queue.
final class MPVCore: @unchecked Sendable {
    enum PropertyValue {
        case double(Double)
        case flag(Bool)
        case none
    }

    enum CoreEvent {
        case property(name: String, value: PropertyValue)
        case fileLoaded
        case playbackRestart
        case endFile(reason: Int, error: Int32, errorText: String?)
        case shutdown
    }

    private let queue = DispatchQueue(label: "app.tachianime.mpv.core", qos: .userInitiated)
    private var mpv: OpaquePointer?

    /// Invoked on the main queue for every libmpv event.
    var onEvent: ((CoreEvent) -> Void)?

    init(wid: UnsafeMutableRawPointer) throws {
        var failureMessage: String?
        queue.sync {
            guard let context = mpv_create() else {
                failureMessage = "Impossible de créer le moteur vidéo."
                return
            }

            var widValue = Int64(Int(bitPattern: wid))
            _ = mpv_set_option(context, "wid", MPV_FORMAT_INT64, &widValue)

            let options: [(String, String)] = [
                ("config", "no"),
                ("terminal", "no"),
                ("input-default-bindings", "no"),
                ("input-vo-keyboard", "no"),
                ("osc", "no"),
                ("vo", "gpu-next"),
                ("gpu-api", "vulkan"),
                ("gpu-context", "moltenvk"),
                ("hwdec", "videotoolbox"),
                ("subs-match-os-language", "yes"),
                ("subs-fallback", "yes"),
                ("keep-open", "yes"),
                ("audio-client-name", "Tachianime"),
                ("title", "Tachianime"),
                ("network-timeout", "30")
            ]
            for (name, value) in options {
                _ = mpv_set_option_string(context, name, value)
            }

            let initResult = mpv_initialize(context)
            if initResult < 0 {
                failureMessage = "Initialisation du moteur vidéo impossible (\(MPVCore.errorString(initResult)))."
                mpv_terminate_destroy(context)
                return
            }

            self.mpv = context

            let observed: [(String, mpv_format)] = [
                ("time-pos", MPV_FORMAT_DOUBLE),
                ("duration", MPV_FORMAT_DOUBLE),
                ("pause", MPV_FORMAT_FLAG),
                ("paused-for-cache", MPV_FORMAT_FLAG),
                ("eof-reached", MPV_FORMAT_FLAG),
                ("track-list", MPV_FORMAT_NONE)
            ]
            for (name, format) in observed {
                _ = mpv_observe_property(context, 0, name, format)
            }

            let pointer = Unmanaged.passUnretained(self).toOpaque()
            mpv_set_wakeup_callback(context, { rawPointer in
                guard let rawPointer else { return }
                let core = Unmanaged<MPVCore>.fromOpaque(rawPointer).takeUnretainedValue()
                core.scheduleDrain()
            }, pointer)
        }
        if let failureMessage {
            throw MPVCoreError(message: failureMessage)
        }
        scheduleDrain()
    }

    deinit {
        if mpv != nil {
            queue.sync {
                if let handle = self.mpv {
                    mpv_set_wakeup_callback(handle, nil, nil)
                    mpv_terminate_destroy(handle)
                    self.mpv = nil
                }
            }
        }
    }

    // MARK: - Events

    fileprivate func scheduleDrain() {
        queue.async { [weak self] in
            self?.drainEvents()
        }
    }

    private func drainEvents() {
        guard let handle = mpv else { return }
        while true {
            guard let eventPointer = mpv_wait_event(handle, 0) else { break }
            let event = eventPointer.pointee
            let eventID = event.event_id.rawValue
            if eventID == MPV_EVENT_NONE.rawValue { break }

            if eventID == MPV_EVENT_PROPERTY_CHANGE.rawValue {
                guard let dataPointer = event.data else { continue }
                let property = dataPointer.assumingMemoryBound(to: mpv_event_property.self).pointee
                guard let namePointer = property.name else { continue }
                let name = String(cString: namePointer)
                let format = property.format.rawValue
                if format == MPV_FORMAT_DOUBLE.rawValue {
                    if let valuePointer = property.data {
                        let value = valuePointer.assumingMemoryBound(to: Double.self).pointee
                        emit(.property(name: name, value: .double(value)))
                    }
                } else if format == MPV_FORMAT_FLAG.rawValue {
                    if let valuePointer = property.data {
                        let value = valuePointer.assumingMemoryBound(to: Int32.self).pointee != 0
                        emit(.property(name: name, value: .flag(value)))
                    }
                } else {
                    emit(.property(name: name, value: .none))
                }
            } else if eventID == MPV_EVENT_FILE_LOADED.rawValue {
                emit(.fileLoaded)
            } else if eventID == MPV_EVENT_PLAYBACK_RESTART.rawValue {
                emit(.playbackRestart)
            } else if eventID == MPV_EVENT_END_FILE.rawValue {
                guard let dataPointer = event.data else { continue }
                let endFile = dataPointer.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                let reason = Int(endFile.reason.rawValue)
                let errorCode = endFile.error
                let errorText: String? = errorCode < 0 ? MPVCore.errorString(errorCode) : nil
                emit(.endFile(reason: reason, error: errorCode, errorText: errorText))
            } else if eventID == MPV_EVENT_SHUTDOWN.rawValue {
                emit(.shutdown)
            }
        }
    }

    private func emit(_ event: CoreEvent) {
        DispatchQueue.main.async { [weak self] in
            self?.onEvent?(event)
        }
    }

    // MARK: - Commands and properties

    @discardableResult
    func command(_ args: [String]) -> Int32 {
        queue.sync { () -> Int32 in
            guard let handle = mpv else { return -1 }
            var cArgs: [UnsafePointer<CChar>?] = args.map { argument in
                guard let duplicated = strdup(argument) else { return nil }
                return UnsafePointer(duplicated)
            }
            cArgs.append(nil)
            let result = cArgs.withUnsafeMutableBufferPointer { buffer -> Int32 in
                mpv_command(handle, buffer.baseAddress)
            }
            for case let pointer? in cArgs {
                free(UnsafeMutablePointer(mutating: pointer))
            }
            return result
        }
    }

    @discardableResult
    func setProperty(_ name: String, _ value: String) -> Int32 {
        queue.sync {
            guard let handle = mpv else { return -1 }
            return mpv_set_property_string(handle, name, value)
        }
    }

    @discardableResult
    func setFlag(_ name: String, _ value: Bool) -> Int32 {
        queue.sync {
            guard let handle = mpv else { return -1 }
            var flag: Int32 = value ? 1 : 0
            return mpv_set_property(handle, name, MPV_FORMAT_FLAG, &flag)
        }
    }

    @discardableResult
    func setDouble(_ name: String, _ value: Double) -> Int32 {
        queue.sync {
            guard let handle = mpv else { return -1 }
            var number = value
            return mpv_set_property(handle, name, MPV_FORMAT_DOUBLE, &number)
        }
    }

    func getString(_ name: String) -> String? {
        queue.sync {
            guard let handle = mpv, let cString = mpv_get_property_string(handle, name) else { return nil }
            defer { mpv_free(UnsafeMutableRawPointer(cString)) }
            return String(cString: cString)
        }
    }

    func getInt(_ name: String) -> Int? {
        queue.sync {
            guard let handle = mpv else { return nil }
            var value: Int64 = 0
            let result = mpv_get_property(handle, name, MPV_FORMAT_INT64, &value)
            return result >= 0 ? Int(value) : nil
        }
    }

    func getDouble(_ name: String) -> Double? {
        queue.sync {
            guard let handle = mpv else { return nil }
            var value: Double = 0
            let result = mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, &value)
            return result >= 0 ? value : nil
        }
    }

    func getFlag(_ name: String) -> Bool? {
        queue.sync {
            guard let handle = mpv else { return nil }
            var value: Int32 = 0
            let result = mpv_get_property(handle, name, MPV_FORMAT_FLAG, &value)
            return result >= 0 ? value != 0 : nil
        }
    }

    func terminate() {
        onEvent = nil
        queue.sync {
            guard let handle = mpv else { return }
            mpv_set_wakeup_callback(handle, nil, nil)
            mpv_terminate_destroy(handle)
            self.mpv = nil
        }
    }

    private static func errorString(_ code: Int32) -> String {
        if let pointer = mpv_error_string(code) {
            return String(cString: pointer)
        }
        return "code \(code)"
    }
}

#endif
