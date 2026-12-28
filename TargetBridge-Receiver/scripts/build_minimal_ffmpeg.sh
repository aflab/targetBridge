#!/bin/zsh
# Build the small, static FFmpeg the receiver needs: the H.264 and HEVC
# decoders with VideoToolbox hardware decoding, libswscale and libavutil.
#
# Package-manager FFmpeg builds pull in dozens of optional libraries (SVG,
# subtitles, codecs) that the receiver never uses. Some of them, such as
# MacPorts' librsvg, are linked without spare header space, so dylibbundler
# cannot rewrite their install names and the app cannot be bundled. Linking
# this minimal FFmpeg statically avoids all of that.
#
# Usage: build_minimal_ffmpeg.sh        prints the install prefix on stdout
# The result is cached per FFmpeg version, architecture and macOS target.
set -euo pipefail

FFMPEG_VERSION="9.1"
FFMPEG_SHA256="1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433"
FFMPEG_URL="https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz"

ARCH="$(uname -m)"
TARGET="${MACOSX_DEPLOYMENT_TARGET:-11.0}"
CACHE_ROOT="${TB_FFMPEG_CACHE:-$HOME/Library/Caches/TargetBridge}"
PREFIX="${CACHE_ROOT}/ffmpeg-${FFMPEG_VERSION}-minimal-${ARCH}-macos${TARGET}"
STAMP_FILE="${PREFIX}/.complete"

if [[ -f "$STAMP_FILE" ]]; then
  print -r -- "$PREFIX"
  exit 0
fi

if [[ "$ARCH" == x86_64 ]] && ! command -v nasm &>/dev/null; then
  echo "nasm is required to build FFmpeg's optimized x86 code. Install it with:" >&2
  echo "  sudo port install nasm     (MacPorts)" >&2
  echo "  brew install nasm          (Homebrew)" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Building minimal FFmpeg ${FFMPEG_VERSION} for ${ARCH} (macOS ${TARGET}+); this takes a few minutes, once." >&2
curl -fsSL --retry 3 -o "$WORK/ffmpeg.tar.xz" "$FFMPEG_URL"
ACTUAL_SHA256="$(shasum -a 256 "$WORK/ffmpeg.tar.xz" | awk '{print $1}')"
if [[ "$ACTUAL_SHA256" != "$FFMPEG_SHA256" ]]; then
  echo "FFmpeg download checksum mismatch: expected $FFMPEG_SHA256, got $ACTUAL_SHA256" >&2
  exit 1
fi
tar -xJf "$WORK/ffmpeg.tar.xz" -C "$WORK"

rm -rf "$PREFIX"
cd "$WORK/ffmpeg-${FFMPEG_VERSION}"
export MACOSX_DEPLOYMENT_TARGET="$TARGET"
if ! ./configure \
  --prefix="$PREFIX" \
  --enable-static --disable-shared --enable-pic \
  --disable-programs --disable-doc \
  --disable-autodetect --enable-videotoolbox \
  --disable-everything \
  --enable-decoder=h264,hevc \
  --enable-hwaccel=h264_videotoolbox,hevc_videotoolbox \
  --disable-avdevice --disable-avformat --disable-avfilter --disable-swresample \
  --enable-swscale \
  --extra-cflags="-mmacosx-version-min=$TARGET" \
  --extra-ldflags="-mmacosx-version-min=$TARGET" \
  >"$WORK/configure.log" 2>&1; then
  echo "FFmpeg configure failed:" >&2
  tail -20 "$WORK/configure.log" >&2
  [[ -f ffbuild/config.log ]] && tail -20 ffbuild/config.log >&2
  exit 1
fi
if ! make -j"$(sysctl -n hw.ncpu)" >"$WORK/make.log" 2>&1 || ! make install >>"$WORK/make.log" 2>&1; then
  echo "FFmpeg build failed:" >&2
  tail -30 "$WORK/make.log" >&2
  exit 1
fi

touch "$STAMP_FILE"
echo "Minimal FFmpeg installed in $PREFIX" >&2
print -r -- "$PREFIX"
