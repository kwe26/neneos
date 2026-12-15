import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../wm/wm.dart';

typedef AppBuilder = Widget Function(BuildContext context, WinEntry window);

/// A built-in NeneOS (Flutter) application.
class AppDef {
  const AppDef({
    required this.id,
    required this.name,
    required this.icon,
    required this.color,
    required this.builder,
    this.size = const Size(820, 560),
    this.minSize = const Size(320, 240),
    this.single = false,
    this.description = '',
    this.hidden = false,
    this.launch,
  });

  final String id;
  final String name;
  final IconData icon;
  final Color color;
  final AppBuilder builder;
  final Size size;
  final Size minSize;
  final bool single;
  final String description;
  final bool hidden;

  /// For entries that start something else (e.g. "Web Browser" -> Firefox)
  /// instead of opening a Flutter window.
  final void Function(Map<String, dynamic>? args)? launch;
}

/// A Linux desktop application found in a .desktop file.
class LinuxApp {
  LinuxApp({
    required this.id,
    required this.name,
    required this.exec,
    this.iconPath,
    this.iconName,
    this.comment = '',
    this.wmClass,
    this.terminal = false,
    this.categories = const [],
    this.mimeTypes = const [],
    this.flatpakId,
  });

  final String id;
  final String name;
  final String exec;
  final String? iconPath;
  final String? iconName;
  final String comment;
  final String? wmClass;
  final bool terminal;
  final List<String> categories;
  final List<String> mimeTypes;

  /// The Flathub/Flatpak application id when the entry is a Flatpak export.
  final String? flatpakId;

  bool get acceptsFiles => RegExp(r'%[fFuU]').hasMatch(exec);

  /// The Exec line with [files] substituted for %f/%F/%u/%U (shell-quoted);
  /// appended when the entry has no field code.
  String commandWith(List<String> files) {
    String q(String f) => "'${f.replaceAll("'", "'\\''")}'";
    final all = files.map(q).join(' ');
    var c = exec;
    if (RegExp(r'%[FU]').hasMatch(c)) {
      c = c.replaceFirst(RegExp(r'%[FU]'), all);
    } else if (RegExp(r'%[fu]').hasMatch(c)) {
      c = c.replaceFirst(RegExp(r'%[fu]'), q(files.first));
    } else {
      c = '$c $all';
    }
    return c.replaceAll(RegExp(r'\s*%[fFuUdDnNickvm]'), '').replaceAll('%%', '%').trim();
  }

  /// Exec line without field codes (%f, %U, ...).
  String get command => exec.replaceAll(RegExp(r'\s*%[fFuUdDnNickvm]'), '').replaceAll('%%', '%').trim();

  String get binary {
    final parts = command.split(RegExp(r'\s+')).where((p) => !p.contains('=')).toList();
    return parts.isEmpty ? '' : parts.first.split('/').last;
  }
}

class AppRegistry extends ChangeNotifier {
  final Map<String, AppDef> builtins = {};
  final List<LinuxApp> linux = [];
  DateTime? lastScan;

  void register(AppDef app) => builtins[app.id] = app;
  AppDef? get(String id) => builtins[id];
  List<AppDef> get visible => builtins.values.where((a) => !a.hidden).toList();

  static String get _home => Platform.environment['HOME'] ?? '';

  /// The signed-in account's home: Linux apps run with it as HOME, so Wine
  /// (and anything else that installs per user) writes its launcher entries
  /// and icons there.
  static String? userHome;

  /// Wine's Start-menu entries (…/applications/wine/…) are listed only while
  /// Windows apps are turned on.
  static bool includeWine = false;

  /// .desktop locations, including Flatpak's system and per-user exports.
  static List<String> get _appDirs => [
        '/usr/share/applications',
        '/usr/local/share/applications',
        '/var/lib/flatpak/exports/share/applications',
        '$_home/.local/share/flatpak/exports/share/applications',
        '$_home/.local/share/applications',
        if (userHome != null && userHome != _home) '$userHome/.local/share/applications',
      ];

  static List<String> get _iconRoots => [
        if (userHome != null) '$userHome/.local/share/icons',
        '$_home/.local/share/flatpak/exports/share/icons',
        '/var/lib/flatpak/exports/share/icons',
        '/usr/share/icons',
      ];
  static const _iconSizes = ['64x64', '48x48', '128x128', '96x96', '256x256', '32x32', 'scalable'];
  static const _themes = ['hicolor', 'Adwaita', 'Yaru', 'gnome'];

  StreamSubscription<FileSystemEvent>? _watch;
  Timer? _watchDebounce;

  /// Rescan when the user's launcher entries change (Waydroid writes one per
  /// Android app, Flatpak exports its own), so new apps appear right away.
  void _watchUserApps() {
    if (_watch != null) return;
    final dir = Directory('$_home/.local/share/applications');
    try {
      dir.createSync(recursive: true);
      _watch = dir.watch().listen((_) {
        _watchDebounce?.cancel();
        _watchDebounce = Timer(const Duration(milliseconds: 600), scanLinux);
      });
    } catch (_) {}
  }

  Future<int> scanLinux() async {
    _watchUserApps();
    final found = <String, LinuxApp>{};
    for (final d in _appDirs) {
      final dir = Directory(d);
      if (!await dir.exists()) continue;
      // the account's own entries include Wine's, nested in folders
      final nested = userHome != null && d.startsWith(userHome!);
      await for (final f in dir.list(recursive: nested)) {
        if (f is! File || !f.path.endsWith('.desktop')) continue;
        if (f.path.contains('/applications/wine/') && !includeWine) continue;
        final app = _parse(f);
        // Waydroid's own entry runs `waydroid first-launch` (needs root);
        // NeneOS has its Android app instead
        if (app != null && app.id != 'Waydroid') found[app.id] = app;
      }
    }
    linux
      ..clear()
      ..addAll(found.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())));
    lastScan = DateTime.now();
    notifyListeners();
    return linux.length;
  }

  LinuxApp? _parse(File f) {
    try {
      final lines = f.readAsLinesSync();
      var inEntry = false;
      final m = <String, String>{};
      for (final raw in lines) {
        final line = raw.trim();
        if (line.startsWith('[')) {
          inEntry = line == '[Desktop Entry]';
          continue;
        }
        if (!inEntry || line.startsWith('#') || !line.contains('=')) continue;
        final i = line.indexOf('=');
        final k = line.substring(0, i).trim();
        if (!m.containsKey(k)) m[k] = line.substring(i + 1).trim();
      }
      if (m['Type'] != 'Application') return null;
      if (m['NoDisplay'] == 'true' || m['Hidden'] == 'true') return null;
      // the desktop-entry string escapes first (\\ \s \t …); what is left is
      // shell quoting, which /bin/sh -c undoes (Wine's shortcuts need both)
      final exec = m['Exec']?.replaceAllMapped(RegExp(r'\\(.)'), (x) => switch (x[1]) {
            's' => ' ',
            't' => '\t',
            'n' => '\n',
            'r' => '\r',
            '\\' => '\\',
            _ => x[0]!,
          });
      final name = m['Name'];
      if (exec == null || name == null) return null;
      final id = f.uri.pathSegments.last.replaceAll('.desktop', '');
      final icon = m['Icon'];
      return LinuxApp(
        id: id,
        name: name,
        exec: exec,
        iconName: icon,
        iconPath: icon == null ? null : resolveIcon(icon),
        comment: m['Comment'] ?? m['GenericName'] ?? '',
        wmClass: m['StartupWMClass'],
        terminal: m['Terminal'] == 'true',
        categories: (m['Categories'] ?? '').split(';').where((c) => c.isNotEmpty).toList(),
        mimeTypes: (m['MimeType'] ?? '').split(';').where((c) => c.isNotEmpty).toList(),
        flatpakId: m['X-Flatpak'],
      );
    } catch (_) {
      return null;
    }
  }

  static String? resolveIcon(String icon) {
    if (icon.startsWith('/')) return File(icon).existsSync() && _supported(icon) ? icon : null;
    for (final root in _iconRoots) {
      for (final theme in _themes) {
        for (final size in _iconSizes) {
          for (final ext in const ['png', 'svg']) {
            final p = '$root/$theme/$size/apps/$icon.$ext';
            if (File(p).existsSync()) return p;
          }
        }
      }
    }
    for (final ext in const ['png', 'svg']) {
      final p = '/usr/share/pixmaps/$icon.$ext';
      if (File(p).existsSync()) return p;
    }
    return null;
  }

  static bool _supported(String p) => p.endsWith('.png') || p.endsWith('.svg') || p.endsWith('.jpg');

  /// Match an X11 window to its .desktop entry (WM_CLASS, binary name, id).
  LinuxApp? matchWindow(String? wmClass, String? wmInstance, {String? title}) {
    final keys = {wmClass?.toLowerCase(), wmInstance?.toLowerCase()}..remove(null);
    if (keys.isEmpty) return null;
    // Android apps: nene-droidwm sets WM_CLASS to the Wayland app_id,
    // "waydroid.<package>" = the launcher entry's id.
    if (keys.any((k) => k!.startsWith('waydroid'))) {
      for (final a in linux) {
        if (keys.contains(a.id.toLowerCase())) return a;
      }
      if (title != null && title.isNotEmpty) {
        for (final a in linux) {
          if (a.id.startsWith('waydroid.') && a.name == title) return a;
        }
      }
      return null;
    }
    for (final a in linux) {
      if (a.id.startsWith('waydroid.')) continue; // never match Linux windows to Android apps
      final cands = {
        a.wmClass?.toLowerCase(),
        a.binary.toLowerCase(),
        a.id.toLowerCase(),
        a.id.split('.').last.toLowerCase(),
        a.name.toLowerCase(),
      };
      if (cands.any(keys.contains)) return a;
    }
    return null;
  }

  LinuxApp? linuxById(String id) {
    for (final a in linux) {
      if (a.id == id) return a;
    }
    return null;
  }
}
