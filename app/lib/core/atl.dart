import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'os.dart';

/// An Android app installed for Android Translation Layer.
class AtlApp {
  AtlApp(this.package, this.name, this.icon);
  final String package;
  final String name;
  final String? icon; // png/svg path, extracted from the APK at install

  /// The launcher entry atl-install wrote ("atl.<package>.desktop").
  String get linuxId => 'atl.$package';
}

/// Android apps through Android Translation Layer (ATL): each APK runs as an
/// ordinary Linux process: its Java code on ART, Android's APIs implemented
/// on GTK, in its own X11 window. No container, no Android system image, no
/// virtualization. Not every app works (ATL implements a growing subset of
/// Android), but what works starts in seconds and costs only its own memory.
///
/// Installing goes through /opt/nene/atl-install, which also writes a normal
/// launcher entry, so apps appear in Start, search and the taskbar like any
/// Linux app (atl-run starts them).
class AtlService extends ChangeNotifier {
  AtlService._();
  static final AtlService I = AtlService._();

  static const _bin = '/usr/bin/android-translation-layer';
  // Shared by every NeneOS account (like Flatpak apps): the kiosk user's home,
  // passed to launched apps as ANDROID_APP_DATA_DIR (NeneOS.launchCommand).
  static String get _home => Platform.environment['HOME'] ?? '/home/webos';
  static String get dataDir => '$_home/.local/share/android_translation_layer';
  static String get _installed => '$dataDir/_installed_apks_';
  static String get runDir => '$dataDir/_run';

  bool get available => File(_bin).existsSync();

  // ------------------------------------------------------------ Play services

  /// Google Play services' packages: microG when installed (see
  /// /opt/nene/microg), else ATL answers with its own small stand-in. Not
  /// listed as apps.
  static const playPackages = {'com.google.android.gms', 'com.android.vending', 'com.google.android.gsf'};

  bool get microg => File('$_installed/com.google.android.gms.apk').existsSync();

  String get microgVersion {
    try {
      final m = RegExp(r'"version":\s*"([^"]*)"').firstMatch(File('$_installed/com.google.android.gms.microg').readAsStringSync());
      return m?.group(1) ?? '';
    } catch (_) {
      return '';
    }
  }

  bool microgBusy = false;
  double microgProgress = 0;
  String microgStatus = '';

  Future<void> _microg(String cmd) async {
    if (microgBusy) return;
    microgBusy = true;
    microgProgress = 0;
    microgStatus = cmd == 'install' ? 'Starting…' : 'Removing…';
    notifyListeners();
    String? error;
    try {
      final p = await Process.start('/opt/nene/microg', [cmd], environment: {'ANDROID_APP_DATA_DIR': dataDir});
      p.stderr.drain<void>();
      await for (final line in p.stdout.transform(const SystemEncoding().decoder).transform(const LineSplitter())) {
        final m = RegExp(r'^PROGRESS (\d+) ?(.*)$').firstMatch(line);
        if (m != null) {
          microgProgress = int.parse(m.group(1)!) / 100;
          if (m.group(2)!.isNotEmpty) microgStatus = m.group(2)!;
          notifyListeners();
        } else if (line.startsWith('ERROR ')) {
          error = line.substring(6);
        }
      }
      if (await p.exitCode != 0) error ??= 'microG stopped unexpectedly.';
    } catch (e) {
      error = '$e';
    }
    microgBusy = false;
    scan();
    await NeneOS.I.apps.scanLinux();
    final os = NeneOS.I;
    if (error != null) {
      os.notify(cmd == 'install' ? 'Couldn’t install microG' : 'Couldn’t remove microG', error, icon: Icons.error_outline);
    } else if (cmd == 'install') {
      os.notify('Google Play services installed', 'microG $microgVersion is ready for Android apps.', icon: Icons.check_circle_outline);
    } else {
      os.notify('microG removed', 'Android apps get the basic built-in stand-in again.', icon: Icons.delete_outline);
    }
    notifyListeners();
  }

  Future<void> installMicrog() async {
    await _microg('install');
    startMicrog();
  }

  /// microG runs in the background (no window) so Cloud Messaging can reach
  /// apps; it also gives every installed app a D-Bus service file.
  void startMicrog() {
    if (!microg) return;
    Process.start('/opt/nene/microg', ['start'],
            environment: {'ANDROID_APP_DATA_DIR': dataDir}, mode: ProcessStartMode.detached)
        .catchError((_) => Process.start('true', const []));
  }
  Future<void> removeMicrog() => _microg('remove');

  final List<AtlApp> apps = [];

  /// Packages (or APK paths) being installed or removed right now.
  final Set<String> busy = {};

  StreamSubscription<FileSystemEvent>? _watch;
  Timer? _debounce;

  void init() {
    if (!available) return;
    scan();
    startMicrog();
    try {
      Directory(_installed).createSync(recursive: true);
      _watch ??= Directory(_installed).watch().listen((_) {
        _debounce?.cancel();
        _debounce = Timer(const Duration(milliseconds: 400), scan);
      });
    } catch (_) {}
  }

  void scan() {
    final found = <AtlApp>[];
    final dir = Directory(_installed);
    if (dir.existsSync()) {
      for (final f in dir.listSync()) {
        if (f is! File || !f.path.endsWith('.apk')) continue;
        final pkg = f.uri.pathSegments.last.replaceFirst(RegExp(r'\.apk$'), '');
        final base = '$_installed/$pkg';
        var name = pkg;
        try {
          final l = File('$base.label').readAsStringSync().trim();
          if (l.isNotEmpty) name = l;
        } catch (_) {}
        String? icon;
        for (final ext in const ['png', 'svg']) {
          if (File('$base.$ext').existsSync()) icon = '$base.$ext';
        }
        found.add(AtlApp(pkg, name, icon));
      }
    }
    found.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    apps
      ..clear()
      ..addAll(found);
    notifyListeners();
  }

  /// Install an APK without notifications: the package name, or an error.
  Future<({String? package, String? error})> installApk(String apk) async {
    if (!available) return (package: null, error: 'This NeneOS image has no Android support.');
    busy.add(apk);
    notifyListeners();
    try {
      final r = await Process.run('/opt/nene/atl-install', [apk]);
      final pkg = (r.stdout as String).trim().split('\n').last.trim();
      if (r.exitCode != 0 || pkg.isEmpty || pkg.contains(' ')) {
        final err = (r.stderr as String).trim();
        return (package: null, error: err.isEmpty ? 'This app can’t run here.' : err.split('\n').last);
      }
      scan();
      await NeneOS.I.apps.scanLinux();
      return (package: pkg, error: null);
    } catch (e) {
      return (package: null, error: '$e');
    } finally {
      busy.remove(apk);
      notifyListeners();
    }
  }

  AtlApp? byPackage(String pkg) => apps.where((a) => a.package == pkg).firstOrNull;

  /// Install an APK; it then shows up in Start like any app.
  Future<bool> install(String apk) async {
    final os = NeneOS.I;
    final file = apk.split('/').last;
    os.notify('Installing Android app', file, icon: Icons.android);
    final r = await installApk(apk);
    if (r.error != null) {
      os.notify('Couldn’t install $file', r.error!, icon: Icons.error_outline);
      return false;
    }
    os.notify('Installed ${byPackage(r.package!)?.name ?? r.package}', 'Find it in Start, or open it from Settings › Android.',
        icon: Icons.check_circle_outline);
    return true;
  }

  Future<void> launch(AtlApp app) async {
    final os = NeneOS.I;
    final la = os.apps.linuxById(app.linuxId);
    if (la != null) {
      await os.launchLinux(la);
    } else {
      await os.launchCommand('/opt/nene/atl-run ${app.package}', app.name);
    }
  }

  Future<void> uninstall(AtlApp app) async {
    busy.add(app.package);
    notifyListeners();
    try {
      await Process.run('/opt/nene/atl-uninstall', [app.package]);
    } finally {
      busy.remove(app.package);
      scan();
      await NeneOS.I.apps.scanLinux();
    }
    NeneOS.I.notify('Uninstalled ${app.name}', 'The app and its data were removed.', icon: Icons.delete_outline);
  }

  /// Delete an app's data (settings, files, login), keeping the app.
  Future<void> clearData(AtlApp app) async {
    await stop(app.package);
    final d = Directory('$dataDir/${app.package}.apk_');
    if (d.existsSync()) await d.delete(recursive: true);
    NeneOS.I.notify('Cleared ${app.name}', 'Its data is gone; it starts fresh next time.', icon: Icons.cleaning_services_outlined);
  }

  int? _pid(String package) {
    try {
      final pid = int.parse(File('$runDir/$package.pid').readAsStringSync().trim());
      // still that app? (pids get reused)
      final cmd = File('/proc/$pid/cmdline').readAsStringSync();
      return cmd.startsWith('atl.$package') ? pid : null;
    } catch (_) {
      return null;
    }
  }

  bool isRunning(String package) => _pid(package) != null;

  /// Android's Back button for an app's window (atl-run: SIGUSR1).
  void back(String package) {
    final pid = _pid(package);
    if (pid != null) Process.killPid(pid, ProcessSignal.sigusr1);
  }

  Future<void> stop(String package) async {
    final pid = _pid(package);
    if (pid != null) Process.killPid(pid, ProcessSignal.sigterm);
  }

  /// The package of an ATL window's X11 class ("atl.<package>"), or null.
  static String? packageOfClass(String? wmClass) {
    final c = wmClass?.toLowerCase();
    if (c == null || !c.startsWith('atl.')) return null;
    return wmClass!.substring(4);
  }

  String logPath(String package) => '$runDir/$package.log';

  Future<String> dataSize() async {
    try {
      final r = await Process.run('du', ['-sh', dataDir]);
      if (r.exitCode == 0) return (r.stdout as String).split(RegExp(r'\s')).first;
    } catch (_) {}
    return '0';
  }
}
