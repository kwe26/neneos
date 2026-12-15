#!/usr/bin/env bash
# Build NeneOS end to end: Flutter app -> rootfs -> ISO.
#   sudo ./build.sh            (flutter must be on root's PATH, or run scripts/build-app.sh as your user first)
set -euo pipefail
cd "$(dirname "$0")"
source ./config.sh
[ -x "$APP_BUNDLE/nene_shell" ] && [ "${REBUILD_APP:-0}" != 1 ] || scripts/build-app.sh
[ "$NENE_ATL" != 1 ] || [ -x "$OUT_DIR/atl-stage/usr/bin/android-translation-layer" ] || scripts/build-atl.sh
scripts/build-rootfs.sh
scripts/build-iso.sh
