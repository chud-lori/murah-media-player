import AppKit
import MurahCore
import OpenGL.GL3
import os

/// Draws mpv frames through the libmpv render API into a CAOpenGLLayer.
final class VideoLayer: CAOpenGLLayer, @unchecked Sendable {
    private let cglPixelFormat: CGLPixelFormatObj
    private let cglContext: CGLContextObj
    private let renderer: MPVOpenGLRenderer
    private let renderQueue: DispatchQueue
    private let visible = OSAllocatedUnfairLock(initialState: true)

    @MainActor
    init(player: MPVController) throws {
        cglPixelFormat = Self.makePixelFormat()
        var ctx: CGLContextObj?
        guard CGLCreateContext(cglPixelFormat, nil, &ctx) == kCGLNoError, let ctx else {
            throw MPVError(code: -1, context: "CGLCreateContext")
        }
        var swapInterval: GLint = 1
        CGLSetParameter(ctx, kCGLCPSwapInterval, &swapInterval)
        cglContext = ctx
        renderQueue = DispatchQueue(label: "murah.render", qos: .userInteractive)

        CGLLockContext(ctx)
        CGLSetCurrentContext(ctx)
        defer { CGLUnlockContext(ctx) }
        renderer = try player.makeOpenGLRenderer(getProcAddress: glProcAddress)
        super.init()

        isAsynchronous = false
        isOpaque = true
        backgroundColor = NSColor.black.cgColor
        needsDisplayOnBoundsChange = true
        autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        renderer.setUpdateCallback(Self.updateCallback(for: self))
    }

    override init(layer: Any) {
        let other = layer as! VideoLayer
        cglPixelFormat = other.cglPixelFormat
        cglContext = other.cglContext
        renderer = other.renderer
        renderQueue = other.renderQueue
        visible.withLock { $0 = other.visible.withLock { $0 } }
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Built outside any actor so the closure carries no main-actor isolation check.
    private nonisolated static func updateCallback(for layer: VideoLayer) -> @Sendable () -> Void {
        { [weak layer] in
            guard let layer else { return }
            layer.renderQueue.async { layer.renderIfNeeded() }
        }
    }

    /// Set from the window's occlusion state; a hidden window keeps mpv's timing without drawing.
    func setVisible(_ isVisible: Bool) {
        visible.withLock { $0 = isVisible }
    }

    // Holds the CGL lock for render-context calls only, never while display() waits on Core Animation.
    private func renderIfNeeded() {
        CGLLockContext(cglContext)
        let needsFrame = renderer.needsFrame()
        let isVisible = visible.withLock { $0 }
        if needsFrame, !isVisible {
            CGLSetCurrentContext(cglContext)
            renderer.render(fbo: 0, width: 1, height: 1, skip: true)
        }
        CGLUnlockContext(cglContext)
        guard needsFrame, isVisible else { return }
        display()
        CATransaction.flush()
    }

    /// Takes the GL lock so the render context is freed while current and never mid-draw.
    @MainActor
    func shutdown(player: MPVController) {
        renderer.stopUpdates()
        renderQueue.sync {}
        CGLLockContext(cglContext)
        CGLSetCurrentContext(cglContext)
        player.shutdown()
        CGLUnlockContext(cglContext)
    }

    override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj { cglPixelFormat }

    override func copyCGLContext(forPixelFormat pf: CGLPixelFormatObj) -> CGLContextObj { cglContext }

    override func canDraw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                          forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) -> Bool {
        true
    }

    override func draw(inCGLContext ctx: CGLContextObj, pixelFormat pf: CGLPixelFormatObj,
                       forLayerTime t: CFTimeInterval, displayTime ts: UnsafePointer<CVTimeStamp>?) {
        CGLLockContext(ctx)
        defer { CGLUnlockContext(ctx) }
        var fbo: GLint = 0
        glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &fbo)
        var viewport: (GLint, GLint, GLint, GLint) = (0, 0, 0, 0)
        withUnsafeMutablePointer(to: &viewport) { $0.withMemoryRebound(to: GLint.self, capacity: 4) { glGetIntegerv(GLenum(GL_VIEWPORT), $0) } }
        renderer.render(fbo: fbo, width: viewport.2, height: viewport.3)
        glFlush()
        renderer.reportSwap()
    }

    private static func makePixelFormat() -> CGLPixelFormatObj {
        // Automatic graphics switching keeps dual-GPU Macs on the integrated GPU.
        let attributes: [CGLPixelFormatAttribute] = [
            kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(UInt32(kCGLOGLPVersion_3_2_Core.rawValue)),
            kCGLPFAAccelerated,
            kCGLPFADoubleBuffer,
            kCGLPFAAllowOfflineRenderers,
            kCGLPFASupportsAutomaticGraphicsSwitching,
            _CGLPixelFormatAttribute(rawValue: 0),
        ]
        var pix: CGLPixelFormatObj?
        var count: GLint = 0
        CGLChoosePixelFormat(attributes, &pix, &count)
        guard let pix else { fatalError("No OpenGL 3.2 pixel format available") }
        return pix
    }
}

private func glProcAddress(_ ctx: UnsafeMutableRawPointer?, _ name: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    guard let name,
          let bundle = CFBundleGetBundleWithIdentifier("com.apple.opengl" as CFString) else { return nil }
    return CFBundleGetFunctionPointerForName(bundle, CFStringCreateWithCString(kCFAllocatorDefault, name, kCFStringEncodingASCII))
}
