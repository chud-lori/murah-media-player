# Murah Player

A small native macOS video player built on libmpv. "Murah" is Indonesian for cheap: it is free, and it exists because playing an MKV with an SRT subtitle on a Mac should not need a paid app.

## Why a rewrite

The first version was an Electron app that played video through the built-in web `<video>` element. That has two problems with ordinary downloaded files:

- It cannot decode AC3, E-AC3 or DTS audio, so many MKV files played with no sound.
- It cannot show subtitles embedded in MKV (ASS, PGS); only an external SRT worked.

Apple's own AVFoundation does not help: it cannot open MKV at all. So the player is now Swift and AppKit on top of libmpv, which decodes through FFmpeg.

## Features

- Plays every container and codec FFmpeg handles, including MKV with AC3/DTS audio, with hardware decoding through VideoToolbox.
- Subtitles: embedded ASS/SSA/PGS/SRT, sidecar SRT files loaded automatically, add a subtitle file, track picker, delay, size and position.
- Audio track picker, delay, volume and mute.
- Playback: seek with thumbnail preview, speed, frame step, A-B loop, screenshots.
- Window: fullscreen, float on top, auto-hiding controls, media keys and Now Playing, no sleep while playing.
- Resume where you left off, recent files, and the next episode in the folder.

Beyond the basics:

- **Subtitle auto-sync.** Lines up a subtitle that is a few seconds off by matching it against the speech in the audio track, in one click.
- **Night mode.** Compresses loud sounds and lifts dialogue for late-night watching.
- **Timeline bookmarks.** Named marks on the seek bar, saved per file.
- **Skip intro and credits per show.** Uses chapters when the file has them; otherwise mark the intro once and it is skipped for every episode in that folder.
- **On-device subtitle translation.** Translates the current subtitle with Apple's Translation framework. After the language pack downloads it works offline, and the text never leaves the Mac.

Private by default: the app makes no network requests and does not load mpv config files or scripts.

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
scripts/macos-signing-cert.sh signing.p12   # prints the gh commands for MACOS_CERT_P12 and MACOS_CERT_PASSWORD
```

Without those secrets the release is signed ad-hoc.

## Keyboard shortcuts

| Key | Action |
| --- | --- |
| Space | Play or pause |
| Left / Right | Seek back / forward |
| Shift + Left / Right | Seek back / forward further |
| [ / ] | Slower / faster |
| . / , | Next / previous frame |
| F | Fullscreen |
| M | Mute |
| S | Screenshot |
| Cmd + O | Open a file |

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

ISC
