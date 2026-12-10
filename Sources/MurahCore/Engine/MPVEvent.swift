import CMPV

/// Events from mpv, decoded off the main thread.
public enum MPVEvent: Sendable, Equatable {
    public enum EndReason: Sendable, Equatable { case eof, stop, quit, error, redirect, unknown }

    case startFile
    case fileLoaded
    case endFile(reason: EndReason, error: Int32)
    case seek
    case playbackRestart
    case idle
    case shutdown
    case propertyChange(id: UInt64, name: String, value: MPVNode)
    case log(level: String, prefix: String, text: String)

    init?(_ event: mpv_event) {
        switch event.event_id {
        case MPV_EVENT_START_FILE: self = .startFile
        case MPV_EVENT_FILE_LOADED: self = .fileLoaded
        case MPV_EVENT_SEEK: self = .seek
        case MPV_EVENT_PLAYBACK_RESTART: self = .playbackRestart
        case MPV_EVENT_IDLE: self = .idle
        case MPV_EVENT_SHUTDOWN: self = .shutdown
        case MPV_EVENT_END_FILE:
            guard let data = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee else { return nil }
            let reason: EndReason
            switch data.reason {
            case MPV_END_FILE_REASON_EOF: reason = .eof
            case MPV_END_FILE_REASON_STOP: reason = .stop
            case MPV_END_FILE_REASON_QUIT: reason = .quit
            case MPV_END_FILE_REASON_ERROR: reason = .error
            case MPV_END_FILE_REASON_REDIRECT: reason = .redirect
            default: reason = .unknown
            }
            self = .endFile(reason: reason, error: data.error)
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let prop = event.data?.assumingMemoryBound(to: mpv_event_property.self).pointee else { return nil }
            let value: MPVNode
            if prop.format == MPV_FORMAT_NODE, let data = prop.data {
                value = MPVNode(data.assumingMemoryBound(to: mpv_node.self).pointee)
            } else {
                value = .none
            }
            self = .propertyChange(id: event.reply_userdata, name: String(cString: prop.name), value: value)
        case MPV_EVENT_LOG_MESSAGE:
            guard let msg = event.data?.assumingMemoryBound(to: mpv_event_log_message.self).pointee else { return nil }
            self = .log(level: String(cString: msg.level), prefix: String(cString: msg.prefix), text: String(cString: msg.text))
        default:
            return nil
        }
    }
}
