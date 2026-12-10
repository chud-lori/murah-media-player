import AppKit
import MurahCore
import Observation
import SwiftUI
// The session is used from one task at a time, but its types are not marked Sendable yet.
@preconcurrency import Translation

/// Translates the on-screen subtitle line on device with Apple's Translation framework.
/// A session only comes from SwiftUI's `translationTask`, so the work lives behind a view.
@available(macOS 15, *)
@MainActor
@Observable
final class SubtitleTranslator {
    private(set) var configuration: TranslationSession.Configuration?
    private(set) var line: String?
    @ObservationIgnored private(set) var languages: [Locale.Language] = []
    @ObservationIgnored private var source = ""
    @ObservationIgnored private var pending: AsyncStream<String>.Continuation?
    @ObservationIgnored private let onFailure: @MainActor (String) -> Void

    init(onFailure: @escaping @MainActor (String) -> Void) {
        self.onFailure = onFailure
        Task {
            let supported = await LanguageAvailability().supportedLanguages
            languages = supported.sorted { Self.name(of: $0) < Self.name(of: $1) }
        }
    }

    var target: Locale.Language? { configuration?.target }

    func translate(to language: Locale.Language?) {
        line = nil
        configuration = language.map { TranslationSession.Configuration(source: nil, target: $0) }
    }

    /// Fed from mpv's `sub-text`; empty when no subtitle is showing.
    func show(_ text: String) {
        source = text
        if text.isEmpty { line = nil }
        pending?.yield(text)
    }

    func run(_ session: TranslationSession) async {
        let (stream, continuation) = AsyncStream.makeStream(of: String.self, bufferingPolicy: .bufferingNewest(1))
        pending = continuation
        continuation.yield(source)
        for await text in stream where !text.isEmpty {
            do {
                let translated = try await session.translate(text).targetText
                if text == source { line = translated }
            } catch is CancellationError {
                return
            } catch {
                translate(to: nil)
                onFailure("Translation stopped: \(error.localizedDescription)")
                return
            }
        }
    }

    static func name(of language: Locale.Language) -> String {
        Locale.current.localizedString(forIdentifier: language.minimalIdentifier) ?? language.minimalIdentifier
    }
}

@available(macOS 15, *)
struct TranslatedLine: View {
    let translator: SubtitleTranslator

    var body: some View {
        VStack {
            if let line = translator.line {
                Text(line)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 36)
        .padding(.bottom, OverlayLayout.controlBarHeight)
        .translationTask(translator.configuration) { session in
            await translator.run(session)
        }
    }
}

/// Shows SwiftUI content over the video without taking clicks or drops from the window.
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
