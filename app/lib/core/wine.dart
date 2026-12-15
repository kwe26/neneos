import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'os.dart';
import 'theme_export.dart';

/// Windows programs through Wine. They run as Linux (X11) apps, so Windows
/// apps need Linux apps turned on (Settings › Advanced) as well as their own
/// switch (Settings › Windows apps). Each NeneOS account has its own Wine
/// prefix (~/.wine, i.e. its own C: drive); the Windows colours follow NeneOS.
class WineService extends ChangeNotifier {
  WineService._();
  static final WineService I = WineService._();

  static const wineBin = '/usr/bin/wine';
  static const extensions = {'exe', 'msi', 'bat', 'cmd', 'com', 'lnk'};

  static bool get available => File(wineBin).existsSync();

  /// Debian/Ubuntu keep wineserver out of PATH.
  static String get wineserver => [
        '/usr/bin/wineserver',
        '/usr/lib/x86_64-linux-gnu/wine/wineserver',
        '/usr/lib/wine/wineserver64',
        '/usr/lib/i386-linux-gnu/wine/wineserver',
      ].firstWhere((p) => File(p).existsSync(), orElse: () => 'wineserver');
  NeneOS get _os => NeneOS.I;

  /// Turned on, and Linux apps too.
  bool get enabled => available && _os.sys.wine && _os.sys.linuxApps;

  String get prefix => '${_os.userHome}/.wine';
  String get cDrive => '$prefix/drive_c';
  bool get ready => File('$prefix/system.reg').existsSync();

  bool busy = false;
  String? status; // what's happening while busy
  String? error;
  String version = '';

  static bool isWindowsFile(String name) {
    final i = name.lastIndexOf('.');
    return i > 0 && extensions.contains(name.substring(i + 1).toLowerCase());
  }

  Map<String, String> get _env => {
        'HOME': _os.userHome,
        'WINEPREFIX': prefix,
        'WINEDEBUG': '-all',
      };

  Future<ProcessResult> _run(List<String> cmd, {Map<String, String> env = const {}}) =>
      Process.run(cmd.first, cmd.sublist(1), environment: {..._env, ...env}, workingDirectory: _os.userHome);

  Future<void> refreshVersion() async {
    if (!available) return;
    try {
      final r = await Process.run(wineBin, ['--version']);
      version = (r.stdout as String).trim();
      notifyListeners();
    } catch (_) {}
  }

  /// Make the C: drive (first use, about half a minute) and apply the theme.
  Future<bool> setup() async {
    if (busy) return false;
    if (!_os.x11.enabled) await _os.enableLinuxApps(openWindow: false);
    busy = true;
    error = null;
    status = 'Setting up Windows apps (C: drive, registry, fonts)…';
    notifyListeners();
    try {
      // No .NET (Mono) or Internet Explorer engine downloads: they would ask
      // to download from the internet in a dialog.
      final r = await _run(['wineboot', '--init'], env: {'WINEDLLOVERRIDES': 'mscoree,mshtml='});
      await _run([wineserver, '--wait']);
      if (!ready) {
        error = 'Wine couldn’t create its C: drive (exit ${r.exitCode}).';
        return false;
      }
      status = 'Applying the NeneOS look…';
      notifyListeners();
      await applyTheme(force: true);
      return true;
    } catch (e) {
      error = 'Wine couldn’t start: $e';
      return false;
    } finally {
      busy = false;
      status = null;
      notifyListeners();
    }
  }

  String get _themeStamp => '$prefix/.nene-theme';

  /// Import the NeneOS colours into the prefix if they changed since last time.
  Future<void> applyTheme({bool force = false}) async {
    if (!ready || !_os.sys.wineTheme) return;
    final reg = ThemeExport.wineReg(Platform.environment['HOME'] ?? _os.userHome);
    if (!File(reg).existsSync()) return;
    final stamp = File(_themeStamp);
    if (!force && stamp.existsSync() && stamp.readAsStringSync() == ThemeExport.key) return;
    await _run(['wine', 'reg', 'import', reg]);
    stamp.writeAsStringSync(ThemeExport.key);
  }

  /// Open a Windows program, installer (.msi), script (.bat) or shortcut.
  Future<void> open(String path) async {
    final name = path.split('/').last;
    if (!available) {
      _os.notify('Windows apps aren’t available', 'Wine isn’t part of this NeneOS build.', icon: Icons.error_outline);
      return;
    }
    if (!enabled) {
      _os.notify('Turn on Windows apps', 'Open Settings › Windows apps to run “$name”.', icon: Icons.window_outlined);
      _os.pendingSettingsPage = 'wine';
      _os.openApp('settings');
      return;
    }
    error = null;
    if (!ready) {
      _os.notify('Setting up Windows apps', 'The first Windows program takes a little longer to start.', icon: Icons.window_outlined);
      if (!await setup()) {
        _os.notify('Windows apps', error ?? 'Setup failed.', icon: Icons.error_outline);
        return;
      }
    } else {
      await applyTheme();
    }
    final dir = path.substring(0, path.lastIndexOf('/').clamp(0, path.length));
    final title = name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : name;
    // `start /unix` follows Windows file associations (.msi → msiexec,
    // .bat → cmd, .lnk → its target); starting in the program's folder
    // matters to many Windows apps.
    await _os.launchCommand('cd ${_q(dir.isEmpty ? '/' : dir)} && exec wine start /wait /unix ${_q(path)}', title);
    // installers add Start-menu entries: pick them up for the launcher
    for (final s in [20, 60, 180]) {
      Timer(Duration(seconds: s), () => _os.apps.scanLinux());
    }
  }

  /// Run one of Wine's own tools (winecfg, regedit, taskmgr, uninstaller, …).
  Future<void> tool(String exe, String title) async {
    if (!enabled) return;
    if (!ready && !await setup()) return;
    await applyTheme();
    await _os.launchCommand('exec wine $exe', title);
  }

  static const versions = {'win11': 'Windows 11', 'win10': 'Windows 10', 'win81': 'Windows 8.1', 'win7': 'Windows 7', 'winxp': 'Windows XP'};

  Future<void> setWindowsVersion(String v) async {
    if (!ready) return;
    await _run(['wine', 'reg', 'add', r'HKCU\Software\Wine', '/v', 'Version', '/d', v, '/f']);
  }

  /// Delete this account's C: drive and the Start-menu entries of its programs.
  Future<void> reset() async {
    busy = true;
    status = 'Removing Windows apps…';
    notifyListeners();
    try {
      await _run([wineserver, '--kill']);
      final d = Directory(prefix);
      if (d.existsSync()) d.deleteSync(recursive: true);
      for (final p in ['${_os.userHome}/.local/share/applications/wine', '${_os.userHome}/.config/menus/applications-merged']) {
        final x = Directory(p);
        if (x.existsSync()) x.deleteSync(recursive: true);
      }
      for (final f in Directory('${_os.userHome}/.local/share/applications').listSync().whereType<File>()) {
        if (f.path.split('/').last.startsWith('wine-')) f.deleteSync();
      }
    } catch (_) {}
    busy = false;
    status = null;
    notifyListeners();
    unawaited(_os.apps.scanLinux());
  }

  static String _q(String s) => "'${s.replaceAll("'", r"'\''")}'";

  // ------------------------------------------------------------------ icons

  final _icons = <String, Future<String?>>{};

  /// The program's own icon as a PNG (extracted with icoutils, cached).
  Future<String?> iconFor(String path) {
    final lower = path.toLowerCase();
    if (!(lower.endsWith('.exe') || lower.endsWith('.dll'))) return Future.value(null); // .msi etc. have none
    FileStat st;
    try {
      st = File(path).statSync();
    } catch (_) {
      return Future.value(null);
    }
    final key = md5.convert(utf8.encode('$path|${st.size}|${st.modified.millisecondsSinceEpoch}')).toString();
    return _icons.putIfAbsent(key, () => _extract(path, key));
  }

  Future<String?> _extract(String path, String key) async {
    final dir = '${Platform.environment['HOME'] ?? '/tmp'}/.cache/nene/exe-icons';
    final out = File('$dir/$key.png');
    if (out.existsSync()) return out.path;
    final none = File('$dir/$key.none');
    if (none.existsSync()) return null;
    try {
      Directory(dir).createSync(recursive: true);
      // the first icon group (Windows uses it for the file's icon)
      final l = await Process.run('wrestool', ['-l', '-t', '14', path]);
      final m = RegExp(r'--name=(\S+)').firstMatch(l.stdout as String);
      if (m == null) {
        none.createSync();
        return null;
      }
      final name = m.group(1)!.replaceAll("'", '');
      final ico = '$dir/$key.ico';
      final x = await Process.run('wrestool', ['-x', '-t', '14', '-n', name, '-o', ico, path]);
      if (x.exitCode != 0 || !File(ico).existsSync()) {
        none.createSync();
        return null;
      }
      // pick the biggest, deepest image (up to 256 px)
      final list = await Process.run('icotool', ['-l', ico]);
      var best = -1, bestScore = -1;
      for (final line in (list.stdout as String).split('\n')) {
        final idx = RegExp(r'--index=(\d+)').firstMatch(line);
        final w = RegExp(r'--width=(\d+)').firstMatch(line);
        final d = RegExp(r'--bit-depth=(\d+)').firstMatch(line);
        if (idx == null || w == null) continue;
        final width = int.parse(w.group(1)!);
        final score = (width > 256 ? 0 : width) * 100 + (d == null ? 0 : int.parse(d.group(1)!));
        if (score > bestScore) {
          bestScore = score;
          best = int.parse(idx.group(1)!);
        }
      }
      final args = ['-x', if (best > 0) '--index=$best', '-o', out.path, ico];
      await Process.run('icotool', args);
      File(ico).deleteSync();
      if (out.existsSync()) return out.path;
      none.createSync();
    } catch (_) {}
    return null;
  }
}
