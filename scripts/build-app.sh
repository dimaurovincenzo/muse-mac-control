#!/bin/bash
# Assemble dist/MuseMacControl.app from a SwiftPM release build and sign it.
# Default: Apple Development identity when present, otherwise ad-hoc.
# --adhoc or SIGN_IDENTITY=- : always codesign --force --deep --sign -
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

ADHOC=0
for arg in "$@"; do
  case "$arg" in
    --adhoc) ADHOC=1 ;;
    -h|--help)
      echo "Usage: scripts/build-app.sh [--adhoc]"
      echo "  --adhoc          Sign with codesign --force --deep --sign -"
      echo "  SIGN_IDENTITY=-  Same as --adhoc"
      exit 0
      ;;
    *)
      echo "unknown argument: $arg" >&2
      echo "Usage: scripts/build-app.sh [--adhoc]" >&2
      exit 1
      ;;
  esac
done

if [[ "${SIGN_IDENTITY:-}" == "-" ]]; then
  ADHOC=1
fi

BUILD_CONFIG="${BUILD_CONFIG:-release}"
APP_BUNDLE_ID="${APP_BUNDLE_ID:-io.musemaccontrol.app}"

case "$APP_BUNDLE_ID" in
  *[!A-Za-z0-9.-]*)
    echo "APP_BUNDLE_ID may contain only letters, digits, dots, and hyphens" >&2
    exit 1
    ;;
esac

swift build -c "$BUILD_CONFIG"
BIN_DIR="$(swift build -c "$BUILD_CONFIG" --show-bin-path)"
BIN="$BIN_DIR/MuseMacControl"
if [[ ! -x "$BIN" ]]; then
  echo "missing executable: $BIN" >&2
  exit 1
fi

APP="$ROOT/dist/MuseMacControl.app"
STAGE="$ROOT/dist/MuseMacControl.app.staging"
PREV="$ROOT/dist/MuseMacControl.app.previous"
ICON="$ROOT/assets/AppIcon.icns"
if [[ ! -f "$ICON" ]]; then
  echo "missing assets/AppIcon.icns" >&2
  exit 1
fi
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp "$BIN" "$STAGE/Contents/MacOS/MuseMacControl"
chmod +x "$STAGE/Contents/MacOS/MuseMacControl"
cp "$ICON" "$STAGE/Contents/Resources/AppIcon.icns"

# Native WhatsApp helper: CGO-free Go binary, signed before the .app.
GO_BIN="${GO_BIN:-/opt/homebrew/bin/go}"
if [[ ! -x "$GO_BIN" ]]; then
  GO_BIN="$(command -v go || true)"
fi
if [[ -z "$GO_BIN" ]]; then
  echo "missing go toolchain" >&2
  exit 1
fi
HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in
  arm64) GOARCH=arm64 ;;
  x86_64) GOARCH=amd64 ;;
  *)
    echo "unsupported architecture: $HOST_ARCH" >&2
    exit 1
    ;;
esac
mkdir -p "$STAGE/Contents/Helpers"
(
  cd "$ROOT/NativeHelpers/muse-wa-bridge"
  CGO_ENABLED=0 GOOS=darwin GOARCH="$GOARCH" "$GO_BIN" build -trimpath -ldflags="-s -w" -o "$STAGE/Contents/Helpers/muse-wa-bridge" .
)
chmod +x "$STAGE/Contents/Helpers/muse-wa-bridge"

cat > "$STAGE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>MuseMacControl</string>
  <key>CFBundleIdentifier</key>
  <string>${APP_BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>MuseMacControl</string>
  <key>CFBundleDisplayName</key>
  <string>MuseMacControl</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>en</string>
    <string>it</string>
  </array>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.2.0</string>
  <key>CFBundleVersion</key>
  <string>2</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>Captures the screen when a paired device requests a screenshot.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>Checks whether this app may automate System Events. Remote control does not send Apple events unless a command needs them.</string>
</dict>
</plist>
EOF

# Strip debug symbols (which embed local source paths) before signing,
# so release bundles never leak /Users/... paths. Must run before codesign.
if [[ "$BUILD_CONFIG" == "release" ]]; then
  strip -S "$STAGE/Contents/MacOS/MuseMacControl"
  echo "stripped: debug symbols"
fi

# Prebuilt TDLib embeds GitHub Actions source paths. Rewrite them in place
# with a same-length prefix so the signed binary contains no /Users/ strings.
/usr/bin/perl -e '
  local $/;
  my $path = $ARGV[0];
  open my $fh, "+<", $path or die "open $path: $!";
  binmode $fh;
  my $data = <$fh>;
  my $from = "/Users/runner/work";
  my $to   = "/opt/tdlib/source/";
  die "path rewrite length mismatch" unless length($from) == length($to);
  $data =~ s/\Q$from\E/$to/g;
  seek $fh, 0, 0 or die "seek: $!";
  print $fh $data or die "write: $!";
  truncate $fh, length($data) or die "truncate: $!";
  close $fh or die "close: $!";
' "$STAGE/Contents/MacOS/MuseMacControl"
if strings "$STAGE/Contents/MacOS/MuseMacControl" | grep -q '/Users/'; then
  echo "release binary still contains /Users/ paths" >&2
  exit 1
fi

if [[ "$ADHOC" -eq 1 ]]; then
  echo "signing: ad-hoc"
  codesign --force --sign - --timestamp=none "$STAGE/Contents/Helpers/muse-wa-bridge"
  codesign --force --deep --sign - --timestamp=none "$STAGE"
else
  if [[ -n "${APP_SIGN_IDENTITY:-}" ]]; then
    IDENTITY="$APP_SIGN_IDENTITY"
    echo "signing: configured identity"
  else
    IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:.*\)"/\1/p' | head -n 1 || true)"
    if [[ -z "$IDENTITY" ]]; then
      IDENTITY="-"
      echo "signing: ad-hoc"
    else
      echo "signing: Apple Development identity"
    fi
  fi
  codesign --force --sign "$IDENTITY" --timestamp=none "$STAGE/Contents/Helpers/muse-wa-bridge"
  codesign --force --sign "$IDENTITY" --timestamp=none "$STAGE"
fi
codesign --verify --deep --strict "$STAGE"
rm -rf "$PREV"
if [[ -d "$APP" ]]; then
  mv "$APP" "$PREV"
fi
mv "$STAGE" "$APP"
rm -rf "$PREV"
echo "verified: $APP"
