import CFFmpeg
import CMPV

/// Versions of the linked engine libraries, shown in About and checked by tests.
public enum MPVLinkCheck {
    public static func clientAPIVersion() -> UInt { UInt(mpv_client_api_version()) }
    public static func avformatVersion() -> UInt32 { avformat_version() }
}
