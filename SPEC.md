# Murah Player: native macOS rewrite

Tracking epic: #3. The Swift app replaces the Electron app, which the integration PR removes.

## Why

The Electron build plays through Chromium's `<video>`, which cannot decode AC3/E-AC3/DTS audio or show subtitles embedded in MKV (ASS, PGS). AVFoundation cannot open MKV at all. libmpv (FFmpeg) plays everything, so the app is Swift + AppKit/SwiftUI on top of libmpv. Goals: plays every common file, native feel, light on CPU, memory and disk, secure defaults, and a few features that make everyday watching easier.

## Product scope

### MVP baseline (parity with any decent player)

| Area | Behaviour | Package |
| --- | --- | --- |
| Open | Open panel, drag and drop, Finder "Open With", multiple files become a playlist | foundation, C |
| Formats | Every container and codec FFmpeg handles; hardware decoding (`hwdec=auto-safe`, VideoToolbox) | foundation |
| Subtitles | Embedded ASS/SSA/PGS/SRT, sidecar SRT auto-loaded (`sub-auto=fuzzy`), add subtitle file, track picker, delay, size, position, prefer external subs | B |
| Audio | Track picker, delay, volume, mute | B |
| Playback | Play/pause, seek with thumbnail preview, speed, frame step, A-B loop, screenshot | A |
| Window | Fullscreen, float on top, Picture in Picture, auto-hiding controls, dark UI, aspect-correct resize | A |
| System | Media keys and Now Playing (MPRemoteCommandCenter / MPNowPlayingInfoCenter), keyboard shortcuts, sleep prevention while playing | A |
| Memory | Resume position per file, recent files, next episode in folder | C |

### Differentiators

| Issue | Feature | Why | Package |
| --- | --- | --- | --- |
| #8 | **Subtitle auto-sync to audio** (voice activity from the audio, cross-correlated with subtitle on/off timing, sets `sub-delay`) | The original reason this app exists: downloaded SRTs are often seconds off. One click instead of nudging delay by hand. | B |
| #9 | **Night mode** (reduce loud sounds: dynamic range compression and dialogue boost via mpv `af` filters) | Late-night watching without riding the volume. Cheap: one filter chain. | B |
| #10 | **Timeline bookmarks** (named, timestamped marks drawn on the seek bar, jump list, per file) | Long videos have moments worth returning to; marks make them one click away. | C |
| #11 | **Skip intro and credits per show** (uses chapters named Intro/Opening/Credits when present; otherwise mark the intro once and it is skipped for every episode in that folder; "Skip" button and optional auto-skip) | Binge-watching a folder of episodes. | C |
| #12 | **On-device subtitle translation** (translate the active text subtitle with Apple's Translation framework, offline after the language pack downloads, shown as a second subtitle line) | Watching with subtitles in a language you only half know; nothing leaves the Mac. | B (after #8) |

Also folded into C because it costs nothing once the store exists: **per-show memory** of subtitle/audio language, sub delay and intro range.

Rejected for now: casting to TVs and speakers (needs network access and a large protocol surface, against the light-and-secure goal), streaming from web pages (needs a downloaded helper tool), AI subtitle generation from audio (heavy model, revisit with macOS 26 SpeechAnalyzer).

### Home screen (#14)

Shown whenever nothing is loaded. It replaces package A's idle prompt and package C's continue-watching overlay.

- **Empty state (no history).** Centred: app icon, the name, a large drop zone with a dashed outline that highlights while a file is dragged over it, an "Open File..." button showing ⌘O, and one quiet line with the formats it plays and that subtitle files can be dropped too.
- **With history.** Continue Watching: cards with the frame where playback stopped, a progress bar, the title and time left; click resumes. Recent: the last files opened. A small drop hint stays visible. Dark grey background with subtle depth instead of pure black, consistent with the player controls.
- **Layout.** Never overlaps at the minimum window size; empty and populated states are both centred.
- **Data** (`HomeFeed`, `HomeFeedProviding`). Continue Watching holds up to 8 unfinished files with a resumable position, Recent up to 10 files including finished ones, both newest first, one entry per path. Only files that still exist are listed. A file joins Recent when it finishes loading, before its first progress save.
- **File > Open Recent.** Built from the same Recent list, because the app has no document class for `NSDocumentController` to reopen. Files that share a name get as many trailing folder names as it takes to tell them apart (`Episode 1.mkv · Show A`). Clear Menu records a cut-off date in the library; resume positions, bookmarks and show memory stay.
- **Thumbnails** (`ThumbnailCache`). The frame at the resume position, decoded by `ThumbnailDecoder` off the main thread, one file at a time, 320 px wide, JPEG at quality 0.75. Stored as `~/Library/Application Support/Murah Player/thumbs/<sha256 of path>.jpg`, never next to the video. The position a thumbnail was taken at is kept in an extended attribute on the JPEG; it is regenerated only when the resume position moves more than 30 s from there. At most 200 files, the oldest deleted first.

## Architecture

```
Package.swift                SwiftPM, root of repo, macOS 14+
Sources/CMPV                 system library: libmpv client + render API (module map)
Sources/CFFmpeg              system library: libavformat/avcodec/avutil/swresample (same dylibs libmpv already ships)
Sources/MurahCore            testable engine and logic, no AppKit
  Engine/                    MPVController, MPVOpenGLRenderer, MPVNode, MPVTrack, MPVEvent (foundation)
  Subtitles/  Audio/         package B
  Library/                   package C
  Thumbnails/                package A
  Playback/                  shared: timeline maths, shortcut map, overlay layout
Sources/MurahPlayer          the AppKit app
  App/                       main, AppDelegate, PlayerContext, PlayerFeature, window, VideoLayer, menus (foundation)
  Features/UI/               package A (UIFeature)
  Features/Subtitles/        package B (SubtitlesFeature)
  Features/Library/          package C (LibraryFeature)
Tests/MurahCoreTests         Swift Testing; one file per package
Packaging/Info.plist         bundle metadata (package D)
scripts/bundle.sh            builds and signs dist-mac/Murah Player.app (package D)
```

**Engine.** `MPVController` (`@MainActor @Observable`) owns one `mpv_handle`. mpv's wakeup callback schedules a drain on a background serial queue, which decodes events into `Sendable` Swift values (`MPVEvent`, `MPVNode`) and hands them to the main actor in batches. Built-in observed properties are published as plain stored properties (`position`, `duration`, `isPaused`, `tracks`, ...); `time-pos` is coalesced to 0.2 s steps so SwiftUI does not redraw every frame.

**Rendering.** libmpv render API with OpenGL inside a `CAOpenGLLayer`. Reasons: mpv has no Metal render backend (only OpenGL, software and D3D11 in `render.h`); `--wid` embedding is not supported for the macOS GPU backends; the software render API costs CPU. OpenGL is deprecated but still works on macOS 15, VideoToolbox hwdec interops through IOSurface, and `kCGLPFASupportsAutomaticGraphicsSwitching` keeps dual-GPU Macs on the integrated GPU. `GL_SILENCE_DEPRECATION` is set per target. `MPV_RENDER_PARAM_ADVANCED_CONTROL` is deliberately off: with it the core blocks until the render thread services updates, which stalls playback when the layer is not drawing (found while writing the offscreen render test).

**Secure defaults** (`MPVController.defaultOptions`): no user `mpv.conf`, no Lua scripts, no OSC, no web-video download hook, no stats/console/select/commands/context-menu scripts, no terminal, no mpv key bindings, no following playlist or reference entries inside media (`access-references=no`), and the app only opens local files. The app makes no network requests; anything that needs network must say so in its package section. No shell-outs; tests use `Process` with fixed arguments only.

### Foundation interfaces (frozen; change only by agreement in the epic)

`MurahCore`
- `MPVController(overrides: [String: String] = [:]) throws`; `defaultOptions`.
- Published: `path`, `mediaTitle`, `duration`, `position`, `isPaused`, `isIdle`, `isSeeking`, `volume`, `isMuted`, `speed`, `tracks: [MPVTrack]`, `lastEndReason`.
- `command(_ args: String...)`, `command(_ args: [String])`, `setProperty(_:_:)` for `String`/`Double`/`Bool`/`Int`, `property(_:) -> MPVNode?`.
- `observe(_ name:, handler: @MainActor (MPVNode) -> Void) -> MPVSubscription`, `onEvent(_ handler: @MainActor (MPVEvent) -> Void) -> MPVSubscription`, `cancel(_:)`.
- `load(_ url:, mode: "replace" | "append" | ..., options: [String: String])`: per-file options use mpv's `%len%` quoting, so values may contain commas.
- `togglePause()`, `seek(to:)` (exact), `seek(by:)`, `stop()`, `shutdown()`.
- `makeOpenGLRenderer(getProcAddress:)` for the video layer only.

`MurahPlayer` (`App/PlayerContext.swift`)
- `PlayerContext.player`, `.window`.
- `markers: [SeekMarker]`: C (and B if needed) write, A draws on the seek bar.
- `showOSD(_:seconds:)` / `osdMessage`: anyone posts, A renders.
- `loadOptionProviders: [(URL) -> [String: String]]`: C adds resume `start`, remembered `sid`/`aid`/`sub-delay`; B may add subtitle defaults. Later providers win.
- `openObservers: [([URL]) -> Void]`: C records history and builds the folder playlist.
- `open(_ urls:)`: media replaces/appends, subtitle files are `sub-add`ed.
- `perform { try ... }`: runs an mpv call and shows failures in the OSD instead of dropping them.
- `protocol PlayerFeature { init(context:); var menus: [NSMenuItem]; var overlays: [NSView] }`. Overlays stack Library below Subtitles below UI; menus go between File and Window in the order UI, Subtitles, Library. `ClosureMenuItem` builds menu items from closures.

Features never import each other's types. Cross-package data goes through `PlayerContext` or mpv properties.

## Work packages

Each package owns the files listed and may create new files only inside its directories. Nobody edits another package's files or the foundation files; if a foundation interface is missing, add a request to the epic and the lead adds it. `Package.swift` is foundation-owned; no package needs a new dependency (CFFmpeg is already linked).

### A. Player UI and controls (#4)

Owns: `Sources/MurahPlayer/Features/UI/**`, `Sources/MurahCore/Thumbnails/**`, `Tests/MurahCoreTests/ThumbnailTests.swift`.
Consumes: `MPVController` published state and commands, `PlayerContext.markers`, `osdMessage`, `window`.
Delivers: auto-hiding control bar (play/pause, seek bar with markers and hover thumbnail, time, volume, speed, track buttons that open B's menus via mpv properties), OSD, Playback and View menus with standard player shortcuts (space, arrows, shift-arrows, `[`/`]` speed, `f` fullscreen, `m` mute, `s` screenshot, `.`/`,` frame step), aspect-correct window sizing from `video-params`, float on top, Picture in Picture, media keys and Now Playing, sleep prevention while playing (IOPMAssertion), idle screen with "Open..." when nothing is loaded.
Notes: thumbnails via CFFmpeg keyframe decode at small size into an in-memory cache, never a second full mpv. Public-API PiP needs frames as `CVPixelBuffer`s for `AVSampleBufferDisplayLayer`; if that costs too much CPU, ship "float on top mini window" and note PiP as follow-up. Overlay `NSHostingView`s must not swallow clicks meant for the window outside the controls.
Acceptance: `swift build` with no warnings; `ThumbnailTests` decodes a thumbnail at t=3 s from the fixture MKV at the requested size; time formatting unit tests; manual checklist in the PR: shortcuts, fullscreen, controls hide after 2 s idle, media keys pause.

### B. Subtitles, audio and subtitle intelligence (#5, features #8, #9, #12)

Owns: `Sources/MurahPlayer/Features/Subtitles/**`, `Sources/MurahCore/Subtitles/**`, `Sources/MurahCore/Audio/**`, `Tests/MurahCoreTests/SubtitleTests.swift`, `Tests/MurahCoreTests/AudioTests.swift`.
Consumes: `MPVController` (`tracks`, `sid`/`aid`/`sub-delay`/`audio-delay`/`sub-scale`/`sub-pos`/`af` properties, `sub-add`), `PlayerContext.showOSD`, `loadOptionProviders`, CFFmpeg.
Delivers: Subtitles and Audio menus (track pickers built from `tracks`, add subtitle file, delay +/- 0.1 s with shortcuts, size, position, "prefer external subtitles"), auto-sync (#8), night mode (#9), then on-device translation (#12).
Auto-sync design: decode the audio track with libavformat/libavcodec, resample to 16 kHz mono with swresample on a background task, energy-based voice activity per 10 ms frame, build the subtitle on/off signal from the parsed SRT/ASS cues, FFT cross-correlation (Accelerate/vDSP) over a +/- 60 s window, apply the best offset to `sub-delay`, report confidence; cancellable, progress in OSD, no temp files.
Acceptance: fixture tests with a generated tone-burst audio track and an SRT shifted by a known offset: auto-sync recovers it within 0.1 s; SRT/ASS cue parser tests; night mode sets and clears the `af` chain (`property("af")` round-trip); track selection test on the fixture MKV.

### C. Library, resume, playlist and per-show memory (#6, features #10, #11)

Owns: `Sources/MurahPlayer/Features/Library/**`, `Sources/MurahCore/Library/**`, `Tests/MurahCoreTests/LibraryTests.swift`.
Consumes: `MPVController` (`path`, `position`, `duration`, `onEvent(.endFile/.fileLoaded)`, `chapter-list`, playlist commands), `PlayerContext.markers`, `loadOptionProviders`, `openObservers`, `showOSD`.
Delivers: JSON store under `~/Library/Application Support/Murah Player/` (atomic writes, no database), resume position per file, recent and "continue watching" list (shown on the home screen when idle), next episode in folder (natural sort), Library menu, bookmarks (#10) with seek-bar markers and a jump list, skip intro/credits (#11), per-show memory of sub/audio language, sub delay and intro range keyed by folder.
Acceptance: store round-trip and corruption-tolerance tests; natural-sort episode ordering test (`E2` before `E10`); resume provider returns `start` for a saved file and nothing for a finished one; intro range applied to a sibling file; bookmark markers appear in `PlayerContext.markers`.

### D. Packaging, CI and release (#7)

Owns: `scripts/**`, `Packaging/**`, `.github/**`, `README.md`, `build/icon.svg` and icon outputs.
Consumes: the `MurahPlayer` product; `scripts/bundle.sh` from the foundation.
Delivers: GitHub Actions on `macos-14`/`macos-15` arm64: `brew install mpv dylibbundler`, `swift build`, `swift test`, `scripts/bundle.sh`, upload the zipped app as an artifact; tag-triggered release with a DMG; README rewritten for the Swift app (build, test, bundle, Gatekeeper note for ad-hoc signing); bundle size report and trimming of unused dylibs (the foundation bundle is 64 MB with 50 dylibs from the Homebrew mpv).
Acceptance: CI green on a PR; the bundle check prints no `/opt/homebrew` path; README commands copy-paste and work.

## Toolchain notes (verified 10 Dec 2026, Command Line Tools only, Swift 6.1.2, macOS 15 arm64)

- No Xcode, no `xcodebuild`. `swift build` and `swift test` work.
- XCTest is **not** in the Command Line Tools. Swift Testing (`import Testing`) is, and `swift test` runs it, but only with `platforms: [.macOS(.v14)]`; the default deployment target fails with "'isolation()' is only available in macOS 10.15 or newer".
- `pkg-config mpv` fails because Homebrew's `mpv.pc` requires `libarchive.pc`, which is keg-only. The package therefore links with explicit `-I/-L /opt/homebrew` unsafe flags (fine for a root package; Apple Silicon Homebrew prefix assumed).
- Swift 6 isolation trap: a C callback closure (mpv wakeup or render update) written inside a `@MainActor` type is inferred main-actor isolated and traps with SIGTRAP when mpv calls it from its own thread. Create those closures in a nonisolated type or `nonisolated static func` (see `EventPump.start` and `VideoLayer.updateCallback`).
- Tests generate their fixtures with Homebrew `ffmpeg` (pulled in by `brew install mpv`); the GUI is never launched in tests. Rendering is verified offscreen through a CGL context and framebuffer.

## Commands

```
brew install mpv dylibbundler
nice -n 19 swift build -j 2
nice -n 19 swift test -j 2
nice -n 19 scripts/bundle.sh      # dist-mac/Murah Player.app, ad-hoc signed
```
