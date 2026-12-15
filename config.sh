# NeneOS build configuration (sourced by scripts/*.sh). Override any value via env.
: "${NENE_SUITE:=resolute}"                       # Ubuntu release to debootstrap
: "${NENE_MIRROR:=http://archive.ubuntu.com/ubuntu}"
: "${NENE_ARCH:=amd64}"
: "${NENE_HOSTNAME:=neneos}"
: "${NENE_USER:=webos}"
: "${NENE_VERSION:=1.1}"
: "${NENE_ROOT_PASSWORD:=}"                       # empty = root account locked
: "${NENE_ISO_LABEL:=NENEOS}"
: "${NENE_ATL:=1}"                                # Android apps via Android Translation Layer (scripts/build-atl.sh)
: "${NENE_WINE:=1}"                               # Windows programs via Wine (64- and 32-bit; ~500 MB)
: "${NENE_WAYDROID:=0}"                           # full Android in a Waydroid container + LineageOS images (~1 GB)
: "${NENE_ANDROID:=$NENE_WAYDROID}"               # (older name for NENE_WAYDROID)

NENE_TOP="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOTFS="$NENE_TOP/rootfs"
APP_DIR="$NENE_TOP/app"
APP_BUNDLE="$APP_DIR/build/linux/x64/release/bundle"
OUT_DIR="$NENE_TOP/out"
LOGO="$NENE_TOP/assets/nene.png"
