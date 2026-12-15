#!/usr/bin/env bash
# Debootstrap Ubuntu into rootfs/ and turn it into NeneOS.
#   - live-boot initramfs (boot=live), linux kernel, plymouth splash with nene.png
#   - unprivileged "webos" user auto-logged-in into an X11 kiosk running the Flutter shell
set -euo pipefail
source "$(dirname "$0")/../config.sh"
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
[ -x "$APP_BUNDLE/nene_shell" ] || { echo "Flutter bundle missing; run scripts/build-app.sh first" >&2; exit 1; }

CH="chroot $ROOTFS"
mounts=(proc sys dev dev/pts run)
umount_all() {
    for ((i=${#mounts[@]}-1; i>=0; i--)); do
        mountpoint -q "$ROOTFS/${mounts[$i]}" && umount -lf "$ROOTFS/${mounts[$i]}" || true
    done
}
trap umount_all EXIT

# ---------------------------------------------------------------- debootstrap
if [ ! -x "$ROOTFS/usr/bin/apt-get" ]; then
    echo "==> debootstrap $NENE_SUITE -> $ROOTFS"
    mkdir -p "$ROOTFS"
    debootstrap --arch="$NENE_ARCH" --variant=minbase \
        --components=main,universe,restricted,multiverse "$NENE_SUITE" "$ROOTFS" "$NENE_MIRROR"
fi

mount -t proc proc "$ROOTFS/proc"
mount -t sysfs sys "$ROOTFS/sys"
mount --bind /dev "$ROOTFS/dev"
mount --bind /dev/pts "$ROOTFS/dev/pts"
mount -t tmpfs tmpfs "$ROOTFS/run"
cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf" 2>/dev/null || echo "nameserver 1.1.1.1" > "$ROOTFS/etc/resolv.conf"

cat > "$ROOTFS/etc/apt/sources.list.d/ubuntu.sources" <<SRC
Types: deb
URIs: $NENE_MIRROR
Suites: $NENE_SUITE $NENE_SUITE-updates $NENE_SUITE-security
Components: main universe restricted multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
SRC
rm -f "$ROOTFS/etc/apt/sources.list"

# never start daemons inside the chroot
printf '#!/bin/sh\nexit 101\n' > "$ROOTFS/usr/sbin/policy-rc.d"; chmod +x "$ROOTFS/usr/sbin/policy-rc.d"

# ---------------------------------------------------------------- packages
PKGS=(
  # base system / boot
  systemd-sysv udev dbus kmod linux-image-generic initramfs-tools
  live-boot live-boot-initramfs-tools squashfs-tools
  plymouth plymouth-label
  ca-certificates openssl kbd iproute2 less zstd curl python3
  # display: rootless Xorg (KMS via logind), input, software GL fallback
  xserver-xorg-core xserver-xorg-input-libinput
  xserver-xorg-video-fbdev xinit x11-xserver-utils
  libgl1 libegl1 libgles2 libgl1-mesa-dri
  # Flutter (GTK3) runtime
  libgtk-3-0t64 libepoxy0 fonts-dejavu-core fontconfig
  # session services: polkit lets the active session reboot / power off
  polkitd
  # a Secret Service keyring (Android accounts through ATL, browsers) and gdbus
  gnome-keyring libglib2.0-bin
  # Linux desktop apps for NeneLinuxSystem (X11 pathway)
  x11-apps xterm mousepad hicolor-icon-theme adwaita-icon-theme libxcomposite1
  # networking: NetworkManager owns wired + Wi-Fi; firmware comes with the kernel
  network-manager wpasupplicant iw wireless-regdb rfkill pciutils usbutils
  # Flatpak + Flathub (the Store), with portals for file pickers in sandboxed apps
  flatpak xdg-desktop-portal xdg-desktop-portal-gtk xdg-utils
  # disks in Files: udisks2 mounts under /media/webos (polkit: 50-nene-disks.rules)
  udisks2 exfatprogs ntfs-3g dosfstools eject
  # installer: partitioning, copying, GRUB for UEFI + BIOS (helper: nene-installer.socket)
  debootstrap bubblewrap xauth
  rsync parted gdisk grub-efi-amd64-bin grub-pc-bin grub2-common efibootmgr
  # first-start setup: network time (timedatectl set-ntp)
  systemd-timesyncd
  # sound: PipeWire (+ PulseAudio/ALSA compatibility) in the kiosk user's
  # systemd --user session; wpctl/pactl/pw-play for volume, devices, sounds
  pipewire pipewire-pulse pipewire-alsa wireplumber pulseaudio-utils alsa-utils alsa-ucm-conf
  # mouse and touchpad settings (libinput properties)
  xinput
)

echo "==> installing packages"
export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8
$CH apt-get update
$CH apt-get -y -o Dpkg::Options::=--force-confnew upgrade
$CH apt-get install -y --no-install-recommends "${PKGS[@]}"
# Sound Open Firmware: the audio DSP of most laptops since ~2019; optional
# because the package name differs between releases
$CH apt-get install -y --no-install-recommends firmware-sof-signed \
    || echo "   (firmware-sof-signed not available: skipped)"
# Windows apps (Wine). Most Windows installers are still 32-bit, so the i386
# half (wine32) comes too; icoutils pulls icons out of .exe files for Files.
if [ "$NENE_WINE" = 1 ]; then
    echo "==> Wine"
    $CH dpkg --add-architecture i386
    $CH apt-get update
    $CH apt-get install -y --no-install-recommends wine wine64 wine32:i386 fonts-wine icoutils \
        || $CH apt-get install -y --no-install-recommends wine fonts-wine icoutils \
        || echo "   (Wine not available: Windows apps disabled)"
    # Wine asks to download Mono / Gecko on first start; NeneOS turns those off
    rm -f "$ROOTFS"/usr/share/applications/wine.desktop
fi
# PipeWire starts with every user session (sockets activate it on demand)
$CH systemctl --global enable pipewire.socket pipewire-pulse.socket wireplumber.service 2>/dev/null || true
# The legacy vmware/vesa X drivers poke the hardware directly and crash in a
# rootless X server; /opt/nene/xserver picks modesetting or fbdev instead.
$CH apt-get purge -y xserver-xorg-video-vmware xserver-xorg-video-vesa || true

# ---------------------------------------------------------------- browser
# Ubuntu's firefox package only installs the snap, and there is no snapd here:
# use Mozilla's own APT repository (pinned above the archive).
echo "==> Firefox (packages.mozilla.org)"
install -d -m 0755 "$ROOTFS/etc/apt/keyrings"
curl -fsSL https://packages.mozilla.org/apt/repo-signing-key.gpg \
    -o "$ROOTFS/etc/apt/keyrings/packages.mozilla.org.asc"
if command -v gpg >/dev/null; then
    GNUPGHOME=$(mktemp -d) gpg -q --show-keys --with-colons "$ROOTFS/etc/apt/keyrings/packages.mozilla.org.asc" \
        | grep -q 35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3 \
        || { echo "Mozilla signing key fingerprint mismatch" >&2; exit 1; }
fi
echo "deb [signed-by=/etc/apt/keyrings/packages.mozilla.org.asc] https://packages.mozilla.org/apt mozilla main" \
    > "$ROOTFS/etc/apt/sources.list.d/mozilla.list"
printf 'Package: *\nPin: origin packages.mozilla.org\nPin-Priority: 1000\n' > "$ROOTFS/etc/apt/preferences.d/mozilla"
$CH apt-get update
$CH apt-get install -y --no-install-recommends firefox

# ---------------------------------------------------------------- Android
# Waydroid: Android (LineageOS 20 / Android 13) in an LXC container on this
# kernel, with binder for IPC and the host GPU via Mesa. No virtual machine.
# The images are bundled (preinstalled-images path), so nothing is
# downloaded on the device. nene-android.service starts it on demand.
if [ "$NENE_ANDROID" = 1 ]; then
    echo "==> Android (Waydroid)"
    curl -fsSL https://repo.waydro.id/waydroid.gpg -o "$ROOTFS/etc/apt/keyrings/waydroid.gpg"
    if command -v gpg >/dev/null; then
        GNUPGHOME=$(mktemp -d) gpg -q --show-keys --with-colons "$ROOTFS/etc/apt/keyrings/waydroid.gpg" \
            | grep -q 7CE0331F71E0A238BB1002D70E406D181DCEE19C \
            || { echo "Waydroid signing key fingerprint mismatch" >&2; exit 1; }
    fi
    echo "deb [signed-by=/etc/apt/keyrings/waydroid.gpg] https://repo.waydro.id/ $NENE_SUITE main" \
        > "$ROOTFS/etc/apt/sources.list.d/waydroid.list"
    $CH apt-get update
    $CH apt-get install -y --no-install-recommends waydroid dnsmasq-base libwlroots-0.19 adb
    $CH systemctl disable waydroid-container.service   # nene-android.service starts it
    # the stock launcher entry opens Waydroid's own UI; NeneOS has Settings › Android
    rm -f "$ROOTFS/usr/share/applications/Waydroid.desktop"

    IMG_DIR="$ROOTFS/usr/share/waydroid-extra/images"
    CACHE="$OUT_DIR/cache/waydroid"
    mkdir -p "$IMG_DIR" "$CACHE"
    for part in "system/lineage/waydroid_x86_64/VANILLA" "vendor/waydroid_x86_64/MAINLINE"; do
        kind=${part%%/*}
        meta=$(curl -fsSL "https://ota.waydro.id/$part.json")
        read -r url file sha < <(python3 -c 'import json,sys; r=json.load(sys.stdin)["response"][0]; print(r["url"], r["filename"], r["id"])' <<<"$meta")
        if [ ! -f "$CACHE/$file" ] || ! echo "$sha  $CACHE/$file" | sha256sum -c --status; then
            echo "    downloading $file"
            curl -fL --retry 3 -o "$CACHE/$file.part" "$url"
            echo "$sha  $CACHE/$file.part" | sha256sum -c --status \
                || { echo "checksum mismatch: $file" >&2; exit 1; }
            mv "$CACHE/$file.part" "$CACHE/$file"
        fi
        rm -f "$IMG_DIR/$kind.img"
        python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extract(sys.argv[2]+".img", sys.argv[3])' \
            "$CACHE/$file" "$kind" "$IMG_DIR"
        echo "    $kind.img <- $file"
    done
else
    # not bundled (anymore): take Waydroid and its images out of a reused rootfs
    # (the downloads stay in out/cache/waydroid)
    if [ -e "$ROOTFS/usr/bin/waydroid" ] || [ -d "$ROOTFS/usr/share/waydroid-extra" ]; then
        echo "==> removing Waydroid"
        $CH apt-get purge -y waydroid adb libwlroots-0.19 || true
        $CH apt-get autoremove --purge -y || true
        rm -rf "$ROOTFS/usr/share/waydroid-extra" "$ROOTFS/var/lib/waydroid" \
            "$ROOTFS/etc/apt/sources.list.d/waydroid.list" "$ROOTFS/etc/apt/keyrings/waydroid.gpg" \
            "$ROOTFS/usr/local/bin/nene-droidwm"
    fi
fi

# Android Translation Layer: APKs run as normal processes (ART + Android APIs
# on GTK4). Built by scripts/build-atl.sh into out/atl-stage.
if [ "$NENE_ATL" = 1 ]; then
    echo "==> Android Translation Layer"
    [ -x "$OUT_DIR/atl-stage/usr/bin/android-translation-layer" ] \
        || { echo "ATL not built; run scripts/build-atl.sh first" >&2; exit 1; }
    $CH apt-get update
    xargs -a "$OUT_DIR/atl-runtime-packages.txt" $CH apt-get install -y --no-install-recommends
    cp -a "$OUT_DIR/atl-stage/." "$ROOTFS/"
    $CH ldconfig
fi

# ---------------------------------------------------------------- network drivers
# Proprietary/out-of-tree drivers: Broadcom wl (broadcom-sta), Realtek r8168
# and r8125. They are built with DKMS against the image's kernel, kept as
# plain modules, and the compiler + headers are removed again. The packages'
# global blacklists of the open drivers go with them; /opt/nene/drivers picks
# per device instead. (Realtek Wi-Fi chips use the in-kernel rtw88/rtw89.)
KVER=$(ls "$ROOTFS/lib/modules" | sort -V | tail -1)
echo "==> proprietary network drivers for $KVER"
DRV_PKGS=(broadcom-sta-dkms r8168-dkms r8125-dkms)
DRV_DIR="$ROOTFS/lib/modules/$KVER/updates/nene"
if $CH apt-get install -y --no-install-recommends dkms "linux-headers-$KVER" gcc make libc6-dev "${DRV_PKGS[@]}"; then
    $CH dkms autoinstall -k "$KVER" || true
fi
rm -rf "$DRV_DIR"; mkdir -p "$DRV_DIR"
find "$ROOTFS/lib/modules/$KVER/updates/dkms" -name '*.ko*' -exec cp {} "$DRV_DIR/" \; 2>/dev/null || true
$CH apt-get purge -y "${DRV_PKGS[@]}" dkms "linux-headers-$KVER" gcc make libc6-dev || true
$CH apt-get autoremove --purge -y || true
$CH depmod "$KVER"
echo "    built: $(ls "$DRV_DIR" | tr '\n' ' ')"

# ---------------------------------------------------------------- identity
echo "==> configuring system"
echo "$NENE_HOSTNAME" > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" <<H
127.0.0.1 localhost
127.0.1.1 $NENE_HOSTNAME
::1 localhost ip6-localhost ip6-loopback
H
rm -f "$ROOTFS/etc/os-release"
cat > "$ROOTFS/etc/os-release" <<O
PRETTY_NAME="NeneOS $NENE_VERSION"
NAME="NeneOS"
VERSION_ID="$NENE_VERSION"
VERSION="$NENE_VERSION"
ID=neneos
ID_LIKE="ubuntu debian"
VERSION_CODENAME=$NENE_SUITE
UBUNTU_CODENAME=$NENE_SUITE
O
echo "NeneOS $NENE_VERSION \\n \\l" > "$ROOTFS/etc/issue"
# version + build stamp: the installer compares these for updates
printf 'VERSION="%s"\nBUILD="%s"\n' "$NENE_VERSION" "$(date -u +%Y%m%d.%H%M)" > "$ROOTFS/etc/nene-release"
echo "LANG=C.UTF-8" > "$ROOTFS/etc/default/locale"
ln -sf /usr/share/zoneinfo/Etc/UTC "$ROOTFS/etc/localtime"

# ---------------------------------------------------------------- overlay + app
cp -a "$NENE_TOP/overlay/." "$ROOTFS/"
rm -rf "$ROOTFS/opt/nene/app"
cp -a "$APP_BUNDLE" "$ROOTFS/opt/nene/app"
if [ "$NENE_ANDROID" = 1 ]; then
    install -m 0755 "$NENE_TOP/droidwm/nene-droidwm" "$ROOTFS/usr/local/bin/nene-droidwm"
    rm -rf "$ROOTFS/opt/scrcpy"
else
    rm -f "$ROOTFS/opt/nene/android-up" "$ROOTFS/opt/nene/android-task-resize" "$ROOTFS/etc/systemd/system/nene-android.service" \
        "$ROOTFS/etc/polkit-1/rules.d/50-nene-android.rules"
fi
rm -rf "$ROOTFS/opt/scrcpy"
[ "$NENE_ATL" = 1 ] || rm -f "$ROOTFS"/opt/nene/atl-*
# F-Droid catalogue for the Store's Android section, so it works offline on
# first boot (the Store refreshes it in the background when it's old). The
# 75 MB index is kept in the cache for a day; a failed fetch isn't fatal.
if [ "$NENE_ATL" = 1 ]; then
    echo "==> F-Droid catalogue"
    FD="$OUT_DIR/cache/fdroid"; mkdir -p "$FD"
    if [ -z "$(find "$FD/index-v2.json" -mmin -1440 2>/dev/null)" ]; then
        curl -fL --compressed --retry 3 -o "$FD/index-v2.json.part" https://f-droid.org/repo/index-v2.json \
            && mv "$FD/index-v2.json.part" "$FD/index-v2.json" || echo "WARNING: couldn't fetch F-Droid's index"
    fi
    if [ -f "$FD/index-v2.json" ]; then
        python3 -I "$NENE_TOP/overlay/opt/nene/fdroid-catalog" "$ROOTFS/usr/share/nene/fdroid/catalog.json" "$FD/index-v2.json" \
            || echo "WARNING: F-Droid catalogue failed"
    fi
else
    rm -f "$ROOTFS/opt/nene/fdroid-catalog" "$ROOTFS/opt/nene/apk-info"
fi
# boot splash artwork: logo, wordmark, spinner frames, status lines (1x + 2x)
rm -f "$ROOTFS/usr/share/plymouth/themes/nene/"*.png
python3 "$NENE_TOP/tools/make_splash.py" "$LOGO" "$ROOTFS/usr/share/plymouth/themes/nene"
cp "$LOGO" "$ROOTFS/usr/share/pixmaps/neneos.png" 2>/dev/null || { mkdir -p "$ROOTFS/usr/share/pixmaps"; cp "$LOGO" "$ROOTFS/usr/share/pixmaps/neneos.png"; }
# Flathub remote definition (includes its signing key), for the Store
mkdir -p "$ROOTFS/usr/share/nene"
curl -fsSL https://dl.flathub.org/repo/flathub.flatpakrepo -o "$ROOTFS/usr/share/nene/flathub.flatpakrepo"
$CH flatpak remote-add --system --if-not-exists flathub /usr/share/nene/flathub.flatpakrepo
chown -R root:root "$ROOTFS/opt/nene" "$ROOTFS/usr/share/plymouth/themes/nene"
chmod -R a+rX,go-w "$ROOTFS/opt/nene"

# ---------------------------------------------------------------- users
# webos: unprivileged kiosk user. No password, no sudo, no shell login.
if ! $CH id "$NENE_USER" >/dev/null 2>&1; then
    $CH useradd --create-home --shell /usr/sbin/nologin --comment "NeneOS kiosk" "$NENE_USER"
fi
$CH usermod -G video,render,input,audio "$NENE_USER"
$CH passwd -l "$NENE_USER" >/dev/null
chmod 750 "$ROOTFS/home/$NENE_USER"
if [ -n "$NENE_ROOT_PASSWORD" ]; then
    echo "root:$NENE_ROOT_PASSWORD" | $CH chpasswd
else
    $CH passwd -l root >/dev/null
fi

# ---------------------------------------------------------------- no way up
# Nobody but root gets root: the kiosk already runs with NoNewPrivileges, an
# empty capability set and RestrictSUIDSGID (so setuid programs can't raise
# anything it starts). Below that, for anything that isn't the kiosk:
#  - the setuid tools that switch users are root-only (dpkg keeps this
#    through package upgrades), so webos can't even run them;
#  - sudo, where installed, refuses webos outright;
#  - su is limited to root (pam_wheel, group root);
#  - polkit refuses webos everything that runs or changes services and
#    disks beyond what NeneOS itself uses (99-nene-deny.rules).
# The sanctioned way to a root shell is Settings › Advanced › Advanced
# Terminal: an enrolled administrator's password, twice, a backup, and a
# recorded session on its own start.
for b in /usr/bin/su /bin/su /usr/bin/sudo /usr/bin/sudoedit /usr/bin/pkexec /usr/bin/newgrp /usr/bin/sg \
         /usr/bin/chsh /usr/bin/chfn /usr/bin/gpasswd /usr/bin/passwd; do
    [ -e "$ROOTFS$b" ] && [ ! -L "$ROOTFS$b" ] || continue
    $CH dpkg-statoverride --list "$b" >/dev/null 2>&1 && $CH dpkg-statoverride --remove "$b" >/dev/null
    $CH dpkg-statoverride --update --add root root 4750 "$b"
done
if [ -d "$ROOTFS/etc/sudoers.d" ]; then
    printf '# NeneOS: the kiosk user never gets sudo (see Advanced Terminal)\n%s ALL=(ALL:ALL) !ALL\n' "$NENE_USER" \
        > "$ROOTFS/etc/sudoers.d/00-nene-no-sudo"
    chmod 0440 "$ROOTFS/etc/sudoers.d/00-nene-no-sudo"
fi
if [ -f "$ROOTFS/etc/pam.d/su" ] && ! grep -q "nene: root only" "$ROOTFS/etc/pam.d/su"; then
    sed -i '0,/^auth/s//# nene: root only\nauth       required   pam_wheel.so use_uid group=root\n&/' "$ROOTFS/etc/pam.d/su"
fi

# ---------------------------------------------------------------- services
$CH systemctl set-default graphical.target
$CH systemctl enable nene-kiosk.service nene-rootterm.service nene-boot-mode.service nene-admin.socket nene-devcon.socket
$CH systemctl enable NetworkManager.service nene-drivers.service nene-update.service nene-installer.socket
$CH systemctl mask getty@tty1.service
# no gettys on other VTs either (logind NAutoVTs=0)

# ---------------------------------------------------------------- splash + initramfs
$CH update-alternatives --install /usr/share/plymouth/themes/default.plymouth default.plymouth \
    /usr/share/plymouth/themes/nene/nene.plymouth 200
$CH update-alternatives --set default.plymouth /usr/share/plymouth/themes/nene/nene.plymouth
mkdir -p "$ROOTFS/etc/plymouth"
printf '[Daemon]\nTheme=nene\nShowDelay=0\n' > "$ROOTFS/etc/plymouth/plymouthd.conf"
echo "FRAMEBUFFER=y" > "$ROOTFS/etc/initramfs-tools/conf.d/splash"
echo "COMPRESS=zstd" > "$ROOTFS/etc/initramfs-tools/conf.d/compress"
$CH update-initramfs -u -k all

# ---------------------------------------------------------------- cleanup
$CH apt-get clean
rm -rf "$ROOTFS"/var/lib/apt/lists/* "$ROOTFS"/tmp/* "$ROOTFS"/var/tmp/*
rm -f "$ROOTFS/usr/sbin/policy-rc.d" "$ROOTFS/etc/machine-id" "$ROOTFS/var/lib/dbus/machine-id"
: > "$ROOTFS/etc/machine-id"
echo "nameserver 1.1.1.1" > "$ROOTFS/etc/resolv.conf"

echo "==> rootfs ready: $ROOTFS"
