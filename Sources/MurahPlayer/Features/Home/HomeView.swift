import AppKit
import ImageIO
import MurahCore
import SwiftUI

/// Text colours over the home background; each keeps at least 4.5:1 contrast on its darkest and lightest parts.
private enum HomePalette {
    static let text = Color.white.opacity(0.92)
    static let secondaryText = Color.white.opacity(0.62)
    static let quietText = Color.white.opacity(0.55)
}

struct HomeView: View {
    let model: HomeModel
    let open: ([URL]) -> Void
    @State private var isDropTargeted = false

    var body: some View {
        GeometryReader { geometry in
            switch model.content {
            case .empty:
                EmptyHome(layout: HomeEmptyLayout(size: geometry.size), isDropTargeted: isDropTargeted)
            case .history(let continueWatching, let recent):
                HistoryHome(
                    layout: HomeHistoryLayout(size: geometry.size, continueCount: continueWatching.count, recentCount: recent.count),
                    continueWatching: continueWatching, recent: recent, revision: model.revision,
                    isDropTargeted: isDropTargeted) { open([$0]) }
            }
        }
        .ignoresSafeArea()
        .background(HomeBackground())
        .dropDestination(for: URL.self) { urls, _ in
            let accepted = urls.filter(DropTargetView.accepts)
            if !accepted.isEmpty { open(accepted) }
            return !accepted.isEmpty
        } isTargeted: { isDropTargeted = $0 }
    }
}

private extension View {
    /// Sizes and places the view by a frame from the home layouts (top-left origin).
    func place(_ frame: CGRect) -> some View {
        self.frame(width: frame.width, height: frame.height).position(x: frame.midX, y: frame.midY)
    }
}

/// Dark grey with a soft light from above, so the window has depth without looking like an empty video.
private struct HomeBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.15), Color(white: 0.085)], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [.white.opacity(0.045), .clear], center: UnitPoint(x: 0.5, y: 0.3), startRadius: 0, endRadius: 640)
        }
        .ignoresSafeArea()
    }
}

@MainActor
private func openFile() {
    NSApp.sendAction(#selector(AppDelegate.openDocument(_:)), to: nil, from: nil)
}

// MARK: Empty state

private struct EmptyHome: View {
    let layout: HomeEmptyLayout
    let isDropTargeted: Bool

    var body: some View {
        ZStack {
            if let icon = layout.icon {
                AppIcon().place(icon)
            }
            if let title = layout.title {
                Text("Murah Player")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(HomePalette.text)
                    .accessibilityAddTraits(.isHeader)
                    .place(title)
            }
            DropZone(isTargeted: isDropTargeted).place(layout.dropZone)
            if let hint = layout.hint {
                Text("Plays MKV, MP4, AVI, WebM, MOV and more. Drop subtitle files too.")
                    .font(.system(size: 12))
                    .foregroundStyle(HomePalette.quietText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .place(hint)
            }
        }
    }
}

/// The bundled app icon; a symbol stands in when running outside the app bundle.
private struct AppIcon: View {
    var body: some View {
        Group {
            if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") != nil {
                Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high)
            } else {
                Image(systemName: "play.rectangle.fill")
                    .resizable()
                    .scaledToFit()
                    .padding(12)
                    .foregroundStyle(HomePalette.secondaryText)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct DropZone: View {
    let isTargeted: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 10) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(isTargeted ? Color.accentColor : HomePalette.secondaryText)
                .accessibilityHidden(true)
            Text("Drop a video here")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(HomePalette.text)
            Button(action: openFile) {
                HStack(spacing: 8) {
                    Text("Open File…")
                    Text("⌘O").opacity(0.7)
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .help("Open a video or audio file")
            .accessibilityLabel("Open File")
            .accessibilityHint("Command O")
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(.white.opacity(isTargeted ? 0.08 : 0.025)))
        .overlay(shape.strokeBorder(isTargeted ? Color.accentColor : .white.opacity(0.22),
                                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1.5, dash: [7, 5])))
        .animation(.easeOut(duration: 0.15), value: isTargeted)
    }
}

// MARK: With history

private enum HomeFocus: Hashable {
    case card(String)
    case row(String)
}

private struct HistoryHome: View {
    let layout: HomeHistoryLayout
    let continueWatching: [HomeItem]
    let recent: [HomeItem]
    let revision: Int
    let isDropTargeted: Bool
    let open: (URL) -> Void
    @FocusState private var focus: HomeFocus?

    var body: some View {
        ZStack {
            if let header = layout.continueHeader {
                SectionHeader(title: "Continue watching").place(header)
            }
            if let row = layout.cardRow {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: HomeHistoryLayout.cardGap) {
                            ForEach(continueWatching) { item in
                                ContinueCard(item: item, size: layout.cardSize, revision: revision,
                                             isFocused: focus == .card(item.id)) { open(item.url) }
                                    .focused($focus, equals: .card(item.id))
                                    .id(item.id)
                            }
                        }
                    }
                    .onChange(of: focus) { _, focus in
                        if case .card(let id) = focus { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) } }
                    }
                }
                .place(row)
            }
            if let header = layout.recentHeader {
                SectionHeader(title: "Recent").place(header)
            }
            ForEach(Array(zip(recent, layout.recentRows)), id: \.0.id) { item, frame in
                RecentRow(item: item, isFocused: focus == .row(item.id)) { open(item.url) }
                    .focused($focus, equals: .row(item.id))
                    .place(frame)
            }
            if let hint = layout.hint {
                Label("Drop files anywhere to play them, or press ⌘O", systemImage: "tray.and.arrow.down")
                    .font(.system(size: 12))
                    .foregroundStyle(HomePalette.quietText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .place(hint)
            }
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(HomePalette.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Dims a little while pressed, like a native list or collection item.
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

private struct ContinueCard: View {
    let item: HomeItem
    let size: CGSize
    let revision: Int
    let isFocused: Bool
    let open: () -> Void
    @State private var thumbnail: CGImage?
    @State private var isHovered = false

    private struct ThumbnailRequest: Equatable {
        let url: URL?
        let revision: Int
    }

    var body: some View {
        let timeLeft = Timeline.timeLeft(position: item.position, duration: item.duration)
        let thumbnailShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    picture
                    if isHovered || isFocused {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: min(40, size.width / 6)))
                            .foregroundStyle(.white.opacity(0.9))
                            .shadow(radius: 4)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.25))
                        Rectangle().fill(Color.accentColor).frame(width: size.width * item.progress)
                    }
                    .frame(height: 3)
                }
                .frame(width: size.width, height: size.width * 9 / 16)
                .clipShape(thumbnailShape)
                .overlay(thumbnailShape.strokeBorder(
                    isFocused ? Color.accentColor : .white.opacity(isHovered ? 0.35 : 0.12), lineWidth: isFocused ? 2.5 : 1))
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(HomePalette.text)
                    .lineLimit(1)
                    .padding(.top, 7)
                Text(timeLeft ?? "")
                    .font(.system(size: 11))
                    .foregroundStyle(HomePalette.secondaryText)
                    .lineLimit(1)
                    .padding(.top, 2)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.return) {
            open()
            return .handled
        }
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .help(item.title)
        .accessibilityLabel(timeLeft.map { "\(item.title), \($0)" } ?? item.title)
        .accessibilityHint("Resumes playback")
        .task(id: ThumbnailRequest(url: item.thumbnail, revision: revision)) {
            let image = await Self.loadThumbnail(item.thumbnail)
            if !Task.isCancelled { thumbnail = image }
        }
    }

    @ViewBuilder
    private var picture: some View {
        if let thumbnail {
            Image(decorative: thumbnail, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: size.width, height: size.width * 9 / 16)
                .brightness(isHovered ? 0.04 : 0)
        } else {
            ZStack {
                LinearGradient(colors: [Color(white: 0.24), Color(white: 0.17)], startPoint: .top, endPoint: .bottom)
                Image(systemName: "film")
                    .font(.system(size: max(14, size.width / 8), weight: .light))
                    .foregroundStyle(HomePalette.quietText)
            }
        }
    }

    /// Decodes off the main thread; the file is read again each time, since a regenerated thumbnail keeps its URL.
    private static func loadThumbnail(_ url: URL?) async -> CGImage? {
        guard let url, url.isFileURL else { return nil }
        return await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                return nil
            }
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }.value
    }
}

private struct RecentRow: View {
    let item: HomeItem
    let isFocused: Bool
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        let timeLeft = Timeline.timeLeft(position: item.position, duration: item.duration)
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: "film")
                    .foregroundStyle(HomePalette.secondaryText)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(item.title)
                    .foregroundStyle(HomePalette.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                if let timeLeft {
                    Text(timeLeft).foregroundStyle(HomePalette.secondaryText).lineLimit(1)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(.white.opacity(isHovered ? 0.07 : 0)))
            .overlay(shape.strokeBorder(Color.accentColor, lineWidth: 2).opacity(isFocused ? 1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.return) {
            open()
            return .handled
        }
        .onHover { isHovered = $0 }
        .help(item.title)
        .accessibilityLabel(timeLeft.map { "\(item.title), \($0)" } ?? item.title)
        .accessibilityHint("Plays the file")
    }
}
