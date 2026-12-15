#!/usr/bin/env bash
# Package rootfs/ into a hybrid NeneOS live ISO (GRUB: BIOS/El Torito + UEFI x86_64, USB-bootable).
set -euo pipefail
source "$(dirname "$0")/../config.sh"
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
for t in mksquashfs grub-mkrescue xorriso mformat python3; do
    command -v "$t" >/dev/null || { echo "missing tool: $t (apt install squashfs-tools grub-pc-bin grub-efi-amd64-bin grub-common xorriso mtools python3-pil)" >&2; exit 1; }
done
[ -d /usr/lib/grub/i386-pc ] && [ -d /usr/lib/grub/x86_64-efi ] || { echo "need grub-pc-bin and grub-efi-amd64-bin" >&2; exit 1; }
for m in proc sys dev/pts dev run; do
    mountpoint -q "$ROOTFS/$m" && { echo "$ROOTFS/$m is still mounted (rootfs build running?)" >&2; exit 1; }
done

KERNEL=$(ls -1 "$ROOTFS"/boot/vmlinuz-* 2>/dev/null | sort -V | tail -1)
[ -n "$KERNEL" ] || { echo "no kernel in $ROOTFS/boot; run scripts/build-rootfs.sh" >&2; exit 1; }
KVER=${KERNEL##*/vmlinuz-}
INITRD="$ROOTFS/boot/initrd.img-$KVER"

STAGE="$OUT_DIR/iso"
ISO="$OUT_DIR/neneos-$NENE_VERSION-$NENE_ARCH.iso"
rm -rf "$STAGE"; mkdir -p "$STAGE/live" "$STAGE/boot/grub/themes/nene"

echo "==> kernel $KVER"
cp "$KERNEL" "$STAGE/live/vmlinuz"
cp "$INITRD" "$STAGE/live/initrd.img"
cp "$ROOTFS/etc/nene-release" "$STAGE/live/nene-release" 2>/dev/null || true

echo "==> squashfs"
mksquashfs "$ROOTFS" "$STAGE/live/filesystem.squashfs" \
    -comp zstd -Xcompression-level 19 -b 1M -noappend -no-progress -wildcards \
    -e boot/vmlinuz-* boot/initrd.img-* proc/* sys/* dev/* run/* tmp/*
du -sh "$STAGE/live/filesystem.squashfs"

echo "==> GRUB theme (logo: $LOGO)"
python3 - "$LOGO" "$STAGE/boot/grub/themes/nene" <<'PY'
# The background is a 4:3 canvas in the screen colour with a round logo near
# the top. theme.txt scales it to the screen height keeping its aspect
# ("fitheight") and centres it, so the circle stays round and proportional at
# any resolution; the sides blend into desktop-color.
import sys
from PIL import Image, ImageDraw, ImageFilter
logo_path, out = sys.argv[1], sys.argv[2]
BG = (14, 11, 20)
W, H = 2560, 1080   # wider than any screen: fitheight crops the sides
D = int(H * 0.36)              # logo diameter
CX, CY = W // 2, int(H * 0.31)  # logo centre
RING = 10
SS = 4                          # supersampling for smooth edges

canvas = Image.new("RGBA", (W, H), BG + (255,))

# soft pink glow behind the circle
glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
r = D // 2 + RING + 28
ImageDraw.Draw(glow).ellipse((CX - r, CY - r, CX + r, CY + r), fill=(255, 143, 177, 70))
canvas.alpha_composite(glow.filter(ImageFilter.GaussianBlur(40)))

def circle_mask(size):
    m = Image.new("L", (size * SS, size * SS), 0)
    ImageDraw.Draw(m).ellipse((0, 0, size * SS - 1, size * SS - 1), fill=255)
    return m.resize((size, size), Image.LANCZOS)

# pink ring
outer = D + 2 * RING
ring = Image.new("RGBA", (outer, outer), (255, 143, 177, 255))
ring.putalpha(circle_mask(outer))
canvas.alpha_composite(ring, (CX - outer // 2, CY - outer // 2))

# logo: centre-crop to a square, scale, round
logo = Image.open(logo_path).convert("RGBA")
side = min(logo.size)
logo = logo.crop(((logo.width - side) // 2, (logo.height - side) // 2,
                  (logo.width + side) // 2, (logo.height + side) // 2))
logo = logo.resize((D, D), Image.LANCZOS)
mask = circle_mask(D)
from PIL import ImageChops
logo.putalpha(ImageChops.multiply(logo.getchannel("A"), mask))
canvas.alpha_composite(logo, (CX - D // 2, CY - D // 2))

canvas.convert("RGB").save(f"{out}/background.png", optimize=True)
PY
cat > "$STAGE/boot/grub/themes/nene/theme.txt" <<'T'
title-text: ""
desktop-image: "background.png"
desktop-image-scale-method: "fitheight"
desktop-image-h-align: "center"
desktop-image-v-align: "center"
desktop-color: "#0E0B14"
terminal-font: "Unifont Regular 16"
message-color: "#cccccc"
message-bg-color: "#0E0B14"

+ boot_menu {
    left = 50%-210
    width = 420
    top = 62%
    height = 30%
    item_font = "Unifont Regular 16"
    selected_item_font = "Unifont Regular 16"
    item_color = "#9a8fa3"
    selected_item_color = "#ff8fb1"
    item_height = 26
    item_padding = 4
    item_spacing = 4
    scrollbar = false
}

+ label {
    id = "__timeout__"
    left = 0
    top = 100%-36
    width = 100%
    align = "center"
    color = "#6f6578"
    font = "Unifont Regular 16"
    text = "NeneOS will start in %d seconds"
}
T

CMDLINE="boot=live live-media-path=/live quiet splash loglevel=3 rd.udev.log_level=3 vt.global_cursor_default=0"
cat > "$STAGE/boot/grub/grub.cfg" <<G
set default=0
set timeout=3
set timeout_style=menu

insmod all_video
insmod gfxterm
insmod png
insmod font

if loadfont \$prefix/fonts/unicode.pf2 ; then
    set gfxmode=1280x800,1280x720,1366x768,1024x768,auto
    set gfxpayload=keep
    terminal_output gfxterm
    set theme=\$prefix/themes/nene/theme.txt
    export theme
fi

menuentry "NeneOS $NENE_VERSION" --class neneos {
    linux /live/vmlinuz $CMDLINE
    initrd /live/initrd.img
}
menuentry "Install NeneOS $NENE_VERSION" --class neneos {
    linux /live/vmlinuz $CMDLINE nene.install
    initrd /live/initrd.img
}
menuentry "NeneOS $NENE_VERSION (load into RAM)" --class neneos {
    linux /live/vmlinuz $CMDLINE toram
    initrd /live/initrd.img
}
menuentry "NeneOS $NENE_VERSION (safe graphics)" --class neneos {
    linux /live/vmlinuz $CMDLINE nomodeset
    initrd /live/initrd.img
}
menuentry "NeneOS $NENE_VERSION (verbose, serial console)" --class neneos {
    linux /live/vmlinuz boot=live live-media-path=/live console=tty0 console=ttyS0,115200n8 systemd.show_status=1
    initrd /live/initrd.img
}
if [ "\$grub_platform" = "efi" ]; then
    menuentry "UEFI Firmware Settings" { fwsetup }
fi
menuentry "Reboot"   { reboot }
menuentry "Power off" { halt }
G

echo "==> grub-mkrescue (BIOS + UEFI)"
mkdir -p "$OUT_DIR"
grub-mkrescue -o "$ISO" "$STAGE" \
    --compress=xz \
    -- -volid "$NENE_ISO_LABEL"

ls -lh "$ISO"
echo "==> done: $ISO"
