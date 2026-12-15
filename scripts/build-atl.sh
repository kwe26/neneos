#!/usr/bin/env bash
# Build Android Translation Layer (ATL) and its runtime for NeneOS.
#   ATL runs an APK's Java code on ART (art_standalone) as a normal Linux
#   process, with Android's APIs implemented on GTK4: no container, no
#   Android system image, no virtualization.
# Everything is built in a throwaway Ubuntu chroot ($OUT_DIR/atl-root) with
# prefix /usr; the files the installs add are staged in $OUT_DIR/atl-stage,
# which build-rootfs.sh copies into the image.
set -euo pipefail
source "$(dirname "$0")/../config.sh"
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }

B="$OUT_DIR/atl-root"
STAGE="$OUT_DIR/atl-stage"
CH="chroot $B"
mounts=(proc sys dev dev/pts)
umount_all() {
    for ((i=${#mounts[@]}-1; i>=0; i--)); do
        mountpoint -q "$B/${mounts[$i]}" && umount -lf "$B/${mounts[$i]}" || true
    done
}
trap umount_all EXIT

if [ ! -x "$B/usr/bin/apt-get" ]; then
    echo "==> debootstrap $NENE_SUITE -> $B"
    debootstrap --arch="$NENE_ARCH" --variant=minbase --components=main,universe \
        "$NENE_SUITE" "$B" "$NENE_MIRROR"
fi
cp /etc/resolv.conf "$B/etc/resolv.conf"
echo "deb $NENE_MIRROR $NENE_SUITE main universe" > "$B/etc/apt/sources.list"
mount -t proc proc "$B/proc"; mount -t sysfs sys "$B/sys"
mount --bind /dev "$B/dev"; mount --bind /dev/pts "$B/dev/pts"

echo "==> ATL build dependencies"
DEBIAN_FRONTEND=noninteractive $CH dpkg --configure -a || true
$CH apt-get update -qq
DEBIAN_FRONTEND=noninteractive $CH apt-get install -y --no-install-recommends \
    build-essential git ca-certificates meson ninja-build pkg-config cmake autoconf automake libtool \
    default-jdk python-is-python3 zip unzip bison flex \
    libegl-dev libgl-dev libgles-dev libbsd-dev libunwind-dev libelf-dev libicu-dev libssl-dev libexpat1-dev \
    liblz4-dev liblzma-dev libcap-dev zlib1g-dev libwebp-dev valgrind \
    libasound2-dev libavcodec-dev libswscale-dev libdrm-dev libglib2.0-dev libgtk-4-dev libgudev-1.0-dev \
    libopenxr-dev libportal-dev libsqlite3-dev libwebkitgtk-6.0-dev libsecret-1-dev libspeechd-dev \
    libvulkan-dev libwayland-dev wayland-protocols libfontconfig-dev libpulse-dev libxkbcommon-dev \
    libasm-java libgetopt-java libsdl2-dev libsndfile1-dev

SRC=/src
mkdir -p "$B$SRC"
fetch() { # url dir [branch]
    [ -d "$B$SRC/$2" ] || git clone -q --depth 1 ${3:+-b "$3"} "$1" "$B$SRC/$2"
}
fetch https://github.com/wolfSSL/wolfssl.git wolfssl v5.8.2-stable
fetch https://gitlab.com/android_translation_layer/bionic_translation.git bionic_translation
fetch https://gitlab.com/android_translation_layer/art_standalone.git art_standalone
fetch https://gitlab.com/android_translation_layer/libopensles-standalone.git libopensles-standalone
fetch https://gitlab.com/android_translation_layer/android_translation_layer.git android_translation_layer

# what /usr holds before our installs: the stage is everything added after
LIST0="$B/tmp/atl-before.txt"
[ -f "$B/tmp/atl-before.done" ] || { $CH find /usr /etc -xdev \( -type f -o -type l \) | sort > "$LIST0"; touch "$B/tmp/atl-before.done"; }

J=$(nproc)
run() { $CH bash -euxc "$1"; }

echo "==> wolfSSL (with JNI)"
[ -f "$B/usr/lib/libwolfssl.so" ] || run "cd $SRC/wolfssl && ./autogen.sh && ./configure --prefix=/usr --libdir=/usr/lib \
    --enable-shared --disable-opensslall --disable-opensslextra --enable-aescbc-length-checks --enable-curve25519 \
    --enable-ed25519 --enable-ed25519-stream --enable-oldtls --enable-base64encode --enable-tlsx --enable-scrypt \
    --disable-examples --enable-crl --enable-jni --enable-sessioncerts && make -j$J && make install"

echo "==> bionic_translation"
run "cd $SRC/bionic_translation && { [ -f builddir/build.ninja ] || meson setup builddir --prefix=/usr --libdir=lib --buildtype=release; } \
    && meson compile -C builddir && meson install -C builddir"

echo "==> art_standalone (this one takes a while)"
run "cd $SRC/art_standalone && make -j$J ____PREFIX=/usr ____LIBDIR=lib && make ____PREFIX=/usr ____LIBDIR=lib install"

echo "==> libOpenSLES"
run "cd $SRC/libopensles-standalone && { [ -f builddir/build.ninja ] || meson setup builddir --prefix=/usr --libdir=lib --buildtype=release; } \
    && meson compile -C builddir && meson install -C builddir"

echo "==> android_translation_layer"
# NeneOS patches (tools/atl_patch*.py), applied to pristine files each time
git -C "$B$SRC/android_translation_layer" checkout -q -- src/main-executable/main.c \
    src/api-impl/android/os/Build.java src/api-impl/android/content/Context.java \
    src/api-impl-jni/content/android_content_Context.c src/api-impl/meson.build \
    src/api-impl/android/webkit/WebSettings.java src/api-impl/android/webkit/CookieManager.java \
    src/api-impl/android/webkit/ValueCallback.java \
    src/api-impl/android/webkit/WebView.java src/api-impl/android/webkit/WebViewClient.java src/api-impl-jni/widgets/android_webkit_WebView.c
python3 "$NENE_TOP/tools/atl_patch.py" "$B$SRC/android_translation_layer/src/main-executable/main.c"
python3 "$NENE_TOP/tools/atl_patch_gms.py" "$B$SRC/android_translation_layer"
run "cd $SRC/android_translation_layer && { [ -f builddir/build.ninja ] || meson setup builddir --prefix=/usr --libdir=lib --buildtype=release \
    -Dasm_jar_path=/usr/share/java/asm.jar -Dasm_tree_jar_path=/usr/share/java/asm-tree.jar \
    -Dgetopt_jar_path=/usr/share/java/gnu-getopt.jar; } && meson compile -C builddir && meson install -C builddir"
ldconfig -r "$B" 2>/dev/null || $CH ldconfig

echo "==> staging"
$CH find /usr /etc -xdev \( -type f -o -type l \) | sort > "$B/tmp/atl-after.txt"
# (apt packages installed after the snapshot aren't ours either)
cat "$B"/var/lib/dpkg/info/*.list | sort -u > "$B/tmp/dpkg-owned.txt"
comm -13 "$LIST0" "$B/tmp/atl-after.txt" | comm -23 - "$B/tmp/dpkg-owned.txt" \
    | grep -vE '^/etc/(sgml|xml)/|^/usr/(include|share/(doc|man|gtk-doc))/|\.(a|la|h)$|/pkgconfig/' > "$B/tmp/atl-files.txt"
rm -rf "$STAGE"; mkdir -p "$STAGE"
(cd "$B" && sed 's|^/||' tmp/atl-files.txt | tar -cf - --no-recursion -T -) | tar -xf - -C "$STAGE"
# debug info is most of the size (libart.so: 230 MB -> ~20 MB)
find "$STAGE" -type f \( -name '*.so*' -o -path '*/bin/*' \) -exec sh -c \
    'head -c4 "$1" | grep -q ELF && strip --strip-unneeded "$1"' _ {} \; 2>/dev/null || true
echo "    $(wc -l < "$B/tmp/atl-files.txt") files, $(du -sh "$STAGE" | cut -f1) -> $STAGE"

echo "==> runtime packages"
# every shared library the staged programs need that the stage doesn't ship
$CH bash -c 'cd / && sed "s|^|/|; s|^//|/|" /tmp/atl-files.txt | while read -r f; do
        [ -f "$f" ] && [ ! -L "$f" ] && head -c4 "$f" 2>/dev/null | grep -q ELF && ldd "$f" 2>/dev/null; done; true' \
    | awk '/=> \//{print $3}' | sort -u > "$B/tmp/atl-libs.txt"
grep -vxFf <(sed 's|^|/|; s|^//|/|' "$B/tmp/atl-files.txt") "$B/tmp/atl-libs.txt" > "$B/tmp/atl-ext-libs.txt" || true
$CH bash -c 'while read -r l; do dpkg -S "$(readlink -f "$l")" 2>/dev/null || dpkg -S "$l" 2>/dev/null; done < /tmp/atl-ext-libs.txt' \
    | cut -d: -f1 | sort -u > "$OUT_DIR/atl-runtime-packages.txt"
echo "    $(wc -l < "$OUT_DIR/atl-runtime-packages.txt") packages -> $OUT_DIR/atl-runtime-packages.txt"
