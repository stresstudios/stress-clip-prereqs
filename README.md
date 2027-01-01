# STRESS Clip

Native macOS app that turns long streams and videos into clips. It runs ffmpeg and whisper.cpp on your Mac, with no uploads.

Supported: macOS 13 (Ventura) and later, Apple silicon (arm64).

## Repository layout

| Path | What it is |
|---|---|
| `Sources/StreamClipper/` | SwiftUI app source |
| `scripts/make_app.sh` | Builds `stressclip.app` in `build/` |
| `scripts/bundle-runtime.sh` | Copies ffmpeg and whisper-cli, with their libraries, into the app (relinked, no Homebrew needed) |
| `scripts/make_pkg.sh` | Builds the installer package `build/STRESS-Clip-<version>.pkg` |
| `scripts/make_dmg.sh`, `scripts/Install STRESS Clip.command` | Older DMG installer path |
| `scripts/fetch-prereqs.sh`, `scripts/prereqs/manifest.tsv` | Downloads, checks and stages the right ffmpeg and whisper for each Mac |
| `scripts/pkg/` | Installer hooks: `preinstall` (download and verify), `postinstall` (install into the app) |
| `prereq-build/` | Recipe used to build ffmpeg 9.1, x264 and whisper.cpp 1.9.6 from source for macOS 13.0 |
| `Licenses/` | License texts and `THIRD-PARTY-NOTICES.txt` for the bundled tools. Copied into the app |

## Building

Requirements for building: Xcode command-line tools, and the speech model at `~/whisper-models/ggml-small.en.bin`.
The watermark files are read from `~/Desktop/stress logo/`. They are not in this repository.

```bash
scripts/make_app.sh         # build/stressclip.app
scripts/make_pkg.sh         # build/STRESS-Clip-<version>.pkg
```

The version comes from `scripts/Info.plist` (`CFBundleShortVersionString`).

## Prerequisites

The installer downloads prebuilt ffmpeg and whisper-cli archives during the install step. It checks the macOS version and the SHA-256 of each archive before it installs anything.

Hosted archives: GitHub release `prereqs-1` on the public repository [stresstudios/stress-clip-prereqs-archive](https://github.com/stresstudios/stress-clip-prereqs-archive). Current versions:

| Tool | Version | Minimum macOS | Archive | SHA-256 |
|---|---|---|---|---|
| ffmpeg | 9.1 | 13.0 | ffmpeg-9.1-macos13.0-arm64.tar.gz | 397e8cb8e5375bc82a018c1d9b1a66f632a8c2eaf0de3268fc8651094bd3e64c |
| whisper-cli (whisper.cpp) | 1.9.6 | 13.0 | whisper-1.9.6-macos13.0-arm64.tar.gz | 054b3a31007acd7568c283594c83c5e210a5a683991e75d1431ced43853f06f2 |

To add a version, build it with `prereq-build/`, add a row to `scripts/prereqs/manifest.tsv`, and upload the archive to a new release on the archive repository. The installer downloads without a login, so the archive repository must stay public.

## Licenses

STRESS Clip bundles ffmpeg and x264 (GPL-2.0-or-later, because ffmpeg is built with `--enable-gpl`) and whisper.cpp (MIT). The Whisper model is MIT licensed.
See `Licenses/THIRD-PARTY-NOTICES.txt` for the full notices, license texts and upstream source locations.
The STRESS brand marks, the watermark image and the outro video are proprietary. All rights reserved.
