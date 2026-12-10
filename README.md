# Murah Player

A small native macOS video player built on libmpv. "Murah" is Indonesian for cheap: it is free, and it exists because playing an MKV with an SRT subtitle on a Mac should not need a paid app.

## Why a rewrite

The first version was an Electron app that played video through the built-in web `<video>` element. That has two problems with ordinary downloaded files:

- It cannot decode AC3, E-AC3 or DTS audio, so many MKV files played with no sound.
- It cannot show subtitles embedded in MKV (ASS, PGS); only an external SRT worked.

Apple's own AVFoundation does not help: it cannot open MKV at all. So the player is now Swift and AppKit on top of libmpv, which decodes through FFmpeg.

## Features

- Plays every container and codec FFmpeg handles, including MKV with AC3/DTS audio, with hardware decoding through VideoToolbox.
- Subtitles: embedded ASS/SSA/PGS/SRT, sidecar SRT files loaded automatically, add a subtitle file, track picker, delay, size and position, and an option to prefer subtitle files over embedded ones.
- Audio: track picker, delay, volume and mute.
- Playback: seek with a thumbnail preview, speed, frame step, A-B loop, screenshots to the Desktop.
- Window: sized to the video, full screen, float on top, a mini player (a small floating window in the corner of the screen), and controls that hide after 2 seconds.
- System: media keys and Now Playing, and the Mac stays awake while a video plays.
- Home screen: with nothing played yet, a centred drop zone with an "Open File..." button and the formats it plays. With history, Continue Watching cards show the frame where playback stopped, a progress bar, the title and the time left, and click to resume; below them, Recent lists the last files opened. Files that no longer exist are hidden.
- Memory: resume where you left off, File > Open Recent (with Clear Menu, which keeps resume positions and bookmarks), the next episode in the folder, and per-show subtitle and audio language and subtitle delay.

Beyond the basics:

- **Subtitle auto-sync.** Lines up a subtitle file that is a few seconds off by matching it against the speech in the audio track, in one click.
- **Night mode.** Compresses loud sounds and lifts dialogue for late-night watching.
- **Timeline bookmarks.** Named marks on the seek bar, saved per file, with a jump list.
- **Skip intro and credits per show.** Uses chapters named Intro, Opening, Credits and similar when the file has them; otherwise mark the intro once and it is offered for every episode in that folder. Auto-skip is optional.
- **On-device subtitle translation** (macOS 15 or later). Translates the current text subtitle with Apple's Translation framework. The first time you pick a language, macOS asks to download its language pack; after that it works offline and the text never leaves the Mac.

Private by default: the app opens local files only, makes no network requests of its own, does not follow links inside playlists or media files, and does not load mpv config files or scripts.

What the app remembers stays in `~/Library/Application Support/Murah Player`: the library file and the home screen thumbnails (small JPEGs, at most 200, oldest removed first). Nothing is ever written next to your videos.

## Install

Download the DMG from [Releases](https://github.com/chud-lori/murah-media-player/releases), open it and drag Murah Player to Applications. It needs macOS 14 or later on Apple Silicon.

The app is not notarized by Apple, so Gatekeeper blocks the first launch. Open it once, then go to System Settings > Privacy & Security and click Open Anyway. Alternatively, clear the quarantine flag:

```sh
xattr -dr com.apple.quarantine "/Applications/Murah Player.app"
```

## Build from source

You need macOS 14 or later on Apple Silicon, the Command Line Tools (Xcode is not required) and Homebrew.

```sh
xcode-select --install
brew install mpv dylibbundler librsvg
```

`mpv` brings libmpv and FFmpeg; the tests also use its `ffmpeg` command to generate sample media. `dylibbundler` and `librsvg` are only needed for the app bundle.

```sh
swift build                # debug build
swift test                 # engine tests, headless
swift run MurahPlayer      # run without bundling
scripts/bundle.sh          # dist-mac/Murah Player.app with libmpv and its dylibs inside
scripts/test-bundle.sh     # rerun the engine tests against the dylibs in the bundle
scripts/dmg.sh             # dist-mac/Murah-Player-<version>.dmg
```

### Signing

`scripts/bundle.sh` signs ad-hoc by default. An ad-hoc signature changes on every build, so macOS asks for folder access again after each update. To keep one identity across builds, create a self-signed certificate once:

```sh
scripts/macos-signing-cert.sh
```

`bundle.sh` then signs with it automatically. Set `SIGN_IDENTITY` to use a certificate with a different name.

### Releases

Pushing a tag such as `v0.2.0` runs `.github/workflows/release.yml`, which builds the app, tests the bundled dylibs and attaches the DMG to a GitHub Release. To sign releases with the same certificate, export it and store it as repository secrets:

```sh
scripts/macos-signing-cert.sh signing.p12   # saves the .p12 and its password file, prints the gh commands
```

Without those secrets the release is signed ad-hoc.

## Keyboard shortcuts

Playback and View:

| Key | Action |
| --- | --- |
| Space | Play or pause |
| Left / Right | Back / forward 5 seconds |
| Shift + Left / Right | Back / forward 30 seconds |
| , / . | Previous / next frame |
| [ / ] | Slower / faster |
| Delete | Normal speed |
| L | A-B loop: set start, set end, clear |
| S | Screenshot |
| Up / Down | Volume up / down |
| M | Mute |
| F | Full screen |
| Shift + T | Float on top |
| Ctrl + Cmd + P | Mini player |
| Cmd + 0 / 1 / 2 | Half, normal or double size |

Subtitles and Audio:

| Key | Action |
| --- | --- |
| Z / X | Subtitle delay -0.1 / +0.1 s |
| Shift + Z | Reset subtitle delay |
| Option + Cmd + S | Sync subtitles to the audio |
| Shift + G / Shift + F | Bigger / smaller subtitles |
| R / Shift + R | Move subtitles up / down |
| Ctrl + - / Ctrl + = | Audio delay -0.1 / +0.1 s |
| Ctrl + 0 | Reset audio delay |
| N | Night mode |

Library:

| Key | Action |
| --- | --- |
| Shift + Cmd + N | Next episode |
| Cmd + B | Add bookmark |
| Option + Cmd + Left / Right | Previous / next bookmark |
| Cmd + K | Skip intro or credits |

Cmd + O opens a file. Double-click the video to toggle full screen.

## Project layout

```
Sources/MurahCore      engine and logic, no AppKit (tested by Tests/MurahCoreTests)
Sources/MurahPlayer    the AppKit app
Packaging/Info.plist   bundle metadata
scripts/               bundle, DMG, signing and bundle test scripts
build/icon.svg         app icon source; bundle.sh renders the .icns from it
```

`SPEC.md` has the architecture and the reasons behind it.

## License

ISC, see [LICENSE](LICENSE).
