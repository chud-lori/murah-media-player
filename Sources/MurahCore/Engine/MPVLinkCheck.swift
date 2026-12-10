import CFFmpeg
import CMPV

/// Versions of the linked engine libraries; tests call these to prove libmpv and FFmpeg link.
public enum MPVLinkCheck {
    public static func clientAPIVersion() -> UInt { UInt(mpv_client_api_version()) }
    public static func avformatVersion() -> UInt32 { avformat_version() }
}
