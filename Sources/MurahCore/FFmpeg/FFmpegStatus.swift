import CFFmpeg
import Foundation

/// FFmpeg return codes that Swift cannot import, and their messages.
enum FFmpegStatus {
    // AVERROR_EOF and AVERROR(EAGAIN) are function-like macros, which Swift does not import.
    static let endOfFile: Int32 = -0x2046_4F45
    static let tryAgain: Int32 = -EAGAIN

    static func message(_ code: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        av_strerror(code, &buffer, buffer.count)
        return String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
