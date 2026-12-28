#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$ROOT/.." && pwd)"
BUILD_DIR="${REPO_ROOT}/build"
APP_DIR="${BUILD_DIR}/TargetBridge Receiver.app"
BIN_NAME="TargetBridgeReceiver"
APP_NAME="TargetBridge Receiver"
APP_VERSION="${APP_VERSION:-3.6.1-rc.2}"
STAMP="${APP_BUILD:-$(date +%Y%m%d%H%M%S)}"
ARCH="$(uname -m)"
ICONSET_DIR="$(mktemp -d)"
ICON_FILE="${ROOT}/TargetBridgeAssets/Assets.xcassets/AppIcon.appiconset/icon_1024.png"
ICNS_PATH="${APP_DIR}/Contents/Resources/TargetBridgeReceiver.icns"
SIGNING_CONFIG="${TARGETBRIDGE_SIGNING_CONFIG:-$HOME/Library/Application Support/TargetBridge/Build/receiver-signing-identity.txt}"

# Development builds remain possible without a certificate. A configured or
# required release build must never silently fall back to a new ad-hoc identity.
if [[ -n "${TARGETBRIDGE_CODESIGN_IDENTITY:-}" ||
      -n "${TARGETBRIDGE_SIGNING_CONFIG:-}" || -e "$SIGNING_CONFIG" ||
      "${TARGETBRIDGE_REQUIRE_PERSISTENT_SIGNING:-0}" == 1 ]]; then
  "$SCRIPT_DIR/sign_targetbridge_receiver_app.sh" --check-identity
else
  echo "WARNING: unconfigured disposable build; this ad-hoc app is not an identity-preserving update." >&2
  export TARGETBRIDGE_CODESIGN_IDENTITY=-
  export TARGETBRIDGE_ALLOW_ADHOC=1
fi

# Build dependencies come from Homebrew or MacPorts. Homebrew has moved Intel
# Macs to its lowest support tier, so MacPorts is a first-class alternative.
# TB_PACKAGE_MANAGER=brew|port picks one explicitly; otherwise Homebrew is
# used when present, then MacPorts.
find_tool() {
  local name="$1"; shift
  local candidate
  candidate="$(command -v "$name" 2>/dev/null || true)"
  if [[ -n "$candidate" ]]; then print -r -- "$candidate"; return 0; fi
  for candidate in "$@"; do
    if [[ -x "$candidate" ]]; then print -r -- "$candidate"; return 0; fi
  done
  return 1
}
BREW_BIN="$(find_tool brew /opt/homebrew/bin/brew /usr/local/bin/brew || true)"
PORT_BIN="$(find_tool port /opt/local/bin/port || true)"
PACKAGE_MANAGER="${TB_PACKAGE_MANAGER:-}"
if [[ -z "$PACKAGE_MANAGER" ]]; then
  if [[ -n "$BREW_BIN" ]]; then PACKAGE_MANAGER=brew
  elif [[ -n "$PORT_BIN" ]]; then PACKAGE_MANAGER=port
  fi
fi
case "$PACKAGE_MANAGER" in
  brew)
    [[ -n "$BREW_BIN" ]] || { echo "TB_PACKAGE_MANAGER=brew, but Homebrew was not found" >&2; exit 1; }
    PM_PREFIX="$("$BREW_BIN" --prefix)"
    INSTALL_HINT="brew install ffmpeg sdl2 pkgconf dylibbundler"
    ;;
  port)
    [[ -n "$PORT_BIN" ]] || { echo "TB_PACKAGE_MANAGER=port, but MacPorts was not found" >&2; exit 1; }
    PM_PREFIX="${PORT_BIN:h:h}"
    INSTALL_HINT="sudo port install ffmpeg libsdl2 pkgconfig dylibbundler"
    ;;
  "")
    echo "No package manager found. Install Homebrew (https://brew.sh) or MacPorts (https://www.macports.org), then:" >&2
    echo "  Homebrew: brew install ffmpeg sdl2 pkgconf dylibbundler" >&2
    echo "  MacPorts: sudo port install libsdl2 pkgconfig dylibbundler nasm" >&2
    exit 1
    ;;
  *)
    echo "TB_PACKAGE_MANAGER must be brew or port, not '$PACKAGE_MANAGER'" >&2
    exit 1
    ;;
esac
export PATH="$PM_PREFIX/bin:$PATH"

# FFmpeg: "minimal" builds a small static FFmpeg with only what the receiver
# uses (see build_minimal_ffmpeg.sh); "system" links the package manager's
# FFmpeg and bundles its libraries. MacPorts' FFmpeg depends on libraries that
# cannot be bundled, so minimal is the default there.
FFMPEG_MODE="${TB_FFMPEG:-}"
if [[ -z "$FFMPEG_MODE" ]]; then
  if [[ "$PACKAGE_MANAGER" == port ]]; then FFMPEG_MODE=minimal; else FFMPEG_MODE=system; fi
fi
case "$FFMPEG_MODE" in
  system) ;;
  minimal)
    if [[ "$PACKAGE_MANAGER" == brew ]]; then
      INSTALL_HINT="brew install sdl2 pkgconf dylibbundler nasm"
    else
      INSTALL_HINT="sudo port install libsdl2 pkgconfig dylibbundler nasm"
    fi
    ;;
  *)
    echo "TB_FFMPEG must be minimal or system, not '$FFMPEG_MODE'" >&2
    exit 1
    ;;
esac
echo "Build dependencies: $PACKAGE_MANAGER ($PM_PREFIX), FFmpeg: $FFMPEG_MODE"

if [[ -z "${PKG:-}" ]]; then
  if command -v pkgconf &>/dev/null; then PKG=pkgconf
  elif command -v pkg-config &>/dev/null; then PKG=pkg-config
  else
    echo "pkgconf/pkg-config not found. Install the build dependencies with:" >&2
    echo "  $INSTALL_HINT" >&2
    exit 1
  fi
fi
export PKG
if [[ "$FFMPEG_MODE" == minimal ]]; then
  FFMPEG_PREFIX="$(zsh "$SCRIPT_DIR/build_minimal_ffmpeg.sh")"
  export PKG_CONFIG_PATH="$FFMPEG_PREFIX/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
fi
if ! "$PKG" --exists libavcodec libavutil libswscale sdl2; then
  echo "FFmpeg or SDL2 development files are missing ($PKG cannot find them). Install them with:" >&2
  echo "  $INSTALL_HINT" >&2
  exit 1
fi
if ! command -v dylibbundler &>/dev/null; then
  if [[ "$PACKAGE_MANAGER" == brew ]]; then
    echo "Installing dylibbundler..."
    "$BREW_BIN" install dylibbundler
  else
    echo "dylibbundler is missing. Install it with:" >&2
    echo "  sudo port install dylibbundler" >&2
    exit 1
  fi
fi

cd "$ROOT/TBReceiverC"
make clean
make PKG="$PKG" APP_VERSION="${APP_VERSION}" APP_BUILD="$STAMP"

mkdir -p "$BUILD_DIR"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$APP_DIR/Contents/Resources/Languages"

if [[ "$FFMPEG_MODE" == minimal ]] && otool -L "$ROOT/TBReceiverC/tbreceiver" | grep -q -E 'lib(avcodec|avutil|swscale)'; then
  echo "The receiver linked a shared FFmpeg instead of the minimal static one:" >&2
  otool -L "$ROOT/TBReceiverC/tbreceiver" | grep -E 'lib(avcodec|avutil|swscale)' >&2
  exit 1
fi
cp "$ROOT/TBReceiverC/tbreceiver" "$APP_DIR/Contents/MacOS/$BIN_NAME"
chmod +x "$APP_DIR/Contents/MacOS/$BIN_NAME"
cp "$REPO_ROOT/TargetBridge-Shared/Languages/"*.json "$APP_DIR/Contents/Resources/Languages/"

# Bundle dylib dependencies (ffmpeg and SDL) inside the .app.
# Some package managers provide sdl2-compat, which loads SDL3 at runtime
# through dlopen. dylibbundler cannot discover that dependency, while genuine
# SDL2 does not need SDL3 at all. Inspect the bundled SDL2 artifact instead of
# assuming which package was installed on the build Mac.
# dylibbundler asks on stdin for any library it cannot locate; with its
# output captured that prompt would be invisible, so stdin is closed and the
# question ends up in the error log instead of hanging the build.
mkdir -p "$APP_DIR/Contents/Frameworks"
BUNDLER_LOG="$(mktemp)"
if ! dylibbundler -od -b \
  -x "$APP_DIR/Contents/MacOS/$BIN_NAME" \
  -d "$APP_DIR/Contents/Frameworks/" \
  -p @executable_path/../Frameworks/ \
  -s "$PM_PREFIX/lib" \
  </dev/null >"$BUNDLER_LOG" 2>&1; then
  echo "dylibbundler failed to bundle the receiver libraries:" >&2
  tail -20 "$BUNDLER_LOG" >&2
  rm -f "$BUNDLER_LOG"
  exit 1
fi
rm -f "$BUNDLER_LOG"

SDL2_IN_APP="$(find "$APP_DIR/Contents/Frameworks" -type f -name 'libSDL2*.dylib' -print -quit)"
if [[ -n "$SDL2_IN_APP" ]] && strings -a "$SDL2_IN_APP" | grep -q 'libSDL3'; then
  SDL3_DYLIB=""
  for candidate in "$PM_PREFIX/opt/sdl3/lib/libSDL3.dylib" "$PM_PREFIX/lib/libSDL3.dylib"; do
    if [[ -f "$candidate" ]]; then SDL3_DYLIB="$candidate"; break; fi
  done
  if [[ -z "$SDL3_DYLIB" ]]; then
    echo "SDL3 runtime library is required by bundled sdl2-compat but was not found. Install it with:" >&2
    if [[ "$PACKAGE_MANAGER" == brew ]]; then echo "  brew install sdl3" >&2
    else echo "  sudo port install libsdl3" >&2
    fi
    exit 1
  fi
  cp -L "$SDL3_DYLIB" "$APP_DIR/Contents/Frameworks/libSDL3.dylib"
  install_name_tool \
    -id "@executable_path/../Frameworks/libSDL3.dylib" \
    "$APP_DIR/Contents/Frameworks/libSDL3.dylib"
else
  echo "Bundled SDL2 is native; SDL3 runtime is not required."
fi

if [[ -f "$ICON_FILE" ]]; then
  mkdir -p "${ICONSET_DIR}/TargetBridgeReceiver.iconset"
  sips -z 16 16     "$ICON_FILE" --out "${ICONSET_DIR}/TargetBridgeReceiver.iconset/icon_16x16.png" >/dev/null
  sips -z 32 32     "$ICON_FILE" --out "${ICONSET_DIR}/TargetBridgeReceiver.iconset/icon_16x16@2x.png" >/dev/null
  sips -z 32 32     "$ICON_FILE" --out "${ICONSET_DIR}/TargetBridgeReceiver.iconset/icon_32x32.png" >/dev/null
  sips -z 64 64     "$ICON_FILE" --out "${ICONSET_DIR}/TargetBridgeReceiver.iconset/icon_32x32@2x.png" >/dev/null
  sips -z 128 128   "$ICON_FILE" --out "${ICONSET_DIR}/TargetBridgeReceiver.iconset/icon_128x128.png" >/dev/null
  sips -z 256 256   "$ICON_FILE" --out "${ICONSET_DIR}/TargetBridgeReceiver.iconset/icon_128x128@2x.png" >/dev/null
  sips -z 256 256   "$ICON_FILE" --out "${ICONSET_DIR}/TargetBridgeReceiver.iconset/icon_256x256.png" >/dev/null
  sips -z 512 512   "$ICON_FILE" --out "${ICONSET_DIR}/TargetBridgeReceiver.iconset/icon_256x256@2x.png" >/dev/null
  sips -z 512 512   "$ICON_FILE" --out "${ICONSET_DIR}/TargetBridgeReceiver.iconset/icon_512x512.png" >/dev/null
  cp "$ICON_FILE" "${ICONSET_DIR}/TargetBridgeReceiver.iconset/icon_512x512@2x.png"
  iconutil -c icns "${ICONSET_DIR}/TargetBridgeReceiver.iconset" -o "$ICNS_PATH" >/dev/null 2>&1 || true
fi

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>$BIN_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>com.targetbridge.receiver</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleIconFile</key>
    <string>TargetBridgeReceiver</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>$STAMP</string>
    <key>LSMinimumSystemVersion</key>
    <string>11.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"
# Match the launch requirement to the bundled runtimes before sealing the app.
zsh "$SCRIPT_DIR/set_receiver_minimum_macos.sh" "$APP_DIR"
# Sign the complete bundle only after all runtime dependencies are present.
"$SCRIPT_DIR/sign_targetbridge_receiver_app.sh" "$APP_DIR"

# A released bundle must never depend on the Homebrew or MacPorts installation
# used to compile it. Check the executable and every bundled dynamic library after
# dylibbundler and the optional SDL3 copy have completed.
MACHO_FILES=(
  "$APP_DIR/Contents/MacOS/$BIN_NAME"
  "$APP_DIR/Contents/Frameworks/"*.dylib(N)
)
EXTERNAL_PACKAGE_REFS="$(
  otool -L "${MACHO_FILES[@]}" 2>/dev/null |
    awk -v prefix="$PM_PREFIX/" '$1 ~ /^\/(usr\/local|opt\/homebrew|opt\/local)\// || index($1, prefix) == 1 { print }'
)"
if [[ -n "$EXTERNAL_PACKAGE_REFS" ]]; then
  echo "Receiver bundle still references libraries outside the app:" >&2
  echo "$EXTERNAL_PACKAGE_REFS" >&2
  exit 1
fi

xattr -cr "$APP_DIR" >/dev/null 2>&1 || true
rm -rf "$ICONSET_DIR"

echo "${APP_NAME} built: $APP_DIR"
echo "Version: ${APP_VERSION} ($STAMP)"
echo "Build architecture: $ARCH"
