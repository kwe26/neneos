import 'dart:ffi';
import 'dart:io';

/// Time zone and keyboard layout of the PC (system-wide).
///
/// The time zone is set through systemd-timedated (polkit rule
/// 50-nene-locale.rules lets the kiosk user do it without a password); the
/// keyboard layout is applied to the X server with setxkbmap and remembered
/// in SystemPrefs.keyboardLayout.
class LocaleService {
  static List<String>? _zones;

  /// All time zones ("Europe/Berlin", ...), sorted.
  static Future<List<String>> zones() async {
    if (_zones != null) return _zones!;
    var list = <String>[];
    try {
      final r = await Process.run('timedatectl', ['list-timezones', '--no-pager']);
      list = (r.stdout as String).split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    } catch (_) {}
    if (list.isEmpty) {
      // tzdata's compact source: "Z Europe/Berlin ..." and "L target link"
      try {
        for (final l in File('/usr/share/zoneinfo/tzdata.zi').readAsLinesSync()) {
          if (l.startsWith('Z ')) list.add(l.split(' ')[1]);
          if (l.startsWith('L ')) list.add(l.split(' ')[2]);
        }
      } catch (_) {}
      list = list.where((z) => z.contains('/') || z == 'UTC').toSet().toList()..sort();
    }
    if (!list.contains('UTC')) list.add('UTC');
    return _zones = list;
  }

  /// The current zone, from /etc/localtime.
  static String current() {
    try {
      final t = Link('/etc/localtime').targetSync();
      final i = t.indexOf('zoneinfo/');
      if (i >= 0) return t.substring(i + 9);
    } catch (_) {}
    try {
      return File('/etc/timezone').readAsStringSync().trim();
    } catch (_) {}
    return 'UTC';
  }

  /// Set the system time zone; NeneOS's own clock follows at once.
  /// Returns an error message, or null.
  static Future<String?> setZone(String zone) async {
    try {
      final r = await Process.run('timedatectl', ['set-timezone', zone]);
      if (r.exitCode != 0) return (r.stderr as String).trim().isEmpty ? 'Couldn’t change the time zone.' : (r.stderr as String).trim();
    } catch (e) {
      return 'Couldn’t change the time zone ($e).';
    }
    _applyToProcess(zone);
    return null;
  }

  /// Turn on network time (NTP); quietly ignores failures.
  static Future<void> enableNetworkTime() async {
    try {
      await Process.run('timedatectl', ['set-ntp', 'true']);
    } catch (_) {}
  }

  /// glibc reads the zone once; point TZ at the new one and re-read it, so
  /// DateTime.now() in this process shows local time without a restart.
  static void _applyToProcess(String zone) {
    try {
      final libc = DynamicLibrary.process();
      final malloc = libc.lookupFunction<Pointer<Uint8> Function(IntPtr), Pointer<Uint8> Function(int)>('malloc');
      final setenv = libc.lookupFunction<Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Int32), int Function(Pointer<Uint8>, Pointer<Uint8>, int)>('setenv');
      final tzset = libc.lookupFunction<Void Function(), void Function()>('tzset');
      Pointer<Uint8> cstr(String s) {
        final b = s.codeUnits;
        final p = malloc(b.length + 1);
        for (var i = 0; i < b.length; i++) {
          p[i] = b[i];
        }
        p[b.length] = 0;
        return p; // tiny and rare: not freed (setenv keeps a copy anyway)
      }

      setenv(cstr('TZ'), cstr(':$zone'), 1);
      tzset();
    } catch (_) {}
  }

  /// The PC's name on the network.
  static Future<void> setHostname(String name) async {
    try {
      await Process.run('hostnamectl', ['set-hostname', name]);
    } catch (_) {}
  }

  /// Common keyboard layouts (xkb layout[:variant] → name).
  static const layouts = <String, String>{
    'us': 'English (US)',
    'gb': 'English (UK)',
    'us:intl': 'English (US, international)',
    'in:eng': 'English (India, with rupee sign)',
    'de': 'German',
    'fr': 'French',
    'es': 'Spanish',
    'latam': 'Spanish (Latin America)',
    'it': 'Italian',
    'pt': 'Portuguese',
    'br': 'Portuguese (Brazil)',
    'nl': 'Dutch',
    'be': 'Belgian',
    'ch': 'Swiss German',
    'se': 'Swedish',
    'no': 'Norwegian',
    'dk': 'Danish',
    'fi': 'Finnish',
    'pl': 'Polish',
    'cz': 'Czech',
    'hu': 'Hungarian',
    'ro': 'Romanian',
    'tr': 'Turkish',
    'gr': 'Greek',
    'ru': 'Russian',
    'ua': 'Ukrainian',
    'il': 'Hebrew',
    'ara': 'Arabic',
    'in': 'Indian',
    'jp': 'Japanese',
    'kr': 'Korean',
    'cn': 'Chinese',
    'th': 'Thai',
    'vn': 'Vietnamese',
  };

  /// Apply a layout to the running X server.
  static Future<void> applyKeyboard(String layout) async {
    final parts = layout.split(':');
    try {
      await Process.run('setxkbmap', [parts[0], if (parts.length > 1) ...['-variant', parts[1]]]);
    } catch (_) {}
  }
}
