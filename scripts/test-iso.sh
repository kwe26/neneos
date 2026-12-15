#!/usr/bin/env bash
# Boot the ISO in QEMU.  Usage: scripts/test-iso.sh [bios|efi]
set -euo pipefail
source "$(dirname "$0")/../config.sh"
ISO="$OUT_DIR/neneos-$NENE_VERSION-$NENE_ARCH.iso"
MODE=${1:-efi}
ARGS=(-m 2048 -smp 2 -drive file="$ISO",media=cdrom,if=none,id=cd0,readonly=on
      -device ahci,id=ahci -device ide-cd,drive=cd0,bus=ahci.0,bootindex=0 -vga virtio -serial mon:stdio)
[ -e /dev/kvm ] && ARGS+=(-enable-kvm -cpu host)
if [ "$MODE" = efi ]; then
    VARS="$OUT_DIR/OVMF_VARS.fd"; cp -n /usr/share/OVMF/OVMF_VARS_4M.fd "$VARS"
    ARGS+=(-drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd
           -drive if=pflash,format=raw,file="$VARS")
fi
exec qemu-system-x86_64 "${ARGS[@]}" "${@:2}"
