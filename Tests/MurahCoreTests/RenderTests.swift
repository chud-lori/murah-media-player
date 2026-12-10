import Foundation
import OpenGL.GL3
import Testing
@testable import MurahCore

/// Renders a real frame through the libmpv OpenGL render API into an offscreen framebuffer,
/// so the video path is verified without opening a window.
@MainActor
@Test func rendersFrameOffscreen() async throws {
    let media = try Fixtures.makeMKV(seconds: 2)
    defer { try? FileManager.default.removeItem(at: media.dir) }

    let attributes: [CGLPixelFormatAttribute] = [
        kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(UInt32(kCGLOGLPVersion_3_2_Core.rawValue)),
        kCGLPFAAllowOfflineRenderers,
        _CGLPixelFormatAttribute(rawValue: 0),
    ]
    var pix: CGLPixelFormatObj?
    var count: GLint = 0
    CGLChoosePixelFormat(attributes, &pix, &count)
    let pixelFormat = try #require(pix)
    var ctx: CGLContextObj?
    CGLCreateContext(pixelFormat, nil, &ctx)
    let context = try #require(ctx)
    defer { CGLSetCurrentContext(nil); CGLDestroyContext(context) }
    CGLSetCurrentContext(context)

    let (width, height): (GLsizei, GLsizei) = (320, 180)
    var fbo: GLuint = 0, texture: GLuint = 0
    glGenFramebuffers(1, &fbo)
    glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
    glGenTextures(1, &texture)
    glBindTexture(GLenum(GL_TEXTURE_2D), texture)
    glTexImage2D(GLenum(GL_TEXTURE_2D), 0, GL_RGBA8, width, height, 0, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), nil)
    glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), texture, 0)
    #expect(glCheckFramebufferStatus(GLenum(GL_FRAMEBUFFER)) == GLenum(GL_FRAMEBUFFER_COMPLETE))

    let mpv = try MPVController(overrides: ["ao": "null", "pause": "yes", "hwdec": "no"])
    defer { mpv.shutdown() }
    let renderer = try mpv.makeOpenGLRenderer(getProcAddress: testProcAddress)
    try mpv.load(media.mkv)

    var pixels = [UInt8](repeating: 0, count: Int(width * height * 4))
    try await waitUntil {
        _ = renderer.needsFrame()
        renderer.render(fbo: Int32(fbo), width: width, height: height)
        glFinish()
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
        glReadPixels(0, 0, width, height, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &pixels)
        return pixels.contains { $0 > 40 }
    }

    glClearColor(0, 0, 0, 0)
    glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
    renderer.render(fbo: Int32(fbo), width: width, height: height, skip: true)
    glFinish()
    glBindFramebuffer(GLenum(GL_FRAMEBUFFER), fbo)
    glReadPixels(0, 0, width, height, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &pixels)
    #expect(!pixels.contains { $0 != 0 }, "a skipped render must not draw")
    glDeleteTextures(1, &texture)
    glDeleteFramebuffers(1, &fbo)
}

private func testProcAddress(_ ctx: UnsafeMutableRawPointer?, _ name: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    guard let name, let bundle = CFBundleGetBundleWithIdentifier("com.apple.opengl" as CFString) else { return nil }
    return CFBundleGetFunctionPointerForName(bundle, CFStringCreateWithCString(kCFAllocatorDefault, name, kCFStringEncodingASCII))
}
