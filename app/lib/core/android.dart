import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'os.dart';

/// Android support, ChromeOS style: Waydroid runs Android (LineageOS) in an
/// LXC container on the NeneOS kernel (binder IPC, host GPU via Mesa), no
/// virtual machine.
///
/// Every Android app is its own window, ChromeOS style. Waydroid runs in
/// multi-window mode (each Android task is a Wayland toplevel, drawn
/// straight from Android, no video encoding); nene-droidwm gives each task
/// a real X11 window sized to the app, which NeneLinuxSystem frames like any
/// app. Resizing a window resizes the app's task (android-task-resize, adb).
///
///   systemctl start nene-android.service   (root: init + container, polkit)
///   nene-droidwm -s 'waydroid session start' (kiosk user: Android session)
///   adb connect <container>:5555            (task resizes, desktop settings)
enum AndroidState { unavailable, off, starting, running, stopping, error }

class AndroidApp {
  AndroidApp(this.name, this.package);
  final String name;
  final String package;
}

class AndroidService extends ChangeNotifier {
  AndroidService._();
  static final I = AndroidService._();

  static const _waydroid = '/usr/bin/waydroid';
  static const _bridge = '/usr/local/bin/nene-droidwm';
  static const _images = '/usr/share/waydroid-extra/images';
  static const _adb = '/usr/bin/adb';
  static const _defaultIp = '192.168.240.112';

  AndroidState state = AndroidState.off;
  String status = '';
  String? error;
  List<AndroidApp> apps = [];
  final Set<String> busy = {}; // packages being installed / removed
  Process? _wm;
  Future<bool>? _starting;
  String _serial = '$_defaultIp:5555';

  bool get available =>
      File(_waydroid).existsSync() &&
      File(_bridge).existsSync() &&
      File('$_images/system.img').existsSync();
  bool get running => state == AndroidState.running;

  static String get _kioskHome => Platform.environment['HOME'] ?? '/home/webos';
  static String get logPath => '$_kioskHome/.cache/nene/android.log';

  void init() {
    state = available ? AndroidState.off : AndroidState.unavailable;
    notifyListeners();
  }

  void _set(AndroidState s, [String st = '']) {
    state = s;
    status = st;
    notifyListeners();
  }

  /// Start Android (idempotent). Resolves when apps can be launched.
  Future<bool> start() {
    if (state == AndroidState.running) return Future.value(true);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<bool> _start({bool retry = true}) async {
    if (!available) {
      _fail('Android support is not installed in this image.');
      return false;
    }
    error = null;
    final os = NeneOS.I;
    if (!os.x11.enabled) {
      _set(AndroidState.starting, 'Starting NeneLinuxSystem…');
      await os.enableLinuxApps(openWindow: false);
      if (!os.x11.enabled) {
        _fail('NeneLinuxSystem (X11) could not be started: ${os.x11.error ?? 'unknown error'}');
        return false;
      }
    }

    _set(AndroidState.starting, 'Starting the Android container…');
    // Android's compositor is bound to the Wayland socket of the bridge it
    // started with: a container left over from an earlier session is
    // restarted, not reused.
    final active = (await Process.run('systemctl', ['is-active', 'nene-android.service'])).stdout.toString().trim();
    final verb = active == 'active' && _wm == null ? 'restart' : 'start';
    final svc = await Process.run('systemctl', [verb, '--no-ask-password', 'nene-android.service']);
    if (svc.exitCode != 0) {
      final journal = await Process.run('journalctl', ['-b', '-u', 'nene-android.service', '-n', '5', '-o', 'cat']);
      _fail('The Android container did not start. ${'${svc.stderr}'.trim()} ${'${journal.stdout}'.trim()}'.trim());
      return false;
    }

    _set(AndroidState.starting, 'Booting Android…');
    if (_wm == null) {
      final log = File(logPath)..parent.createSync(recursive: true);
      final sink = log.openWrite(mode: FileMode.writeOnlyAppend);
      final env = <String, String>{
        'HOME': _kioskHome,
        'NENE_DROIDWM_DISPLAY': _displaySize(),
        'NENE_DROIDWM_MULTIWINDOW': '1',
        'NENE_ADB_SERIAL': _serial,
      };
      if ((Platform.environment['XDG_RUNTIME_DIR'] ?? '').isEmpty) {
        final uid = (await Process.run('id', ['-u'])).stdout.toString().trim();
        env['XDG_RUNTIME_DIR'] = '/run/user/$uid';
      }
      try {
        final p = await Process.start(_bridge, ['-s', 'exec $_waydroid session start'], environment: env);
        _wm = p;
        p.stdout.listen(sink.add);
        p.stderr.listen(sink.add);
        unawaited(p.exitCode.then((code) {
          sink.writeln('nene-droidwm exited ($code)');
          sink.close();
          if (_wm == p) {
            _wm = null;
            if (state == AndroidState.running || state == AndroidState.starting) {
              _fail('Android stopped unexpectedly (see $logPath).');
              // its graphics stack can't reconnect to a new bridge: shut down
              // cleanly so the next start boots a fresh container
              unawaited(_cleanup());
            }
          }
        }));
      } catch (e) {
        _fail('Could not start the Android window bridge: $e');
        return false;
      }
    }

    // Android is ready once it reports boot completed.
    final deadline = DateTime.now().add(Duration(minutes: retry ? 3 : 4));
    while (DateTime.now().isBefore(deadline)) {
      if (state != AndroidState.starting) return false; // failed or stopped meanwhile
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!await _bootCompleted()) continue;
      final list = await _appList();
      if (list != null && list.isNotEmpty) {
        _set(AndroidState.starting, 'Setting up Android…');
        // best effort: Android works without it, only with a soft keyboard
        if (await _connect()) await _tune();
        apps = list;
        _set(AndroidState.running);
        _rescanLater();
        return true;
      }
    }
    if (retry) {
      // the container occasionally hangs on its first boot: one fresh try
      File(logPath).writeAsStringSync('nene: boot timed out, restarting Android\n', mode: FileMode.append);
      await stop(silent: true);
      return _start(retry: false);
    }
    _fail('Android did not finish booting in time (see $logPath).');
    await stop(silent: true);
    return false;
  }

  /// Android sets sys.boot_completed once its system services are up (the
  /// package list answers earlier, before apps can actually start).
  Future<bool> _bootCompleted() async {
    try {
      final r = await Process.run(_waydroid, ['prop', 'get', 'sys.boot_completed']).timeout(const Duration(seconds: 15));
      return '${r.stdout}'.trim().endsWith('1');
    } catch (_) {
      return false;
    }
  }

  Map<String, String> get _env => {'HOME': _kioskHome};

  Future<ProcessResult> _adbRun(List<String> args, {Duration timeout = const Duration(seconds: 20)}) =>
      Process.run(_adb, args, environment: _env)
          .timeout(timeout, onTimeout: () => ProcessResult(0, 1, '', 'adb timed out'));

  Future<ProcessResult> shell(String cmd) => _adbRun(['-s', _serial, 'shell', cmd]);

  /// adb over the container's network (Waydroid's adbd listens on :5555).
  Future<bool> _connect() async {
    if (!File(_adb).existsSync()) return false;
    final st = await Process.run(_waydroid, ['status']);
    final m = RegExp(r'IP address:\s*([0-9.]+)').firstMatch('${st.stdout}');
    _serial = '${m?.group(1) ?? _defaultIp}:5555';
    final log = File(logPath);
    for (var i = 0; i < 10; i++) {
      final c = await _adbRun(['connect', _serial]);
      final s = await _adbRun(['-s', _serial, 'get-state']);
      if ('${s.stdout}'.trim() == 'device') return true;
      log.writeAsStringSync('adb: ${'${c.stdout}${c.stderr}${s.stderr}'.trim()}\n', mode: FileMode.append);
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    return false;
  }

  /// Desktop behaviour: no on-screen keyboard (the hardware keyboard types
  /// directly), every activity resizable (the window is), no screen timeout.
  Future<void> _tune() async {
    await shell([
      'pm disable-user --user 0 com.android.inputmethod.latin',
      'settings put secure show_ime_with_hard_keyboard 0',
      'settings put global force_resizable_activities 1',
      'settings put global enable_freeform_support 1',
      'settings put system screen_off_timeout 2147483647',
      'svc power stayon true',
    ].join('; '));
  }

  Future<void> _cleanup() async {
    await Process.run(_waydroid, ['session', 'stop']).timeout(const Duration(seconds: 20),
        onTimeout: () => ProcessResult(0, 1, '', 'timeout'));
    await Process.run('systemctl', ['stop', '--no-ask-password', 'nene-android.service']);
    NeneOS.I.apps.scanLinux();
  }

  void _fail(String msg) {
    error = msg;
    _set(AndroidState.error, '');
  }

  Future<void> stop({bool silent = false}) async {
    if (state == AndroidState.off || state == AndroidState.unavailable) return;
    final keepError = state == AndroidState.error && silent;
    _set(AndroidState.stopping, 'Stopping Android…');
    await Process.run(_waydroid, ['session', 'stop']).timeout(const Duration(seconds: 20),
        onTimeout: () => ProcessResult(0, 1, '', 'timeout'));
    if (File(_adb).existsSync()) await _adbRun(['disconnect', _serial]);
    _wm?.kill();
    _wm = null;
    await Process.run('systemctl', ['stop', '--no-ask-password', 'nene-android.service']);
    if (!keepError) error = null;
    _set(keepError ? AndroidState.error : AndroidState.off);
    NeneOS.I.apps.scanLinux();
  }

  /// Android's display = the screen (physical pixels): app windows live
  /// inside it, so any window can grow to the whole screen.
  static String _displaySize() {
    final views = ui.PlatformDispatcher.instance.views;
    if (views.isEmpty) return '';
    final s = views.first.physicalSize;
    return '${s.width.round()}x${s.height.round()}';
  }

  /// `waydroid app list`: blocks of "Name: …", "packageName: …".
  Future<List<AndroidApp>?> _appList() async {
    try {
      final r = await Process.run(_waydroid, ['app', 'list']).timeout(const Duration(seconds: 20));
      if (r.exitCode != 0) return null;
      final out = <AndroidApp>[];
      String? name;
      for (final line in const LineSplitter().convert('${r.stdout}')) {
        if (line.startsWith('Name: ')) name = line.substring(6).trim();
        if (line.startsWith('packageName: ') && name != null) {
          out.add(AndroidApp(name, line.substring(13).trim()));
          name = null;
        }
      }
      out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return out;
    } catch (_) {
      return null;
    }
  }

  Future<void> refreshApps() async {
    if (!running) return;
    final l = await _appList();
    if (l != null) {
      apps = l;
      notifyListeners();
    }
  }

  /// Waydroid writes launcher entries (~/.local/share/applications/
  /// waydroid.<package>.desktop) a moment after boot or an install.
  void _rescanLater() {
    for (final s in const [2, 6, 15]) {
      Future<void>.delayed(Duration(seconds: s), () {
        NeneOS.I.apps.scanLinux();
        refreshApps();
      });
    }
  }

  Future<bool> _run(List<String> args, {String? failTitle}) async {
    final r = await Process.run(_waydroid, args);
    if (r.exitCode != 0 && failTitle != null) {
      NeneOS.I.notify(failTitle, '${r.stderr}${r.stdout}'.trim().split('\n').last, icon: Icons.android);
    }
    return r.exitCode == 0;
  }

  Future<bool> _ensure(String what) async {
    if (running) return true;
    NeneOS.I.notify('Starting Android', 'Getting ready to open $what…', icon: Icons.android);
    final ok = await start();
    if (!ok) NeneOS.I.notify('Android could not start', error ?? '', icon: Icons.error_outline);
    return ok;
  }

  Future<void> launch(String package, {String? name}) async {
    name ??= apps.where((a) => a.package == package).firstOrNull?.name ?? package;
    if (!await _ensure(name)) return;
    await _run(['app', 'launch', package], failTitle: 'Could not open $name');
    _focusWindow(package);
  }

  /// Bring an app's window (or the newest Android window) to the front.
  void _focusWindow([String? package]) {
    for (final ms in const [300, 1500]) {
      Future<void>.delayed(Duration(milliseconds: ms), () {
        final wins = NeneOS.I.wm.windows.where((w) => w.isAndroid);
        final w = (package == null ? null : wins.where((w) => w.wmClass == 'waydroid.$package').lastOrNull) ??
            (package == null ? wins.lastOrNull : null);
        if (w != null) NeneOS.I.wm.focus(w);
      });
    }
  }

  /// Run another `waydroid …` command line from a .desktop action.
  Future<void> runCommand(String cmd, String name) async {
    if (!await _ensure(name)) return;
    final args = cmd.split(RegExp(r'\s+')).skip(1).toList();
    await _run(args, failTitle: 'Could not open $name');
    _focusWindow();
  }

  /// Android's own home screen (launcher, status and navigation bars).
  /// Android's own launcher, as an app window.
  Future<void> showHome() async {
    if (!await _ensure('Android')) return;
    await launch('com.android.launcher3', name: 'Android');
  }

  Future<bool> install(String apk) async {
    final name = apk.split('/').last;
    if (!await _ensure(name)) return false;
    busy.add(name);
    notifyListeners();
    NeneOS.I.notify('Installing $name', 'The app will appear in the launcher.', icon: Icons.android);
    final before = {for (final a in apps) a.package};
    final ok = await _run(['app', 'install', apk], failTitle: 'Could not install $name');
    busy.remove(name);
    await refreshApps();
    if (ok) {
      final added = apps.where((a) => !before.contains(a.package)).firstOrNull;
      NeneOS.I.notify('${added?.name ?? name} installed', 'Open it from the launcher.', icon: Icons.android);
      _rescanLater();
    }
    notifyListeners();
    return ok;
  }

  Future<bool> remove(AndroidApp app) async {
    if (!running) return false;
    busy.add(app.package);
    notifyListeners();
    final ok = await _run(['app', 'remove', app.package], failTitle: 'Could not remove ${app.name}');
    busy.remove(app.package);
    await refreshApps();
    _rescanLater();
    return ok;
  }

  /// Resize an app's task (its window) to w x h Android display pixels.
  Future<void> resizeTask(String package, int w, int h) async {
    if (!running) return;
    await Process.run('/opt/nene/android-task-resize', ['waydroid.$package', '0', '0', '$w', '$h'],
        environment: {..._env, 'NENE_ADB_SERIAL': _serial});
  }

  void openAppSettings(AndroidApp app) => runCommand(
      'waydroid app intent android.settings.APPLICATION_DETAILS_SETTINGS package:${app.package}', app.name);

  /// F-Droid: a free/open-source app catalogue for Android.
  Future<void> installFdroid() async {
    final dest = File('$_kioskHome/.cache/nene/F-Droid.apk')..parent.createSync(recursive: true);
    NeneOS.I.notify('Downloading F-Droid', 'f-droid.org', icon: Icons.download);
    try {
      final c = HttpClient()..userAgent = 'NeneOS';
      final rq = await c.getUrl(Uri.parse('https://f-droid.org/F-Droid.apk'));
      final rs = await rq.close();
      if (rs.statusCode != 200) throw HttpException('HTTP ${rs.statusCode}');
      await rs.pipe(dest.openWrite());
      c.close();
    } catch (e) {
      NeneOS.I.notify('Download failed', '$e', icon: Icons.error_outline);
      return;
    }
    await install(dest.path);
  }

  /// Size of Android's per-user data (apps and their files).
  Future<String> dataSize() async {
    final r = await Process.run('du', ['-sh', '$_kioskHome/.local/share/waydroid/data']);
    return r.exitCode == 0 ? '${r.stdout}'.split('\t').first : '—';
  }

  /// Delete all Android apps and data (Android must be stopped).
  Future<void> wipeData() async {
    await stop();
    final d = Directory('$_kioskHome/.local/share/waydroid');
    if (d.existsSync()) {
      final r = await Process.run('rm', ['-rf', d.path]);
      if (r.exitCode != 0) {
        NeneOS.I.notify('Some Android data was not removed', 'Files owned by Android system apps stay until reboot.',
            icon: Icons.warning_amber);
      }
    }
    final apps = Directory('$_kioskHome/.local/share/applications');
    if (apps.existsSync()) {
      for (final f in apps.listSync().whereType<File>()) {
        if (f.path.split('/').last.startsWith('waydroid.')) f.deleteSync();
      }
    }
    NeneOS.I.apps.scanLinux();
  }
}
