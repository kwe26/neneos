#!/usr/bin/env bash
# Build the default NeneOS Flutter shell (Linux desktop, release).
set -euo pipefail
source "$(dirname "$0")/../config.sh"
command -v flutter >/dev/null || { echo "flutter not found in PATH" >&2; exit 1; }
cd "$APP_DIR"
flutter pub get
flutter build linux --release
echo "==> App bundle: $APP_BUNDLE"
# Wayland -> X11 window bridge for Android apps (needs libwlroots-0.19-dev)
if [ "$NENE_ANDROID" = 1 ]; then
    make -C "$NENE_TOP/droidwm"
    echo "==> nene-droidwm: $NENE_TOP/droidwm/nene-droidwm"
fi
