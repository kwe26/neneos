# NeneOS

A minimal Ubuntu-based (debootstrap) live OS that boots straight into a
Flutter desktop shell, running as an unprivileged `webos` user on X11.
The shell is a complete desktop: user accounts with a Guest auto-login, a
window manager with Windows 11-style snapping, a taskbar and launcher, and
built-in Settings, Files, Terminal and Calculator apps. Ordinary Linux (X11)
programs, Firefox (preinstalled) and Flatpak apps from the Flathub **Store**
run inside it through **NeneLinuxSystem**, and so do **Android apps**, which
run natively in a container with no virtual machine (Waydroid, the same
approach as ChromeOS's ARC++). NetworkManager handles wired and
Wi-Fi networks, including Broadcom and Realtek chips that need proprietary
drivers.

```
assets/nene.png          logo: GRUB background, Plymouth boot splash, app
app/                     the NeneOS shell (Flutter, Linux/GTK)
  lib/core/              OS state: accounts, prefs, app registry, system info
  lib/wm/                window manager + window frames (drag, resize, snap)
  lib/shell/             desktop, taskbar, launcher, quick settings, lock/login
  lib/apps/              Settings, Files, Store, Terminal, Calculator, ...
  lib/core/network.dart  NetworkManager front-end (nmcli)
  lib/x11/bridge.dart    Dart side of the X11 pathway
  linux/runner/nene_x11.cc  native X11 window manager (NeneLinuxSystem)
  lib/core/android.dart  Android service (Waydroid control, apps, APK installs)
droidwm/nene-droidwm.c   Wayland->X11 window bridge for Android apps (wlroots)
tools/gen_wallpapers.py  regenerates app/assets/wallpapers/
overlay/                 files copied verbatim into the rootfs
  etc/systemd/system/nene-kiosk.service   autologin + X11 kiosk, sandboxed
  etc/pam.d/nene-kiosk                    PAM stack for the autologin session
  opt/nene/session                        xinit client: runs/restarts the shell
  opt/nene/xserver                        picks the X config for the GPU (see below)
  opt/nene/display                        picks the screen mode (VM cap / saved mode)
  opt/nene/drivers                        picks proprietary network drivers per device
  opt/nene/android-up                     initialises and starts the Android container
  etc/NetworkManager/, etc/polkit-1/      NetworkManager setup; webos may manage networks
  etc/nene/session.conf                   VM resolution cap, OpenGL mode
  usr/share/applications/                 extra Linux app entries (xeyes, ...)
  usr/share/plymouth/themes/nene/         boot splash
config.sh                settings (suite, user, version, root password)
scripts/build-app.sh     flutter build linux --release
scripts/build-atl.sh     Android Translation Layer + ART, built in a separate chroot -> out/atl-stage/
scripts/build-rootfs.sh  debootstrap -> rootfs/, packages, user, services, initramfs
scripts/build-iso.sh     rootfs/ -> squashfs -> hybrid ISO (GRUB BIOS + UEFI)
scripts/test-iso.sh      boot the ISO in QEMU (efi | bios)
build.sh                 all of the above
```

## Build

```bash
scripts/build-app.sh          # needs the Flutter SDK
sudo scripts/build-atl.sh     # Android Translation Layer (once; ~20 min, needs debootstrap + network)
sudo scripts/build-rootfs.sh  # needs debootstrap + network
sudo scripts/build-iso.sh     # needs grub-pc-bin grub-efi-amd64-bin xorriso mtools squashfs-tools python3-pil
scripts/test-iso.sh efi       # or: bios
```

Output: `out/neneos-<version>-amd64.iso`. It is hybrid: burn it to a DVD or
`dd` it to a USB stick; boots on legacy BIOS and on UEFI (no Secure Boot).

Options (env vars, see `config.sh`): `NENE_SUITE=resolute`,
`NENE_ROOT_PASSWORD=...` (root is locked by default), `NENE_VERSION`.
linux-firmware is always included (the Ubuntu kernel package depends on it).

## How the kiosk works

* Boot: GRUB (themed with the logo) -> kernel + live-boot initramfs ->
  Plymouth splash (`nene` theme) -> `graphical.target`.
* `nene-kiosk.service` opens a PAM/logind session for `webos` on tty1 and
  runs `xinit /opt/nene/session -- Xorg :0 vt1`. Xorg runs rootless (no
  setuid wrapper installed) using KMS through logind.
* `/opt/nene/session` runs `/opt/nene/app/nene_shell` in a restart loop. The
  app sizes itself to the monitor (no window manager is needed).

### What `webos` can and can't do

* no password (locked), shell `/usr/sbin/nologin`, no sudo (not installed),
  groups: `video render input audio` only
* the service runs with `NoNewPrivileges`, an empty capability bounding set,
  `ProtectSystem=strict` (read-only OS, only `/home/webos` writable),
  private `/tmp`, kernel tunables/modules/logs protected, no SUID/SGID.
  User namespaces are allowed, because Flatpak's bubblewrap and Firefox's
  content sandbox are built from them. Processes only gain capabilities
  inside those namespaces, never on the host.
* polkit lets `webos` manage NetworkManager (scan, join Wi-Fi, radios), mount
  and eject disks, set the time zone and PC name, start/stop the Android
  container and power off/reboot. `99-nene-deny.rules` then refuses it
  pkexec, service and unit-file management, `run0`, disk formatting,
  partitioning and loop devices, accounts and packages.
* the user-switching setuid tools (`su`, `sudo`, `pkexec`, `newgrp`, `sg`,
  `chsh`, `chfn`, `gpasswd`, `passwd`) are mode 4750 root:root through
  `dpkg-statoverride`, so the overrides survive upgrades and `webos` can't
  even run them. If sudo is installed, `/etc/sudoers.d/00-nene-no-sudo`
  denies `webos`, and `su` is limited to root by pam_wheel. In the Terminal,
  typing `sudo`/`su`/`pkexec` explains where root is instead (Dev Containers,
  or Advanced Terminal for administrators).
* the root helpers on `webos`-group sockets don't trust the kiosk:
  * `nene-admin` enrolls a new administrator only when an enrolled one
    approved them with their own password (see Advanced Terminal).
  * `nene-installer` updates an installed system from an ISO file only with
    an enrolled administrator's password; installing and restoring only run
    from the live USB or Recovery.
  * `nene-devcon` shares only folders the caller owns under `/home/webos`,
    pinned with `O_NOFOLLOW` against symlink swaps and bound `nosuid,nodev`.
    Its mounts live in a root-only directory.
* no gettys on other VTs, VT switching and Ctrl+Alt+Backspace disabled in X
* the live system is a squashfs with a tmpfs overlay, so every boot is clean

To debug, build with `NENE_ROOT_PASSWORD=...` and use the
"verbose, serial console" GRUB entry (serial login on ttyS0).

## Graphics, resolution and virtual machines

* `/opt/nene/xserver` looks at the GPU the kernel brought up.
  * VMware, VirtualBox and Hyper-V GPUs, and the firmware framebuffer
    (safe graphics): X uses modesetting with acceleration and page flipping
    off, i.e. plain software drawing (`/etc/X11/nene-x-software.conf`).
  * Real GPUs and virtio-gpu: modesetting as usual.
  * No DRM device: fbdev.
* On VMware, VirtualBox and Hyper-V the shell also uses software OpenGL
  (llvmpipe). Their virtual 3D drivers make Flutter flicker. If the shell
  keeps crashing right after start, the session switches to software GL by
  itself and backs off.
* If X can't start at all (5 failures in a minute), the screen stops
  flashing and tty1 shows what to do: boot **NeneOS (safe graphics)**
  (`nomodeset`), which works on almost any machine.
* Resolution: in a VM the session picks the largest mode up to 1280x800
  (`NENE_VM_MAX_RES` in `/etc/nene/session.conf`); real hardware keeps its
  native mode. A resolution chosen in Settings › System › Display is
  remembered (`~webos/.config/nene/display`). Settings › Display › Scale sets
  the UI size; automatic is 100% up to 1440p and 150–200% on larger screens.
* GRUB runs at 1280x800 (falling back to 1366x768, 1280x720, 1024x768, auto).
  Its background is scaled to the screen height with the aspect kept, so
  the round logo stays round and proportional at any resolution.
* Logs: `~webos/.cache/nene/session.log`, `~webos/.local/share/xorg/Xorg.0.log`.

## The desktop

* **Users.** The shell signs in to *Guest* at boot. Settings › Accounts
  adds accounts (the first one becomes administrator). Each account has a
  password (optional), avatar colour, its own settings and its own home under
  `~webos/users/<name>`. Guest data is erased on sign-out. Lock with Super+L
  or Ctrl+Alt+L; the lock screen also switches users. These are NeneOS
  accounts inside the shell, not Unix users: every program still runs as
  the sandboxed `webos`.
* **Desktop icons.** The desktop is the account's `~/Desktop` folder. Apps
  on it are `.desktop` entries: NeneOS's own apps carry `X-Nene-App=<id>`,
  and Linux or Wine shortcuts are ordinary entries. Any other file or folder
  put there shows too. Icons sit on a grid: drag them (several at once after
  a rubber-band or Ctrl+click selection), and their places are kept in
  `~/.config/nene/desktop-layout`. Right-click an icon to Open, Open with,
  Show in Files, Cut/Copy, Rename (a shortcut's label is its `Name=`), or
  remove it (to the Trash). Right-click the desktop for New folder, New text
  document, New app shortcut, Paste, Arrange by name/type, Refresh, Open in
  Files/Terminal, and Display/Personalize. The launcher's right-click menu
  has "Add to desktop". A new account starts with a clean desktop. On the
  live USB (and in Recovery) it holds "Install NeneOS", which is removed on
  an installed system.
* **Wallpaper.** Settings › Personalization has six built-in wallpapers
  and *Browse…* for your own picture (PNG, JPEG, WebP, GIF or BMP, up to
  64 MB). Right-clicking a picture in Files or on the desktop, or the
  wallpaper button in the image viewer, does the same. The picture is copied
  to `~webos/.local/share/nene/wallpapers/<account id>-<time>.<ext>`, so
  moving or deleting the original doesn't matter, and the sign-in screen
  shows it blurred. Fit: Fill, Fit, Stretch, Centre or Tile. Choosing a
  built-in wallpaper or removing the account deletes the copy.
* **Task Manager** (Ctrl+Shift+Esc, or from the launcher) has three tabs:
  * Apps: open windows, with Switch to / End task, and Force close for
    Linux apps.
  * Processes: every process from `/proc`, sortable by name, PID, user, CPU
    or memory, with a filter. End process / Kill work for your own programs
    only. System ones are locked, and so is NeneOS itself.
  * Performance: live CPU (per core) and memory graphs, swap, threads and
    uptime.
* **Windows.** Drag a title bar; drag it to a screen edge to snap to a half,
  or to a corner for a quarter (top edge maximises). Hovering the maximise
  button opens snap layouts. After a snap, Snap Assist offers the other
  windows for the free space. Super+←/→/↑/↓ snap from the keyboard.
* **Taskbar & launcher.** Click the Nene orb, tap Super, or press
  Super+Space / Ctrl+Alt+Space for the launcher (search, apps, Linux apps,
  recent, shortcuts, user and power menus). The tray opens Quick Settings
  (dark mode, night light, focus, Linux apps, brightness, volume,
  notifications). The strip at the far right shows the desktop.
* **Files.** A tabbed file manager. Ctrl+T / Ctrl+W open and close tabs,
  and each tab keeps its own history (Alt+←/→/↑). It has a sidebar with
  places, bookmarks (Ctrl+D) and devices, and a breadcrumb that turns into
  an editable path (Ctrl+L, `~` works). Other features:
  * list and grid views with picture thumbnails (Ctrl+1 / Ctrl+2), sorting,
    and hidden files (Ctrl+H);
  * a filter, or a recursive search of subfolders;
  * multi-select with Ctrl/Shift, cut/copy/paste, and drag-and-drop onto
    folders, tabs, breadcrumbs or sidebar places (hold Ctrl to copy);
  * rename (F2), duplicate, compress to `.tar.gz` and extract archives;
  * a freedesktop-compatible Trash with restore, and permanent delete
    (Shift+Del);
  * Properties: size, dates, owner and editable permissions;
  * "Open in Terminal".
  * **Disks:** the Devices list shows internal partitions, USB sticks, SD
    cards, external drives and CDs as they come and go (`lsblk`, polled
    while Files is open). The system disk, the live boot medium, swap and
    EFI/recovery partitions are left out. Click one to mount and open it
    (udisks2, at `/run/media/webos/<label>`; no password, polkit rule
    `50-nene-disks.rules` allows mount and eject only, not formatting).
    The eject button (or right-click › Eject) unmounts it and powers off
    an external drive so it can be unplugged; tabs showing it go back to
    Home. ext4, FAT, exFAT and NTFS are supported.

  **Open with…** lists the NeneOS apps and, when Linux apps are on, every
  Linux app whose `.desktop` `MimeType=` matches. Tick "Always use" to make
  it the default for that extension.
* **Text Editor and Image Viewer.** These open files from Files. The editor
  has save (Ctrl+S), save as, find (Ctrl+F / F3), word wrap, zoom
  (Ctrl+= / Ctrl+-), and a • for unsaved changes in the title. The viewer
  zooms, pans and rotates (R), and steps through the folder with ←/→.
* **Settings.** System, Multitasking, Devices, Personalization, Accounts,
  Apps, Time & language, Accessibility, Network, Privacy & security,
  Advanced and About, with search. Settings that apply to everyone need
  administrator approval.

### NeneLinuxSystem (Linux desktop apps)

Settings › Advanced › **Enable Linux Desktop Apps** opens the
NeneLinuxSystem app and sets up the X11 pathway:

1. a second Xlib connection to the shell's own X display;
2. a native window manager in the runner (`nene_x11.cc`), which takes
   `SubstructureRedirect` on the root window;
3. EWMH/ICCCM support (`_NET_WM_NAME`, `_NET_WM_ICON`, `WM_DELETE_WINDOW`, ...);
4. a scan of the `.desktop` files, so Linux apps show in the launcher.

Each X11 client that maps gets a NeneOS frame (title, its own icon, an X11
badge). It shows in the taskbar like any app and can be snapped, minimised
and closed. The X window is kept glued to its frame's client area. When
NeneOS UI is drawn over it (the launcher, a menu, another window), it is
parked off-screen and its last frame is shown instead. While you move or
resize an X11 window, its client is parked too and the frame shows the
app's icon. The client is placed once, when you let go, so it never lags
behind the frame. When two Linux windows overlap, only the one in front
stays live. The one behind shows a snapshot, which is taken through the
Composite extension so the hidden part of it is correct. The image
includes Firefox, xterm, mousepad and x11-apps (xeyes, xclock, xcalc).
Launching any Linux app (the Web Browser tile, a Store app, Open with)
starts NeneLinuxSystem automatically if it is off.

Linux apps also wear the NeneOS look. Whenever the accent colour or
dark/light mode changes, the shell writes these into the account's home:

- a **Nene** GTK 3 theme (`~/.local/share/themes/Nene`): Adwaita (light or
  dark) underneath, with NeneOS's surfaces, accent (selection, switches,
  checks, default buttons, sliders), corners and scrollbars on top;
- `~/.config/gtk-3.0/settings.ini`, with dark mode preferred when NeneOS is dark;
- `~/.config/gtk-4.0/gtk.css`, the libadwaita colour overrides (accent,
  window, view, header bar, popover, dialog);
- the Windows colour scheme for Wine (see below).

Apps also get `GTK_THEME=Nene[:dark]` when they start. An app that is
already open picks up a change the next time it starts.

### Windows apps (Wine)

Settings › **Windows apps** turns on Windows programs. Because Wine's
windows are X11 windows, the switch stays greyed out until Linux desktop
apps are on, and turning Linux apps off turns Windows apps off too.

- **Files**: `.exe`, `.msi`, `.bat` and `.lnk` files show as "Windows
  program/installer/script/shortcut" with the program's own icon (pulled out
  of the .exe with icoutils and cached in `~/.cache/nene/exe-icons`).
  Opening one runs it with Wine, in its own folder. With Windows apps off,
  NeneOS says so and opens the Settings page.
- **Prefix**: each account has its own C: drive (`~/.wine`). It is created
  the first time (about half a minute). The Mono and Gecko download prompts
  are turned off.
- **Launcher**: programs that installers add to the Start menu show up
  in the launcher, with their icons. They are listed only while Windows
  apps are on.
- **Look**: Windows programs take NeneOS's mode, accent and display scale
  (the registry's `Control Panel\Colors`, DPI and font smoothing, with the
  classic theme). The colours are re-imported before a program starts
  whenever they changed. You can turn this off ("Match the NeneOS look").
- Also on the page: open the C: drive, Uninstall a program, Task manager,
  the reported Windows version, Wine settings (winecfg), and "Remove all
  Windows programs" (deletes the account's prefix).

The image ships `wine`, `wine64` and `wine32:i386` (most installers are
32-bit), so the kiosk service allows `x86` system calls as well as native
ones. Build without Wine with `NENE_WINE=0`.

## Store (Flatpak + Flathub)

The **Store** app browses Flathub through its public API
(`https://flathub.org/api/v2`): Discover (popular, trending, new & updated),
ten categories and search. App pages show screenshots, version and release
notes, download and installed size, license and the verified-developer badge.
It installs, updates and removes apps with `flatpak --user` (no root, no
polkit), one transaction at a time, with progress and cancel. The Installed
and Updates pages manage what is there. Installed apps appear in the
launcher with their icons and open like any Linux app.

* Flathub is configured at build time (system remote) and for the kiosk user
  at session start. The remote file is `/usr/share/nene/flathub.flatpakrepo`.
* There is one Flatpak installation (`~webos/.local/share/flatpak`) shared by
  every NeneOS account. Each account's app data stays in its own home
  (`~/.var/app`).
* On the live image, installs live in the RAM overlay and are gone after a
  reboot unless the system boots with live-boot persistence.

### Android apps from F-Droid

The Store has an **Android apps** section backed by F-Droid
(<https://f-droid.org>), the catalogue of free and open-source Android apps:

* `/opt/nene/fdroid-catalog OUT.json [index-v2.json]` reads F-Droid's
  repository index (`https://f-droid.org/repo/index-v2.json`, about 77 MB,
  25 MB gzipped) and keeps the apps whose newest stable build can run here:
  no native code, or x86-64 native code (about 4,600 of 5,100). It writes a
  compact catalogue (about 7 MB): name, summary, description, icon URL,
  categories, version, license, APK URL, size, SHA-256 and anti-features.
* `build-rootfs.sh` bakes one into the image
  (`/usr/share/nene/fdroid/catalog.json`), from an index cached for a day in
  `out/cache/fdroid/`, so the section works offline on first boot. When the
  catalogue is three days old the Store rebuilds it in the background into
  `~webos/.cache/nene/fdroid-catalog.json` (parsing the index takes about
  600 MB of RAM for a second); the refresh button does it on demand.
* Install downloads the APK from F-Droid, checks it against the index's
  SHA-256 and installs it with ATL (progress in the Store's bottom bar).
  App pages show F-Droid's anti-feature warnings (ads, tracking, non-free
  network services, …) and link to the app's website and F-Droid page.
* Search in the Store searches the section you are in (Flathub or Android).

## Android apps

Android apps run through **Android Translation Layer** (ATL,
<https://gitlab.com/android_translation_layer/android_translation_layer>):
each APK is an ordinary Linux process. There is no virtual machine, no
container and no Android system image:

* **Code:** the app's Java/Kotlin code runs on ART (`art_standalone`,
  Android's own runtime, built for Linux). Native libraries (x86-64) are
  loaded with `bionic_translation`, which maps Android's libc onto glibc.
  ARM-only apps are not supported.
* **Android APIs:** ATL implements Android's framework classes on top of
  GTK4, with media through FFmpeg, WebView through WebKitGTK, libportal,
  ALSA/PulseAudio, OpenSL ES, Vulkan/EGL. Views are drawn by GTK, so an app
  is a normal X11 window under NeneLinuxSystem: it cascades, snaps,
  maximizes and resizes like any app.
* **Coverage:** ATL implements part of Android. Many simple apps and games
  work; apps that need framework pieces ATL hasn't implemented yet don't
  (they usually close at start; see the app's log).
* **Google Play services:** when an app asks for `com.google.android.gms`,
  ATL loads it into the app's process. Without it, ATL answers with a small
  built-in stand-in (enough for apps that only check that Play services
  exist). **Settings › Android › Google Play services › Install microG**
  installs [microG](https://microg.org) instead (GmsCore and Companion,
  ~110 MB): Google account sign-in, push messaging (where the app's server
  supports it), SafetyNet-free APIs, location and maps where microG
  implements them, and Play Store licensing checks. ATL gives microG
  Google's signatures, so no signature-spoofing patch is needed. Real Google
  Play services and the Play Store can't run here, and Play Integrity
  checks fail.
  `/opt/nene/microg install|remove|status` does the work as the kiosk user.
  It reads microG's F-Droid repository index, checks `index-v1.jar`
  against the repository's pinned signing key (openssl), and downloads each
  APK from microG's GitHub release (much faster than microg.org; microg.org
  is the fallback), accepting it only if it matches the SHA-256 in the
  signed index. It then installs the APKs with
  `atl-install`, unpacks GmsCore's x86-64 libraries to `<data dir>/<pkg>_/lib`
  (where ATL loads a second app's native code from), shows only
  "microG Settings" in Start, and caches the APKs in `~/.cache/nene/microg`.
* **Making microG work under ATL** (`tools/atl_patch_gms.py`, applied by
  `build-atl.sh`, and the NeneOS scripts):
  * *Accounts:* ATL keeps Android accounts in the Secret Service keyring, so
    the session runs `gnome-keyring-daemon` (secrets only). The kiosk user
    has no login password, so the keyring is unlocked with an empty one.
  * *API level:* ATL reports an app's `minSdk` as its Android version (19
    for microG), and microG's HTTP library (OkHttp) refuses to run below 21.
    The patch adds a floor (`-Datl.sdk_int_min`), and `atl-run` sets it to 21
    for every app while microG is installed, because microG's code also runs
    inside the apps that use it.
  * *Sign-in:* microG's Google sign-in is Google's web page in a WebView. The
    patch makes ATL's WebView good enough for it: `addJavascriptInterface()`
    (Google's page calls microG's `mm` object synchronously: a sync
    XMLHttpRequest to an `atl-bridge:` URI scheme answered from Java),
    `javascript:` URLs and `evaluateJavascript()`, `setUserAgentString()`
    (microG's "MinuteMaid" marker), `getUrl()`, and a `CookieManager` backed
    by WebKit's cookies (microG reads Google's `oauth_token` cookie). WebView
    is switched on (`ATL_UGLY_ENABLE_WEBVIEW`) for microG only. The patch also
    fills in the parts of the WebView API microG's sign-in screen calls
    (`WebSettings` setters such as `setNeedInitialFocus()`, back/reload,
    Android's `WebViewClient` callbacks, `WebResourceError`): a missing method
    stops the whole app. WebKit runs pages in a bubblewrap sandbox, which is
    why the kiosk unit leaves out `ProtectKernelTunables`, `ProtectKernelLogs`
    and `ProtectHostname` (see the comment in `nene-kiosk.service`).
  * *Cloud Messaging:* `sendOrderedBroadcast()` works, and a broadcast aimed
    at another app goes to that app's `sendBroadcast` D-Bus action. Every app
    owns the D-Bus name of its package (`--gapplication-app-id`) and has a
    D-Bus service file (`~/.local/share/dbus-1/services/<package>.service`)
    that runs `atl-run --background <package>`, so a push can start it. With
    `--background` (`NENE_ATL_HIDDEN=1`) the app starts without a window;
    opening it later shows that instance instead of starting a second one.
    At login the shell runs `/opt/nene/microg start`: microG starts in the
    background and gets Android's boot broadcast, on which it connects to
    Google's push service (once Cloud Messaging is switched on in microG
    Settings). Closing microG's window only hides it
    (`NENE_ATL_KEEP_RUNNING=1`), so push keeps working; Remove stops it.
* **Cost:** an app starts in seconds and uses only its own memory; nothing
  runs when no Android app is open (except microG in the background, once
  installed).

How it is wired:

* `scripts/build-atl.sh` builds wolfSSL (with JNI), `bionic_translation`,
  `art_standalone`, `libopensles-standalone` and ATL in a throwaway Ubuntu
  chroot (`out/atl-root`, prefix `/usr`), stages what they install in
  `out/atl-stage/`, and lists the runtime packages they need
  (`out/atl-runtime-packages.txt`). `build-rootfs.sh` installs those and
  copies the stage into the image.
* NeneOS patches ATL a little (`tools/atl_patch.py`):
  `--install-internal` also writes the app's label and icon next to the
  installed APK, the window title is the app's label, and SIGUSR1, Alt+Left
  or the mouse's back button press Android's Back.
* `/opt/nene/atl-install <apk>` installs an app: the APK goes to
  `~/.local/share/android_translation_layer/_installed_apks_/<package>.apk`
  and a launcher entry `atl.<package>.desktop` is written, so the app is in
  Start, search and the taskbar with its icon.
* `/opt/nene/atl-run <package>` starts it, with ATL's own title bar off and
  WM_CLASS `atl.<package>`: the window gets the app's icon, title and an
  "Android" badge. The NeneOS caption has a ← button for Android's Back.
  Its output goes to `<data dir>/_run/<package>.log`. Apps and their data
  are shared by all NeneOS accounts (`~webos/.local/share/android_translation_layer`).
* An app's data is in
  `~/.local/share/android_translation_layer/<package>.apk_/` (also its
  "external storage"). `/opt/nene/atl-uninstall` removes the app and it.
* **Store › Android apps** is F-Droid's catalogue (see below): browse by
  category, search, read an app's page and install it in one click.
* **Opening an `.apk`** (Files, or a download) shows the installer window:
  the app's name, package, version, size and requested permissions, read
  from the APK by `/opt/nene/apk-info` (its binary manifest). It warns about
  ARM-only APKs, split APKs and apps that are already installed (Install
  becomes Reinstall, data kept), then installs and offers Open.
* **Settings › Android** lists the installed apps (open, view log, clear
  data, uninstall), installs an APK from a path, and installs, updates or
  removes microG.
* Build without it with `NENE_ATL=0`.

### Waydroid (optional, not bundled)

The earlier full-Android option is still in the tree: LineageOS 20 in a
Waydroid container, with `nene-droidwm` giving each Android task its own
window. Build with `NENE_WAYDROID=1` to include it (about 1 GB, images
cached in `out/cache/waydroid/`); its Settings page (`waydroid`) is kept but
hidden from the list. By default the build leaves it out and removes it from
a reused rootfs; the cached downloads stay.

## Dev Containers

**Dev Containers** (app, and the `devcon` command) are Ubuntu systems
with their own apt, each on its own virtual disk. They are made for
installing toolchains and packages without touching NeneOS.

```bash
devcon create web --size 32 --release noble   # downloads Ubuntu (debootstrap)
cd ~/Documents/project && devcon enter web    # root shell in web, in this folder
devcon run web -- make test                   # one command
devcon list | devcon stop web | devcon delete web
```

- **Disk.** Each container is a sparse ext4 image,
  `/var/lib/nene/devcon/<name>.img`, which grows up to the chosen size.
- **Root inside only.** Containers run with bubblewrap in a user namespace.
  Container root is host uid 524288 (the 65536 ids from there), with no
  powers on NeneOS. An id-mapped mount turns those ids back into the plain
  0…65535 stored on the disk. apt, dpkg and `_apt` work normally inside.
  Each session has its own PID, IPC and UTS (host name) namespaces.
- **Shared folder.** The folder `devcon` runs in is shared at the same path,
  through an id-mapped bind. Its owner appears as the container's root, so
  root can work on the files and they stay yours on NeneOS. Only folders
  in your NeneOS home can be shared. Nothing else of the host is visible.
- **Network and X11.** Containers share the network, so apt works. They
  share the NeneOS X display through its abstract socket, with a host-wildcard
  copy of the X cookie: GUI programs open as NeneOS windows (Linux apps must
  be on).
- **Root service.** The privileged side is `/opt/nene/nene-devcon`, behind
  `nene-devcon.socket` (group `webos`). It creates the disk and runs
  debootstrap, mounts and enters containers, and relays a pty to the
  client, with window resizes. Log: `/var/log/nene-devcon.log`.
- **Live USB.** On the live system the disks live in RAM and are gone at
  shutdown; the app says so.

## Advanced Terminal

Settings › Advanced › **Advanced Terminal** is the one sanctioned way to a
root shell. Only administrators get it; standard users and Guest see it
greyed out.

1. A UAC-style prompt (dimmed screen, administrator band) explains what
   happens and asks for the password, then for the password a second time.
2. The root side checks it. `nene-admin` keeps its own root-only scrypt
   record of administrator passwords (`/var/lib/nene/admin-auth.json`),
   because the kiosk's account file is writable by the kiosk. The first
   administrator (made in setup) is enrolled right away. Later ones are
   enrolled only if an enrolled administrator approved them with their own
   password: making someone an administrator in Settings › Accounts does
   this, and they're enrolled at their next sign-in. Writing an
   "administrator" into the account file therefore gets nobody root. A
   password change needs the old one. Five wrong tries lock it for 10
   minutes. Removing or demoting an administrator takes them out of the
   record.
3. A **system backup** is taken: a zstd squashfs of `/` without `/home`,
   container disks, the recovery image, swap and caches, in
   `/var/backups/nene/` (the last two are kept), with progress shown. If the
   estimate doesn't fit in the free space, the prompt warns and offers to
   continue without a backup.
4. NeneOS restarts once into **Advanced Terminal**, a plain Flutter screen
   with no desktop. It shows a full-screen root terminal and, at the bottom,
   who opened it, a "Recorded" mark, the clock and a power button
   (Restart to the desktop / Shut down).
   `nene-boot-mode.service` consumes the one-time request, so the next start
   is normal even after a power cut.
5. **Recording**: every shell runs under `script -B -T`, which records input,
   output and timing to `/var/log/nene/root-terminal/<time>-<user>.{log,timing}`
   (replay with `scriptreplay`). Requests, refusals, sessions and power
   actions go to `audit.log` there. Root can of course delete these; they are
   an audit trail, not tamper-proof.

Recovery has **Restore a system backup**, which puts the system files back
from one of these backups and keeps `/home`, containers and logs
(`nene-installer restore-backup`).

## Installing, updating and recovery

The live image installs itself. **Install NeneOS** is on the live desktop
(and in Settings › System); the boot menu's "Install NeneOS" entry opens it
straight away. The app (`lib/apps/installer/`) is a front end for
`/opt/nene/nene-installer`, a root helper behind
`/run/nene-installer.sock` (`nene-installer.socket`, socket-activated, one
request per connection; only the kiosk user's group may connect). The kiosk
session itself stays sandboxed without setuid or new privileges, so there's
no sudo/pkexec. The helper refuses to touch disks unless NeneOS was started
from a live USB/DVD or from NeneOS Recovery. Progress and errors go to the app;
the full log is `/var/log/nene-installer.log`.

**Install** (wizard: disk → partitions → options → review):

* Disks show their partitions to scale (Windows, Linux, EFI, free space).
  The disk NeneOS is running from can't be chosen.
* *Erase disk*: a new GPT table with BIOS boot (1 MB), EFI system
  (512 MB), `NENE-RECOVERY` and `NENE-ROOT` (ext4, the rest). GRUB is
  installed for UEFI (with the removable fallback path) and BIOS, so the
  disk starts on either kind of PC.
* *Install alongside* (GPT disks): uses the largest unpartitioned area;
  an existing EFI partition is reused and nothing else is touched. The boot
  menu lists Windows when its boot manager is on the EFI partition.
* *Replace a partition*: formats one partition for NeneOS; the recovery
  image is kept inside it (`/nene-recovery`).
* *Advanced: manage partitions yourself* (also "Advanced partitioning…"
  on the disk page, for layouts that span disks): every disk's partitions
  and free space, with New partition (NeneOS, EFI system, BIOS boot, swap,
  or data as ext4/FAT32/exFAT/NTFS/unformatted, any size), Delete, Format,
  and a new GPT or MBR table. Choose the partition for NeneOS (formatted
  ext4, the recovery image goes inside it), the EFI system partition for
  the boot loader (kept as it is, so Windows' boot loader survives, or
  formatted when asked) and an optional swap partition. Nothing is written
  until Install: the plan goes to `nene-installer install --layout custom
  --plan JSON`, which runs the changes in order (`parted`/`sgdisk`, `mkfs.*`)
  and refuses the boot medium, read-only disks and a missing ESP (UEFI) or
  BIOS boot partition (BIOS on GPT).
* Options: keep a recovery image (default on), a swap file.
* The system is copied from the running image (rsync from the squashfs),
  the kernel and initrd from the boot medium go to `/boot`, and the
  installer writes `/etc/fstab`, `/etc/nene/install.json` (layout, UUIDs)
  and its own `grub.cfg` with the NeneOS theme. NeneOS's GRUB isn't signed:
  turn Secure Boot off.

**Recovery.** The recovery partition (or `/nene-recovery`) holds a copy of
the image: `filesystem.squashfs`, `vmlinuz`, `initrd.img`, `nene-release`.
The installed boot menu's **NeneOS Recovery** entry live-boots that copy
(`boot=live live-media=/dev/disk/by-uuid/… nene.recovery`), and NeneOS
opens the recovery screen: *Restore and keep my files* (system files, system
settings and the boot loader go back to the image; `/home`, with every
account's files and apps, stays), *Erase everything and restore* (the
system partition is formatted with the same UUID and copied again; when the
image lives inside it, everything but the image is deleted), a terminal, or
restart. Settings › System › Updates & recovery can also restart into it.

**Updates** keep accounts, files, apps, Wi-Fi networks, system Flatpaks and
the machine's identity (`/home`, `/root`, NetworkManager connections,
`/var/lib/flatpak`, fstab, machine-id, hostname, logs). Two ways:

* From a newer live USB: the installer's welcome screen offers "Update
  NeneOS on <disk>" for each installation it finds (versions shown) and
  applies the running image in place; the recovery image is updated too.
* From the installed system: Settings › System › Updates & recovery (or
  open a NeneOS `.iso` in Files) → *Prepare update*. The ISO's image is
  copied next to the recovery image (`…/update/`, the recovery partition is
  sized for two images) and GRUB's `next_entry` is set to a one-time
  "apply update" entry. On restart that entry live-boots the new image,
  `nene-update.service` applies it (progress on the boot splash), the new
  image becomes the recovery image, and the PC restarts into the updated
  system. If applying fails, the old recovery image is untouched and the
  session shows what happened.

Versions come from `/etc/nene-release` (`VERSION`, and a `BUILD` stamp set
at build time), which the ISO also carries next to its squashfs.

### First start (setup)

The first time an installed NeneOS starts (no account yet), it shows a
full-screen setup instead of the sign-in screen: keyboard layout (applied at
once with `setxkbmap`, with a box to try it), network (Wi-Fi list, or skip),
time zone (searchable; set through systemd-timedated, and the clock follows
without a restart), the first account (name, user name, password, avatar
colour, PC name; it becomes the administrator), the look (dark/light, accent,
wallpaper, previewed live), and a few choices (password after locking, guest
account, network time, animations). Then it signs in to the new account;
guest auto-login is turned off. `50-nene-locale.rules` lets the kiosk user set
the time zone, NTP and host name. Add `nene.oobe` to the kernel command line
to try the setup from the live system. Time zone and keyboard layout can be
changed later in Settings › Time & language.

## Sound, mouse and touchpad

Sound runs on PipeWire (`pipewire`, `wireplumber`, `pipewire-pulse`), started
by the kiosk user's systemd user session. Settings › System › Sound picks the
output and input device (refreshed every few seconds, so headphones and USB or
Bluetooth audio show up), sets the volume and mute through `wpctl`, and tests
the speakers; the volume sliders (Settings and Quick Settings) tick while
dragged. System sounds (`/usr/share/nene/sounds`, generated by
`scripts/make-sounds.py`) play at sign-in, for notifications and errors, and
when a USB drive is plugged in or removed while Files is open.

Settings › Devices sets the mouse (speed, acceleration, reverse scrolling,
left-handed, middle click) and the touchpad (on/off, speed, tap to click, tap
and drag, reverse scrolling, two-finger or edge scrolling, two-finger or
corner right-click, and whether it turns off while typing, so touchpad and
keyboard can be used together). They're libinput properties set with
`xinput`, re-applied when a device is plugged in.

**Hardware keys and flyouts.** The shell grabs the volume, mute, microphone,
brightness, keyboard backlight, touchpad, airplane mode, media
(play/pause/next/previous/stop), calculator, browser, files, search, lock
and display keys on the X root window (`linux/runner/nene_keys.cc`), so they
work whichever window, including a Linux app, has the keyboard. Each shows a
flyout above the taskbar: a level bar for volume and brightness (Shift for
1 % volume steps), a short note for the rest; Caps Lock and Num Lock changes
show one too. Media keys go to every MPRIS player on the session bus.

**Alt+Tab.** Alt+Tab (Alt+Shift+Tab backwards) opens the window switcher: one
card per window, most recent first, minimized windows last, with a live
snapshot for Linux and Android apps. Keep Alt down and press Tab or the arrow
keys to move, release Alt (or press Enter) to switch, Esc to cancel; a click
picks a card too. The first Alt+Tab grabs the whole keyboard until Alt is
released (`nene_keys.cc`), so it works over Linux apps as well.

**Notifications from apps.** The shell is the session's notification server
(`org.freedesktop.Notifications`, `linux/runner/nene_notify.cc`), so Linux
apps (`notify-send`, browsers, mail clients) and Android apps (ATL sends
theirs through GLib) show NeneOS toasts: the app's name and icon or the
picture it sends, its buttons, and a close button. Clicking a toast runs the
app's default action or brings its window forward; toasts honour the
timeout and urgency the app asks for and go to the list in Quick settings.
Linux and Android windows under a toast step aside while it is up.

**Brightness.** On laptops the brightness keys and sliders set the panel's
real backlight (`/sys/class/backlight`, firmware → platform → raw, like
GNOME) and the keyboard backlight (`/sys/class/leds/*kbd_backlight`). The
kiosk can't write `/sys`, so it asks systemd-logind
(`Session.SetBrightness`), which lets the active session's user do just
that. Screens without a backlight (desktop monitors, VMs) are dimmed in
software instead, as before.

## Networking and drivers

NetworkManager manages every device: wired ports connect automatically, and
Wi-Fi is handled from Quick Settings (Wi-Fi and Airplane mode tiles, plus a
network picker under the connection line) and Settings › Network. Settings ›
Network can scan, join networks (WPA/WPA2/WPA3 personal, open, hidden),
disconnect, forget saved networks, turn the radios on or off, and list every
adapter with its driver.

Drivers:

* **Open firmware/drivers** come with the kernel (`linux-firmware`):
  Intel, Atheros/Qualcomm, MediaTek, Broadcom FullMAC (brcmfmac) and Realtek
  Wi-Fi (rtw88/rtw89, including the 8821/8812/8822 USB adapters), Realtek
  Ethernet (r8169).
* **Proprietary/out-of-tree**, built with DKMS against the image's kernel at
  build time. The compiler and headers are removed afterwards; only the
  modules stay, in `/lib/modules/*/updates/nene`:
  * Broadcom `wl` (broadcom-sta) for BCM4311/4312/4313/4321/4322/43142/
    43224/43225/43227/43228/4331/4352/4360;
  * Realtek `r8168` and `r8125` (vendor Ethernet drivers).
* They are never auto-loaded (`/etc/modprobe.d/nene-proprietary.conf`).
  `nene-drivers.service` (`/opt/nene/drivers`) runs before NetworkManager and
  decides per device:
  * a Broadcom chip from the list above is moved to `wl`;
  * a Realtek Ethernet card moves to r8168/r8125 only if r8169 gave it no
    network interface.

  The kernel option `nene.drivers=open` disables this, and
  `nene.drivers=proprietary` prefers the vendor drivers. The result is shown
  in Settings › Network › Adapters & drivers.

## Replacing the app

Put any Linux build in `/opt/nene/app` and make `/opt/nene/session` launch
it, or edit `app/` and rebuild. `/opt/nene/session` runs it inside
`dbus-run-session`. The runner change that makes the window
fullscreen lives in `app/linux/runner/my_application.cc`.
