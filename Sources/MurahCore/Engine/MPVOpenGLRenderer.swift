import CMPV
import Foundation

/// Wraps an mpv_render_context for the OpenGL backend. Every method except `setUpdateCallback`
/// must run with the owning OpenGL context current and locked.
public final class MPVOpenGLRenderer: @unchecked Sendable {
    public typealias GetProcAddress = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?

    private var context: OpaquePointer?
    private var updateBox: Unmanaged<UpdateBox>?

    private final class UpdateBox {
        let callback: @Sendable () -> Void
        init(_ callback: @escaping @Sendable () -> Void) { self.callback = callback }
    }

    init(handle: MPVHandle, getProcAddress: GetProcAddress) throws {
        var glInit = mpv_opengl_init_params(get_proc_address: getProcAddress, get_proc_address_ctx: nil)
        let api = UnsafeMutableRawPointer(mutating: (MPV_RENDER_API_TYPE_OPENGL as NSString).utf8String)
        // No MPV_RENDER_PARAM_ADVANCED_CONTROL: with it the core blocks until the render thread
        // services updates, which stalls playback whenever the layer is not drawing.
        try withUnsafeMutablePointer(to: &glInit) { glInitPtr in
            var params = [
                mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: api),
                mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: glInitPtr),
                mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
            ]
            try MPVError.check(mpv_render_context_create(&context, handle.raw, &params), "mpv_render_context_create")
        }
    }

    /// `callback` runs on an mpv thread whenever a new frame may be ready; it must not call mpv.
    public func setUpdateCallback(_ callback: @escaping @Sendable () -> Void) {
        guard let context else { return }
        let box = Unmanaged.passRetained(UpdateBox(callback))
        mpv_render_context_set_update_callback(context, { ctx in
            Unmanaged<UpdateBox>.fromOpaque(ctx!).takeUnretainedValue().callback()
        }, box.toOpaque())
        updateBox?.release()
        updateBox = box
    }

    /// Stops update callbacks; once it returns mpv calls none, so queued render work can be drained.
    public func stopUpdates() {
        guard let context else { return }
        mpv_render_context_set_update_callback(context, nil, nil)
    }

    /// True when mpv has a new frame to draw.
    public func needsFrame() -> Bool {
        guard let context else { return false }
        return mpv_render_context_update(context) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0
    }

    /// With `skip`, mpv advances its frame timing without drawing, for a window nobody can see.
    public func render(fbo: Int32, width: Int32, height: Int32, skip: Bool = false) {
        guard let context else { return }
        var target = mpv_opengl_fbo(fbo: fbo, w: width, h: height, internal_format: 0)
        var flipY: Int32 = 1
        var skipRendering: Int32 = skip ? 1 : 0
        withUnsafeMutablePointer(to: &target) { targetPtr in
            withUnsafeMutablePointer(to: &flipY) { flipPtr in
                withUnsafeMutablePointer(to: &skipRendering) { skipPtr in
                    var params = [
                        mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: targetPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flipPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_SKIP_RENDERING, data: skipPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                    ]
                    _ = mpv_render_context_render(context, &params)
                }
            }
        }
    }

    public func reportSwap() {
        guard let context else { return }
        mpv_render_context_report_swap(context)
    }

    func free() {
        guard let context else { return }
        mpv_render_context_set_update_callback(context, nil, nil)
        mpv_render_context_free(context)
        self.context = nil
        updateBox?.release()
        updateBox = nil
    }
}
