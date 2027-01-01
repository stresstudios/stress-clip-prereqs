#!/bin/bash
# Builds x264, ffmpeg 9.1 and whisper.cpp 1.9.6 from source for macOS 13.0 on arm64.
set -euo pipefail
S="$(cd "$(dirname "$0")" && pwd)"
P="$S/prefix"
export MACOSX_DEPLOYMENT_TARGET=13.0
export CFLAGS="-mmacosx-version-min=13.0 -O2"
export LDFLAGS="-mmacosx-version-min=13.0"
export PKG_CONFIG_PATH="$P/lib/pkgconfig"
JOBS="$(sysctl -n hw.ncpu)"
echo "== x264"
git clone --no-hardlinks "$HOME/Library/Caches/Homebrew/x264--git" "$S/x264src"
cd "$S/x264src" && git checkout -q b35605ace3ddf7c1a5d67a2eb553f034aef41d55
./configure --prefix="$P" --enable-shared --disable-cli
make -j"$JOBS" && make install
echo "== ffmpeg 9.1"
cd "$S" && tar -xf ffmpeg-9.1.tar.xz
cd "$S/ffmpeg-9.1"
./configure --prefix="$P" --enable-shared --disable-static --enable-gpl --enable-libx264 \
  --disable-doc --disable-ffplay --disable-sdl2 --disable-debug --disable-pkg-config \
  --extra-cflags="-I$P/include -mmacosx-version-min=13.0" --extra-ldflags="-L$P/lib -mmacosx-version-min=13.0"
make -j"$JOBS" && make install
echo "== whisper.cpp 1.9.6"
cd "$S" && tar -xzf whisper.cpp-1.9.6.tar.gz
cd "$S/whisper.cpp-1.9.6"
cmake -B build -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_BUILD_TESTS=OFF
cmake --build build -j"$JOBS" --config Release --target whisper-cli
echo "== done"
