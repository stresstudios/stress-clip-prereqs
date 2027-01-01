# STRESS Clip prerequisites

Prebuilt command-line tools used by the STRESS Clip app, built for macOS 13 (Ventura) and later on Apple silicon (arm64).

| File | Tool | Version | Minimum macOS | SHA-256 |
|---|---|---|---|---|
| ffmpeg-9.1-macos13.0-arm64.tar.gz | ffmpeg | 9.1 | 13.0 | 397e8cb8e5375bc82a018c1d9b1a66f632a8c2eaf0de3268fc8651094bd3e64c |
| whisper-1.9.6-macos13.0-arm64.tar.gz | whisper-cli (whisper.cpp) | 1.9.6 | 13.0 | 054b3a31007acd7568c283594c83c5e210a5a683991e75d1431ced43853f06f2 |

Each archive contains `bin/` with the tool and `Frameworks/` with the shared libraries it needs.

## Licenses and source

- **ffmpeg 9.1** is built with `--enable-gpl --enable-libx264`, so the binary is under the GPL. Source: https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
- **x264** (libx264, GPL-2.0-or-later). Source revision b35605ace3ddf7c1a5d67a2eb553f034aef41d55: https://code.videolan.org/videolan/x264.git
- **whisper.cpp 1.9.6** (MIT). Source: https://github.com/ggml-org/whisper.cpp/archive/refs/tags/v1.9.6.tar.gz

Corresponding source for the GPL components is available at the links above.
