import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../wm/switcher.dart';
import '../wm/wm.dart';
import '../x11/bridge.dart';
import 'android.dart';
import 'atl.dart';
import 'audio.dart';
import 'disks.dart';
import 'hotkeys.dart';
import 'input.dart';
import 'installer.dart';
import 'theme_export.dart';
import 'locale.dart';
import 'notifications.dart';
import 'network.dart';
import 'accounts.dart';
import 'apps.dart';
import 'prefs.dart';
import 'storage.dart';
import 'system_info.dart';

class Toast {
  Toast(this.id, this.title, this.body, this.icon,
      {this.app, this.image, this.actions = const [], this.ext, this.onTap, this.onClose, this.sticky = false})
      : time = DateTime.now();
  final int id;
  final String title;
  final String body;
  final IconData icon;
  final DateTime time;

  /// From another app (desktop notifications): its name, a picture (file),
  /// buttons (key, label), the sender's id for it, and callbacks.
  final String? app;
  final String? image;
  final List<(String, String)> actions;
  final int? ext;
  final void Function(String key)? onTap;
  final void Function(int reason)? onClose; // 1 expired, 2 dismissed, 3 closed by the app
  final bool sticky;
  Timer? timer;
}

/// The NeneOS session: accounts, the logged-in user, windows, overlays.
class NeneOS extends ChangeNotifier {
  NeneOS._();
  static final NeneOS I = NeneOS._();

  late final accounts = AccountManager()..actor = (() => user);
  SystemPrefs sys = SystemPrefs();
  UserPrefs prefs = UserPrefs();
  UserAccount? user;
  bool locked = true;

  /// First start of an installed NeneOS: the setup screens (OOBE) instead of
  /// the sign-in screen, until an account exists.
  bool setup = false;

  final wm = WindowManager();
  final apps = AppRegistry();
  late final X11Bridge x11 = X11Bridge(this);
  final NetworkService net = NetworkService.I;
  final AndroidService android = AndroidService.I;
  final AtlService atl = AtlService.I;

  bool launcherOpen = false;
  String? pendingSettingsPage; // deep link consumed by the Settings app
  bool quickOpen = false;
  int popupRoutes = 0;

  final toasts = <Toast>[];
  final notificationLog = <Toast>[];
  int _toastId = 0;

  final clock = ValueNotifier<DateTime>(DateTime.now());
  final bootTime = DateTime.now();

  /// Anything drawn above the windows (X11 clients must step aside).
  bool get overlayActive =>
      locked || launcherOpen || quickOpen || popupRoutes > 0 || wm.assist != null || WindowSwitcher.I.open;

  String get userHome => Storage.userHome(user?.username ?? 'guest').path;

  Future<void> boot() async {
    accounts.load();
    sys = SystemPrefs.fromJson(Storage.readJson('system.json'));
    AppRegistry.includeWine = sys.wine && sys.linuxApps;
    x11.init();
    unawaited(apps.scanLinux());
    net.addListener(notifyListeners);
    unawaited(net.start());
    android.init();
    atl.init();
    unawaited(AudioService.I.init());
    HotKeys.I.init();
    NotificationServer.I.init();
    DiskService.onHotplug = (plugged) => sound(plugged ? 'plug' : 'unplug');
    Timer.periodic(const Duration(seconds: 1), (_) => clock.value = DateTime.now());
    if (sys.keyboardLayout != 'us') unawaited(LocaleService.applyKeyboard(sys.keyboardLayout));
    if (_needsSetup) {
      setup = true;
      locked = true;
    } else if (sys.autoLoginGuest && sys.guestEnabled) {
      login(accounts.guest);
    } else {
      locked = true;
      // the sign-in screen wears the last user's wallpaper and theme
      final last = accounts.byId(sys.lastUserId);
      if (last != null && !last.isGuest) {
        prefs = UserPrefs.fromJson(Storage.readJson('prefs/${last.id}.json'));
        _applyPrefs();
      }
    }
  }

  /// Installed NeneOS without an account yet (or "nene.oobe" on the kernel
  /// command line, to try the setup screens from the live system).
  bool get _needsSetup {
    var cmdline = '';
    try {
      cmdline = File('/proc/cmdline').readAsStringSync();
    } catch (_) {}
    if (cmdline.split(RegExp(r'\s+')).contains('nene.oobe')) return true;
    return !sys.setupDone &&
        accounts.regular.isEmpty &&
        InstallerService.bootMode == BootMode.installed &&
        File('/etc/nene-release').existsSync();
  }

  /// The setup screens are done: [u] was created with the chosen look in
  /// [prefs]; sign in to it.
  void completeSetup(UserAccount u) {
    Storage.writeJson('prefs/${u.id}.json', prefs.toJson());
    sys
      ..setupDone = true
      ..autoLoginGuest = false;
    saveSys();
    setup = false;
    login(u);
  }

  // ---------------------------------------------------------------- session

  void login(UserAccount u) {
    final first = user?.id != u.id;
    user = u;
    AppRegistry.userHome = userHome;
    u.lastLogin = DateTime.now();
    accounts.save();
    sys.lastUserId = u.id;
    saveSys();
    prefs = UserPrefs.fromJson(Storage.readJson('prefs/${u.id}.json'));
    locked = false;
    launcherOpen = false;
    quickOpen = false;
    _applyPrefs();
    notifyListeners();
    if (first) {
      if (sys.linuxApps && !x11.enabled) unawaited(enableLinuxApps(openWindow: false));
      if (sys.androidOnLogin && android.available) unawaited(android.start());
      for (final id in prefs.startupApps) {
        openApp(id);
      }
      // started from "Install NeneOS", recovery, or an update that stopped
      final mode = InstallerService.bootMode;
      if (InstallerService.available &&
          (mode == BootMode.recovery || mode == BootMode.update || (mode == BootMode.live && InstallerService.installRequested))) {
        openApp('installer');
      }
      notify('Welcome, ${u.displayName}', u.isGuest ? 'You are using the Guest account.' : 'Signed in to NeneOS.',
          icon: Icons.waving_hand_outlined, sound: 'login');
    }
  }

  void lock() {
    if (user == null) return;
    locked = true;
    launcherOpen = false;
    quickOpen = false;
    notifyListeners();
  }

  bool unlock(String password) {
    final u = user;
    if (u == null) return false;
    if (sys.lockRequiresPassword && !accounts.verify(u, password)) return false;
    locked = false;
    notifyListeners();
    return true;
  }

  Future<void> signOut() async {
    final u = user;
    wm.closeAll();
    launcherOpen = false;
    quickOpen = false;
    if (u != null && u.isGuest && sys.wipeGuestOnSignOut) {
      Storage.delete('prefs/${u.id}.json');
      try {
        final d = Directory('${Storage.home}/users/${u.username}');
        if (d.existsSync()) d.deleteSync(recursive: true);
      } catch (_) {}
    }
    user = null;
    locked = true;
    notificationLog.clear();
    notifyListeners();
  }

  // ---------------------------------------------------------------- prefs

  void savePrefs() {
    final u = user;
    if (u != null) Storage.writeJson('prefs/${u.id}.json', prefs.toJson());
    _applyPrefs();
    notifyListeners();
  }

  void updatePrefs(void Function(UserPrefs p) f) {
    f(prefs);
    savePrefs();
  }

  void saveSys() {
    AppRegistry.includeWine = sys.wine && sys.linuxApps;
    Storage.writeJson('system.json', sys.toJson());
  }

  void updateSys(void Function(SystemPrefs s) f) {
    f(sys);
    saveSys();
    notifyListeners();
  }

  int _appliedBlank = -1;
  String _appliedInput = '';

  void _applyPrefs() {
    timeDilation = prefs.reduceMotion ? 0.05 : (1 / prefs.animationSpeed).clamp(0.2, 5.0);
    if (_appliedBlank != prefs.screenBlankMinutes) {
      _appliedBlank = prefs.screenBlankMinutes;
      unawaited(SystemInfo.applyScreenBlank(prefs.screenBlankMinutes));
    }
    final input = '${prefs.keyRepeatDelay}/${prefs.keyRepeatRate}';
    if (_appliedInput != input) {
      _appliedInput = input;
      unawaited(SystemInfo.applyInput(delay: prefs.keyRepeatDelay, rate: prefs.keyRepeatRate));
    }
    final p = prefs;
    InputService.I.apply(InputSettings(
      mouseSpeed: p.mouseSpeed,
      mouseAccel: p.mouseAccel,
      mouseNatural: p.mouseNatural,
      leftHanded: p.leftHanded,
      middleEmulation: p.middleEmulation,
      touchpadEnabled: p.touchpadEnabled,
      touchpadSpeed: p.touchpadSpeed,
      tapToClick: p.tapToClick,
      tapDrag: p.tapDrag,
      touchpadNatural: p.touchpadNatural,
      twoFingerScroll: p.twoFingerScroll,
      clickFinger: p.clickFinger,
      disableWhileTyping: p.disableWhileTyping,
    ));
    AudioService.I.apply(p.volume, p.muted);
  }

  /// Play a system sound if the user wants them (volume ticks have their own
  /// switch, see [volumeFeedback]).
  void sound(String name) {
    if (prefs.systemSounds && !prefs.muted) AudioService.I.play(name);
  }

  /// The tick while a volume slider is dragged.
  void volumeFeedback() {
    if (prefs.volumeFeedback && !prefs.muted && prefs.volume > 0) AudioService.I.volumeFeedback();
  }

  Duration anim(int ms) => prefs.reduceMotion ? Duration.zero : Duration(milliseconds: ms);

  // ---------------------------------------------------------------- apps

  /// Open a built-in app (optionally with [args], e.g. {'path': file}) or a
  /// Linux app ('linux:<id>', [args]['files'] are passed on its command line).
  void openApp(String id, {Map<String, dynamic>? args}) {
    if (id.startsWith('linux:')) {
      final a = apps.linuxById(id.substring(6));
      if (a != null) launchLinux(a, files: (args?['files'] as List?)?.cast<String>() ?? const []);
      return;
    }
    final def = apps.get(id);
    if (def == null) return;
    if (def.launch != null) {
      def.launch!(args);
      return;
    }
    launcherOpen = false;
    if (def.single && args == null) {
      final existing = wm.ofApp(id);
      if (existing.isNotEmpty) {
        wm.focus(existing.first);
        notifyListeners();
        return;
      }
    }
    wm.open(appId: id, title: def.name, size: def.size, minSize: def.minSize, args: args);
    _addRecent(id);
    notifyListeners();
  }

  void _addRecent(String id) {
    prefs.recent
      ..remove(id)
      ..insert(0, id);
    if (prefs.recent.length > 8) prefs.recent = prefs.recent.sublist(0, 8);
    final u = user;
    if (u != null) Storage.writeJson('prefs/${u.id}.json', prefs.toJson());
  }

  Future<void> launchLinux(LinuxApp a, {List<String> files = const []}) async {
    // Android apps (Waydroid launcher entries) go through the Android service,
    // which starts the container first when needed.
    if (a.command.startsWith('waydroid ')) {
      launcherOpen = false;
      notifyListeners();
      final m = RegExp(r'^waydroid app launch (\S+)$').firstMatch(a.command);
      if (m != null) {
        unawaited(android.launch(m.group(1)!, name: a.name));
      } else {
        unawaited(android.runCommand(a.command, a.name));
      }
      _addRecent('linux:${a.id}');
      return;
    }
    var cmd = files.isEmpty ? a.command : a.commandWith(files);
    if (a.terminal) cmd = 'xterm -e $cmd';
    if (await launchCommand(cmd, a.name)) _addRecent('linux:${a.id}');
  }

  /// Run a Linux command line as an X11 app. NeneLinuxSystem is started
  /// first when it is off: launching an app is consent enough.
  Future<bool> launchCommand(String cmd, String name) async {
    launcherOpen = false;
    notifyListeners();
    if (!x11.enabled) {
      notify('Starting NeneLinuxSystem', 'Opening the X11 pathway for $name…', icon: Icons.hub_outlined);
      await enableLinuxApps(openWindow: false);
      if (!x11.enabled) {
        notify('Could not start $name', x11.error ?? 'The X11 pathway is not available.', icon: Icons.error_outline);
        return false;
      }
    }
    try {
      final kioskHome = Platform.environment['HOME'] ?? userHome;
      final p = await Process.start('/bin/sh', ['-c', cmd], workingDirectory: userHome, environment: {
        'HOME': userHome,
        // GTK apps (and Wine's dialogs) wear the generated NeneOS theme
        'GTK_THEME': ThemeExport.gtkTheme(prefs.darkMode),
        'ADW_DEBUG_COLOR_SCHEME': prefs.darkMode ? 'prefer-dark' : 'prefer-light',
        'XDG_DATA_DIRS': '$userHome/.local/share:${Platform.environment['XDG_DATA_DIRS'] ?? '/usr/local/share:/usr/share'}',
        'WINEDEBUG': '-all',
        // one Flatpak installation for every NeneOS account (the Store's)
        'FLATPAK_USER_DIR': '$kioskHome/.local/share/flatpak',
        // and one set of Android apps (atl-run)
        'ANDROID_APP_DATA_DIR': AtlService.dataDir,
      });
      x11.processes[p.pid] = name;
      // A normal child is reaped by Dart when it exits (detached mode left
      // zombies). Drain its output so a chatty app never blocks on a pipe.
      unawaited(p.stderr.drain<void>().catchError((_) {}));
      unawaited(p.stdout.drain<void>().catchError((_) {}));
      unawaited(p.exitCode.then((_) => x11.processes.remove(p.pid)));
      return true;
    } catch (e) {
      notify('Could not start $name', '$e', icon: Icons.error_outline);
      return false;
    }
  }

  /// The default web browser (Firefox, or whatever handles https).
  LinuxApp? get browser =>
      apps.linuxById('firefox') ??
      apps.linux.where((a) => a.mimeTypes.contains('x-scheme-handler/https')).firstOrNull;

  void openUrl(String url) {
    final b = browser;
    if (b == null) {
      notify('No web browser', 'Install one from the Store.', icon: Icons.public_off);
      return;
    }
    launchLinux(b, files: [url]);
  }

  Future<void> enableLinuxApps({bool openWindow = true}) async {
    if (openWindow) openApp('nls');
    final ok = await x11.enable();
    sys.linuxApps = ok || sys.linuxApps;
    saveSys();
    notifyListeners();
    if (ok) {
      notify('NeneLinuxSystem ready', '${apps.linux.length} Linux apps available in the launcher.',
          icon: Icons.terminal);
    }
  }

  Future<void> disableLinuxApps() async {
    sys.linuxApps = false;
    saveSys();
    await android.stop(); // Android windows live on the X11 pathway
    await x11.disable();
    notifyListeners();
  }

  // ---------------------------------------------------------------- shell UI

  void toggleLauncher([bool? open]) {
    launcherOpen = open ?? !launcherOpen;
    if (launcherOpen) quickOpen = false;
    notifyListeners();
  }

  void toggleQuick([bool? open]) {
    quickOpen = open ?? !quickOpen;
    if (quickOpen) launcherOpen = false;
    notifyListeners();
  }

  void notify(String title, String body, {IconData icon = Icons.notifications_none, String? sound}) {
    show(Toast(_toastId++, title, body, icon), sound: sound ?? (icon == Icons.error_outline ? 'error' : 'notify'));
  }

  int nextToastId() => _toastId++;

  /// Show a toast (and log it). [replaces]: an earlier toast it updates.
  void show(Toast t, {String? sound = 'notify', Duration duration = const Duration(seconds: 4), Toast? replaces}) {
    if (replaces != null) {
      replaces.timer?.cancel();
      final i = notificationLog.indexOf(replaces);
      if (i >= 0) notificationLog.removeAt(i);
      final j = toasts.indexOf(replaces);
      if (j >= 0) toasts.removeAt(j);
    }
    notificationLog.insert(0, t);
    if (notificationLog.length > 30) notificationLog.removeLast();
    if (prefs.notifications && !prefs.dnd && !locked) {
      toasts.add(t);
      while (toasts.length > 4) {
        final old = toasts.removeAt(0);
        old.timer?.cancel();
      }
      if (sound != null && replaces == null) this.sound(sound);
      if (!t.sticky) {
        t.timer = Timer(duration, () {
          if (toasts.remove(t)) t.onClose?.call(1);
          notifyListeners();
        });
      }
    }
    notifyListeners();
  }

  /// Remove a toast from the screen (and from the log when [forget]).
  void dismissToast(Toast t, {int reason = 2, bool forget = false}) {
    t.timer?.cancel();
    final shown = toasts.remove(t);
    if (forget) notificationLog.remove(t);
    if (shown || forget) t.onClose?.call(reason);
    notifyListeners();
  }

  Future<void> power(String action) async {
    // logind lets the active local session power off / reboot via polkit.
    try {
      final r = await Process.run('systemctl', [action]);
      if (r.exitCode != 0) {
        notify('Could not $action', (r.stderr as String).trim(), icon: Icons.power_off);
      }
    } catch (e) {
      notify('Could not $action', '$e', icon: Icons.power_off);
    }
  }

  void restartShell() => exit(0); // the session script starts the shell again
}

/// Counts popup routes (menus, dialogs) so X11 windows step aside for them.
class PopupObserver extends NavigatorObserver {
  void _bump(Route<dynamic> r, int d) {
    if (r is PopupRoute) {
      final os = NeneOS.I;
      os.popupRoutes = (os.popupRoutes + d).clamp(0, 1000);
      SchedulerBinding.instance.addPostFrameCallback((_) => os.wm.touch());
    }
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _bump(route, 1);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _bump(route, -1);
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _bump(route, -1);
}
