import 'dart:convert';
import 'dart:io';

/// Tiny JSON-file persistence under $NENE_DATA or ~/.local/share/nene.
class Storage {
  static late Directory root;
  static late String home;

  static Future<void> init() async {
    final env = Platform.environment;
    home = env['HOME'] ?? '/tmp';
    root = Directory(env['NENE_DATA'] ?? '$home/.local/share/nene');
    await root.create(recursive: true);
  }

  static File file(String name) => File('${root.path}/$name');

  static Map<String, dynamic>? readJson(String name) {
    try {
      final f = file(name);
      if (!f.existsSync()) return null;
      return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  static void writeJson(String name, Map<String, dynamic> data) {
    try {
      final f = file(name);
      f.parent.createSync(recursive: true);
      final tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
      tmp.renameSync(f.path);
    } catch (_) {
      // read-only or full disk: settings simply won't persist
    }
  }

  static void delete(String name) {
    try {
      final f = file(name);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  /// Per-account home directory (all NeneOS accounts live inside the
  /// sandboxed kiosk user's home).
  static Directory userHome(String username) {
    final d = Directory('$home/users/$username');
    try {
      d.createSync(recursive: true);
    } catch (_) {}
    return d;
  }
}
